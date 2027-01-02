import '../models/factory_state.dart';
import '../models/issue.dart';

/// Machine-readable error codes for engine command failures.
///
/// The [wireName] values are stable strings used in
/// [EngineCommandErrorPayload] JSON and by transport adapters.
enum EngineCommandErrorCode {
  notFound('not_found'),
  duplicate('duplicate'),
  invalidState('invalid_state'),
  gateDisabled('gate_disabled'),
  emptyFeedback('empty_feedback'),
  invalidStage('invalid_stage'),
  mergePaused('merge_paused');

  const EngineCommandErrorCode(this.wireName);

  final String wireName;

  static EngineCommandErrorCode? fromWireName(String? name) {
    for (final code in EngineCommandErrorCode.values) {
      if (code.wireName == name) return code;
    }
    return null;
  }
}

/// Typed error thrown by engine command methods
/// (`approvePlan`, `pauseMerge`, `requestChanges`, `retryStage`,
/// `RunScheduler.startTicket`, and the merge guards in `approveRun` /
/// `mergeStack`).
///
/// Extends [StateError] so existing `throwsStateError` handling keeps
/// working. [currentState] is `null` only for [EngineCommandErrorCode.notFound]
/// (in which case [runId] is the requested id); otherwise it is the loaded
/// run's `RunOutcome.name` (for a `start_ticket` duplicate backed only by an
/// in-memory active run, `'running'`).
class EngineCommandError extends StateError {
  EngineCommandError({
    required this.code,
    this.runId,
    this.currentState,
    this.issueNumber,
    String? message,
  }) : super(message ?? _defaultMessage(code, runId, currentState));

  final EngineCommandErrorCode code;
  final String? runId;
  final String? currentState;
  final int? issueNumber;

  static String _defaultMessage(
    EngineCommandErrorCode code,
    String? runId,
    String? currentState,
  ) {
    final subject = runId == null ? 'Run' : 'Run $runId';
    final state = currentState == null ? '' : ' (current state: $currentState)';
    return switch (code) {
      EngineCommandErrorCode.notFound => '$subject not found.',
      EngineCommandErrorCode.duplicate =>
        '$subject is a duplicate of an existing queued or running run.',
      EngineCommandErrorCode.invalidState =>
        '$subject is in an invalid state for this command$state.',
      EngineCommandErrorCode.gateDisabled =>
        '$subject: the plan-approval gate is disabled$state.',
      EngineCommandErrorCode.emptyFeedback =>
        '$subject: feedback must not be empty$state.',
      EngineCommandErrorCode.invalidStage =>
        '$subject: the requested stage is not a resumable failed/current stage$state.',
      EngineCommandErrorCode.mergePaused =>
        '$subject: merging is paused$state.',
    };
  }

  EngineCommandErrorPayload toPayload() => EngineCommandErrorPayload(
        code: code,
        runId: runId,
        currentState: currentState,
        issueNumber: issueNumber,
      );
}

/// Wire payload for an [EngineCommandError], as produced for transport
/// adapters (issue #66). Serializes [code] by wire name and [stage] /
/// [outcome] fields (where present) by enum `name`.
class EngineCommandErrorPayload {
  const EngineCommandErrorPayload({
    required this.code,
    this.runId,
    this.currentState,
    this.issueNumber,
  });

  final EngineCommandErrorCode code;
  final String? runId;
  final String? currentState;
  final int? issueNumber;

  factory EngineCommandErrorPayload.fromJson(Map<String, Object?> json) {
    final code = EngineCommandErrorCode.fromWireName(
          json['code']?.toString(),
        ) ??
        EngineCommandErrorCode.invalidState;
    return EngineCommandErrorPayload(
      code: code,
      runId: json['runId']?.toString(),
      currentState: json['currentState']?.toString(),
      issueNumber: (json['issueNumber'] as num?)?.toInt(),
    );
  }

  Map<String, Object?> toJson() => {
        'code': code.wireName,
        'runId': runId,
        'currentState': currentState,
        'issueNumber': issueNumber,
      };
}

/// Request payload for `start_ticket` (issue #66 adapter DTO).
class StartTicketRequest {
  const StartTicketRequest({required this.issue, this.repo});

  final GitHubIssue issue;
  final String? repo;

  factory StartTicketRequest.fromJson(Map<String, Object?> json) {
    final rawIssue = json['issue'];
    if (rawIssue is! Map) {
      throw const FormatException('StartTicketRequest requires an "issue" map');
    }
    return StartTicketRequest(
      issue: GitHubIssue.fromJson(rawIssue.cast<String, Object?>()),
      repo: json['repo']?.toString(),
    );
  }

  Map<String, Object?> toJson() => {
        'issue': issue.toJson(),
        'repo': repo,
      };
}

/// Response payload for `start_ticket`.
///
/// [status] is `'started'` when the run was dispatched immediately and
/// `'queued'` when it was persisted as queued.
class StartTicketResponse {
  const StartTicketResponse({
    required this.status,
    required this.runId,
    this.queuePosition,
  });

  final String status;
  final String runId;
  final int? queuePosition;

  factory StartTicketResponse.fromJson(Map<String, Object?> json) =>
      StartTicketResponse(
        status: (json['status'] ?? '').toString(),
        runId: (json['runId'] ?? '').toString(),
        queuePosition: (json['queuePosition'] as num?)?.toInt(),
      );

  Map<String, Object?> toJson() => {
        'status': status,
        'runId': runId,
        'queuePosition': queuePosition,
      };
}

