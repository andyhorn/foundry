import 'dart:io';

import 'package:foundry/foundry.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Creates an isolated git repo (local identity, no signing, initial commit)
/// under the system temp dir for non-dry-run engine tests.
Directory _makeTempGitRepo() {
  final tempDir = Directory.systemTemp.createTempSync('foundry-backedge-');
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
  group('back-edge events', () {
    test('planRejectCount 1 emits exactly one PlanRejectedEvent', () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(maxPlanLoops: 3, prMode: PrMode.single),
        llm: MockLlmClient(planRejectCount: 1),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      final events = <RunEvent>[];
      final run = await engine.run(await github.getIssue(101), onEvent: events.add);

      expect(run.outcome, RunOutcome.awaitingApproval);
      final rejected = events.whereType<PlanRejectedEvent>().toList();
      expect(rejected, hasLength(1));
      expect(rejected.single.iteration, 1);
      expect(rejected.single.findingsCount, 1);
      expect(
        rejected.single.reason,
        'Plan needs clearer test coverage before build.',
      );
      // Emitted in addition to (and after) the failed NodeCompleted, before
      // the next plan iteration starts.
      final failedIndex = events.indexWhere(
        (e) =>
            e is NodeCompletedEvent &&
            e.node == GraphNode.planReview &&
            e.status == NodeStatus.failed,
      );
      final nextPlanIndex = events.indexWhere(
        (e) => e is NodeStartedEvent && e.node == GraphNode.plan && e.iteration == 2,
      );
      expect(failedIndex, isNonNegative);
      expect(events.indexOf(rejected.single), greaterThan(failedIndex));
      expect(events.indexOf(rejected.single), lessThan(nextPlanIndex));
    });

    test('planRejectCount 2 emits one PlanRejectedEvent per rejected iteration',
        () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(maxPlanLoops: 3, prMode: PrMode.single),
        llm: MockLlmClient(planRejectCount: 2),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      final events = <RunEvent>[];
      await engine.run(await github.getIssue(101), onEvent: events.add);

      final rejected = events.whereType<PlanRejectedEvent>().toList();
      expect(rejected, hasLength(2));
      expect(rejected.map((e) => e.iteration).toList(), [1, 2]);
      expect(rejected.every((e) => e.findingsCount == 1), isTrue);
    });

    test('codeRejectCount 1 emits CodeRejectedToBuildEvent from codeReview',
        () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(maxBuildLoops: 3, prMode: PrMode.single),
        llm: MockLlmClient(codeRejectCount: 1),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      final events = <RunEvent>[];
      final run = await engine.run(await github.getIssue(101), onEvent: events.add);

      expect(run.outcome, RunOutcome.awaitingApproval);
      final rejected = events.whereType<CodeRejectedToBuildEvent>().toList();
      expect(rejected, hasLength(1));
      expect(rejected.single.source, GraphNode.codeReview);
      expect(rejected.single.iteration, 1);
      expect(
        rejected.single.reason,
        'Missing edge-case guard in implementation.',
      );
    });

    test('prApprove false emits CodeRejectedToBuildEvent from prReview before finish',
        () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: MockLlmClient(prApprove: false),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      final events = <RunEvent>[];
      final run = await engine.run(await github.getIssue(101), onEvent: events.add);

      expect(run.outcome, RunOutcome.held);
      final rejected = events.whereType<CodeRejectedToBuildEvent>().toList();
      expect(rejected, hasLength(1));
      expect(rejected.single.source, GraphNode.prReview);
      expect(rejected.single.iteration, 1);
      expect(rejected.single.reason, 'PR review found a blocking concern.');
      final finishedIndex = events.indexWhere((e) => e is RunFinishedEvent);
      expect(events.indexOf(rejected.single), lessThan(finishedIndex));
    });

    test('happy path emits zero back-edge events', () async {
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

      expect(events.whereType<PlanRejectedEvent>(), isEmpty);
      expect(events.whereType<CodeRejectedToBuildEvent>(), isEmpty);
    });

    test('verify failure emits CodeRejectedToBuildEvent from verify', () async {
      final tempDir = _makeTempGitRepo();
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final engine = AgentGraphEngine(
        config: const FoundryConfig(
          verify: ['false'],
          maxBuildLoops: 1,
          prMode: PrMode.single,
        ),
        llm: MockLlmClient(),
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
          number: 55,
          title: 'Verify failure test',
          body: 'Verify command fails',
          state: 'OPEN',
        ),
        repo: 'example/demo',
        onEvent: events.add,
      );

      expect(run.outcome, RunOutcome.held);
      final rejected = events.whereType<CodeRejectedToBuildEvent>().toList();
      expect(rejected, hasLength(1));
      expect(rejected.single.source, GraphNode.verify);
      expect(rejected.single.iteration, 1);
      expect(rejected.single.reason, contains('Verify command failed'));
    });
  });
}
