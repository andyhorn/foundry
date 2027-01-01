import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../config/foundry_config.dart';
import '../github/github_client.dart';
import '../llm/llm_client.dart';
import '../llm/tool_loop.dart';
import '../models/factory_state.dart';
import '../models/issue.dart';
import '../tools/guarded_paths.dart';
import '../tools/workspace_tools.dart';
import 'agent_graph.dart';
import 'agent_role.dart';
import 'repo_instructions.dart';
import 'run_store.dart';

/// A single message shown in Foundry's Agent Chat pane.
class ChatMessage {
  const ChatMessage({
    required this.sender,
    required this.text,
    this.isTool = false,
  });

  /// One of `you`, `agent`, or `tool`.
  final String sender;
  final String text;
  final bool isTool;
}

/// Result of sending a message to [FactoryChatAgent].
class ChatReply {
  const ChatReply({
    required this.reply,
    this.toolNotes = const [],
    this.issuesMutated = false,
    this.runsMutated = false,
    this.retryIssueNumber,
    this.resumeRunId,
    this.stopRunId,
    this.createdRepo,
    this.configMutated = false,
  });

  final String reply;
  final List<String> toolNotes;
  final bool issuesMutated;
  final bool runsMutated;
  final int? retryIssueNumber;
  final String? resumeRunId;
  final String? stopRunId;
  final String? createdRepo;
  final bool configMutated;
}

/// Conversational agent for managing Foundry runs and GitHub issues.
class FactoryChatAgent {
  FactoryChatAgent({
    required this.llm,
    required this.github,
    required this.runStore,
    this.engine,
    this.repo,
  });

  final LlmClient llm;
  final GitHubClient github;
  final RunStore runStore;
  final AgentGraphEngine? engine;
  final String? repo;

  static const int _defaultMaxToolTurns = 25;

  static const String _systemPrompt = '''
You are Foundry's interactive assistant. Help the user discuss their software factory,
investigate and review GitHub issues against the repository, inspect recent runs, and
create, view, comment on, close, delete, or update GitHub issues.
Use the provided tools (including list_files and read_file for read-only codebase inspection)
whenever the user asks to examine an issue, check code, or inspect/manage issues or runs.
Keep replies concise, direct, and grounded in tool output.
''';

