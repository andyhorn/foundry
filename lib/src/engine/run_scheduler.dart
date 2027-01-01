import '../models/factory_state.dart';
import '../models/issue.dart';
import 'agent_graph.dart';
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

  int get maxConcurrency =>
      (_maxConcurrentRuns?.call() ?? _engine.config.maxConcurrentRuns)
          .clamp(1, 8);
  int get activeCount => _activeRunIds.length;
  bool get hasSlot => activeCount < maxConcurrency;

  bool isActive(String runId) => _activeRunIds.contains(runId);

  RunCancelToken? cancelTokenFor(String runId) => _activeCancelTokens[runId];

  Set<String> get activeRunIds => Set.unmodifiable(_activeRunIds);

  /// Returns all persisted [RunOutcome.queued] runs in FIFO order (oldest first).
  List<FactoryRun> queuedRuns() {
    final queued = runStore
        .listAll()
        .where((r) => r.outcome == RunOutcome.queued && !_activeRunIds.contains(r.runId))
        .toList();
    queued.sort((a, b) {
      final byTime = a.startedAt.compareTo(b.startedAt);
      if (byTime != 0) return byTime;
      return a.runId.compareTo(b.runId);
    });
    return queued;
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

  /// Enqueues [issue] (or resumes [resumeFrom]) as a persisted [RunOutcome.queued]
  /// run and immediately reserves a slot if one is available.
  EnqueueResult enqueue(
    GitHubIssue issue, {
    String? repo,
    FactoryRun? resumeFrom,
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
      );
      run.log('⏳ Queued for resume.');
    } else {
      final runId = _generateRunId(issue.number);
      run = FactoryRun(
        runId: runId,
        repo: resolvedRepo,
        issueNumber: issue.number,
        issueTitle: issue.title,
        branch: 'foundry/$runId',
        baseBranch: 'main',
        worktreePath: '',
        startedAt: DateTime.now(),
        outcome: RunOutcome.queued,
      );
      run.log('⏳ Queued for execution.');
    }

    runStore.save(run);

    if (hasSlot) {
      final token = _reserveSlot(run);
      run.outcome = RunOutcome.running;
      runStore.save(run);
      return EnqueueResult(
        status: EnqueueStatus.started,
        run: run,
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
      message: 'Queued #${issue.number} (position $pos).',
    );
  }

  /// Reserves slots for queued runs in FIFO order up to [maxConcurrency].
  List<ScheduledLaunch> nextToDispatch() {
    final launches = <ScheduledLaunch>[];
    if (!hasSlot) return launches;
    for (final run in queuedRuns()) {
      if (!hasSlot) break;
      final token = _reserveSlot(run);
      final isResume = run.issueBrief != null || run.answeredQuestions.isNotEmpty;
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
  }

  /// Cancels an active run's token, or removes a queued run from the queue.
  ///
  /// Returns `true` if a running token was signalled or a queued run was stopped.
  bool cancel(String runId) {
    final token = _activeCancelTokens[runId];
    if (token != null) {
      token.cancel();
      return true;
    }
    final run = runStore.load(runId);
    if (run != null && run.outcome == RunOutcome.queued) {
      engine.stopRun(run);
      return true;
    }
    return false;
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
    return token;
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
