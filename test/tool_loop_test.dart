import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

void main() {
  group('runToolLoop', () {
    test('executes tool calls and appends assistant/tool messages', () async {
      final llm = _FakeLoopLlm([
        const LlmResponse(
          content: 'Checking...',
          toolCalls: [
            ToolCall(id: 'c1', name: 'echo', arguments: {'msg': 'hi'}),
          ],
        ),
        const LlmResponse(content: 'All done.'),
      ]);
      final messages = <LlmMessage>[LlmMessage.user('Say hi')];
      final seen = <String>[];

      final res = await runToolLoop(
        llm: llm,
        role: AgentRole.builder,
        messages: messages,
        tools: const [],
        maxTurns: 4,
        onToolCall: (call) async {
          seen.add(call.name);
          return 'echo:${call.arguments['msg']}';
        },
      );

      expect(res.content, 'All done.');
      expect(res.hitTurnLimit, isFalse);
      expect(res.cancelled, isFalse);
      expect(seen, ['echo']);
      expect(messages.map((m) => m.role).toList(), [
        'user',
        'assistant',
        'tool',
      ]);
      expect(messages.last.content, 'echo:hi');
    });

    test('stops with hitTurnLimit when maxTurns is exhausted', () async {
      final llm = _FakeLoopLlm([
        const LlmResponse(
          content: '',
          toolCalls: [ToolCall(id: 'c1', name: 'loop', arguments: {})],
        ),
        const LlmResponse(
          content: '',
          toolCalls: [ToolCall(id: 'c2', name: 'loop', arguments: {})],
        ),
      ]);

      final res = await runToolLoop(
        llm: llm,
        role: AgentRole.builder,
        messages: [LlmMessage.user('Loop')],
        tools: const [],
        maxTurns: 2,
        onToolCall: (_) async => 'ok',
      );

      expect(res.hitTurnLimit, isTrue);
      expect(res.cancelled, isFalse);
    });

    test('cancels before next turn when isCancelled becomes true', () async {
      var cancelled = false;
      final llm = _FakeLoopLlm([
        const LlmResponse(
          content: '',
          toolCalls: [ToolCall(id: 'c1', name: 'step', arguments: {})],
        ),
        const LlmResponse(content: 'Should not run'),
      ]);

      final res = await runToolLoop(
        llm: llm,
        role: AgentRole.builder,
        messages: [LlmMessage.user('Run')],
        tools: const [],
        maxTurns: 3,
        isCancelled: () => cancelled,
        onToolCall: (_) async {
          cancelled = true;
          return 'ok';
        },
      );

      expect(res.cancelled, isTrue);
      expect(res.hitTurnLimit, isFalse);
    });
  });
}

class _FakeLoopLlm extends LlmClient {
  _FakeLoopLlm(this._responses);

  final List<LlmResponse> _responses;
  int _index = 0;

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
  }) async =>
      _responses[_index++];
}
