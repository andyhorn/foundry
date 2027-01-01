import '../models/issue.dart';

/// Thrown when an issue's `Blocked by:` declarations violate linear stack rules.
class StackDependencyException implements Exception {
  const StackDependencyException(this.message);
  final String message;

  @override
  String toString() => 'StackDependencyException: $message';
}

final RegExp _blockedByLine = RegExp(
  r'^\s*blocked\s+by\s*:\s*(.+)$',
  caseSensitive: false,
  multiLine: true,
);

final RegExp _issueRef = RegExp(r'#?(\d+)');

/// Parses all issue numbers referenced by `Blocked by:` lines in [body].
List<int> parseBlockedByIssues(String body) {
  final refs = <int>[];
  for (final match in _blockedByLine.allMatches(body)) {
    final rest = match.group(1) ?? '';
    for (final numMatch in _issueRef.allMatches(rest)) {
      final n = int.tryParse(numMatch.group(1)!);
      if (n != null && n > 0 && !refs.contains(n)) {
        refs.add(n);
      }
    }
  }
  return refs;
}

/// Parses a single linear parent issue number from [body], or `null` if none.
///
/// Throws [StackDependencyException] if multiple blockers are declared.
int? parseSingleBlockedBy(String body, {int? issueNumber}) {
  final refs = parseBlockedByIssues(body);
  if (refs.isEmpty) return null;
  if (refs.length > 1) {
    final label = issueNumber != null ? 'Issue #$issueNumber' : 'Issue';
    final list = refs.map((n) => '#$n').join(', ');
    throw StackDependencyException(
      '$label has multiple blockers ($list). Linear stacks support only one parent per issue in v1.',
    );
  }
  final parent = refs.single;
  if (issueNumber != null && parent == issueNumber) {
    throw StackDependencyException('Issue #$issueNumber cannot block itself.');
  }
  return parent;
}

/// Resolves [targetIssue] and its ancestor `Blocked by: #N` chain into
/// root-first order `[root, ..., targetIssue]`.
///
/// Throws [StackDependencyException] on multiple blockers or cycles.
Future<List<GitHubIssue>> resolveLinearStackChain({
  required GitHubIssue targetIssue,
  required Future<GitHubIssue> Function(int number) fetchIssue,
  bool Function(GitHubIssue issue)? shouldStopAtParent,
}) async {
  final chain = <GitHubIssue>[];
  final seen = <int>{};
  GitHubIssue current = targetIssue;

  while (true) {
    if (!seen.add(current.number)) {
      final cycle = [
        ...chain.map((i) => '#${i.number}'),
        '#${current.number}',
      ].join(' -> ');
      throw StackDependencyException('Dependency cycle detected: $cycle');
    }
    chain.add(current);

    final parentNum = parseSingleBlockedBy(
      current.body,
      issueNumber: current.number,
    );
    if (parentNum == null) break;

    final parent = await fetchIssue(parentNum);
    if (shouldStopAtParent != null && shouldStopAtParent(parent)) {
      if (!seen.add(parent.number)) {
        throw StackDependencyException(
          'Dependency cycle detected involving #${parent.number}',
        );
      }
      chain.add(parent);
      break;
    }
    current = parent;
  }

  return chain.reversed.toList();
}
