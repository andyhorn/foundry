import 'dart:io';

import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

void main() {
  group('FoundryConfig', () {
    test('defaultYaml round-trips through FoundryConfig.load', () {
      final tempDir = Directory.systemTemp.createTempSync('foundry-cfg-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final file = File('${tempDir.path}/foundry.yaml');
      file.writeAsStringSync(
        FoundryConfig.defaultYaml(
          repo: 'acme/widget',
          baseUrl: 'http://127.0.0.1:9999/v1',
          defaultModel: 'my-model',
        ),
      );

      final loaded = FoundryConfig.load(tempDir.path);
      const defaults = FoundryConfig();
      expect(loaded.repo, 'acme/widget');
      expect(loaded.lmStudio.baseUrl, 'http://127.0.0.1:9999/v1');
      expect(loaded.lmStudio.defaultModel, 'my-model');
      expect(loaded.maxPlanLoops, defaults.maxPlanLoops);
      expect(loaded.maxBuildLoops, defaults.maxBuildLoops);
      expect(loaded.guardedPaths, defaults.guardedPaths);
      expect(loaded.prMode, defaults.prMode);
    });

    test('resolveWorktreeRoot handles default, relative, and absolute paths', () {
      const defaults = FoundryConfig();
      expect(
        defaults.resolveWorktreeRoot('/repos/app'),
        '/repos/app.foundry',
      );

      const rel = FoundryConfig(worktreeRoot: '../wt');
      expect(rel.resolveWorktreeRoot('/repos/app'), '/repos/wt');

      const abs = FoundryConfig(worktreeRoot: '/var/wt');
      expect(abs.resolveWorktreeRoot('/repos/app'), '/var/wt');
    });

    test('returns defaults when foundry.yaml does not exist', () {
      final tempDir = Directory.systemTemp.createTempSync('foundry-cfg-empty-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final loaded = FoundryConfig.load(tempDir.path);
      expect(loaded.repo, isNull);
      expect(loaded.maxPlanLoops, const FoundryConfig().maxPlanLoops);
    });

    test('validateVerify flags empty and known placeholder commands', () {
      expect(const FoundryConfig().validateVerify(), isNotNull);
      expect(
        const FoundryConfig(verify: ['   ']).validateVerify(),
        isNotNull,
      );
      expect(
        const FoundryConfig(verify: [FoundryConfig.defaultVerifyPlaceholder])
            .validateVerify(),
        contains('placeholder'),
      );
      expect(
        const FoundryConfig(
          verify: ['echo "Configure verify commands in foundry.yaml"'],
        ).validateVerify(),
        contains('placeholder'),
      );
      expect(
        const FoundryConfig(verify: ['./scripts/verify.sh']).validateVerify(),
        isNull,
      );
    });

    test('foundry.yaml.example loads with a real verify command', () {
      final loaded = FoundryConfig.load(
        Directory.current.path,
        configPath: 'foundry.yaml.example',
      );

      expect(loaded.verify, isNotEmpty);
      expect(loaded.verify, contains('./tool/verify.sh'));
      expect(
        loaded.verify,
        isNot(contains('echo "Configure verify commands in foundry.yaml"')),
      );
      expect(
        loaded.verify,
        isNot(contains('echo "Add your verify commands here"')),
      );
      expect(loaded.validateVerify(), isNull);
    });

    test('foundry.yaml.example wires verify to tool/verify.sh', () {
      var dir = Directory.current;
      File? example;
      while (true) {
        final candidate = File('${dir.path}/foundry.yaml.example');
        if (candidate.existsSync()) {
          example = candidate;
          break;
        }
        final parent = dir.parent;
        if (parent.path == dir.path) break;
        dir = parent;
      }
      expect(
        example,
        isNotNull,
        reason: 'foundry.yaml.example not found walking up from '
            '${Directory.current.path}',
      );

      final loaded = FoundryConfig.load(dir.path, configPath: example!.path);
      expect(loaded.verify, isNotEmpty);
      expect(
        loaded.verify.any((command) => command.contains('tool/verify.sh')),
        isTrue,
      );
      expect(loaded.validateVerify(), isNull);
    });

    test('loads inline and file-based prompts relative to config dir', () {
      final tempDir = Directory.systemTemp.createTempSync('foundry-prompts-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final configDir = Directory('${tempDir.path}/cfg')..createSync();
      final promptsDir = Directory('${configDir.path}/prompts')..createSync();
      File('${promptsDir.path}/planner.md')
          .writeAsStringSync('Custom planner prompt\n');
      final configFile = File('${configDir.path}/foundry.yaml')
        ..writeAsStringSync('''
prompts:
  builder: "Custom inline builder prompt"
  planner:
    file: prompts/planner.md
  chat: |
    Custom chat prompt
''');

      final loaded = FoundryConfig.load(
        tempDir.path,
        configPath: configFile.path,
      );
      expect(loaded.promptFor('builder'), 'Custom inline builder prompt');
      expect(loaded.promptFor('planner'), 'Custom planner prompt\n');
      expect(loaded.promptFor('chat'), 'Custom chat prompt\n');
      expect(loaded.promptFor('triage'), isNull);
    });

    test('fails fast on invalid prompts config', () {
      final tempDir = Directory.systemTemp.createTempSync('foundry-prompts-err-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      void expectLoadError(String yaml, String expectedMessage) {
        File('${tempDir.path}/foundry.yaml').writeAsStringSync(yaml);
        expect(
          () => FoundryConfig.load(tempDir.path),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains(expectedMessage),
            ),
          ),
        );
      }

      expectLoadError('prompts: "not a map"\n', 'Expected YAML map');
      expectLoadError('prompts:\n  bogus_role: "hi"\n', 'Unknown agent role');
      expectLoadError('prompts:\n  builder: "   "\n', 'cannot be empty');
      expectLoadError('prompts:\n  builder: 123\n', 'Invalid prompt entry');
      expectLoadError(
        'prompts:\n  builder:\n    file: missing.md\n',
        'does not exist',
      );
      expectLoadError(
        'prompts:\n  builder:\n    file: foo.md\n    extra: true\n',
        'must contain only',
      );

      File('${tempDir.path}/empty.md').writeAsStringSync('  \n\t ');
      expectLoadError(
        'prompts:\n  builder:\n    file: empty.md\n',
        'is empty',
      );
    });
  });

  group('RunStore CRUD', () {
    test('saves, loads, lists newest-first, and deletes runs', () {
      final tempDir = Directory.systemTemp.createTempSync('foundry-store-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final store = RunStore(tempDir.path);
      expect(store.listAll(), isEmpty);
      expect(store.load('missing'), isNull);

      final older = FactoryRun(
        runId: 'run-1',
        repo: 'acme/widget',
        issueNumber: 1,
        issueTitle: 'First',
        branch: 'foundry/1',
        baseBranch: 'main',
        worktreePath: '/tmp/wt1',
        startedAt: DateTime(2026, 1, 1, 10),
      );
      final newer = FactoryRun(
        runId: 'run-2',
        repo: 'acme/widget',
        issueNumber: 2,
        issueTitle: 'Second',
        branch: 'foundry/2',
        baseBranch: 'main',
        worktreePath: '/tmp/wt2',
        startedAt: DateTime(2026, 1, 1, 11),
      );

      store.save(older);
      store.save(newer);

      expect(store.load('run-1')?.issueTitle, 'First');
      expect(store.listAll().map((r) => r.runId).toList(), ['run-2', 'run-1']);
      expect(store.delete('run-1'), isTrue);
      expect(store.delete('run-1'), isFalse);
      expect(store.listAll().map((r) => r.runId).toList(), ['run-2']);
    });
  });

  group('WorktreeManager', () {
    test('creates, tracks changes, commits, removes worktree and deletes branch',
        () async {
      final tempDir = Directory.systemTemp.createTempSync('foundry-wt-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final repoDir = '${tempDir.path}/repo';
      final wtRoot = '${tempDir.path}/worktrees';
      Directory(repoDir).createSync();

      Future<void> git(List<String> args) async {
        final res = await Process.run('git', args, workingDirectory: repoDir);
        if (res.exitCode != 0) {
          fail('git ${args.join(' ')} failed: ${res.stderr}');
        }
      }

      await git(['init', '-b', 'main']);
      await git(['config', 'user.email', 'test@example.com']);
      await git(['config', 'user.name', 'Test User']);
      File('$repoDir/README.md').writeAsStringSync('init\n');
      await git(['add', 'README.md']);
      await git(['commit', '-m', 'init']);

      final manager = WorktreeManager(repoPath: repoDir, worktreeRoot: wtRoot);
      expect(await manager.currentBranch(), 'main');

      final wt = await manager.create(runId: 'issue-1');
      expect(Directory(wt.worktreePath).existsSync(), isTrue);
      expect(wt.branch, 'foundry/issue-1');
      expect(wt.baseBranch, 'main');

      File('${wt.worktreePath}/README.md').writeAsStringSync('updated\n');
      expect(await manager.changedFiles(wt.worktreePath), ['README.md']);
      expect(await manager.diff(wt.worktreePath), contains('updated'));

      File('${wt.worktreePath}/lib/new_file.dart')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('int answer() => 42;\n');
      final diffWithNewFile =
          await manager.diff(wt.worktreePath, baseRef: wt.baseBranch);
      expect(diffWithNewFile, contains('updated'));
      expect(diffWithNewFile, contains('lib/new_file.dart'));
      expect(diffWithNewFile, contains('int answer() => 42;'));

      expect(await manager.commitAll(wt.worktreePath, 'update readme'), isTrue);
      expect(await manager.changedFiles(wt.worktreePath), isEmpty);

      await manager.remove(wt.worktreePath);
      expect(Directory(wt.worktreePath).existsSync(), isFalse);
      await manager.deleteBranch(wt.branch);
    });
  });
}
