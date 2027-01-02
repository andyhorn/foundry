import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../config/foundry_config.dart';
import '../git/worktree_manager.dart';
import '../github/github_client.dart';
import '../llm/llm_client.dart';
import '../llm/tool_loop.dart';
import '../models/agent_chat.dart';
import '../models/events.dart';
import '../models/factory_state.dart';
import '../models/issue.dart';
import '../tools/guarded_paths.dart';
import '../tools/human_messaging_tools.dart';
import '../tools/workspace_tools.dart';
import 'agent_role.dart';
import 'chat_store.dart';
import 'engine_commands.dart';
import 'repo_instructions.dart';
import 'run_store.dart';

/// Cooperative cancellation token for stopping an in-flight [AgentGraphEngine.run].
class RunCancelToken {
  final _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;
  Future<void> get onCancel => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) {
      _completer.complete();
    }
  }
}

/// Orchestrates triage and the full Foundry agent graph for a GitHub issue.
class AgentGraphEngine {
  AgentGraphEngine({
    required this.config,
    required this.llm,
    required this.github,
    required this.repoPath,
    RunStore? runStore,
    ChatStore? chatStore,
    WorktreeManager? worktrees,
    this.dryRun = false,
  })  : runStore = runStore ?? RunStore(repoPath),
        chatStore = chatStore ?? ChatStore(repoPath),
        worktrees = worktrees ??
            WorktreeManager(
              repoPath: repoPath,
              worktreeRoot: config.resolveWorktreeRoot(repoPath),
            );

  final FoundryConfig config;
  final LlmClient llm;
  final GitHubClient github;
  final String repoPath;
  final RunStore runStore;
  final ChatStore chatStore;
  final WorktreeManager worktrees;
  final bool dryRun;

  static const int _maxReadOnlyTurns = 10;

  String? _loadRunAgentsMd(String wtPath) {
    if (wtPath.isNotEmpty && Directory(wtPath).existsSync()) {
      return loadAgentsMd(wtPath);
    }
    if (dryRun) {
      return loadAgentsMd(repoPath);
    }
    return null;
  }

  String _systemPromptFor(AgentRole role) =>
      config.promptFor(role.key) ?? role.systemPrompt;

  Future<Map<String, Object?>> _completeReadOnlyJson({
    required AgentRole role,
    required String rootPath,
    required String userPrompt,
    required String? agentsMd,
    RunCancelToken? cancelToken,
  }) async {
    final systemPrompt =
        appendRepoInstructions(_systemPromptFor(role), agentsMd);
    final messages = <LlmMessage>[
      LlmMessage.system(systemPrompt),
      LlmMessage.user(userPrompt),
    ];

    if (dryRun || llm.isMock) {
      final res = await llm.complete(
        role: role,
        jsonMode: true,
        messages: messages,
      );
      return LlmClient.parseJsonObject(res.content);
    }

    final tools = WorkspaceTools(
      worktreePath: rootPath,
      guardedPaths: GuardedPaths(config.guardedPaths),
      commandTimeout: Duration(seconds: config.commandTimeoutSeconds),
      cancel: cancelToken?.onCancel,
    );
    final loopRes = await runToolLoop(
      llm: llm,
      role: role,
      messages: messages,
      tools: WorkspaceTools.readOnlyTools,
      maxTurns: _maxReadOnlyTurns,
      isCancelled: () => cancelToken?.isCancelled == true,
      onToolCall: (call) => tools.execute(call, role: role),
    );

    if (loopRes.cancelled) {
      throw StateError('Cancelled during ${role.displayName}.');
    }

    final String rawContent;
    if (loopRes.hitTurnLimit) {
      messages.add(
        LlmMessage.user(
          'You have reached the read-only tool turn limit ($_maxReadOnlyTurns). '
          'Do not call more tools. Respond now with the required JSON object based on what you have already read.',
        ),
      );
      final finalRes = await llm.complete(
        role: role,
        jsonMode: true,
        messages: messages,
      );
      rawContent = finalRes.content;
    } else {
      rawContent = loopRes.content;
    }
    return LlmClient.parseJsonObject(rawContent);
  }

