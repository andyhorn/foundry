import '../engine/agent_role.dart';
import '../llm/llm_client.dart';
import '../models/factory_state.dart';

/// Internal signal thrown when an agent calls `ask_human` to pause the run
/// cleanly with [RunOutcome.awaitingInput].
class AskHumanPauseException implements Exception {
  const AskHumanPauseException(this.question);
  final PendingQuestion question;

  @override
  String toString() => 'AskHumanPauseException(${question.id})';
}

/// Tool definitions allowing factory agents to message or ask the human.
class HumanMessagingTools {
  static const String notifyToolName = 'notify_human';
  static const String askToolName = 'ask_human';

  /// Factory roles permitted to call [notifyHumanTool] and [askHumanTool].
  static const Set<AgentRole> allowedRoles = {
    AgentRole.issueReviewer,
    AgentRole.planner,
    AgentRole.planReviewer,
    AgentRole.builder,
    AgentRole.codeReviewer,
    AgentRole.prReviewer,
  };

  static const ToolDefinition notifyHumanTool = ToolDefinition(
    name: notifyToolName,
    description:
        'Send a non-blocking notification to the human about progress, '
        'unusual findings, or risks while continuing execution.',
    parameters: {
      'type': 'object',
      'properties': {
        'message': {
          'type': 'string',
          'description': 'Clear, concise message for the human.',
        },
        'severity': {
          'type': 'string',
          'enum': ['info', 'warning', 'error'],
          'description': 'Optional severity level (defaults to info).',
        },
      },
      'required': ['message'],
    },
  );

  static const ToolDefinition askHumanTool = ToolDefinition(
    name: askToolName,
    description:
        'Ask the human a blocking question and pause the run until they reply. '
        'Use when you are stuck, hit ambiguity, or need direction before continuing.',
    parameters: {
      'type': 'object',
      'properties': {
        'message': {
          'type': 'string',
          'description': 'Specific question for the human.',
        },
        'options': {
          'type': 'array',
          'items': {'type': 'string'},
          'description': 'Optional list of quick-reply choices.',
        },
      },
      'required': ['message'],
    },
  );

  static const List<ToolDefinition> all = [
    notifyHumanTool,
    askHumanTool,
  ];

  static bool isMessagingTool(String name) =>
      name == notifyToolName || name == askToolName;

  static bool isAllowedFor(AgentRole role) => allowedRoles.contains(role);
}
