import 'dart:io';

import 'package:foundry/foundry.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _RecordingLlmClient implements LlmClient {
  _RecordingLlmClient({required this.handler});

  final Future<LlmResponse> Function(
    AgentRole role,
    List<LlmMessage> messages,
    List<ToolDefinition> tools,
    bool jsonMode,
  ) handler;

  final List<({
    AgentRole role,
    List<LlmMessage> messages,
    List<ToolDefinition> tools,
    bool jsonMode,
  })> calls = [];

  @override
  bool get isMock => false;

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
  }) async {
    calls.add((
      role: role,
      messages: List<LlmMessage>.from(messages),
      tools: List<ToolDefinition>.from(tools),
      jsonMode: jsonMode,
    ));
    return handler(role, messages, tools, jsonMode);
  }

  @override
  Future<List<String>> listModels() async => const ['test-model'];

  @override
  void close() {}
}

void main() {
  group('AgentGraphEngine', () {
    test('completes happy path to awaitingApproval in single PR mode', () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: MockLlmClient(),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );

      final events = <RunEvent>[];
      final issue = await github.getIssue(101);
      final run = await engine.run(issue, onEvent: events.add);

      expect(run.outcome, RunOutcome.awaitingApproval);
      expect(run.planLoops, 1);
      expect(run.buildLoops, 1);
      expect(run.prs, hasLength(1));
      expect(run.nodeStatuses[GraphNode.issueReview], NodeStatus.passed);
      expect(run.nodeStatuses[GraphNode.planReview], NodeStatus.passed);
      expect(run.nodeStatuses[GraphNode.codeReview], NodeStatus.passed);
      expect(run.nodeStatuses[GraphNode.prReview], NodeStatus.passed);
      expect(run.nodeStatuses[GraphNode.awaitApproval], NodeStatus.waiting);
      expect(events.whereType<RunFinishedEvent>(), hasLength(1));
    });

    test('retries plan and build review loops before passing', () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(
          maxPlanLoops: 3,
          maxBuildLoops: 3,
          prMode: PrMode.stacked,
        ),
        llm: MockLlmClient(planRejectCount: 1, codeRejectCount: 1),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );

      final issue = await github.getIssue(102);
      final run = await engine.run(issue);

      expect(run.outcome, RunOutcome.awaitingApproval);
      expect(run.planLoops, 2);
      expect(run.buildLoops, 2);
      expect(run.prs, hasLength(2));
      expect(run.prs[1].baseBranch, run.prs[0].headBranch);
    });

    test('holds run when plan review exceeds maxPlanLoops', () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(maxPlanLoops: 2),
        llm: MockLlmClient(planRejectCount: 5),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );

      final issue = await github.getIssue(103);
      final run = await engine.run(issue);

      expect(run.outcome, RunOutcome.held);
      expect(run.reason, 'plan-loop-cap');
      expect(run.planLoops, 2);
      expect(run.prs, isEmpty);
    });

    test('triages issue cleanly', () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: MockLlmClient(),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );

      final issue = await github.getIssue(101);
      final triage = await engine.triageIssue(issue);

      expect(triage.decision, TriageDecision.accept);
      expect(triage.suggestedLabels, contains('ready-for-foundry'));
    });

    test('posts PR review comment and merges on approveRun(merge: true)', () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: MockLlmClient(),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );

      final issue = await github.getIssue(101);
      final run = await engine.run(issue);

      expect(github.prComments, hasLength(1));
      expect(github.prComments.first.$1, run.prs.first.number);
      expect(github.prComments.first.$2, contains('APPROVED'));

      await engine.approveRun(run, merge: true);
      expect(run.outcome, RunOutcome.approved);
      expect(github.mergedPrs, [run.prs.first.number]);
      expect(engine.runStore.load(run.runId), isNull);
    });

    test('marks run as changesRequested on rejectRun', () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: MockLlmClient(),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );

      final issue = await github.getIssue(101);
      final run = await engine.run(issue);

      engine.rejectRun(run, note: 'Needs benchmark note.');
      expect(run.outcome, RunOutcome.changesRequested);
      expect(run.nodeStatuses[GraphNode.awaitApproval], NodeStatus.failed);
      expect(run.logs.last, contains('Needs benchmark note.'));
    });

    test('enforces outcome preconditions on run lifecycle transitions', () async {
      final engine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: MockLlmClient(),
        github: MockGitHubClient(),
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );

      final runningRun = FactoryRun(
        runId: 'run-1',
        repo: 'example/demo',
        issueNumber: 1,
        issueTitle: 'In flight',
        branch: 'foundry/1',
        baseBranch: 'main',
        worktreePath: '/tmp/wt1',
        startedAt: DateTime(2026, 12, 31),
        outcome: RunOutcome.running,
      );

      await expectLater(engine.approveRun(runningRun), throwsStateError);
      expect(() => engine.rejectRun(runningRun), throwsStateError);
      await expectLater(engine.cleanRun(runningRun), throwsStateError);
      await expectLater(engine.deleteRun(runningRun), throwsStateError);

      engine.stopRun(runningRun);
      expect(runningRun.outcome, RunOutcome.held);
      expect(() => engine.stopRun(runningRun), throwsStateError);
    });

    test('resumes a run from prReview without opening duplicate PRs', () async {
      final github = MockGitHubClient();
      final initialEngine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: MockLlmClient(prApprove: false),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      const issue = GitHubIssue(
        number: 7,
        title: 'Resume test',
        body: 'Should resume at PR review',
        state: 'OPEN',
      );
      final held = await initialEngine.run(issue, repo: 'example/demo');
      expect(held.outcome, RunOutcome.held);
      expect(held.currentNode, GraphNode.prReview);
      expect(held.prs.length, 1);

      final resumeEngine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: MockLlmClient(prApprove: true),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      final resumed = await resumeEngine.run(
        issue,
        repo: 'example/demo',
        resumeFrom: held,
      );
      expect(resumed.runId, held.runId);
      expect(resumed.outcome, RunOutcome.awaitingApproval);
      expect(resumed.prs.length, 1);
      expect(
        resumed.logs.any((l) => l.contains('Resuming run ${held.runId} from PR Review')),
        isTrue,
      );
    });

    test('fails fast before worktree creation when non-dryRun verify is placeholder',
        () async {
      final engine = AgentGraphEngine(
        config: const FoundryConfig(
          verify: [FoundryConfig.defaultVerifyPlaceholder],
        ),
        llm: MockLlmClient(),
        github: MockGitHubClient(),
        repoPath: '/tmp/foundry-test',
        dryRun: false,
      );
      const issue = GitHubIssue(
        number: 99,
        title: 'Placeholder verify test',
        body: 'Should fail preflight',
        state: 'OPEN',
      );

      await expectLater(
        engine.run(issue, repo: 'example/demo'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('placeholder verify command'),
          ),
        ),
      );
    });

    test('injects AGENTS.md into all pipeline roles except summarizer and adds reviewer checks',
        () async {
      final tempDir = Directory.systemTemp.createTempSync('foundry-agents-graph-');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      const agentsContent = '# Custom Repo Policy\nAlways follow docs/agents/domain.md.\n';
      File(p.join(tempDir.path, 'AGENTS.md')).writeAsStringSync(agentsContent);

      final llm = _RecordingLlmClient(
        handler: (role, messages, tools, jsonMode) async => switch (role) {
          AgentRole.summarizer => const LlmResponse(content: 'Short summary'),
          AgentRole.triage => const LlmResponse(
              content:
                  '{"decision":"accept","summary":"ok","suggestedLabels":[],"questions":[],"complexity":"small"}',
            ),
          AgentRole.issueReviewer => const LlmResponse(
              content:
                  '{"summary":"ok","inScope":["a"],"outOfScope":[],"acceptanceCriteria":["AC-1"],"risks":[]}',
            ),
          AgentRole.planner => const LlmResponse(
              content:
                  '{"summary":"plan","slices":[{"id":"s1","title":"t1","description":"d","files":[]}],"testStrategy":"tests"}',
            ),
          AgentRole.planReviewer ||
          AgentRole.codeReviewer ||
          AgentRole.prReviewer =>
            const LlmResponse(
              content: '{"approved":true,"summary":"looks good","findings":[]}',
            ),
          AgentRole.builder => const LlmResponse(content: 'Built changes'),
        },
      );

      final engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: llm,
        github: MockGitHubClient(),
        repoPath: tempDir.path,
        dryRun: true,
      );

      const issue = GitHubIssue(
        number: 42,
        title: 'Test AGENTS.md injection',
        body: 'Ensure agents read AGENTS.md',
        state: 'OPEN',
      );
      await engine.summarizeIssue(issue);
      await engine.triageIssue(issue);
      final run = await engine.run(issue, repo: 'example/demo');
      expect(run.outcome, RunOutcome.awaitingApproval);

      for (final role in AgentRole.values) {
        final call = llm.calls.firstWhere((c) => c.role == role);
        final systemPrompt = call.messages.first.content ?? '';
        if (role == AgentRole.summarizer) {
          expect(systemPrompt, isNot(contains('<AGENTS.md>')));
        } else {
          expect(systemPrompt, contains('<AGENTS.md>'));
          expect(systemPrompt, contains(agentsContent.trim()));
          expect(systemPrompt, contains('Foundry guardrails always take precedence'));
        }
      }

      for (final reviewer in [
        AgentRole.planReviewer,
        AgentRole.codeReviewer,
        AgentRole.prReviewer,
      ]) {
        expect(reviewer.systemPrompt, contains('AGENTS.md'));
        expect(reviewer.systemPrompt, contains('findings'));
      }
    });

    test('triageIssue runs read_file tool loop and parses final JSON', () async {
      final tempDir = Directory.systemTemp.createTempSync('foundry-triage-tools-');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      File(p.join(tempDir.path, 'AGENTS.md'))
          .writeAsStringSync('See docs/labels.md.\n');
      Directory(p.join(tempDir.path, 'docs')).createSync();
      File(p.join(tempDir.path, 'docs', 'labels.md'))
          .writeAsStringSync('Use label: custom-ready\n');

      var step = 0;
      final llm = _RecordingLlmClient(
        handler: (role, messages, tools, jsonMode) async {
          step++;
          if (step == 1) {
            expect(jsonMode, isFalse);
            expect(tools.map((t) => t.name), containsAll(['list_files', 'read_file']));
            expect(tools.map((t) => t.name), isNot(contains('write_file')));
            return const LlmResponse(
              content: '',
              toolCalls: [
                ToolCall(
                  id: 'call-1',
                  name: 'read_file',
                  arguments: {'path': 'docs/labels.md'},
                ),
              ],
            );
          }
          final toolReply = messages.last.content ?? '';
          expect(toolReply, contains('custom-ready'));
          return const LlmResponse(
            content:
                '{"decision":"accept","summary":"checked labels","suggestedLabels":["custom-ready"],"questions":[],"complexity":"small"}',
          );
        },
      );

      final engine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: llm,
        github: MockGitHubClient(),
        repoPath: tempDir.path,
        dryRun: false,
      );

      const issue = GitHubIssue(
        number: 12,
        title: 'Label test',
        body: 'Check labels doc',
        state: 'OPEN',
      );
      final triage = await engine.triageIssue(issue);
      expect(triage.decision, TriageDecision.accept);
      expect(triage.suggestedLabels, ['custom-ready']);
      expect(step, 2);
    });

    test('triageIssue falls back to one tool-less jsonMode call after 10 tool turns',
        () async {
      final tempDir = Directory.systemTemp.createTempSync('foundry-triage-cap-');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      File(p.join(tempDir.path, 'AGENTS.md')).writeAsStringSync('Read files.\n');

      var calls = 0;
      final llm = _RecordingLlmClient(
        handler: (role, messages, tools, jsonMode) async {
          calls++;
          if (tools.isNotEmpty) {
            return LlmResponse(
              content: '',
              toolCalls: [
                ToolCall(
                  id: 'call-$calls',
                  name: 'list_files',
                  arguments: const {},
                ),
              ],
            );
          }
          expect(jsonMode, isTrue);
          return const LlmResponse(
            content:
                '{"decision":"needs_info","summary":"hit cap","suggestedLabels":[],"questions":["More details?"],"complexity":"medium"}',
          );
        },
      );

      final engine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: llm,
        github: MockGitHubClient(),
        repoPath: tempDir.path,
        dryRun: false,
      );

      const issue = GitHubIssue(
        number: 13,
        title: 'Cap test',
        body: 'Trigger turn limit',
        state: 'OPEN',
      );
      final triage = await engine.triageIssue(issue);
      expect(triage.decision, TriageDecision.needsInfo);
      expect(calls, 11);
      expect(llm.calls.last.tools, isEmpty);
      expect(llm.calls.last.jsonMode, isTrue);
    });

    test('replaces built-in role prompts and preserves AGENTS.md injection',
        () async {
      final tempDir = Directory.systemTemp.createTempSync('foundry-custom-p-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      const agentsMd = '# Repo Rule\nKeep edits minimal.\n';
      File(p.join(tempDir.path, 'AGENTS.md')).writeAsStringSync(agentsMd);

      final llm = _RecordingLlmClient(
        handler: (role, messages, tools, jsonMode) async =>
            switch (role) {
          AgentRole.summarizer =>
            const LlmResponse(content: 'Short summary.'),
          AgentRole.triage => const LlmResponse(
              content:
                  '{"decision":"accept","summary":"ok","suggestedLabels":[],"questions":[],"complexity":"small"}',
            ),
          AgentRole.issueReviewer => const LlmResponse(
              content:
                  '{"summary":"ok","inScope":["a"],"outOfScope":[],"acceptanceCriteria":["AC-1"],"risks":[]}',
            ),
          AgentRole.planner => const LlmResponse(
              content:
                  '{"summary":"ok","slices":[{"id":"s1","title":"t","description":"d","files":[]}],"testStrategy":"t"}',
            ),
          AgentRole.planReviewer => const LlmResponse(
              content: '{"approved":true,"summary":"ok","findings":[]}',
            ),
          AgentRole.builder => const LlmResponse(content: 'Built.'),
          AgentRole.codeReviewer => const LlmResponse(
              content: '{"approved":true,"summary":"ok","findings":[]}',
            ),
          AgentRole.prReviewer => const LlmResponse(
              content: '{"approved":true,"summary":"ok","findings":[]}',
            ),
        },
      );

      final config = FoundryConfig(
        prompts: {
          for (final role in AgentRole.values)
            role.key: 'CUSTOM_PROMPT_${role.key.toUpperCase()}',
        },
      );
      final engine = AgentGraphEngine(
        config: config,
        llm: llm,
        github: MockGitHubClient(),
        repoPath: tempDir.path,
        dryRun: true,
      );

      const issue = GitHubIssue(
        number: 77,
        title: 'Custom prompt test',
        body: 'Verify prompt overrides',
        state: 'OPEN',
      );

      await engine.summarizeIssue(issue);
      await engine.triageIssue(issue);
      await engine.run(issue);

      for (final role in AgentRole.values) {
        final call = llm.calls.firstWhere((c) => c.role == role);
        final system = call.messages.first.content ?? '';
        expect(system, startsWith('CUSTOM_PROMPT_${role.key.toUpperCase()}'));
        expect(system, isNot(contains(role.systemPrompt.trim())));
        if (role == AgentRole.summarizer) {
          expect(system, isNot(contains('<AGENTS.md>')));
        } else {
          expect(system, contains('<AGENTS.md>\n$agentsMd</AGENTS.md>'));
        }
      }
    });
  });
}
