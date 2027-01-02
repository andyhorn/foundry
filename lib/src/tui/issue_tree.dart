import '../models/issue.dart';

/// A single row in the projected parent/child Issues tree.
class IssueTreeNode {
  const IssueTreeNode({
    required this.issue,
    required this.depth,
    this.parentNumber,
    this.isLastChild = false,
    this.ancestorContinues = const [],
    this.childCount = 0,
  });

  final GitHubIssue issue;
  final int depth;
  final int? parentNumber;
  final bool isLastChild;

  /// For each ancestor level (`0..depth-2`), whether that ancestor still has
  /// following siblings so a vertical `│` guide should be drawn.
  final List<bool> ancestorContinues;

  /// Number of direct children of [issue] present in the current list.
  final int childCount;

  /// Tree-drawing prefix for nested rows (empty for root issues).
  String get treePrefix {
    if (depth == 0) return '';
    final buf = StringBuffer();
    for (final continues in ancestorContinues) {
      buf.write(continues ? '│  ' : '   ');
    }
    buf.write(isLastChild ? '└─ ' : '├─ ');
    return buf.toString();
  }
}

/// Detects parent/child issue relationships and projects a flat issue list
/// into a depth-first tree order for display and navigation.
abstract final class IssueTree {
  /// Child-body declarations pointing to a parent issue number.
  ///
  /// Deliberately excludes `Blocked by: #N` since that denotes a sibling
  /// dependency rather than a parent/child hierarchy.
  static final RegExp _childToParentPattern = RegExp(
    r'^\s*(?:[-*]\s+)?(?:\*\*)?(?:parent(?:\s+(?:tracking\s+)?issue)?|tracking\s+issue|part\s+of|sub-?issue\s+of|child\s+of|belongs\s+to)(?:\*\*)?\s*:?\s*#(\d+)\b',
    caseSensitive: false,
  );

  /// Markdown task-list line referencing an issue number, e.g. `- [ ] #12`.
  static final RegExp _taskListRefPattern = RegExp(
    r'^\s*[-*]\s+\[[ xX]\]\s+.*?#(\d+)\b',
  );

  /// Bullet list item referencing an issue number inside a children section.
  static final RegExp _bulletRefPattern = RegExp(
    r'^\s*(?:[-*]|\d+\.)\s+.*?#(\d+)\b',
  );

  /// Heading introducing child/sub-issue references.
  static final RegExp _childSectionHeading = RegExp(
    r'^#{1,6}\s+(?:sub-?issues?|child(?:\s+issues?)?|children|tasks?|slices?|tickets?)\b',
    caseSensitive: false,
  );

  /// Heading introducing non-hierarchy links that must be skipped.
  static final RegExp _nonChildSectionHeading = RegExp(
    r'^#{1,6}\s+(?:blocked\s+by|blocking|dependencies|depends\s+on|related(?:\s+issues?)?|references?|see\s+also)\b',
    caseSensitive: false,
  );

  static final RegExp _anyHeading = RegExp(r'^#{1,6}\s+');

  /// Infers a map of `childIssueNumber -> parentIssueNumber` for issues in
  /// [issues].
  ///
  /// Priority order:
  /// 1. Explicit [GitHubIssue.parentNumber] (e.g. from GitHub Sub-issues API).
  /// 2. Explicit child→parent marker in the child issue body
  ///    (`Parent: #N`, `Part of #N`, `Sub-issue of #N`, etc.).
  /// 3. Parent→child references in a parent issue body (task list `- [ ] #N`
  ///    outside dependency sections, or list items under a `Sub-issues` /
  ///    `Children` / `Tasks` / `Slices` / `Tickets` heading).
  ///
  /// Only links where both endpoints are present in [issues] are kept, and
  /// cycles are broken so every issue remains reachable from a root.
  static Map<int, int> detectParentLinks(List<GitHubIssue> issues) {
    final available = {for (final issue in issues) issue.number};
    final parentOf = <int, int>{};

    void tryLink(int child, int parent) {
      if (child == parent) return;
      if (!available.contains(child) || !available.contains(parent)) return;
      if (parentOf.containsKey(child)) return;
      if (_wouldCreateCycle(parentOf, child: child, parent: parent)) return;
      parentOf[child] = parent;
    }

    // 1. Native/explicit parentNumber on the issue model.
    for (final issue in issues) {
      final parent = issue.parentNumber;
      if (parent != null) {
        tryLink(issue.number, parent);
      }
    }

    // 2. Child body declares its parent.
    for (final issue in issues) {
      final parent = _parseDeclaredParent(issue.body);
      if (parent != null) {
        tryLink(issue.number, parent);
      }
    }

    // 3. Parent body lists child issue numbers.
    for (final issue in issues) {
      for (final child in _parseListedChildren(issue.body)) {
        tryLink(child, issue.number);
      }
    }

    return parentOf;
  }

