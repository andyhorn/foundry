import 'package:path/path.dart' as p;

/// Checks whether modified paths touch any guarded path patterns.
class GuardedPaths {
  GuardedPaths(List<String> patterns)
      : _patterns = {
          '.git',
          '.foundry',
          ...patterns.map(_normalize),
        }.toList();

  final List<String> _patterns;

  /// Returns all entries in [changedFiles] that match a guarded path.
  List<String> findHits(Iterable<String> changedFiles) {
    final hits = <String>[];
    for (final raw in changedFiles) {
      final file = _normalize(raw);
      if (isGuarded(file)) {
        hits.add(file);
      }
    }
    return hits;
  }

  /// True when [relativePath] matches any guarded path (exact or directory prefix).
  bool isGuarded(String relativePath) {
    final normalized = _normalize(relativePath);
    for (final pattern in _patterns) {
      if (pattern.isEmpty) continue;
      if (normalized == pattern || normalized.startsWith('$pattern/')) {
        return true;
      }
    }
    return false;
  }

  static String _normalize(String path) {
    var s = p.posix.normalize(path.replaceAll('\\', '/'));
    if (s.startsWith('./')) s = s.substring(2);
    if (s.endsWith('/')) s = s.substring(0, s.length - 1);
    return s;
  }
}
