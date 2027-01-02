import 'factory_state.dart';

/// Live progress event emitted by the Foundry graph engine.
sealed class RunEvent {
  const RunEvent({required this.runId});
  final String runId;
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

/// Why a run is waiting at a human gate, as reported by
/// [WaitStateChangedEvent].
///
/// The wire names are stable machine-readable strings; the persisted
/// [FactoryRun.mergePaused] JSON key stays camelCase.
enum WaitState {
  none('none'),
  mergePaused('merge_paused');

  const WaitState(this.wireName);

  final String wireName;
}

/// Emitted when a run's wait state changes (e.g. merge paused/resumed).
final class WaitStateChangedEvent extends RunEvent {
  const WaitStateChangedEvent({
    required super.runId,
    required this.waitState,
    required this.previousWaitState,
  });

  final WaitState waitState;
  final WaitState previousWaitState;
}

/// Emitted by `request_changes` when a run is sent back along a rework
/// back-edge from [fromNode] to [toNode] with human [feedback].
final class ReworkBackEdgeEvent extends RunEvent {
  const ReworkBackEdgeEvent({
    required super.runId,
    this.fromNode,
    required this.toNode,
    required this.feedback,
  });

  final GraphNode? fromNode;
  final GraphNode toNode;
  final String feedback;
}
