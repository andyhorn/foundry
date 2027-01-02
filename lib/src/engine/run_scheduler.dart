import 'package:meta/meta.dart';

import '../models/factory_state.dart';
import '../models/issue.dart';
import 'agent_graph.dart';
import 'engine_commands.dart';
import 'run_store.dart';

/// Status of an attempt to enqueue or start a factory run.
enum EnqueueStatus {
  started,
  queued,
  duplicate,
}

/// Result returned by [RunScheduler.enqueue].
class EnqueueResult {
  const EnqueueResult({
    required this.status,
    required this.run,
    this.cancelToken,
    this.queuePosition,
    this.message,
  });

  final EnqueueStatus status;
  final FactoryRun run;
  final RunCancelToken? cancelToken;
  final int? queuePosition;
  final String? message;

  bool get wasStarted => status == EnqueueStatus.started;
  bool get wasQueued => status == EnqueueStatus.queued;
  bool get isDuplicate => status == EnqueueStatus.duplicate;
}

/// A queued run that has been reserved a slot and is ready to execute.
class ScheduledLaunch {
  const ScheduledLaunch({
    required this.run,
    required this.cancelToken,
    required this.isResume,
  });

  final FactoryRun run;
  final RunCancelToken cancelToken;
  final bool isResume;
}

/// Shared FIFO scheduler that coordinates active and persisted queued runs
/// against a configurable `max_concurrent_runs` limit.
class RunScheduler {
  RunScheduler({
    required AgentGraphEngine engine,
    RunStore? runStore,
    int Function()? maxConcurrentRuns,
  })  : _engine = engine,
        runStore = runStore ?? engine.runStore,
        _maxConcurrentRuns = maxConcurrentRuns;

  AgentGraphEngine _engine;
  AgentGraphEngine get engine => _engine;
  final RunStore runStore;
  final int Function()? _maxConcurrentRuns;

  /// Updates the underlying engine reference (e.g. after a Settings change)
  /// without dropping active run slots or cancellation tokens.
  void updateEngine(AgentGraphEngine nextEngine) {
    _engine = nextEngine;
  }

  final Set<String> _activeRunIds = {};
  final Map<String, RunCancelToken> _activeCancelTokens = {};
  final Map<String, int> _activeIssues = {};

  /// Reservation-time state captured in [_reserveSlot] (before the run is
  /// persisted as [RunOutcome.running]) so [rollbackDispatch] can tell
  /// whether `engine.run` made any progress before a dispatch failed.
  final Map<String, _ReservationSnapshot> _reservationSnapshots = {};

  int get maxConcurrency =>
      (_maxConcurrentRuns?.call() ?? _engine.config.maxConcurrentRuns)
          .clamp(1, 8);
  int get activeCount => _activeRunIds.length;
  bool get hasSlot => activeCount < maxConcurrency;

  bool isActive(String runId) => _activeRunIds.contains(runId);

  RunCancelToken? cancelTokenFor(String runId) => _activeCancelTokens[runId];

  Set<String> get activeRunIds => Set.unmodifiable(_activeRunIds);

  /// Returns all persisted [RunOutcome.queued] runs in queue order
  /// (see [compareQueueOrder]: legacy runs first, then explicit
  /// `queueOrder` ascending, then `startedAt`, then `runId`).
  List<FactoryRun> queuedRuns() {
    final queued = runStore
        .listAll()
        .where((r) => r.outcome == RunOutcome.queued && !_activeRunIds.contains(r.runId))
        .toList();
    queued.sort(compareQueueOrder);
    return queued;
  }

  /// Moves the queued run [runId] one position up in the queue.
  ///
  /// Returns `false` (with no mutation and no save) when the run is not
  /// queued or is already at the front. Otherwise swaps it with its
  /// predecessor, renumbers all queued runs `1..n` in the new order
  /// (saving only runs whose `queueOrder` changed), leaves `startedAt`
  /// untouched, and returns `true` so repeated calls walk it to the front.
  bool moveQueuedUp(String runId) {
    final queued = queuedRuns();
    final idx = queued.indexWhere((r) => r.runId == runId);
    if (idx <= 0) return false;
    final moved = queued.removeAt(idx);
    queued.insert(idx - 1, moved);
    for (var i = 0; i < queued.length; i++) {
      final run = queued[i];
      if (run.queueOrder != i + 1) {
        run.queueOrder = i + 1;
        runStore.save(run);
      }
    }
    return true;
  }

