import 'dart:io';

import 'package:foundry/foundry.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _CapturingLlmClient implements LlmClient {
  List<LlmMessage> lastMessages = const [];

  @override
  bool get isMock => false;

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
  }) async {
    lastMessages = messages;
    return const LlmResponse(content: 'ok');
  }

  @override
  Future<List<String>> listModels() async => const ['test-model'];

  @override
  void close() {}
}

void main() {
  group('FactoryChatAgent guarded_paths guidance', () {
    test('includes default guarded_paths and read-only external-fix guidance',
        () async {
      final llm = _CapturingLlmClient();
      final agent = FactoryChatAgent(
        llm: llm,
        github: MockGitHubClient(),
        runStore: RunStore('/tmp/foundry-chat-test'),
      );

      await agent.send(const [ChatMessage(sender: 'you', text: 'why failed?')]);

      final system = llm.lastMessages.first.content ?? '';
      expect(system, contains('foundry.yaml'));
      expect(system, contains('read-only'));
      expect(system, contains('fix it externally'));
      expect(system, contains('separate GitHub issue'));
    });

    test('includes custom guarded_paths from engine config', () async {
      final llm = _CapturingLlmClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(
          guardedPaths: ['foundry.yaml', 'ci/verify.sh'],
        ),
        llm: MockLlmClient(),
        github: MockGitHubClient(),
        repoPath: '/tmp/foundry-chat-test',
        dryRun: true,
      );
      final agent = FactoryChatAgent(
        llm: llm,
        github: MockGitHubClient(),
        runStore: engine.runStore,
        engine: engine,
      );

      await agent.send(const [ChatMessage(sender: 'you', text: 'check verify')]);

      final system = llm.lastMessages.first.content ?? '';
      expect(system, contains('foundry.yaml, ci/verify.sh'));
    });

    test('includes root AGENTS.md verbatim when present and omits when absent',
        () async {
      final tempDir = Directory.systemTemp.createTempSync('foundry-chat-agents-');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final llm = _CapturingLlmClient();
      final agent = FactoryChatAgent(
        llm: llm,
        github: MockGitHubClient(),
        runStore: RunStore(tempDir.path),
      );

      await agent.send(const [ChatMessage(sender: 'you', text: 'hello')]);
      expect(llm.lastMessages.first.content ?? '', isNot(contains('<AGENTS.md>')));

      const agentsMd = '# Chat Repo Rules\nFollow docs/agents/domain.md.\n';
      File(p.join(tempDir.path, 'AGENTS.md')).writeAsStringSync(agentsMd);

      await agent.send(const [ChatMessage(sender: 'you', text: 'hello again')]);
      final system = llm.lastMessages.first.content ?? '';
      expect(system, contains('<AGENTS.md>\n$agentsMd</AGENTS.md>'));
      expect(system, contains('Foundry guardrails always take precedence'));
      expect(system, contains('fix it externally'));
    });

    test('replaces base system prompt with chat override while preserving guardrails and AGENTS.md',
        () async {
      final tempDir = Directory.systemTemp.createTempSync('foundry-chat-p-');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      const agentsMd = '# Chat Rule\nBe concise.\n';
      File(p.join(tempDir.path, 'AGENTS.md')).writeAsStringSync(agentsMd);

      final llm = _CapturingLlmClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(
          prompts: {'chat': 'CUSTOM_CHAT_BASE_PROMPT'},
        ),
        llm: MockLlmClient(),
        github: MockGitHubClient(),
        repoPath: tempDir.path,
        dryRun: true,
      );
      final agent = FactoryChatAgent(
        llm: llm,
        github: MockGitHubClient(),
        runStore: engine.runStore,
        engine: engine,
      );

      await agent.send(const [ChatMessage(sender: 'you', text: 'hi')]);
      final system = llm.lastMessages.first.content ?? '';
      expect(system, startsWith('CUSTOM_CHAT_BASE_PROMPT'));
      expect(system, isNot(contains("Foundry's interactive assistant")));
      expect(system, contains('Repository guardrails:'));
      expect(system, contains('<AGENTS.md>\n$agentsMd</AGENTS.md>'));
    });
  });
}
