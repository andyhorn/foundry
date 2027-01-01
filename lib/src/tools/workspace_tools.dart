import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../engine/agent_role.dart';
import '../llm/llm_client.dart';
import 'git_policy.dart';
import 'guarded_paths.dart';

/// Result of running a shell command with process-killing timeout/cancel support.
class ShellCommandResult {
  const ShellCommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    this.timedOut = false,
    this.cancelled = false,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;
  final bool cancelled;
}

/// Sandboxed filesystem and command tools exposed to the Builder agent.
class WorkspaceTools {
  WorkspaceTools({
    required this.worktreePath,
    required this.guardedPaths,
    this.commandTimeout = const Duration(seconds: 180),
    this.cancel,
  });

  final String worktreePath;
  final GuardedPaths guardedPaths;
  final Duration commandTimeout;
  final Future<void>? cancel;

  static const List<ToolDefinition> readOnlyTools = [
    ToolDefinition(
      name: 'list_files',
      description: 'List files inside the worktree (optionally under a subdirectory).',
      parameters: {
        'type': 'object',
        'properties': {
          'dir': {
            'type': 'string',
            'description': 'Relative subdirectory path (defaults to repo root).',
          },
        },
      },
    ),
    ToolDefinition(
      name: 'read_file',
      description: 'Read the text contents of a file inside the worktree.',
      parameters: {
        'type': 'object',
        'properties': {
          'path': {'type': 'string', 'description': 'Relative file path.'},
        },
        'required': ['path'],
      },
    ),
  ];

  static const List<ToolDefinition> builderTools = [
    ...readOnlyTools,
    ToolDefinition(
      name: 'write_file',
      description: 'Write full text content to a file inside the worktree.',
      parameters: {
        'type': 'object',
        'properties': {
          'path': {'type': 'string', 'description': 'Relative file path.'},
          'content': {'type': 'string', 'description': 'Full file contents.'},
        },
        'required': ['path', 'content'],
      },
    ),
    ToolDefinition(
      name: 'edit_file',
      description: 'Replace an exact target snippet in a file inside the worktree.',
      parameters: {
        'type': 'object',
        'properties': {
          'path': {'type': 'string', 'description': 'Relative file path.'},
          'target': {'type': 'string', 'description': 'Exact text to replace.'},
          'replacement': {'type': 'string', 'description': 'Replacement text.'},
        },
        'required': ['path', 'target', 'replacement'],
      },
    ),
    ToolDefinition(
      name: 'run_command',
      description: 'Run a shell command inside the worktree (subject to git policy).',
      parameters: {
        'type': 'object',
        'properties': {
          'command': {'type': 'string', 'description': 'Shell command.'},
        },
        'required': ['command'],
      },
    ),
  ];

  /// Executes a [ToolCall] inside [worktreePath] and returns a text result.
  Future<String> execute(ToolCall call, {AgentRole role = AgentRole.builder}) async {
    try {
      return switch (call.name) {
        'list_files' => _listFiles(call.arguments['dir']?.toString()),
        'read_file' => _readFile(call.arguments['path']?.toString() ?? ''),
        'write_file' => _writeFile(
            call.arguments['path']?.toString() ?? '',
            call.arguments['content']?.toString() ?? '',
            role: role,
          ),
        'edit_file' => _editFile(
            call.arguments['path']?.toString() ?? '',
            call.arguments['target']?.toString() ?? '',
            call.arguments['replacement']?.toString() ?? '',
            role: role,
          ),
        'run_command' => await _runCommand(
            call.arguments['command']?.toString() ?? '',
            role: role,
          ),
        _ => 'Error: unknown tool "${call.name}"',
      };
    } catch (e) {
      return 'Error executing ${call.name}: $e';
    }
  }

  String _resolveSafe(String relPath) {
    final absRoot = p.normalize(p.absolute(worktreePath));
    final absTarget = p.normalize(p.absolute(p.join(absRoot, relPath)));
    if (absTarget != absRoot && !p.isWithin(absRoot, absTarget)) {
      throw ArgumentError('Path escapes worktree: $relPath');
    }
    return absTarget;
  }

  String _relative(String absPath) => p.relative(absPath, from: p.normalize(p.absolute(worktreePath)));

  String _listFiles(String? dir) {
    final target = _resolveSafe(dir ?? '.');
    final root = Directory(target);
    if (!root.existsSync()) return 'Error: directory not found: $dir';
    final entries = <String>[];
    for (final entity in root.listSync(recursive: true, followLinks: false)) {
      final rel = _relative(entity.path);
      if (rel.startsWith('.git/') || rel == '.git' || rel.startsWith('.dart_tool/')) {
        continue;
      }
      if (entity is File) entries.add(rel);
      if (entries.length >= 200) {
        entries.add('... (truncated at 200 files)');
        break;
      }
    }
    entries.sort();
    return entries.isEmpty ? '(no files)' : entries.join('\n');
  }