  /// Returns the 1-based FIFO position of [runId] in the queue, or `null`.
  int? queuePosition(String runId) {
    final queued = queuedRuns();
    final idx = queued.indexWhere((r) => r.runId == runId);
    return idx == -1 ? null : idx + 1;
  }

  /// Returns `true` if [issueNumber] already has an active or queued run.
  bool isIssueActiveOrQueued(int issueNumber, {String? ignoreRunId}) {
    for (final entry in _activeIssues.entries) {
      if (entry.key == ignoreRunId) continue;
      if (entry.value == issueNumber) return true;
    }
    for (final run in runStore.listAll()) {
      if (run.runId == ignoreRunId) continue;
      if (run.issueNumber == issueNumber &&
          (run.outcome == RunOutcome.queued ||
              run.outcome == RunOutcome.running)) {
        return true;
      }
    }
    return false;
  }

  /// Marks any persisted [RunOutcome.running] runs that are not actively
  /// running in this process as [RunOutcome.failed] so they can be resumed.
  int recoverStaleRuns() {
    var recovered = 0;
    for (final run in runStore.listAll()) {
      if (run.outcome != RunOutcome.running) continue;
      if (_activeRunIds.contains(run.runId)) continue;
      run.outcome = RunOutcome.failed;
      run.reason = 'Interrupted on previous exit';
      run.completedAt = DateTime.now();
      if (run.currentNode != null &&
          run.nodeStatuses[run.currentNode!] == NodeStatus.running) {
        run.nodeStatuses[run.currentNode!] = NodeStatus.failed;
      }
      run.log('✗ Interrupted on previous exit. Press r to resume.');
      runStore.save(run);
      recovered++;
    }
    return recovered;
  }

  /// Returns `true` if [run]'s parent run (if any) has opened its PR and is
  /// ready for a downstream stack run to branch off it.
  bool isParentReady(FactoryRun run) {
    final parentId = run.parentRunId;
    if (parentId == null || parentId.isEmpty) return true;
    final parent = runStore.load(parentId);
    if (parent == null) return false;
    final readyOutcome = parent.outcome == RunOutcome.awaitingApproval ||
        parent.outcome == RunOutcome.approved;
    return readyOutcome && parent.branch.isNotEmpty && parent.prs.isNotEmpty;
  }

  /// Resolves the parent run for [run], or `null` if standalone / missing.
  FactoryRun? parentRunOf(FactoryRun run) {
    final parentId = run.parentRunId;
    if (parentId == null || parentId.isEmpty) return null;
    return runStore.load(parentId);
  }

  /// Enqueues an ordered list of issues as a linear stack (`main ← #1 ← #2 ← ...`).
  List<EnqueueResult> enqueueStack(
    List<GitHubIssue> orderedIssues, {
    String? repo,
    String? stackId,
    FactoryRun? initialParent,
  }) {
    if (orderedIssues.isEmpty) return const [];
    final resolvedStackId = stackId ??
        initialParent?.stackId ??
        _generateStackId(orderedIssues.first.number);
    final results = <EnqueueResult>[];
    FactoryRun? prevRun = initialParent;
    if (initialParent != null && initialParent.stackId == null) {
      initialParent.stackId = resolvedStackId;
      runStore.save(initialParent);
    }

    for (final issue in orderedIssues) {
      final res = enqueue(
        issue,
        repo: repo,
        stackId: resolvedStackId,
        parentRunId: prevRun?.runId,
        parentIssueNumber: prevRun?.issueNumber,
        baseBranch: prevRun != null && prevRun.branch.isNotEmpty
            ? prevRun.branch
            : 'main',
      );
      results.add(res);
      prevRun = res.run;
    }
    return results;
  }

