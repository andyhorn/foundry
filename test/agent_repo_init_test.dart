import 'dart:io';

import 'package:foundry/foundry.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

class _SequenceLlmClient implements LlmClient {
  _SequenceLlmClient(this._responses);

  final List<LlmResponse> _responses;
  int _idx = 0;

  @override
  bool get isMock => false;

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
    String? modelOverride,
  }) async {
    if (_idx >= _responses.length) {
      return const LlmResponse(content: 'done');
    }
    return _responses[_idx++];
  }

  @override
  Future<List<String>> listModels() async => const ['test-model'];

  @override
  void close() {}
}

void main() {
  group('GhCliGitHubClient.buildCreateRepoArgs', () {
    test('defaults to public without owner, description, or --push', () {
      final args = GhCliGitHubClient.buildCreateRepoArgs(name: 'my-app');
      expect(
        args,
        equals(['repo', 'create', 'my-app', '--public', '--source=.', '--remote=origin']),
      );
      expect(args, isNot(contains('--push')));
    });

    test('supports owner, private, description, and custom remote', () {
      final args = GhCliGitHubClient.buildCreateRepoArgs(
        name: 'my-app',
        owner: 'my-org',
        isPrivate: true,
        description: 'Sample repo',
        remote: 'upstream',
      );
      expect(
        args,
        equals([
          'repo',
          'create',
          'my-org/my-app',
          '--private',
          '--source=.',
          '--remote=upstream',
          '--description',
          'Sample repo',
        ]),
      );
      expect(args, isNot(contains('--push')));
    });
  });

  group('MockGitHubClient.createRepo', () {
    test('returns simulated CreatedRepo offline', () async {
      final gh = MockGitHubClient(repoName: 'andy/demo');
      final created = await gh.createRepo(name: 'new-proj');
      expect(created.nameWithOwner, 'andy/new-proj');
      expect(created.url, 'https://github.com/andy/new-proj');
      expect(created.remote, 'origin');
      expect(gh.createdRepos, hasLength(1));
    });
  });

  group('FactoryChatAgent repo init tools', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('foundry_repo_init_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('init_git_repo initializes repo and is idempotent', () async {
      final llm = _SequenceLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(id: '1', name: 'init_git_repo', arguments: {'default_branch': 'main'}),
          ],
        ),
        const LlmResponse(content: 'initialized'),
      ]);
      final agent = FactoryChatAgent(
        llm: llm,
        github: MockGitHubClient(),
        runStore: RunStore(tempDir.path),
      );
      final res1 = await agent.send(const [ChatMessage(sender: 'you', text: 'init git')]);
      expect(Directory(p.join(tempDir.path, '.git')).existsSync(), isTrue);
      expect(res1.toolNotes.first, contains('Initialized git repository'));

      final llm2 = _SequenceLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(id: '2', name: 'init_git_repo', arguments: {}),
          ],
        ),
        const LlmResponse(content: 'already exists'),
      ]);
      final agent2 = FactoryChatAgent(
        llm: llm2,
        github: MockGitHubClient(),
        runStore: RunStore(tempDir.path),
      );
      final res2 = await agent2.send(const [ChatMessage(sender: 'you', text: 'init again')]);
      expect(res2.toolNotes.first, contains('already initialized'));
    });

    test('create_github_repo uses defaults, reports createdRepo, and skips existing remote', () async {
      await Process.run('git', ['init', '-b', 'main'], workingDirectory: tempDir.path);
      final gh = MockGitHubClient(repoName: 'andy/seed');
      final llm = _SequenceLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(id: '1', name: 'create_github_repo', arguments: {}),
          ],
        ),
        const LlmResponse(content: 'created'),
      ]);
      final agent = FactoryChatAgent(
        llm: llm,
        github: gh,
        runStore: RunStore(tempDir.path),
      );
      final res = await agent.send(const [ChatMessage(sender: 'you', text: 'create repo')]);
      final expectedName = p.basename(p.normalize(tempDir.path));
      expect(res.createdRepo, 'andy/$expectedName');
      expect(gh.createdRepos.single.remote, 'origin');
      expect(res.toolNotes.first, contains('Created public GitHub repo'));
      final logRes = await Process.run('git', ['log'], workingDirectory: tempDir.path);
      expect(logRes.exitCode, isNot(0));

      await Process.run(
        'git',
        ['remote', 'add', 'origin', 'https://github.com/andy/existing.git'],
        workingDirectory: tempDir.path,
      );
      final llm2 = _SequenceLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(id: '2', name: 'create_github_repo', arguments: {}),
          ],
        ),
        const LlmResponse(content: 'skipped'),
      ]);
      final agent2 = FactoryChatAgent(
        llm: llm2,
        github: gh,
        runStore: RunStore(tempDir.path),
      );
      final res2 = await agent2.send(const [ChatMessage(sender: 'you', text: 'create again')]);
      expect(res2.createdRepo, isNull);
      expect(res2.toolNotes.first, contains('already exists'));
    });

    test('init_foundry_config writes foundry.yaml + .gitignore and respects force', () async {
      final llm1 = _SequenceLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(
              id: '1',
              name: 'init_foundry_config',
              arguments: {'repo': 'andy/demo'},
            ),
          ],
        ),
        const LlmResponse(content: 'configured'),
      ]);
      final agent1 = FactoryChatAgent(
        llm: llm1,
        github: MockGitHubClient(),
        runStore: RunStore(tempDir.path),
      );
      final res1 = await agent1.send(const [ChatMessage(sender: 'you', text: 'setup foundry')]);
      expect(res1.configMutated, isTrue);
      final configFile = File(p.join(tempDir.path, 'foundry.yaml'));
      final gitignoreFile = File(p.join(tempDir.path, '.gitignore'));
      expect(configFile.existsSync(), isTrue);
      expect(configFile.readAsStringSync(), contains('andy/demo'));
      expect(gitignoreFile.readAsStringSync(), contains('.foundry/'));

      // Re-run without force: skips overwrite and does not duplicate .foundry/
      final llm2 = _SequenceLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(id: '2', name: 'init_foundry_config', arguments: {}),
          ],
        ),
        const LlmResponse(content: 'skipped'),
      ]);
      final agent2 = FactoryChatAgent(
        llm: llm2,
        github: MockGitHubClient(),
        runStore: RunStore(tempDir.path),
      );
      final res2 = await agent2.send(const [ChatMessage(sender: 'you', text: 'setup again')]);
      expect(res2.configMutated, isFalse);
      expect(
        RegExp(r'\.foundry/').allMatches(gitignoreFile.readAsStringSync()).length,
        1,
      );

      // Re-run with force: overwrites
      final llm3 = _SequenceLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(
              id: '3',
              name: 'init_foundry_config',
              arguments: {'force': true, 'repo': 'andy/other'},
            ),
          ],
        ),
        const LlmResponse(content: 'overwritten'),
      ]);
      final agent3 = FactoryChatAgent(
        llm: llm3,
        github: MockGitHubClient(),
        runStore: RunStore(tempDir.path),
      );
      final res3 = await agent3.send(const [ChatMessage(sender: 'you', text: 'force setup')]);
      expect(res3.configMutated, isTrue);
      expect(configFile.readAsStringSync(), contains('andy/other'));
    });
  });

  group('FoundryTuiModel.isNoRepoError', () {
    test('matches common non-git and no-remote gh errors', () {
      expect(FoundryTuiModel.isNoRepoError('fatal: not a git repository'), isTrue);
      expect(FoundryTuiModel.isNoRepoError('no git remotes found'), isTrue);
      expect(FoundryTuiModel.isNoRepoError('HTTP 401: Unauthorized'), isFalse);
    });
  });
}
