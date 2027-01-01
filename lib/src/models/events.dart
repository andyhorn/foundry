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
