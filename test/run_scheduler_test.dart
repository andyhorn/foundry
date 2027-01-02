import 'dart:io';

import 'package:foundry/src/config/foundry_config.dart';
import 'package:foundry/src/engine/agent_graph.dart';
import 'package:foundry/src/engine/run_scheduler.dart';
import 'package:foundry/src/engine/run_store.dart';
import 'package:foundry/src/github/github_client.dart';
import 'package:foundry/src/llm/mock_llm_client.dart';
import 'package:foundry/src/models/factory_state.dart';
import 'package:foundry/src/models/issue.dart';
import 'package:foundry/src/tui/workstream_board.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

GitHubIssue _issue(int number) => GitHubIssue(
      number: number,
      title: 'Issue $number',
      body: 'Body $number',
      state: 'open',
      labels: const [],
      url: 'https://example.com/issues/$number',
    );

void main() {
  late Directory tempDir;
  late RunStore runStore;
  late AgentGraphEngine engine;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('foundry_scheduler_test_');
    runStore = RunStore(tempDir.path);
    engine = AgentGraphEngine(
      config: const FoundryConfig(maxConcurrentRuns: 1),
      llm: MockLlmClient(),
      github: MockGitHubClient(),
      repoPath: tempDir.path,
      runStore: runStore,
      dryRun: false,
    );
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('sequential default queues second issue and blocks duplicates', () {
    final scheduler = RunScheduler(engine: engine);

    final first = scheduler.enqueue(_issue(1));
    expect(first.wasStarted, isTrue);
    expect(scheduler.activeCount, 1);

    final dup = scheduler.enqueue(_issue(1));
    expect(dup.isDuplicate, isTrue);

    final second = scheduler.enqueue(_issue(2));
    expect(second.wasQueued, isTrue);
    expect(second.queuePosition, 1);

    final third = scheduler.enqueue(_issue(3));
    expect(third.wasQueued, isTrue);
    expect(third.queuePosition, 2);

    final dupQueued = scheduler.enqueue(_issue(2));
    expect(dupQueued.isDuplicate, isTrue);

    // Finishing #1 dispatches #2 in FIFO order.
    scheduler.markFinished(first.run.runId);
    final launches = scheduler.nextToDispatch();
    expect(launches, hasLength(1));
    expect(launches.first.run.issueNumber, 2);
    expect(scheduler.activeCount, 1);
    expect(scheduler.queuedRuns().map((r) => r.issueNumber), [3]);
  });

  test('max_concurrent_runs > 1 starts multiple runs in parallel', () {
    final parallelEngine = AgentGraphEngine(
      config: const FoundryConfig(maxConcurrentRuns: 2),
      llm: MockLlmClient(),
      github: MockGitHubClient(),
      repoPath: tempDir.path,
      runStore: runStore,
      dryRun: false,
    );
    final scheduler = RunScheduler(engine: parallelEngine);

    expect(scheduler.enqueue(_issue(10)).wasStarted, isTrue);
    expect(scheduler.enqueue(_issue(11)).wasStarted, isTrue);
    final third = scheduler.enqueue(_issue(12));
    expect(third.wasQueued, isTrue);
    expect(third.queuePosition, 1);
    expect(scheduler.activeCount, 2);
  });

  test('cancel removes queued run and cancelAllActive keeps queue intact', () {
    final scheduler = RunScheduler(engine: engine);

    final first = scheduler.enqueue(_issue(1));
    final second = scheduler.enqueue(_issue(2));
    final third = scheduler.enqueue(_issue(3));

    expect(scheduler.cancel(second.run.runId), isTrue);
    expect(runStore.load(second.run.runId)?.outcome, RunOutcome.held);
    expect(scheduler.queuedRuns().map((r) => r.issueNumber), [3]);

    scheduler.cancelAllActive();
    expect(first.cancelToken?.isCancelled, isTrue);
    expect(runStore.load(third.run.runId)?.outcome, RunOutcome.queued);
  });

  test('dequeue removes a persisted queued run and shifts the queue up', () {
    final scheduler = RunScheduler(engine: engine);

    final first = scheduler.enqueue(_issue(1));
    final second = scheduler.enqueue(_issue(2));
    final third = scheduler.enqueue(_issue(3));
    final fourth = scheduler.enqueue(_issue(4));
    expect(second.queuePosition, 1);
    expect(third.queuePosition, 2);
    expect(fourth.queuePosition, 3);
    expect(scheduler.activeCount, 1);

    expect(scheduler.dequeue(second.run.runId), isTrue);

    expect(runStore.load(second.run.runId), isNull);
    expect(scheduler.queuedRuns().map((r) => r.issueNumber), [3, 4]);
    expect(scheduler.queuePosition(second.run.runId), isNull);
    expect(scheduler.queuePosition(third.run.runId), 1);
    expect(scheduler.queuePosition(fourth.run.runId), 2);
    expect(scheduler.activeCount, 1);
    expect(
      runStore.listAll().where((r) => r.runId == second.run.runId),
      isEmpty,
    );
    expect(
      runStore.listAll().any((r) => r.outcome == RunOutcome.held),
      isFalse,
    );
    expect(runStore.load(first.run.runId)?.outcome, RunOutcome.running);
  });

  test('dequeue refuses active, missing, and non-queued runs', () {
    final scheduler = RunScheduler(engine: engine);

    final first = scheduler.enqueue(_issue(1));
    expect(first.wasStarted, isTrue);
    expect(scheduler.dequeue(first.run.runId), isFalse);
    expect(runStore.load(first.run.runId)?.outcome, RunOutcome.running);
    expect(first.cancelToken?.isCancelled, isFalse);
    expect(scheduler.activeCount, 1);

    expect(scheduler.dequeue('missing-run-id'), isFalse);

    FactoryRun persisted(String runId, int issue, RunOutcome outcome) =>
        FactoryRun(
          runId: runId,
          repo: 'owner/repo',
          issueNumber: issue,
          issueTitle: 'Issue $issue',
          branch: 'foundry/$runId',
          baseBranch: 'main',
          worktreePath: '',
          startedAt: DateTime(2026, 1, 1),
          outcome: outcome,
        );
    final held = persisted('held-run', 20, RunOutcome.held);
    final failed = persisted('failed-run', 21, RunOutcome.failed);
    final approval =
        persisted('approval-run', 22, RunOutcome.awaitingApproval);
    runStore
      ..save(held)
      ..save(failed)
      ..save(approval);

    for (final run in [held, failed, approval]) {
      expect(scheduler.dequeue(run.runId), isFalse, reason: run.runId);
      expect(runStore.load(run.runId)?.outcome, run.outcome);
    }
    expect(scheduler.activeCount, 1);
    expect(first.cancelToken?.isCancelled, isFalse);
  });

  test('dequeue removes a resume-queued run carrying checkpoints', () {
    final scheduler = RunScheduler(engine: engine);
    final resumeQueued = FactoryRun(
      runId: 'resume-queued-run',
      repo: 'owner/repo',
      issueNumber: 30,
      issueTitle: 'Resume me',
      branch: 'foundry/resume-queued-run',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime(2026, 1, 1),
      outcome: RunOutcome.queued,
      issueBrief: const IssueBrief(
        summary: 'Checkpointed brief',
        inScope: ['lib'],
      ),
    );
    runStore.save(resumeQueued);

    expect(scheduler.dequeue('resume-queued-run'), isTrue);
    expect(runStore.load('resume-queued-run'), isNull);
    expect(
      runStore.listAll().any((r) => r.outcome == RunOutcome.held),
      isFalse,
    );
  });

  test('re-enqueueing a dequeued issue is not a duplicate', () {
    final scheduler = RunScheduler(engine: engine);

    final first = scheduler.enqueue(_issue(1));
    final second = scheduler.enqueue(_issue(2));
    expect(second.wasQueued, isTrue);

    expect(scheduler.dequeue(second.run.runId), isTrue);

    final requeued = scheduler.enqueue(_issue(2));
    expect(requeued.isDuplicate, isFalse);
    expect(requeued.wasQueued, isTrue);
    expect(requeued.queuePosition, 1);
    expect(runStore.load(requeued.run.runId)?.outcome, RunOutcome.queued);

    // After the active run finishes, re-enqueueing starts a fresh run.
    scheduler.markFinished(first.run.runId);
    expect(scheduler.dequeue(requeued.run.runId), isTrue);
    final restarted = scheduler.enqueue(_issue(2));
    expect(restarted.isDuplicate, isFalse);
    expect(restarted.wasStarted, isTrue);
  });

  test('recoverStaleRuns marks orphaned running runs failed, preserves queued',
      () {
    final stale = FactoryRun(
      runId: 'stale-run-1',
      repo: 'owner/repo',
      issueNumber: 42,
      issueTitle: 'Stale',
      branch: 'foundry/stale-run-1',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime(2026, 1, 1),
      outcome: RunOutcome.running,
      currentNode: GraphNode.build,
      nodeStatuses: {GraphNode.build: NodeStatus.running},
    );
    final queued = FactoryRun(
      runId: 'queued-run-2',
      repo: 'owner/repo',
      issueNumber: 43,
      issueTitle: 'Queued',
      branch: 'foundry/queued-run-2',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime(2026, 1, 2),
      outcome: RunOutcome.queued,
    );
    runStore
      ..save(stale)
      ..save(queued);

    final scheduler = RunScheduler(engine: engine);
    expect(scheduler.recoverStaleRuns(), 1);

    final loadedStale = runStore.load('stale-run-1')!;
    expect(loadedStale.outcome, RunOutcome.failed);
    expect(loadedStale.reason, 'Interrupted on previous exit');
    expect(loadedStale.nodeStatuses[GraphNode.build], NodeStatus.failed);

    expect(runStore.load('queued-run-2')?.outcome, RunOutcome.queued);
  });

  test('persistSettings stores max_concurrent_runs', () {
    final cfgPath = p.join(tempDir.path, 'foundry.yaml');
    FoundryConfig.persistSettings(
      tempDir.path,
      provider: LlmProvider.mock,
      lmStudio: const LmStudioConfig(),
      maxConcurrentRuns: 3,
      configPath: cfgPath,
    );
    final loaded = FoundryConfig.load(tempDir.path, configPath: cfgPath);
    expect(loaded.maxConcurrentRuns, 3);
  });

  test('WorkstreamBoard ranks queued right after running', () {
    final running = FactoryRun(
      runId: 'r1',
      repo: 'o/r',
      issueNumber: 1,
      issueTitle: 'Running',
      branch: 'b1',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime(2026, 1, 1),
      outcome: RunOutcome.running,
    );
    final queued = FactoryRun(
      runId: 'r2',
      repo: 'o/r',
      issueNumber: 2,
      issueTitle: 'Queued',
      branch: 'b2',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime(2026, 1, 2),
      outcome: RunOutcome.queued,
    );
    final approval = FactoryRun(
      runId: 'r3',
      repo: 'o/r',
      issueNumber: 3,
      issueTitle: 'Approval',
      branch: 'b3',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime(2026, 1, 3),
      outcome: RunOutcome.awaitingApproval,
    );
    final projected = WorkstreamBoard.project(
      historyRuns: [approval, queued, running],
    );
    expect(projected.map((r) => r.runId), ['r1', 'r2', 'r3']);
  });
}
