import 'dart:convert';
import 'dart:io';

import 'package:foundry/foundry.dart';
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

/// A persisted run with the new command state populated, for scheduler
/// preservation tests.
FactoryRun _seededRun({
  required String runId,
  required int issueNumber,
  RunOutcome outcome = RunOutcome.failed,
  GraphNode? currentNode = GraphNode.build,
  int? queueOrder,
  String? parentRunId,
  int? parentIssueNumber,
  String baseBranch = 'main',
  bool mergePaused = true,
  bool planApproved = true,
  List<ReworkRecord>? reworkHistory,
  List<PrRecord>? prs,
}) =>
    FactoryRun(
      runId: runId,
      repo: 'owner/repo',
      issueNumber: issueNumber,
      issueTitle: 'Issue $issueNumber',
      branch: 'foundry/$runId',
      baseBranch: baseBranch,
      worktreePath: '',
      startedAt: DateTime(2026, 1, 1),
      outcome: outcome,
      currentNode: currentNode,
      nodeStatuses: {
        GraphNode.issueReview: NodeStatus.passed,
        GraphNode.plan: NodeStatus.passed,
        GraphNode.planReview: NodeStatus.passed,
        GraphNode.build: NodeStatus.failed,
        GraphNode.verify: NodeStatus.pending,
      },
      issueBrief: const IssueBrief(
        summary: 'Seeded brief',
        inScope: ['lib'],
        acceptanceCriteria: ['works'],
      ),
      plan: const PlanSpec(
        summary: 'Seeded plan',
        slices: [
          PlanSlice(id: 'slice-1', title: 'Core', description: 'Do it'),
        ],
      ),
      planLoops: 2,
      buildLoops: 1,
      verifyResults: const [
        VerifyResult(command: 'mock-verify', exitCode: 0, output: 'ok'),
      ],
      reviews: const [
        ReviewVerdict(
          node: GraphNode.planReview,
          approved: true,
          summary: 'Plan ok',
        ),
      ],
      prs: prs ??
          const [
            PrRecord(
              number: 42,
              title: 'Seeded PR',
              url: 'https://example.com/pull/42',
              headBranch: 'foundry/seeded',
              baseBranch: 'main',
            ),
          ],
      logs: const ['seeded log'],
      parentRunId: parentRunId,
      parentIssueNumber: parentIssueNumber,
      queueOrder: queueOrder,
      mergePaused: mergePaused,
      planApproved: planApproved,
      reworkHistory: reworkHistory ??
          [
            ReworkRecord(
              fromNode: GraphNode.codeReview,
              toNode: GraphNode.build,
              feedback: 'Tighten the diff',
              requestedAt: DateTime(2026, 1, 2),
            ),
          ],
    );

void _expectCommandError(
  Object? Function() body, {
  required EngineCommandErrorCode code,
  required String? runId,
  required String? currentState,
  int? issueNumber,
}) {
  expect(
    body,
    throwsA(
      isA<EngineCommandError>()
          .having((e) => e.code, 'code', code)
          .having((e) => e.runId, 'runId', runId)
          .having((e) => e.currentState, 'currentState', currentState)
          .having((e) => e.issueNumber, 'issueNumber', issueNumber),
    ),
  );
}