  /// Projects [issues] into a flattened pre-order list of [IssueTreeNode]s,
  /// preserving original order among roots and among siblings under the same
  /// parent. Every issue in [issues] appears exactly once.
  static List<IssueTreeNode> build(List<GitHubIssue> issues) {
    if (issues.isEmpty) return const [];
    final parentOf = detectParentLinks(issues);
    final childrenByParent = <int, List<GitHubIssue>>{};
    final roots = <GitHubIssue>[];

    for (final issue in issues) {
      final parent = parentOf[issue.number];
      if (parent == null) {
        roots.add(issue);
      } else {
        (childrenByParent[parent] ??= []).add(issue);
      }
    }

    final result = <IssueTreeNode>[];

    void visit(
      GitHubIssue issue, {
      required int depth,
      required int? parentNumber,
      required bool isLastChild,
      required List<bool> ancestorContinues,
    }) {
      final children = childrenByParent[issue.number] ?? const <GitHubIssue>[];
      result.add(
        IssueTreeNode(
          issue: issue,
          depth: depth,
          parentNumber: parentNumber,
          isLastChild: isLastChild,
          ancestorContinues: ancestorContinues,
          childCount: children.length,
        ),
      );

      final nextAncestorContinues = depth == 0
          ? const <bool>[]
          : [...ancestorContinues, !isLastChild];
      for (var i = 0; i < children.length; i++) {
        visit(
          children[i],
          depth: depth + 1,
          parentNumber: issue.number,
          isLastChild: i == children.length - 1,
          ancestorContinues: nextAncestorContinues,
        );
      }
    }

    for (final root in roots) {
      visit(
        root,
        depth: 0,
        parentNumber: null,
        isLastChild: false,
        ancestorContinues: const [],
      );
    }

    return result;
  }

  static bool _wouldCreateCycle(
    Map<int, int> parentOf, {
    required int child,
    required int parent,
  }) {
    final seen = <int>{child};
    int? cursor = parent;
    while (cursor != null) {
      if (!seen.add(cursor)) return true;
      cursor = parentOf[cursor];
    }
    return false;
  }

  static int? _parseDeclaredParent(String body) {
    if (body.isEmpty) return null;
    for (final line in body.split('\n')) {
      final match = _childToParentPattern.firstMatch(line);
      if (match != null) {
        return int.tryParse(match.group(1)!);
      }
    }
    return null;
  }

  static List<int> _parseListedChildren(String body) {
    if (body.isEmpty) return const [];
    final children = <int>[];
    var inChildSection = false;
    var inNonChildSection = false;

    for (final rawLine in body.split('\n')) {
      final line = rawLine.trimRight();
      if (_anyHeading.hasMatch(line)) {
        inChildSection = _childSectionHeading.hasMatch(line);
        inNonChildSection = _nonChildSectionHeading.hasMatch(line);
        continue;
      }
      if (inNonChildSection) continue;

      final taskMatch = _taskListRefPattern.firstMatch(line);
      if (taskMatch != null) {
        final num = int.tryParse(taskMatch.group(1)!);
        if (num != null) children.add(num);
        continue;
      }

      if (inChildSection) {
        final bulletMatch = _bulletRefPattern.firstMatch(line);
        if (bulletMatch != null) {
          final num = int.tryParse(bulletMatch.group(1)!);
          if (num != null) children.add(num);
        }
      }
    }
    return children;
  }
}
