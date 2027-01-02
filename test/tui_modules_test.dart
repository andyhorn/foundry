import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

void main() {
  group('LineEditor', () {
    test('handles backspace, space, printable text, and ignores modifiers', () {
      expect(
        LineEditor.applyKey('hi', key: 'a', text: 'a'),
        'hia',
      );
      expect(
        LineEditor.applyKey('hi', key: 'space', text: ' '),
        'hi ',
      );
      expect(
        LineEditor.applyKey('hi', key: 'backspace', text: ''),
        'h',
      );
      expect(
        LineEditor.applyKey('', key: 'backspace', text: ''),
        '',
      );
      expect(
        LineEditor.applyKey('hi', key: 'ctrl+c', text: 'c'),
        isNull,
      );
      expect(
        LineEditor.applyKey('hi', key: 'enter', text: ''),
        isNull,
      );
    });

    test('modifier+backspace aliases delete a word, case-insensitively', () {
      for (final key in [
        'ctrl+backspace',
        'super+backspace',
        'meta+backspace',
        'cmd+backspace',
        'CTRL+Backspace',
        'Super+BACKSPACE',
        'META+backspace',
        'Cmd+Backspace',
      ]) {
        expect(
          LineEditor.applyKey('hello world', key: key, text: ''),
          'hello ',
          reason: key,
        );
      }
      // A non-empty text argument must not turn the key into insertion.
      expect(
        LineEditor.applyKey('hello world', key: 'ctrl+backspace', text: 'x'),
        'hello ',
      );
      expect(
        LineEditor.applyKey('hello world', key: 'cmd+backspace', text: 'x'),
        'hello ',
      );
    });

    test('word deletion removes trailing spaces then the preceding word', () {
      expect(
        LineEditor.applyKey('hello world', key: 'ctrl+backspace', text: ''),
        'hello ',
      );
      expect(
        LineEditor.applyKey('hello world   ', key: 'ctrl+backspace', text: ''),
        'hello ',
      );
      expect(
        LineEditor.applyKey('hello  world', key: 'ctrl+backspace', text: ''),
        'hello  ',
      );
      expect(
        LineEditor.applyKey('hello', key: 'ctrl+backspace', text: ''),
        '',
      );
      expect(
        LineEditor.applyKey('   ', key: 'ctrl+backspace', text: ''),
        '',
      );
      expect(
        LineEditor.applyKey('', key: 'ctrl+backspace', text: ''),
        '',
      );
      expect(
        LineEditor.applyKey('', key: 'cmd+backspace', text: ''),
        '',
      );
      expect(
        LineEditor.applyKey('one two three', key: 'super+backspace', text: ''),
        'one two ',
      );
    });

    test('ctrl+w deletes a word and ctrl+u clears the whole buffer', () {
      expect(
        LineEditor.applyKey('hello world', key: 'ctrl+w', text: 'w'),
        'hello ',
      );
      expect(
        LineEditor.applyKey('hello world   ', key: 'ctrl+w', text: 'w'),
        'hello ',
      );
      expect(
        LineEditor.applyKey('hello', key: 'ctrl+w', text: 'w'),
        '',
      );
      expect(
        LineEditor.applyKey('', key: 'ctrl+w', text: 'w'),
        '',
      );
      expect(
        LineEditor.applyKey('hello world', key: 'ctrl+u', text: 'u'),
        '',
      );
      expect(
        LineEditor.applyKey('', key: 'ctrl+u', text: 'u'),
        '',
      );
      expect(
        LineEditor.applyKey('hello world', key: 'CTRL+U', text: 'u'),
        '',
      );
    });

    test('regression: modifier printable keys and enter still return null', () {
      expect(
        LineEditor.applyKey('hi', key: 'ctrl+c', text: 'c'),
        isNull,
      );
      expect(
        LineEditor.applyKey('hi', key: 'alt+x', text: 'x'),
        isNull,
      );
      expect(
        LineEditor.applyKey('hi', key: 'super+x', text: 'x'),
        isNull,
      );
      expect(
        LineEditor.applyKey('hi', key: 'meta+x', text: 'x'),
        isNull,
      );
      expect(
        LineEditor.applyKey('hi', key: 'cmd+x', text: 'x'),
        isNull,
      );
      expect(
        LineEditor.applyKey('hi', key: 'enter', text: ''),
        isNull,
      );
      // Shift-modified printable text still appends (shift+ behavior untouched).
      expect(
        LineEditor.applyKey('hi', key: 'shift+a', text: 'A'),
        'hiA',
      );
    });

    test('backspace and word deletion do not split surrogate pairs', () {
      expect(
        LineEditor.applyKey('hi😀', key: 'backspace', text: ''),
        'hi',
      );
      expect(
        LineEditor.applyKey('hi 😀', key: 'ctrl+backspace', text: ''),
        'hi ',
      );
      expect(
        LineEditor.applyKey('😀😀', key: 'ctrl+backspace', text: ''),
        '',
      );
    });
  });

  group('WorkstreamBoard', () {
    FactoryRun makeRun(
      String id,
      int issue,
      RunOutcome outcome,
      DateTime startedAt,
    ) =>
        FactoryRun(
          runId: id,
          repo: 'example/demo',
          issueNumber: issue,
          issueTitle: 'Issue $issue',
          branch: 'foundry/$issue',
          baseBranch: 'main',
          worktreePath: '/tmp/$id',
          startedAt: startedAt,
          outcome: outcome,
        );

    test('deduplicates by issue, hides approved, and sorts by outcome rank', () {
      final runs = [
        makeRun('old-1', 1, RunOutcome.failed, DateTime(2026, 1, 1)),
        makeRun('new-1', 1, RunOutcome.awaitingApproval, DateTime(2026, 1, 2)),
        makeRun('done-2', 2, RunOutcome.approved, DateTime(2026, 1, 3)),
        makeRun('run-3', 3, RunOutcome.running, DateTime(2026, 1, 1)),
      ];

      final projected = WorkstreamBoard.project(historyRuns: runs);
      expect(projected.map((r) => r.runId).toList(), ['run-3', 'new-1']);

      expect(
        WorkstreamBoard.forIssue(1, historyRuns: runs)?.runId,
        'new-1',
      );
      expect(WorkstreamBoard.forIssue(2, historyRuns: runs), isNull);
      expect(WorkstreamBoard.forIssue(99, historyRuns: runs), isNull);
    });

    test('keeps approved runs until all PRs are closed or merged', () {
      final approvedOpenPr = FactoryRun(
        runId: 'approved-open',
        repo: 'example/demo',
        issueNumber: 10,
        issueTitle: 'Open PR',
        branch: 'foundry/10',
        baseBranch: 'main',
        worktreePath: '/tmp/10',
        startedAt: DateTime(2026, 1, 1),
        outcome: RunOutcome.approved,
        prs: const [
          PrRecord(
            number: 101,
            title: 'PR 101',
            url: 'https://github.com/example/demo/pull/101',
            headBranch: 'foundry/10',
            baseBranch: 'main',
          ),
        ],
      );
      final approvedClosedPr = FactoryRun(
        runId: 'approved-closed',
        repo: 'example/demo',
        issueNumber: 11,
        issueTitle: 'Closed PR',
        branch: 'foundry/11',
        baseBranch: 'main',
        worktreePath: '/tmp/11',
        startedAt: DateTime(2026, 1, 2),
        outcome: RunOutcome.approved,
        prs: const [
          PrRecord(
            number: 102,
            title: 'PR 102',
            url: 'https://github.com/example/demo/pull/102',
            headBranch: 'foundry/11',
            baseBranch: 'main',
          ),
        ],
      );
      final runs = [approvedOpenPr, approvedClosedPr];

      expect(
        WorkstreamBoard.project(
          historyRuns: runs,
          prStates: const {101: 'OPEN', 102: 'CLOSED'},
        ).map((r) => r.runId).toList(),
        ['approved-open'],
      );
      expect(
        WorkstreamBoard.project(
          historyRuns: runs,
          prStates: const {101: 'MERGED', 102: 'CLOSED'},
        ),
        isEmpty,
      );
    });

    test('latestRunForIssue includes approved runs and lets activeRun win ties', () {
      final oldFailed = makeRun('old-1', 1, RunOutcome.failed, DateTime(2026, 1, 1));
      final approvedNoPr = makeRun('done-1', 1, RunOutcome.approved, DateTime(2026, 1, 2));
      final activeSameTime = makeRun('live-1', 1, RunOutcome.running, DateTime(2026, 1, 2));
      final pending = makeRun('pending', 2, RunOutcome.queued, DateTime(2026, 1, 1));
      final newerHistory = makeRun('old-2', 2, RunOutcome.failed, DateTime(2026, 1, 5));

      expect(
        WorkstreamBoard.latestRunForIssue(1, historyRuns: [oldFailed, approvedNoPr])?.runId,
        'done-1',
      );
      expect(
        WorkstreamBoard.forIssue(1, historyRuns: [oldFailed, approvedNoPr]),
        isNull,
      );
      expect(
        WorkstreamBoard.latestRunForIssue(
          1,
          historyRuns: [oldFailed, approvedNoPr],
          activeRun: activeSameTime,
        )?.runId,
        'live-1',
      );
      expect(
        WorkstreamBoard.latestRunForIssue(
          2,
          historyRuns: [newerHistory],
          activeRun: pending,
        )?.runId,
        'pending',
      );
      expect(
        WorkstreamBoard.latestRunForIssue(99, historyRuns: [oldFailed, approvedNoPr]),
        isNull,
      );
    });
  });

  group('SettingsLayout', () {
    test('maps indices to semantic rows, roles, and fetched models', () {
      const layout = SettingsLayout(availableModels: ['model-a', 'model-b']);

      expect(layout.rowKind(0), SettingsRowKind.provider);
      expect(layout.rowKind(1), SettingsRowKind.baseUrl);
      expect(layout.rowKind(2), SettingsRowKind.timeoutSeconds);
      expect(layout.rowKind(3), SettingsRowKind.defaultModel);
      expect(layout.rowKind(SettingsLayout.roleStart), SettingsRowKind.role);
      expect(layout.roleAt(SettingsLayout.roleStart), AgentRole.values.first);
      expect(layout.roleAt(0), isNull);
      expect(layout.rowKind(layout.modelStart), SettingsRowKind.fetchedModel);
      expect(layout.modelAt(layout.modelStart), 'model-a');
      expect(layout.modelAt(layout.modelStart + 1), 'model-b');
      expect(layout.moveIndex(0, -1), 0);
      expect(layout.moveIndex(layout.rowCount - 1, 5), layout.rowCount - 1);
    });
  });

  group('IssueTree', () {
    GitHubIssue makeIssue(
      int number, {
      String title = '',
      String body = '',
      int? parentNumber,
    }) =>
        GitHubIssue(
          number: number,
          title: title.isEmpty ? 'Issue $number' : title,
          body: body,
          state: 'OPEN',
          parentNumber: parentNumber,
        );

    test('nests children from explicit parentNumber and preserves sibling order',
        () {
      final issues = [
        makeIssue(2, title: 'Child A', parentNumber: 10),
        makeIssue(1, title: 'Standalone'),
        makeIssue(3, title: 'Child B', parentNumber: 10),
        makeIssue(10, title: 'Parent'),
      ];

      final nodes = IssueTree.build(issues);
      expect(nodes.map((n) => n.issue.number).toList(), [1, 10, 2, 3]);
      expect(nodes.map((n) => n.depth).toList(), [0, 0, 1, 1]);
      expect(nodes[1].childCount, 2);
      expect(nodes[2].treePrefix, '├─ ');
      expect(nodes[3].treePrefix, '└─ ');
    });

    test('detects parent declarations in child body and ignores Blocked by', () {
      final issues = [
        makeIssue(20, title: 'Epic'),
        makeIssue(21, title: 'Subtask 1', body: 'Parent: #20\nDetails...'),
        makeIssue(22, title: 'Subtask 2', body: 'Part of #20\nBlocked by: #21'),
        makeIssue(23, title: 'Peer', body: 'Blocked by: #20\nNot a child.'),
      ];

      final links = IssueTree.detectParentLinks(issues);
      expect(links, {21: 20, 22: 20});

      final nodes = IssueTree.build(issues);
      expect(nodes.map((n) => n.issue.number).toList(), [20, 21, 22, 23]);
      expect(nodes[1].parentNumber, 20);
      expect(nodes[2].parentNumber, 20);
      expect(nodes[3].parentNumber, isNull);
    });

    test('detects children from parent task lists and Sub-issues section', () {
      final issues = [
        makeIssue(
          30,
          title: 'Tracking issue',
          body: '''
Overview
- [ ] #31
- [x] Fix bug (#32)

## Sub-issues
- #33

## Dependencies
- [ ] #34
- #35
''',
        ),
        makeIssue(31),
        makeIssue(32),
        makeIssue(33),
        makeIssue(34),
        makeIssue(35),
      ];

      final links = IssueTree.detectParentLinks(issues);
      expect(links, {31: 30, 32: 30, 33: 30});
    });

    test('handles multi-level nesting and breaks cycles without dropping issues',
        () {
      final nested = [
        makeIssue(1, title: 'Root'),
        makeIssue(2, title: 'Child A', parentNumber: 1),
        makeIssue(3, title: 'Grandchild A1', parentNumber: 2),
        makeIssue(4, title: 'Child B', parentNumber: 1),
      ];
      final nodes = IssueTree.build(nested);
      expect(nodes.map((n) => n.issue.number).toList(), [1, 2, 3, 4]);
      expect(nodes[1].treePrefix, '├─ ');
      expect(nodes[2].treePrefix, '│  └─ ');
      expect(nodes[3].treePrefix, '└─ ');

      final cyclic = [
        makeIssue(50, body: 'Parent: #51'),
        makeIssue(51, body: 'Parent: #50'),
      ];
      final cyclicNodes = IssueTree.build(cyclic);
      expect(cyclicNodes.map((n) => n.issue.number).toSet(), {50, 51});
      expect(cyclicNodes.length, 2);
    });
  });
}
