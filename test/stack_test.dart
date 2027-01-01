import 'dart:io';

import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

void main() {
  group('FactoryRun stack metadata', () {
    test('round-trips stackId, parentRunId, parentIssueNumber', () {
      final run = FactoryRun(
        runId: 'issue-2-1',
        repo: 'andy/foundry',
        issueNumber: 2,
        issueTitle: 'Child issue',
        branch: 'foundry/issue-2-1',
        baseBranch: 'foundry/issue-1-1',
        worktreePath: '/tmp/wt',
        startedAt: DateTime.utc(2027, 1, 1),
        stackId: 'stack-1-1',
        parentRunId: 'issue-1-1',
        parentIssueNumber: 1,
      );
      final restored = FactoryRun.fromJson(run.toJson());
      expect(restored.stackId, 'stack-1-1');
      expect(restored.parentRunId, 'issue-1-1');
      expect(restored.parentIssueNumber, 1);
      expect(restored.baseBranch, 'foundry/issue-1-1');
    });

    test('loads legacy JSON without stack fields as null', () {
      final restored = FactoryRun.fromJson({
        'runId': 'legacy-1',
        'repo': 'andy/foundry',
        'issueNumber': 1,
        'issueTitle': 'Legacy',
        'branch': 'foundry/legacy-1',
        'baseBranch': 'main',
        'worktreePath': '',
        'startedAt': DateTime.utc(2027, 1, 1).toIso8601String(),
      });
      expect(restored.stackId, isNull);
      expect(restored.parentRunId, isNull);
      expect(restored.parentIssueNumber, isNull);
    });
  });

  group('Blocked by parser & chain resolver', () {
    test('parses single blocker and returns null when absent', () {
      expect(parseSingleBlockedBy('No blockers here.'), isNull);
      expect(parseSingleBlockedBy('Blocked by: #42\nMore text'), 42);
      expect(parseSingleBlockedBy('blocked by: 7'), 7);
    });

    test('throws on multiple blockers or self-blocker', () {
      expect(
        () => parseSingleBlockedBy('Blocked by: #1, #2', issueNumber: 3),
        throwsA(isA<StackDependencyException>()),
      );
      expect(
        () => parseSingleBlockedBy('Blocked by: #5', issueNumber: 5),
        throwsA(isA<StackDependencyException>()),
      );
    });

    test('resolves linear chain root-first and detects cycles', () async {
      final byNum = {
        1: const GitHubIssue(number: 1, title: 'One', body: 'root', state: 'OPEN'),
        2: const GitHubIssue(number: 2, title: 'Two', body: 'Blocked by: #1', state: 'OPEN'),
        3: const GitHubIssue(number: 3, title: 'Three', body: 'Blocked by: #2', state: 'OPEN'),
      };
      final chain = await resolveLinearStackChain(
        targetIssue: byNum[3]!,
        fetchIssue: (n) async => byNum[n]!,
      );
      expect(chain.map((i) => i.number).toList(), equals([1, 2, 3]));

      final cyclic = {
        10: const GitHubIssue(number: 10, title: 'A', body: 'Blocked by: #11', state: 'OPEN'),
        11: const GitHubIssue(number: 11, title: 'B', body: 'Blocked by: #10', state: 'OPEN'),
      };
      expect(
        () => resolveLinearStackChain(
          targetIssue: cyclic[10]!,
          fetchIssue: (n) async => cyclic[n]!,
        ),
        throwsA(isA<StackDependencyException>()),
      );
    });
  });

  group('GhCliGitHubClient.buildUpdatePrBaseArgs & MockGitHubClient', () {
    test('builds gh pr edit --base args', () {
      expect(
        GhCliGitHubClient.buildUpdatePrBaseArgs(
          12,
          baseBranch: 'main',
          repo: 'andy/foundry',
        ),
        equals(['pr', 'edit', '12', '--base', 'main', '--repo', 'andy/foundry']),
      );
    });

    test('MockGitHubClient updates PR base branch', () async {
      final gh = MockGitHubClient(repoName: 'andy/foundry');
      final pr = await gh.createPullRequest(
        title: 'Child PR',
        body: 'body',
        headBranch: 'foundry/2',
        baseBranch: 'foundry/1',
      );
      await gh.updatePullRequestBase(pr.number, baseBranch: 'main');
      expect(gh.prBaseUpdates, equals([(pr.number, 'main')]));
      expect(gh.openedPrs.single.baseBranch, 'main');
    });
  });

  group('RunScheduler stack gating & AgentGraphEngine stack merge', () {
    late Directory tempDir;
    late RunStore store;
    late MockGitHubClient github;
    late AgentGraphEngine engine;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('foundry_stack_');
      store = RunStore(tempDir.path);
      github = MockGitHubClient(repoName: 'andy/foundry');
      engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.stacked),
        llm: MockLlmClient(),
        github: github,
        repoPath: tempDir.path,
        runStore: store,
        dryRun: true,
      );
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('enqueueStack links runs and gates child until parent PR is ready', () {
      final scheduler = RunScheduler(
        engine: engine,
        runStore: store,
        maxConcurrentRuns: () => 2,
      );
      final issues = [
        const GitHubIssue(number: 1, title: 'One', body: '', state: 'OPEN'),
        const GitHubIssue(number: 2, title: 'Two', body: '', state: 'OPEN'),
        const GitHubIssue(number: 3, title: 'Three', body: '', state: 'OPEN'),
      ];
      final res = scheduler.enqueueStack(issues, repo: 'andy/foundry');
      expect(res[0].wasStarted, isTrue);
      expect(res[1].wasQueued, isTrue);
      expect(res[2].wasQueued, isTrue);
      expect(res[1].run.parentRunId, res[0].run.runId);
      expect(res[2].run.parentRunId, res[1].run.runId);
      expect(res[0].run.stackId, isNotNull);
      expect(res[1].run.stackId, res[0].run.stackId);

      // Even with a free slot, child stays blocked while parent is running/failed.
      expect(scheduler.nextToDispatch(), isEmpty);
      final parent = store.load(res[0].run.runId)!;
      parent.outcome = RunOutcome.failed;
      store.save(parent);
      expect(scheduler.nextToDispatch(), isEmpty);

      // Once parent opens PR and reaches awaitingApproval, child unlocks with parent's branch.
      parent.outcome = RunOutcome.awaitingApproval;
      parent.prs.add(
        PrRecord(
          number: 101,
          title: 'PR 1',
          url: 'https://github.com/andy/foundry/pull/101',
          headBranch: parent.branch,
          baseBranch: 'main',
        ),
      );
      store.save(parent);

      final next = scheduler.nextToDispatch();
      expect(next, hasLength(1));
      expect(next.single.run.runId, res[1].run.runId);
      expect(next.single.run.baseBranch, parent.branch);
    });

    test('mergeStack merges bottom-up and retargets child PR base to main', () async {
      final pr1 = await github.createPullRequest(
        title: 'PR 1',
        body: '',
        headBranch: 'foundry/r1',
        baseBranch: 'main',
      );
      final pr2 = await github.createPullRequest(
        title: 'PR 2',
        body: '',
        headBranch: 'foundry/r2',
        baseBranch: 'foundry/r1',
      );
      final r1 = FactoryRun(
        runId: 'r1',
        repo: 'andy/foundry',
        issueNumber: 1,
        issueTitle: 'One',
        branch: 'foundry/r1',
        baseBranch: 'main',
        worktreePath: '',
        startedAt: DateTime.now(),
        outcome: RunOutcome.awaitingApproval,
        stackId: 's1',
        prs: [pr1],
      );
      final r2 = FactoryRun(
        runId: 'r2',
        repo: 'andy/foundry',
        issueNumber: 2,
        issueTitle: 'Two',
        branch: 'foundry/r2',
        baseBranch: 'foundry/r1',
        worktreePath: '',
        startedAt: DateTime.now(),
        outcome: RunOutcome.awaitingApproval,
        stackId: 's1',
        parentRunId: 'r1',
        parentIssueNumber: 1,
        prs: [pr2],
      );
      store
        ..save(r1)
        ..save(r2);

      final merged = await engine.mergeStack(r2);
      expect(merged.map((r) => r.runId).toList(), equals(['r1', 'r2']));
      expect(github.mergedPrs, equals([pr1.number, pr2.number]));
      expect(github.prBaseUpdates, equals([(pr2.number, 'main')]));
    });

    test('cascadeRebaseDownstream re-runs verify on downstream run', () async {
      final r1 = FactoryRun(
        runId: 'r1',
        repo: 'andy/foundry',
        issueNumber: 1,
        issueTitle: 'One',
        branch: 'foundry/r1',
        baseBranch: 'main',
        worktreePath: tempDir.path,
        startedAt: DateTime.now(),
        outcome: RunOutcome.awaitingApproval,
        stackId: 's1',
      );
      final r2 = FactoryRun(
        runId: 'r2',
        repo: 'andy/foundry',
        issueNumber: 2,
        issueTitle: 'Two',
        branch: 'foundry/r2',
        baseBranch: 'foundry/r1',
        worktreePath: tempDir.path,
        startedAt: DateTime.now(),
        outcome: RunOutcome.awaitingApproval,
        stackId: 's1',
        parentRunId: 'r1',
        parentIssueNumber: 1,
      );
      store
        ..save(r1)
        ..save(r2);

      await engine.cascadeRebaseDownstream(r1);
      final updatedR2 = store.load('r2')!;
      expect(updatedR2.verifyResults, isNotEmpty);
      expect(updatedR2.verifyResults.first.exitCode, 0);
    });

    test('FoundryCli stack validates args and runs in --mock mode', () async {
      final cli = FoundryCli();
      final bad = await cli.run(['--mock', '-C', tempDir.path, 'stack', '101']);
      expect(bad, 64);

      final ok = await cli.run(['--mock', '-C', tempDir.path, 'stack', '101', '102']);
      expect(ok, 0);
    });
  });
}