  /// Generates a short single-sentence caption summarizing [issue].
  Future<String> summarizeIssue(GitHubIssue issue) async {
    final response = await llm.complete(
      role: AgentRole.summarizer,
      messages: [
        LlmMessage.system(_systemPromptFor(AgentRole.summarizer)),
        LlmMessage.user(_formatIssue(issue)),
      ],
    );
    final cleaned = response.content
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r'^["`]+|["`]+$'), '');
    return cleaned.length <= 200 ? cleaned : '${cleaned.substring(0, 197)}...';
  }

  /// Triages a single issue without entering the build pipeline.
  Future<TriageResult> triageIssue(
    GitHubIssue issue, {
    String? repo,
    bool postComment = false,
    bool applyLabels = false,
  }) async {
    final agentsMd = loadAgentsMd(repoPath);
    final json = await _completeReadOnlyJson(
      role: AgentRole.triage,
      rootPath: repoPath,
      userPrompt: _formatIssue(issue),
      agentsMd: agentsMd,
    );
    json['issueNumber'] = issue.number;
    final result = TriageResult.fromJson(json);

    if (postComment && !dryRun) {
      final body = StringBuffer()
        ..writeln('### Foundry Triage: `${result.decision.name}`')
        ..writeln()
        ..writeln(result.summary);
      if (result.questions.isNotEmpty) {
        body
          ..writeln()
          ..writeln('**Questions:**');
        for (final q in result.questions) {
          body.writeln('- $q');
        }
      }
      await github.commentOnIssue(issue.number, body.toString(), repo: repo);
    }

    if (applyLabels && result.suggestedLabels.isNotEmpty && !dryRun) {
      await github.addLabelsToIssue(
        issue.number,
        result.suggestedLabels,
        repo: repo,
      );
    }

    return result;
  }

  /// Returns `true` if [run] has saved checkpoints allowing it to resume
  /// instead of restarting from `Issue Review`.
  static bool canResume(FactoryRun run) {
    if (run.outcome == RunOutcome.queued ||
        run.outcome == RunOutcome.running ||
        run.outcome == RunOutcome.approved) {
      return false;
    }
    if (run.outcome == RunOutcome.awaitingInput ||
        run.outcome == RunOutcome.awaitingPlanApproval) {
      return true;
    }
    return run.issueBrief != null;
  }

  /// Whether [run]'s plan counts as approved for resume purposes: the
  /// persisted [FactoryRun.planApproved] flag, or the legacy derivation
  /// (a `planReview` node that already passed).
  static bool _planApprovedForResume(FactoryRun run) =>
      run.planApproved ||
      run.nodeStatuses[GraphNode.planReview] == NodeStatus.passed;

  /// Determines the earliest safe node to resume [run] from based on its
  /// persisted artifacts and whether its worktree still exists.
  static GraphNode determineResumeNode(
    FactoryRun run, {
    required bool worktreeExists,
  }) {
    final node = run.currentNode;
    if (run.outcome == RunOutcome.awaitingPlanApproval) {
      return GraphNode.planReview;
    }
    if (run.outcome == RunOutcome.awaitingInput && node != null) {
      return node;
    }
    final hasBrief = run.issueBrief != null;
    final hasPlan = run.plan != null;
    if (_planApprovedForResume(run) && hasPlan) {
      // Plan already approved: skip plan/planReview entirely and resume at
      // the current build/verify/codeReview/openPr/prReview node (or build),
      // regardless of whether the worktree still exists.
      if (node == GraphNode.prReview && run.prs.isNotEmpty) {
        return GraphNode.prReview;
      }
      if (node == GraphNode.openPr ||
          node == GraphNode.codeReview ||
          node == GraphNode.verify ||
          node == GraphNode.build) {
        return node!;
      }
      return GraphNode.build;
    }
    if (node == GraphNode.prReview && hasBrief && hasPlan && run.prs.isNotEmpty) {
      return GraphNode.prReview;
    }
    if (node == GraphNode.openPr && hasBrief && hasPlan && worktreeExists) {
      return GraphNode.openPr;
    }
    if ((node == GraphNode.codeReview ||
            node == GraphNode.verify ||
            node == GraphNode.build) &&
        hasBrief &&
        hasPlan &&
        worktreeExists) {
      return node!;
    }
    if (hasBrief) return GraphNode.plan;
    return GraphNode.issueReview;
  }

  /// Runs the full agent graph for [issue], emitting [RunEvent]s as it progresses.
  ///
  /// When [resumeFrom] is provided and has saved checkpoints, Foundry reuses
  /// the existing run record, artifacts, and worktree (when still on disk) and
  /// resumes from the failed/stopped step instead of starting over.
  Future<FactoryRun> run(
    GitHubIssue issue, {
    String? repo,
    String? runId,
    String? baseBranch,
    String? stackId,
    String? parentRunId,
    int? parentIssueNumber,
    void Function(RunEvent event)? onEvent,
    RunCancelToken? cancelToken,
    FactoryRun? resumeFrom,
    GraphNode? resumeAtOverride,
  }) async {
    if (!dryRun) {
      final verifyIssue = config.validateVerify();
      if (verifyIssue != null) {
        throw StateError(
          'Cannot start run: $verifyIssue. '
          'Update `verify:` in foundry.yaml with real test/lint commands first.',
        );
      }
    }

    final resolvedRepo =
        repo ?? config.repo ?? await github.currentRepo();
    final worktreeExists = resumeFrom != null &&
        (dryRun ||
            (resumeFrom.worktreePath.isNotEmpty &&
                Directory(resumeFrom.worktreePath).existsSync()));
    final resuming = resumeFrom != null &&
        (resumeAtOverride != null ||
            canResume(resumeFrom) ||
            (resumeFrom.outcome == RunOutcome.queued &&
                (resumeFrom.issueBrief != null ||
                    resumeFrom.answeredQuestions.isNotEmpty)));
    final resumeAt = resumeAtOverride ??
        (resuming
            ? (resumeFrom.outcome == RunOutcome.queued &&
                    resumeFrom.answeredQuestions.isNotEmpty &&
                    resumeFrom.currentNode != null
                ? resumeFrom.currentNode!
                : determineResumeNode(resumeFrom, worktreeExists: worktreeExists))
            : GraphNode.issueReview);

    final String resolvedRunId;
    final String wtPath;
    final String branch;
    final String resolvedBaseBranch;
    final FactoryRun run;

    if (resuming) {
      resolvedRunId = resumeFrom.runId;
      branch = resumeFrom.branch;
      resolvedBaseBranch = baseBranch ?? resumeFrom.baseBranch;
      if (worktreeExists) {
        wtPath = resumeFrom.worktreePath;
      } else if (dryRun) {
        wtPath = resumeFrom.worktreePath.isNotEmpty
            ? resumeFrom.worktreePath
            : '$repoPath/.foundry/mock-worktree/$resolvedRunId';
      } else {
        final wt = await worktrees.create(
          runId: resolvedRunId,
          baseBranch: resolvedBaseBranch,
        );
        wtPath = wt.worktreePath;
      }
      run = FactoryRun(
        runId: resolvedRunId,
        repo: resumeFrom.repo.isNotEmpty ? resumeFrom.repo : resolvedRepo,
        issueNumber: resumeFrom.issueNumber,
        issueTitle: resumeFrom.issueTitle,
        branch: branch,
        baseBranch: resolvedBaseBranch,
        worktreePath: wtPath,
        startedAt: resumeFrom.startedAt,
        outcome: RunOutcome.running,
        currentNode: resumeAt,
        nodeStatuses: {
          for (final n in GraphNode.values)
            n: n.index < resumeAt.index
                ? (resumeFrom.nodeStatuses[n] ?? NodeStatus.passed)
                : NodeStatus.pending,
        },
        issueBrief: resumeFrom.issueBrief,
        plan: resumeFrom.plan,
        planLoops: resumeFrom.planLoops,
        buildLoops: resumeFrom.buildLoops,
        asksCount: resumeFrom.asksCount,
        notifiesCount: resumeFrom.notifiesCount,
        pendingQuestion: resumeFrom.pendingQuestion,
        answeredQuestions:
            List<PendingQuestion>.from(resumeFrom.answeredQuestions),
        verifyResults: List<VerifyResult>.from(resumeFrom.verifyResults),
        guardHits: List<String>.from(resumeFrom.guardHits),
        reviews: List<ReviewVerdict>.from(resumeFrom.reviews),
        prs: List<PrRecord>.from(resumeFrom.prs),
        logs: List<String>.from(resumeFrom.logs),
        stackId: stackId ?? resumeFrom.stackId,
        parentRunId: parentRunId ?? resumeFrom.parentRunId,
        parentIssueNumber: parentIssueNumber ?? resumeFrom.parentIssueNumber,
        mergePaused: resumeFrom.mergePaused,
        planApproved: _planApprovedForResume(resumeFrom),
        reworkHistory: List<ReworkRecord>.from(resumeFrom.reworkHistory),
      );
    } else {
      resolvedRunId = runId ?? _generateRunId(issue.number);
      if (dryRun) {
        wtPath = '$repoPath/.foundry/mock-worktree/$resolvedRunId';
        branch = 'foundry/$resolvedRunId';
        resolvedBaseBranch = baseBranch ?? 'main';
      } else {
        final wt = await worktrees.create(
          runId: resolvedRunId,
          baseBranch: baseBranch,
        );
        wtPath = wt.worktreePath;
        branch = wt.branch;
        resolvedBaseBranch = wt.baseBranch;
      }
      run = FactoryRun(
        runId: resolvedRunId,
        repo: resolvedRepo,
        issueNumber: issue.number,
        issueTitle: issue.title,
        branch: branch,
        baseBranch: resolvedBaseBranch,
        worktreePath: wtPath,
        startedAt: DateTime.now(),
        stackId: stackId,
        parentRunId: parentRunId,
        parentIssueNumber: parentIssueNumber,
      );
      await _pruneSupersededRuns(issue.number, keepRunId: resolvedRunId);
    }
    final baseBranchEffective = resolvedBaseBranch;

    void emit(RunEvent event) {
      onEvent?.call(event);
    }

    void log(String message) {
      run.log(message);
      emit(LogEvent(runId: run.runId, message: message));
      _persistSafe(run);
    }

    void startNode(GraphNode node, {int iteration = 1}) {
      run.currentNode = node;
      run.nodeStatuses[node] = NodeStatus.running;
      emit(NodeStartedEvent(runId: run.runId, node: node, iteration: iteration));
      log('▶ ${node.label}${iteration > 1 ? ' (loop $iteration)' : ''}');
    }

    void finishNode(GraphNode node, NodeStatus status, String message) {
      run.nodeStatuses[node] = status;
      emit(NodeCompletedEvent(
        runId: run.runId,
        node: node,
        status: status,
        message: message,
      ));
      final mark = switch (status) {
        NodeStatus.passed => '✓',
        NodeStatus.waiting => '⏸',
        NodeStatus.skipped => '⊘',
        NodeStatus.failed => '✗',
        _ => '•',
      };
      log('$mark ${node.label}: $message');
    }

    FactoryRun finishCancelled() {
      stopRun(run);
      emit(LogEvent(runId: run.runId, message: '✗ Cancelled by user.'));
      emit(RunFinishedEvent(runId: run.runId, run: run));
      return run;
    }

    try {
      if (resuming) {
        log('↻ Resuming run $resolvedRunId from ${resumeAt.label}...');
      } else {
        log('Started run $runId for #$resolvedRepo/${issue.number}: ${issue.title}');
        log('Branch: $branch (base: $baseBranchEffective)${dryRun ? ' [mock]' : ''}');
      }

      if (cancelToken?.isCancelled == true) return finishCancelled();

      // 1. Issue Review & Scoping
      final IssueBrief brief;
      if (resumeAt.index > GraphNode.issueReview.index && run.issueBrief != null) {
        brief = run.issueBrief!;
      } else {
        startNode(GraphNode.issueReview);
        brief = await _reviewIssue(run, issue, emit: emit, log: log, cancelToken: cancelToken);
        run.issueBrief = brief;
        finishNode(
          GraphNode.issueReview,
          NodeStatus.passed,
          '${brief.acceptanceCriteria.length} acceptance criteria scoped',
        );
      }
      if (cancelToken?.isCancelled == true) return finishCancelled();

      // 2. Plan <-> Plan Review loop
      PlanSpec? plan = run.plan;
      var planApproved = run.planApproved && plan != null;
      if (resuming &&
          resumeFrom.outcome == RunOutcome.awaitingPlanApproval &&
          config.planApprovalGateEnabled) {
        // Direct resume from the plan-approval gate with the gate still
        // enabled: re-pause immediately without regenerating the plan.
        run.currentNode = GraphNode.planReview;
        run.nodeStatuses[GraphNode.planReview] = NodeStatus.waiting;
        return _finish(
          run,
          RunOutcome.awaitingPlanApproval,
          'plan-approval-gate',
          emit,
        );
      }
      if (!planApproved) {
        List<String> planFeedback = const [];
        for (var i = 1; i <= config.maxPlanLoops; i++) {
          if (cancelToken?.isCancelled == true) return finishCancelled();
          run.planLoops = i;
          startNode(GraphNode.plan, iteration: i);
          plan = await _createPlan(
            run,
            issue,
            brief,
            feedback: planFeedback,
            emit: emit,
            log: log,
            cancelToken: cancelToken,
          );
          run.plan = plan;
          finishNode(
            GraphNode.plan,
            NodeStatus.passed,
            '${plan.slices.length} slice(s) planned',
          );
          if (cancelToken?.isCancelled == true) return finishCancelled();

          startNode(GraphNode.planReview, iteration: i);
          final verdict = await _reviewPlan(
            run,
            brief,
            plan,
            iteration: i,
            emit: emit,
            log: log,
            cancelToken: cancelToken,
          );
          run.reviews.add(verdict);
          if (verdict.approved) {
            if (config.planApprovalGateEnabled) {
              // Pause at the plan-approval gate: persist the plan, mark
              // planReview waiting (not passed), and do not set
              // planApproved — only approvePlan does that.
              finishNode(
                GraphNode.planReview,
                NodeStatus.waiting,
                'Plan approved by reviewer; awaiting human approval: ${verdict.summary}',
              );
              return _finish(
                run,
                RunOutcome.awaitingPlanApproval,
                'plan-approval-gate',
                emit,
              );
            }
            planApproved = true;
            run.planApproved = true;
            finishNode(GraphNode.planReview, NodeStatus.passed, verdict.summary);
            break;
          }
          planFeedback =
              verdict.findings.isEmpty ? [verdict.summary] : verdict.findings;
          finishNode(
            GraphNode.planReview,
            NodeStatus.failed,
            'Rejected (${planFeedback.length} finding(s)): ${verdict.summary}',
          );
        }
      }

      if (cancelToken?.isCancelled == true) return finishCancelled();

      if (!planApproved || plan == null) {
        return _finish(
          run,
          RunOutcome.held,
          'plan-loop-cap',
          emit,
        );
      }

      // 3. Build -> Verify -> Code Review loop
      final guarded = GuardedPaths(config.guardedPaths);
      final tools = WorkspaceTools(
        worktreePath: wtPath,
        guardedPaths: guarded,
        commandTimeout: Duration(seconds: config.commandTimeoutSeconds),
        cancel: cancelToken?.onCancel,
      );
      final stackedSlices = run.stackId == null &&
          config.prMode == PrMode.stacked &&
          plan.slices.length > 1;
      var stackedBranchesCreated = false;
      var buildPassed = resumeAt.index > GraphNode.codeReview.index;
      List<String> buildFeedback = const [];
      var lastDiffText = '';
      var skipInitialBuild = resumeAt == GraphNode.verify ||
          resumeAt == GraphNode.codeReview;

      for (var i = 1; !buildPassed && i <= config.maxBuildLoops; i++) {
        if (cancelToken?.isCancelled == true) return finishCancelled();
        run.buildLoops = i;
        if (skipInitialBuild) {
          skipInitialBuild = false;
        } else {
          startNode(GraphNode.build, iteration: i);
          String buildSummary;
          var hitTurnLimit = false;
          if (stackedSlices && !stackedBranchesCreated) {
            buildSummary = await _buildStackedSlices(
              run: run,
              issue: issue,
              brief: brief,
              plan: plan,
              tools: tools,
              feedback: buildFeedback,
              log: log,
              cancelToken: cancelToken,
            );
            stackedBranchesCreated = true;
          } else {
            final buildRes = await _build(
              run: run,
              issue: issue,
              brief: brief,
              plan: plan,
              tools: tools,
              feedback: buildFeedback,
              emit: emit,
              log: log,
              cancelToken: cancelToken,
            );
            buildSummary = buildRes.summary;
            hitTurnLimit = buildRes.hitTurnLimit;
          }
          if (cancelToken?.isCancelled == true) return finishCancelled();
          if (hitTurnLimit) {
            finishNode(GraphNode.build, NodeStatus.failed, buildSummary);
            final changed =
                dryRun ? const <String>[] : await worktrees.changedFiles(wtPath);
            if (changed.isEmpty) {
              buildFeedback = [
                'Build hit the ${config.maxBuilderTurns}-turn tool limit with no file changes. '
                    'Start applying edits earlier instead of spending all turns reading files.',
              ];
              continue;
            }
          } else {
            finishNode(GraphNode.build, NodeStatus.passed, buildSummary);
          }
        }

        startNode(GraphNode.verify, iteration: i);
        final verifyRes = await _verify(
          wtPath,
          guarded,
          cancel: cancelToken?.onCancel,
        );
        if (cancelToken?.isCancelled == true) return finishCancelled();
        run.verifyResults = verifyRes.results;
        run.guardHits = verifyRes.guardHits;

        if (!verifyRes.allPassed) {
          final failureNotes = <String>[
            for (final r in verifyRes.results.where((v) => !v.passed))
              'Verify command failed (exit ${r.exitCode}): ${r.command}\n${r.output}',
            for (final h in verifyRes.guardHits)
              'Guarded path modified: $h',
          ];
          buildFeedback = failureNotes;
          finishNode(
            GraphNode.verify,
            NodeStatus.failed,
            '${failureNotes.length} check(s) failed',
          );
          continue;
        }
        finishNode(
          GraphNode.verify,
          NodeStatus.passed,
          '${verifyRes.results.length} command(s) passed, 0 guard hits',
        );

        final diffText = dryRun
            ? '(mock diff for #${issue.number})'
            : await worktrees.diff(wtPath, baseRef: baseBranchEffective);
        lastDiffText = diffText;

        startNode(GraphNode.codeReview, iteration: i);
        final codeVerdict = await _reviewCode(
          run: run,
          brief: brief,
          diffText: diffText,
          verifyResults: verifyRes.results,
          iteration: i,
          emit: emit,
          log: log,
          cancelToken: cancelToken,
        );
        run.reviews.add(codeVerdict);
        if (codeVerdict.approved) {
          buildPassed = true;
          finishNode(GraphNode.codeReview, NodeStatus.passed, codeVerdict.summary);
          break;
        }
        buildFeedback = codeVerdict.findings.isEmpty
            ? [codeVerdict.summary]
            : codeVerdict.findings;
        finishNode(
          GraphNode.codeReview,
          NodeStatus.failed,
          'Rejected (${buildFeedback.length} finding(s)): ${codeVerdict.summary}',
        );
        for (final finding in buildFeedback) {
          log('  - $finding');
        }
      }

      if (!buildPassed) {
        return _finish(
          run,
          RunOutcome.held,
          'build-loop-cap',
          emit,
        );
      }

      // 4. Open PR (single or stacked)
      final List<PrRecord> prs;
      if (resumeAt.index > GraphNode.openPr.index && run.prs.isNotEmpty) {
        prs = List<PrRecord>.from(run.prs);
      } else {
        startNode(GraphNode.openPr);
        prs = await _openPrs(
          run: run,
          issue: issue,
          brief: brief,
          plan: plan,
          repo: resolvedRepo,
        );
        run.prs.addAll(prs);
        finishNode(
          GraphNode.openPr,
          NodeStatus.passed,
          'Opened ${prs.length} PR(s): ${prs.map((p) => '#${p.number}').join(', ')}',
        );
      }

      // 5. PR Review
      startNode(GraphNode.prReview);
      final prDiff = lastDiffText.isNotEmpty
          ? lastDiffText
          : (dryRun
              ? '(mock diff for #${issue.number})'
              : await worktrees.diff(wtPath, baseRef: baseBranchEffective));
      final prVerdict = await _reviewPrs(
        run: run,
        brief: brief,
        prs: prs,
        diffText: prDiff,
        verifyResults: run.verifyResults,
        emit: emit,
        log: log,
        cancelToken: cancelToken,
      );
      run.reviews.add(prVerdict);
      await _postPrReviewComments(
        prs: prs,
        verdict: prVerdict,
        repo: resolvedRepo,
        log: log,
      );
      finishNode(
        GraphNode.prReview,
        prVerdict.approved ? NodeStatus.passed : NodeStatus.failed,
        prVerdict.summary,
      );
      if (!prVerdict.approved) {
        return _finish(run, RunOutcome.held, 'pr-review-rejected', emit);
      }

      // 6. Awaiting Human Approval
      run.currentNode = GraphNode.awaitApproval;
      run.nodeStatuses[GraphNode.awaitApproval] = NodeStatus.waiting;
      if (resuming && run.stackId != null) {
        await cascadeRebaseDownstream(run, onLog: log);
      }
      return _finish(
        run,
        RunOutcome.awaitingApproval,
        'ready-for-human-approval',
        emit,
      );
    } on AskHumanPauseException catch (pause) {
      run.pendingQuestion = pause.question;
      final node = pause.question.node;
      run.currentNode = node;
      run.nodeStatuses[node] = NodeStatus.waiting;
      log('⏸ Waiting for human reply (${node.label}): ${pause.question.message}');
      return _finish(
        run,
        RunOutcome.awaitingInput,
        'awaiting-human-input',
        emit,
      );
    } catch (e) {
      log('✗ Error: $e');
      if (run.currentNode != null &&
          run.nodeStatuses[run.currentNode!] == NodeStatus.running) {
        run.nodeStatuses[run.currentNode!] = NodeStatus.failed;
      }
      return _finish(run, RunOutcome.failed, e.toString(), emit);
    }
  }

  /// Records a human answer to a run currently paused with [RunOutcome.awaitingInput].
  ///
  /// Throws [StateError] if [run] is not awaiting human input.
  PendingQuestion replyToRun(FactoryRun run, String answer) {
    final pending = run.pendingQuestion;
    if (run.outcome != RunOutcome.awaitingInput || pending == null) {
      throw StateError(
        'Run ${run.runId} is ${run.outcome.name}, not awaitingInput.',
      );
    }
    final trimmed = answer.trim();
    final answered = pending.copyWith(
      answer: trimmed,
      answeredAt: DateTime.now(),
    );
    chatStore.recordAnswer(
      issueNumber: run.issueNumber,
      questionId: pending.id,
      answer: trimmed,
      runId: run.runId,
    );
    run.answeredQuestions.add(answered);
    run.pendingQuestion = null;
    run.log('↩ Human replied: $trimmed');
    _persistSafe(run);
    return answered;
  }

  String _formatHumanAnswers(FactoryRun run, GraphNode node) {
    final answers = run.answeredQuestions
        .where((q) => q.node == node && q.isAnswered)
        .toList();
    if (answers.isEmpty) return '';
    final buf = StringBuffer('\n\nHuman Direction (from previous questions):\n');
    for (final q in answers) {
      buf
        ..writeln('- Q (${q.role}): ${q.message}')
        ..writeln('  A (human): ${q.answer}');
    }
    return buf.toString();
  }

  Future<String> _handleMessagingTool({
    required FactoryRun run,
    required GraphNode node,
    required AgentRole role,
    required ToolCall call,
    required void Function(RunEvent event) emit,
    required void Function(String) log,
  }) async {
    if (!HumanMessagingTools.isAllowedFor(role)) {
      return 'Error: role ${role.key} is not permitted to use ${call.name}.';
    }
    final message = (call.arguments['message'] ?? '').toString().trim();
    if (message.isEmpty) {
      return 'Error: "message" is required for ${call.name}.';
    }

    if (call.name == HumanMessagingTools.notifyToolName) {
      if (run.notifiesCount >= config.maxNotifiesPerRun) {
        return 'Notification limit reached (${config.maxNotifiesPerRun} per run). '
            'Continue executing without sending more notifications.';
      }
      final severity = (call.arguments['severity'] ?? 'info').toString();
      run.notifiesCount++;
      chatStore.append(
        AgentChatMessage(
          id: 'notify-${DateTime.now().microsecondsSinceEpoch}',
          issueNumber: run.issueNumber,
          runId: run.runId,
          sender: role.displayName,
          text: message,
          kind: MessageKind.notify,
          createdAt: DateTime.now(),
          unread: true,
          severity: severity,
        ),
      );
      emit(
        AgentMessageEvent(
          runId: run.runId,
          issueNumber: run.issueNumber,
          role: role.displayName,
          message: message,
          isQuestion: false,
          severity: severity,
        ),
      );
      log('💬 ${role.displayName} ($severity): $message');
      _persistSafe(run);
      return 'Notification delivered to human. Continue your work.';
    }

    // ask_human
    if (run.asksCount >= config.maxAsksPerRun) {
      return 'Question limit reached (${config.maxAsksPerRun} per run). '
          'Proceed with your best judgment instead of asking again.';
    }
    final rawOptions = call.arguments['options'];
    final options = rawOptions is List
        ? rawOptions
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    final questionId = 'q-${run.runId}-${DateTime.now().microsecondsSinceEpoch}';
    final question = PendingQuestion(
      id: questionId,
      node: node,
      role: role.displayName,
      message: message,
      options: options,
      askedAt: DateTime.now(),
    );
    run.asksCount++;
    chatStore.append(
      AgentChatMessage(
        id: questionId,
        issueNumber: run.issueNumber,
        runId: run.runId,
        sender: role.displayName,
        text: message,
        kind: MessageKind.ask,
        createdAt: question.askedAt,
        unread: true,
        questionId: questionId,
        options: options,
      ),
    );
    emit(
      AgentMessageEvent(
        runId: run.runId,
        issueNumber: run.issueNumber,
        role: role.displayName,
        message: message,
        isQuestion: true,
        questionId: questionId,
        options: options,
      ),
    );
    _persistSafe(run);
    throw AskHumanPauseException(question);
  }

  Future<String> _completeWithMessagingTools({
    required FactoryRun run,
    required GraphNode node,
    required AgentRole role,
    required String systemPrompt,
    required String userPrompt,
    required void Function(RunEvent event) emit,
    required void Function(String) log,
    RunCancelToken? cancelToken,
  }) async {
    final agentsMd = _loadRunAgentsMd(run.worktreePath);
    final effectiveSystemPrompt = appendRepoInstructions(systemPrompt, agentsMd);
    final fullPrompt = '$userPrompt${_formatHumanAnswers(run, node)}';
    if (dryRun || llm.isMock) {
      final res = await llm.complete(
        role: role,
        jsonMode: true,
        messages: [
          LlmMessage.system(effectiveSystemPrompt),
          LlmMessage.user(fullPrompt),
        ],
      );
      return res.content;
    }

    final workspaceTools = WorkspaceTools(
      worktreePath: run.worktreePath,
      guardedPaths: GuardedPaths(config.guardedPaths),
      commandTimeout: Duration(seconds: config.commandTimeoutSeconds),
      cancel: cancelToken?.onCancel,
    );
    final messages = <LlmMessage>[
      LlmMessage.system(effectiveSystemPrompt),
      LlmMessage.user(fullPrompt),
    ];
    final loopRes = await runToolLoop(
      llm: llm,
      role: role,
      messages: messages,
      tools: [
        ...WorkspaceTools.readOnlyTools,
        ...HumanMessagingTools.all,
      ],
      maxTurns: _maxReadOnlyTurns,
      isCancelled: () => cancelToken?.isCancelled == true,
      onToolCall: (call) {
        if (HumanMessagingTools.isMessagingTool(call.name)) {
          return _handleMessagingTool(
            run: run,
            node: node,
            role: role,
            call: call,
            emit: emit,
            log: log,
          );
        }
        log('  tool: ${call.name}');
        return workspaceTools.execute(call, role: role);
      },
    );
    if (loopRes.hitTurnLimit) {
      messages.add(
        LlmMessage.user(
          'You have reached the read-only tool turn limit ($_maxReadOnlyTurns). '
          'Do not call more tools. Respond now with the required JSON object based on what you have already read.',
        ),
      );
      final finalRes = await llm.complete(
        role: role,
        jsonMode: true,
        messages: messages,
      );
      return finalRes.content;
    }
    return loopRes.content;
  }

  Future<IssueBrief> _reviewIssue(
    FactoryRun run,
    GitHubIssue issue, {
    required void Function(RunEvent event) emit,
    required void Function(String) log,
    RunCancelToken? cancelToken,
  }) async {
    final content = await _completeWithMessagingTools(
      run: run,
      node: GraphNode.issueReview,
      role: AgentRole.issueReviewer,
      systemPrompt: _systemPromptFor(AgentRole.issueReviewer),
      userPrompt: _formatIssue(issue),
      emit: emit,
      log: log,
      cancelToken: cancelToken,
    );
    return IssueBrief.fromJson(LlmClient.parseJsonObject(content));
  }

  Future<PlanSpec> _createPlan(
    FactoryRun run,
    GitHubIssue issue,
    IssueBrief brief, {
    List<String> feedback = const [],
    required void Function(RunEvent event) emit,
    required void Function(String) log,
    RunCancelToken? cancelToken,
  }) async {
    final prompt = StringBuffer()
      ..writeln(_formatIssue(issue))
      ..writeln()
      ..writeln('Scoped Brief:')
      ..writeln(jsonEncode(brief.toJson()));
    if (feedback.isNotEmpty) {
      prompt
        ..writeln()
        ..writeln('Address ALL previous plan review findings:')
        ..writeln(feedback.map((f) => '- $f').join('\n'));
    }
    final content = await _completeWithMessagingTools(
      run: run,
      node: GraphNode.plan,
      role: AgentRole.planner,
      systemPrompt: _systemPromptFor(AgentRole.planner),
      userPrompt: prompt.toString(),
      emit: emit,
      log: log,
      cancelToken: cancelToken,
    );
    return PlanSpec.fromJson(LlmClient.parseJsonObject(content));
  }

  Future<ReviewVerdict> _reviewPlan(
    FactoryRun run,
    IssueBrief brief,
    PlanSpec plan, {
    required int iteration,
    required void Function(RunEvent event) emit,
    required void Function(String) log,
    RunCancelToken? cancelToken,
  }) async {
    final content = await _completeWithMessagingTools(
      run: run,
      node: GraphNode.planReview,
      role: AgentRole.planReviewer,
      systemPrompt: _systemPromptFor(AgentRole.planReviewer),
      userPrompt:
          'Brief:\n${jsonEncode(brief.toJson())}\n\nPlan:\n${jsonEncode(plan.toJson())}',
      emit: emit,
      log: log,
      cancelToken: cancelToken,
    );
    final json = LlmClient.parseJsonObject(content);
    json['node'] = GraphNode.planReview.name;
    json['iteration'] = iteration;
    return ReviewVerdict.fromJson(json);
  }

  Future<String> _buildStackedSlices({
    required FactoryRun run,
    required GitHubIssue issue,
    required IssueBrief brief,
    required PlanSpec plan,
    required WorkspaceTools tools,
    required List<String> feedback,
    required void Function(String) log,
    RunCancelToken? cancelToken,
  }) async {
    for (var i = 0; i < plan.slices.length; i++) {
      if (cancelToken?.isCancelled == true) return 'Cancelled';
      final slice = plan.slices[i];
      final sliceBranch = '${run.branch}-${slice.id}';
      log('  slice ${i + 1}/${plan.slices.length}: ${slice.id} (${slice.title})');
      if (!dryRun) {
        await worktrees.createSliceBranch(run.worktreePath, sliceBranch);
      }
      final slicePlan = PlanSpec(
        summary: '${plan.summary}\nFocus ONLY on slice ${slice.id}: ${slice.title}.',
        slices: [slice],
        testStrategy: plan.testStrategy,
      );
      await _build(
        run: run,
        issue: issue,
        brief: brief,
        plan: slicePlan,
        tools: tools,
        feedback: feedback,
        emit: (_) {},
        log: log,
        cancelToken: cancelToken,
      );
      if (cancelToken?.isCancelled == true) return 'Cancelled';
      if (!dryRun) {
        await worktrees.commitAll(
          run.worktreePath,
          'feat(#${issue.number}): ${slice.title}',
        );
      }
    }
    return 'Built and committed ${plan.slices.length} stacked slice(s)';
  }

  Future<({String summary, bool hitTurnLimit})> _build({
    required FactoryRun run,
    required GitHubIssue issue,
    required IssueBrief brief,
    required PlanSpec plan,
    required WorkspaceTools tools,
    required List<String> feedback,
    required void Function(RunEvent event) emit,
    required void Function(String) log,
    RunCancelToken? cancelToken,
  }) async {
    final prompt = StringBuffer()
      ..writeln('Implement issue #${issue.number}: ${issue.title}')
      ..writeln()
      ..writeln('Acceptance Criteria:')
      ..writeln(brief.acceptanceCriteria.map((c) => '- $c').join('\n'))
      ..writeln()
      ..writeln('Approved Plan:')
      ..writeln(jsonEncode(plan.toJson()));
    if (feedback.isNotEmpty) {
      prompt
        ..writeln()
        ..writeln('Fix ALL findings from the previous verify/review loop:')
        ..writeln(feedback.map((f) => '- $f').join('\n'));
    }
    prompt.write(_formatHumanAnswers(run, GraphNode.build));

    final agentsMd = _loadRunAgentsMd(run.worktreePath);
    final messages = <LlmMessage>[
      LlmMessage.system(
        appendRepoInstructions(_systemPromptFor(AgentRole.builder), agentsMd),
      ),
      LlmMessage.user(prompt.toString()),
    ];

    if (dryRun) {
      final res = await llm.complete(
        role: AgentRole.builder,
        messages: messages,
      );
      return (summary: res.content.split('\n').first, hitTurnLimit: false);
    }

    final maxTurns = config.maxBuilderTurns;
    final builderTools = [
      ...WorkspaceTools.builderTools,
      ...HumanMessagingTools.all,
    ];
    final loopRes = await runToolLoop(
      llm: llm,
      role: AgentRole.builder,
      messages: messages,
      tools: builderTools,
      maxTurns: maxTurns,
      isCancelled: () => cancelToken?.isCancelled == true,
      onToolCall: (call) {
        if (HumanMessagingTools.isMessagingTool(call.name)) {
          return _handleMessagingTool(
            run: run,
            node: GraphNode.build,
            role: AgentRole.builder,
            call: call,
            emit: emit,
            log: log,
          );
        }
        log('  tool: ${call.name}');
        return tools.execute(call, role: AgentRole.builder);
      },
    );
    if (loopRes.cancelled) {
      return (summary: 'Cancelled', hitTurnLimit: false);
    }
    if (loopRes.hitTurnLimit) {
      return (
        summary: 'Reached max builder tool turns ($maxTurns)',
        hitTurnLimit: true,
      );
    }
    return (
      summary: loopRes.content.isEmpty
          ? 'Build step finished'
          : _firstLine(loopRes.content),
      hitTurnLimit: false,
    );
  }

  Future<({List<VerifyResult> results, List<String> guardHits, bool allPassed})>
      _verify(
    String wtPath,
    GuardedPaths guarded, {
    Future<void>? cancel,
  }) async {
    if (dryRun) {
      return (
        results: const [
          VerifyResult(
            command: 'mock-verify',
            exitCode: 0,
            output: 'All mock checks passed',
          ),
        ],
        guardHits: const <String>[],
        allPassed: true,
      );
    }

    final changed = await worktrees.changedFiles(wtPath);
    final hits = guarded.findHits(changed);

    final results = <VerifyResult>[];
    final verifyTimeout = Duration(seconds: config.commandTimeoutSeconds);
    for (final cmd in config.verify) {
      final proc = await WorkspaceTools.runShellCommand(
        cmd,
        workingDirectory: wtPath,
        timeout: verifyTimeout,
        cancel: cancel,
      );
      final combined = '${proc.stdout}${proc.stderr}'.trim();
      final output = proc.timedOut
          ? 'Command timed out after ${verifyTimeout.inSeconds}s: $cmd'
              '${combined.isEmpty ? '' : '\n$combined'}'
          : combined;
      results.add(
        VerifyResult(
          command: cmd,
          exitCode: proc.exitCode,
          output: output,
        ),
      );
    }

    final allPassed = hits.isEmpty && results.every((r) => r.passed);
    return (results: results, guardHits: hits, allPassed: allPassed);
  }

  Future<ReviewVerdict> _reviewCode({
    required FactoryRun run,
    required IssueBrief brief,
    required String diffText,
    required List<VerifyResult> verifyResults,
    required int iteration,
    required void Function(RunEvent event) emit,
    required void Function(String) log,
    RunCancelToken? cancelToken,
  }) async {
    final truncatedDiff =
        diffText.length > 16000 ? '${diffText.substring(0, 16000)}\n...(truncated)' : diffText;
    final content = await _completeWithMessagingTools(
      run: run,
      node: GraphNode.codeReview,
      role: AgentRole.codeReviewer,
      systemPrompt: _systemPromptFor(AgentRole.codeReviewer),
      userPrompt:
          'Acceptance Criteria:\n${brief.acceptanceCriteria.join('\n')}\n\n'
          'Verify Results:\n${jsonEncode(verifyResults.map((v) => v.toJson()).toList())}\n\n'
          'Diff:\n$truncatedDiff',
      emit: emit,
      log: log,
      cancelToken: cancelToken,
    );
    final json = LlmClient.parseJsonObject(content);
    json['node'] = GraphNode.codeReview.name;
    json['iteration'] = iteration;
    return ReviewVerdict.fromJson(json);
  }

  Future<List<PrRecord>> _openPrs({
    required FactoryRun run,
    required GitHubIssue issue,
    required IssueBrief brief,
    required PlanSpec plan,
    required String repo,
  }) async {
    final prs = <PrRecord>[];
    final bodyBase = StringBuffer()
      ..writeln('Closes #${issue.number}')
      ..writeln()
      ..writeln('### Summary')
      ..writeln(brief.summary)
      ..writeln()
      ..writeln('### Acceptance Criteria')
      ..writeln(brief.acceptanceCriteria.map((c) => '- [x] $c').join('\n'))
      ..writeln()
      ..writeln('_Opened by Foundry run `${run.runId}`._');

    if (run.stackId == null &&
        config.prMode == PrMode.stacked &&
        plan.slices.length > 1) {
      var parentBranch = run.baseBranch;
      for (var i = 0; i < plan.slices.length; i++) {
        final slice = plan.slices[i];
        final sliceBranch = '${run.branch}-${slice.id}';
        if (!dryRun) {
          // Commit any fixes applied during a retry loop onto the top slice branch.
          if (i == plan.slices.length - 1) {
            await worktrees.commitAll(
              run.worktreePath,
              'fix(#${issue.number}): apply review fixes',
            );
          }
          await worktrees.push(run.worktreePath, sliceBranch);
        }
        final pr = await github.createPullRequest(
          title: '[${i + 1}/${plan.slices.length}] ${slice.title} (#${issue.number})',
          body: '$bodyBase\n\n**Stack slice:** `${slice.id}`\n${slice.description}',
          headBranch: sliceBranch,
          baseBranch: parentBranch,
          repo: repo,
        );
        prs.add(pr);
        parentBranch = sliceBranch;
      }
      return prs;
    }

    if (!dryRun) {
      await worktrees.commitAll(
        run.worktreePath,
        'feat(#${issue.number}): ${issue.title}',
      );
      await worktrees.push(run.worktreePath, run.branch);
    }

    final pr = await github.createPullRequest(
      title: '${issue.title} (#${issue.number})',
      body: bodyBase.toString(),
      headBranch: run.branch,
      baseBranch: run.baseBranch,
      repo: repo,
    );
    prs.add(pr);
    return prs;
  }

  Future<ReviewVerdict> _reviewPrs({
    required FactoryRun run,
    required IssueBrief brief,
    required List<PrRecord> prs,
    required String diffText,
    required List<VerifyResult> verifyResults,
    required void Function(RunEvent event) emit,
    required void Function(String) log,
    RunCancelToken? cancelToken,
  }) async {
    final trimmedDiff = diffText.length > 16000
        ? '${diffText.substring(0, 16000)}\n... (diff truncated)'
        : diffText;
    final verifySummary = verifyResults.isEmpty
        ? '(no verify commands configured)'
        : verifyResults.map((v) => '- ${v.command}: exit ${v.exitCode}').join('\n');
    final content = await _completeWithMessagingTools(
      run: run,
      node: GraphNode.prReview,
      role: AgentRole.prReviewer,
      systemPrompt: _systemPromptFor(AgentRole.prReviewer),
      userPrompt:
          'Acceptance Criteria:\n${brief.acceptanceCriteria.join('\n')}\n\n'
          'Pull Requests:\n${jsonEncode(prs.map((p) => p.toJson()).toList())}\n\n'
          'Verify Results:\n$verifySummary\n\n'
          'Git Diff:\n$trimmedDiff',
      emit: emit,
      log: log,
      cancelToken: cancelToken,
    );
    final json = LlmClient.parseJsonObject(content);
    json['node'] = GraphNode.prReview.name;
    json['iteration'] = 1;
    return ReviewVerdict.fromJson(json);
  }

  FactoryRun _finish(
    FactoryRun run,
    RunOutcome outcome,
    String reason,
    void Function(RunEvent event) emit,
  ) {
    run.outcome = outcome;
    run.reason = reason;
    if (outcome == RunOutcome.awaitingPlanApproval) {
      // Paused at the plan-approval gate: not completed, still at planReview.
      run.completedAt = null;
      run.currentNode = GraphNode.planReview;
      run.nodeStatuses[GraphNode.planReview] = NodeStatus.waiting;
    } else {
      run.completedAt = DateTime.now();
    }
    _persistSafe(run);
    emit(RunFinishedEvent(runId: run.runId, run: run));
    return run;
  }

  /// Approves the plan of a run paused at the plan-approval gate.
  ///
  /// This is a synchronous state transition only; it does not execute the
  /// build. On success the run is marked [RunOutcome.held] at
  /// [GraphNode.build] with `planApproved` set, ready for a resume.
  ///
  /// Throws [EngineCommandError] with precedence `not_found` >
  /// `gate_disabled` > `invalid_state` (any outcome other than
  /// [RunOutcome.awaitingPlanApproval], including queued/running/terminal
  /// and already-approved runs). Invalid calls leave persisted JSON
  /// unchanged.
  FactoryRun approvePlan(
    String runId, {
    void Function(RunEvent event)? onEvent,
  }) {
    final run = runStore.load(runId);
    if (run == null) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.notFound,
        runId: runId,
      );
    }
    if (!config.planApprovalGateEnabled) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.gateDisabled,
        runId: runId,
        currentState: run.outcome.name,
      );
    }
    if (run.outcome != RunOutcome.awaitingPlanApproval) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.invalidState,
        runId: runId,
        currentState: run.outcome.name,
      );
    }
    run.planApproved = true;
    run.nodeStatuses[GraphNode.planReview] = NodeStatus.passed;
    run.currentNode = GraphNode.build;
    run.outcome = RunOutcome.held;
    run.reason = 'plan-approved';
    run.completedAt = null;
    run.log('✓ Plan approved by human.');
    // Sync command: persist unconditionally (unlike _persistSafe, which
    // suppresses writes in dryRun) so the transition survives reload.
    runStore.save(run);
    onEvent?.call(
      NodeCompletedEvent(
        runId: run.runId,
        node: GraphNode.planReview,
        status: NodeStatus.passed,
        message: 'Plan approved by human.',
      ),
    );
    onEvent?.call(LogEvent(runId: run.runId, message: '✓ Plan approved by human.'));
    return run;
  }

  /// Returns all runs in [stackId] ordered bottom-up (root first).
  List<FactoryRun> stackRuns(String stackId) {
    final members = runStore
        .listAll()
        .where((r) => r.stackId == stackId)
        .toList();
    if (members.length <= 1) return members;

    final byId = {for (final r in members) r.runId: r};
    final childrenByParent = <String, List<FactoryRun>>{};
    final roots = <FactoryRun>[];
    for (final r in members) {
      final pid = r.parentRunId;
      if (pid == null || !byId.containsKey(pid)) {
        roots.add(r);
      } else {
        childrenByParent.putIfAbsent(pid, () => []).add(r);
      }
    }

    final ordered = <FactoryRun>[];
    final visited = <String>{};
    void visit(FactoryRun r) {
      if (!visited.add(r.runId)) return;
      ordered.add(r);
      final children = childrenByParent[r.runId] ?? const [];
      for (final c in children) {
        visit(c);
      }
    }

    for (final root in roots) {
      visit(root);
    }
    for (final r in members) {
      visit(r);
    }
    return ordered;
  }

  /// Finds the immediate downstream child run in the same stack, if any.
  FactoryRun? immediateChildOf(FactoryRun parent) {
    final stackId = parent.stackId;
    if (stackId == null || stackId.isEmpty) return null;
    return runStore
        .listAll()
        .where((r) => r.stackId == stackId && r.parentRunId == parent.runId)
        .firstOrNull;
  }

  /// Automatically rebases downstream stack branch(es) onto [updatedParent]'s
  /// updated branch and re-runs `verify` when the parent pushes new commits.
  Future<void> cascadeRebaseDownstream(
    FactoryRun updatedParent, {
    void Function(String message)? onLog,
  }) async {
    var parent = updatedParent;
    while (true) {
      final child = immediateChildOf(parent);
      if (child == null) break;
      if (child.outcome == RunOutcome.queued) {
        child.baseBranch = parent.branch;
        runStore.save(child);
        parent = child;
        continue;
      }
      if (child.worktreePath.isEmpty) break;
      onLog?.call(
        '↻ Rebasing downstream #${child.issueNumber} (${child.branch}) onto ${parent.branch}...',
      );
      if (!dryRun) {
        await worktrees.rebaseOnto(
          child.worktreePath,
          branch: child.branch,
          newBase: parent.branch,
        );
        await worktrees.pushForceWithLease(child.worktreePath, child.branch);
      }
      final verifyOut = await _verify(
        child.worktreePath,
        GuardedPaths(config.guardedPaths),
      );
      child.verifyResults = verifyOut.results;
      child.guardHits = verifyOut.guardHits;
      child.log('↻ Rebased onto updated parent ${parent.branch} and re-ran verify.');
      runStore.save(child);
      if (!verifyOut.allPassed) {
        throw StateError(
          'Downstream #${child.issueNumber} (${child.runId}) failed verify after rebase onto ${parent.branch}.',
        );
      }
      parent = child;
    }
  }

  /// Approves a run awaiting approval, optionally merging PR(s) and cleaning up.
  ///
  /// When merging a PR that has a downstream child in the same stack, retargets
  /// the child PR's base branch to [run.baseBranch] and rebases the child branch.
  ///
  /// Throws [StateError] if [run] is not currently [RunOutcome.awaitingApproval].
  /// Pauses or resumes merging at the merge gate for [runId].
  ///
  /// Succeeds only before/at the merge gate: the run must be
  /// [RunOutcome.awaitingApproval] or [RunOutcome.held] with at least one
  /// PR. A repeated call with the same [paused] value is an idempotent
  /// no-op (no save, no event). Otherwise the flag is persisted and a
  /// [WaitStateChangedEvent] is emitted (`merge_paused` on pause, `none`
  /// on resume).
  ///
  /// Throws [EngineCommandError] with precedence `not_found` >
  /// `invalid_state`; invalid calls leave persisted JSON unchanged.
  FactoryRun pauseMerge(
    String runId,
    bool paused, {
    void Function(RunEvent event)? onEvent,
  }) {
    final run = runStore.load(runId);
    if (run == null) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.notFound,
        runId: runId,
      );
    }
    final atMergeGate = (run.outcome == RunOutcome.awaitingApproval ||
            run.outcome == RunOutcome.held) &&
        run.prs.isNotEmpty;
    if (!atMergeGate) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.invalidState,
        runId: runId,
        currentState: run.outcome.name,
      );
    }
    if (run.mergePaused == paused) {
      return run;
    }
    final previous = run.mergePaused
        ? WaitState.mergePaused
        : WaitState.none;
    run.mergePaused = paused;
    run.log(paused ? '⏸ Merge paused.' : '▶ Merge resumed.');
    // Sync command: persist unconditionally (see approvePlan).
    runStore.save(run);
    onEvent?.call(
      WaitStateChangedEvent(
        runId: run.runId,
        waitState: paused ? WaitState.mergePaused : WaitState.none,
        previousWaitState: previous,
      ),
    );
    return run;
  }

  Future<void> approveRun(
    FactoryRun run, {
    bool merge = false,
    String mergeMethod = 'squash',
    bool deleteBranch = false,
    bool cleanupWorktree = false,
  }) async {
    if (run.outcome != RunOutcome.awaitingApproval) {
      throw StateError(
        'Run ${run.runId} is ${run.outcome.name}, not awaitingApproval.',
      );
    }
    if (merge) {
      // The persisted snapshot is the source of truth for the merge pause:
      // a stale in-memory object must not bypass a persisted pause.
      final reloaded = runStore.load(run.runId);
      if (reloaded?.mergePaused ?? run.mergePaused) {
        throw EngineCommandError(
          code: EngineCommandErrorCode.mergePaused,
          runId: run.runId,
          currentState: reloaded?.outcome.name ?? run.outcome.name,
        );
      }
    }
    if (merge && run.prs.isNotEmpty) {
      for (final pr in run.prs) {
        await github.mergePullRequest(
          pr.number,
          repo: run.repo,
          method: mergeMethod,
          deleteBranch: deleteBranch,
        );
        run.log('Merged PR #${pr.number} ($mergeMethod).');
      }
      final child = immediateChildOf(run);
      if (child != null) {
        await _retargetAndRebaseChild(
          child,
          oldBase: run.branch,
          newBase: run.baseBranch,
        );
      }
    }
    run.outcome = RunOutcome.approved;
    run.nodeStatuses[GraphNode.awaitApproval] = NodeStatus.passed;
    run.log(merge ? 'Approved and merged run ${run.runId}.' : 'Approved run ${run.runId}.');

    // Auto-prune approved runs (worktree, local branch, and JSON snapshot).
    await deleteRun(run, deleteBranch: true);
  }

  /// Merges all runs in the stack containing [anyRunInStack] bottom-up.
  Future<List<FactoryRun>> mergeStack(
    FactoryRun anyRunInStack, {
    String mergeMethod = 'squash',
    bool deleteBranch = false,
  }) async {
    final stackId = anyRunInStack.stackId;
    if (stackId == null || stackId.isEmpty) {
      await approveRun(
        anyRunInStack,
        merge: true,
        mergeMethod: mergeMethod,
        deleteBranch: deleteBranch,
      );
      return [anyRunInStack];
    }
    final ordered = stackRuns(stackId);
    // Pre-scan every target run from the store before merging any PR, so a
    // paused member blocks the whole stack with no merges performed.
    for (final member in ordered) {
      if (member.outcome == RunOutcome.approved) continue;
      final reloaded = runStore.load(member.runId);
      if (reloaded?.mergePaused ?? member.mergePaused) {
        throw EngineCommandError(
          code: EngineCommandErrorCode.mergePaused,
          runId: member.runId,
          currentState: reloaded?.outcome.name ?? member.outcome.name,
        );
      }
    }
    final merged = <FactoryRun>[];
    for (final member in ordered) {
      if (member.outcome == RunOutcome.approved) continue;
      if (member.outcome != RunOutcome.awaitingApproval) {
        throw StateError(
          'Cannot merge stack $stackId: run ${member.runId} (#${member.issueNumber}) is ${member.outcome.name}, not awaitingApproval.',
        );
      }
      await approveRun(
        member,
        merge: true,
        mergeMethod: mergeMethod,
        deleteBranch: deleteBranch,
      );
      merged.add(member);
    }
    return merged;
  }

  Future<void> _retargetAndRebaseChild(
    FactoryRun child, {
    required String oldBase,
    required String newBase,
  }) async {
    for (var i = 0; i < child.prs.length; i++) {
      final pr = child.prs[i];
      await github.updatePullRequestBase(
        pr.number,
        baseBranch: newBase,
        repo: child.repo,
      );
      child.prs[i] = pr.copyWith(baseBranch: newBase);
    }
    if (!dryRun && child.worktreePath.isNotEmpty) {
      await worktrees.rebaseOnto(
        child.worktreePath,
        branch: child.branch,
        oldBase: oldBase,
        newBase: newBase,
      );
      await worktrees.pushForceWithLease(child.worktreePath, child.branch);
    }
    child.baseBranch = newBase;
    child.parentRunId = null;
    child.parentIssueNumber = null;
    child.log('Retargeted PR base to $newBase and rebased ${child.branch}.');
    runStore.save(child);
  }

  /// Best-effort auto-prune of older non-running attempts for [issueNumber].
  Future<void> _pruneSupersededRuns(
    int issueNumber, {
    required String keepRunId,
  }) async {
    final existing = runStore.listAll();
    for (final candidate in existing) {
      if (candidate.issueNumber != issueNumber) continue;
      if (candidate.runId == keepRunId) continue;
      if (candidate.outcome == RunOutcome.running) continue;
      try {
        await deleteRun(candidate, deleteBranch: true);
      } catch (_) {
        // Best-effort cleanup; do not block starting the new run.
      }
    }
  }

  /// Requests changes on a paused run, sending it back along a rework
  /// back-edge.
  ///
  /// Requires non-empty [feedback] and a paused/awaiting state
  /// ([RunOutcome.awaitingApproval], [RunOutcome.held],
  /// [RunOutcome.awaitingInput], or [RunOutcome.awaitingPlanApproval]).
  /// The run becomes [RunOutcome.held] at [GraphNode.plan] when the plan is
  /// not yet approved, or at [GraphNode.build] otherwise; node statuses
  /// from the target onward are reset to pending while upstream passed
  /// artifacts (issue brief, and plan when re-building) are preserved. A
  /// [ReworkRecord] is appended to `reworkHistory` and a
  /// [ReworkBackEdgeEvent] is emitted — no `NodeCompletedEvent` passed is
  /// emitted for the target or downstream nodes.
  ///
  /// Throws [EngineCommandError] with precedence `not_found` >
  /// `invalid_state` > `empty_feedback`; invalid calls leave persisted
  /// JSON unchanged.
  FactoryRun requestChanges(
    String runId,
    String feedback, {
    void Function(RunEvent event)? onEvent,
  }) {
    final run = runStore.load(runId);
    if (run == null) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.notFound,
        runId: runId,
      );
    }
    const allowed = {
      RunOutcome.awaitingApproval,
      RunOutcome.held,
      RunOutcome.awaitingInput,
      RunOutcome.awaitingPlanApproval,
    };
    if (!allowed.contains(run.outcome)) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.invalidState,
        runId: runId,
        currentState: run.outcome.name,
      );
    }
    final trimmed = feedback.trim();
    if (trimmed.isEmpty) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.emptyFeedback,
        runId: runId,
        currentState: run.outcome.name,
      );
    }
    final fromNode = run.currentNode;
    final target = run.planApproved ? GraphNode.build : GraphNode.plan;
    for (final node in GraphNode.values) {
      if (node.index >= target.index) {
        run.nodeStatuses[node] = NodeStatus.pending;
      }
    }
    run.currentNode = target;
    run.outcome = RunOutcome.held;
    run.reason = 'changes-requested';
    run.completedAt = null;
    run.reworkHistory.add(
      ReworkRecord(
        fromNode: fromNode,
        toNode: target,
        feedback: trimmed,
        requestedAt: DateTime.now(),
      ),
    );
    run.log('↩ Changes requested: $trimmed');
    // Sync command: persist unconditionally (see approvePlan).
    runStore.save(run);
    onEvent?.call(
      ReworkBackEdgeEvent(
        runId: run.runId,
        fromNode: fromNode,
        toNode: target,
        feedback: trimmed,
      ),
    );
    return run;
  }

  /// Retries a single [stage] of a persisted resumable run (the
  /// `retry_stage` command).
  ///
  /// Succeeds only for a persisted [RunOutcome.held] or
  /// [RunOutcome.failed] run whose target stage is the failed or current
  /// stage. The run is resumed via the existing [run] path with
  /// `resumeAtOverride` forced to [stage], so passed upstream nodes are
  /// not re-run and persisted artifacts (issue brief, plan, reviews,
  /// verify results, PRs, logs, loop counts, `mergePaused`,
  /// `planApproved`, and rework history) are preserved.
  ///
  /// This method does not reserve [RunScheduler] slots; scheduler
  /// callers should use `enqueue(resumeFrom:)` instead.
  ///
  /// Throws [EngineCommandError] with precedence `not_found` >
  /// `invalid_state` (outcome not held/failed) > `invalid_stage`
  /// (passed, pending, skipped, or future stage); invalid calls leave
  /// persisted JSON unchanged.
  Future<FactoryRun> retryStage(
    String runId,
    GraphNode stage, {
    required GitHubIssue issue,
    String? repo,
    void Function(RunEvent event)? onEvent,
    RunCancelToken? cancelToken,
  }) async {
    final loaded = runStore.load(runId);
    if (loaded == null) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.notFound,
        runId: runId,
      );
    }
    if (loaded.outcome != RunOutcome.held &&
        loaded.outcome != RunOutcome.failed) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.invalidState,
        runId: runId,
        currentState: loaded.outcome.name,
      );
    }
    final status = loaded.nodeStatuses[stage] ?? NodeStatus.pending;
    final current = loaded.currentNode;
    final isFailed = status == NodeStatus.failed;
    final isCurrentFailedOrWaiting =
        current == stage &&
            (status == NodeStatus.failed ||
                status == NodeStatus.running ||
                status == NodeStatus.waiting);
    final notFuture = current == null || stage.index <= current.index;
    if (!isFailed && !isCurrentFailedOrWaiting) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.invalidStage,
        runId: runId,
        currentState: loaded.outcome.name,
      );
    }
    if (!notFuture) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.invalidStage,
        runId: runId,
        currentState: loaded.outcome.name,
      );
    }
    // Force the requested stage: run() honors resumeAtOverride over
    // determineResumeNode, and its reconstruction keeps every node before
    // the stage at its persisted status. Demote a running/waiting stage
    // to failed so the forced resume treats it as the failed step.
    loaded.currentNode = stage;
    if (status == NodeStatus.running || status == NodeStatus.waiting) {
      loaded.nodeStatuses[stage] = NodeStatus.failed;
    }
    return run(
      issue,
      repo: repo,
      onEvent: onEvent,
      cancelToken: cancelToken,
      resumeFrom: loaded,
      resumeAtOverride: stage,
    );
  }

  /// Marks a run awaiting approval as requesting changes.
  ///
  /// Throws [StateError] if [run] is not currently [RunOutcome.awaitingApproval].
  void rejectRun(FactoryRun run, {String? note}) {
    if (run.outcome != RunOutcome.awaitingApproval) {
      throw StateError(
        'Run ${run.runId} is ${run.outcome.name}, not awaitingApproval.',
      );
    }
    run.outcome = RunOutcome.changesRequested;
    run.nodeStatuses[GraphNode.awaitApproval] = NodeStatus.failed;
    run.log(note ?? 'Human requested changes on run ${run.runId}.');
    _persistSafe(run);
  }

  /// Marks a running or queued (or stale persisted) run as stopped by the user.
  ///
  /// Throws [StateError] if [run] is neither [RunOutcome.running] nor
  /// [RunOutcome.queued].
  void stopRun(FactoryRun run) {
    if (run.outcome != RunOutcome.running &&
        run.outcome != RunOutcome.queued) {
      throw StateError(
        'Run ${run.runId} is ${run.outcome.name}, not running or queued.',
      );
    }
    final wasQueued = run.outcome == RunOutcome.queued;
    run.outcome = RunOutcome.held;
    run.reason = 'cancelled-by-user';
    run.completedAt = DateTime.now();
    for (final entry in run.nodeStatuses.entries.toList()) {
      if (entry.value == NodeStatus.running) {
        run.nodeStatuses[entry.key] = NodeStatus.failed;
      }
    }
    run.currentNode = null;
    run.log(wasQueued ? '✗ Removed from queue by user.' : '✗ Cancelled by user.');
    _persistSafe(run);
  }

  /// Removes a run's isolated git worktree and optionally its local branch.
  ///
  /// Throws [StateError] if [run] is still [RunOutcome.running].
  Future<void> cleanRun(
    FactoryRun run, {
    bool deleteBranch = false,
  }) async {
    if (run.outcome == RunOutcome.running) {
      throw StateError('Cannot clean run ${run.runId} while it is running.');
    }
    if (!dryRun && run.worktreePath.isNotEmpty) {
      await worktrees.remove(run.worktreePath);
      run.log('Removed worktree ${run.worktreePath}.');
      if (deleteBranch && run.branch.isNotEmpty) {
        await worktrees.deleteBranch(run.branch);
        run.log('Deleted local branch ${run.branch}.');
      }
    }
    _persistSafe(run);
  }

  /// Cleans up a run's worktree (and optionally local branch) and deletes its
  /// persisted snapshot from `.foundry/runs/`.
  ///
  /// Throws [StateError] if [run] is still [RunOutcome.running].
  Future<void> deleteRun(
    FactoryRun run, {
    bool deleteBranch = true,
  }) async {
    if (run.outcome == RunOutcome.running) {
      throw StateError(
        'Cannot delete run ${run.runId} while it is running. Stop it first.',
      );
    }
    if (!dryRun) {
      if (run.worktreePath.isNotEmpty) {
        try {
          await worktrees.remove(run.worktreePath);
        } catch (_) {
          // Worktree may already be missing; proceed with deleting record.
        }
      }
      if (deleteBranch && run.branch.isNotEmpty) {
        try {
          await worktrees.deleteBranch(run.branch);
        } catch (_) {
          // Branch may already be deleted or uncreated.
        }
      }
    }
    runStore.delete(run.runId);
  }

  Future<void> _postPrReviewComments({
    required List<PrRecord> prs,
    required ReviewVerdict verdict,
    required String repo,
    required void Function(String) log,
  }) async {
    if (prs.isEmpty) return;
    final body = StringBuffer()
      ..writeln('### Foundry PR Review: ${verdict.approved ? 'APPROVED' : 'CHANGES REQUESTED'}')
      ..writeln()
      ..writeln(verdict.summary);
    if (verdict.findings.isNotEmpty) {
      body
        ..writeln()
        ..writeln('**Findings:**');
      for (final f in verdict.findings) {
        body.writeln('- $f');
      }
    }
    for (final pr in prs) {
      try {
        await github.commentOnPullRequest(pr.number, body.toString(), repo: repo);
        log('  commented on PR #${pr.number}');
      } catch (e) {
        log('  warning: failed to comment on PR #${pr.number}: $e');
      }
    }
  }

  void _persistSafe(FactoryRun run) {
    if (!dryRun) {
      runStore.save(run);
    }
  }

  static String _formatIssue(GitHubIssue issue) =>
      'Issue #${issue.number}: ${issue.title}\n'
      'Labels: ${issue.labels.join(', ')}\n\n'
      '${issue.body}';

  static String _firstLine(String text) =>
      text.split('\n').first.trim();

  static String _generateRunId(int issueNumber) {
    final now = DateTime.now();
    final ts =
        '${now.year}${_p2(now.month)}${_p2(now.day)}-${_p2(now.hour)}${_p2(now.minute)}${_p2(now.second)}';
    return 'issue-$issueNumber-$ts';
  }

  static String _p2(int v) => v.toString().padLeft(2, '0');
}
