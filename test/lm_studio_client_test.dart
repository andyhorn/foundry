import 'dart:convert';

import 'package:foundry/foundry.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  group('LmStudioClient', () {
    test('parses chat completion response and tool calls', () async {
      final mockHttp = MockClient((request) async {
        expect(request.url.toString(), 'http://localhost:1234/v1/chat/completions');
        final body = jsonDecode(request.body) as Map<String, Object?>;
        expect(body['model'], 'my-coder');
        return http.Response(
          jsonEncode({
            'model': 'my-coder',
            'choices': [
              {
                'message': {
                  'content': '',
                  'tool_calls': [
                    {
                      'id': 'call_1',
                      'function': {
                        'name': 'read_file',
                        'arguments': jsonEncode({'path': 'lib/main.dart'}),
                      },
                    },
                  ],
                },
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final client = LmStudioClient(
        config: const LmStudioConfig(
          models: {'builder': 'my-coder'},
        ),
        httpClient: mockHttp,
      );

      final res = await client.complete(
        role: AgentRole.builder,
        messages: [LlmMessage.user('Read main.dart')],
        tools: WorkspaceTools.builderTools,
      );

      expect(res.model, 'my-coder');
      expect(res.toolCalls, hasLength(1));
      expect(res.toolCalls.first.name, 'read_file');
      expect(res.toolCalls.first.arguments['path'], 'lib/main.dart');
      client.close();
    });

    test('retries without response_format when server rejects json_object', () async {
      var attempts = 0;
      final mockHttp = MockClient((request) async {
        attempts++;
        final body = jsonDecode(request.body) as Map<String, Object?>;
        if (attempts == 1) {
          expect(body['response_format'], {'type': 'json_object'});
          return http.Response(
            '{"error":"response_format.type json_object is not supported"}',
            400,
          );
        }
        expect(body.containsKey('response_format'), isFalse);
        return http.Response(
          jsonEncode({
            'model': 'local-model',
            'choices': [
              {
                'message': {
                  'content': '{"approved": true, "summary": "ok", "findings": []}',
                },
              },
            ],
          }),
          200,
        );
      });

      final client = LmStudioClient(
        config: const LmStudioConfig(),
        httpClient: mockHttp,
      );

      final res = await client.complete(
        role: AgentRole.planReviewer,
        jsonMode: true,
        messages: [LlmMessage.user('Review plan')],
      );

      expect(attempts, 2);
      expect(LlmClient.parseJsonObject(res.content)['approved'], isTrue);
      client.close();
    });

    test('retries transient cold-load errors from LM Studio', () async {
      var attempts = 0;
      final mockHttp = MockClient((request) async {
        attempts++;
        if (attempts == 1) {
          return http.Response(
            '{"error":{"message":"Failed to load model \\"qwen/qwen4-35b-a3b\\". Error: Engine protocol startup was aborted."}}',
            400,
          );
        }
        return http.Response(
          jsonEncode({
            'model': 'qwen/qwen4-35b-a3b',
            'choices': [
              {
                'message': {
                  'content': 'ready',
                },
              },
            ],
          }),
          200,
        );
      });

      final client = LmStudioClient(
        config: const LmStudioConfig(defaultModel: 'qwen/qwen4-35b-a3b'),
        httpClient: mockHttp,
        maxColdLoadRetries: 2,
        retryDelay: Duration.zero,
      );

      final res = await client.complete(
        role: AgentRole.builder,
        messages: [LlmMessage.user('hi')],
      );

      expect(attempts, 2);
      expect(res.content, 'ready');
      client.close();
    });

    test('maps HTTP 429 with Retry-After header to RateLimitException', () async {
      final mockHttp = MockClient((request) async {
        return http.Response(
          '{"error":"rate limited"}',
          429,
          headers: {'retry-after': '2'},
        );
      });

      final client = LmStudioClient(
        config: const LmStudioConfig(),
        httpClient: mockHttp,
      );

      await expectLater(
        client.complete(
          role: AgentRole.builder,
          messages: [LlmMessage.user('hi')],
        ),
        throwsA(
          isA<RateLimitException>()
              .having((e) => e.retryAfterMs, 'retryAfterMs', 2000)
              .having((e) => e.message, 'message', contains('429')),
        ),
      );
      client.close();
    });
  });

  group('LlmClient.parseJsonObject', () {
    test('extracts JSON from markdown code fence', () {
      final parsed = LlmClient.parseJsonObject(
        'Here you go:\n```json\n{"approved": true, "summary": "ok"}\n```',
      );
      expect(parsed['approved'], isTrue);
      expect(parsed['summary'], 'ok');
    });
  });
}
