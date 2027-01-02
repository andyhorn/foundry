import 'factory_state.dart';

/// Live progress event emitted by the Foundry graph engine.
sealed class RunEvent {
  const RunEvent({required this.runId});
  final String runId;

  /// Deserializes one of the JSON-serializable event variants
  /// ([PlanRejectedEvent], [CodeRejectedToBuildEvent], [HeartbeatEvent],
  /// [WaitStateChangedEvent]) by its `type` discriminator.
  ///
  /// Throws [FormatException] for a missing/unknown `type` or an unknown
  /// stage/source/wait-state wire value. Legacy variants have no JSON
  /// representation in this issue.
  factory RunEvent.fromJson(Map<String, Object?> json) {
    final type = json['type']?.toString();
    switch (type) {
      case 'plan_rejected':
        return PlanRejectedEvent.fromJson(json);
      case 'code_rejected_to_build':
        return CodeRejectedToBuildEvent.fromJson(json);
      case 'heartbeat':
        return HeartbeatEvent.fromJson(json);
      case 'wait_state_changed':
        return WaitStateChangedEvent.fromJson(json);
      case null:
        throw const FormatException('RunEvent JSON is missing a type');
      default:
        throw FormatException('Unknown RunEvent type: $type');
    }
  }
}

final class NodeStartedEvent extends RunEvent {
  const NodeStartedEvent({
    required super.runId,
    required this.node,
    this.iteration = 1,
  });

  final GraphNode node;
  final int iteration;
}

final class NodeCompletedEvent extends RunEvent {
  const NodeCompletedEvent({
    required super.runId,
    required this.node,
    required this.status,
    required this.message,
  });

  final GraphNode node;
  final NodeStatus status;
  final String message;
}

final class LogEvent extends RunEvent {
  const LogEvent({required super.runId, required this.message});
  final String message;
}

final class AgentMessageEvent extends RunEvent {
  const AgentMessageEvent({
    required super.runId,
    required this.issueNumber,
    required this.role,
    required this.message,
    required this.isQuestion,
    this.questionId,
    this.options = const [],
    this.severity,
  });

  final int issueNumber;
  final String role;
  final String message;
  final bool isQuestion;
  final String? questionId;
  final List<String> options;
  final String? severity;
}

final class RunFinishedEvent extends RunEvent {
  const RunFinishedEvent({
    required super.runId,
    required this.run,
  });

  final FactoryRun run;
}

/// Why a run is currently paused or throttled.
enum WaitState {
  none('none'),
  rateLimited('rate_limited'),
  awaitingHuman('awaiting_human'),
  mergePaused('merge_paused');

  const WaitState(this.wireName);

  final String wireName;

  static WaitState fromWireName(String wireName) {
    for (final state in WaitState.values) {
      if (state.wireName == wireName) return state;
    }
    throw FormatException('Unknown WaitState wire name: $wireName');
  }
}

/// Emitted when a plan review rejects a plan, sending the run back to the
/// planner for another iteration.
final class PlanRejectedEvent extends RunEvent {
  const PlanRejectedEvent({
    required super.runId,
    required this.iteration,
    required this.reason,
    required this.findingsCount,
  });

  final int iteration;
  final String reason;
  final int findingsCount;

  Map<String, Object?> toJson() => {
        'type': 'plan_rejected',
        'runId': runId,
        'iteration': iteration,
        'reason': reason,
        'findingsCount': findingsCount,
      };

  factory PlanRejectedEvent.fromJson(Map<String, Object?> json) {
    if (json['type']?.toString() != 'plan_rejected') {
      throw FormatException(
        'Expected type plan_rejected, got ${json['type']}',
      );
    }
    return PlanRejectedEvent(
      runId: (json['runId'] ?? '').toString(),
      iteration: (json['iteration'] as num?)?.toInt() ?? 1,
      reason: (json['reason'] ?? '').toString(),
      findingsCount: (json['findingsCount'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Emitted when a verify/code-review/PR-review rejection sends the run back
/// to the build node for rework.
final class CodeRejectedToBuildEvent extends RunEvent {
  const CodeRejectedToBuildEvent({
    required super.runId,
    required this.source,
    required this.iteration,
    required this.reason,
  });

  final GraphNode source;
  final int iteration;
  final String reason;

  Map<String, Object?> toJson() => {
        'type': 'code_rejected_to_build',
        'runId': runId,
        'source': source.name,
        'iteration': iteration,
        'reason': reason,
      };

  factory CodeRejectedToBuildEvent.fromJson(Map<String, Object?> json) {
    if (json['type']?.toString() != 'code_rejected_to_build') {
      throw FormatException(
        'Expected type code_rejected_to_build, got ${json['type']}',
      );
    }
    final sourceName = (json['source'] ?? '').toString();
    final source = GraphNode.values
        .where((n) => n.name == sourceName)
        .firstOrNull;
    if (source == null) {
      throw FormatException('Unknown CodeRejectedToBuildEvent source: $sourceName');
    }
    return CodeRejectedToBuildEvent(
      runId: (json['runId'] ?? '').toString(),
      source: source,
      iteration: (json['iteration'] as num?)?.toInt() ?? 1,
      reason: (json['reason'] ?? '').toString(),
    );
  }
}

/// Periodic (and final) liveness signal carrying the run's current
/// [LifecycleStage].
final class HeartbeatEvent extends RunEvent {
  const HeartbeatEvent({
    required super.runId,
    required this.stage,
    required this.timestamp,
    this.activeRole,
  });

  final LifecycleStage stage;
  final DateTime timestamp;
  final String? activeRole;

  Map<String, Object?> toJson() => {
        'type': 'heartbeat',
        'runId': runId,
        'stage': stage.wireName,
        'timestamp': timestamp.toIso8601String(),
        'activeRole': activeRole,
      };

  factory HeartbeatEvent.fromJson(Map<String, Object?> json) {
    if (json['type']?.toString() != 'heartbeat') {
      throw FormatException('Expected type heartbeat, got ${json['type']}');
    }
    final stage = LifecycleStage.fromWireName((json['stage'] ?? '').toString());
    final parsed = DateTime.tryParse((json['timestamp'] ?? '').toString());
    if (parsed == null) {
      throw FormatException(
        'Invalid HeartbeatEvent timestamp: ${json['timestamp']}',
      );
    }
    return HeartbeatEvent(
      runId: (json['runId'] ?? '').toString(),
      stage: stage,
      timestamp: parsed,
      activeRole: json['activeRole']?.toString(),
    );
  }
}

/// Emitted when a run enters or leaves a wait state (approval, rate limit,
/// merge pause).
final class WaitStateChangedEvent extends RunEvent {
  const WaitStateChangedEvent({
    required super.runId,
    required this.state,
    this.reason,
    this.retryAfterMs,
  });

  final WaitState state;
  final String? reason;
  final int? retryAfterMs;

  Map<String, Object?> toJson() => {
        'type': 'wait_state_changed',
        'runId': runId,
        'state': state.wireName,
        'reason': reason,
        'retryAfterMs': retryAfterMs,
      };

  factory WaitStateChangedEvent.fromJson(Map<String, Object?> json) {
    if (json['type']?.toString() != 'wait_state_changed') {
      throw FormatException(
        'Expected type wait_state_changed, got ${json['type']}',
      );
    }
    final state = WaitState.fromWireName((json['state'] ?? '').toString());
    return WaitStateChangedEvent(
      runId: (json['runId'] ?? '').toString(),
      state: state,
      reason: json['reason']?.toString(),
      retryAfterMs: (json['retryAfterMs'] as num?)?.toInt(),
    );
  }
}
