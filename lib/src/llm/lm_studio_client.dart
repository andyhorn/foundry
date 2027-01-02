import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config/foundry_config.dart';
import '../engine/agent_role.dart';
import 'llm_client.dart';

/// OpenAI-compatible client targeting a local LM Studio server.
class LmStudioClient extends LlmClient {
  LmStudioClient({
    required this.config,
    http.Client? httpClient,
    this.maxColdLoadRetries = 2,
    this.retryDelay = const Duration(seconds: 1),
  }) : _http = httpClient ?? http.Client();

  final LmStudioConfig config;
  final http.Client _http;
  final int maxColdLoadRetries;
  final Duration retryDelay;

  Uri _endpoint(String path) {
    final base = config.baseUrl.endsWith('/')
        ? config.baseUrl.substring(0, config.baseUrl.length - 1)
        : config.baseUrl;
    return Uri.parse('$base$path');
  }

  /// Queries `/models` on the LM Studio server and returns available model IDs.
  @override
  Future<List<String>> listModels() async {
    final res = await _http
        .get(
          _endpoint('/models'),
          headers: _headers(),
        )
        .timeout(Duration(seconds: config.timeoutSeconds));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw LmStudioException(
        'LM Studio /models returned ${res.statusCode}: ${res.body}',
      );
    }
    final decoded = jsonDecode(res.body);
    if (decoded is! Map) return const [];
    final data = decoded['data'];
    if (data is! List) return const [];
    return data
        .whereType<Map<Object?, Object?>>()
        .map((m) => m['id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toList();
  }

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
  }) async {
    final model = config.modelForRole(role.key);
    final effort = config.effortForRole(role.key);
    final payload = <String, Object?>{
      'model': model,
      'temperature': config.temperature,
      'messages': messages.map((m) => m.toJson()).toList(),
    };
    if (effort != null) {
      payload['reasoning_effort'] = effort;
    }
    if (tools.isNotEmpty) {
      payload['tools'] = tools.map((t) => t.toJson()).toList();
      payload['tool_choice'] = 'auto';
    }
    if (jsonMode) {
      payload['response_format'] = {'type': 'json_object'};
    }

    var res = await _postChatCompletions(payload);

    // Retry transient LM Studio cold-load errors (e.g. "Engine protocol startup
    // was aborted" while a model is loading into memory from disk).
    var loadRetries = 0;
    while (_isTransientLoadError(res) && loadRetries < maxColdLoadRetries) {
      loadRetries++;
      await Future<void>.delayed(retryDelay * loadRetries);
      res = await _postChatCompletions(payload);
    }

    // Some LM Studio / llama.cpp versions reject response_format: json_object
    // with HTTP 400. Retry once without response_format and let parseJsonObject
    // extract JSON from the model's text reply.
    if (jsonMode &&
        res.statusCode == 400 &&
        res.body.toLowerCase().contains('response_format')) {
      payload.remove('response_format');
      res = await _postChatCompletions(payload);
    }

    // Some models/servers reject reasoning_effort with HTTP 400. Retry once
    // without it so per-role effort settings remain safe across models.
    if (effort != null &&
        res.statusCode == 400 &&
        res.body.toLowerCase().contains('reasoning_effort')) {
      payload.remove('reasoning_effort');
      res = await _postChatCompletions(payload);
    }

    if (res.statusCode == 429) {
      throw RateLimitException(
        'LM Studio /chat/completions returned 429: ${res.body}',
        retryAfterMs: _retryAfterMs(res.headers['retry-after']),
      );
    }

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw LmStudioException(
        'LM Studio /chat/completions returned ${res.statusCode}: ${res.body}',
      );
    }

    final decoded = jsonDecode(res.body);
    if (decoded is! Map) {
      throw const LmStudioException('Unexpected non-object JSON from LM Studio');
    }
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) {
      throw const LmStudioException('LM Studio returned no choices');
    }
    final first = choices.first;
    if (first is! Map || first['message'] is! Map) {
      throw const LmStudioException('Malformed choice message from LM Studio');
    }
    final msg = (first['message'] as Map).cast<String, Object?>();
    final content = (msg['content'] ?? '').toString();
    final rawCalls = msg['tool_calls'];
    final toolCalls = <ToolCall>[];
    if (rawCalls is List) {
      for (final raw in rawCalls) {
        if (raw is! Map) continue;
        final fn = raw['function'];
        if (fn is! Map) continue;
        final argsStr = (fn['arguments'] ?? '{}').toString();
        Map<String, Object?> args = const {};
        try {
          final parsed = jsonDecode(argsStr);
          if (parsed is Map) args = parsed.cast<String, Object?>();
        } catch (_) {
          args = {'_raw': argsStr};
        }
        toolCalls.add(
          ToolCall(
            id: (raw['id'] ?? 'call_${toolCalls.length}').toString(),
            name: (fn['name'] ?? '').toString(),
            arguments: args,
          ),
        );
      }
    }

    return LlmResponse(
      content: content,
      toolCalls: toolCalls,
      model: decoded['model']?.toString() ?? model,
    );
  }

  /// Parses a `Retry-After` header (delta-seconds) into milliseconds.
  static int? _retryAfterMs(String? header) {
    final seconds = int.tryParse(header?.trim() ?? '');
    return seconds == null ? null : seconds * 1000;
  }

  static bool _isTransientLoadError(http.Response res) {
    if (res.statusCode == 503) return true;
    if (res.statusCode != 400) return false;
    final lower = res.body.toLowerCase();
    return lower.contains('engine protocol startup was aborted') ||
        lower.contains('failed to load model') ||
        lower.contains('model is loading');
  }

  Future<http.Response> _postChatCompletions(Map<String, Object?> payload) =>
      _http
          .post(
            _endpoint('/chat/completions'),
            headers: _headers(),
            body: jsonEncode(payload),
          )
          .timeout(Duration(seconds: config.timeoutSeconds));

  Map<String, String> _headers() => {
        'Content-Type': 'application/json',
        if (config.apiKey.isNotEmpty) 'Authorization': 'Bearer ${config.apiKey}',
      };

  @override
  void close() => _http.close();
}

class LmStudioException implements Exception {
  const LmStudioException(this.message);
  final String message;

  @override
  String toString() => 'LmStudioException: $message';
}
