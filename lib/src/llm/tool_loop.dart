import '../engine/agent_role.dart';
import 'llm_client.dart';

/// Result returned by [runToolLoop].
class ToolLoopResult {
  const ToolLoopResult({
    required this.content,
    this.hitTurnLimit = false,
    this.cancelled = false,
  });

  /// Final assistant text reply (trimmed).
  final String content;

  /// True when the loop exhausted [maxTurns] while the model kept calling tools.
  final bool hitTurnLimit;

  /// True when [isCancelled] returned true before completing.
  final bool cancelled;
}

/// Runs an OpenAI-style tool-calling conversation loop against [llm].
///
/// Appends assistant tool-call messages and tool outputs directly to [messages]
/// until the model returns no tool calls, [maxTurns] is reached, or
/// [isCancelled] returns true.
Future<ToolLoopResult> runToolLoop({
  required LlmClient llm,
  required AgentRole role,
  required List<LlmMessage> messages,
  required List<ToolDefinition> tools,
  required int maxTurns,
  required Future<String> Function(ToolCall call) onToolCall,
  bool Function()? isCancelled,
}) async {
  for (var turn = 0; turn < maxTurns; turn++) {
    if (isCancelled?.call() == true) {
      return const ToolLoopResult(content: 'Cancelled', cancelled: true);
    }
    final res = await llm.complete(
      role: role,
      messages: messages,
      tools: tools,
    );
    if (res.toolCalls.isEmpty) {
      return ToolLoopResult(content: res.content.trim());
    }
    messages.add(LlmMessage.assistant(res.content, toolCalls: res.toolCalls));
    for (final call in res.toolCalls) {
      if (isCancelled?.call() == true) {
        return const ToolLoopResult(content: 'Cancelled', cancelled: true);
      }
      final output = await onToolCall(call);
      messages.add(
        LlmMessage.tool(
          toolCallId: call.id,
          name: call.name,
          content: output,
        ),
      );
    }
  }
  return ToolLoopResult(
    content: 'Reached max tool turns ($maxTurns)',
    hitTurnLimit: true,
  );
}