  /// Enqueues [issue] (or resumes [resumeFrom]) as a persisted [RunOutcome.queued]
  /// run and immediately reserves a slot if one is available and its parent is ready.
  EnqueueResult enqueue(
    GitHubIssue issue, {
    String? repo,
    FactoryRun? resumeFrom,
    String? stackId,
    String? parentRunId,
    int? parentIssueNumber,
    String? baseBranch,
  }) {
    if (isIssueActiveOrQueued(
      issue.number,
      ignoreRunId: resumeFrom?.runId,
    )) {
      final existing = runStore.listAll().firstWhere(
            (r) =>
                r.issueNumber == issue.number &&
                r.runId != resumeFrom?.runId &&
                (r.outcome == RunOutcome.running ||
                    r.outcome == RunOutcome.queued),
            orElse: () => FactoryRun(
              runId: 'active-issue-${issue.number}',
              repo: repo ?? engine.config.repo ?? '',
              issueNumber: issue.number,
              issueTitle: issue.title,
              branch: '',
              baseBranch: 'main',
              worktreePath: '',
              startedAt: DateTime.now(),
              outcome: RunOutcome.running,
            ),
          );
      return EnqueueResult(
        status: EnqueueStatus.duplicate,
        run: existing,
        message: 'Issue #${issue.number} is already ${existing.outcome.name}.',
      );
    }

    final FactoryRun run;
    final resolvedRepo = repo ?? engine.config.repo ?? '';
    final resuming = resumeFrom != null && AgentGraphEngine.canResume(resumeFrom);

    // Append behind every currently queued run: one past the largest
    // explicit queueOrder (legacy no-field runs contribute nothing).
    final appendOrder =
        (queuedRuns().map((r) => r.queueOrder).whereType<int>().fold<int>(0, (max, v) => v > max ? v : max)) + 1;

    if (resuming) {
      run = FactoryRun(
        runId: resumeFrom.runId,
        repo: resumeFrom.repo.isNotEmpty ? resumeFrom.repo : resolvedRepo,
        issueNumber: resumeFrom.issueNumber,
        issueTitle: resumeFrom.issueTitle,
        branch: resumeFrom.branch,
        baseBranch: resumeFrom.baseBranch,
        worktreePath: resumeFrom.worktreePath,
        startedAt: DateTime.now(),
        outcome: RunOutcome.queued,
        currentNode: resumeFrom.currentNode,
        nodeStatuses: Map<GraphNode, NodeStatus>.from(resumeFrom.nodeStatuses),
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
        queueOrder: appendOrder,
        mergePaused: resumeFrom.mergePaused,
        planApproved: resumeFrom.planApproved,
        reworkHistory: List<ReworkRecord>.from(resumeFrom.reworkHistory),
      );
      run.log('⏳ Queued for resume.');
    } else {
      final runId = _generateRunId(issue.number);
      final resolvedBase = baseBranch ??
          (parentRunId != null
              ? (runStore.load(parentRunId)?.branch ?? 'main')
              : 'main');
      run = FactoryRun(
        runId: runId,
        repo: resolvedRepo,
        issueNumber: issue.number,
        issueTitle: issue.title,
        branch: 'foundry/$runId',
        baseBranch: resolvedBase.isNotEmpty ? resolvedBase : 'main',
        worktreePath: '',
        startedAt: DateTime.now(),
        outcome: RunOutcome.queued,
        stackId: stackId,
        parentRunId: parentRunId,
        parentIssueNumber: parentIssueNumber,
        queueOrder: appendOrder,
      );
      if (parentIssueNumber != null) {
        run.log('⏳ Queued in stack (blocked by #$parentIssueNumber).');
      } else {
        run.log('⏳ Queued for execution.');
      }
    }

    runStore.save(run);

    final parentReady = isParentReady(run);
    if (hasSlot && parentReady) {
      final parent = parentRunOf(run);
      final effectiveRun = (parent != null && parent.branch.isNotEmpty && !resuming)
          ? _withBaseBranch(run, parent.branch)
          : run;
      final token = _reserveSlot(effectiveRun);
      effectiveRun.outcome = RunOutcome.running;
      runStore.save(effectiveRun);
      return EnqueueResult(
        status: EnqueueStatus.started,
        run: effectiveRun,
        cancelToken: token,
        message: resuming
            ? 'Resuming #${issue.number}...'
            : 'Starting #${issue.number}...',
      );
    }

    final pos = queuePosition(run.runId) ?? queuedRuns().length;
    return EnqueueResult(
      status: EnqueueStatus.queued,
      run: run,
      queuePosition: pos,
      message: !parentReady && run.parentIssueNumber != null
          ? 'Queued #${issue.number} (waiting for #${run.parentIssueNumber} PR).'
          : 'Queued #${issue.number} (position $pos).',
    );
  }

