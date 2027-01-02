import '../models/factory_state.dart';

/// Projects raw run history and an optional live run into the deduplicated,
/// priority-sorted list displayed in the Workstreams pane.
abstract final class WorkstreamBoard {
  /// Returns `true` when [run] has at least one PR that is not known to be
  /// closed or merged.
  static bool hasOpenPr(
    FactoryRun run, {
    Map<int, String> prStates = const {},
  }) {
    if (run.prs.isEmpty) return false;
    return run.prs.any((pr) {
      final state = prStates[pr.number]?.toUpperCase();
      return state != 'CLOSED' && state != 'MERGED';
    });
  }

  static Map<int, FactoryRun> _latestByIssue({
    required List<FactoryRun> historyRuns,
    FactoryRun? activeRun,
  }) {
    final latestByIssue = <int, FactoryRun>{};
    for (final run in historyRuns) {
      final existing = latestByIssue[run.issueNumber];
      if (existing == null || run.startedAt.isAfter(existing.startedAt)) {
        latestByIssue[run.issueNumber] = run;
      }
    }
    if (activeRun != null) {
      final existing = latestByIssue[activeRun.issueNumber];
      if (existing == null ||
          activeRun.runId == 'pending' ||
          activeRun.runId == existing.runId ||
          !activeRun.startedAt.isBefore(existing.startedAt)) {
        latestByIssue[activeRun.issueNumber] = activeRun;
      }
    }
    return latestByIssue;
  }

  /// Active runs, plus approved runs whose PR is still open, deduplicated by
  /// `issueNumber` (keeping only the latest run per issue, with [activeRun]
  /// winning ties or pending placeholders).
  static List<FactoryRun> project({
    required List<FactoryRun> historyRuns,
    FactoryRun? activeRun,
    Map<int, String> prStates = const {},
  }) {
    final latestByIssue = _latestByIssue(
      historyRuns: historyRuns,
      activeRun: activeRun,
    );
    return latestByIssue.values
        .where(
          (run) =>
              run.outcome != RunOutcome.approved ||
              hasOpenPr(run, prStates: prStates),
        )
        .toList()
      ..sort((a, b) {
        final rank = outcomeRank(a.outcome).compareTo(outcomeRank(b.outcome));
        if (rank != 0) return rank;
        if (a.outcome == RunOutcome.queued && b.outcome == RunOutcome.queued) {
          return compareQueueOrder(a, b);
        }
        return b.startedAt.compareTo(a.startedAt);
      });
  }

  /// Returns the latest run for [issueNumber] across all outcomes (including
  /// [RunOutcome.approved] runs with no open PR), or `null` if the issue has
  /// no run. [activeRun] wins ties or pending placeholders.
  static FactoryRun? latestRunForIssue(
    int issueNumber, {
    required List<FactoryRun> historyRuns,
    FactoryRun? activeRun,
  }) =>
      _latestByIssue(
        historyRuns: historyRuns,
        activeRun: activeRun,
      )[issueNumber];

  /// Returns the latest visible run for [issueNumber], or `null` if the
  /// issue has no active/open-PR run.
  static FactoryRun? forIssue(
    int issueNumber, {
    required List<FactoryRun> historyRuns,
    FactoryRun? activeRun,
    Map<int, String> prStates = const {},
  }) {
    final workstreams = project(
      historyRuns: historyRuns,
      activeRun: activeRun,
      prStates: prStates,
    );
    for (final run in workstreams) {
      if (run.issueNumber == issueNumber) return run;
    }
    return null;
  }

  /// Display priority order for workstream outcomes (lower sorts first).
  static int outcomeRank(RunOutcome outcome) => switch (outcome) {
        RunOutcome.running => 0,
        RunOutcome.queued => 1,
        RunOutcome.awaitingInput => 2,
        RunOutcome.awaitingApproval => 3,
        RunOutcome.changesRequested => 4,
        RunOutcome.held => 5,
        RunOutcome.failed => 6,
        RunOutcome.approved => 7,
      };

  /// Categorizes stale persisted runs eligible for manual bulk pruning.
  ///
  /// Never includes currently [RunOutcome.running] runs.
  static PrunePlan planPrune({
    required List<FactoryRun> historyRuns,
    required Set<int> openIssueNumbers,
    FactoryRun? activeRun,
  }) {
    final latestByIssue = <int, FactoryRun>{};
    for (final run in historyRuns) {
      final existing = latestByIssue[run.issueNumber];
      if (existing == null || run.startedAt.isAfter(existing.startedAt)) {
        latestByIssue[run.issueNumber] = run;
      }
    }
    if (activeRun != null) {
      final existing = latestByIssue[activeRun.issueNumber];
      if (existing == null ||
          activeRun.runId == 'pending' ||
          activeRun.runId == existing.runId ||
          !activeRun.startedAt.isBefore(existing.startedAt)) {
        latestByIssue[activeRun.issueNumber] = activeRun;
      }
    }

    final approved = <FactoryRun>[];
    final superseded = <FactoryRun>[];
    final closedIssue = <FactoryRun>[];

    for (final run in historyRuns) {
      if (run.outcome == RunOutcome.running) continue;
      if (run.outcome == RunOutcome.approved) {
        approved.add(run);
        continue;
      }
      final latest = latestByIssue[run.issueNumber];
      if (latest != null && latest.runId != run.runId) {
        superseded.add(run);
        continue;
      }
      if (!openIssueNumbers.contains(run.issueNumber)) {
        closedIssue.add(run);
      }
    }

    return PrunePlan(
      approved: approved,
      superseded: superseded,
      closedIssue: closedIssue,
    );
  }
}

/// Breakdown of stale runs eligible for bulk pruning.
class PrunePlan {
  const PrunePlan({
    required this.approved,
    required this.superseded,
    required this.closedIssue,
  });

  final List<FactoryRun> approved;
  final List<FactoryRun> superseded;
  final List<FactoryRun> closedIssue;

  List<FactoryRun> get all => [...approved, ...superseded, ...closedIssue];
  bool get isEmpty => all.isEmpty;
  int get total => all.length;

  /// Human-readable count summary, e.g. `1 approved, 2 superseded, 1 closed-issue`.
  String describe() {
    final parts = <String>[
      if (approved.isNotEmpty) '${approved.length} approved',
      if (superseded.isNotEmpty) '${superseded.length} superseded',
      if (closedIssue.isNotEmpty) '${closedIssue.length} closed-issue',
    ];
    return parts.join(', ');
  }
}
