import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/factory_state.dart';

/// Persists [FactoryRun] snapshots under `<repo>/.foundry/runs/`.
class RunStore {
  RunStore(this.repoPath);

  final String repoPath;

  Directory get runsDir => Directory(p.join(repoPath, '.foundry', 'runs'));

  File _runFile(String runId) => File(p.join(runsDir.path, '$runId.json'));

  /// Saves a snapshot of [run] atomically.
  void save(FactoryRun run) {
    runsDir.createSync(recursive: true);
    final file = _runFile(run.runId);
    final tmp = File('${file.path}.tmp');
    tmp.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(run.toJson()),
    );
    tmp.renameSync(file.path);
  }

  /// Loads a single run by [runId], or returns null if not found.
  FactoryRun? load(String runId) {
    final file = _runFile(runId);
    if (!file.existsSync()) return null;
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map) return null;
    return FactoryRun.fromJson(decoded.cast<String, Object?>());
  }

  /// Deletes the persisted snapshot for [runId]. Returns `true` if removed.
  bool delete(String runId) {
    final file = _runFile(runId);
    if (!file.existsSync()) return false;
    file.deleteSync();
    return true;
  }

  /// Lists all persisted runs, newest first.
  List<FactoryRun> listAll() {
    if (!runsDir.existsSync()) return const [];
    final runs = <FactoryRun>[];
    for (final entity in runsDir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final decoded = jsonDecode(entity.readAsStringSync());
        if (decoded is Map) {
          runs.add(FactoryRun.fromJson(decoded.cast<String, Object?>()));
        }
      } catch (_) {
        // Ignore corrupt/partial run files.
      }
    }
    runs.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return runs;
  }

  /// Waits for the next atomic `.json` run snapshot change in [runsDir].
  ///
  /// Returns `true` when a change event is observed, or `false` if watching is
  /// unavailable, [cancel] completes first, or the stream closes without an event.
  Future<bool> waitForChange({Future<void>? cancel}) async {
    StreamSubscription<FileSystemEvent>? sub;
    final completer = Completer<bool>();

    Future<void> finish(bool value) async {
      if (!completer.isCompleted) {
        completer.complete(value);
      }
      await sub?.cancel();
      sub = null;
    }

    try {
      Stream<FileSystemEvent>? stream;
      bool Function(FileSystemEvent)? matches;

      if (runsDir.existsSync()) {
        stream = runsDir.watch();
        matches = (event) => event.path.endsWith('.json');
      } else if (runsDir.parent.existsSync()) {
        stream = runsDir.parent.watch(recursive: true);
        matches = (event) =>
            event.path.endsWith('.json') &&
            p.dirname(event.path) == runsDir.path;
      }

      if (stream == null || matches == null) return false;

      sub = stream.listen(
        (event) {
          if (matches!(event)) {
            unawaited(finish(true));
          }
        },
        onError: (_) => unawaited(finish(false)),
        onDone: () => unawaited(finish(false)),
        cancelOnError: true,
      );

      if (cancel != null) {
        unawaited(cancel.then((_) => finish(false)));
      }

      return await completer.future;
    } catch (_) {
      await sub?.cancel();
      return false;
    }
  }
}
