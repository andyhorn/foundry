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
}