  String _readFile(String relPath) {
    if (relPath.isEmpty) return 'Error: path is required';
    final file = File(_resolveSafe(relPath));
    if (!file.existsSync()) return 'Error: file not found: $relPath';
    final content = file.readAsStringSync();
    if (content.length > 20000) {
      return '${content.substring(0, 20000)}\n... (truncated)';
    }
    return content;
  }

  ({String? absPath, String? relPath, String? error}) _checkWriteTarget(
    String relPath, {
    required AgentRole role,
    required String action,
  }) {
    if (!role.canWrite) {
      return (
        absPath: null,
        relPath: null,
        error: 'Error: role ${role.key} cannot $action files',
      );
    }
    if (relPath.isEmpty) {
      return (
        absPath: null,
        relPath: null,
        error: 'Error: path is required',
      );
    }
    final abs = _resolveSafe(relPath);
    final rel = _relative(abs);
    if (guardedPaths.isGuarded(rel)) {
      return (
        absPath: null,
        relPath: null,
        error: 'Error: path is guarded and cannot be modified: $rel',
      );
    }
    return (absPath: abs, relPath: rel, error: null);
  }

  String _writeFile(
    String relPath,
    String content, {
    required AgentRole role,
  }) {
    final guard = _checkWriteTarget(relPath, role: role, action: 'write');
    if (guard.error != null) return guard.error!;
    final file = File(guard.absPath!);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
    return 'Wrote ${guard.relPath} (${content.length} bytes)';
  }

  String _editFile(
    String relPath,
    String target,
    String replacement, {
    required AgentRole role,
  }) {
    if (!role.canWrite) return 'Error: role ${role.key} cannot edit files';
    if (relPath.isEmpty || target.isEmpty) {
      return 'Error: path and target are required';
    }
    final guard = _checkWriteTarget(relPath, role: role, action: 'edit');
    if (guard.error != null) return guard.error!;
    final abs = guard.absPath!;
    final rel = guard.relPath!;
    final file = File(abs);
    if (!file.existsSync()) return 'Error: file not found: $rel';
    final content = file.readAsStringSync();
    if (!content.contains(target)) {
      return 'Error: target snippet not found in $rel';
    }
    file.writeAsStringSync(content.replaceFirst(target, replacement));
    return 'Edited $rel';
  }

  /// Runs [command] in [workingDirectory], killing the process if [timeout]
  /// elapses or [cancel] completes.
  static Future<ShellCommandResult> runShellCommand(
    String command, {
    required String workingDirectory,
    Duration timeout = const Duration(seconds: 180),
    Future<void>? cancel,
  }) async {
    final process = await Process.start(
      'sh',
      ['-c', command],
      workingDirectory: workingDirectory,
    );
    final stdoutBuf = StringBuffer();
    final stderrBuf = StringBuffer();
    final stdoutSub = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(stdoutBuf.write);
    final stderrSub = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(stderrBuf.write);

    var timedOut = false;
    var cancelled = false;
    final exitCompleter = Completer<int>();
    unawaited(
      process.exitCode.then((code) {
        if (!exitCompleter.isCompleted) exitCompleter.complete(code);
      }),
    );

    if (cancel != null) {
      unawaited(
        cancel.then((_) {
          if (!exitCompleter.isCompleted) {
            cancelled = true;
            process.kill();
            exitCompleter.complete(130);
          }
        }),
      );
    }

    int exitCode;
    try {
      exitCode = await exitCompleter.future.timeout(timeout);
      if (cancelled) {
        await process.exitCode.timeout(
          const Duration(seconds: 2),
          onTimeout: () {
            process.kill(ProcessSignal.sigkill);
            return 130;
          },
        );
      }
    } on TimeoutException {
      timedOut = true;
      exitCode = 124;
      process.kill();
      await process.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return 124;
        },
      );
    } finally {
      await stdoutSub.cancel();
      await stderrSub.cancel();
    }

    return ShellCommandResult(
      exitCode: exitCode,
      stdout: stdoutBuf.toString(),
      stderr: stderrBuf.toString(),
      timedOut: timedOut,
      cancelled: cancelled,
    );
  }

  Future<String> _runCommand(String command, {required AgentRole role}) async {
    final denial = GitPolicy.checkCommand(command, role);
    if (denial != null) return 'Denied by git policy: $denial';

    final result = await runShellCommand(
      command,
      workingDirectory: worktreePath,
      timeout: commandTimeout,
      cancel: cancel,
    );

    final out = StringBuffer();
    if (result.cancelled) {
      out.writeln('exit: ${result.exitCode} (cancelled by user: $command)');
    } else if (result.timedOut) {
      out.writeln(
        'exit: ${result.exitCode} (timed out after ${commandTimeout.inSeconds}s: $command)',
      );
    } else {
      out.writeln('exit: ${result.exitCode}');
    }
    if (result.stdout.isNotEmpty) out.writeln(result.stdout);
    if (result.stderr.isNotEmpty) out.writeln('stderr:\n${result.stderr}');
    final text = out.toString();
    return text.length > 10000 ? '${text.substring(0, 10000)}\n... (truncated)' : text;
  }
}