  /// Starts or queues exactly one run for [issue] (the `start_ticket`
  /// command).
  ///
  /// Delegates to [enqueue]. A duplicate — an existing queued or running
  /// run for the issue, whether persisted or only held in memory as an
  /// active slot — is a typed [EngineCommandError] with code
  /// [EngineCommandErrorCode.duplicate] (carrying the existing run's id,
  /// its outcome name as `currentState`, and the issue number) thrown
  /// before any mutation, so no second [FactoryRun] file is created and no
  /// scheduler slot leaks. On success the [EnqueueResult] from [enqueue]
  /// is returned unchanged (`started` or `queued`).
  EnqueueResult startTicket(GitHubIssue issue, {String? repo}) {
    if (isIssueActiveOrQueued(issue.number)) {
      final existing = runStore.listAll().firstWhere(
        (r) =>
            r.issueNumber == issue.number &&
            (r.outcome == RunOutcome.running ||
                r.outcome == RunOutcome.queued),
        orElse: () => FactoryRun(
          runId: 'active-issue-${issue.number}',
          repo: repo ?? engine.config.repo ?? '',
          issueNumber: issue.number,
          issueTitle: issue.title,
          branch: '',
          baseBranch: 'main',
          worktreePath: '',
          startedAt: DateTime.now(),
          outcome: RunOutcome.running,
        ),
      );
      throw EngineCommandError(
        code: EngineCommandErrorCode.duplicate,
        runId: existing.runId,
        currentState: existing.outcome.name,
        issueNumber: issue.number,
      );
    }
    final result = enqueue(issue, repo: repo);
    if (result.isDuplicate) {
      throw EngineCommandError(
        code: EngineCommandErrorCode.duplicate,
        runId: result.run.runId,
        currentState: result.run.outcome.name,
        issueNumber: issue.number,
      );
    }
    return result;
  }

  /// Reserves slots for eligible queued runs in FIFO order up to [maxConcurrency].
  List<ScheduledLaunch> nextToDispatch() {
    final launches = <ScheduledLaunch>[];
    if (!hasSlot) return launches;
    for (final queued in queuedRuns()) {
      if (!hasSlot) break;
      if (!isParentReady(queued)) continue;
      final isResume =
          queued.issueBrief != null || queued.answeredQuestions.isNotEmpty;
      final parent = parentRunOf(queued);
      final run = (parent != null && parent.branch.isNotEmpty && !isResume)
          ? _withBaseBranch(queued, parent.branch)
          : queued;
      final token = _reserveSlot(run);
      run.outcome = RunOutcome.running;
      runStore.save(run);
      launches.add(
        ScheduledLaunch(
          run: run,
          cancelToken: token,
          isResume: isResume,
        ),
      );
    }
    return launches;
  }

  /// Releases the active slot for [runId] after execution completes or fails.
  void markFinished(String runId) {
    _activeRunIds.remove(runId);
    _activeCancelTokens.remove(runId);
    _activeIssues.remove(runId);
    _reservationSnapshots.remove(runId);
  }

  /// Cleanly de-queues a persisted [RunOutcome.queued] run by deleting its
  /// snapshot from the store, without cancelling any token or marking it
  /// finished.
  ///
  /// Returns `false` (leaving the store and active state unchanged) when
  /// [runId] is active/reserved, has no persisted snapshot, or its freshly
  /// loaded outcome is not [RunOutcome.queued]. On success returns the
  /// result of [RunStore.delete].
  bool dequeue(String runId) {
    if (isActive(runId) || _activeCancelTokens.containsKey(runId)) {
      return false;
    }
    final run = runStore.load(runId);
    if (run == null || run.outcome != RunOutcome.queued) return false;
    return runStore.delete(runId);
  }

