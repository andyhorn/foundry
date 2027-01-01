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
