import 'dart:io';

import 'package:foundry/foundry.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Recording client: read-only roles return JSON with no tool calls on the
/// first turn; the builder returns a single ask_human tool call.
class _AskHumanClient extends LlmClient {
  @override
  bool get isMock => false;

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
  }) async {
    return switch (role) {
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
      AgentRole.builder => const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(
              id: 'call-ask-1',
              name: 'ask_human',
              arguments: {
                'message': 'Which database should I use?',
                'options': ['postgres', 'sqlite'],
              },
            ),
          ],
        ),
      AgentRole.summarizer => const LlmResponse(content: 'Summary'),
      AgentRole.triage => const LlmResponse(
          content:
              '{"decision":"accept","summary":"ok","suggestedLabels":[],"questions":[],"complexity":"small"}',
        ),
    };
  }
}

Directory _makeTempGitRepo() {
  final tempDir = Directory.systemTemp.createTempSync('foundry-wait-');
  void git(List<String> args) {
    final res = Process.runSync('git', args, workingDirectory: tempDir.path);
    if (res.exitCode != 0) {
      throw StateError('git ${args.join(' ')} failed: ${res.stderr}');
    }
  }

  git(['init', '-b', 'main']);
  git(['config', 'user.email', 'test@example.com']);
  git(['config', 'user.name', 'Test']);
  git(['config', 'commit.gpgsign', 'false']);
  File(p.join(tempDir.path, 'README.md')).writeAsStringSync('# test\n');
  git(['add', '-A']);
  git(['commit', '-m', 'initial']);
  return tempDir;
}

void main() {
  group('wait-state events', () {
    test('awaitApproval entry emits awaiting_human before RunFinishedEvent',
        () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: MockLlmClient(),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      final events = <RunEvent>[];
      await engine.run(await github.getIssue(101), onEvent: events.add);

      final waits = events.whereType<WaitStateChangedEvent>().toList();
      expect(waits, hasLength(1));
      expect(waits.single.state, WaitState.awaitingHuman);
      final finishedIndex = events.indexWhere((e) => e is RunFinishedEvent);
      expect(events.indexOf(waits.single), lessThan(finishedIndex));
    });

    test('approveRun emits none only on success, not on StateError', () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: MockLlmClient(),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      final run = await engine.run(await github.getIssue(101));

      final events = <RunEvent>[];
      await engine.approveRun(run, onEvent: events.add);
      expect(run.outcome, RunOutcome.approved);
      final waits = events.whereType<WaitStateChangedEvent>().toList();
      expect(waits, hasLength(1));
      expect(waits.single.state, WaitState.none);

      // Second approval hits the outcome precondition: no event emitted.
      final badEvents = <RunEvent>[];
      await expectLater(
        engine.approveRun(run, onEvent: badEvents.add),
        throwsStateError,
      );
      expect(badEvents.whereType<WaitStateChangedEvent>(), isEmpty);
    });

    test('resume from awaitingInput emits none', () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: MockLlmClient(),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      final paused = FactoryRun(
        runId: 'resume-input',
        repo: 'example/demo',
        issueNumber: 101,
        issueTitle: 'Paused run',
        branch: 'foundry/resume-input',
        baseBranch: 'main',
        worktreePath: '/tmp/foundry-test/.foundry/mock-worktree/resume-input',
        startedAt: DateTime(2026, 1, 1),
        outcome: RunOutcome.awaitingInput,
        currentNode: GraphNode.build,
        nodeStatuses: {
          for (final n in GraphNode.values)
            n: n.index < GraphNode.build.index
                ? NodeStatus.passed
                : (n == GraphNode.build ? NodeStatus.waiting : NodeStatus.pending),
        },
        issueBrief: const IssueBrief(
          summary: 'brief',
          inScope: ['a'],
          acceptanceCriteria: ['AC-1'],
        ),
        plan: const PlanSpec(
          summary: 'plan',
          slices: [
            PlanSlice(id: 's1', title: 't1', description: 'd'),
          ],
        ),
        pendingQuestion: PendingQuestion(
          id: 'q-1',
          node: GraphNode.build,
          role: 'Builder',
          message: 'Which approach?',
          askedAt: DateTime(2026, 1, 1),
        ),
      );

      final events = <RunEvent>[];
      final resumed = await engine.run(
        await github.getIssue(101),
        repo: 'example/demo',
        resumeFrom: paused,
        onEvent: events.add,
      );
      expect(resumed.outcome, RunOutcome.awaitingApproval);
      final waits = events.whereType<WaitStateChangedEvent>().toList();
      expect(
        waits.where((w) => w.state == WaitState.none),
        hasLength(1),
        reason: 'resume from awaitingInput should emit none',
      );
    });

    test('resume from held prReview does not emit none', () async {
      final github = MockGitHubClient();
      final initial = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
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
      final held = await initial.run(issue, repo: 'example/demo');
      expect(held.outcome, RunOutcome.held);
      expect(held.currentNode, GraphNode.prReview);

      final resumeEngine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: MockLlmClient(prApprove: true),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      final events = <RunEvent>[];
      final resumed = await resumeEngine.run(
        issue,
        repo: 'example/demo',
        resumeFrom: held,
        onEvent: events.add,
      );
      expect(resumed.outcome, RunOutcome.awaitingApproval);
      expect(
        events.whereType<WaitStateChangedEvent>().where((w) => w.state == WaitState.none),
        isEmpty,
      );
    });

    test('ask_human pauses with awaiting_human wait state', () async {
      final tempDir = _makeTempGitRepo();
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final engine = AgentGraphEngine(
        config: const FoundryConfig(
          verify: ['true'],
          prMode: PrMode.single,
        ),
        llm: _AskHumanClient(),
        github: MockGitHubClient(),
        repoPath: tempDir.path,
        worktrees: WorktreeManager(
          repoPath: tempDir.path,
          worktreeRoot: p.join(tempDir.path, '.foundry-worktrees'),
        ),
        dryRun: false,
      );
      final events = <RunEvent>[];
      final run = await engine.run(
        const GitHubIssue(
          number: 66,
          title: 'Ask human test',
          body: 'Builder should ask',
          state: 'OPEN',
        ),
        repo: 'example/demo',
        onEvent: events.add,
      );

      expect(run.outcome, RunOutcome.awaitingInput);
      expect(run.pendingQuestion, isNotNull);
      expect(run.pendingQuestion!.message, 'Which database should I use?');
      expect(run.pendingQuestion!.node, GraphNode.build);
      final waits = events.whereType<WaitStateChangedEvent>().toList();
      expect(
        waits.where((w) => w.state == WaitState.awaitingHuman),
        hasLength(1),
      );
      final finishedIndex = events.indexWhere((e) => e is RunFinishedEvent);
      expect(
        events.indexOf(waits.firstWhere((w) => w.state == WaitState.awaitingHuman)),
        lessThan(finishedIndex),
      );
    });
  });
}
