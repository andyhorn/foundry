import 'dart:convert';

import '../engine/agent_role.dart';

/// A tool definition exposed to an LLM supporting OpenAI-style tool calling.
class ToolDefinition {
  const ToolDefinition({
    required this.name,
    required this.description,
    required this.parameters,
  });

  final String name;
  final String description;
  final Map<String, Object?> parameters;

  Map<String, Object?> toJson() => {
        'type': 'function',
        'function': {
          'name': name,
          'description': description,
          'parameters': parameters,
        },
      };
}

/// A tool call requested by the LLM.
class ToolCall {
  const ToolCall({
    required this.id,
    required this.name,
    required this.arguments,
  });

  final String id;
  final String name;
  final Map<String, Object?> arguments;

  Map<String, Object?> toJson() => {
        'id': id,
        'type': 'function',
        'function': {
          'name': name,
          'arguments': jsonEncode(arguments),
        },
      };
}

/// A message in a chat completion conversation.
class LlmMessage {
  const LlmMessage({
    required this.role,
    this.content,
    this.toolCalls = const [],
    this.toolCallId,
    this.name,
  });

  final String role;
  final String? content;
  final List<ToolCall> toolCalls;
  final String? toolCallId;
  final String? name;

  factory LlmMessage.system(String content) =>
      LlmMessage(role: 'system', content: content);

  factory LlmMessage.user(String content) =>
      LlmMessage(role: 'user', content: content);

  factory LlmMessage.assistant(
    String? content, {
    List<ToolCall> toolCalls = const [],
  }) =>
      LlmMessage(role: 'assistant', content: content, toolCalls: toolCalls);

  factory LlmMessage.tool({
    required String toolCallId,
    required String name,
    required String content,
  }) =>
      LlmMessage(
        role: 'tool',
        toolCallId: toolCallId,
        name: name,
        content: content,
      );

  Map<String, Object?> toJson() {
    final map = <String, Object?>{'role': role};
    if (content != null) map['content'] = content;
    if (toolCalls.isNotEmpty) {
      map['tool_calls'] = toolCalls.map((t) => t.toJson()).toList();
    }
    if (toolCallId != null) map['tool_call_id'] = toolCallId;
    if (name != null) map['name'] = name;
    return map;
  }
}

/// Response returned from a single chat completion call.
class LlmResponse {
  const LlmResponse({
    required this.content,
    this.toolCalls = const [],
    this.model,
  });

  final String content;
  final List<ToolCall> toolCalls;
  final String? model;
}

/// Thrown when an LLM backend reports rate limiting (HTTP 429).
///
/// [retryAfterMs] carries the server's `Retry-After` hint in milliseconds
/// when one was supplied.
class RateLimitException implements Exception {
  const RateLimitException(this.message, {this.retryAfterMs});

  final String message;
  final int? retryAfterMs;

  @override
  String toString() => 'RateLimitException: $message';
}

/// Abstract interface for LLM backends (LM Studio, mock, etc.).
abstract class LlmClient {
  /// Whether this adapter is a deterministic mock rather than a live backend.
  bool get isMock => false;

  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
  });

  /// Returns model IDs reported by this backend.
  Future<List<String>> listModels() async => const [];

  /// Releases any underlying resources held by this backend.
  void close() {}

  /// Extracts a JSON object from an LLM response (handling markdown fences).
  static Map<String, Object?> parseJsonObject(String text) {
    final trimmed = text.trim();
    final fenced = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(trimmed);
    final candidate = (fenced?.group(1) ?? trimmed).trim();
    final start = candidate.indexOf('{');
    final end = candidate.lastIndexOf('}');
    if (start == -1 || end == -1 || end <= start) {
      throw FormatException('No JSON object found in model output:\n$text');
    }
    final decoded = jsonDecode(candidate.substring(start, end + 1));
    if (decoded is! Map) {
      throw FormatException('Expected JSON object, got ${decoded.runtimeType}');
    }
    return decoded.cast<String, Object?>();
  }
}
