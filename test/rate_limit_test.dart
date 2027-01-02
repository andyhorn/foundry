import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

/// Throws [RateLimitException] on the first complete call, then behaves
/// like a happy-path mock.
class _RateLimitedClient extends MockLlmClient {
  var _calls = 0;

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
  }) async {
    _calls++;
    if (_calls == 1) {
      throw const RateLimitException('429 Too Many Requests', retryAfterMs: 1234);
    }
    return super.complete(
      role: role,
      messages: messages,
      tools: tools,
      jsonMode: jsonMode,
    );
  }
}

void main() {
  group('rate-limit wait state', () {
    test('first-call 429 emits rate_limited with retryAfterMs and holds run',
        () async {
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(prMode: PrMode.single),
        llm: _RateLimitedClient(),
        github: github,
        repoPath: '/tmp/foundry-test',
        dryRun: true,
      );
      final events = <RunEvent>[];
      final run = await engine.run(await github.getIssue(101), onEvent: events.add);

      expect(run.outcome, RunOutcome.held);
      expect(run.reason, 'rate-limited');
      final waits = events.whereType<WaitStateChangedEvent>().toList();
      expect(waits, hasLength(1));
      expect(waits.single.state, WaitState.rateLimited);
      expect(waits.single.retryAfterMs, 1234);
      expect(waits.single.reason, '429 Too Many Requests');
      expect(events.whereType<RunFinishedEvent>(), hasLength(1));
    });
  });
}