  static const List<ToolDefinition> tools = [
    ToolDefinition(
      name: 'init_git_repo',
      description:
          'Initialize a local git repository in the current workspace directory (idempotent: skips if .git already exists).',
      parameters: {
        'type': 'object',
        'properties': {
          'default_branch': {
            'type': 'string',
            'description': 'Default branch name (defaults to "main").',
          },
        },
      },
    ),
    ToolDefinition(
      name: 'create_github_repo',
      description:
          'Create a GitHub repository via gh and add it as a git remote without committing or pushing automatically (idempotent: skips if the remote already exists).',
      parameters: {
        'type': 'object',
        'properties': {
          'name': {
            'type': 'string',
            'description': 'Repository name (defaults to directory basename).',
          },
          'owner': {
            'type': 'string',
            'description': 'Optional GitHub owner or organization (defaults to personal account).',
          },
          'private': {
            'type': 'boolean',
            'description': 'Create a private repo instead of public (defaults to false).',
          },
          'description': {
            'type': 'string',
            'description': 'Optional GitHub repository description.',
          },
          'remote': {
            'type': 'string',
            'description': 'Git remote name (defaults to "origin").',
          },
        },
      },
    ),
    ToolDefinition(
      name: 'init_foundry_config',
      description:
          'Scaffold foundry.yaml using Foundry defaults and ensure .foundry/ is listed in .gitignore (idempotent: skips existing foundry.yaml unless force is true).',
      parameters: {
        'type': 'object',
        'properties': {
          'repo': {
            'type': 'string',
            'description': 'Optional owner/repo slug to write into foundry.yaml.',
          },
          'force': {
            'type': 'boolean',
            'description': 'Overwrite existing foundry.yaml (defaults to false).',
          },
        },
      },
    ),
    ToolDefinition(
      name: 'list_files',
      description:
          'List files inside the repository (read-only) to investigate an issue or area of code.',
      parameters: {
        'type': 'object',
        'properties': {
          'dir': {
            'type': 'string',
            'description': 'Relative subdirectory path (defaults to repo root).',
          },
        },
      },
    ),
    ToolDefinition(
      name: 'read_file',
      description:
          'Read the text contents of a repository file (read-only) to investigate an issue.',
      parameters: {
        'type': 'object',
        'properties': {
          'path': {'type': 'string', 'description': 'Relative file path.'},
        },
        'required': ['path'],
      },
    ),
    ToolDefinition(
      name: 'list_issues',
      description: 'List open GitHub issues in the repository.',
      parameters: {
        'type': 'object',
        'properties': {
          'limit': {'type': 'integer', 'description': 'Max issues to return.'},
        },
      },
    ),
    ToolDefinition(
      name: 'get_issue',
      description: 'Read a single GitHub issue by number.',
      parameters: {
        'type': 'object',
        'properties': {
          'number': {'type': 'integer', 'description': 'Issue number.'},
        },
        'required': ['number'],
      },
    ),
    ToolDefinition(
      name: 'create_issue',
      description: 'Create a new GitHub issue.',
      parameters: {
        'type': 'object',
        'properties': {
          'title': {'type': 'string', 'description': 'Issue title.'},
          'body': {'type': 'string', 'description': 'Issue body markdown.'},
          'labels': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'Optional labels.',
          },
        },
        'required': ['title', 'body'],
      },
    ),
    ToolDefinition(
      name: 'update_issue',
      description: 'Update an existing GitHub issue (title, body, labels, or comment).',
      parameters: {
        'type': 'object',
        'properties': {
          'number': {'type': 'integer', 'description': 'Issue number.'},
          'title': {'type': 'string', 'description': 'New title.'},
          'body': {'type': 'string', 'description': 'New body markdown.'},
          'add_labels': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'Labels to add.',
          },
          'comment': {'type': 'string', 'description': 'Optional comment to post.'},
        },
        'required': ['number'],
      },
    ),
    ToolDefinition(
      name: 'close_issue',
      description: 'Close a GitHub issue (safer than deleting).',
      parameters: {
        'type': 'object',
        'properties': {
          'number': {'type': 'integer', 'description': 'Issue number.'},
          'comment': {'type': 'string', 'description': 'Optional closing comment.'},
          'reason': {
            'type': 'string',
            'enum': ['completed', 'not planned'],
            'description': 'Optional close reason.',
          },
        },
        'required': ['number'],
      },
    ),
    ToolDefinition(
      name: 'delete_issue',
      description: 'Permanently delete a GitHub issue.',
      parameters: {
        'type': 'object',
        'properties': {
          'number': {'type': 'integer', 'description': 'Issue number.'},
        },
        'required': ['number'],
      },
    ),
    ToolDefinition(
      name: 'list_runs',
      description: 'List recorded Foundry runs and their outcomes and failure reasons.',
      parameters: {'type': 'object', 'properties': {}},
    ),
    ToolDefinition(
      name: 'get_run',
      description:
          'Inspect detailed status, failure reason, node statuses, PRs, verify results, reviews, and logs for a single Foundry run.',
      parameters: {
        'type': 'object',
        'properties': {
          'run_id': {
            'type': 'string',
            'description': 'The run ID (from list_runs).',
          },
        },
        'required': ['run_id'],
      },
    ),
    ToolDefinition(
      name: 'retry_run',
      description:
          'Resume a failed/stopped Foundry run from its failed step (default when run_id is provided), or start a fresh run for an issue.',
      parameters: {
        'type': 'object',
        'properties': {
          'run_id': {
            'type': 'string',
            'description': 'Run ID to resume or retry.',
          },
          'issue_number': {
            'type': 'integer',
            'description': 'GitHub issue number to start a new run for.',
          },
          'resume': {
            'type': 'boolean',
            'description':
                'When true (default for run_id), resume from the failed step instead of starting fresh.',
          },
        },
      },
    ),
    ToolDefinition(
      name: 'approve_run',
      description:
          'Approve a run that is awaitingApproval (optionally merging its PR(s) and cleaning up its worktree).',
      parameters: {
        'type': 'object',
        'properties': {
          'run_id': {'type': 'string', 'description': 'The run ID.'},
          'merge': {
            'type': 'boolean',
            'description': 'Merge opened PR(s) after approving.',
          },
          'delete_branch': {
            'type': 'boolean',
            'description': 'Delete branch after merging/cleaning.',
          },
          'cleanup': {
            'type': 'boolean',
            'description': 'Remove the run worktree after approving.',
          },
        },
        'required': ['run_id'],
      },
    ),
    ToolDefinition(
      name: 'reject_run',
      description:
          'Request changes on a run that is awaitingApproval (with an optional note).',
      parameters: {
        'type': 'object',
        'properties': {
          'run_id': {'type': 'string', 'description': 'The run ID.'},
          'note': {'type': 'string', 'description': 'Optional feedback note.'},
        },
        'required': ['run_id'],
      },
    ),
    ToolDefinition(
      name: 'stop_run',
      description: 'Stop/cancel a running Foundry workstream/run.',
      parameters: {
        'type': 'object',
        'properties': {
          'run_id': {
            'type': 'string',
            'description': 'The run ID to stop.',
          },
        },
        'required': ['run_id'],
      },
    ),
    ToolDefinition(
      name: 'clean_run',
      description:
          'Remove a run\'s isolated git worktree (and optionally its local branch).',
      parameters: {
        'type': 'object',
        'properties': {
          'run_id': {'type': 'string', 'description': 'The run ID.'},
          'delete_branch': {
            'type': 'boolean',
            'description': 'Also delete the local branch.',
          },
        },
        'required': ['run_id'],
      },
    ),
    ToolDefinition(
      name: 'delete_run',
      description:
          'Clean up a run\'s worktree (and local branch by default) and delete it from workstreams and history.',
      parameters: {
        'type': 'object',
        'properties': {
          'run_id': {'type': 'string', 'description': 'The run ID to delete.'},
          'delete_branch': {
            'type': 'boolean',
            'description': 'Also delete the local branch (defaults to true).',
          },
        },
        'required': ['run_id'],
      },
    ),
  ];

  /// Sends [history] (ending with the latest user message) and returns the reply.
  ///
  /// When [focusedIssue], [focusedTriage], or [focusedRun] is provided, it is
  /// included in the system prompt so the user can investigate and act without
  /// repeating IDs.
  Future<ChatReply> send(
    List<ChatMessage> history, {
    String? repoOverride,
    GitHubIssue? focusedIssue,
    TriageResult? focusedTriage,
    FactoryRun? focusedRun,
  }) async {
    final targetRepo = repoOverride ?? repo;

    if (llm.isMock) {
      final last = history.isNotEmpty ? history.last.text : '';
      final ctx = focusedIssue != null
          ? ' (viewing #${focusedIssue.number})'
          : focusedRun != null
              ? ' (viewing run ${focusedRun.runId})'
              : '';
      return ChatReply(
        reply:
            '[mock agent]$ctx Got "$last". In live mode I can inspect runs and create or update GitHub issues directly.',
      );
    }

    final basePrompt = engine?.config.promptFor('chat') ?? _systemPrompt;
    final systemBuf = StringBuffer(basePrompt);
    final guardedPaths = engine?.config.guardedPaths ?? const ['foundry.yaml'];
    systemBuf.write(
      '\nRepository guardrails:\n'
      '- Your codebase tools (list_files, read_file) are read-only; you cannot edit general repository source files.\n'
      '- For setting up a new directory, you have dedicated idempotent tools: init_git_repo, create_github_repo, and init_foundry_config.\n'
      '- create_github_repo creates a public repo by default (unless private is requested) and wires the remote without committing or pushing automatically.\n'
      '- Guarded paths (${guardedPaths.join(', ')}) cannot be modified by the Builder during a factory run either.\n'
      '- If a problem is in a guarded path (such as foundry.yaml), do NOT advise updating the issue for the next run to fix it — tell the user to fix it externally.\n'
      '- If a problem is missing or placeholder verification scripts in unguarded repo paths, recommend opening a separate GitHub issue instead of folding it into an unrelated issue.\n',
    );
    final agentsMd = loadAgentsMd(engine?.repoPath ?? runStore.repoPath);
    if (agentsMd != null) {
      systemBuf
        ..write('\n')
        ..write(appendRepoInstructions('', agentsMd).trimLeft());
    }
    if (focusedIssue != null) {
      systemBuf.write(
        '\nCurrently viewing Issue #${focusedIssue.number}: ${focusedIssue.title}\n'
        'Labels: ${focusedIssue.labels.isEmpty ? '(none)' : focusedIssue.labels.join(', ')}\n'
        'State: ${focusedIssue.state}\n'
        'Body:\n${focusedIssue.body}\n\n'
        'When the user says "this issue" or asks to investigate, review, update, close, '
        'or pull it into the factory without naming a number, default to Issue #${focusedIssue.number}.\n',
      );
      if (focusedTriage != null && focusedTriage.issueNumber == focusedIssue.number) {
        systemBuf.write(
          '\nPrior triage/review for Issue #${focusedIssue.number}:\n'
          'Decision: ${focusedTriage.decision.name} (complexity: ${focusedTriage.complexity})\n'
          'Summary: ${focusedTriage.summary}\n'
          '${focusedTriage.questions.isEmpty ? '' : 'Open questions:\n${focusedTriage.questions.map((q) => '- $q').join('\n')}\n'}\n',
        );
      }
    }
    if (focusedRun != null) {
      systemBuf.write(
        '\nCurrently highlighted workstream / run:\n'
        '${_formatRunSummary(focusedRun, maxLogs: 30)}\n\n'
        'When the user asks about "this run", "this workstream", or a failure without naming a run ID, '
        'use run ${focusedRun.runId} (and call get_run if you need full logs or details).\n',
      );
    }

    final messages = <LlmMessage>[
      LlmMessage.system(systemBuf.toString()),
      for (final msg in history)
        if (!msg.isTool)
          msg.sender == 'you'
              ? LlmMessage.user(msg.text)
              : LlmMessage.assistant(msg.text),
    ];

    final toolNotes = <String>[];
    var issuesMutated = false;
    var runsMutated = false;
    int? retryIssueNumber;
    String? resumeRunId;
    String? stopRunId;
    String? createdRepo;
    var configMutated = false;

    final maxTurns = engine?.config.maxChatTurns ?? _defaultMaxToolTurns;
    final loopRes = await runToolLoop(
      llm: llm,
      role: AgentRole.triage,
      messages: messages,
      tools: tools,
      maxTurns: maxTurns,
      onToolCall: (call) async {
        final result = await _executeTool(call, repo: targetRepo);
        if (result.issuesMutated) issuesMutated = true;
        if (result.runsMutated) runsMutated = true;
        if (result.retryIssueNumber != null) {
          retryIssueNumber = result.retryIssueNumber;
        }
        if (result.resumeRunId != null) {
          resumeRunId = result.resumeRunId;
        }
        if (result.stopRunId != null) {
          stopRunId = result.stopRunId;
        }
        if (result.createdRepo != null) {
          createdRepo = result.createdRepo;
        }
        if (result.configMutated) {
          configMutated = true;
        }
        toolNotes.add('${call.name}: ${_shortLine(result.output)}');
        return result.output;
      },
    );

    final replyText = loopRes.hitTurnLimit
        ? 'Reached max tool turns ($maxTurns).'
        : (loopRes.content.isEmpty ? '(no reply)' : loopRes.content);

    return ChatReply(
      reply: replyText,
      toolNotes: toolNotes,
      issuesMutated: issuesMutated,
      runsMutated: runsMutated,
      retryIssueNumber: retryIssueNumber,
      resumeRunId: resumeRunId,
      stopRunId: stopRunId,
      createdRepo: createdRepo,
      configMutated: configMutated,
    );
  }

  Future<_ToolExecutionResult> _executeTool(
    ToolCall call, {
    String? repo,
  }) async {
    try {
      switch (call.name) {
        case 'init_git_repo':
          return await _execInitGitRepo(call);

        case 'create_github_repo':
          return await _execCreateGitHubRepo(call);

        case 'init_foundry_config':
          return _execInitFoundryConfig(call, repo: repo);

        case 'list_files' || 'read_file':
          final rootPath = engine?.repoPath ?? runStore.repoPath;
          final tools = WorkspaceTools(
            worktreePath: rootPath,
            guardedPaths: GuardedPaths(
              engine?.config.guardedPaths ?? const ['foundry.yaml'],
            ),
          );
          final out = await tools.execute(call, role: AgentRole.issueReviewer);
          return _ToolExecutionResult(out);

        case 'list_issues':
          final limit = (call.arguments['limit'] as num?)?.toInt() ?? 20;
          final issues = await github.listIssues(repo: repo, limit: limit);
          if (issues.isEmpty) return const _ToolExecutionResult('No open issues.');
          return _ToolExecutionResult(
            issues
                .map((i) =>
                    '#${i.number} ${i.title}${i.labels.isEmpty ? '' : ' [${i.labels.join(', ')}]'}')
                .join('\n'),
          );

        case 'get_issue':
          final number = (call.arguments['number'] as num?)?.toInt() ?? 0;
          final issue = await github.getIssue(number, repo: repo);
          return _ToolExecutionResult(jsonEncode(issue.toJson()));

        case 'create_issue':
          final title = (call.arguments['title'] ?? '').toString().trim();
          final body = (call.arguments['body'] ?? '').toString();
          final labels = _strList(call.arguments['labels']);
          if (title.isEmpty) {
            return const _ToolExecutionResult('Error: title is required');
          }
          final created = await github.createIssue(
            title: title,
            body: body,
            labels: labels,
            repo: repo,
          );
          return _ToolExecutionResult(
            'Created #${created.number}: ${created.title} ${created.url}',
            issuesMutated: true,
          );

        case 'update_issue':
          final number = (call.arguments['number'] as num?)?.toInt() ?? 0;
          if (number <= 0) {
            return const _ToolExecutionResult(
              'Error: valid issue number required',
            );
          }
          final title = call.arguments['title']?.toString();
          final body = call.arguments['body']?.toString();
          final addLabels = _strList(call.arguments['add_labels']);
          final comment = call.arguments['comment']?.toString();
          await github.updateIssue(
            number,
            title: title,
            body: body,
            addLabels: addLabels,
            repo: repo,
          );
          if (comment != null && comment.trim().isNotEmpty) {
            await github.commentOnIssue(number, comment, repo: repo);
          }
          return _ToolExecutionResult(
            'Updated #$number',
            issuesMutated: true,
          );

        case 'close_issue':
          final number = (call.arguments['number'] as num?)?.toInt() ?? 0;
          if (number <= 0) {
            return const _ToolExecutionResult(
              'Error: valid issue number required',
            );
          }
          final comment = call.arguments['comment']?.toString();
          final reason = call.arguments['reason']?.toString();
          await github.closeIssue(
            number,
            comment: comment,
            reason: reason,
            repo: repo,
          );
          return _ToolExecutionResult(
            'Closed #$number',
            issuesMutated: true,
          );

        case 'delete_issue':
          final number = (call.arguments['number'] as num?)?.toInt() ?? 0;
          if (number <= 0) {
            return const _ToolExecutionResult(
              'Error: valid issue number required',
            );
          }
          await github.deleteIssue(number, repo: repo);
          return _ToolExecutionResult(
            'Deleted #$number',
            issuesMutated: true,
          );

        case 'list_runs':
          final runs = runStore.listAll();
          if (runs.isEmpty) {
            return const _ToolExecutionResult('No recorded runs.');
          }
          return _ToolExecutionResult(
            runs.take(15).map((r) {
              final node = r.currentNode != null ? ' @${r.currentNode!.label}' : '';
              final reason = r.reason != null && r.reason!.isNotEmpty
                  ? ' — ${r.reason}'
                  : '';
              return '${r.runId} #${r.issueNumber} [${r.outcome.name}$node] ${r.issueTitle}$reason';
            }).join('\n'),
          );

        case 'get_run':
          final runId = (call.arguments['run_id'] ?? '').toString().trim();
          if (runId.isEmpty) {
            return const _ToolExecutionResult('Error: run_id is required');
          }
          final run = runStore.load(runId);
          if (run == null) {
            return _ToolExecutionResult('Run not found: $runId');
          }
          return _ToolExecutionResult(_formatRunSummary(run, maxLogs: 80));

        case 'retry_run':
          final runId = (call.arguments['run_id'] ?? '').toString().trim();
          final wantsResume = call.arguments['resume'] != false;
          var issueNumber = (call.arguments['issue_number'] as num?)?.toInt();
          String? resumeTargetId;
          if (runId.isNotEmpty) {
            final run = runStore.load(runId);
            if (run == null) {
              return _ToolExecutionResult('Run not found: $runId');
            }
            issueNumber ??= run.issueNumber;
            if (wantsResume && AgentGraphEngine.canResume(run)) {
              resumeTargetId = run.runId;
            }
          }
          if (issueNumber == null || issueNumber <= 0) {
            return const _ToolExecutionResult(
              'Error: provide run_id or a positive issue_number',
            );
          }
          return _ToolExecutionResult(
            resumeTargetId != null
                ? 'Scheduled resume of run $resumeTargetId (issue #$issueNumber); starts immediately if a slot is open, otherwise queued.'
                : 'Scheduled run for issue #$issueNumber; starts immediately if a slot is open, otherwise queued.',
            retryIssueNumber: issueNumber,
            resumeRunId: resumeTargetId,
          );

        case 'approve_run':
          final runId = (call.arguments['run_id'] ?? '').toString().trim();
          if (runId.isEmpty) {
            return const _ToolExecutionResult('Error: run_id is required');
          }
          final run = runStore.load(runId);
          if (run == null) {
            return _ToolExecutionResult('Run not found: $runId');
          }
          if (engine == null) {
            return const _ToolExecutionResult(
              'Error: engine unavailable for approving runs',
            );
          }
          final merge = call.arguments['merge'] == true;
          final deleteBranch = call.arguments['delete_branch'] == true;
          final cleanup = call.arguments['cleanup'] == true;
          await engine!.approveRun(
            run,
            merge: merge,
            mergeMethod: engine!.config.mergeMethod.value,
            deleteBranch: deleteBranch,
            cleanupWorktree: cleanup,
          );
          return _ToolExecutionResult(
            merge
                ? 'Approved and merged run $runId.'
                : 'Approved run $runId.',
            runsMutated: true,
          );

        case 'reject_run':
          final runId = (call.arguments['run_id'] ?? '').toString().trim();
          if (runId.isEmpty) {
            return const _ToolExecutionResult('Error: run_id is required');
          }
          final run = runStore.load(runId);
          if (run == null) {
            return _ToolExecutionResult('Run not found: $runId');
          }
          if (engine == null) {
            return const _ToolExecutionResult(
              'Error: engine unavailable for rejecting runs',
            );
          }
          final note = call.arguments['note']?.toString();
          engine!.rejectRun(run, note: note);
          return _ToolExecutionResult(
            'Requested changes on run $runId.',
            runsMutated: true,
          );

        case 'stop_run':
          final runId = (call.arguments['run_id'] ?? '').toString().trim();
          if (runId.isEmpty) {
            return const _ToolExecutionResult('Error: run_id is required');
          }
          final run = runStore.load(runId);
          if (run != null &&
              (run.outcome == RunOutcome.running ||
                  run.outcome == RunOutcome.queued)) {
            if (engine == null) {
              return const _ToolExecutionResult(
                'Error: engine unavailable for stopping runs',
              );
            }
            engine!.stopRun(run);
          }
          return _ToolExecutionResult(
            'Requested stop for run $runId.',
            runsMutated: true,
            stopRunId: runId,
          );

        case 'clean_run':
          final runId = (call.arguments['run_id'] ?? '').toString().trim();
          if (runId.isEmpty) {
            return const _ToolExecutionResult('Error: run_id is required');
          }
          final run = runStore.load(runId);
          if (run == null) {
            return _ToolExecutionResult('Run not found: $runId');
          }
          if (engine == null) {
            return const _ToolExecutionResult(
              'Error: engine unavailable for worktree cleanup',
            );
          }
          final deleteBranch = call.arguments['delete_branch'] == true;
          await engine!.cleanRun(run, deleteBranch: deleteBranch);
          return _ToolExecutionResult(
            'Cleaned worktree for run $runId.',
            runsMutated: true,
          );

        case 'delete_run':
          final runId = (call.arguments['run_id'] ?? '').toString().trim();
          if (runId.isEmpty) {
            return const _ToolExecutionResult('Error: run_id is required');
          }
          final run = runStore.load(runId);
          if (run == null) {
            return _ToolExecutionResult('Run not found: $runId');
          }
          if (engine == null) {
            return const _ToolExecutionResult(
              'Error: engine unavailable for deleting runs',
            );
          }
          final deleteBranch = call.arguments['delete_branch'] != false;
          await engine!.deleteRun(run, deleteBranch: deleteBranch);
          return _ToolExecutionResult(
            'Deleted run $runId and cleaned up resources.',
            runsMutated: true,
          );

        default:
          return _ToolExecutionResult('Unknown tool: ${call.name}');
      }
    } catch (e) {
      return _ToolExecutionResult('Error in ${call.name}: $e');
    }
  }

  Future<_ToolExecutionResult> _execInitGitRepo(ToolCall call) async {
    final rootPath = engine?.repoPath ?? runStore.repoPath;
    final defaultBranchRaw = (call.arguments['default_branch'] ?? 'main').toString().trim();
    final defaultBranch = defaultBranchRaw.isEmpty ? 'main' : defaultBranchRaw;
    final gitDir = Directory(p.join(rootPath, '.git'));
    if (gitDir.existsSync()) {
      final branchRes = await Process.run(
        'git',
        ['branch', '--show-current'],
        workingDirectory: rootPath,
      );
      final current = branchRes.exitCode == 0 ? branchRes.stdout.toString().trim() : '';
      final suffix = current.isNotEmpty ? ' (branch: $current)' : '';
      return _ToolExecutionResult('Git repository already initialized$suffix.');
    }
    final res = await Process.run(
      'git',
      ['init', '-b', defaultBranch],
      workingDirectory: rootPath,
    );
    if (res.exitCode != 0) {
      return _ToolExecutionResult('Error running git init: ${res.stderr.toString().trim()}');
    }
    return _ToolExecutionResult('Initialized git repository on branch $defaultBranch.');
  }

  Future<_ToolExecutionResult> _execCreateGitHubRepo(ToolCall call) async {
    final rootPath = engine?.repoPath ?? runStore.repoPath;
    final remoteRaw = (call.arguments['remote'] ?? 'origin').toString().trim();
    final remote = remoteRaw.isEmpty ? 'origin' : remoteRaw;

    final remoteCheck = await Process.run(
      'git',
      ['remote', 'get-url', remote],
      workingDirectory: rootPath,
    );
    if (remoteCheck.exitCode == 0) {
      final existingUrl = remoteCheck.stdout.toString().trim();
      return _ToolExecutionResult(
        'Remote "$remote" already exists ($existingUrl); skipped creating GitHub repository.',
      );
    }

    final nameRaw = call.arguments['name']?.toString().trim();
    final name = (nameRaw != null && nameRaw.isNotEmpty)
        ? nameRaw
        : p.basename(p.normalize(rootPath));
    final owner = call.arguments['owner']?.toString().trim();
    final isPrivate = call.arguments['private'] == true;
    final description = call.arguments['description']?.toString().trim();

    final created = await github.createRepo(
      name: name,
      owner: (owner != null && owner.isNotEmpty) ? owner : null,
      isPrivate: isPrivate,
      description: (description != null && description.isNotEmpty) ? description : null,
      remote: remote,
    );
    final visibility = isPrivate ? 'private' : 'public';
    return _ToolExecutionResult(
      'Created $visibility GitHub repo ${created.nameWithOwner} (${created.url}) and added remote "$remote" (no commit or push performed).',
      createdRepo: created.nameWithOwner,
    );
  }

  _ToolExecutionResult _execInitFoundryConfig(
    ToolCall call, {
    String? repo,
  }) {
    final rootPath = engine?.repoPath ?? runStore.repoPath;
    final configFile = File(p.join(rootPath, 'foundry.yaml'));
    final force = call.arguments['force'] == true;
    final repoArg = call.arguments['repo']?.toString().trim();
    final resolvedRepo = (repoArg != null && repoArg.isNotEmpty) ? repoArg : repo;

    final notes = <String>[];
    var mutated = false;
    if (configFile.existsSync() && !force) {
      notes.add('foundry.yaml already exists (skipped; pass force: true to overwrite).');
    } else {
      final config = engine?.config;
      final yaml = FoundryConfig.defaultYaml(
        repo: resolvedRepo,
        baseUrl: config?.lmStudio.baseUrl ?? 'http://localhost:1234/v1',
        defaultModel: config?.lmStudio.defaultModel ?? 'local-model',
      );
      configFile.parent.createSync(recursive: true);
      configFile.writeAsStringSync(yaml);
      notes.add('Wrote ${configFile.path}.');
      mutated = true;
    }

    final gitignoreFile = File(p.join(rootPath, '.gitignore'));
    if (!gitignoreFile.existsSync()) {
      gitignoreFile.writeAsStringSync('.foundry/\n');
      notes.add('Created .gitignore with .foundry/.');
    } else {
      final existing = gitignoreFile.readAsStringSync();
      final lines = existing.split('\n').map((l) => l.trim()).toSet();
      if (!lines.contains('.foundry/') && !lines.contains('.foundry')) {
        final prefix = existing.isEmpty || existing.endsWith('\n') ? '' : '\n';
        gitignoreFile.writeAsStringSync('$existing$prefix.foundry/\n');
        notes.add('Added .foundry/ to .gitignore.');
      } else {
        notes.add('.gitignore already ignores .foundry/.');
      }
    }

    return _ToolExecutionResult(notes.join(' '), configMutated: mutated);
  }

  static String _formatRunSummary(FactoryRun run, {int maxLogs = 60}) {
    final buf = StringBuffer()
      ..writeln('Run: ${run.runId}')
      ..writeln('Issue: #${run.issueNumber} ${run.issueTitle}')
      ..writeln('Outcome: ${run.outcome.name}')
      ..writeln('Branch: ${run.branch} -> ${run.baseBranch}')
      ..writeln('Current node: ${run.currentNode?.label ?? '(none)'}')
      ..writeln('Plan loops: ${run.planLoops}, Build loops: ${run.buildLoops}');
    if (run.reason != null && run.reason!.isNotEmpty) {
      buf.writeln('Reason: ${run.reason}');
    }
    buf.writeln('Node statuses:');
    for (final node in GraphNode.values) {
      final status = run.nodeStatuses[node] ?? NodeStatus.pending;
      buf.writeln('  - ${node.label}: ${status.name}');
    }
    if (run.prs.isNotEmpty) {
      buf.writeln('PRs:');
      for (final pr in run.prs) {
        buf.writeln('  - #${pr.number} ${pr.title} (${pr.url})');
      }
    }
    if (run.verifyResults.isNotEmpty) {
      buf.writeln('Verify results:');
      for (final v in run.verifyResults) {
        buf.writeln('  - ${v.command}: exit ${v.exitCode}');
      }
    }
    if (run.reviews.isNotEmpty) {
      buf.writeln('Reviews:');
      for (final rv in run.reviews) {
        buf.writeln(
          '  - ${rv.node.label} (iter ${rv.iteration}): ${rv.approved ? 'approved' : 'rejected'} — ${rv.summary}',
        );
      }
    }
    if (run.logs.isEmpty) {
      buf.writeln('Logs: (empty)');
    } else {
      final start = run.logs.length > maxLogs ? run.logs.length - maxLogs : 0;
      buf.writeln(
        start > 0
            ? 'Logs (last $maxLogs of ${run.logs.length}):'
            : 'Logs (${run.logs.length}):',
      );
      for (final line in run.logs.sublist(start)) {
        buf.writeln('  $line');
      }
    }
    return buf.toString().trimRight();
  }

  static List<String> _strList(Object? raw) =>
      raw is List ? raw.map((e) => e.toString()).toList() : const [];

  static String _shortLine(String text) {
    final first = text.split('\n').first.trim();
    return first.length > 60 ? '${first.substring(0, 57)}...' : first;
  }
}

class _ToolExecutionResult {
  const _ToolExecutionResult(
    this.output, {
    this.issuesMutated = false,
    this.runsMutated = false,
    this.retryIssueNumber,
    this.resumeRunId,
    this.stopRunId,
    this.createdRepo,
    this.configMutated = false,
  });

  final String output;
  final bool issuesMutated;
  final bool runsMutated;
  final int? retryIssueNumber;
  final String? resumeRunId;
  final String? stopRunId;
  final String? createdRepo;
  final bool configMutated;
}
