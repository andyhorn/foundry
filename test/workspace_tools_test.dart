import 'dart:async';
import 'dart:io';

import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

void main() {
  group('WorkspaceTools.runShellCommand', () {
    test('returns stdout and exit code for normal commands', () async {
      final res = await WorkspaceTools.runShellCommand(
        'echo hello-foundry',
        workingDirectory: Directory.current.path,
        timeout: const Duration(seconds: 5),
      );
      expect(res.timedOut, isFalse);
      expect(res.exitCode, 0);
      expect(res.stdout.trim(), 'hello-foundry');
    });

    test('kills timed out commands and preserves partial output', () async {
      final res = await WorkspaceTools.runShellCommand(
        'echo before-sleep && sleep 10',
        workingDirectory: Directory.current.path,
        timeout: const Duration(milliseconds: 250),
      );
      expect(res.timedOut, isTrue);
      expect(res.exitCode, 124);
      expect(res.stdout, contains('before-sleep'));
    });

    test('kills commands promptly when cancel completes', () async {
      final cancel = Completer<void>();
      final future = WorkspaceTools.runShellCommand(
        'echo started && sleep 10',
        workingDirectory: Directory.current.path,
        timeout: const Duration(seconds: 10),
        cancel: cancel.future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      cancel.complete();

      final res = await future.timeout(const Duration(seconds: 3));
      expect(res.cancelled, isTrue);
      expect(res.timedOut, isFalse);
      expect(res.exitCode, 130);
      expect(res.stdout, contains('started'));
    });
  });

  group('WorkspaceTools.execute', () {
    late Directory tempDir;
    late WorkspaceTools tools;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('foundry-ws-tools-');
      tools = WorkspaceTools(
        worktreePath: tempDir.path,
        guardedPaths: GuardedPaths(const ['foundry.yaml', 'secrets/**']),
      );
    });

    tearDown(() => tempDir.deleteSync(recursive: true));

    test('writes, lists, reads, and edits files inside worktree', () async {
      final writeOut = await tools.execute(
        const ToolCall(
          id: '1',
          name: 'write_file',
          arguments: {'path': 'lib/hello.dart', 'content': 'var a = 1;\n'},
        ),
      );
      expect(writeOut, contains('Wrote lib/hello.dart'));

      final listOut = await tools.execute(
        const ToolCall(id: '2', name: 'list_files', arguments: {}),
      );
      expect(listOut, contains('lib/hello.dart'));

      final editOut = await tools.execute(
        const ToolCall(
          id: '3',
          name: 'edit_file',
          arguments: {
            'path': 'lib/hello.dart',
            'target': 'var a = 1;',
            'replacement': 'final a = 2;',
          },
        ),
      );
      expect(editOut, 'Edited lib/hello.dart');

      final readOut = await tools.execute(
        const ToolCall(
          id: '4',
          name: 'read_file',
          arguments: {'path': 'lib/hello.dart'},
        ),
      );
      expect(readOut, 'final a = 2;\n');
    });

    test('denies writes for read-only roles and guarded paths', () async {
      final roWrite = await tools.execute(
        const ToolCall(
          id: '1',
          name: 'write_file',
          arguments: {'path': 'a.txt', 'content': 'x'},
        ),
        role: AgentRole.issueReviewer,
      );
      expect(roWrite, contains('cannot write files'));

      final roEdit = await tools.execute(
        const ToolCall(
          id: '2',
          name: 'edit_file',
          arguments: {'path': 'a.txt', 'target': 'x', 'replacement': 'y'},
        ),
        role: AgentRole.issueReviewer,
      );
      expect(roEdit, contains('cannot edit files'));

      final guardedWrite = await tools.execute(
        const ToolCall(
          id: '3',
          name: 'write_file',
          arguments: {'path': 'foundry.yaml', 'content': 'bad: true'},
        ),
      );
      expect(guardedWrite, contains('guarded'));
    });

    test('rejects path traversal and missing edit targets', () async {
      final escape = await tools.execute(
        const ToolCall(
          id: '1',
          name: 'read_file',
          arguments: {'path': '../outside.txt'},
        ),
      );
      expect(escape, contains('escapes worktree'));

      File('${tempDir.path}/note.txt').writeAsStringSync('hello');
      final missing = await tools.execute(
        const ToolCall(
          id: '2',
          name: 'edit_file',
          arguments: {
            'path': 'note.txt',
            'target': 'nope',
            'replacement': 'yes',
          },
        ),
      );
      expect(missing, contains('target snippet not found'));
    });

    test('blocks disallowed git commands via GitPolicy', () async {
      final denied = await tools.execute(
        const ToolCall(
          id: '1',
          name: 'run_command',
          arguments: {'command': 'git push origin main'},
        ),
      );
      expect(denied.toLowerCase(), contains('not allowed'));
    });
  });
}