  /// Rolls back a reserved dispatch that failed or was dropped before
  /// `engine.run` made any progress.
  ///
  /// The progress check runs first: if the persisted run is missing, is no
  /// longer [RunOutcome.running], has no reservation snapshot, or differs
  /// from the snapshot in any captured field, `engine.run` has made progress
  /// (or the run is already finalised) and this returns `false` without
  /// touching any slot state, the cancel token, or the snapshot.
  ///
  /// Only on an exact no-progress match is the run reverted to
  /// [RunOutcome.queued] (preserving every other field, including resume
  /// checkpoints), all slot state is released, and `true` is returned so the
  /// run can be re-dispatched via [nextToDispatch].
  bool rollbackDispatch(String runId) {
    final run = runStore.load(runId);
    final snapshot = _reservationSnapshots[runId];
    if (run == null || run.outcome != RunOutcome.running || snapshot == null) {
      return false;
    }
    if (snapshot.currentNode != run.currentNode ||
        snapshot.planLoops != run.planLoops ||
        snapshot.buildLoops != run.buildLoops ||
        snapshot.logCount != run.logs.length ||
        snapshot.hasIssueBrief != (run.issueBrief != null) ||
        snapshot.hasPlan != (run.plan != null) ||
        snapshot.mergePaused != run.mergePaused ||
        snapshot.planApproved != run.planApproved ||
        snapshot.reworkHistoryLength != run.reworkHistory.length ||
        !_nodeStatusesEqual(snapshot.nodeStatuses, run.nodeStatuses)) {
      return false;
    }
    run.outcome = RunOutcome.queued;
    runStore.save(run);
    _activeRunIds.remove(runId);
    _activeCancelTokens.remove(runId);
    _activeIssues.remove(runId);
    _reservationSnapshots.remove(runId);
    return true;
  }

  static bool _nodeStatusesEqual(
    Map<GraphNode, NodeStatus> a,
    Map<GraphNode, NodeStatus> b,
  ) {
    // Compare over all nodes, treating a missing entry as pending: the
    // persisted form (via FactoryRun.fromJson) fills missing nodes with
    // pending, while a freshly built run may only carry explicit entries.
    for (final node in GraphNode.values) {
      if ((a[node] ?? NodeStatus.pending) !=
          (b[node] ?? NodeStatus.pending)) {
        return false;
      }
    }
    return true;
  }

  /// Cancels a run.
  ///
  /// If an active cancel token exists, only the token is signalled and the
  /// engine finalises the run via `finishCancelled`; no persisted state or
  /// slot state is mutated here. Without a token, a persisted
  /// [RunOutcome.queued] or [RunOutcome.running] run (e.g. orphaned after a
  /// restart) is stopped via `engine.stopRun` and all slot state is released.
  /// Any other outcome, or an unknown [runId], returns `false` with no
  /// mutation.
  bool cancel(String runId) {
    final token = _activeCancelTokens[runId];
    if (token != null) {
      token.cancel();
      return true;
    }
    final run = runStore.load(runId);
    if (run != null &&
        (run.outcome == RunOutcome.queued ||
            run.outcome == RunOutcome.running)) {
      engine.stopRun(run);
      markFinished(runId);
      return true;
    }
    return false;
  }

  /// Test seam: drops only the cancel token for [runId], leaving the
  /// reservation (`_activeRunIds` / `_activeIssues`) in place, to construct
  /// a reservation-bearing token-less state.
  @visibleForTesting
  void dropCancelTokenForTest(String runId) {
    _activeCancelTokens.remove(runId);
  }

  /// Cancels every currently running execution token while leaving persisted
  /// [RunOutcome.queued] runs untouched for the next launch.
  void cancelAllActive() {
    for (final token in _activeCancelTokens.values) {
      token.cancel();
    }
  }

  RunCancelToken _reserveSlot(FactoryRun run) {
    final token = RunCancelToken();
    _activeRunIds.add(run.runId);
    _activeCancelTokens[run.runId] = token;
    _activeIssues[run.runId] = run.issueNumber;
    _reservationSnapshots[run.runId] = _ReservationSnapshot.fromRun(run);
    return token;
  }

