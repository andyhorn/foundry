import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/issue.dart';

/// A cached AI-generated summary for a single [GitHubIssue].
class CachedIssueSummary {
  const CachedIssueSummary({
    required this.fingerprint,
    required this.summary,
    required this.updatedAt,
  });

  final String fingerprint;
  final String summary;
  final DateTime updatedAt;

  factory CachedIssueSummary.fromJson(Map<String, Object?> json) =>
      CachedIssueSummary(
        fingerprint: (json['fingerprint'] ?? '').toString(),
        summary: (json['summary'] ?? '').toString(),
        updatedAt: DateTime.tryParse((json['updatedAt'] ?? '').toString()) ??
            DateTime.fromMillisecondsSinceEpoch(0),
      );

  Map<String, Object?> toJson() => {
        'fingerprint': fingerprint,
        'summary': summary,
        'updatedAt': updatedAt.toIso8601String(),
      };
}

/// Persists AI-generated issue summaries under `<repo>/.foundry/issue_summaries.json`.
class IssueSummaryCache {
  IssueSummaryCache(this.repoPath);

  final String repoPath;

  File get cacheFile =>
      File(p.join(repoPath, '.foundry', 'issue_summaries.json'));

  /// Computes a deterministic cache fingerprint from an issue's mutable fields.
  static String fingerprintFor(GitHubIssue issue) {
    final source = '${issue.title}\n${issue.body}\n'
        '${issue.updatedAt?.toIso8601String() ?? ''}';
    // FNV-1a 64-bit style deterministic hash (no external crypto dep needed).
    var hash = 0xcbf29ce484222325;
    for (final unit in utf8.encode(source)) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return '${source.length}:${hash.toRadixString(16)}';
  }

  /// Loads cached summaries keyed by issue number.
  Map<int, CachedIssueSummary> loadAll() {
    if (!cacheFile.existsSync()) return const {};
    try {
      final decoded = jsonDecode(cacheFile.readAsStringSync());
      if (decoded is! Map) return const {};
      final out = <int, CachedIssueSummary>{};
      for (final entry in decoded.entries) {
        final issueNumber = int.tryParse(entry.key.toString());
        final value = entry.value;
        if (issueNumber != null && value is Map) {
          out[issueNumber] = CachedIssueSummary.fromJson(
            value.cast<String, Object?>(),
          );
        }
      }
      return out;
    } catch (_) {
      return const {};
    }
  }

  /// Atomically writes [entries] to disk.
  void saveAll(Map<int, CachedIssueSummary> entries) {
    cacheFile.parent.createSync(recursive: true);
    final payload = <String, Object?>{
      for (final e in entries.entries) e.key.toString(): e.value.toJson(),
    };
    final tmp = File('${cacheFile.path}.tmp');
    tmp.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(payload),
    );
    tmp.renameSync(cacheFile.path);
  }
}