/// Request payload for `approve_plan` (issue #66 adapter DTO).
class ApprovePlanRequest {
  const ApprovePlanRequest({required this.runId});

  final String runId;

  factory ApprovePlanRequest.fromJson(Map<String, Object?> json) =>
      ApprovePlanRequest(runId: (json['runId'] ?? '').toString());

  Map<String, Object?> toJson() => {'runId': runId};
}

/// Response payload for `approve_plan`.
class ApprovePlanResponse {
  const ApprovePlanResponse({
    required this.runId,
    required this.outcome,
  });

  final String runId;
  final RunOutcome outcome;

  factory ApprovePlanResponse.fromJson(Map<String, Object?> json) =>
      ApprovePlanResponse(
        runId: (json['runId'] ?? '').toString(),
        outcome: RunOutcome.values
                .where((o) => o.name == json['outcome']?.toString())
                .firstOrNull ??
            RunOutcome.held,
      );

  Map<String, Object?> toJson() => {
        'runId': runId,
        'outcome': outcome.name,
      };
}

/// Request payload for `request_changes` (issue #66 adapter DTO).
class RequestChangesRequest {
  const RequestChangesRequest({required this.runId, required this.feedback});

  final String runId;
  final String feedback;

  factory RequestChangesRequest.fromJson(Map<String, Object?> json) =>
      RequestChangesRequest(
        runId: (json['runId'] ?? '').toString(),
        feedback: (json['feedback'] ?? '').toString(),
      );

  Map<String, Object?> toJson() => {
        'runId': runId,
        'feedback': feedback,
      };
}

/// Response payload for `request_changes`.
class RequestChangesResponse {
  const RequestChangesResponse({
    required this.runId,
    required this.outcome,
    required this.toNode,
  });

  final String runId;
  final RunOutcome outcome;
  final GraphNode toNode;

  factory RequestChangesResponse.fromJson(Map<String, Object?> json) =>
      RequestChangesResponse(
        runId: (json['runId'] ?? '').toString(),
        outcome: RunOutcome.values
                .where((o) => o.name == json['outcome']?.toString())
                .firstOrNull ??
            RunOutcome.held,
        toNode: GraphNode.values
                .where((n) => n.name == json['toNode']?.toString())
                .firstOrNull ??
            GraphNode.build,
      );

  Map<String, Object?> toJson() => {
        'runId': runId,
        'outcome': outcome.name,
        'toNode': toNode.name,
      };
}

/// Request payload for `pause_merge` (issue #66 adapter DTO).
class PauseMergeRequest {
  const PauseMergeRequest({required this.runId, required this.paused});

  final String runId;
  final bool paused;

  factory PauseMergeRequest.fromJson(Map<String, Object?> json) =>
      PauseMergeRequest(
        runId: (json['runId'] ?? '').toString(),
        paused: json['paused'] == true,
      );

  Map<String, Object?> toJson() => {
        'runId': runId,
        'paused': paused,
      };
}

/// Response payload for `pause_merge`.
class PauseMergeResponse {
  const PauseMergeResponse({
    required this.runId,
    required this.mergePaused,
  });

  final String runId;
  final bool mergePaused;

  factory PauseMergeResponse.fromJson(Map<String, Object?> json) =>
      PauseMergeResponse(
        runId: (json['runId'] ?? '').toString(),
        mergePaused: json['mergePaused'] == true,
      );

  Map<String, Object?> toJson() => {
        'runId': runId,
        'mergePaused': mergePaused,
      };
}

/// Request payload for `retry_stage` (issue #66 adapter DTO).
class RetryStageRequest {
  const RetryStageRequest({
    required this.runId,
    required this.stage,
    required this.issue,
    this.repo,
  });

  final String runId;
  final GraphNode stage;
  final GitHubIssue issue;
  final String? repo;

  factory RetryStageRequest.fromJson(Map<String, Object?> json) {
    final rawIssue = json['issue'];
    if (rawIssue is! Map) {
      throw const FormatException('RetryStageRequest requires an "issue" map');
    }
    return RetryStageRequest(
      runId: (json['runId'] ?? '').toString(),
      stage: GraphNode.values
              .where((n) => n.name == json['stage']?.toString())
              .firstOrNull ??
          GraphNode.build,
      issue: GitHubIssue.fromJson(rawIssue.cast<String, Object?>()),
      repo: json['repo']?.toString(),
    );
  }

  Map<String, Object?> toJson() => {
        'runId': runId,
        'stage': stage.name,
        'issue': issue.toJson(),
        'repo': repo,
      };
}

/// Response payload for `retry_stage`.
class RetryStageResponse {
  const RetryStageResponse({
    required this.runId,
    required this.outcome,
    required this.stage,
  });

  final String runId;
  final RunOutcome outcome;
  final GraphNode stage;

  factory RetryStageResponse.fromJson(Map<String, Object?> json) =>
      RetryStageResponse(
        runId: (json['runId'] ?? '').toString(),
        outcome: RunOutcome.values
                .where((o) => o.name == json['outcome']?.toString())
                .firstOrNull ??
            RunOutcome.running,
        stage: GraphNode.values
                .where((n) => n.name == json['stage']?.toString())
                .firstOrNull ??
            GraphNode.build,
      );

  Map<String, Object?> toJson() => {
        'runId': runId,
        'outcome': outcome.name,
        'stage': stage.name,
      };
}
