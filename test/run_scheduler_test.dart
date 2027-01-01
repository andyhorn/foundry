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

  test('cancel stops orphaned persisted running run with no token', () {
    final orphan = FactoryRun(
      runId: 'orphan-1',
      repo: 'owner/repo',
      issueNumber: 42,
      issueTitle: 'Orphaned',
      branch: 'foundry/orphan-1',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime(2026, 1, 1),
      outcome: RunOutcome.running,
    );
    runStore.save(orphan);

    // Fresh scheduler: no reservation, no cancel token.
    final scheduler = RunScheduler(engine: engine);
    expect(scheduler.cancel('orphan-1'), isTrue);

    final loaded = runStore.load('orphan-1')!;
    expect(loaded.outcome, RunOutcome.held);
    expect(loaded.reason, 'cancelled-by-user');
    expect(loaded.completedAt, isNotNull);
    expect(loaded.currentNode, isNull);
    expect(
      loaded.nodeStatuses.values,
      isNot(contains(NodeStatus.running)),
    );
    expect(
      loaded.logs.where((l) => l.contains('✗ Cancelled by user.')),
      hasLength(1),
    );
    expect(scheduler.activeCount, 0);
  });

  test('cancel stops mid-node orphan, demoting running nodes', () {
    final orphan = FactoryRun(
      runId: 'orphan-mid-node',
      repo: 'owner/repo',
      issueNumber: 43,
      issueTitle: 'Mid-node orphan',
      branch: 'foundry/orphan-mid-node',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime(2026, 1, 1),
      outcome: RunOutcome.running,
      currentNode: GraphNode.build,
      nodeStatuses: {
        GraphNode.issueReview: NodeStatus.passed,
        GraphNode.plan: NodeStatus.passed,
        GraphNode.build: NodeStatus.running,
        GraphNode.verify: NodeStatus.pending,
      },
      planLoops: 1,
    );
    runStore.save(orphan);

    final scheduler = RunScheduler(engine: engine);
    expect(scheduler.cancel('orphan-mid-node'), isTrue);

    final loaded = runStore.load('orphan-mid-node')!;
    expect(loaded.outcome, RunOutcome.held);
    expect(loaded.reason, 'cancelled-by-user');
    expect(loaded.currentNode, isNull);
    expect(loaded.nodeStatuses[GraphNode.build], NodeStatus.failed);
    expect(loaded.nodeStatuses[GraphNode.issueReview], NodeStatus.passed);
    expect(loaded.nodeStatuses[GraphNode.plan], NodeStatus.passed);
    expect(loaded.nodeStatuses[GraphNode.verify], NodeStatus.pending);
    expect(loaded.planLoops, 1);
    expect(
      loaded.logs.where((l) => l.contains('✗ Cancelled by user.')),
      hasLength(1),
    );
  });

  test('cancel with active token signals only, leaving persisted run running',
      () {
    final scheduler = RunScheduler(engine: engine);
    final started = scheduler.enqueue(_issue(1));
    expect(started.wasStarted, isTrue);

    expect(scheduler.cancel(started.run.runId), isTrue);
    expect(started.cancelToken!.isCancelled, isTrue);
    expect(runStore.load(started.run.runId)?.outcome, RunOutcome.running);
    expect(scheduler.activeCount, 1);
  });

  test('cancel of token-less reservation releases slot and allows re-enqueue',
      () {
    final scheduler = RunScheduler(engine: engine);
    final started = scheduler.enqueue(_issue(1));
    expect(started.wasStarted, isTrue);
    expect(scheduler.activeCount, 1);

    scheduler.dropCancelTokenForTest(started.run.runId);
    expect(scheduler.cancelTokenFor(started.run.runId), isNull);
    expect(scheduler.activeCount, 1);

    expect(scheduler.cancel(started.run.runId), isTrue);
    expect(runStore.load(started.run.runId)?.outcome, RunOutcome.held);
    expect(scheduler.activeCount, 0);
    expect(scheduler.isIssueActiveOrQueued(1), isFalse);

    // maxConcurrentRuns: 1 — a leaked slot or _activeIssues entry would
    // queue or report this as a duplicate instead of starting.
    final again = scheduler.enqueue(_issue(1));
    expect(again.wasStarted, isTrue);
    expect(scheduler.activeCount, 1);
  });

  test('cancel of terminal, paused, or unknown runs returns false unmutated',
      () {
    final outcomes = [
      RunOutcome.held,
      RunOutcome.failed,
      RunOutcome.approved,
      RunOutcome.changesRequested,
      RunOutcome.awaitingInput,
      RunOutcome.awaitingApproval,
    ];
    final scheduler = RunScheduler(engine: engine);
    for (var i = 0; i < outcomes.length; i++) {
      final run = FactoryRun(
        runId: 'terminal-$i',
        repo: 'owner/repo',
        issueNumber: 100 + i,
        issueTitle: 'Terminal $i',
        branch: 'foundry/terminal-$i',
        baseBranch: 'main',
        worktreePath: '',
        startedAt: DateTime(2026, 1, 1),
        outcome: outcomes[i],
        reason: 'some-reason',
        completedAt: DateTime(2026, 1, 2),
      );
      run.log('pre-existing log');
      runStore.save(run);
      final before = runStore.load(run.runId)!.toJson();

      expect(scheduler.cancel(run.runId), isFalse, reason: outcomes[i].name);
      expect(runStore.load(run.runId)!.toJson(), before);
    }
    expect(scheduler.cancel('no-such-run'), isFalse);
  });

  test('rollbackDispatch reverts fresh started run to queued', () {
    final scheduler = RunScheduler(engine: engine);
    final started = scheduler.enqueue(_issue(1));
    expect(started.wasStarted, isTrue);
    expect(scheduler.activeCount, 1);

    expect(scheduler.rollbackDispatch(started.run.runId), isTrue);
    expect(runStore.load(started.run.runId)?.outcome, RunOutcome.queued);
    expect(scheduler.activeCount, 0);
    expect(scheduler.cancelTokenFor(started.run.runId), isNull);
    expect(scheduler.isIssueActiveOrQueued(1), isTrue);

    final launches = scheduler.nextToDispatch();
    expect(launches, hasLength(1));
    expect(launches.first.run.runId, started.run.runId);
    expect(scheduler.activeCount, 1);
  });

  test('rollbackDispatch preserves resume checkpoints', () {
    final resumeFrom = FactoryRun(
      runId: 'resume-1',
      repo: 'owner/repo',
      issueNumber: 7,
      issueTitle: 'Resume me',
      branch: 'foundry/resume-1',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime(2026, 1, 1),
      outcome: RunOutcome.failed,
      currentNode: GraphNode.plan,
      nodeStatuses: {
        GraphNode.issueReview: NodeStatus.passed,
        GraphNode.plan: NodeStatus.pending,
        GraphNode.build: NodeStatus.pending,
      },
      issueBrief: const IssueBrief(
        summary: 'Brief',
        inScope: ['thing'],
        acceptanceCriteria: ['works'],
      ),
      planLoops: 2,
      buildLoops: 1,
    );
    runStore.save(resumeFrom);

    final scheduler = RunScheduler(engine: engine);
    final started = scheduler.enqueue(_issue(7), resumeFrom: resumeFrom);
    expect(started.wasStarted, isTrue);
    expect(started.run.runId, 'resume-1');

    expect(scheduler.rollbackDispatch('resume-1'), isTrue);
    final loaded = runStore.load('resume-1')!;
    expect(loaded.outcome, RunOutcome.queued);
    expect(loaded.currentNode, GraphNode.plan);
    expect(loaded.planLoops, 2);
    expect(loaded.buildLoops, 1);
    expect(loaded.issueBrief?.summary, 'Brief');
    expect(loaded.nodeStatuses[GraphNode.issueReview], NodeStatus.passed);
    expect(loaded.nodeStatuses[GraphNode.plan], NodeStatus.pending);
    expect(scheduler.activeCount, 0);

    final launches = scheduler.nextToDispatch();
    expect(launches, hasLength(1));
    expect(launches.first.isResume, isTrue);
    expect(launches.first.run.runId, 'resume-1');
  });

  test('rollbackDispatch refuses progressed runs and leaves slot intact', () {
    final scheduler = RunScheduler(engine: engine);
    final started = scheduler.enqueue(_issue(1));
    expect(started.wasStarted, isTrue);

    final progressed = runStore.load(started.run.runId)!;
    progressed.currentNode = GraphNode.issueReview;
    progressed.nodeStatuses[GraphNode.issueReview] = NodeStatus.running;
    progressed.log('▶ Issue Review');
    runStore.save(progressed);
    final before = runStore.load(started.run.runId)!.toJson();

    expect(scheduler.rollbackDispatch(started.run.runId), isFalse);
    expect(runStore.load(started.run.runId)?.outcome, RunOutcome.running);
    expect(scheduler.activeCount, 1);
    expect(started.cancelToken!.isCancelled, isFalse);
    expect(runStore.load(started.run.runId)!.toJson(), before);
  });

  test('rollbackDispatch refuses terminal and unknown runs', () {
    final scheduler = RunScheduler(engine: engine);
    final held = FactoryRun(
      runId: 'held-1',
      repo: 'owner/repo',
      issueNumber: 9,
      issueTitle: 'Held',
      branch: 'foundry/held-1',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime(2026, 1, 1),
      outcome: RunOutcome.held,
    );
    runStore.save(held);
    final before = runStore.load('held-1')!.toJson();

    expect(scheduler.rollbackDispatch('held-1'), isFalse);
    expect(runStore.load('held-1')!.toJson(), before);
    expect(scheduler.rollbackDispatch('no-such-run'), isFalse);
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

  FactoryRun queuedRun({
    required String runId,
    required int issueNumber,
    required DateTime startedAt,
    int? queueOrder,
    RunOutcome outcome = RunOutcome.queued,
  }) =>
      FactoryRun(
        runId: runId,
        repo: 'o/r',
        issueNumber: issueNumber,
        issueTitle: 'Issue $issueNumber',
        branch: 'foundry/$runId',
        baseBranch: 'main',
        worktreePath: '',
        startedAt: startedAt,
        outcome: outcome,
        queueOrder: queueOrder,
      );

  Map<String, Map<String, Object?>> persistedSnapshots() => {
        for (final run in runStore.listAll()) run.runId: run.toJson(),
      };

  test('moveQueuedUp swaps with predecessor and renumbers (AC-1)', () {
    final scheduler = RunScheduler(engine: engine);
    final first = scheduler.enqueue(_issue(1));
    final second = scheduler.enqueue(_issue(2));
    final third = scheduler.enqueue(_issue(3));
    final fourth = scheduler.enqueue(_issue(4));
    expect(first.wasStarted, isTrue);
    expect(
      scheduler.queuedRuns().map((r) => r.issueNumber),
      [2, 3, 4],
    );

    expect(scheduler.moveQueuedUp(third.run.runId), isTrue);
    expect(
      scheduler.queuedRuns().map((r) => r.issueNumber),
      [3, 2, 4],
    );
    expect(scheduler.queuePosition(third.run.runId), 1);
    expect(scheduler.queuePosition(second.run.runId), 2);
    expect(scheduler.queuePosition(fourth.run.runId), 3);

    expect(scheduler.moveQueuedUp(fourth.run.runId), isTrue);
    expect(scheduler.moveQueuedUp(fourth.run.runId), isTrue);
    expect(
      scheduler.queuedRuns().map((r) => r.issueNumber),
      [4, 3, 2],
    );
    expect(scheduler.queuePosition(fourth.run.runId), 1);
  });

  test('moveQueuedUp no-ops leave persisted state unchanged (AC-2)', () {
    final scheduler = RunScheduler(engine: engine);
    final first = scheduler.enqueue(_issue(1));
    final second = scheduler.enqueue(_issue(2));
    final third = scheduler.enqueue(_issue(3));
    final awaitingInput = queuedRun(
      runId: 'awaiting-input-run',
      issueNumber: 10,
      startedAt: DateTime(2026, 1, 10),
      outcome: RunOutcome.awaitingInput,
    );
    final awaitingApproval = queuedRun(
      runId: 'awaiting-approval-run',
      issueNumber: 11,
      startedAt: DateTime(2026, 1, 11),
      outcome: RunOutcome.awaitingApproval,
    );
    final terminal = queuedRun(
      runId: 'terminal-run',
      issueNumber: 12,
      startedAt: DateTime(2026, 1, 12),
      outcome: RunOutcome.failed,
    );
    runStore
      ..save(awaitingInput)
      ..save(awaitingApproval)
      ..save(terminal);

    final before = persistedSnapshots();
    expect(scheduler.moveQueuedUp(second.run.runId), isFalse); // front
    expect(scheduler.moveQueuedUp(first.run.runId), isFalse); // running
    expect(scheduler.moveQueuedUp(awaitingInput.runId), isFalse);
    expect(scheduler.moveQueuedUp(awaitingApproval.runId), isFalse);
    expect(scheduler.moveQueuedUp(terminal.runId), isFalse);
    expect(scheduler.moveQueuedUp('unknown-run-id'), isFalse);
    expect(persistedSnapshots(), before);
    expect(
      scheduler.queuedRuns().map((r) => r.issueNumber),
      [2, 3],
    );
    expect(third.run.runId, isNotEmpty);
  });

  test('queueOrder round-trips and legacy JSON orders by startedAt/runId', () {
    final explicit = queuedRun(
      runId: 'explicit-run',
      issueNumber: 1,
      startedAt: DateTime(2026, 1, 1),
      queueOrder: 7,
    );
    expect(explicit.toJson()['queueOrder'], 7);
    final restored = FactoryRun.fromJson(explicit.toJson());
    expect(restored.queueOrder, 7);
    expect(restored.startedAt, explicit.startedAt);

    // Hand-written JSON without the field loads as null.
    final legacyJson = <String, Object?>{
      'runId': 'legacy-run',
      'repo': 'o/r',
      'issueNumber': 2,
      'issueTitle': 'Legacy',
      'branch': 'b',
      'baseBranch': 'main',
      'worktreePath': '',
      'startedAt': DateTime(2026, 1, 2).toIso8601String(),
      'outcome': 'queued',
    };
    expect(FactoryRun.fromJson(legacyJson).queueOrder, isNull);

    // Non-numeric values load as null without throwing.
    for (final bad in <Object?>['high', true, <String>['x'], {'v': 1}]) {
      expect(
        FactoryRun.fromJson({...legacyJson, 'queueOrder': bad}).queueOrder,
        isNull,
      );
    }

    // All-legacy ordering: startedAt ascending, then runId ascending.
    final later = queuedRun(
      runId: 'b-run',
      issueNumber: 3,
      startedAt: DateTime(2026, 1, 3),
    );
    final earlier = queuedRun(
      runId: 'a-run',
      issueNumber: 4,
      startedAt: DateTime(2026, 1, 2),
    );
    final sameTime = queuedRun(
      runId: 'c-run',
      issueNumber: 5,
      startedAt: DateTime(2026, 1, 2),
    );
    runStore
      ..save(later)
      ..save(sameTime)
      ..save(earlier);
    final scheduler = RunScheduler(engine: engine);
    expect(
      scheduler.queuedRuns().map((r) => r.runId),
      ['a-run', 'c-run', 'b-run'],
    );
  });

  test('mixed legacy/explicit comparator: legacy sorts first', () {
    final legacyLater = queuedRun(
      runId: 'legacy-later',
      issueNumber: 1,
      startedAt: DateTime(2026, 1, 5),
    );
    final explicitEarlier = queuedRun(
      runId: 'explicit-earlier',
      issueNumber: 2,
      startedAt: DateTime(2026, 1, 1),
      queueOrder: 1,
    );
    final explicitLater = queuedRun(
      runId: 'explicit-later',
      issueNumber: 3,
      startedAt: DateTime(2026, 1, 2),
      queueOrder: 2,
    );
    runStore
      ..save(explicitLater)
      ..save(explicitEarlier)
      ..save(legacyLater);
    final scheduler = RunScheduler(engine: engine);
    expect(
      scheduler.queuedRuns().map((r) => r.runId),
      ['legacy-later', 'explicit-earlier', 'explicit-later'],
    );
  });

  test('move persists across a fresh store/scheduler and keeps startedAt (AC-3)',
      () {
    final scheduler = RunScheduler(engine: engine);
    scheduler.enqueue(_issue(1));
    final second = scheduler.enqueue(_issue(2));
    final third = scheduler.enqueue(_issue(3));
    final fourth = scheduler.enqueue(_issue(4));
    final startedAtBefore = {
      for (final r in [second, third, fourth]) r.run.runId: r.run.startedAt,
    };

    expect(scheduler.moveQueuedUp(third.run.runId), isTrue);

    final freshStore = RunStore(tempDir.path);
    final freshEngine = AgentGraphEngine(
      config: const FoundryConfig(maxConcurrentRuns: 1),
      llm: MockLlmClient(),
      github: MockGitHubClient(),
      repoPath: tempDir.path,
      runStore: freshStore,
      dryRun: false,
    );
    final freshScheduler = RunScheduler(engine: freshEngine);
    expect(
      freshScheduler.queuedRuns().map((r) => r.issueNumber),
      [3, 2, 4],
    );
    expect(freshScheduler.queuePosition(third.run.runId), 1);
    for (final entry in startedAtBefore.entries) {
      expect(freshStore.load(entry.key)!.startedAt, entry.value);
    }
    expect(freshStore.load(third.run.runId)!.queueOrder, 1);
    expect(freshStore.load(second.run.runId)!.queueOrder, 2);
    expect(freshStore.load(fourth.run.runId)!.queueOrder, 3);
  });

  test('enqueue appends behind legacy and explicit queued runs (AC-4)', () {
    final legacy = queuedRun(
      runId: 'legacy-run',
      issueNumber: 20,
      startedAt: DateTime(2026, 1, 1),
    );
    final explicit = queuedRun(
      runId: 'explicit-run',
      issueNumber: 21,
      startedAt: DateTime(2026, 1, 2),
      queueOrder: 5,
    );
    runStore
      ..save(legacy)
      ..save(explicit);

    final scheduler = RunScheduler(engine: engine);
    // Occupy the single slot so the new run queues behind the seeded runs.
    expect(scheduler.enqueue(_issue(1)).wasStarted, isTrue);
    final result = scheduler.enqueue(_issue(22));
    expect(result.wasQueued, isTrue);
    expect(result.queuePosition, 3);
    expect(
      scheduler.queuedRuns().map((r) => r.runId),
      ['legacy-run', 'explicit-run', result.run.runId],
    );
    expect(scheduler.queuePosition(result.run.runId), 3);
    expect(runStore.load(result.run.runId)!.queueOrder, 6);
  });

  test('dispatch follows moved queue order (AC-5)', () {
    final scheduler = RunScheduler(engine: engine);
    final first = scheduler.enqueue(_issue(1));
    final second = scheduler.enqueue(_issue(2));
    final third = scheduler.enqueue(_issue(3));

    expect(scheduler.moveQueuedUp(third.run.runId), isTrue);
    scheduler.markFinished(first.run.runId);
    final firstLaunch = scheduler.nextToDispatch();
    expect(firstLaunch, hasLength(1));
    expect(firstLaunch.first.run.issueNumber, 3);

    scheduler.markFinished(third.run.runId);
    final secondLaunch = scheduler.nextToDispatch();
    expect(secondLaunch, hasLength(1));
    expect(secondLaunch.first.run.issueNumber, 2);
    expect(second.run.runId, isNotEmpty);
  });

  test('WorkstreamBoard queued rank follows queueOrder, dedup unchanged (AC-7)',
      () {
    final queuedNewest = queuedRun(
      runId: 'queued-newest',
      issueNumber: 1,
      startedAt: DateTime(2026, 1, 10),
      queueOrder: 2,
    );
    final queuedOldest = queuedRun(
      runId: 'queued-oldest',
      issueNumber: 2,
      startedAt: DateTime(2026, 1, 1),
      queueOrder: 1,
    );
    final runningNewest = queuedRun(
      runId: 'running-newest',
      issueNumber: 3,
      startedAt: DateTime(2026, 1, 20),
      outcome: RunOutcome.running,
    );
    final runningOldest = queuedRun(
      runId: 'running-oldest',
      issueNumber: 4,
      startedAt: DateTime(2026, 1, 5),
      outcome: RunOutcome.running,
    );
    final projected = WorkstreamBoard.project(
      historyRuns: [queuedNewest, runningOldest, queuedOldest, runningNewest],
    );
    // Running stays newest-first; queued follows explicit queueOrder.
    expect(
      projected.map((r) => r.runId),
      ['running-newest', 'running-oldest', 'queued-oldest', 'queued-newest'],
    );

    // Legacy queued runs fall back to startedAt ascending, then runId.
    final legacyLater = queuedRun(
      runId: 'legacy-later',
      issueNumber: 5,
      startedAt: DateTime(2026, 1, 9),
    );
    final legacyEarlier = queuedRun(
      runId: 'legacy-earlier',
      issueNumber: 6,
      startedAt: DateTime(2026, 1, 3),
    );
    final legacyProjected = WorkstreamBoard.project(
      historyRuns: [legacyLater, legacyEarlier],
    );
    expect(
      legacyProjected.map((r) => r.runId),
      ['legacy-earlier', 'legacy-later'],
    );

    // Mixed: legacy precedes explicit even with a later startedAt.
    final mixed = WorkstreamBoard.project(
      historyRuns: [
        queuedRun(
          runId: 'explicit',
          issueNumber: 7,
          startedAt: DateTime(2026, 1, 1),
          queueOrder: 1,
        ),
        queuedRun(
          runId: 'legacy',
          issueNumber: 8,
          startedAt: DateTime(2026, 1, 8),
        ),
      ],
    );
    expect(mixed.map((r) => r.runId), ['legacy', 'explicit']);

    // Dedup still picks the latest startedAt per issue, even when the older
    // run has a better queueOrder.
    final olderBetterOrder = queuedRun(
      runId: 'older-better',
      issueNumber: 9,
      startedAt: DateTime(2026, 1, 1),
      queueOrder: 1,
    );
    final newerWorseOrder = queuedRun(
      runId: 'newer-worse',
      issueNumber: 9,
      startedAt: DateTime(2026, 1, 9),
      queueOrder: 99,
    );
    final deduped = WorkstreamBoard.project(
      historyRuns: [olderBetterOrder, newerWorseOrder],
    );
    expect(deduped.map((r) => r.runId), ['newer-worse']);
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