  FactoryRun _withBaseBranch(FactoryRun run, String nextBase) => FactoryRun(
        runId: run.runId,
        repo: run.repo,
        issueNumber: run.issueNumber,
        issueTitle: run.issueTitle,
        branch: run.branch,
        baseBranch: nextBase,
        worktreePath: run.worktreePath,
        startedAt: run.startedAt,
        completedAt: run.completedAt,
        outcome: run.outcome,
        reason: run.reason,
        currentNode: run.currentNode,
        nodeStatuses: Map<GraphNode, NodeStatus>.from(run.nodeStatuses),
        issueBrief: run.issueBrief,
        plan: run.plan,
        planLoops: run.planLoops,
        buildLoops: run.buildLoops,
        asksCount: run.asksCount,
        notifiesCount: run.notifiesCount,
        pendingQuestion: run.pendingQuestion,
        answeredQuestions: List<PendingQuestion>.from(run.answeredQuestions),
        verifyResults: List<VerifyResult>.from(run.verifyResults),
        guardHits: List<String>.from(run.guardHits),
        reviews: List<ReviewVerdict>.from(run.reviews),
        prs: List<PrRecord>.from(run.prs),
        logs: List<String>.from(run.logs),
        stackId: run.stackId,
        parentRunId: run.parentRunId,
        parentIssueNumber: run.parentIssueNumber,
        queueOrder: run.queueOrder,
        mergePaused: run.mergePaused,
        planApproved: run.planApproved,
        reworkHistory: List<ReworkRecord>.from(run.reworkHistory),
      );

  String _generateStackId(int rootIssueNumber) {
    final now = DateTime.now();
    final ts =
        '${now.year}${_p2(now.month)}${_p2(now.day)}-${_p2(now.hour)}${_p2(now.minute)}${_p2(now.second)}';
    return 'stack-$rootIssueNumber-$ts';
  }

  String _generateRunId(int issueNumber) {
    final now = DateTime.now();
    final ts =
        '${now.year}${_p2(now.month)}${_p2(now.day)}-${_p2(now.hour)}${_p2(now.minute)}${_p2(now.second)}';
    var candidate = 'issue-$issueNumber-$ts';
    var suffix = 2;
    while (_activeRunIds.contains(candidate) ||
        runStore.load(candidate) != null) {
      candidate = 'issue-$issueNumber-$ts-$suffix';
      suffix++;
    }
    return candidate;
  }

  static String _p2(int v) => v.toString().padLeft(2, '0');
}

/// Reservation-time snapshot of a run, captured before it is persisted as
/// [RunOutcome.running]. Used by [RunScheduler.rollbackDispatch] to detect
/// whether `engine.run` made progress after the slot was reserved.
class _ReservationSnapshot {
  _ReservationSnapshot({
    required this.currentNode,
    required this.nodeStatuses,
    required this.planLoops,
    required this.buildLoops,
    required this.logCount,
    required this.hasIssueBrief,
    required this.hasPlan,
    required this.mergePaused,
    required this.planApproved,
    required this.reworkHistoryLength,
  });

  factory _ReservationSnapshot.fromRun(FactoryRun run) => _ReservationSnapshot(
        currentNode: run.currentNode,
        nodeStatuses: Map<GraphNode, NodeStatus>.unmodifiable(
          Map<GraphNode, NodeStatus>.from(run.nodeStatuses),
        ),
        planLoops: run.planLoops,
        buildLoops: run.buildLoops,
        logCount: run.logs.length,
        hasIssueBrief: run.issueBrief != null,
        hasPlan: run.plan != null,
        mergePaused: run.mergePaused,
        planApproved: run.planApproved,
        reworkHistoryLength: run.reworkHistory.length,
      );

  final GraphNode? currentNode;
  final Map<GraphNode, NodeStatus> nodeStatuses;
  final int planLoops;
  final int buildLoops;
  final int logCount;
  final bool hasIssueBrief;
  final bool hasPlan;
  final bool mergePaused;
  final bool planApproved;
  final int reworkHistoryLength;
}