void main() {
  late Directory tempDir;
  late RunStore runStore;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('foundry_commands_test_');
    runStore = RunStore(tempDir.path);
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  AgentGraphEngine engine({
    FoundryConfig config = const FoundryConfig(),
    LlmClient? llm,
    GitHubClient? github,
    bool dryRun = true,
  }) =>
      AgentGraphEngine(
        config: config,
        llm: llm ?? MockLlmClient(),
        github: github ?? MockGitHubClient(),
        repoPath: tempDir.path,
        runStore: runStore,
        dryRun: dryRun,
      );

  group('FactoryRun JSON round-trip (AC-7)', () {
    test('round-trips mergePaused, planApproved, and reworkHistory', () {
      final run = _seededRun(runId: 'rt-1', issueNumber: 1);
      runStore.save(run);

      final loaded = runStore.load('rt-1')!;
      expect(loaded.mergePaused, isTrue);
      expect(loaded.planApproved, isTrue);
      expect(loaded.reworkHistory, hasLength(1));
      expect(loaded.reworkHistory.single.fromNode, GraphNode.codeReview);
      expect(loaded.reworkHistory.single.toNode, GraphNode.build);
      expect(loaded.reworkHistory.single.feedback, 'Tighten the diff');
      expect(
        loaded.reworkHistory.single.requestedAt,
        DateTime(2026, 1, 2),
      );

      final listed = runStore.listAll().singleWhere((r) => r.runId == 'rt-1');
      expect(listed.mergePaused, isTrue);
      expect(listed.planApproved, isTrue);
      expect(listed.reworkHistory, hasLength(1));
    });

    test('legacy JSON without the new fields loads with defaults', () {
      final legacyJson = <String, Object?>{
        'runId': 'legacy-1',
        'repo': 'o/r',
        'issueNumber': 2,
        'issueTitle': 'Legacy',
        'branch': 'foundry/legacy-1',
        'baseBranch': 'main',
        'worktreePath': '',
        'startedAt': DateTime(2026, 1, 2).toIso8601String(),
        'outcome': 'held',
      };
      final file = File(p.join(runStore.runsDir.path, 'legacy-1.json'));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(jsonEncode(legacyJson));

      final loaded = runStore.load('legacy-1')!;
      expect(loaded.mergePaused, isFalse);
      expect(loaded.planApproved, isFalse);
      expect(loaded.reworkHistory, isEmpty);
      expect(runStore.listAll().single.runId, 'legacy-1');
    });

    test('rework record with null fromNode round-trips as null', () {
      final run = _seededRun(
        runId: 'null-from',
        issueNumber: 3,
        reworkHistory: [
          ReworkRecord(
            fromNode: null,
            toNode: GraphNode.plan,
            feedback: 'Replan',
            requestedAt: DateTime(2026, 1, 3),
          ),
        ],
      );
      runStore.save(run);
      final loaded = runStore.load('null-from')!;
      expect(loaded.reworkHistory.single.fromNode, isNull);
      expect(loaded.reworkHistory.single.toNode, GraphNode.plan);
    });
  });

  group('plan-approval gate (AC-3)', () {
    test('gate pauses before build; approvePlan advances and persists', () async {
      final eng = engine(
        config: const FoundryConfig(planApprovalGateEnabled: true),
      );
      final events = <RunEvent>[];
      final run = await eng.run(_issue(101), onEvent: events.add);

      expect(run.outcome, RunOutcome.awaitingPlanApproval);
      expect(run.completedAt, isNull);
      expect(run.currentNode, GraphNode.planReview);
      expect(run.nodeStatuses[GraphNode.planReview], NodeStatus.waiting);
      expect(run.planApproved, isFalse);
      expect(run.plan, isNotNull);
      expect(run.prs, isEmpty);
      expect(events.whereType<RunFinishedEvent>(), hasLength(1));

      // Dry-run runs are not persisted by engine.run; seed the paused
      // snapshot so approvePlan can load it.
      runStore.save(run);
      final before = runStore.load(run.runId)!.toJson();
      expect(before['outcome'], 'awaitingPlanApproval');
      expect(before['planApproved'], isFalse);

      final approvedEvents = <RunEvent>[];
      final approved = eng.approvePlan(run.runId, onEvent: approvedEvents.add);
      expect(approved.outcome, RunOutcome.held);
      expect(approved.currentNode, GraphNode.build);
      expect(approved.planApproved, isTrue);
      expect(approved.nodeStatuses[GraphNode.planReview], NodeStatus.passed);
      expect(approved.completedAt, isNull);
      expect(approved.reason, 'plan-approved');
      expect(
        approvedEvents.whereType<NodeCompletedEvent>().single.node,
        GraphNode.planReview,
      );
      expect(
        approvedEvents.whereType<NodeCompletedEvent>().single.status,
        NodeStatus.passed,
      );

      final reloaded = runStore.load(run.runId)!;
      expect(reloaded.outcome, RunOutcome.held);
      expect(reloaded.planApproved, isTrue);
      expect(reloaded.currentNode, GraphNode.build);

      // Second approvePlan: invalid_state, JSON unchanged.
      final afterFirst = runStore.load(run.runId)!.toJson();
      _expectCommandError(
        () => eng.approvePlan(run.runId),
        code: EngineCommandErrorCode.invalidState,
        runId: run.runId,
        currentState: 'held',
      );
      expect(runStore.load(run.runId)!.toJson(), afterFirst);
    });

    test('gate disabled: approvePlan throws gate_disabled, JSON unchanged', () async {
      final eng = engine();
      final run = await eng.run(_issue(101));
      expect(run.outcome, RunOutcome.awaitingApproval);
      expect(run.planApproved, isTrue);
      runStore.save(run);

      final before = runStore.load(run.runId)!.toJson();
      _expectCommandError(
        () => eng.approvePlan(run.runId),
        code: EngineCommandErrorCode.gateDisabled,
        runId: run.runId,
        currentState: 'awaitingApproval',
      );
      expect(runStore.load(run.runId)!.toJson(), before);
    });

    test('gate_disabled takes precedence over invalid_state', () {
      final eng = engine();
      final queued = _seededRun(
        runId: 'queued-1',
        issueNumber: 5,
        outcome: RunOutcome.queued,
      );
      runStore.save(queued);
      _expectCommandError(
        () => eng.approvePlan('queued-1'),
        code: EngineCommandErrorCode.gateDisabled,
        runId: 'queued-1',
        currentState: 'queued',
      );
    });

    test('approvePlan on unknown run throws not_found with null currentState', () {
      final eng = engine(
        config: const FoundryConfig(planApprovalGateEnabled: true),
      );
      _expectCommandError(
        () => eng.approvePlan('no-such-run'),
        code: EngineCommandErrorCode.notFound,
        runId: 'no-such-run',
        currentState: null,
      );
    });

    test('resume from awaitingPlanApproval re-pauses with gate on, proceeds with gate off',
        () async {
      final gated = engine(
        config: const FoundryConfig(planApprovalGateEnabled: true),
      );
      final paused = await gated.run(_issue(101));
      expect(paused.outcome, RunOutcome.awaitingPlanApproval);

      // Gate still on: re-pause immediately, no plan regeneration.
      final repaued = await gated.run(_issue(101), resumeFrom: paused);
      expect(repaued.outcome, RunOutcome.awaitingPlanApproval);
      expect(repaued.currentNode, GraphNode.planReview);
      expect(repaued.planApproved, isFalse);
      expect(repaued.planLoops, paused.planLoops);

      // Gate off: proceeds to build on the persisted plan.
      final ungated = engine();
      final resumed = await ungated.run(_issue(101), resumeFrom: paused);
      expect(resumed.outcome, RunOutcome.awaitingApproval);
      expect(resumed.planApproved, isTrue);
      expect(resumed.prs, hasLength(1));
    });
  });

  group('pause_merge (AC-4)', () {
    test('pause/resume emits WaitStateChangedEvent and persists flag', () async {
      final eng = engine();
      final run = await eng.run(_issue(101));
      expect(run.outcome, RunOutcome.awaitingApproval);
      runStore.save(run);

      final events = <RunEvent>[];
      final paused = eng.pauseMerge(run.runId, true, onEvent: events.add);
      expect(paused.mergePaused, isTrue);
      expect(runStore.load(run.runId)!.mergePaused, isTrue);
      final pauseEvent = events.whereType<WaitStateChangedEvent>().single;
      expect(pauseEvent.waitState, WaitState.mergePaused);
      expect(pauseEvent.waitState.wireName, 'merge_paused');
      expect(pauseEvent.previousWaitState, WaitState.none);

      final resumeEvents = <RunEvent>[];
      final resumed = eng.pauseMerge(run.runId, false, onEvent: resumeEvents.add);
      expect(resumed.mergePaused, isFalse);
      expect(runStore.load(run.runId)!.mergePaused, isFalse);
      final resumeEvent = resumeEvents.whereType<WaitStateChangedEvent>().single;
      expect(resumeEvent.waitState, WaitState.none);
      expect(resumeEvent.waitState.wireName, 'none');
      expect(resumeEvent.previousWaitState, WaitState.mergePaused);
    });

    test('repeated same-value call is an idempotent no-op', () async {
      final eng = engine();
      final run = await eng.run(_issue(101));
      runStore.save(run);
      eng.pauseMerge(run.runId, true);
      final before = runStore.load(run.runId)!.toJson();

      final events = <RunEvent>[];
      final again = eng.pauseMerge(run.runId, true, onEvent: events.add);
      expect(again.mergePaused, isTrue);
      expect(events, isEmpty);
      expect(runStore.load(run.runId)!.toJson(), before);
    });

    test('invalid states return typed errors with no mutation', () {
      final eng = engine();
      final queued = _seededRun(
        runId: 'q-1',
        issueNumber: 1,
        outcome: RunOutcome.queued,
        prs: const [],
      );
      final noPr = _seededRun(
        runId: 'no-pr',
        issueNumber: 2,
        outcome: RunOutcome.awaitingApproval,
        prs: const [],
      );
      final terminal = _seededRun(
        runId: 'term-1',
        issueNumber: 3,
        outcome: RunOutcome.approved,
      );
      runStore
        ..save(queued)
        ..save(noPr)
        ..save(terminal);

      for (final (run, state) in [
        (queued, 'queued'),
        (noPr, 'awaitingApproval'),
        (terminal, 'approved'),
      ]) {
        final before = runStore.load(run.runId)!.toJson();
        _expectCommandError(
          () => eng.pauseMerge(run.runId, true),
          code: EngineCommandErrorCode.invalidState,
          runId: run.runId,
          currentState: state,
        );
        expect(runStore.load(run.runId)!.toJson(), before);
      }
      _expectCommandError(
        () => eng.pauseMerge('missing', true),
        code: EngineCommandErrorCode.notFound,
        runId: 'missing',
        currentState: null,
      );
    });

    test('held run with PRs is at the merge gate', () {
      final eng = engine();
      final held = _seededRun(
        runId: 'held-pr',
        issueNumber: 9,
        outcome: RunOutcome.held,
        currentNode: null,
      );
      runStore.save(held);
      expect(eng.pauseMerge('held-pr', true).mergePaused, isTrue);
    });

    test('mergePaused blocks approveRun(merge: true) via persisted state', () async {
      final github = MockGitHubClient();
      final eng = engine(github: github);
      final run = await eng.run(_issue(101));
      runStore.save(run);
      eng.pauseMerge(run.runId, true);

      // Stale in-memory object still says mergePaused == false.
      final stale = runStore.load(run.runId)!;
      stale.mergePaused = false;
      await expectLater(
        eng.approveRun(stale, merge: true),
        throwsA(
          isA<EngineCommandError>()
              .having((e) => e.code, 'code', EngineCommandErrorCode.mergePaused)
              .having((e) => e.runId, 'runId', run.runId)
              .having((e) => e.currentState, 'currentState', 'awaitingApproval'),
        ),
      );
      expect(github.mergedPrs, isEmpty);
      expect(runStore.load(run.runId)!.outcome, RunOutcome.awaitingApproval);
    });

    test('mergeStack pre-scans and merges nothing when a member is paused', () async {
      final github = MockGitHubClient();
      final eng = engine(github: github);
      final root = _seededRun(
        runId: 'stack-root',
        issueNumber: 1,
        outcome: RunOutcome.awaitingApproval,
        mergePaused: false,
      );
      root.stackId = 'stack-1';
      final child = _seededRun(
        runId: 'stack-child',
        issueNumber: 2,
        outcome: RunOutcome.awaitingApproval,
        mergePaused: true,
      );
      child.stackId = 'stack-1';
      child.parentRunId = 'stack-root';
      child.parentIssueNumber = 1;
      runStore
        ..save(root)
        ..save(child);

      await expectLater(
        eng.mergeStack(root),
        throwsA(
          isA<EngineCommandError>()
              .having((e) => e.code, 'code', EngineCommandErrorCode.mergePaused)
              .having((e) => e.runId, 'runId', 'stack-child'),
        ),
      );
      expect(github.mergedPrs, isEmpty);
      expect(runStore.load('stack-root')!.outcome, RunOutcome.awaitingApproval);
    });
  });

  group('request_changes (AC-5)', () {
    test('approved plan: back-edge to build, preserves upstream artifacts', () async {
      final eng = engine();
      final run = await eng.run(_issue(101));
      expect(run.outcome, RunOutcome.awaitingApproval);
      runStore.save(run);
      final briefBefore = run.issueBrief;
      final planBefore = run.plan;
      final reviewsBefore = run.reviews.length;
      final verifyBefore = run.verifyResults.length;
      final prsBefore = run.prs.length;

      final events = <RunEvent>[];
      final changed = eng.requestChanges(
        run.runId,
        '  Tighten the diff  ',
        onEvent: events.add,
      );
      expect(changed.outcome, RunOutcome.held);
      expect(changed.currentNode, GraphNode.build);
      expect(changed.reason, 'changes-requested');
      expect(changed.completedAt, isNull);
      expect(changed.nodeStatuses[GraphNode.issueReview], NodeStatus.passed);
      expect(changed.nodeStatuses[GraphNode.plan], NodeStatus.passed);
      expect(changed.nodeStatuses[GraphNode.planReview], NodeStatus.passed);
      expect(changed.nodeStatuses[GraphNode.build], NodeStatus.pending);
      expect(changed.nodeStatuses[GraphNode.verify], NodeStatus.pending);
      expect(changed.nodeStatuses[GraphNode.awaitApproval], NodeStatus.pending);
      expect(changed.issueBrief?.summary, briefBefore?.summary);
      expect(changed.plan?.summary, planBefore?.summary);
      expect(changed.reviews, hasLength(reviewsBefore));
      expect(changed.verifyResults, hasLength(verifyBefore));
      expect(changed.prs, hasLength(prsBefore));
      expect(changed.reworkHistory, hasLength(1));
      expect(changed.reworkHistory.single.fromNode, GraphNode.awaitApproval);
      expect(changed.reworkHistory.single.toNode, GraphNode.build);
      expect(changed.reworkHistory.single.feedback, 'Tighten the diff');

      final backEdge = events.whereType<ReworkBackEdgeEvent>().single;
      expect(backEdge.fromNode, GraphNode.awaitApproval);
      expect(backEdge.toNode, GraphNode.build);
      expect(backEdge.feedback, 'Tighten the diff');
      expect(
        events.whereType<NodeCompletedEvent>().where(
          (e) => e.status == NodeStatus.passed,
        ),
        isEmpty,
      );

      final reloaded = runStore.load(run.runId)!;
      expect(reloaded.outcome, RunOutcome.held);
      expect(reloaded.reworkHistory.single.feedback, 'Tighten the diff');
    });

    test('unapproved plan: back-edge to plan, plan regenerated on resume', () async {
      final eng = engine(
        config: const FoundryConfig(planApprovalGateEnabled: true),
      );
      final paused = await eng.run(_issue(101));
      expect(paused.outcome, RunOutcome.awaitingPlanApproval);
      runStore.save(paused);

      final changed = eng.requestChanges(paused.runId, 'Replan the slices');
      expect(changed.outcome, RunOutcome.held);
      expect(changed.currentNode, GraphNode.plan);
      expect(changed.nodeStatuses[GraphNode.issueReview], NodeStatus.passed);
      expect(changed.nodeStatuses[GraphNode.plan], NodeStatus.pending);
      expect(changed.nodeStatuses[GraphNode.planReview], NodeStatus.pending);
      expect(changed.reworkHistory.single.toNode, GraphNode.plan);
      expect(changed.planApproved, isFalse);
    });

    test('empty feedback and invalid states return typed errors, no mutation', () {
      final eng = engine();
      final held = _seededRun(
        runId: 'held-1',
        issueNumber: 1,
        outcome: RunOutcome.held,
      );
      final queued = _seededRun(
        runId: 'queued-1',
        issueNumber: 2,
        outcome: RunOutcome.queued,
      );
      final terminal = _seededRun(
        runId: 'term-1',
        issueNumber: 3,
        outcome: RunOutcome.approved,
      );
      runStore
        ..save(held)
        ..save(queued)
        ..save(terminal);

      final beforeHeld = runStore.load('held-1')!.toJson();
      _expectCommandError(
        () => eng.requestChanges('held-1', '   '),
        code: EngineCommandErrorCode.emptyFeedback,
        runId: 'held-1',
        currentState: 'held',
      );
      expect(runStore.load('held-1')!.toJson(), beforeHeld);

      for (final (run, state) in [
        (queued, 'queued'),
        (terminal, 'approved'),
      ]) {
        final before = runStore.load(run.runId)!.toJson();
        _expectCommandError(
          () => eng.requestChanges(run.runId, 'some feedback'),
          code: EngineCommandErrorCode.invalidState,
          runId: run.runId,
          currentState: state,
        );
        expect(runStore.load(run.runId)!.toJson(), before);
      }
      _expectCommandError(
        () => eng.requestChanges('missing', 'feedback'),
        code: EngineCommandErrorCode.notFound,
        runId: 'missing',
        currentState: null,
      );
    });
  });

  group('retry_stage (AC-6)', () {
    test('retries failed build, preserves upstream artifacts and new fields', () async {
      final eng = engine();
      final seeded = _seededRun(runId: 'retry-1', issueNumber: 7);
      runStore.save(seeded);

      final retried = await eng.retryStage(
        'retry-1',
        GraphNode.build,
        issue: _issue(7),
      );
      expect(retried.runId, 'retry-1');
      expect(retried.outcome, RunOutcome.awaitingApproval);
      expect(retried.issueBrief?.summary, 'Seeded brief');
      expect(retried.plan?.summary, 'Seeded plan');
      expect(retried.mergePaused, isTrue);
      expect(retried.planApproved, isTrue);
      expect(retried.reworkHistory, hasLength(1));
      expect(retried.reworkHistory.single.feedback, 'Tighten the diff');
      expect(retried.prs.first.number, 42);
      expect(retried.prs, hasLength(2));
      expect(retried.verifyResults, isNotEmpty);
      expect(retried.planLoops, 2);
      expect(retried.buildLoops, 1);
      expect(retried.nodeStatuses[GraphNode.issueReview], NodeStatus.passed);
      expect(retried.nodeStatuses[GraphNode.plan], NodeStatus.passed);
      expect(retried.nodeStatuses[GraphNode.planReview], NodeStatus.passed);
    });

    test('retries a waiting current node by demoting it to failed', () async {
      final eng = engine();
      final seeded = _seededRun(
        runId: 'retry-waiting',
        issueNumber: 8,
        outcome: RunOutcome.held,
        currentNode: GraphNode.build,
      );
      seeded.nodeStatuses[GraphNode.build] = NodeStatus.waiting;
      runStore.save(seeded);

      final retried = await eng.retryStage(
        'retry-waiting',
        GraphNode.build,
        issue: _issue(8),
      );
      expect(retried.outcome, RunOutcome.awaitingApproval);
      expect(retried.nodeStatuses[GraphNode.build], NodeStatus.passed);
    });

    test('invalid states and stages return typed errors, no mutation', () async {
      final eng = engine();
      final failed = _seededRun(runId: 'failed-1', issueNumber: 1);
      final queued = _seededRun(
        runId: 'queued-1',
        issueNumber: 2,
        outcome: RunOutcome.queued,
      );
      final approved = _seededRun(
        runId: 'approved-1',
        issueNumber: 3,
        outcome: RunOutcome.approved,
      );
      runStore
        ..save(failed)
        ..save(queued)
        ..save(approved);

      Future<void> expectRetryError(
        String runId,
        GraphNode stage,
        EngineCommandErrorCode code,
        String? currentState, {
        int issueNumber = 1,
      }) async {
        final before = runStore.load(runId)?.toJson();
        await expectLater(
          eng.retryStage(runId, stage, issue: _issue(issueNumber)),
          throwsA(
            isA<EngineCommandError>()
                .having((e) => e.code, 'code', code)
                .having((e) => e.runId, 'runId', runId)
                .having((e) => e.currentState, 'currentState', currentState),
          ),
        );
        if (before != null) {
          expect(runStore.load(runId)!.toJson(), before);
        }
      }

      await expectRetryError(
        'missing',
        GraphNode.build,
        EngineCommandErrorCode.notFound,
        null,
      );
      await expectRetryError(
        'queued-1',
        GraphNode.build,
        EngineCommandErrorCode.invalidState,
        'queued',
        issueNumber: 2,
      );
      await expectRetryError(
        'approved-1',
        GraphNode.build,
        EngineCommandErrorCode.invalidState,
        'approved',
        issueNumber: 3,
      );
      // Passed upstream stage.
      await expectRetryError(
        'failed-1',
        GraphNode.plan,
        EngineCommandErrorCode.invalidStage,
        'failed',
      );
      // Pending future stage.
      await expectRetryError(
        'failed-1',
        GraphNode.verify,
        EngineCommandErrorCode.invalidStage,
        'failed',
      );
    });
  });

  group('start_ticket (AC-2)', () {
    test('starts once; duplicate throws typed error with no second file or slot leak', () {
      final eng = engine(dryRun: false);
      final scheduler = RunScheduler(engine: eng);

      final first = scheduler.startTicket(_issue(1));
      expect(first.wasStarted, isTrue);
      expect(scheduler.activeCount, 1);
      final filesBefore = runStore.listAll().length;

      expect(
        () => scheduler.startTicket(_issue(1)),
        throwsA(
          isA<EngineCommandError>()
              .having((e) => e.code, 'code', EngineCommandErrorCode.duplicate)
              .having((e) => e.runId, 'runId', first.run.runId)
              .having((e) => e.currentState, 'currentState', 'running')
              .having((e) => e.issueNumber, 'issueNumber', 1),
        ),
      );
      expect(runStore.listAll(), hasLength(filesBefore));
      expect(scheduler.activeCount, 1);

      // After finishing (and the engine finalizing the persisted run),
      // the issue can be started again.
      scheduler.markFinished(first.run.runId);
      final finalized = runStore.load(first.run.runId)!;
      finalized.outcome = RunOutcome.held;
      runStore.save(finalized);
      final again = scheduler.startTicket(_issue(1));
      expect(again.wasStarted, isTrue);
      expect(scheduler.activeCount, 1);
    });

    test('queued duplicate throws with queued currentState', () {
      final eng = engine(dryRun: false);
      final scheduler = RunScheduler(engine: eng);
      scheduler.startTicket(_issue(1));
      final queued = scheduler.startTicket(_issue(2));
      expect(queued.wasQueued, isTrue);

      expect(
        () => scheduler.startTicket(_issue(2)),
        throwsA(
          isA<EngineCommandError>()
              .having((e) => e.code, 'code', EngineCommandErrorCode.duplicate)
              .having((e) => e.runId, 'runId', queued.run.runId)
              .having((e) => e.currentState, 'currentState', 'queued')
              .having((e) => e.issueNumber, 'issueNumber', 2),
        ),
      );
      expect(scheduler.activeCount, 1);
    });
  });

  group('scheduler preservation (AC-7)', () {
    test('enqueue resume preserves mergePaused, planApproved, reworkHistory', () {
      final eng = engine(dryRun: false);
      final scheduler = RunScheduler(engine: eng);
      final seeded = _seededRun(runId: 'sched-resume', issueNumber: 7);
      runStore.save(seeded);

      final started = scheduler.enqueue(_issue(7), resumeFrom: seeded);
      expect(started.wasStarted, isTrue);
      expect(started.run.mergePaused, isTrue);
      expect(started.run.planApproved, isTrue);
      expect(started.run.reworkHistory, hasLength(1));
      expect(started.run.reworkHistory.single.feedback, 'Tighten the diff');

      final persisted = runStore.load('sched-resume')!;
      expect(persisted.mergePaused, isTrue);
      expect(persisted.planApproved, isTrue);
      expect(persisted.reworkHistory, hasLength(1));
    });

    test('enqueue resume queues with new fields when no slot is free', () {
      final eng = engine(dryRun: false);
      final scheduler = RunScheduler(engine: eng);
      scheduler.enqueue(_issue(1)); // occupy the single slot
      final seeded = _seededRun(runId: 'sched-queued', issueNumber: 7);
      runStore.save(seeded);

      final queued = scheduler.enqueue(_issue(7), resumeFrom: seeded);
      expect(queued.wasQueued, isTrue);
      expect(queued.run.mergePaused, isTrue);
      expect(queued.run.planApproved, isTrue);
      expect(queued.run.reworkHistory, hasLength(1));
      expect(runStore.load('sched-queued')!.mergePaused, isTrue);
    });

    test('nextToDispatch preserves new fields through _withBaseBranch', () {
      final eng = engine(dryRun: false);
      final scheduler = RunScheduler(engine: eng);
      final parent = _seededRun(
        runId: 'parent-1',
        issueNumber: 1,
        outcome: RunOutcome.awaitingApproval,
        mergePaused: false,
        planApproved: false,
        reworkHistory: const [],
        prs: const [
          PrRecord(
            number: 99,
            title: 'Parent PR',
            url: 'https://example.com/pull/99',
            headBranch: 'foundry/parent-1',
            baseBranch: 'main',
          ),
        ],
      );
      runStore.save(parent);

      // Child is a fresh queued run (no issueBrief) so nextToDispatch
      // routes it through _withBaseBranch; seed the new fields directly.
      final child = _seededRun(
        runId: 'child-1',
        issueNumber: 2,
        outcome: RunOutcome.queued,
        currentNode: null,
        queueOrder: 1,
        parentRunId: 'parent-1',
        parentIssueNumber: 1,
      );
      child.issueBrief = null;
      child.plan = null;
      child.answeredQuestions.clear();
      runStore.save(child);

      final launches = scheduler.nextToDispatch();
      expect(launches, hasLength(1));
      final launched = launches.single.run;
      expect(launched.runId, 'child-1');
      expect(launched.baseBranch, parent.branch);
      expect(launched.mergePaused, isTrue);
      expect(launched.planApproved, isTrue);
      expect(launched.reworkHistory, hasLength(1));
      expect(launched.reworkHistory.single.feedback, 'Tighten the diff');
      expect(launched.queueOrder, 1);

      final persisted = runStore.load('child-1')!;
      expect(persisted.baseBranch, parent.branch);
      expect(persisted.mergePaused, isTrue);
      expect(persisted.planApproved, isTrue);
      expect(persisted.reworkHistory, hasLength(1));
      expect(persisted.queueOrder, 1);
    });

    test('enqueue with parent preserves new fields through _withBaseBranch', () {
      final eng = engine(dryRun: false);
      final scheduler = RunScheduler(engine: eng);
      final parent = _seededRun(
        runId: 'parent-2',
        issueNumber: 1,
        outcome: RunOutcome.awaitingApproval,
        mergePaused: false,
        planApproved: false,
        reworkHistory: const [],
        prs: const [
          PrRecord(
            number: 98,
            title: 'Parent PR',
            url: 'https://example.com/pull/98',
            headBranch: 'foundry/parent-2',
            baseBranch: 'main',
          ),
        ],
      );
      runStore.save(parent);

      // A fresh enqueue for the child goes through _withBaseBranch when a
      // slot is free and the parent is ready; seed the new fields by
      // enqueueing a resume instead so the fields are present pre-dispatch.
      final seededChild = _seededRun(
        runId: 'child-2',
        issueNumber: 2,
        outcome: RunOutcome.failed,
        currentNode: GraphNode.build,
        parentRunId: 'parent-2',
        parentIssueNumber: 1,
      );
      runStore.save(seededChild);
      final started = scheduler.enqueue(
        _issue(2),
        resumeFrom: seededChild,
        parentRunId: 'parent-2',
        parentIssueNumber: 1,
      );
      expect(started.wasStarted, isTrue);
      expect(started.run.mergePaused, isTrue);
      expect(started.run.planApproved, isTrue);
      expect(started.run.reworkHistory, hasLength(1));
    });

    test('rollbackDispatch refuses when new fields changed after reservation', () {
      final eng = engine(dryRun: false);
      final scheduler = RunScheduler(engine: eng);
      final seeded = _seededRun(runId: 'rb-1', issueNumber: 7);
      runStore.save(seeded);
      final started = scheduler.enqueue(_issue(7), resumeFrom: seeded);
      expect(started.wasStarted, isTrue);

      final progressed = runStore.load('rb-1')!;
      progressed.mergePaused = false;
      runStore.save(progressed);
      expect(scheduler.rollbackDispatch('rb-1'), isFalse);
      expect(scheduler.activeCount, 1);
    });

    test('rollbackDispatch still reverts a no-progress resume dispatch', () {
      final eng = engine(dryRun: false);
      final scheduler = RunScheduler(engine: eng);
      final seeded = _seededRun(runId: 'rb-2', issueNumber: 7);
      runStore.save(seeded);
      final started = scheduler.enqueue(_issue(7), resumeFrom: seeded);
      expect(started.wasStarted, isTrue);

      expect(scheduler.rollbackDispatch('rb-2'), isTrue);
      final loaded = runStore.load('rb-2')!;
      expect(loaded.outcome, RunOutcome.queued);
      expect(loaded.mergePaused, isTrue);
      expect(loaded.planApproved, isTrue);
      expect(loaded.reworkHistory, hasLength(1));
      expect(scheduler.activeCount, 0);
    });
  });

  group('engine resume preservation (AC-7)', () {
    test('engine.run resume preserves mergePaused, planApproved, reworkHistory', () async {
      final eng = engine();
      final seeded = _seededRun(runId: 'eng-resume', issueNumber: 7);
      runStore.save(seeded);

      final resumed = await eng.run(_issue(7), resumeFrom: seeded);
      expect(resumed.runId, 'eng-resume');
      expect(resumed.mergePaused, isTrue);
      expect(resumed.planApproved, isTrue);
      expect(resumed.reworkHistory, hasLength(1));
      expect(resumed.reworkHistory.single.feedback, 'Tighten the diff');
      expect(resumed.issueBrief?.summary, 'Seeded brief');
      expect(resumed.plan?.summary, 'Seeded plan');
    });
  });
}
