import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_tui/dart_tui.dart';
import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

void main() {
  FoundryTuiModel buildModel({
    List<GitHubIssue>? issues,
    List<FactoryRun>? history,
    FactoryRun? activeRun,
    TuiView activeView = TuiView.issues,
    bool showClosedRuns = false,
    void Function()? onQuit,
  }) {
    final tempDir = Directory.systemTemp.createTempSync('foundry_tui_test_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    final github = MockGitHubClient(issues: issues);
    final engine = AgentGraphEngine(
      config: const FoundryConfig(),
      llm: MockLlmClient(),
      github: github,
      repoPath: tempDir.path,
      dryRun: true,
    );
    return FoundryTuiModel(
      engine: engine,
      github: github,
      mockMode: true,
      activeView: activeView,
      showClosedRuns: showClosedRuns,
      issues: issues ??
          const [
            GitHubIssue(
              number: 1,
              title: 'First issue',
              body: 'Body 1',
              state: 'OPEN',
            ),
            GitHubIssue(
              number: 2,
              title: 'Second issue',
              body: 'Body 2',
              state: 'OPEN',
            ),
          ],
      historyRuns: history ?? const [],
      activeRun: activeRun,
      resolvedRepo: 'example/foundry-demo',
      onQuit: onQuit,
    );
  }

  String spinnerFrame(int tick) =>
      const [
        '▁',
        '▂',
        '▃',
        '▄',
        '▅',
        '▆',
        '▇',
        '█',
        '▇',
        '▆',
        '▅',
        '▄',
        '▃',
        '▂',
      ][tick % 14];

  /// Builds a model backed by a real [RunScheduler] whose seeded [history]
  /// runs are persisted to the engine's [RunStore], so `x` handling exercises
  /// the real dequeue/cancel paths.
  ({
    FoundryTuiModel model,
    AgentGraphEngine engine,
    RunScheduler scheduler,
  }) buildPersistedModel({
    List<GitHubIssue>? issues,
    List<FactoryRun>? history,
    bool showClosedRuns = false,
    int closedRunIndex = 0,
    int selectedIndex = 0,
    FoundryConfig config = const FoundryConfig(),
  }) {
    final tempDir = Directory.systemTemp.createTempSync('foundry_tui_dequeue_');
    addTearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });
    final github = MockGitHubClient(issues: issues);
    final engine = AgentGraphEngine(
      config: config,
      llm: MockLlmClient(),
      github: github,
      repoPath: tempDir.path,
      dryRun: true,
    );
    final scheduler = RunScheduler(engine: engine);
    for (final run in history ?? const <FactoryRun>[]) {
      engine.runStore.save(run);
    }
    final model = FoundryTuiModel(
      engine: engine,
      github: github,
      scheduler: scheduler,
      mockMode: true,
      showClosedRuns: showClosedRuns,
      closedRunIndex: closedRunIndex,
      issues: issues ??
          const [
            GitHubIssue(
              number: 1,
              title: 'First issue',
              body: 'Body 1',
              state: 'OPEN',
            ),
            GitHubIssue(
              number: 2,
              title: 'Second issue',
              body: 'Body 2',
              state: 'OPEN',
            ),
          ],
      historyRuns: history ?? const [],
      selectedIndex: selectedIndex,
      resolvedRepo: 'example/foundry-demo',
    );
    return (model: model, engine: engine, scheduler: scheduler);
  }

  KeyPressMsg ctrlCKey() =>
      KeyPressMsg(TeaKey(code: KeyCode.rune, text: 'c', modifiers: {KeyMod.ctrl}));

  FactoryRun makeRun({
    required String runId,
    required int issueNumber,
    RunOutcome outcome = RunOutcome.running,
    DateTime? startedAt,
  }) =>
      FactoryRun(
        runId: runId,
        repo: 'example/foundry-demo',
        issueNumber: issueNumber,
        issueTitle: 'Issue #$issueNumber',
        branch: 'foundry/$runId',
        baseBranch: 'main',
        worktreePath: '/tmp/$runId',
        startedAt: startedAt ?? DateTime(2026, 12, 31, 9),
        outcome: outcome,
      );

  KeyPressMsg charKey(String ch) =>
      KeyPressMsg(TeaKey(code: KeyCode.rune, text: ch));

  KeyPressMsg backspaceKey([Set<KeyMod> modifiers = const {}]) =>
      KeyPressMsg(TeaKey(code: KeyCode.backspace, modifiers: modifiers));

  KeyPressMsg ctrlRuneKey(String ch) =>
      KeyPressMsg(TeaKey(code: KeyCode.rune, text: ch, modifiers: {KeyMod.ctrl}));

  FoundryTuiModel press(FoundryTuiModel model, KeyPressMsg msg) =>
      model.update(msg).$1 as FoundryTuiModel;

  MouseWheelMsg wheelKey(MouseButton button, {int x = 0, int y = 0}) =>
      MouseWheelMsg(Mouse(x: x, y: y, button: button));

  group('FoundryTuiModel', () {
    test('launches in tabless Issues + right Agent Chat layout with focus switching', () {
      var model = buildModel();
      expect(model.activeView, TuiView.issues);
      expect(model.leftPaneRatio, closeTo(0.67, 0.001));
      final content = model.view().content;
      expect(content, contains('ISSUES (2)'));
      expect(content, isNot(contains('AGENT CHAT')));
      expect(content, contains('c chat'));
      expect(content, isNot(contains('1 Chat')));
      expect(content, isNot(contains('2 Issues')));

      // Open Agent Chat with c to verify it tracks the selected issue.
      final (opened, _) = model.update(charKey('c'));
      model = opened as FoundryTuiModel;
      expect(model.showChat, isTrue);
      expect(model.chatFocused, isTrue);
      expect(model.view().content, contains('AGENT CHAT · #1'));
      expect(model.view().content, contains('Agent: Ready'));

      // Tab returns focus to Issues while keeping chat visible.
      final (toIssues, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.tab)));
      model = toIssues as FoundryTuiModel;
      expect(model.showChat, isTrue);
      expect(model.chatFocused, isFalse);

      final (down, _) = model.update(charKey('j'));
      model = down as FoundryTuiModel;
      expect(model.selectedIssue?.number, 2);
      expect(model.view().content, contains('AGENT CHAT · #2'));

      // Tab toggles focus back to Chat when visible.
      final (toChat, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.tab)));
      model = toChat as FoundryTuiModel;
      expect(model.chatFocused, isTrue);

      final (backToIssues, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.tab)));
      model = backToIssues as FoundryTuiModel;
      expect(model.chatFocused, isFalse);

      // Narrow terminal flips full-width between Issues and Chat.
      final narrowIssues = model.copyWith(width: 60).view().content;
      expect(narrowIssues, contains('ISSUES (2)'));
      expect(narrowIssues, isNot(contains('AGENT CHAT')));
      final narrowChat =
          model.copyWith(width: 60, showChat: true, chatFocused: true).view().content;
      expect(narrowChat, contains('AGENT CHAT'));
      expect(narrowChat, isNot(contains('ISSUES (2)')));
    });

    test('focuses chat, sends message, keeps history on Esc, and supports /clear', () {
      var model = buildModel();
      final (focused, _) = model.update(charKey('c'));
      model = focused as FoundryTuiModel;
      expect(model.showChat, isTrue);
      expect(model.chatFocused, isTrue);

      final (h, _) = model.update(charKey('h'));
      model = h as FoundryTuiModel;
      final (i, _) = model.update(charKey('i'));
      model = i as FoundryTuiModel;
      expect(model.chatInput, 'hi');

      final (sent, cmd) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = sent as FoundryTuiModel;
      expect(model.chatInput, isEmpty);
      expect(model.chatBusy, isTrue);
      expect(model.chatMessages.last.text, 'hi');
      expect(cmd, isNotNull);

      // Esc cancels generation, unfocuses, and closes chat without clearing history.
      final (cancelled, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.escape)));
      model = cancelled as FoundryTuiModel;
      expect(model.chatBusy, isFalse);
      expect(model.chatFocused, isFalse);
      expect(model.showChat, isFalse);
      expect(model.chatMessages, hasLength(1));

      // Re-opening chat preserves messages and /clear resets them.
      model = model.copyWith(showChat: true, chatFocused: true, chatInput: '/clear');
      final (cleared, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = cleared as FoundryTuiModel;
      expect(model.chatMessages, isEmpty);
    });

    test('wraps long chat input and preserves conversation across issue switches', () {
      var model = buildModel().copyWith(
        chatMessages: const [ChatMessage(sender: 'you', text: 'persistent')],
      );

      final (opened, _) = model.update(charKey('c'));
      model = opened as FoundryTuiModel;
      expect(model.showChat, isTrue);
      expect(model.chatFocused, isTrue);
      expect(model.chatMessages.single.text, 'persistent');
      expect(model.view().content, contains('AGENT CHAT · #1'));

      // Long input wraps across lines instead of truncating with ellipses.
      const longInput =
          'Can you help break this issue down into smaller testable steps for the factory';
      model = model.copyWith(chatInput: longInput);
      final wrappedView = model.view().content;
      expect(wrappedView, contains('factory▌'));
      expect(wrappedView, isNot(contains('...▌')));

      // Unfocusing with Tab and switching issues keeps the persistent chat thread visible.
      final (unfocused, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.tab)));
      model = unfocused as FoundryTuiModel;
      expect(model.showChat, isTrue);
      expect(model.chatFocused, isFalse);
      expect(model.chatMessages.single.text, 'persistent');

      final (nextIssue, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.down)));
      model = nextIssue as FoundryTuiModel;
      expect(model.selectedIssue?.number, 2);
      expect(model.chatMessages.single.text, 'persistent');
      expect(model.view().content, contains('AGENT CHAT · #2'));
    });

    test('defaults chat closed, toggles with c, closes on Esc, and guards focus/resize', () {
      var model = buildModel().copyWith(
        width: 110,
        leftPaneRatio: 0.62,
        chatMessages: const [ChatMessage(sender: 'you', text: 'kept history')],
        chatInput: 'draft',
        chatScrollOffset: 2,
        chatBusy: true,
      );
      expect(model.showChat, isFalse);
      expect(model.chatFocused, isFalse);
      final initialView = model.view().content;
      expect(initialView, isNot(contains('AGENT CHAT')));
      expect(initialView, contains('c chat'));

      // Focus shortcuts (Tab, Alt+]) do nothing while chat is hidden.
      final (afterTab, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.tab)));
      model = afterTab as FoundryTuiModel;
      expect(model.showChat, isFalse);
      expect(model.chatFocused, isFalse);

      final (afterChord, _) = model.update(
        KeyPressMsg(TeaKey(code: KeyCode.rune, text: ']', modifiers: {KeyMod.alt})),
      );
      model = afterChord as FoundryTuiModel;
      expect(model.showChat, isFalse);
      expect(model.chatFocused, isFalse);

      // Resizing is a no-op while hidden, preserving leftPaneRatio.
      final (afterResize, _) = model.update(
        KeyPressMsg(TeaKey(code: KeyCode.left, modifiers: {KeyMod.alt, KeyMod.shift})),
      );
      model = afterResize as FoundryTuiModel;
      expect(model.leftPaneRatio, 0.62);

      // Pressing c opens AND focuses the chat pane with state intact.
      final (opened, _) = model.update(charKey('c'));
      model = opened as FoundryTuiModel;
      expect(model.showChat, isTrue);
      expect(model.chatFocused, isTrue);
      expect(model.chatMessages.single.text, 'kept history');
      expect(model.chatInput, 'draft');
      expect(model.chatBusy, isTrue);
      expect(model.leftPaneRatio, 0.62);
      expect(model.view().content, contains('AGENT CHAT'));

      // Unfocusing with Tab leaves chat open so c can hide it while keeping in-flight reply.
      final (unfocused, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.tab)));
      model = unfocused as FoundryTuiModel;
      expect(model.showChat, isTrue);
      expect(model.chatFocused, isFalse);
      expect(model.view().content, contains('c hide chat'));

      final (hidden, _) = model.update(charKey('c'));
      model = hidden as FoundryTuiModel;
      expect(model.showChat, isFalse);
      expect(model.chatFocused, isFalse);
      expect(model.chatMessages.single.text, 'kept history');
      expect(model.chatInput, 'draft');
      expect(model.chatScrollOffset, 2);
      expect(model.chatBusy, isTrue);

      // Pressing Esc while focused on a wide terminal deselects AND closes the chat pane.
      model = model.copyWith(showChat: true, chatFocused: true, chatBusy: false);
      final (wideEsc, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.escape)));
      model = wideEsc as FoundryTuiModel;
      expect(model.chatFocused, isFalse);
      expect(model.showChat, isFalse);
      expect(model.view().content, isNot(contains('AGENT CHAT')));

      // Narrow terminal (<72 cols): c opens full-width Chat focused, Esc/Tab returns to Issues and hides chat.
      model = model.copyWith(width: 60, showChat: true, chatFocused: true, chatBusy: false);
      final (narrowBack, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.escape)));
      model = narrowBack as FoundryTuiModel;
      expect(model.chatFocused, isFalse);
      expect(model.showChat, isFalse);
      final narrowIssuesView = model.view().content;
      expect(narrowIssuesView, contains('ISSUES (2)'));
      expect(narrowIssuesView, isNot(contains('AGENT CHAT')));

      final (narrowReopen, _) = model.update(charKey('c'));
      model = narrowReopen as FoundryTuiModel;
      expect(model.showChat, isTrue);
      expect(model.chatFocused, isTrue);
      final narrowChatView = model.view().content;
      expect(narrowChatView, contains('AGENT CHAT'));
      expect(narrowChatView, isNot(contains('ISSUES (2)')));

      final (narrowTab, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.tab)));
      model = narrowTab as FoundryTuiModel;
      expect(model.chatFocused, isFalse);
      expect(model.showChat, isFalse);
    });

    test('renders chat messages, tool calls, and wrapped input flush left', () {
      final ansi = RegExp(r'\x1b\[[0-9;]*m');
      final model = buildModel().copyWith(
        width: 30,
        height: 24,
        showChat: true,
        chatFocused: true,
        chatMessages: const [
          ChatMessage(
            sender: 'you',
            text: 'please check the failing test output closely',
          ),
          ChatMessage(
            sender: 'tool',
            text: 'read_file lib/src/tui/foundry_tui.dart',
          ),
          ChatMessage(
            sender: 'agent',
            text: 'found the issue in the layout helper function',
          ),
        ],
        chatInput: 'alpha beta gamma delta epsilon zeta',
      );

      final lines = model
          .view()
          .content
          .replaceAll(ansi, '')
          .split('\n')
          .map((l) => l.trimRight())
          .toList();

      final youIdx = lines.indexOf('You:');
      expect(youIdx, greaterThanOrEqualTo(0));
      expect(lines[youIdx + 1], 'please check the failing test');
      expect(lines[youIdx + 2], 'output closely');

      final toolIdx = lines.indexWhere((l) => l.startsWith('⚙ '));
      expect(toolIdx, greaterThanOrEqualTo(0));
      expect(lines[toolIdx], startsWith('⚙ read_file'));
      expect(lines[toolIdx + 1].startsWith(' '), isFalse);

      final agentIdx = lines.indexOf('Agent:');
      expect(agentIdx, greaterThanOrEqualTo(0));
      expect(lines[agentIdx + 1], 'found the issue in the layout');
      expect(lines[agentIdx + 2], 'helper function');

      final inputIdx = lines.indexWhere((l) => l.startsWith('> '));
      expect(inputIdx, greaterThanOrEqualTo(0));
      expect(lines[inputIdx + 1].startsWith(' '), isFalse);
      expect(lines.any((l) => l.contains('zeta▌')), isTrue);
    });

    test('supports manual create, edit, close, and confirmed delete flows', () {
      var model = buildModel(activeView: TuiView.issues);

      // Create: n -> title -> enter -> body -> enter
      final (newTitle, _) = model.update(charKey('n'));
      model = newTitle as FoundryTuiModel;
      expect(model.issueFormMode, IssueFormMode.createTitle);
      final (t1, _) = model.update(charKey('A'));
      model = t1 as FoundryTuiModel;
      final (newBody, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = newBody as FoundryTuiModel;
      expect(model.issueFormMode, IssueFormMode.createBody);
      final (created, createCmd) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = created as FoundryTuiModel;
      expect(model.issueFormMode, IssueFormMode.none);
      expect(createCmd, isNotNull);

      // Edit: e -> prefilled title
      model = model.copyWith(isBusy: false);
      final (editTitle, _) = model.update(charKey('e'));
      model = editTitle as FoundryTuiModel;
      expect(model.issueFormMode, IssueFormMode.editTitle);
      expect(model.formBuffer, 'First issue');
      final (escEdit, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.escape)));
      model = escEdit as FoundryTuiModel;
      expect(model.issueFormMode, IssueFormMode.none);

      // Close: d
      final (closing, closeCmd) = model.update(charKey('d'));
      model = closing as FoundryTuiModel;
      expect(model.statusLine, contains('Closing #1'));
      expect(closeCmd, isNotNull);

      // Delete: D -> confirm -> y
      model = model.copyWith(isBusy: false);
      final (confirm, _) = model.update(charKey('D'));
      model = confirm as FoundryTuiModel;
      expect(model.issueFormMode, IssueFormMode.confirmDelete);
      final (deleting, delCmd) = model.update(charKey('y'));
      model = deleting as FoundryTuiModel;
      expect(model.statusLine, contains('Deleting #1'));
      expect(delCmd, isNotNull);
    });

    test('[ and ] are no-ops when the detail view is closed', () {
      var model = buildModel().copyWith(activeView: TuiView.issues);
      final (up, upCmd) = model.update(charKey('['));
      model = up as FoundryTuiModel;
      expect(model.logScrollOffset, 0);
      expect(upCmd, isNull);

      final (down, downCmd) = model.update(charKey(']'));
      model = down as FoundryTuiModel;
      expect(model.logScrollOffset, 0);
      expect(downCmd, isNull);
    });

    test('plans and confirms bulk prune with P on Chat view', () {
      final approved = FactoryRun(
        runId: 'issue-1-approved',
        repo: 'example/foundry-demo',
        issueNumber: 1,
        issueTitle: 'First issue',
        branch: 'foundry/issue-1-approved',
        baseBranch: 'main',
        worktreePath: '/tmp/wt1',
        startedAt: DateTime(2026, 12, 31, 9),
        outcome: RunOutcome.approved,
      );
      final superseded = FactoryRun(
        runId: 'issue-2-old',
        repo: 'example/foundry-demo',
        issueNumber: 2,
        issueTitle: 'Second issue',
        branch: 'foundry/issue-2-old',
        baseBranch: 'main',
        worktreePath: '/tmp/wt2a',
        startedAt: DateTime(2026, 12, 31, 10),
        outcome: RunOutcome.failed,
      );
      final current = FactoryRun(
        runId: 'issue-2-new',
        repo: 'example/foundry-demo',
        issueNumber: 2,
        issueTitle: 'Second issue',
        branch: 'foundry/issue-2-new',
        baseBranch: 'main',
        worktreePath: '/tmp/wt2b',
        startedAt: DateTime(2026, 12, 31, 11),
        outcome: RunOutcome.awaitingApproval,
      );
      final closedIssue = FactoryRun(
        runId: 'issue-999-failed',
        repo: 'example/foundry-demo',
        issueNumber: 999,
        issueTitle: 'Closed issue',
        branch: 'foundry/issue-999',
        baseBranch: 'main',
        worktreePath: '/tmp/wt999',
        startedAt: DateTime(2026, 12, 31, 12),
        outcome: RunOutcome.failed,
      );
      final running = FactoryRun(
        runId: 'issue-3-running',
        repo: 'example/foundry-demo',
        issueNumber: 3,
        issueTitle: 'Running issue',
        branch: 'foundry/issue-3',
        baseBranch: 'main',
        worktreePath: '/tmp/wt3',
        startedAt: DateTime(2026, 12, 31, 13),
        outcome: RunOutcome.running,
      );

      var model = buildModel(
        history: [approved, superseded, current, closedIssue, running],
      );
      final (prompted, promptCmd) = model.update(charKey('P'));
      model = prompted as FoundryTuiModel;
      expect(promptCmd, isNull);
      expect(model.pendingPrunePlan, isNotNull);
      expect(model.pendingPrunePlan!.approved, hasLength(1));
      expect(model.pendingPrunePlan!.superseded, hasLength(1));
      expect(model.pendingPrunePlan!.closedIssue, hasLength(1));
      expect(
        model.statusLine,
        contains('1 approved, 1 superseded, 1 closed-issue'),
      );

      // Cancel clears the pending plan without running any command.
      final (cancelled, cancelCmd) = model.update(charKey('n'));
      model = cancelled as FoundryTuiModel;
      expect(model.pendingPrunePlan, isNull);
      expect(cancelCmd, isNull);

      // Confirm dispatches the prune command.
      final (rePrompted, _) = model.update(charKey('P'));
      model = rePrompted as FoundryTuiModel;
      final (confirmed, pruneCmd) = model.update(charKey('y'));
      model = confirmed as FoundryTuiModel;
      expect(model.pendingPrunePlan, isNull);
      expect(model.isBusy, isTrue);
      expect(pruneCmd, isNotNull);

      // When only active runs exist, P reports nothing to prune.
      var cleanModel = buildModel(history: [current, running]);
      final (noop, noopCmd) = cleanModel.update(charKey('P'));
      cleanModel = noop as FoundryTuiModel;
      expect(cleanModel.pendingPrunePlan, isNull);
      expect(noopCmd, isNull);
      expect(cleanModel.statusLine, contains('No stale runs'));
    });

    test('resizes Issues and Details panes with ctrl+shift+up and ctrl+shift+down', () {
      var model = buildModel(activeView: TuiView.issues).copyWith(
        showChat: false,
        height: 30,
      );
      final initial = model.issuesListRatio;

      int dividerRow(FoundryTuiModel m) {
        final lines = m.view().content.split('\n');
        return lines.indexWhere((line) => line.contains('──────────'), 2);
      }

      final initialDivider = dividerRow(model);

      // Move divider up (smaller Issues list, larger Details pane).
      final (smaller, _) = model.update(
        KeyPressMsg(TeaKey(code: KeyCode.up, modifiers: {KeyMod.ctrl, KeyMod.shift})),
      );
      model = smaller as FoundryTuiModel;
      expect(model.issuesListRatio, lessThan(initial));

      // Move divider down several times to verify ratio grows and divider moves down.
      for (var i = 0; i < 4; i++) {
        final (larger, _) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.down, modifiers: {KeyMod.ctrl, KeyMod.shift})),
        );
        model = larger as FoundryTuiModel;
      }
      expect(model.issuesListRatio, greaterThan(initial));
      expect(dividerRow(model), greaterThan(initialDivider));

      // Clamps at bounds.
      for (var i = 0; i < 30; i++) {
        final (m, _) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.up, modifiers: {KeyMod.ctrl, KeyMod.shift})),
        );
        model = m as FoundryTuiModel;
      }
      expect(model.issuesListRatio, closeTo(0.20, 0.001));

      for (var i = 0; i < 30; i++) {
        final (m, _) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.down, modifiers: {KeyMod.ctrl, KeyMod.shift})),
        );
        model = m as FoundryTuiModel;
      }
      expect(model.issuesListRatio, closeTo(0.80, 0.001));
    });

    test('Issues list scrolls viewport to keep cursor and summary visible', () {
      final manyIssues = List.generate(
        20,
        (i) => GitHubIssue(
          number: i + 1,
          title: 'Issue item ${i + 1}',
          body: 'Body ${i + 1}',
          state: 'OPEN',
        ),
      );
      final model = buildModel(
        issues: manyIssues,
        activeView: TuiView.issues,
      ).copyWith(
        showChat: false,
        width: 100,
        height: 20,
        selectedIndex: 18,
      );
      final view = model.view().content;
      expect(view, contains('ISSUES (20)'));
      expect(view, contains('▸ #19 Issue item 19'));
      expect(view, isNot(contains('  #1 Issue item 1')));

      final summaryIssue = manyIssues[18];
      final withSummary = model.copyWith(
        issueSummaries: {
          summaryIssue.number: CachedIssueSummary(
            fingerprint: IssueSummaryCache.fingerprintFor(summaryIssue),
            summary: 'Short summary caption for nineteen',
            updatedAt: DateTime.utc(2027),
          ),
        },
      );
      final summaryView = withSummary.view().content;
      expect(summaryView, contains('▸ #19 Issue item 19'));
      expect(summaryView, contains('Short summary caption for nineteen'));
    });

    test('Issues list nests detected child issues and navigates in tree order',
        () {
      final nestedIssues = [
        const GitHubIssue(
          number: 10,
          title: 'Parent epic',
          body: '- [ ] #12\n- [ ] #11',
          state: 'OPEN',
        ),
        const GitHubIssue(
          number: 11,
          title: 'Second listed child',
          body: 'Parent: #10',
          state: 'OPEN',
        ),
        const GitHubIssue(
          number: 20,
          title: 'Standalone issue',
          body: 'Independent work',
          state: 'OPEN',
        ),
        const GitHubIssue(
          number: 12,
          title: 'Child declared via body',
          body: 'Part of #10',
          state: 'OPEN',
        ),
      ];

      final model = buildModel(
        issues: nestedIssues,
        activeView: TuiView.issues,
      );

      final rendered = model.view().content;
      expect(rendered, contains('├─ #11 Second listed child'));
      expect(rendered, contains('└─ #12 Child declared via body'));
      expect(rendered, contains('#20 Standalone issue'));

      // Navigating down moves from #10 -> #11 -> #12 -> #20 (tree order).
      expect(model.selectedIssue?.number, 10);
      final (m1, _) = model.update(charKey('j'));
      expect((m1 as FoundryTuiModel).selectedIssue?.number, 11);
      expect(m1.view().content, contains('Parent: #10'));
      final (m2, _) = m1.update(charKey('j'));
      expect((m2 as FoundryTuiModel).selectedIssue?.number, 12);
      final (m3, _) = m2.update(charKey('j'));
      expect((m3 as FoundryTuiModel).selectedIssue?.number, 20);
    });

    test('approves, merges, and renders an awaitingApproval run', () {
      final run = FactoryRun(
        runId: 'issue-1-run',
        repo: 'example/foundry-demo',
        issueNumber: 1,
        issueTitle: 'First issue',
        branch: 'foundry/issue-1-run',
        baseBranch: 'main',
        worktreePath: '/tmp/wt',
        startedAt: DateTime(2026, 12, 31),
        outcome: RunOutcome.awaitingApproval,
        prs: const [
          PrRecord(
            number: 42,
            title: 'First issue (#1)',
            url: 'https://github.com/example/foundry-demo/pull/42',
            headBranch: 'foundry/issue-1-run',
            baseBranch: 'main',
          ),
        ],
      );
      var model = buildModel(activeRun: run, activeView: TuiView.issues);
      final content = model.view().content;
      expect(content, contains('⏸ 1 awaiting'));
      expect(content, contains('#42'));
      // The approval summary lives in the Enter detail view, not the list.
      expect(content, isNot(contains('[m] Approve & Merge')));
      final (opened, _) = model.update(
        KeyPressMsg(TeaKey(code: KeyCode.enter)),
      );
      final detailModel = opened as FoundryTuiModel;
      expect(detailModel.runDetailRunId, run.runId);
      expect(detailModel.view().content, contains('[m] Approve & Merge'));

      final (merging, mergeCmd) = model.update(charKey('m'));
      final busy = merging as FoundryTuiModel;
      expect(busy.isBusy, isTrue);
      expect(mergeCmd, isNotNull);

      final (approved, approveCmd) = model.update(charKey('a'));
      model = approved as FoundryTuiModel;
      expect(run.outcome, RunOutcome.approved);
      expect(
        run.nodeStatuses[GraphNode.awaitApproval],
        NodeStatus.passed,
      );
      expect(model.activeRun, isNull);
      expect(model.awaitingApprovalCount, 0);
      expect(approveCmd, isNotNull);
    });

    test('resizes panes with alt+shift+left and alt+shift+right', () {
      var model = buildModel(activeView: TuiView.issues).copyWith(showChat: true);
      final initial = model.leftPaneRatio;

      final (wider, _) = model.update(
        KeyPressMsg(TeaKey(code: KeyCode.right, modifiers: {KeyMod.alt, KeyMod.shift})),
      );
      model = wider as FoundryTuiModel;
      expect(model.leftPaneRatio, greaterThan(initial));

      final (narrower, _) = model.update(
        KeyPressMsg(TeaKey(code: KeyCode.left, modifiers: {KeyMod.alt, KeyMod.shift})),
      );
      model = narrower as FoundryTuiModel;
      expect(model.leftPaneRatio, closeTo(initial, 0.001));
    });

    test('toggles help pane with ? and keeps compact footer height', () {
      var model = buildModel();
      final lines = model.view().content.split('\n');
      expect(lines.length, model.height);

      final (opened, _) = model.update(charKey('?'));
      model = opened as FoundryTuiModel;
      expect(model.showHelp, isTrue);
      expect(model.view().content, contains('KEYBINDINGS'));

      final (closed, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.escape)));
      model = closed as FoundryTuiModel;
      expect(model.showHelp, isFalse);
    });

    FactoryRun queuedRunForTui({
      required String runId,
      required int issueNumber,
      required DateTime startedAt,
      int? queueOrder,
      RunOutcome outcome = RunOutcome.queued,
    }) =>
        FactoryRun(
          runId: runId,
          repo: 'example/foundry-demo',
          issueNumber: issueNumber,
          issueTitle: 'Issue $issueNumber',
          branch: 'foundry/$runId',
          baseBranch: 'main',
          worktreePath: '',
          startedAt: startedAt,
          outcome: outcome,
          queueOrder: queueOrder,
        );

    FoundryTuiModel seededQueuedModel({
      bool showClosedRuns = false,
      int? selectedIndex,
      int? closedRunIndex,
      int? workstreamIndex,
    }) {
      final issues = [
        for (var n = 1; n <= 4; n++)
          GitHubIssue(
            number: n,
            title: 'Issue $n',
            body: 'Body $n',
            state: 'OPEN',
          ),
      ];
      var model = buildModel(issues: issues, showClosedRuns: showClosedRuns);
      final runs = [
        queuedRunForTui(
          runId: 'q-issue-1',
          issueNumber: 1,
          startedAt: DateTime(2026, 1, 1),
          queueOrder: 1,
        ),
        queuedRunForTui(
          runId: 'q-issue-2',
          issueNumber: 2,
          startedAt: DateTime(2026, 1, 2),
          queueOrder: 2,
        ),
        queuedRunForTui(
          runId: 'q-issue-3',
          issueNumber: 3,
          startedAt: DateTime(2026, 1, 3),
          queueOrder: 3,
        ),
        queuedRunForTui(
          runId: 'q-issue-4',
          issueNumber: 4,
          startedAt: DateTime(2026, 1, 4),
          queueOrder: 4,
        ),
      ];
      for (final run in runs) {
        model.engine.runStore.save(run);
      }
      return model.copyWith(
        historyRuns: model.engine.runStore.listAll(),
        selectedIndex: selectedIndex ?? 1,
        closedRunIndex: closedRunIndex ?? 1,
      );
    }

    test('K moves second queued run up and preserves runId selection (AC-6)', () {
      var model = seededQueuedModel();
      expect(model.focusedRun?.runId, 'q-issue-2');
      expect(model.selectedIssueRun?.runId, 'q-issue-2');

      final (moved, cmd) = model.update(charKey('K'));
      model = moved as FoundryTuiModel;
      expect(cmd, isNull);
      expect(
        model.scheduler.queuedRuns().map((r) => r.runId),
        ['q-issue-2', 'q-issue-1', 'q-issue-3', 'q-issue-4'],
      );
      expect(model.focusedRun?.runId, 'q-issue-2');
      expect(model.selectedIssueRun?.runId, 'q-issue-2');
      expect(model.statusLine, contains('position 1'));
      expect(model.pendingDeleteRun, isNull);
      expect(model.pendingPrunePlan, isNull);
      expect(model.chatInput, isEmpty);
    });

    test('K in closed-runs view preserves selectedClosedRun by runId', () {
      // Closed runs are those not in the open issue list; seed a closed
      // queued run set by using issues 1-2 only via a fresh model.
      final issues = [
        const GitHubIssue(
          number: 1,
          title: 'First issue',
          body: 'Body 1',
          state: 'OPEN',
        ),
        const GitHubIssue(
          number: 2,
          title: 'Second issue',
          body: 'Body 2',
          state: 'OPEN',
        ),
      ];
      var closedModel = buildModel(issues: issues, showClosedRuns: true);
      final closedRuns = [
        queuedRunForTui(
          runId: 'closed-1',
          issueNumber: 10,
          startedAt: DateTime(2026, 1, 1),
          queueOrder: 1,
        ),
        queuedRunForTui(
          runId: 'closed-2',
          issueNumber: 11,
          startedAt: DateTime(2026, 1, 2),
          queueOrder: 2,
        ),
        queuedRunForTui(
          runId: 'closed-3',
          issueNumber: 12,
          startedAt: DateTime(2026, 1, 3),
          queueOrder: 3,
        ),
      ];
      for (final run in closedRuns) {
        closedModel.engine.runStore.save(run);
      }
      closedModel = closedModel.copyWith(
        historyRuns: closedModel.engine.runStore.listAll(),
        closedRunIndex: 1,
      );
      expect(closedModel.focusedRun?.runId, 'closed-2');
      expect(closedModel.selectedClosedRun?.runId, 'closed-2');

      final (moved, _) = closedModel.update(charKey('K'));
      final after = moved as FoundryTuiModel;
      expect(
        after.scheduler.queuedRuns().map((r) => r.runId),
        ['closed-2', 'closed-1', 'closed-3'],
      );
      expect(after.focusedRun?.runId, 'closed-2');
      expect(after.selectedClosedRun?.runId, 'closed-2');
      expect(after.statusLine, contains('position 1'));
    });

    test('K no-ops report status and leave order unchanged (AC-6)', () {
      // First position.
      var firstModel = seededQueuedModel(selectedIndex: 0);
      expect(firstModel.focusedRun?.runId, 'q-issue-1');
      final (firstAfter, firstCmd) = firstModel.update(charKey('K'));
      final firstResult = firstAfter as FoundryTuiModel;
      expect(firstCmd, isNull);
      expect(firstResult.statusLine, contains('already first'));
      expect(
        firstResult.scheduler.queuedRuns().map((r) => r.runId),
        ['q-issue-1', 'q-issue-2', 'q-issue-3', 'q-issue-4'],
      );

      // Non-queued (running) focused run.
      var runningModel = buildModel(issues: [
        const GitHubIssue(
          number: 1,
          title: 'First issue',
          body: 'Body 1',
          state: 'OPEN',
        ),
      ]);
      final running = queuedRunForTui(
        runId: 'running-1',
        issueNumber: 1,
        startedAt: DateTime(2026, 1, 1),
        outcome: RunOutcome.running,
      );
      runningModel.engine.runStore.save(running);
      runningModel = runningModel.copyWith(
        historyRuns: runningModel.engine.runStore.listAll(),
      );
      expect(runningModel.focusedRun?.runId, 'running-1');
      final (runningAfter, _) = runningModel.update(charKey('K'));
      final runningResult = runningAfter as FoundryTuiModel;
      expect(runningResult.statusLine, contains('not queued'));
      expect(runningResult.scheduler.queuedRuns(), isEmpty);

      // No run selected.
      var emptyModel = buildModel();
      final (emptyAfter, _) = emptyModel.update(charKey('K'));
      final emptyResult = emptyAfter as FoundryTuiModel;
      expect(emptyResult.statusLine, contains('No run selected'));
    });

    test('K while chat-focused inserts K into chatInput without reordering', () {
      var model = seededQueuedModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatInput: '',
      );
      final (after, _) = model.update(charKey('K'));
      final result = after as FoundryTuiModel;
      expect(result.chatInput, 'K');
      expect(
        result.scheduler.queuedRuns().map((r) => r.runId),
        ['q-issue-1', 'q-issue-2', 'q-issue-3', 'q-issue-4'],
      );
    });

    test('help pane documents K as move queued run up (AC-8)', () {
      var model = buildModel();
      final (opened, _) = model.update(charKey('?'));
      model = opened as FoundryTuiModel;
      expect(model.showHelp, isTrue);
      expect(model.view().content, contains('K (Shift+K)'));
      expect(model.view().content, contains('Move selected queued run up'));
    });

    test('renders, orders, selects, and opens active workstream cards', () {
      final running = FactoryRun(
        runId: 'run-running',
        repo: 'example/foundry-demo',
        issueNumber: 42,
        issueTitle: 'Add retry logic',
        branch: 'foundry/issue-42',
        baseBranch: 'main',
        worktreePath: '/tmp/wt42',
        startedAt: DateTime(2026, 12, 31, 10),
        outcome: RunOutcome.running,
        currentNode: GraphNode.build,
        buildLoops: 2,
        nodeStatuses: {
          GraphNode.issueReview: NodeStatus.passed,
          GraphNode.plan: NodeStatus.passed,
          GraphNode.planReview: NodeStatus.passed,
          GraphNode.build: NodeStatus.running,
        },
        logs: ['[10:02:01] Edit lib/src/client.dart'],
      );
      final awaiting = FactoryRun(
        runId: 'run-awaiting',
        repo: 'example/foundry-demo',
        issueNumber: 38,
        issueTitle: 'Fix date parsing',
        branch: 'foundry/issue-38',
        baseBranch: 'main',
        worktreePath: '/tmp/wt38',
        startedAt: DateTime(2026, 12, 31, 11),
        outcome: RunOutcome.awaitingApproval,
        prs: const [
          PrRecord(
            number: 19,
            title: 'Fix date parsing',
            url: 'https://github.com/example/foundry-demo/pull/19',
            headBranch: 'foundry/issue-38',
            baseBranch: 'main',
          ),
        ],
      );
      final failed = FactoryRun(
        runId: 'run-failed',
        repo: 'example/foundry-demo',
        issueNumber: 12,
        issueTitle: 'Broken migration',
        branch: 'foundry/issue-12',
        baseBranch: 'main',
        worktreePath: '/tmp/wt12',
        startedAt: DateTime(2026, 12, 31, 12),
        outcome: RunOutcome.failed,
        reason: 'Tests failed twice',
      );
      final approved = FactoryRun(
        runId: 'run-approved',
        repo: 'example/foundry-demo',
        issueNumber: 7,
        issueTitle: 'Already shipped',
        branch: 'foundry/issue-7',
        baseBranch: 'main',
        worktreePath: '/tmp/wt7',
        startedAt: DateTime(2026, 12, 31, 13),
        outcome: RunOutcome.approved,
      );

      var model = buildModel(history: [approved, failed, awaiting, running]);
      final ws = model.activeWorkstreams;
      expect(ws.map((r) => r.runId).toList(), [
        'run-running',
        'run-awaiting',
        'run-failed',
      ]);

      // Hidden by default in Issues list; toggle open with w.
      expect(model.showClosedRuns, isFalse);
      expect(model.view().content, isNot(contains('OTHER RUNS')));
      final (toggled, _) = model.update(charKey('w'));
      model = toggled as FoundryTuiModel;
      expect(model.showClosedRuns, isTrue);

      final content = model.view().content;
      expect(content, contains('OTHER RUNS (3)'));
      expect(content, contains('#42 Add retry logic'));
      expect(content, contains('#38 Fix date parsing'));
      expect(content, isNot(contains('#7 Already shipped')));

      // Select awaiting run.
      final (down, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.down)));
      model = down as FoundryTuiModel;
      expect(model.selectedClosedRun?.runId, 'run-awaiting');

      // Select failed run -> its reason renders inline on the row.
      final (downFailed, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.down)));
      model = downFailed as FoundryTuiModel;
      expect(model.selectedClosedRun?.runId, 'run-failed');
      expect(model.view().content, contains('Tests failed twice'));

      // Select running -> d refuses to clean while running.
      model = model.copyWith(isBusy: false, closedRunIndex: 0);
      final (cleanBlocked, blockedCmd) = model.update(charKey('d'));
      model = cleanBlocked as FoundryTuiModel;
      expect(model.statusLine, contains('while running'));
      expect(blockedCmd, isNull);

      // Select failed run -> d cleans it, r retries it.
      model = model.copyWith(closedRunIndex: 2);
      final (cleaning, cleanCmd) = model.update(charKey('d'));
      model = cleaning as FoundryTuiModel;
      expect(model.statusLine, contains('Cleaning worktree'));
      expect(cleanCmd, isNotNull);

      final failedIdx =
          model.closedRuns.indexWhere((r) => r.issueNumber == 12);
      model = model.copyWith(isBusy: false, closedRunIndex: failedIdx);
      final (retrying, retryCmd) = model.update(charKey('r'));
      model = retrying as FoundryTuiModel;
      expect(model.isBusy, isTrue);
      expect(retryCmd, isNotNull);

      // Select awaiting run -> x requests changes.
      final awaitingIdx =
          model.closedRuns.indexWhere((r) => r.runId == 'run-awaiting');
      model = model.copyWith(
        isBusy: false,
        closedRunIndex: awaitingIdx,
      );
      final (rejected, _) = model.update(charKey('x'));
      model = rejected as FoundryTuiModel;
      expect(awaiting.outcome, RunOutcome.changesRequested);

      // Release the earlier #12 retry slot so cancelling #42 leaves 0 active runs.
      for (final id in model.scheduler.activeRunIds.toList()) {
        model.scheduler.markFinished(id);
      }

      // Select running -> x signals the scheduler-registered token only;
      // the engine finalises the run, so the persisted outcome stays
      // running until then. Enqueue a fresh run through the scheduler so
      // its token is registered, then focus it via the closed-runs list.
      final started = model.scheduler.enqueue(
        GitHubIssue(
          number: 42,
          title: running.issueTitle,
          body: '',
          state: 'open',
          labels: const [],
          url: '',
        ),
      );
      expect(started.wasStarted, isTrue);
      final schedulerToken = started.cancelToken!;
      model = model.copyWith(
        isBusy: true,
        activeRun: started.run,
        activeRunCancelToken: schedulerToken,
        historyRuns: [...model.historyRuns, started.run],
      );
      // Focus the freshly enqueued run in the closed-runs list (its index
      // is computed from the projected list, not historyRuns.length).
      model = model.copyWith(
        closedRunIndex: model
            .closedRuns
            .indexWhere((r) => r.runId == started.run.runId),
      );
      expect(model.focusedRun?.runId, started.run.runId);
      final (stopped, _) = model.update(charKey('x'));
      model = stopped as FoundryTuiModel;
      expect(schedulerToken.isCancelled, isTrue);
      expect(model.isBusy, isTrue);
      expect(model.engine.runStore.load(started.run.runId)?.outcome,
          RunOutcome.running);

      // Esc returns to open Issues.
      final (back, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.escape)));
      model = back as FoundryTuiModel;
      expect(model.showClosedRuns, isFalse);
    });

    test('deduplicates workstreams by issueNumber keeping the latest run', () {
      final oldFailed = FactoryRun(
        runId: 'issue-42-old',
        repo: 'example/foundry-demo',
        issueNumber: 42,
        issueTitle: 'Add retry logic',
        branch: 'foundry/issue-42-old',
        baseBranch: 'main',
        worktreePath: '/tmp/wt42-old',
        startedAt: DateTime(2026, 12, 31, 10),
        outcome: RunOutcome.failed,
        reason: 'TimeoutException',
      );
      final newRetry = FactoryRun(
        runId: 'issue-42-new',
        repo: 'example/foundry-demo',
        issueNumber: 42,
        issueTitle: 'Add retry logic',
        branch: 'foundry/issue-42-new',
        baseBranch: 'main',
        worktreePath: '/tmp/wt42-new',
        startedAt: DateTime(2026, 12, 31, 11),
        outcome: RunOutcome.running,
      );
      final model = buildModel(history: [oldFailed], activeRun: newRetry);
      expect(model.activeWorkstreams.length, 1);
      expect(model.activeWorkstreams.single.runId, 'issue-42-new');

      // If the latest run for an issue is approved, the old failure is hidden.
      final approvedRetry = FactoryRun(
        runId: 'issue-42-approved',
        repo: 'example/foundry-demo',
        issueNumber: 42,
        issueTitle: 'Add retry logic',
        branch: 'foundry/issue-42-approved',
        baseBranch: 'main',
        worktreePath: '/tmp/wt42-approved',
        startedAt: DateTime(2026, 12, 31, 12),
        outcome: RunOutcome.approved,
      );
      final afterShip = buildModel(history: [oldFailed, approvedRetry]);
      expect(afterShip.activeWorkstreams, isEmpty);
    });

    test('confirms and deletes a run with D on Chat view', () {
      final failed = FactoryRun(
        runId: 'issue-9-failed',
        repo: 'example/foundry-demo',
        issueNumber: 9,
        issueTitle: 'Failed task',
        branch: 'foundry/issue-9-failed',
        baseBranch: 'main',
        worktreePath: '/tmp/wt9',
        startedAt: DateTime(2026, 12, 31, 10),
        outcome: RunOutcome.failed,
      );
      final running = FactoryRun(
        runId: 'issue-10-running',
        repo: 'example/foundry-demo',
        issueNumber: 10,
        issueTitle: 'Running task',
        branch: 'foundry/issue-10-running',
        baseBranch: 'main',
        worktreePath: '/tmp/wt10',
        startedAt: DateTime(2026, 12, 31, 11),
        outcome: RunOutcome.running,
      );

      var model = buildModel(history: [running, failed], showClosedRuns: true);

      // Refuses to delete running workstream.
      final (blocked, blockedCmd) = model.update(charKey('D'));
      model = blocked as FoundryTuiModel;
      expect(model.pendingDeleteRun, isNull);
      expect(model.statusLine, contains('Stop #10'));
      expect(blockedCmd, isNull);

      // Select failed run -> D prompts, n cancels.
      model = model.copyWith(closedRunIndex: 1);
      final (prompted, _) = model.update(charKey('D'));
      model = prompted as FoundryTuiModel;
      expect(model.pendingDeleteRun?.runId, 'issue-9-failed');
      final (cancelled, cancelCmd) = model.update(charKey('n'));
      model = cancelled as FoundryTuiModel;
      expect(model.pendingDeleteRun, isNull);
      expect(cancelCmd, isNull);

      // Confirm with y -> dispatches delete command.
      final (promptedAgain, _) = model.update(charKey('D'));
      model = promptedAgain as FoundryTuiModel;
      final (confirmed, delCmd) = model.update(charKey('y'));
      model = confirmed as FoundryTuiModel;
      expect(model.isBusy, isTrue);
      expect(delCmd, isNotNull);
    });

    test('resizes leftPaneRatio with alt+shift+left and alt+shift+right', () {
      var model = buildModel().copyWith(showChat: true);
      final initial = model.leftPaneRatio;

      final (wider, _) = model.update(
        KeyPressMsg(TeaKey(code: KeyCode.right, modifiers: {KeyMod.alt, KeyMod.shift})),
      );
      model = wider as FoundryTuiModel;
      expect(model.leftPaneRatio, greaterThan(initial));

      final (narrower, _) = model.update(
        KeyPressMsg(TeaKey(code: KeyCode.left, modifiers: {KeyMod.alt, KeyMod.shift})),
      );
      model = narrower as FoundryTuiModel;
      expect(model.leftPaneRatio, closeTo(initial, 0.001));
    });

    test('shows AI summary caption from cache, triage, loading, and error states', () {
      var model = buildModel();
      final issue1 = model.issues.first;
      final fp1 = IssueSummaryCache.fingerprintFor(issue1);

      // Cached summary renders immediately under highlighted issue.
      model = model.copyWith(
        issueSummaries: {
          1: CachedIssueSummary(
            fingerprint: fp1,
            summary: 'Fix auth token refresh on cold start.',
            updatedAt: DateTime(2026, 12, 31),
          ),
        },
      );
      expect(
        model.view().content,
        contains('Fix auth token refresh on cold start.'),
      );

      // Triage summary takes precedence when present.
      model = model.copyWith(
        triageResults: const {
          1: TriageResult(
            issueNumber: 1,
            decision: TriageDecision.accept,
            summary: 'Triage summary takes priority.',
          ),
        },
      );
      expect(model.view().content, contains('Triage summary takes priority.'));

      // Loading and error states render muted inline hints.
      model = model.copyWith(
        triageResults: const {},
        issueSummaries: const {},
        summaryLoadingIssues: {1},
      );
      expect(model.view().content, contains('Summarizing…'));

      model = model.copyWith(
        summaryLoadingIssues: const {},
        summaryErrorIssues: {1},
      );
      expect(model.view().content, contains('Summary unavailable'));
    });

    test('IssueSummaryCache round-trips summaries and invalidates on content change', () {
      final tempDir = Directory.systemTemp.createTempSync('foundry_summary_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      const issue = GitHubIssue(
        number: 7,
        title: 'Add retry logic',
        body: 'Retry failed HTTP calls.',
        state: 'OPEN',
      );
      const editedIssue = GitHubIssue(
        number: 7,
        title: 'Add retry logic',
        body: 'Retry failed HTTP calls with jitter.',
        state: 'OPEN',
      );

      final fp = IssueSummaryCache.fingerprintFor(issue);
      expect(IssueSummaryCache.fingerprintFor(editedIssue), isNot(fp));

      final cache = IssueSummaryCache(tempDir.path);
      cache.saveAll({
        7: CachedIssueSummary(
          fingerprint: fp,
          summary: 'Retry transient HTTP errors.',
          updatedAt: DateTime(2026, 12, 31),
        ),
      });

      final loaded = cache.loadAll();
      expect(loaded[7]?.summary, 'Retry transient HTTP errors.');
      expect(loaded[7]?.fingerprint, fp);
    });

    test('RunStore.waitForChange detects atomic run saves', () async {
      final tempDir = await Directory.systemTemp.createTemp('foundry-watch-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final store = RunStore(tempDir.path);
      store.runsDir.createSync(recursive: true);

      final watcher = store.waitForChange();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      store.save(
        FactoryRun(
          runId: 'watch-1',
          repo: 'example/demo',
          issueNumber: 1,
          issueTitle: 'Watched run',
          branch: 'foundry/watch-1',
          baseBranch: 'main',
          worktreePath: '/tmp/wt',
          startedAt: DateTime(2026, 12, 31),
        ),
      );

      final changed = await watcher.timeout(const Duration(seconds: 3));
      expect(changed, isTrue);
    });

    test('RunStore.waitForChange exits promptly when cancelled', () async {
      final tempDir = await Directory.systemTemp.createTemp('foundry-cancel-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final store = RunStore(tempDir.path);
      store.runsDir.createSync(recursive: true);

      final cancel = Completer<void>();
      final watcher = store.waitForChange(cancel: cancel.future);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      cancel.complete();

      final changed = await watcher.timeout(const Duration(seconds: 2));
      expect(changed, isFalse);
    });
  });

  group('FactoryChatAgent run inspection', () {
    test('injects focusedRun context and exposes reason/logs via list_runs and get_run', () async {
      final tempDir = await Directory.systemTemp.createTemp('foundry-chat-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final store = RunStore(tempDir.path);
      final failedRun = FactoryRun(
        runId: 'issue-9-timeout',
        repo: 'example/demo',
        issueNumber: 9,
        issueTitle: 'Investigate slow query',
        branch: 'foundry/issue-9-timeout',
        baseBranch: 'main',
        worktreePath: '/tmp/wt9',
        startedAt: DateTime(2026, 12, 31, 14),
        outcome: RunOutcome.failed,
        currentNode: GraphNode.plan,
        reason: 'TimeoutException after 0:02:00: Future not completed',
        nodeStatuses: {
          GraphNode.issueReview: NodeStatus.passed,
          GraphNode.plan: NodeStatus.failed,
        },
        logs: [
          '[14:00:01] ▶ Plan',
          '[14:02:01] ✗ Error: TimeoutException after 0:02:00: Future not completed',
        ],
      );
      store.save(failedRun);

      final fakeLlm = _ScriptedLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(id: 'c1', name: 'list_runs', arguments: {}),
            ToolCall(
              id: 'c2',
              name: 'get_run',
              arguments: {'run_id': 'issue-9-timeout'},
            ),
          ],
          model: 'fake',
        ),
        const LlmResponse(
          content: 'The run timed out during Plan.',
          model: 'fake',
        ),
      ]);

      final agent = FactoryChatAgent(
        llm: fakeLlm,
        github: MockGitHubClient(),
        runStore: store,
      );

      final reply = await agent.send(
        const [ChatMessage(sender: 'you', text: 'Why did this run fail?')],
        focusedRun: failedRun,
      );

      expect(reply.reply, 'The run timed out during Plan.');
      expect(fakeLlm.capturedMessages.first.first.content, contains('issue-9-timeout'));
      expect(
        fakeLlm.capturedMessages.first.first.content,
        contains('TimeoutException'),
      );

      final toolMessages = fakeLlm.capturedMessages[1]
          .where((m) => m.role == 'tool')
          .map((m) => m.content)
          .toList();
      expect(toolMessages[0], contains('TimeoutException'));
      expect(toolMessages[1], contains('Plan: failed'));
      expect(toolMessages[1], contains('✗ Error: TimeoutException'));
    });

    test('supports retry_run, approve_run, and reject_run tools', () async {
      final tempDir = await Directory.systemTemp.createTemp('foundry-ws-tools-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final store = RunStore(tempDir.path);
      final awaitingRun = FactoryRun(
        runId: 'issue-15-await',
        repo: 'example/demo',
        issueNumber: 15,
        issueTitle: 'Add metrics',
        branch: 'foundry/issue-15',
        baseBranch: 'main',
        worktreePath: '/tmp/wt15',
        startedAt: DateTime(2026, 12, 31, 15),
        outcome: RunOutcome.awaitingApproval,
      );
      store.save(awaitingRun);

      final fakeLlm = _ScriptedLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(
              id: 't1',
              name: 'retry_run',
              arguments: {'run_id': 'issue-15-await'},
            ),
            ToolCall(
              id: 't2',
              name: 'approve_run',
              arguments: {'run_id': 'issue-15-await'},
            ),
          ],
          model: 'fake',
        ),
        const LlmResponse(content: 'Done.', model: 'fake'),
      ]);

      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: fakeLlm,
        github: github,
        repoPath: tempDir.path,
        runStore: store,
      );
      final agent = FactoryChatAgent(
        llm: fakeLlm,
        github: github,
        runStore: store,
        engine: engine,
      );

      final reply = await agent.send(
        const [ChatMessage(sender: 'you', text: 'Retry and approve #15')],
      );

      expect(reply.retryIssueNumber, 15);
      expect(reply.runsMutated, isTrue);
      // Approved runs are auto-pruned from RunStore.
      expect(store.load('issue-15-await'), isNull);
    });

    test('supports stop_run tool and marks running snapshot as held', () async {
      final tempDir = await Directory.systemTemp.createTemp('foundry-stop-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final store = RunStore(tempDir.path);
      final runningRun = FactoryRun(
        runId: 'issue-22-running',
        repo: 'example/demo',
        issueNumber: 22,
        issueTitle: 'Long task',
        branch: 'foundry/issue-22',
        baseBranch: 'main',
        worktreePath: '/tmp/wt22',
        startedAt: DateTime(2026, 12, 31, 16),
        outcome: RunOutcome.running,
      );
      store.save(runningRun);

      final fakeLlm = _ScriptedLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(
              id: 's1',
              name: 'stop_run',
              arguments: {'run_id': 'issue-22-running'},
            ),
          ],
          model: 'fake',
        ),
        const LlmResponse(content: 'Stopped.', model: 'fake'),
      ]);

      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: fakeLlm,
        github: github,
        repoPath: tempDir.path,
        runStore: store,
      );
      final agent = FactoryChatAgent(
        llm: fakeLlm,
        github: github,
        runStore: store,
        engine: engine,
      );

      final reply = await agent.send(
        const [ChatMessage(sender: 'you', text: 'Stop #22')],
      );

      expect(reply.stopRunId, 'issue-22-running');
      expect(reply.runsMutated, isTrue);
      expect(store.load('issue-22-running')?.outcome, RunOutcome.held);
      expect(store.load('issue-22-running')?.reason, 'cancelled-by-user');
    });

    test('supports delete_run tool and removes snapshot from RunStore', () async {
      final tempDir = await Directory.systemTemp.createTemp('foundry-del-');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final store = RunStore(tempDir.path);
      store.save(
        FactoryRun(
          runId: 'issue-30-failed',
          repo: 'example/demo',
          issueNumber: 30,
          issueTitle: 'Old failed run',
          branch: 'foundry/issue-30',
          baseBranch: 'main',
          worktreePath: '/tmp/wt30',
          startedAt: DateTime(2026, 12, 31, 17),
          outcome: RunOutcome.failed,
        ),
      );

      final fakeLlm = _ScriptedLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(
              id: 'd1',
              name: 'delete_run',
              arguments: {'run_id': 'issue-30-failed'},
            ),
          ],
          model: 'fake',
        ),
        const LlmResponse(content: 'Deleted.', model: 'fake'),
      ]);

      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: fakeLlm,
        github: github,
        repoPath: tempDir.path,
        runStore: store,
      );
      final agent = FactoryChatAgent(
        llm: fakeLlm,
        github: github,
        runStore: store,
        engine: engine,
      );

      final reply = await agent.send(
        const [ChatMessage(sender: 'you', text: 'Delete run issue-30-failed')],
      );

      expect(reply.runsMutated, isTrue);
      expect(store.load('issue-30-failed'), isNull);
    });

    test('supports read-only repo inspection and injects focusedTriage context', () async {
      final tempDir = await Directory.systemTemp.createTemp('foundry-investigate-');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      File('${tempDir.path}/README.md').writeAsStringSync('Hello from repo');

      final store = RunStore(tempDir.path);
      const issue = GitHubIssue(
        number: 5,
        title: 'Check README',
        body: 'Verify contents',
        state: 'OPEN',
      );
      const triage = TriageResult(
        issueNumber: 5,
        decision: TriageDecision.accept,
        summary: 'Straightforward docs check.',
        complexity: 'small',
        questions: ['Should it include examples?'],
      );

      final fakeLlm = _ScriptedLlmClient([
        const LlmResponse(
          content: '',
          toolCalls: [
            ToolCall(id: 'f1', name: 'list_files', arguments: {}),
            ToolCall(id: 'f2', name: 'read_file', arguments: {'path': 'README.md'}),
          ],
          model: 'fake',
        ),
        const LlmResponse(content: 'README looks good.', model: 'fake'),
      ]);

      final agent = FactoryChatAgent(
        llm: fakeLlm,
        github: MockGitHubClient(issues: const [issue]),
        runStore: store,
      );

      final reply = await agent.send(
        const [ChatMessage(sender: 'you', text: 'Investigate this issue')],
        focusedIssue: issue,
        focusedTriage: triage,
      );

      expect(reply.reply, 'README looks good.');
      final systemPrompt = fakeLlm.capturedMessages.first.first.content;
      expect(systemPrompt, contains('Straightforward docs check.'));
      expect(systemPrompt, contains('Should it include examples?'));

      final toolMessages = fakeLlm.capturedMessages[1]
          .where((m) => m.role == 'tool')
          .map((m) => m.content)
          .toList();
      expect(toolMessages[0], contains('README.md'));
      expect(toolMessages[1], contains('Hello from repo'));
    });
  });

  group('Settings menu', () {
    test('toggles provider, edits timeout/base URL, and selects a model', () {
      final tempDir = Directory.systemTemp.createTempSync('foundry-settings-');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final configFile = '${tempDir.path}/foundry.yaml';
      File(configFile).writeAsStringSync(
        'repo: example/demo\n'
        'lm_studio:\n'
        '  base_url: http://localhost:1234/v1\n'
        '  # keep this comment\n'
        '  default_model: old-model\n',
      );

      var model = buildModel().copyWith();
      model = FoundryTuiModel(
        engine: model.engine,
        github: model.github,
        mockMode: true,
        configPath: configFile,
        resolvedRepo: 'example/foundry-demo',
      );
      expect(model.currentProvider, LlmProvider.mock);

      // Open Settings with s.
      final (opened, _) = model.update(charKey('s'));
      model = opened as FoundryTuiModel;
      expect(model.showSettings, isTrue);
      expect(model.view().content, contains('SETTINGS — Provider, Models & Roles'));

      // Toggle provider Mock -> LM Studio with p.
      final (switched, loadCmd) = model.update(charKey('p'));
      model = switched as FoundryTuiModel;
      expect(model.currentProvider, LlmProvider.lmStudio);
      expect(model.mockMode, isFalse);
      expect(loadCmd, isNotNull);

      // Move to Timeout row (index 2) and edit it to 300 -> persists to YAML.
      model = model.copyWith(settingsIndex: 2, availableModels: const ['qwen/qwen4-35b-a3b', 'meta/muse-glimmer-1.5']);
      final (editingTimeout, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = editingTimeout as FoundryTuiModel;
      expect(model.settingsEditField, SettingsEditField.timeoutSeconds);
      model = model.copyWith(settingsBuffer: '300');
      final (savedTimeout, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = savedTimeout as FoundryTuiModel;
      expect(model.settingsEditField, SettingsEditField.none);
      expect(model.engine.config.lmStudio.timeoutSeconds, 300);
      expect(model.statusLine, contains('saved'));
      expect(
        FoundryConfig.load(tempDir.path, configPath: configFile)
            .lmStudio
            .timeoutSeconds,
        300,
      );
      expect(File(configFile).readAsStringSync(), contains('# keep this comment'));

      // Move to Merge method row (index 4): default squash -> cycle to merge.
      expect(model.engine.config.mergeMethod, MergeMethod.squash);
      model = model.copyWith(settingsIndex: 4);
      final (cycledMerge, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = cycledMerge as FoundryTuiModel;
      expect(model.engine.config.mergeMethod, MergeMethod.merge);

      // Move to Max concurrent runs row (index 5): default 1 -> cycle to 2.
      expect(model.engine.config.maxConcurrentRuns, 1);
      model = model.copyWith(settingsIndex: 5);
      final (cycledConcurrency, _) =
          model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = cycledConcurrency as FoundryTuiModel;
      expect(model.engine.config.maxConcurrentRuns, 2);

      // Move to Planner role row (index 6 + AgentRole.planner.index).
      final plannerRow = 6 + AgentRole.planner.index;
      model = model.copyWith(settingsIndex: plannerRow);
      final (efforted, _) = model.update(charKey('e'));
      model = efforted as FoundryTuiModel;
      expect(model.engine.config.lmStudio.effortForRole('planner'), 'low');
      final (cycledModel, _) = model.update(charKey('m'));
      model = cycledModel as FoundryTuiModel;
      expect(model.engine.config.lmStudio.modelForRole('planner'), 'qwen/qwen4-35b-a3b');

      // Move to second fetched model (index 6 + roles.length + 1) and select it.
      model = model.copyWith(settingsIndex: 6 + AgentRole.values.length + 1);
      final (picked, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = picked as FoundryTuiModel;
      expect(model.engine.config.lmStudio.defaultModel, 'meta/muse-glimmer-1.5');
      expect(model.view().content, contains('✓ meta/muse-glimmer-1.5'));

      // Verify all settings persisted to foundry.yaml.
      final reloaded = FoundryConfig.load(tempDir.path, configPath: configFile);
      expect(reloaded.provider, LlmProvider.lmStudio);
      expect(reloaded.mergeMethod, MergeMethod.merge);
      expect(reloaded.maxConcurrentRuns, 2);
      expect(reloaded.lmStudio.timeoutSeconds, 300);
      expect(reloaded.lmStudio.defaultModel, 'meta/muse-glimmer-1.5');
      expect(reloaded.lmStudio.effortForRole('planner'), 'low');
      expect(reloaded.lmStudio.modelForRole('planner'), 'qwen/qwen4-35b-a3b');
      expect(File(configFile).readAsStringSync(), contains('# keep this comment'));

      // Close with Esc.
      final (closed, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.escape)));
      model = closed as FoundryTuiModel;
      expect(model.showSettings, isFalse);
    });

    test('renders run status inline in Issues rows without an embedded pane',
        () {
      final run1 = FactoryRun(
        runId: 'run-issue-1',
        repo: 'example/foundry-demo',
        issueNumber: 1,
        issueTitle: 'First issue',
        branch: 'foundry/issue-1',
        baseBranch: 'main',
        worktreePath: '/tmp/wt1',
        startedAt: DateTime(2026, 12, 31, 10),
        outcome: RunOutcome.failed,
        planLoops: 2,
        buildLoops: 1,
        reason: 'tests failed',
        logs: ['issue 1 log line'],
      );
      final run2 = FactoryRun(
        runId: 'run-issue-2',
        repo: 'example/foundry-demo',
        issueNumber: 2,
        issueTitle: 'Second issue',
        branch: 'foundry/issue-2',
        baseBranch: 'main',
        worktreePath: '/tmp/wt2',
        startedAt: DateTime(2026, 12, 31, 11),
        outcome: RunOutcome.approved,
        logs: ['issue 2 approved log'],
      );

      var model = buildModel(
        history: [run1, run2],
        activeView: TuiView.issues,
      );

      // Selected issue #1 has a failed run -> pill, counters, and reason
      // render inline on the row; no embedded pane content is shown.
      final rendered1 = model.view().content;
      expect(rendered1, contains('✗ failed'));
      expect(rendered1, contains('plan 2 · build 1'));
      expect(rendered1, contains('tests failed'));
      expect(rendered1, isNot(contains('RUN FAILED')));
      expect(rendered1, isNot(contains('issue 1 log line')));

      // With chat pane open at tall height, still no embedded pane.
      model = model.copyWith(showChat: true, height: 34, width: 110);
      final renderedSideChat = model.view().content;
      expect(renderedSideChat, contains('AGENT CHAT'));
      expect(renderedSideChat, isNot(contains('RUN FAILED')));
      expect(renderedSideChat, isNot(contains('issue 1 log line')));

      // At very small height with chat pane open, the list still shows the
      // inline pill and no pane content appears.
      model = model.copyWith(height: 16);
      final renderedSmall = model.view().content;
      expect(renderedSmall, contains('AGENT CHAT'));
      expect(renderedSmall, contains('✗ failed'));
      expect(renderedSmall, isNot(contains('RUN FAILED')));

      // Selecting issue #2 (approved run) shows no run row and resets scroll.
      model = model.copyWith(showChat: false, height: 32, logScrollOffset: 4);
      final (movedDown, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.down)));
      model = movedDown as FoundryTuiModel;
      expect(model.selectedIssue?.number, 2);
      expect(model.logScrollOffset, 0);
      final rendered2 = model.view().content;
      expect(rendered2, isNot(contains('RUN APPROVED')));
      expect(rendered2, isNot(contains('issue 2 approved log')));

      // Contextual keys on issue #1: r retries, f restarts.
      final (movedUp, _) = model.update(KeyPressMsg(TeaKey(code: KeyCode.up)));
      model = movedUp as FoundryTuiModel;
      final (retried, retryCmd) = model.update(charKey('r'));
      model = retried as FoundryTuiModel;
      expect(model.activeView, TuiView.issues);
      expect(model.isBusy, isTrue);
      expect(retryCmd, isNotNull);
    });

    test('compacts tool call logs and shows rolling last tool line only while running', () {
      final running = FactoryRun(
        runId: 'run-tools',
        repo: 'example/foundry-demo',
        issueNumber: 1,
        issueTitle: 'First issue',
        branch: 'foundry/1-first-issue',
        baseBranch: 'main',
        worktreePath: '/tmp/wt-tools',
        startedAt: DateTime(2026, 1, 1),
        outcome: RunOutcome.running,
        currentNode: GraphNode.build,
        logs: [
          '[12:00:01] ▶ Build',
          '[12:00:02]   tool: read_file',
          '[12:00:03]   tool: edit_file',
          '[12:00:04]   slice 1/2: core',
          '[12:00:05]   tool: run_command',
        ],
      );

      final model = buildModel(
        activeView: TuiView.issues,
        history: [running],
      ).copyWith(width: 120, height: 44, showChat: true);

      // The list view shows the running pill inline and no pane content.
      final listContent = model.view().content;
      expect(listContent, contains('running'));
      expect(listContent, isNot(contains('RUN RUNNING')));
      expect(listContent, isNot(contains('last tool:')));
      expect(listContent, isNot(contains('▶ Build')));

      // Enter opens the detail view with the compacted log tail.
      final (opened, _) = model.update(
        KeyPressMsg(TeaKey(code: KeyCode.enter)),
      );
      final detailModel = opened as FoundryTuiModel;
      expect(detailModel.runDetailRunId, 'run-tools');
      final content = detailModel.view().content;
      expect(content, contains('RUN RUNNING'));
      expect(content, contains('last tool: run_command (3 calls)'));
      // Tool lines are omitted from the log list itself.
      expect(content, isNot(contains('[12:00:02]')));
      expect(content, isNot(contains('[12:00:03]')));
      expect(content, isNot(contains('[12:00:05]')));
      // Non-tool milestone logs stay visible.
      expect(content, contains('▶ Build'));
      expect(content, contains('slice 1/2: core'));
      // Compact 3-column node grid is used even at tall height (44).
      final plainLines = content
          .split('\n')
          .map((l) => l.replaceAll(RegExp(r'\x1B\[[0-9;]*m'), ''))
          .toList();
      final lastToolIdx =
          plainLines.indexWhere((l) => l.contains('last tool: run_command'));
      final logsHeaderIdx =
          plainLines.indexWhere((l) => l.contains('Recent Logs'));
      expect(lastToolIdx, greaterThan(-1));
      expect(logsHeaderIdx, greaterThan(lastToolIdx));
      expect(
        plainLines.any((l) => l.contains('Scope') && l.contains('Plan Rev')),
        isTrue,
      );
      // Persisted run.logs remain untouched.
      expect(running.logs.length, 5);

      // Single tool call uses singular grammar.
      final oneTool = FactoryRun(
        runId: 'run-one-tool',
        repo: 'example/foundry-demo',
        issueNumber: 1,
        issueTitle: 'First issue',
        branch: 'foundry/1-first-issue',
        baseBranch: 'main',
        worktreePath: '/tmp/wt-one',
        startedAt: DateTime(2026, 1, 2),
        outcome: RunOutcome.running,
        currentNode: GraphNode.build,
        logs: ['[12:00:01]   tool: read_file'],
      );
      final oneToolModel = buildModel(
        activeView: TuiView.issues,
        history: [oneTool],
      ).copyWith(width: 120, height: 44, runDetailRunId: 'run-one-tool');
      expect(oneToolModel.view().content, contains('last tool: read_file (1 call)'));

      // Non-running outcome hides last tool line and still omits tool logs.
      final failed = FactoryRun(
        runId: 'run-failed-tools',
        repo: 'example/foundry-demo',
        issueNumber: 1,
        issueTitle: 'First issue',
        branch: 'foundry/1-first-issue',
        baseBranch: 'main',
        worktreePath: '/tmp/wt-failed',
        startedAt: DateTime(2026, 1, 3),
        outcome: RunOutcome.failed,
        reason: 'verify failed',
        logs: [
          '[12:00:01] ▶ Build',
          '[12:00:02]   tool: read_file',
          '[12:00:03] ✗ Verify failed',
        ],
      );
      final failedModel = buildModel(
        activeView: TuiView.issues,
        history: [failed],
      ).copyWith(width: 120, height: 44, runDetailRunId: 'run-failed-tools');
      final failedContent = failedModel.view().content;
      expect(failedContent, contains('RUN FAILED'));
      expect(failedContent, isNot(contains('last tool:')));
      expect(failedContent, isNot(contains('tool: read_file')));
      expect(failedContent, contains('✗ Verify failed'));
    });

    test('right-aligns plan and build counters in the Run pane header', () {
      const counters = 'plan 2 · build 3';
      const elapsed = '1m';
      const reason = 'waiting on review';

      FactoryRun run({String? reason}) => FactoryRun(
            runId: 'run-header-layout',
            repo: 'example/foundry-demo',
            issueNumber: 1,
            issueTitle: 'First issue',
            branch: 'foundry/issue-1',
            baseBranch: 'main',
            worktreePath: '/tmp/wt-header',
            startedAt: DateTime(2026, 12, 31, 10),
            completedAt: DateTime(2026, 12, 31, 10, 1, 30),
            outcome: RunOutcome.running,
            planLoops: 2,
            buildLoops: 3,
            reason: reason,
          );

      String headerLine(FactoryRun r, int width, int height) {
        final plain = buildModel(history: [r])
            .copyWith(width: width, height: height, runDetailRunId: r.runId)
            .view()
            .content
            .split('\n')
            .map((l) => l.replaceAll(RegExp(r'\x1B\[[0-9;]*m'), ''))
            .toList();
        return plain.firstWhere((l) => l.contains(counters));
      }

      // Normal width: elapsed on the left, gap, counters flush right.
      final normal = headerLine(run(reason: reason), 104, 32);
      expect(normal.length, 104);
      expect(normal, contains('elapsed $elapsed'));
      expect(normal.endsWith(counters), isTrue);
      expect(normal.indexOf(counters), normal.length - counters.length);
      final gapStart = normal.indexOf(elapsed) + elapsed.length;
      expect(normal.substring(gapStart, normal.indexOf(counters)).trim(), isEmpty);
      expect(normal.indexOf(counters) - gapStart, greaterThanOrEqualTo(1));

      // Narrow width: counters stay flush right.
      final narrow = headerLine(run(), 60, 32);
      expect(narrow.length, 60);
      expect(narrow.endsWith(counters), isTrue);
      expect(narrow.indexOf(counters), narrow.length - counters.length);

      // Narrower width where leftPart + counters fall back to inline separator.
      final extreme = headerLine(run(), 30, 32);
      expect(extreme.length, 30);
      expect(extreme, contains(counters));
    });

    test('renders codeReview stage as Review at default, threshold, and fallback widths', () {
      final run = FactoryRun(
        runId: 'run-code-review',
        repo: 'example/foundry-demo',
        issueNumber: 1,
        issueTitle: 'First issue',
        branch: 'foundry/1-first-issue',
        baseBranch: 'main',
        worktreePath: '/tmp/wt-code-review',
        startedAt: DateTime(2026, 1, 1),
        outcome: RunOutcome.running,
        currentNode: GraphNode.codeReview,
        nodeStatuses: {
          GraphNode.issueReview: NodeStatus.passed,
          GraphNode.plan: NodeStatus.passed,
          GraphNode.planReview: NodeStatus.passed,
          GraphNode.build: NodeStatus.passed,
          GraphNode.verify: NodeStatus.passed,
          GraphNode.codeReview: NodeStatus.running,
          GraphNode.openPr: NodeStatus.pending,
          GraphNode.prReview: NodeStatus.pending,
          GraphNode.awaitApproval: NodeStatus.pending,
        },
      );

      String plainContent(FoundryTuiModel model) => model
          .copyWith(runDetailRunId: run.runId)
          .view()
          .content
          .split('\n')
          .map((l) => l.replaceAll(RegExp(r'\x1B\[[0-9;]*m'), ''))
          .join('\n');

      // No standalone 'Rev' stage label: 'Rev' may only appear as part of
      // the unchanged 'Plan Rev' / 'PR Rev' abbreviations.
      void expectNoStandaloneRev(String plain) {
        final withoutAbbreviations = plain
            .replaceAll('Plan Rev', '')
            .replaceAll('PR Rev', '');
        expect(RegExp(r'\bRev\b').hasMatch(withoutAbbreviations), isFalse);
        // 'Code Review' (fallback full label) must not trip this: the
        // standalone 'Code Rev' abbreviation is followed by a boundary.
        expect(RegExp(r'Code Rev\b').hasMatch(plain), isFalse);
      }

      void expectGridLabels(String plain) {
        final lines = plain.split('\n');
        for (final label in [
          'Scope',
          'Plan Rev',
          'Build',
          'Verify',
          'Review',
          'Open PR',
          'PR Rev',
          'Approval',
        ]) {
          expect(plain, contains(label));
        }
        final gridLines = lines
            .where((l) =>
                l.contains('Scope') ||
                l.contains('Verify') ||
                l.contains('Approval'))
            .toList();
        expect(gridLines, hasLength(3));
        expect(gridLines[0], contains('Scope'));
        expect(gridLines[0], contains('Plan'));
        expect(gridLines[0], contains('Plan Rev'));
        expect(gridLines[1], contains('Build'));
        expect(gridLines[1], contains('Verify'));
        expect(gridLines[1], contains('Review'));
        expect(gridLines[2], contains('Open PR'));
        expect(gridLines[2], contains('PR Rev'));
        expect(gridLines[2], contains('Approval'));
        for (final line in gridLines) {
          expect(line, isNot(contains('...')));
        }
        expectNoStandaloneRev(plain);
      }

      // Default width (104): 3-column grid, well above the 46 threshold.
      final defaultPlain = plainContent(
        buildModel(history: [run]).copyWith(width: 104, height: 44),
      );
      expectGridLabels(defaultPlain);

      // Exactly at the threshold (46): 15-char columns still fit every
      // label, including 'Review' (shorter than the old 'Code Rev'), so
      // the existing threshold needs no change.
      final thresholdPlain = plainContent(
        buildModel(history: [run]).copyWith(width: 46, height: 44),
      );
      expectGridLabels(thresholdPlain);

      // Below the threshold (45): one node per line using full labels, so
      // codeReview renders as 'Code Review' and 'Review' stays fully visible.
      final fallbackPlain = plainContent(
        buildModel(history: [run]).copyWith(width: 45, height: 44),
      );
      for (final label in [
        'Issue Review',
        'Plan',
        'Plan Review',
        'Build',
        'Verify',
        'Code Review',
        'Open PR',
        'PR Review',
        'Awaiting Approval',
      ]) {
        expect(fallbackPlain, contains(label));
      }
      final codeReviewLine =
          fallbackPlain.split('\n').firstWhere((l) => l.contains('Code Review'));
      expect(codeReviewLine, isNot(contains('Verify')));
      expect(codeReviewLine, isNot(contains('Open PR')));
      expect(codeReviewLine, isNot(contains('...')));
      expectNoStandaloneRev(fallbackPlain);
    });

    test('scrolls Agent Chat with Up/Down and PgUp/PgDn, clamps, and resets on send or /clear', () {
      final messages = [
        for (var i = 1; i <= 25; i++)
          ChatMessage(sender: i.isOdd ? 'you' : 'agent', text: 'Message $i'),
      ];
      var model = buildModel().copyWith(
        width: 104,
        height: 24,
        showChat: true,
        chatFocused: true,
        chatMessages: messages,
      );

      // Initially pinned to the bottom, showing the latest message without an ↑ badge.
      final initialView = model.view().content;
      expect(initialView, contains('Message 25'));
      expect(initialView, isNot(contains('· ↑')));
      expect(initialView, contains('↑/↓ PgUp/PgDn scroll'));

      // Up scrolls 1 line up.
      model = model.update(KeyPressMsg(TeaKey(code: KeyCode.up))).$1
          as FoundryTuiModel;
      expect(model.chatScrollOffset, 1);
      expect(model.view().content, contains('AGENT CHAT · #1 · ↑1'));

      // PgUp scrolls 4 lines up.
      model = model.update(KeyPressMsg(TeaKey(code: KeyCode.pageUp))).$1
          as FoundryTuiModel;
      expect(model.chatScrollOffset, 5);
      expect(model.view().content, contains('AGENT CHAT · #1 · ↑5'));

      // Down scrolls 1 line down.
      model = model.update(KeyPressMsg(TeaKey(code: KeyCode.down))).$1
          as FoundryTuiModel;
      expect(model.chatScrollOffset, 4);

      // PgDn scrolls 4 lines down and clamps at 0.
      model = model.update(KeyPressMsg(TeaKey(code: KeyCode.pageDown))).$1
          as FoundryTuiModel;
      expect(model.chatScrollOffset, 0);
      model = model.update(KeyPressMsg(TeaKey(code: KeyCode.down))).$1
          as FoundryTuiModel;
      expect(model.chatScrollOffset, 0);

      // Scrolling way up clamps at maxOffset so a single Down responds immediately.
      for (var i = 0; i < 40; i++) {
        model = model.update(KeyPressMsg(TeaKey(code: KeyCode.pageUp))).$1
            as FoundryTuiModel;
      }
      final maxOffset = model.chatScrollOffset;
      expect(maxOffset, greaterThan(0));
      expect(model.view().content, contains('Message 1'));
      model = model.update(KeyPressMsg(TeaKey(code: KeyCode.down))).$1
          as FoundryTuiModel;
      expect(model.chatScrollOffset, maxOffset - 1);

      // Sending a message snaps back to the bottom.
      model = model.copyWith(chatInput: 'hello');
      model = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter))).$1
          as FoundryTuiModel;
      expect(model.chatScrollOffset, 0);

      // /clear resets scroll offset as well.
      model = model.copyWith(chatScrollOffset: 6, chatInput: '/clear');
      model = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter))).$1
          as FoundryTuiModel;
      expect(model.chatScrollOffset, 0);
      expect(model.chatMessages, isEmpty);
    });

    test('preserves reading position when an agent reply arrives while scrolled up', () async {
      final completer = Completer<LlmResponse>();
      final tempDir = Directory.systemTemp.createTempSync('foundry_tui_scroll_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final github = MockGitHubClient();
      final engine = AgentGraphEngine(
        config: const FoundryConfig(),
        llm: _DeferredLlmClient(completer.future),
        github: github,
        repoPath: tempDir.path,
        dryRun: true,
      );
      var model = FoundryTuiModel(
        engine: engine,
        github: github,
        mockMode: true,
        width: 104,
        height: 24,
        showChat: true,
        chatFocused: true,
        chatMessages: [
          for (var i = 1; i <= 25; i++)
            ChatMessage(sender: i.isOdd ? 'you' : 'agent', text: 'Message $i'),
        ],
        chatInput: 'question',
        resolvedRepo: 'example/foundry-demo',
      );

      // Send a message (resets offset to 0, starts pending reply).
      final (sentModel, cmd) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = sentModel as FoundryTuiModel;
      expect(model.chatBusy, isTrue);
      expect(cmd, isNotNull);

      // Scroll up while waiting for the reply.
      for (var i = 0; i < 6; i++) {
        model = model.update(KeyPressMsg(TeaKey(code: KeyCode.pageUp))).$1
            as FoundryTuiModel;
      }
      final offsetBefore = model.chatScrollOffset;
      expect(offsetBefore, greaterThan(0));
      final viewBefore = model.view().content;
      expect(viewBefore, contains('Message 15'));

      // Complete the agent reply and deliver its message.
      completer.complete(const LlmResponse(content: 'Reply line one\nReply line two'));
      final replyMsg = await _firstMatchingMsg(cmd!);
      final (afterReply, _) = model.update(replyMsg);
      model = afterReply as FoundryTuiModel;
      expect(model.chatBusy, isFalse);
      expect(model.chatScrollOffset, greaterThan(offsetBefore));
      expect(model.view().content, contains('Message 15'));
    });

    test('Issues footer shows x dequeue for queued and x stop for running', () {
      FactoryRun runFor(int issue, RunOutcome outcome) => FactoryRun(
            runId: 'issue-$issue-$outcome',
            repo: 'example/foundry-demo',
            issueNumber: issue,
            issueTitle: 'Issue $issue',
            branch: 'foundry/issue-$issue',
            baseBranch: 'main',
            worktreePath: '',
            startedAt: DateTime(2026, 12, 31),
            outcome: outcome,
          );

      final queued = buildModel(history: [runFor(1, RunOutcome.queued)]);
      expect(queued.selectedIssueRun?.outcome, RunOutcome.queued);
      expect(queued.view().content, contains('x dequeue'));
      expect(queued.view().content, isNot(contains('x stop')));

      final running = buildModel(history: [runFor(1, RunOutcome.running)]);
      expect(running.selectedIssueRun?.outcome, RunOutcome.running);
      expect(running.view().content, contains('x stop'));
      expect(running.view().content, isNot(contains('x dequeue')));
    });

    test('closed-runs footer shows x dequeue for a queued focused run', () {
      final queued = FactoryRun(
        runId: 'issue-42-queued',
        repo: 'example/foundry-demo',
        issueNumber: 42,
        issueTitle: 'Add retry logic',
        branch: 'foundry/issue-42',
        baseBranch: 'main',
        worktreePath: '/tmp/wt42',
        startedAt: DateTime(2026, 12, 31),
        outcome: RunOutcome.queued,
      );
      final model = buildModel(
        history: [queued],
        showClosedRuns: true,
      );
      expect(model.focusedRun?.runId, 'issue-42-queued');
      expect(model.view().content, contains('x dequeue'));
      expect(model.view().content, isNot(contains('x stop')));
    });

    test('x dequeues a queued closed-runs run and refreshes history', () {
      final queued = FactoryRun(
        runId: 'issue-42-queued',
        repo: 'example/foundry-demo',
        issueNumber: 42,
        issueTitle: 'Add retry logic',
        branch: 'foundry/issue-42',
        baseBranch: 'main',
        worktreePath: '/tmp/wt42',
        startedAt: DateTime(2026, 12, 31),
        outcome: RunOutcome.queued,
      );
      final built = buildPersistedModel(
        history: [queued],
        showClosedRuns: true,
      );
      var model = built.model;
      expect(model.focusedRun?.runId, 'issue-42-queued');

      final (updated, cmd) = model.update(charKey('x'));
      model = updated as FoundryTuiModel;
      expect(cmd, isNull);
      expect(model.statusLine, contains('Dequeued #42.'));
      expect(model.historyRuns.map((r) => r.runId), isNot(contains('issue-42-queued')));
      expect(built.engine.runStore.load('issue-42-queued'), isNull);
      expect(
        built.engine.runStore.listAll().any((r) => r.outcome == RunOutcome.held),
        isFalse,
      );
      expect(model.focusedRun, isNull);
    });

    test('x dequeues a queued run from the Issues screen', () {
      final queued = FactoryRun(
        runId: 'issue-1-queued',
        repo: 'example/foundry-demo',
        issueNumber: 1,
        issueTitle: 'First issue',
        branch: 'foundry/issue-1',
        baseBranch: 'main',
        worktreePath: '',
        startedAt: DateTime(2026, 12, 31),
        outcome: RunOutcome.queued,
      );
      final built = buildPersistedModel(history: [queued]);
      var model = built.model;
      expect(model.selectedIssueRun?.runId, 'issue-1-queued');

      final (updated, cmd) = model.update(charKey('x'));
      model = updated as FoundryTuiModel;
      expect(cmd, isNull);
      expect(model.statusLine, contains('Dequeued #1.'));
      expect(model.historyRuns, isEmpty);
      expect(built.engine.runStore.load('issue-1-queued'), isNull);
      expect(
        built.engine.runStore.listAll().any((r) => r.outcome == RunOutcome.held),
        isFalse,
      );
    });

    test('x on a running closed-runs run stops via cancel, not dequeue', () {
      final running = FactoryRun(
        runId: 'issue-42-running',
        repo: 'example/foundry-demo',
        issueNumber: 42,
        issueTitle: 'Add retry logic',
        branch: 'foundry/issue-42',
        baseBranch: 'main',
        worktreePath: '/tmp/wt42',
        startedAt: DateTime(2026, 12, 31),
        outcome: RunOutcome.running,
      );
      final built = buildPersistedModel(
        history: [running],
        showClosedRuns: true,
      );
      final token = RunCancelToken();
      var model = built.model.copyWith(
        isBusy: true,
        activeRun: running,
        activeRunCancelToken: token,
      );

      final (updated, _) = model.update(charKey('x'));
      model = updated as FoundryTuiModel;
      expect(token.isCancelled, isTrue);
      expect(model.statusLine, contains('Stopped #42'));
      expect(model.statusLine, isNot(contains('Dequeued')));
      // stopRun mutates the in-memory run (dryRun skips re-persisting) and
      // the snapshot is not deleted by the stop path.
      expect(running.outcome, RunOutcome.held);
      expect(running.reason, 'cancelled-by-user');
      expect(built.engine.runStore.load('issue-42-running'), isNotNull);
    });

    test('x on a running Issues-screen run stops via scheduler cancel token', () {
      final built = buildPersistedModel(
        config: const FoundryConfig(maxConcurrentRuns: 1),
      );
      final scheduler = built.scheduler;
      final first = scheduler.enqueue(
        const GitHubIssue(
          number: 1,
          title: 'First issue',
          body: 'Body 1',
          state: 'OPEN',
        ),
      );
      expect(first.wasStarted, isTrue);
      final token = first.cancelToken!;
      var model = built.model.copyWith(
        isBusy: true,
        activeRun: first.run,
        activeRunCancelToken: token,
        historyRuns: [first.run],
      );

      final (updated, _) = model.update(charKey('x'));
      model = updated as FoundryTuiModel;
      expect(token.isCancelled, isTrue);
      expect(model.statusLine, contains('Stopped #1'));
      expect(model.statusLine, isNot(contains('Dequeued')));
      expect(built.engine.runStore.load(first.run.runId)?.outcome,
          RunOutcome.running);
    });

    test('AC-1: pendingChatMessages defaults to empty and is preserved/updated via copyWith', () {
      final model = buildModel();
      expect(model.pendingChatMessages, isEmpty);

      final queued = model.copyWith(pendingChatMessages: const ['a', 'b']);
      expect(queued.pendingChatMessages, ['a', 'b']);

      // copyWith without the argument preserves the queue.
      expect(queued.copyWith(chatInput: 'x').pendingChatMessages, ['a', 'b']);
      // copyWith with a new value replaces it.
      expect(
        queued.copyWith(pendingChatMessages: const ['c']).pendingChatMessages,
        ['c'],
      );
    });

    test('AC-2: Enter while busy queues FIFO, clears input, keeps busy, null command', () {
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatBusy: true,
        chatRequestId: 3,
        chatMessages: const [ChatMessage(sender: 'you', text: 'first')],
        chatInput: 'second',
      );

      final (queued1, cmd1) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = queued1 as FoundryTuiModel;
      expect(model.chatInput, isEmpty);
      expect(model.pendingChatMessages, ['second']);
      expect(model.chatMessages, hasLength(1));
      expect(model.chatBusy, isTrue);
      expect(cmd1, isNull);
      expect(model.statusLine, 'Queued message (1 waiting).');

      model = model.copyWith(chatInput: 'third');
      final (queued2, cmd2) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = queued2 as FoundryTuiModel;
      expect(model.pendingChatMessages, ['second', 'third']);
      expect(model.chatMessages, hasLength(1));
      expect(model.chatBusy, isTrue);
      expect(cmd2, isNull);
      expect(model.statusLine, 'Queued message (2 waiting).');
    });

    test('AC-3: Enter on empty or whitespace-only text while busy is a no-op', () {
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatBusy: true,
        chatRequestId: 2,
        pendingChatMessages: const ['queued-one'],
        chatInput: '   ',
      );

      final (afterSpace, cmdSpace) =
          model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = afterSpace as FoundryTuiModel;
      expect(model.pendingChatMessages, ['queued-one']);
      expect(model.chatInput, '   ');
      expect(model.chatBusy, isTrue);
      expect(cmdSpace, isNull);

      model = model.copyWith(chatInput: '');
      final (afterEmpty, cmdEmpty) =
          model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = afterEmpty as FoundryTuiModel;
      expect(model.pendingChatMessages, ['queued-one']);
      expect(model.chatInput, isEmpty);
      expect(model.chatBusy, isTrue);
      expect(cmdEmpty, isNull);
    });

    test('AC-4: queued messages render with a queued indicator in FIFO order, not as You:', () {
      final model = buildModel().copyWith(
        width: 104,
        height: 32,
        showChat: true,
        chatFocused: true,
        chatMessages: const [ChatMessage(sender: 'you', text: 'sent-one')],
        pendingChatMessages: const ['queued-one', 'queued-two'],
      );
      final ansi = RegExp(r'\x1b\[[0-9;]*m');
      final content = model.view().content.replaceAll(ansi, '');
      final firstIdx = content.indexOf('queued: queued-one');
      final secondIdx = content.indexOf('queued: queued-two');
      expect(firstIdx, greaterThanOrEqualTo(0));
      expect(secondIdx, greaterThan(firstIdx));
      // Queued texts must not be presented as sent messages: the only `You:`
      // label in the chat pane belongs to the sent message, and no `You:`
      // line is followed by a queued text.
      final chatLines = content
          .split('\n')
          .map((l) => l.split(' │ ').last.trimRight())
          .toList();
      final youIdx = chatLines.indexOf('You:');
      expect(youIdx, greaterThanOrEqualTo(0));
      expect(chatLines[youIdx + 1], 'sent-one');
      expect(chatLines, isNot(contains('queued-one')));
      expect(chatLines, isNot(contains('queued-two')));

      final emptyQueue = buildModel().copyWith(
        width: 104,
        height: 32,
        showChat: true,
        chatFocused: true,
      );
      expect(emptyQueue.view().content, isNot(contains('queued:')));
    });

    test('AC-5: active reply dequeues head, dispatches it, and idles on empty queue', () async {
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatBusy: true,
        chatRequestId: 5,
        chatScrollOffset: 4,
        chatMessages: const [ChatMessage(sender: 'you', text: 'first')],
        pendingChatMessages: const ['second'],
      );

      final (afterReply, cmd) = model.update(
        const ChatReplyMsg(ChatReply(reply: 'reply-one'), requestId: 5),
      );
      model = afterReply as FoundryTuiModel;
      expect(model.chatMessages, hasLength(3));
      expect(model.chatMessages[1].sender, 'agent');
      expect(model.chatMessages[1].text, 'reply-one');
      expect(model.chatMessages[2].sender, 'you');
      expect(model.chatMessages[2].text, 'second');
      expect(model.pendingChatMessages, isEmpty);
      expect(model.chatScrollOffset, 0);
      expect(model.chatRequestId, 6);
      expect(model.chatBusy, isTrue);
      expect(cmd, isNotNull);

      // The dispatched command carries the updated history (mock echoes last).
      final replyMsg = await _firstMatchingMsg(cmd!);
      expect(replyMsg, isA<ChatReplyMsg>());
      expect((replyMsg as ChatReplyMsg).requestId, 6);
      expect(replyMsg.reply.reply, contains('Got "second"'));

      // Completing the drained dispatch with an empty queue idles.
      final (idle, idleCmd) = model.update(
        ChatReplyMsg(const ChatReply(reply: 'reply-two'), requestId: model.chatRequestId),
      );
      model = idle as FoundryTuiModel;
      expect(model.chatBusy, isFalse);
      expect(model.chatMessages.last.sender, 'agent');
      expect(model.chatMessages.last.text, 'reply-two');
      expect(idleCmd, isNull);
    });

    test('AC-6: active error appends error before dequeued message and dispatches next', () async {
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatBusy: true,
        chatRequestId: 7,
        chatMessages: const [ChatMessage(sender: 'you', text: 'first')],
        pendingChatMessages: const ['second', 'third'],
      );

      final (afterError, cmd) = model.update(
        const ChatErrorMsg('boom', requestId: 7),
      );
      model = afterError as FoundryTuiModel;
      expect(model.chatMessages, hasLength(3));
      expect(model.chatMessages[1].text, 'Error: boom');
      expect(model.chatMessages[2].sender, 'you');
      expect(model.chatMessages[2].text, 'second');
      expect(model.pendingChatMessages, ['third']);
      expect(model.chatBusy, isTrue);
      expect(cmd, isNotNull);

      final replyMsg = await _firstMatchingMsg(cmd!);
      expect((replyMsg as ChatReplyMsg).requestId, 8);
      expect(replyMsg.reply.reply, contains('Got "second"'));

      // Completing the 'second' dispatch dequeues 'third' and stays busy.
      final (afterSecond, cmd2) = model.update(
        ChatReplyMsg(const ChatReply(reply: 'reply-two'), requestId: model.chatRequestId),
      );
      model = afterSecond as FoundryTuiModel;
      expect(model.chatMessages.last.sender, 'you');
      expect(model.chatMessages.last.text, 'third');
      expect(model.pendingChatMessages, isEmpty);
      expect(model.chatBusy, isTrue);
      expect(cmd2, isNotNull);
      final thirdDispatch = await _firstMatchingMsg(cmd2!);
      expect((thirdDispatch as ChatReplyMsg).reply.reply, contains('Got "third"'));

      // Final completion with an empty queue idles.
      final (idle, idleCmd) = model.update(
        ChatReplyMsg(const ChatReply(reply: 'done'), requestId: model.chatRequestId),
      );
      model = idle as FoundryTuiModel;
      expect(model.chatBusy, isFalse);
      expect(idleCmd, isNull);
    });

    test('AC-7: two queued messages dispatch one each in FIFO order, busy until final completion', () async {
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatBusy: true,
        chatRequestId: 1,
        chatMessages: const [ChatMessage(sender: 'you', text: 'first')],
        pendingChatMessages: const ['second', 'third'],
      );

      final (afterFirst, cmd1) = model.update(
        const ChatReplyMsg(ChatReply(reply: 'reply-one'), requestId: 1),
      );
      model = afterFirst as FoundryTuiModel;
      expect(model.chatMessages.last.sender, 'you');
      expect(model.chatMessages.last.text, 'second');
      expect(model.pendingChatMessages, ['third']);
      expect(model.chatBusy, isTrue);
      expect(cmd1, isNotNull);
      final firstDispatch = await _firstMatchingMsg(cmd1!);
      expect((firstDispatch as ChatReplyMsg).reply.reply, contains('Got "second"'));

      final (afterSecond, cmd2) = model.update(
        ChatReplyMsg(const ChatReply(reply: 'reply-two'), requestId: model.chatRequestId),
      );
      model = afterSecond as FoundryTuiModel;
      expect(model.chatMessages.last.sender, 'you');
      expect(model.chatMessages.last.text, 'third');
      expect(model.pendingChatMessages, isEmpty);
      expect(model.chatBusy, isTrue);
      expect(cmd2, isNotNull);
      final secondDispatch = await _firstMatchingMsg(cmd2!);
      expect((secondDispatch as ChatReplyMsg).reply.reply, contains('Got "third"'));

      final (idle, idleCmd) = model.update(
        ChatReplyMsg(const ChatReply(reply: 'reply-three'), requestId: model.chatRequestId),
      );
      model = idle as FoundryTuiModel;
      expect(model.chatBusy, isFalse);
      expect(idleCmd, isNull);
      // No skipping or duplication: each text appears exactly once as a sent message.
      final sentTexts = model.chatMessages
          .where((m) => m.sender == 'you')
          .map((m) => m.text)
          .toList();
      expect(sentTexts, ['first', 'second', 'third']);
    });

    test('AC-8: stale requestId completions do not dequeue, append, or dispatch', () {
      final model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatBusy: true,
        chatRequestId: 9,
        chatMessages: const [ChatMessage(sender: 'you', text: 'first')],
        pendingChatMessages: const ['second'],
      );

      final (afterReply, replyCmd) = model.update(
        const ChatReplyMsg(ChatReply(reply: 'stale'), requestId: 8),
      );
      final staleReply = afterReply as FoundryTuiModel;
      expect(staleReply.chatMessages, hasLength(1));
      expect(staleReply.pendingChatMessages, ['second']);
      expect(staleReply.chatBusy, isTrue);
      expect(staleReply.chatRequestId, 9);
      expect(replyCmd, isNull);

      final (afterError, errorCmd) = model.update(
        const ChatErrorMsg('stale error', requestId: 10),
      );
      final staleError = afterError as FoundryTuiModel;
      expect(staleError.chatMessages, hasLength(1));
      expect(staleError.pendingChatMessages, ['second']);
      expect(staleError.chatBusy, isTrue);
      expect(staleError.chatRequestId, 9);
      expect(errorCmd, isNull);
    });

    test('AC-9: /clear while busy clears history and queue, keeps busy/id, then idles', () {
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatBusy: true,
        chatRequestId: 4,
        chatMessages: const [ChatMessage(sender: 'you', text: 'first')],
        pendingChatMessages: const ['second'],
        chatInput: '/clear',
      );

      final (cleared, cmd) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = cleared as FoundryTuiModel;
      expect(model.chatMessages, isEmpty);
      expect(model.pendingChatMessages, isEmpty);
      expect(model.chatInput, isEmpty);
      expect(model.chatBusy, isTrue);
      expect(model.chatRequestId, 4);
      expect(cmd, isNull);

      final (idle, idleCmd) = model.update(
        const ChatReplyMsg(ChatReply(reply: 'late reply'), requestId: 4),
      );
      model = idle as FoundryTuiModel;
      expect(model.chatBusy, isFalse);
      expect(model.chatMessages, hasLength(1));
      expect(idleCmd, isNull);
    });

    test('AC-10: Esc while busy preserves queue; next Enter drains head first', () async {
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatBusy: true,
        chatRequestId: 2,
        chatMessages: const [ChatMessage(sender: 'you', text: 'first')],
        pendingChatMessages: const ['second', 'third'],
      );

      final (cancelled, escCmd) =
          model.update(KeyPressMsg(TeaKey(code: KeyCode.escape)));
      model = cancelled as FoundryTuiModel;
      expect(model.chatMessages, hasLength(1));
      expect(model.pendingChatMessages, ['second', 'third']);
      expect(model.chatBusy, isFalse);
      expect(model.chatFocused, isFalse);
      expect(model.showChat, isFalse);
      expect(escCmd, isNull);

      // Reopen and send: the queue head goes first, new text queues behind.
      model = model.copyWith(showChat: true, chatFocused: true, chatInput: 'fourth');
      final (sent, cmd) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = sent as FoundryTuiModel;
      expect(model.chatMessages.last.sender, 'you');
      expect(model.chatMessages.last.text, 'second');
      expect(model.pendingChatMessages, ['third', 'fourth']);
      expect(model.chatInput, isEmpty);
      expect(model.chatBusy, isTrue);
      expect(cmd, isNotNull);
      final dispatch = await _firstMatchingMsg(cmd!);
      expect((dispatch as ChatReplyMsg).reply.reply, contains('Got "second"'));
    });

    test('AC-11: direct send when not busy and queue empty is unchanged', () {
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatBusy: false,
        chatInput: 'hello',
      );

      final (sent, cmd) = model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
      model = sent as FoundryTuiModel;
      expect(model.chatMessages.last.sender, 'you');
      expect(model.chatMessages.last.text, 'hello');
      expect(model.chatInput, isEmpty);
      expect(model.chatBusy, isTrue);
      expect(model.pendingChatMessages, isEmpty);
      expect(cmd, isNotNull);
    });

    test('wheel/trackpad events do not move Issues selection at any boundary', () {
      const threeIssues = [
        GitHubIssue(
          number: 1,
          title: 'First issue',
          body: 'Body 1',
          state: 'OPEN',
        ),
        GitHubIssue(
          number: 2,
          title: 'Second issue',
          body: 'Body 2',
          state: 'OPEN',
        ),
        GitHubIssue(
          number: 3,
          title: 'Third issue',
          body: 'Body 3',
          state: 'OPEN',
        ),
      ];
      var model = buildModel(issues: threeIssues);

      // Top boundary: repeated wheel up/down (and horizontal trackpad
      // tilts) leave the first issue selected.
      for (var i = 0; i < 3; i++) {
        for (final button in MouseButton.values.where(
          (b) => b.name.startsWith('wheel'),
        )) {
          final (next, cmd) = model.update(wheelKey(button));
          model = next as FoundryTuiModel;
          expect(model.selectedIndex, 0, reason: '$button at top');
          expect(model.selectedIssue?.number, 1, reason: '$button at top');
          expect(cmd, isNull, reason: '$button at top');
        }
      }

      // Middle: wheel events in either direction do not move selection.
      model = model.copyWith(selectedIndex: 1);
      for (var i = 0; i < 3; i++) {
        final (up, _) = model.update(wheelKey(MouseButton.wheelUp));
        model = up as FoundryTuiModel;
        expect(model.selectedIndex, 1);
        expect(model.selectedIssue?.number, 2);
        final (down, _) = model.update(wheelKey(MouseButton.wheelDown));
        model = down as FoundryTuiModel;
        expect(model.selectedIndex, 1);
        expect(model.selectedIssue?.number, 2);
      }

      // Bottom boundary: repeated wheel down/up leave the last issue selected.
      model = model.copyWith(selectedIndex: 2);
      for (var i = 0; i < 3; i++) {
        final (down, _) = model.update(wheelKey(MouseButton.wheelDown));
        model = down as FoundryTuiModel;
        expect(model.selectedIndex, 2);
        expect(model.selectedIssue?.number, 3);
        final (up, _) = model.update(wheelKey(MouseButton.wheelUp));
        model = up as FoundryTuiModel;
        expect(model.selectedIndex, 2);
        expect(model.selectedIssue?.number, 3);
      }
    });

    test('keyboard navigation still moves Issues selection by one and clamps', () {
      var model = buildModel().copyWith(selectedIndex: 0);

      // Up at the top clamps; down/j move by one; j at the bottom clamps.
      model = model.update(KeyPressMsg(TeaKey(code: KeyCode.up))).$1
          as FoundryTuiModel;
      expect(model.selectedIndex, 0);
      model = model.update(KeyPressMsg(TeaKey(code: KeyCode.down))).$1
          as FoundryTuiModel;
      expect(model.selectedIndex, 1);
      expect(model.selectedIssue?.number, 2);
      model = model.update(charKey('j')).$1 as FoundryTuiModel;
      expect(model.selectedIndex, 1);
      model = model.update(charKey('k')).$1 as FoundryTuiModel;
      expect(model.selectedIndex, 0);
      model = model.update(charKey('k')).$1 as FoundryTuiModel;
      expect(model.selectedIndex, 0);
    });

    test('wheel events do not leak into Issues selection when chat is focused or a modal is open', () {
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        selectedIndex: 1,
      );
      for (final button in [MouseButton.wheelUp, MouseButton.wheelDown]) {
        final (next, _) = model.update(wheelKey(button));
        model = next as FoundryTuiModel;
        expect(model.selectedIndex, 1, reason: 'chat focused, $button');
        expect(model.selectedIssue?.number, 2);
      }

      // Help modal open.
      model = buildModel().copyWith(showHelp: true, selectedIndex: 1);
      final (helpNext, _) = model.update(wheelKey(MouseButton.wheelDown));
      expect((helpNext as FoundryTuiModel).selectedIndex, 1);

      // Settings modal open.
      model = buildModel().copyWith(showSettings: true, selectedIndex: 1);
      final (settingsNext, _) = model.update(wheelKey(MouseButton.wheelUp));
      expect((settingsNext as FoundryTuiModel).selectedIndex, 1);

      // Issue form open.
      model = buildModel().copyWith(
        issueFormMode: IssueFormMode.createTitle,
        selectedIndex: 1,
      );
      final (formNext, _) = model.update(wheelKey(MouseButton.wheelDown));
      expect((formNext as FoundryTuiModel).selectedIndex, 1);

      // Chat view: wheel must not move the Issues selection either.
      model = buildModel(activeView: TuiView.chat).copyWith(selectedIndex: 1);
      final (chatViewNext, _) = model.update(wheelKey(MouseButton.wheelDown));
      expect((chatViewNext as FoundryTuiModel).selectedIndex, 1);

      // Closed-runs surface: wheel must not move the closed-run selection.
      final closedRun = FactoryRun(
        runId: 'issue-999-failed',
        repo: 'example/foundry-demo',
        issueNumber: 999,
        issueTitle: 'Closed issue',
        branch: 'foundry/issue-999',
        baseBranch: 'main',
        worktreePath: '/tmp/wt999',
        startedAt: DateTime(2026, 12, 31, 12),
        outcome: RunOutcome.failed,
      );
      final closedModel = buildModel(history: [closedRun]).copyWith(
        showClosedRuns: true,
        closedRunIndex: 0,
      );
      final (closedNext, _) = closedModel.update(wheelKey(MouseButton.wheelDown));
      final closedAfter = closedNext as FoundryTuiModel;
      expect(closedAfter.closedRunIndex, 0);
      expect(closedAfter.selectedIndex, 0);
    });

    test('wheel events do not scroll run logs or Agent Chat', () {
      var model = buildModel().copyWith(logScrollOffset: 4);
      final (logNext, _) = model.update(wheelKey(MouseButton.wheelDown));
      model = logNext as FoundryTuiModel;
      expect(model.logScrollOffset, 4);
      expect(model.selectedIndex, 0);

      final messages = [
        for (var i = 1; i <= 25; i++)
          ChatMessage(sender: i.isOdd ? 'you' : 'agent', text: 'Message $i'),
      ];
      var chatModel = buildModel().copyWith(
        width: 104,
        height: 24,
        showChat: true,
        chatFocused: true,
        chatMessages: messages,
        chatScrollOffset: 3,
      );
      final (chatNext, _) = chatModel.update(wheelKey(MouseButton.wheelUp));
      chatModel = chatNext as FoundryTuiModel;
      expect(chatModel.chatScrollOffset, 3);
      expect(chatModel.selectedIndex, 0);
    });

    test(
        'raw SGR wheel bytes through a real Program do not move Issues '
        'selection, while raw arrow bytes do', () async {
      // End-to-end proof of the delivery mechanism (AC-1/AC-5): this drives
      // the same Program options runFoundryTui uses (withAltScreen +
      // withMouseCellMotion) with the raw bytes a terminal sends, instead of
      // constructing MouseWheelMsg directly. dart_tui 3.7.1's input decoder
      // turns SGR wheel reports (cb 64/65/66/67, i.e. the 64 bit set) into
      // MouseWheelMsg, and FoundryTuiModel.update swallows them; legacy
      // arrow bytes (\x1b[A / \x1b[B) still decode to KeyPressMsg up/down.
      // The output sink is captured so the test can also assert the program
      // actually asked the terminal for mouse reporting (?1002h + ?1006h).
      final inputController = StreamController<List<int>>();
      final outputChunks = <String>[];
      final outputController = StreamController<List<int>>();
      outputController.stream.listen((bytes) {
        outputChunks.add(utf8.decode(bytes, allowMalformed: true));
      });
      final outputSink = IOSink(outputController.sink);

      final program = Program(
        options: [
          withInput(inputController.stream),
          withOutput(outputSink),
          withAltScreen(),
          withMouseCellMotion(),
          withWindowSize(104, 32),
          withPlainMode(false),
          withoutSignalHandler(),
        ],
      );
      final runFuture = program.run(buildModel());

      // Wait until the first frame has been drawn (mouse-enable sequences
      // are emitted by the renderer on the first render). Fail loudly if
      // they never arrive: without withMouseCellMotion() the terminal is
      // never asked for mouse reporting, so wheel input would be emulated
      // as arrow keys instead of arriving as MouseWheelMsg.
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!outputChunks.any((chunk) => chunk.contains('\x1b[?1002h')) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final outputSoFar = outputChunks.join();
      expect(
        outputSoFar,
        contains('\x1b[?1002h'),
        reason: 'the program must ask the terminal for mouse reporting '
            'before wheel bytes can arrive as MouseWheelMsg',
      );
      expect(
        outputSoFar,
        contains('\x1b[?1006h'),
        reason: 'withMouseCellMotion must enable SGR extended coordinates',
      );

      // init() reloads the issues from the mock GitHub client (101-103),
      // replacing the model's initial list. Settle briefly so that load
      // lands before input is sent, so the assertions below are about the
      // loaded list, not a race with _loadIssuesCmd.
      await Future<void>.delayed(const Duration(milliseconds: 300));

      // SGR wheel reports over the Issues list: down, up, left, right.
      // cb 64 = wheel up, 65 = wheel down, 66 = wheel left, 67 = wheel right.
      for (final cb in [65, 64, 66, 67, 65, 64]) {
        inputController.add(utf8.encode('\x1b[<$cb;5;5M'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      // Physical arrow keys still navigate: down moves to issue 102, up back.
      inputController.add(utf8.encode('\x1b[B'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      inputController.add(utf8.encode('\x1b[A'));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      program.quit();
      final finalModel = await runFuture.timeout(const Duration(seconds: 5));
      expect(finalModel, isA<FoundryTuiModel>());
      final tuiModel = finalModel as FoundryTuiModel;
      // Wheel events left the selection at issue 101; the down/up arrow
      // pair moved it to issue 102 and back to issue 101.
      expect(tuiModel.selectedIndex, 0);
      expect(tuiModel.selectedIssue?.number, 101);

      await inputController.close();
      await outputSink.flush();
      await outputSink.close();
      await outputController.close();
    });

    test(
        'negative control: raw SGR wheel bytes decode to MouseWheelMsg and '
        'would move a guard-less model', () async {
      // Proves the integration test above is not vacuous: the same raw
      // bytes, fed through the same Program options, reach update() as
      // MouseWheelMsg (not as arrow keys), and a model that handles wheel
      // events like arrow keys does move. FoundryTuiModel's guard is what
      // stops that movement.
      final seen = <String>[];
      final inputController = StreamController<List<int>>();
      final outputController = StreamController<List<int>>();
      outputController.stream.listen((_) {});
      final outputSink = IOSink(outputController.sink);

      final program = Program(
        options: [
          withInput(inputController.stream),
          withOutput(outputSink),
          withAltScreen(),
          withMouseCellMotion(),
          withWindowSize(104, 32),
          withPlainMode(false),
          withoutSignalHandler(),
        ],
      );
      final runFuture = program.run(_WheelProbeModel(seen));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      inputController.add(utf8.encode('\x1b[<65;5;5M')); // wheel down
      await Future<void>.delayed(const Duration(milliseconds: 100));
      inputController.add(utf8.encode('\x1b[<64;5;5M')); // wheel up
      await Future<void>.delayed(const Duration(milliseconds: 100));
      program.quit();
      final finalModel =
          await runFuture.timeout(const Duration(seconds: 5));
      expect(seen, ['wheelDown', 'wheelUp']);
      expect((finalModel as _WheelProbeModel).index, 0);
      await inputController.close();
      await outputSink.close();
      await outputController.close();
    });

    test('help pane lists Agent Chat scroll keys', () {
      var model = buildModel();
      model = model.update(charKey('?')).$1 as FoundryTuiModel;
      final content = model.view().content;
      expect(content, contains('Scroll chat history 1 line'));
      expect(content, contains('Scroll chat history 4 lines'));
    });

    group('run detail view', () {
      FactoryRun makeRun({
        required String runId,
        required int issueNumber,
        RunOutcome outcome = RunOutcome.running,
        DateTime? startedAt,
        DateTime? completedAt,
        GraphNode? currentNode,
        int planLoops = 0,
        int buildLoops = 0,
        String? reason,
        PendingQuestion? pendingQuestion,
        List<PrRecord> prs = const [],
        List<ReviewVerdict> reviews = const [],
        List<String> logs = const [],
        Map<GraphNode, NodeStatus>? nodeStatuses,
      }) =>
          FactoryRun(
            runId: runId,
            repo: 'example/foundry-demo',
            issueNumber: issueNumber,
            issueTitle: 'Issue #$issueNumber',
            branch: 'foundry/$runId',
            baseBranch: 'main',
            worktreePath: '/tmp/$runId',
            startedAt: startedAt ?? DateTime(2026, 12, 31, 10),
            completedAt: completedAt,
            outcome: outcome,
            currentNode: currentNode,
            planLoops: planLoops,
            buildLoops: buildLoops,
            reason: reason,
            pendingQuestion: pendingQuestion,
            prs: prs,
            reviews: reviews,
            logs: logs,
            nodeStatuses: nodeStatuses,
          );

      String plain(FoundryTuiModel model) => model
          .view()
          .content
          .replaceAll(RegExp(r'\x1B\[[0-9;]*m'), '');

      test('list rows render status inline without selection', () {
        final running = makeRun(
          runId: 'run-1',
          issueNumber: 1,
          currentNode: GraphNode.build,
          planLoops: 2,
          buildLoops: 1,
          startedAt: DateTime(2026, 12, 31, 10),
          completedAt: DateTime(2026, 12, 31, 11, 30),
        );
        final failed = makeRun(
          runId: 'run-2',
          issueNumber: 2,
          outcome: RunOutcome.failed,
          reason: 'tests failed',
          startedAt: DateTime(2026, 12, 31, 10),
          completedAt: DateTime(2026, 12, 31, 10, 5),
        );
        final model = buildModel(history: [running, failed])
            .copyWith(selectedIndex: 0, spinnerTick: 3);
        final content = plain(model);
        // Both rows show their pill even though only #1 is selected.
        expect(content, contains('${spinnerFrame(3)} running · Build'));
        expect(content, contains('✗ failed'));
        // Running row: spinner, current node, elapsed, counters.
        expect(content, contains('1h 30m'));
        expect(content, contains('plan 2 · build 1'));
        // Failed row: reason token.
        expect(content, contains('tests failed'));
        // No embedded pane content.
        expect(content, isNot(contains('RUN running')));
        expect(content, isNot(contains('Recent Logs')));
      });

      test('awaitingInput and awaitingApproval rows show contextual tokens',
          () {
        final awaitingInput = makeRun(
          runId: 'run-input',
          issueNumber: 1,
          outcome: RunOutcome.awaitingInput,
          pendingQuestion: PendingQuestion(
            id: 'q1',
            node: GraphNode.plan,
            role: 'planner',
            message: 'Which database should we use?',
            options: const ['Postgres', 'SQLite'],
            askedAt: DateTime(2026, 12, 31, 10),
          ),
        );
        final awaitingApproval = makeRun(
          runId: 'run-approval',
          issueNumber: 2,
          outcome: RunOutcome.awaitingApproval,
          prs: const [
            PrRecord(
              number: 42,
              title: 'First PR',
              url: 'https://example.com/pr/42',
              headBranch: 'foundry/run-approval',
              baseBranch: 'main',
            ),
            PrRecord(
              number: 43,
              title: 'Second PR',
              url: 'https://example.com/pr/43',
              headBranch: 'foundry/run-approval-2',
              baseBranch: 'main',
            ),
          ],
        );
        final model = buildModel(history: [awaitingInput, awaitingApproval]);
        final content = plain(model);
        expect(content, contains('? awaiting input'));
        expect(content, contains('⏸ awaiting approval'));
        expect(content, contains('PRs #42, #43'));
      });

      test('Issues list renders shared icon+label for every RunOutcome including approved',
          () {
        final issueList = [
          for (var i = 1; i <= 10; i++)
            GitHubIssue(
              number: i,
              title: 'Item $i',
              body: 'Body $i',
              state: 'OPEN',
            ),
        ];
        final runs = [
          makeRun(runId: 'r1', issueNumber: 1, outcome: RunOutcome.running, currentNode: GraphNode.plan),
          makeRun(runId: 'r2', issueNumber: 2, outcome: RunOutcome.running),
          makeRun(runId: 'r3', issueNumber: 3, outcome: RunOutcome.queued),
          makeRun(runId: 'r4', issueNumber: 4, outcome: RunOutcome.awaitingInput),
          makeRun(runId: 'r5', issueNumber: 5, outcome: RunOutcome.awaitingApproval),
          makeRun(runId: 'r6', issueNumber: 6, outcome: RunOutcome.changesRequested),
          makeRun(runId: 'r7', issueNumber: 7, outcome: RunOutcome.held),
          makeRun(runId: 'r8', issueNumber: 8, outcome: RunOutcome.failed),
          makeRun(runId: 'r9', issueNumber: 9, outcome: RunOutcome.approved),
        ];
        final model = buildModel(issues: issueList, history: runs)
            .copyWith(height: 36, spinnerTick: 1);
        final content = plain(model);
        expect(content, contains('${spinnerFrame(1)} running · Plan #1 Item 1'));
        expect(content, contains('${spinnerFrame(1)} running #2 Item 2'));
        expect(content, contains('⧗ queued #3 Item 3'));
        expect(content, contains('? awaiting input #4 Item 4'));
        expect(content, contains('⏸ awaiting approval #5 Item 5'));
        expect(content, contains('↩ changes requested #6 Item 6'));
        expect(content, contains('⏸ held #7 Item 7'));
        expect(content, contains('✗ failed #8 Item 8'));
        expect(content, contains('✓ approved #9 Item 9'));
        // Issue #10 has no run -> no status icon before #10.
        expect(content, contains('  #10 Item 10'));
        // Approved run with no PR stays excluded from activeWorkstreams/runForIssue.
        expect(model.runForIssue(9), isNull);
        expect(model.latestRunForIssue(9)?.runId, 'r9');
      });

      test('Other Runs list renders same icon+label and preserves PR numbers',
          () {
        final closedRunning = makeRun(
          runId: 'closed-run',
          issueNumber: 50,
          outcome: RunOutcome.running,
          currentNode: GraphNode.verify,
        );
        final closedApproved = makeRun(
          runId: 'closed-approved',
          issueNumber: 51,
          outcome: RunOutcome.approved,
          prs: const [
            PrRecord(
              number: 88,
              title: 'Approved PR',
              url: 'https://example.com/pr/88',
              headBranch: 'foundry/closed-approved',
              baseBranch: 'main',
            ),
          ],
        );
        final model = buildModel(
          history: [closedRunning, closedApproved],
        ).copyWith(
          showClosedRuns: true,
          prStates: const {88: 'OPEN'},
          spinnerTick: 2,
        );
        final content = plain(model);
        expect(content, contains('${spinnerFrame(2)} running · Verify #50'));
        expect(content, contains('✓ approved #51'));
        expect(content, contains('PR #88'));
      });

      test('pill survives narrow widths', () {
        final failed = makeRun(
          runId: 'run-narrow',
          issueNumber: 1,
          outcome: RunOutcome.failed,
          reason: 'a very long failure reason that should be dropped first',
          planLoops: 3,
          buildLoops: 2,
          startedAt: DateTime(2026, 12, 31, 10),
          completedAt: DateTime(2026, 12, 31, 10, 1),
        );
        final model = buildModel(history: [failed]).copyWith(width: 24);
        final content = plain(model);
        expect(content, contains('✗ failed'));
        expect(content, isNot(contains('a very long failure reason')));
      });

      test('Enter opens the detail view with status, counters, and logs', () {
        final run = makeRun(
          runId: 'run-detail',
          issueNumber: 1,
          currentNode: GraphNode.build,
          planLoops: 2,
          buildLoops: 1,
          startedAt: DateTime(2026, 12, 31, 10),
          completedAt: DateTime(2026, 12, 31, 11, 30),
          nodeStatuses: {
            GraphNode.issueReview: NodeStatus.passed,
            GraphNode.plan: NodeStatus.passed,
            GraphNode.build: NodeStatus.running,
          },
          logs: ['[10:00:01] ▶ Build', '[10:00:02] slice 1/2: core'],
        );
        var model = buildModel(history: [run]);
        final (opened, cmd) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.enter)),
        );
        model = opened as FoundryTuiModel;
        expect(model.runDetailRunId, 'run-detail');
        expect(cmd, isNull);
        final content = plain(model);
        expect(content, contains('RUN RUNNING'));
        expect(content, contains('node: Build'));
        expect(content, contains('1h 30m'));
        expect(content, contains('plan 2 · build 1'));
        expect(content, contains('Progress'));
        expect(content, contains('▶ Build'));
        expect(content, contains('slice 1/2: core'));
        expect(content, contains('Recent Logs'));
        expect(content, contains('Esc back to list'));
      });

      test('Enter with no run selected does nothing', () {
        var model = buildModel();
        final (after, cmd) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.enter)),
        );
        model = after as FoundryTuiModel;
        expect(model.runDetailRunId, isNull);
        expect(model.isBusy, isFalse);
        expect(cmd, isNull);
      });

      test('detail view shows failed reason and awaitingInput question', () {
        final failed = makeRun(
          runId: 'run-failed-detail',
          issueNumber: 1,
          outcome: RunOutcome.failed,
          reason: 'verify failed',
        );
        final failedModel = buildModel(history: [failed])
            .copyWith(runDetailRunId: 'run-failed-detail');
        expect(plain(failedModel), contains('Reason: verify failed'));

        final awaitingInput = makeRun(
          runId: 'run-input-detail',
          issueNumber: 1,
          outcome: RunOutcome.awaitingInput,
          pendingQuestion: PendingQuestion(
            id: 'q1',
            node: GraphNode.plan,
            role: 'planner',
            message: 'Which database should we use?',
            options: const ['Postgres', 'SQLite'],
            askedAt: DateTime(2026, 12, 31, 10),
          ),
        );
        final inputModel = buildModel(history: [awaitingInput])
            .copyWith(runDetailRunId: 'run-input-detail');
        final inputContent = plain(inputModel);
        expect(inputContent, contains('Pending Question'));
        expect(inputContent, contains('Which database should we use?'));
        expect(inputContent, contains('1) Postgres'));
      });

      test('detail view shows approval summary with PR numbers and states', () {
        final run = makeRun(
          runId: 'run-approval-detail',
          issueNumber: 1,
          outcome: RunOutcome.awaitingApproval,
          prs: const [
            PrRecord(
              number: 42,
              title: 'First PR',
              url: 'https://example.com/pr/42',
              headBranch: 'foundry/run-approval-detail',
              baseBranch: 'main',
            ),
          ],
          reviews: const [
            ReviewVerdict(
              node: GraphNode.prReview,
              approved: true,
              summary: 'Looks good.',
            ),
          ],
        );
        final model = buildModel(history: [run])
            .copyWith(runDetailRunId: 'run-approval-detail');
        final content = plain(model);
        expect(content, contains('#42 First PR (approved)'));
        expect(content, contains('Pull Requests (1)'));
        expect(content, contains('PR Review Verdict (APPROVED)'));
      });

      test('detailRun resolves the latest run for the opened runId', () {
        final older = makeRun(
          runId: 'run-dup',
          issueNumber: 1,
          outcome: RunOutcome.failed,
          startedAt: DateTime(2026, 12, 31, 10),
        );
        final newer = makeRun(
          runId: 'run-dup',
          issueNumber: 1,
          outcome: RunOutcome.running,
          startedAt: DateTime(2026, 12, 31, 11),
        );
        final model = buildModel(history: [older, newer])
            .copyWith(runDetailRunId: 'run-dup');
        expect(model.detailRun?.outcome, RunOutcome.running);
        expect(model.detailRun?.startedAt, DateTime(2026, 12, 31, 11));
        // Active run wins over history for the same id.
        final activeModel = buildModel(history: [older, newer], activeRun: newer)
            .copyWith(runDetailRunId: 'run-dup');
        expect(identical(activeModel.detailRun, newer), isTrue);
        // Missing run falls back to the list without crashing.
        final missing = buildModel(history: [older])
            .copyWith(runDetailRunId: 'nope');
        expect(missing.detailRun, isNull);
        expect(plain(missing), contains('ISSUES (2)'));
      });

      test('Esc closes the detail view preserving all other state', () {
        final run = makeRun(runId: 'run-esc', issueNumber: 1);
        var model = buildModel(history: [run]).copyWith(
          selectedIndex: 0,
          closedRunIndex: 0,
          chatMessages: const [ChatMessage(sender: 'you', text: 'kept')],
          chatInput: 'draft',
          chatScrollOffset: 2,
          logScrollOffset: 4,
          spinnerTick: 5,
          statusLine: 'Custom status',
        );
        final (opened, _) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.enter)),
        );
        model = opened as FoundryTuiModel;
        expect(model.runDetailRunId, 'run-esc');
        final (closed, _) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.escape)),
        );
        model = closed as FoundryTuiModel;
        expect(model.runDetailRunId, isNull);
        expect(model.selectedIndex, 0);
        expect(model.closedRunIndex, 0);
        expect(model.chatMessages, hasLength(1));
        expect(model.chatInput, 'draft');
        expect(model.chatScrollOffset, 2);
        expect(model.logScrollOffset, 4);
        expect(model.spinnerTick, 5);
        expect(model.statusLine, 'Custom status');
        expect(plain(model), contains('ISSUES (2)'));
      });

      test('[ / ] and PgUp/PgDn are no-ops when the detail view is closed', () {
        var model = buildModel().copyWith(logScrollOffset: 4);
        for (final key in [
          charKey('['),
          charKey(']'),
          KeyPressMsg(TeaKey(code: KeyCode.pageUp)),
          KeyPressMsg(TeaKey(code: KeyCode.pageDown)),
        ]) {
          final (after, cmd) = model.update(key);
          model = after as FoundryTuiModel;
          expect(model.logScrollOffset, 4);
          expect(cmd, isNull);
        }
      });

      test('[ / ] and PgUp/PgDn scroll the log tail only while open', () {
        final run = makeRun(runId: 'run-scroll', issueNumber: 1);
        var model = buildModel(history: [run])
            .copyWith(runDetailRunId: 'run-scroll');
        final (up, _) = model.update(charKey('['));
        model = up as FoundryTuiModel;
        expect(model.logScrollOffset, 4);
        final (pgUp, _) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.pageUp)),
        );
        model = pgUp as FoundryTuiModel;
        expect(model.logScrollOffset, 8);
        final (down, _) = model.update(charKey(']'));
        model = down as FoundryTuiModel;
        expect(model.logScrollOffset, 4);
        final (pgDown, _) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.pageDown)),
        );
        model = pgDown as FoundryTuiModel;
        expect(model.logScrollOffset, 0);
        // Clamps at zero.
        final (clamped, _) = model.update(charKey(']'));
        model = clamped as FoundryTuiModel;
        expect(model.logScrollOffset, 0);
      });

      test('q in the detail view opens quit confirmation, not a close', () {
        var quitCalls = 0;
        final run = makeRun(runId: 'run-quit', issueNumber: 1);
        var model = buildModel(history: [run], onQuit: () => quitCalls++);
        final (opened, _) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.enter)),
        );
        model = opened as FoundryTuiModel;
        expect(model.runDetailRunId, 'run-quit');
        final (confirming, cmd) = model.update(charKey('q'));
        model = confirming as FoundryTuiModel;
        expect(model.showQuitConfirm, isTrue);
        expect(model.runDetailRunId, 'run-quit');
        expect(cmd, isNull);
        expect(quitCalls, 0);
        expect(plain(model), contains('Quit Foundry?'));
        // Cancelling the dialog keeps the detail view open.
        final (cancelled, _) = model.update(charKey('n'));
        model = cancelled as FoundryTuiModel;
        expect(model.showQuitConfirm, isFalse);
        expect(model.runDetailRunId, 'run-quit');
        expect(plain(model), contains('RUN RUNNING'));
      });

      test('Ctrl+C in the detail view opens quit confirmation, not a close',
          () {
        final run = makeRun(runId: 'run-ctrlc', issueNumber: 1);
        var model = buildModel(history: [run])
            .copyWith(runDetailRunId: 'run-ctrlc');
        final (confirming, cmd) = model.update(
          KeyPressMsg(
            TeaKey(code: KeyCode.rune, text: 'c', modifiers: {KeyMod.ctrl}),
          ),
        );
        model = confirming as FoundryTuiModel;
        expect(model.showQuitConfirm, isTrue);
        expect(model.runDetailRunId, 'run-ctrlc');
        expect(cmd, isNull);
        expect(plain(model), contains('Quit Foundry?'));
        // Esc dismisses the dialog and keeps the detail view open.
        final (dismissed, _) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.escape)),
        );
        model = dismissed as FoundryTuiModel;
        expect(model.showQuitConfirm, isFalse);
        expect(model.runDetailRunId, 'run-ctrlc');
      });

      test('other keys are ignored while the detail view is open', () {
        final run = makeRun(runId: 'run-ignore', issueNumber: 1);
        var model = buildModel(history: [run])
            .copyWith(runDetailRunId: 'run-ignore');
        for (final key in [
          charKey('j'),
          charKey('r'),
          charKey('a'),
          charKey('w'),
          charKey('?'),
          KeyPressMsg(TeaKey(code: KeyCode.enter)),
        ]) {
          final (after, cmd) = model.update(key);
          model = after as FoundryTuiModel;
          expect(model.runDetailRunId, 'run-ignore');
          expect(model.selectedIndex, 0);
          expect(model.isBusy, isFalse);
          expect(cmd, isNull);
        }
      });

      test('no pane-only content at small or large heights when closed', () {
        final run = makeRun(
          runId: 'run-no-pane',
          issueNumber: 1,
          logs: ['pane-only log line'],
        );
        for (final height in [12, 16, 32, 44]) {
          final model = buildModel(history: [run])
              .copyWith(height: height, showChat: true, width: 110);
          final content = plain(model);
          expect(content, isNot(contains('RUN running')), reason: 'h=$height');
          expect(content, isNot(contains('pane-only log line')), reason: 'h=$height');
          expect(content, isNot(contains('Recent Logs')), reason: 'h=$height');
        }
      });

      test('closed-runs rows render status inline and Enter opens detail', () {
        final run = makeRun(
          runId: 'run-closed',
          issueNumber: 99,
          outcome: RunOutcome.failed,
          reason: 'closed issue failure',
        );
        var model = buildModel(history: [run], showClosedRuns: true);
        final content = plain(model);
        expect(content, contains('✗ failed'));
        expect(content, contains('closed issue failure'));
        expect(content, isNot(contains('RUN failed')));
        final (opened, _) = model.update(
          KeyPressMsg(TeaKey(code: KeyCode.enter)),
        );
        model = opened as FoundryTuiModel;
        expect(model.runDetailRunId, 'run-closed');
        expect(plain(model), contains('RUN FAILED'));
      });
    });

    test('Ctrl+C in chat, form, and settings opens quit confirmation', () {
      KeyPressMsg ctrlC() => KeyPressMsg(
            TeaKey(code: KeyCode.rune, text: 'c', modifiers: {KeyMod.ctrl}),
          );

      var chatModel = buildModel().copyWith(chatFocused: true, showChat: true);
      final (chatConfirming, _) = chatModel.update(ctrlC());
      expect((chatConfirming as FoundryTuiModel).showQuitConfirm, isTrue);

      var formModel = buildModel().copyWith(issueFormMode: IssueFormMode.createTitle);
      final (formConfirming, _) = formModel.update(ctrlC());
      expect((formConfirming as FoundryTuiModel).showQuitConfirm, isTrue);

      var settingsModel = buildModel().copyWith(showSettings: true);
      final (settingsConfirming, _) = settingsModel.update(ctrlC());
      expect((settingsConfirming as FoundryTuiModel).showQuitConfirm, isTrue);
    });

    test('help pane documents Enter/Esc/[ ] detail-view behavior', () {
      var model = buildModel();
      model = model.update(charKey('?')).$1 as FoundryTuiModel;
      final content = model.view().content;
      expect(content, contains('Open run details'));
      expect(content, contains('Close run details'));
      expect(content, contains('Scroll run logs in the detail view'));
      expect(content, isNot(contains('embedded Run pane')));
    });

    // Issue #35 audit: there is no distinct `TuiView.runs` / "Runs" view to
    // rename to "Queue" — the enum only has chat/issues and the default view
    // is Issues. Lock that premise and the rendered default-view label so a
    // future rename is a deliberate change, not an accident.
    test('default view is Issues with no standalone Runs view label', () {
      expect(TuiView.values, [TuiView.chat, TuiView.issues]);
      expect(TuiView.chat.label, 'Chat');
      expect(TuiView.issues.label, 'Issues');

      final model = buildModel();
      expect(model.activeView, TuiView.issues);
      expect(model.activeView.label, 'Issues');
      expect(model.width, 104);
      expect(model.height, 32);

      final content = model.view().content;
      expect(content, contains('ISSUES (2)'));
      // No standalone Runs view label (the closed/unlisted-runs pane header
      // and footer `w runs` hint are legitimate run wording, not a view).
      expect(content, isNot(contains('RUNS (')));
      expect(content, isNot(contains('Runs View')));
      expect(content, isNot(contains('Return to Runs')));
      expect(content, isNot(contains('QUEUE')));
    });

    test('pressing i returns focus to the default Issues view', () {
      // From the closed/unlisted-runs pane with chat open but unfocused.
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: false,
        showClosedRuns: true,
      );
      final (returned, _) = model.update(charKey('i'));
      model = returned as FoundryTuiModel;
      expect(model.activeView, TuiView.issues);
      expect(model.chatFocused, isFalse);
      expect(model.showClosedRuns, isFalse);
      expect(model.statusLine, 'Issues focused.');
      expect(model.view().content, contains('ISSUES (2)'));
      expect(model.view().content, isNot(contains('OTHER RUNS')));

      // From the plain default view, i is a no-op focus return.
      final (again, _) = model.update(charKey('i'));
      final againModel = again as FoundryTuiModel;
      expect(againModel.activeView, TuiView.issues);
      expect(againModel.chatFocused, isFalse);
      expect(againModel.showClosedRuns, isFalse);
      expect(againModel.statusLine, 'Issues focused.');
      expect(againModel.view().content, contains('ISSUES (2)'));
    });

    test('word and line deletion in Agent Chat via TeaKey modifiers', () {
      var model = buildModel().copyWith(
        showChat: true,
        chatFocused: true,
        chatInput: 'hello world',
      );
      model = press(model, backspaceKey({KeyMod.ctrl}));
      expect(model.chatInput, 'hello ');
      expect(model.chatFocused, isTrue);

      model = press(model, backspaceKey({KeyMod.superKey}));
      expect(model.chatInput, '');

      model = model.copyWith(chatInput: 'hello world   ');
      model = press(model, backspaceKey({KeyMod.meta}));
      expect(model.chatInput, 'hello ');

      model = model.copyWith(chatInput: 'hello  world');
      model = press(model, ctrlRuneKey('w'));
      expect(model.chatInput, 'hello  ');

      model = model.copyWith(chatInput: 'hello world');
      model = press(model, ctrlRuneKey('u'));
      expect(model.chatInput, '');
      expect(model.chatFocused, isTrue);

      // Plain backspace still deletes exactly one character.
      model = model.copyWith(chatInput: 'hello');
      model = press(model, backspaceKey());
      expect(model.chatInput, 'hell');

      // Empty-buffer presses stay in the editing state and do not fall through.
      model = model.copyWith(chatInput: '');
      model = press(model, backspaceKey({KeyMod.ctrl}));
      expect(model.chatInput, '');
      expect(model.chatFocused, isTrue);
      model = press(model, ctrlRuneKey('u'));
      expect(model.chatInput, '');
      expect(model.chatFocused, isTrue);
    });

    test('word and line deletion in issue create/edit title and body', () {
      var model = buildModel();
      model = press(model, charKey('n'));
      expect(model.issueFormMode, IssueFormMode.createTitle);
      model = model.copyWith(formBuffer: 'hello world');
      model = press(model, backspaceKey({KeyMod.ctrl}));
      expect(model.formBuffer, 'hello ');
      expect(model.issueFormMode, IssueFormMode.createTitle);

      model = model.copyWith(formBuffer: 'hello world   ');
      model = press(model, backspaceKey({KeyMod.superKey}));
      expect(model.formBuffer, 'hello ');

      model = model.copyWith(formBuffer: 'hello world');
      model = press(model, ctrlRuneKey('w'));
      expect(model.formBuffer, 'hello ');

      model = model.copyWith(formBuffer: 'hello world');
      model = press(model, ctrlRuneKey('u'));
      expect(model.formBuffer, '');
      expect(model.issueFormMode, IssueFormMode.createTitle);

      // Advance to the body and delete a word there too.
      model = model.copyWith(formBuffer: 'My title');
      model = press(model, KeyPressMsg(TeaKey(code: KeyCode.enter)));
      expect(model.issueFormMode, IssueFormMode.createBody);
      model = model.copyWith(formBuffer: 'first second');
      model = press(model, backspaceKey({KeyMod.meta}));
      expect(model.formBuffer, 'first ');
      expect(model.issueFormMode, IssueFormMode.createBody);

      // Edit title/body: prefilled buffers delete the same way.
      model = press(model, KeyPressMsg(TeaKey(code: KeyCode.escape)));
      model = press(model, charKey('e'));
      expect(model.issueFormMode, IssueFormMode.editTitle);
      expect(model.formBuffer, 'First issue');
      model = press(model, backspaceKey({KeyMod.ctrl}));
      expect(model.formBuffer, 'First ');
      model = press(model, KeyPressMsg(TeaKey(code: KeyCode.enter)));
      expect(model.issueFormMode, IssueFormMode.editBody);
      expect(model.formBuffer, 'Body 1');
      model = press(model, ctrlRuneKey('u'));
      expect(model.formBuffer, '');
      expect(model.issueFormMode, IssueFormMode.editBody);

      // Empty-buffer word deletion stays in the form.
      model = press(model, backspaceKey({KeyMod.superKey}));
      expect(model.formBuffer, '');
      expect(model.issueFormMode, IssueFormMode.editBody);
    });

    test('word and line deletion in settings edit fields', () {
      var model = buildModel().copyWith(showSettings: true);

      model = model.copyWith(
        settingsEditField: SettingsEditField.baseUrl,
        settingsBuffer: 'http://localhost:1234/v1 extra',
      );
      model = press(model, backspaceKey({KeyMod.ctrl}));
      expect(model.settingsBuffer, 'http://localhost:1234/v1 ');
      expect(model.settingsEditField, SettingsEditField.baseUrl);

      model = model.copyWith(
        settingsEditField: SettingsEditField.customModel,
        settingsBuffer: 'my model name',
      );
      model = press(model, backspaceKey({KeyMod.superKey}));
      expect(model.settingsBuffer, 'my model ');
      model = press(model, ctrlRuneKey('w'));
      expect(model.settingsBuffer, 'my ');
      model = press(model, ctrlRuneKey('u'));
      expect(model.settingsBuffer, '');
      expect(model.settingsEditField, SettingsEditField.customModel);

      model = model.copyWith(
        settingsEditField: SettingsEditField.timeoutSeconds,
        settingsBuffer: '300',
      );
      model = press(model, backspaceKey({KeyMod.meta}));
      expect(model.settingsBuffer, '');
      expect(model.settingsEditField, SettingsEditField.timeoutSeconds);

      model = model.copyWith(
        settingsEditField: SettingsEditField.roleModel,
        settingsEditRole: AgentRole.planner,
        settingsBuffer: 'planner model',
      );
      model = press(model, backspaceKey({KeyMod.ctrl}));
      expect(model.settingsBuffer, 'planner ');
      expect(model.settingsEditField, SettingsEditField.roleModel);

      // Empty-buffer presses stay in the editing state.
      model = model.copyWith(settingsBuffer: '');
      model = press(model, backspaceKey({KeyMod.superKey}));
      expect(model.settingsBuffer, '');
      expect(model.settingsEditField, SettingsEditField.roleModel);
      model = press(model, ctrlRuneKey('u'));
      expect(model.settingsBuffer, '');
      expect(model.settingsEditField, SettingsEditField.roleModel);
    });

    test('ctrl+w/ctrl+u/ctrl+backspace do not hijack non-editing states', () {
      var model = buildModel().copyWith(chatInput: 'keep me', formBuffer: 'keep me');
      model = press(model, ctrlRuneKey('w'));
      expect(model.chatInput, 'keep me');
      expect(model.formBuffer, 'keep me');
      model = press(model, ctrlRuneKey('u'));
      expect(model.chatInput, 'keep me');
      expect(model.formBuffer, 'keep me');
      model = press(model, backspaceKey({KeyMod.ctrl}));
      expect(model.chatInput, 'keep me');
      expect(model.formBuffer, 'keep me');
      expect(model.issueFormMode, IssueFormMode.none);
      expect(model.chatFocused, isFalse);
    });

    test('failed dispatch rolls run back to queued and releases slot', () async {
      final tempDir = Directory.systemTemp.createTempSync('foundry_tui_test_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });
      final github = MockGitHubClient(
        issues: const [
          GitHubIssue(
            number: 1,
            title: 'First issue',
            body: 'Body 1',
            state: 'OPEN',
          ),
        ],
      );
      final engine = _ThrowingEngine(
        config: const FoundryConfig(maxConcurrentRuns: 1),
        llm: MockLlmClient(),
        github: github,
        repoPath: tempDir.path,
        dryRun: true,
      );
      final scheduler = RunScheduler(engine: engine);
      final model = FoundryTuiModel(
        engine: engine,
        github: github,
        scheduler: scheduler,
        mockMode: true,
        issues: const [
          GitHubIssue(
            number: 1,
            title: 'First issue',
            body: 'Body 1',
            state: 'OPEN',
          ),
        ],
        historyRuns: const [],
        resolvedRepo: 'example/foundry-demo',
      );

      // Press r to start #1: enqueue reserves a slot and persists the
      // run as running, then the launch command awaits engine.run.
      final (started, cmd) = model.update(charKey('r'));
      final startedModel = started as FoundryTuiModel;
      expect(startedModel.isBusy, isTrue);
      expect(scheduler.activeCount, 1);
      final runId = startedModel.activeRun!.runId;
      expect(engine.runStore.load(runId)?.outcome, RunOutcome.running);
      expect(cmd, isNotNull);

      // engine.run throws asynchronously (preflight-style failure, no
      // progress). The launch helper must roll the run back to queued and
      // release the slot instead of leaving it persisted as running.
      // Enter returns a batch, so run its children (the launch command is
      // the first) rather than awaiting the BatchMsg wrapper alone.
      final batchResult = await cmd!();
      expect(batchResult, isA<BatchMsg>());
      final launchMsg = await (batchResult as BatchMsg).cmds.first();
      expect(launchMsg.runtimeType.toString(), '_DispatchRolledBackMsg');
      expect(engine.runStore.load(runId)?.outcome, RunOutcome.queued);
      expect(scheduler.activeCount, 0);
      expect(scheduler.cancelTokenFor(runId), isNull);

      // The run is re-dispatchable via nextToDispatch.
      final launches = scheduler.nextToDispatch();
      expect(launches, hasLength(1));
      expect(launches.first.run.runId, runId);
    });

    group('quit confirmation dialog', () {
      void expectStateUnchanged(
        FoundryTuiModel before,
        FoundryTuiModel after,
      ) {
        expect(after.showQuitConfirm, isFalse);
        expect(after.selectedIndex, before.selectedIndex);
        expect(after.chatMessages, before.chatMessages);
        expect(after.chatInput, before.chatInput);
        expect(after.chatScrollOffset, before.chatScrollOffset);
        expect(after.issueFormMode, before.issueFormMode);
        expect(after.formBuffer, before.formBuffer);
        expect(after.pendingIssueTitle, before.pendingIssueTitle);
        expect(after.settingsEditField, before.settingsEditField);
        expect(after.settingsBuffer, before.settingsBuffer);
        expect(after.settingsIndex, before.settingsIndex);
        expect(after.logScrollOffset, before.logScrollOffset);
        expect(identical(after.activeRun, before.activeRun), isTrue);
        expect(after.historyRuns, before.historyRuns);
        expect(after.isBusy, before.isBusy);
        expect(after.chatBusy, before.chatBusy);
      }

      test('opens on q from Issues view without quitting', () {
        var quitCalls = 0;
        var model = buildModel(onQuit: () => quitCalls++);
        final (opened, cmd) = model.update(charKey('q'));
        model = opened as FoundryTuiModel;
        expect(model.showQuitConfirm, isTrue);
        expect(cmd, isNull);
        expect(quitCalls, 0);
        final content = model.view().content;
        expect(content, contains('Quit Foundry?'));
        expect(content, contains('y / Enter: quit'));
        expect(content, contains('n / Esc / q: cancel'));
      });

      test('opens on Ctrl+C from Chat view without quitting', () {
        var quitCalls = 0;
        var model = buildModel(
          activeView: TuiView.chat,
          onQuit: () => quitCalls++,
        );
        final (opened, cmd) = model.update(ctrlCKey());
        model = opened as FoundryTuiModel;
        expect(model.showQuitConfirm, isTrue);
        expect(cmd, isNull);
        expect(quitCalls, 0);
        expect(model.view().content, contains('Quit Foundry?'));
      });

      test('opens on q from help and settings overlays when not editing', () {
        var model = buildModel().copyWith(showHelp: true);
        final (fromHelp, _) = model.update(charKey('q'));
        expect((fromHelp as FoundryTuiModel).showQuitConfirm, isTrue);

        model = buildModel().copyWith(showSettings: true);
        final (fromSettings, _) = model.update(charKey('q'));
        expect((fromSettings as FoundryTuiModel).showQuitConfirm, isTrue);
      });

      test('confirms quit via y through the existing quit path', () {
        var quitCalls = 0;
        var model = buildModel(onQuit: () => quitCalls++);
        final (opened, _) = model.update(charKey('q'));
        model = opened as FoundryTuiModel;
        expect(model.showQuitConfirm, isTrue);
        final (confirmed, cmd) = model.update(charKey('y'));
        model = confirmed as FoundryTuiModel;
        expect(model.showQuitConfirm, isFalse);
        expect(cmd, isNotNull);
        expect(quitCalls, 1);
      });

      test('confirms quit via Enter through the existing quit path', () {
        var quitCalls = 0;
        var model = buildModel(onQuit: () => quitCalls++);
        final (opened, _) = model.update(ctrlCKey());
        model = opened as FoundryTuiModel;
        expect(model.showQuitConfirm, isTrue);
        final (confirmed, cmd) =
            model.update(KeyPressMsg(TeaKey(code: KeyCode.enter)));
        model = confirmed as FoundryTuiModel;
        expect(model.showQuitConfirm, isFalse);
        expect(cmd, isNotNull);
        expect(quitCalls, 1);
      });

      test('cancel via n preserves pre-dialog state', () {
        var quitCalls = 0;
        final before = buildModel(onQuit: () => quitCalls++).copyWith(
          selectedIndex: 1,
          chatMessages: const [ChatMessage(sender: 'you', text: 'kept')],
          chatInput: 'draft',
          chatScrollOffset: 2,
          formBuffer: 'form text',
          pendingIssueTitle: 'Pending title',
          settingsBuffer: 'settings text',
          settingsIndex: 3,
          logScrollOffset: 4,
          isBusy: true,
          chatBusy: true,
        );
        final (opened, _) = before.update(charKey('q'));
        final dialog = opened as FoundryTuiModel;
        expect(dialog.showQuitConfirm, isTrue);
        final (cancelled, cmd) = dialog.update(charKey('n'));
        expect(cmd, isNull);
        expect(quitCalls, 0);
        expectStateUnchanged(before, cancelled as FoundryTuiModel);
      });

      test('cancel via Esc preserves pre-dialog state', () {
        var quitCalls = 0;
        final before = buildModel(onQuit: () => quitCalls++).copyWith(
          selectedIndex: 1,
          chatMessages: const [ChatMessage(sender: 'you', text: 'kept')],
          chatInput: 'draft',
          chatScrollOffset: 2,
          formBuffer: 'form text',
          pendingIssueTitle: 'Pending title',
          settingsBuffer: 'settings text',
          settingsIndex: 3,
          logScrollOffset: 4,
          isBusy: true,
          chatBusy: true,
        );
        final (opened, _) = before.update(charKey('q'));
        final dialog = opened as FoundryTuiModel;
        expect(dialog.showQuitConfirm, isTrue);
        final (cancelled, cmd) =
            dialog.update(KeyPressMsg(TeaKey(code: KeyCode.escape)));
        expect(cmd, isNull);
        expect(quitCalls, 0);
        expectStateUnchanged(before, cancelled as FoundryTuiModel);
      });

      test('cancel via q preserves pre-dialog state and does not quit', () {
        var quitCalls = 0;
        final before = buildModel(onQuit: () => quitCalls++).copyWith(
          selectedIndex: 1,
          chatMessages: const [ChatMessage(sender: 'you', text: 'kept')],
          chatInput: 'draft',
          chatScrollOffset: 2,
          formBuffer: 'form text',
          pendingIssueTitle: 'Pending title',
          settingsBuffer: 'settings text',
          settingsIndex: 3,
          logScrollOffset: 4,
          isBusy: true,
          chatBusy: true,
        );
        final (opened, _) = before.update(charKey('q'));
        final dialog = opened as FoundryTuiModel;
        expect(dialog.showQuitConfirm, isTrue);
        final (cancelled, cmd) = dialog.update(charKey('q'));
        expect(cmd, isNull);
        expect(quitCalls, 0);
        expectStateUnchanged(before, cancelled as FoundryTuiModel);
      });

      test('other keys are ignored while open without stacking', () {
        var quitCalls = 0;
        final before = buildModel(onQuit: () => quitCalls++);
        final (opened, _) = before.update(charKey('q'));
        var dialog = opened as FoundryTuiModel;
        expect(dialog.showQuitConfirm, isTrue);
        for (final key in <KeyPressMsg>[
          charKey('j'),
          charKey('k'),
          charKey('c'),
          KeyPressMsg(TeaKey(code: KeyCode.up)),
          KeyPressMsg(TeaKey(code: KeyCode.down)),
          ctrlCKey(),
        ]) {
          final (next, cmd) = dialog.update(key);
          dialog = next as FoundryTuiModel;
          expect(cmd, isNull);
          expect(quitCalls, 0);
          expect(dialog.showQuitConfirm, isTrue);
          expect(dialog.selectedIndex, before.selectedIndex);
          expect(dialog.chatInput, before.chatInput);
        }
        // Still a single dialog: one cancel dismisses it.
        final (cancelled, _) = dialog.update(charKey('n'));
        expect((cancelled as FoundryTuiModel).showQuitConfirm, isFalse);
      });

      test('q while chatFocused inserts text and does not open dialog', () {
        var quitCalls = 0;
        var model = buildModel(onQuit: () => quitCalls++).copyWith(
          showChat: true,
          chatFocused: true,
        );
        final (next, cmd) = model.update(charKey('q'));
        model = next as FoundryTuiModel;
        expect(model.showQuitConfirm, isFalse);
        expect(cmd, isNull);
        expect(quitCalls, 0);
        expect(model.chatInput, 'q');
      });

      test('Ctrl+C while chatFocused opens quit confirmation without quitting', () {
        var quitCalls = 0;
        var model = buildModel(onQuit: () => quitCalls++).copyWith(
          showChat: true,
          chatFocused: true,
        );
        final (next, cmd) = model.update(ctrlCKey());
        model = next as FoundryTuiModel;
        expect(model.showQuitConfirm, isTrue);
        expect(cmd, isNull);
        expect(quitCalls, 0);
      });

      test('q while editing an issue form inserts text, no dialog', () {
        var quitCalls = 0;
        var model = buildModel(onQuit: () => quitCalls++).copyWith(
          issueFormMode: IssueFormMode.createTitle,
        );
        final (next, cmd) = model.update(charKey('q'));
        model = next as FoundryTuiModel;
        expect(model.showQuitConfirm, isFalse);
        expect(cmd, isNull);
        expect(quitCalls, 0);
        expect(model.formBuffer, 'q');
      });

      test('Ctrl+C while editing an issue form opens quit confirmation without quitting',
          () {
        var quitCalls = 0;
        var model = buildModel(onQuit: () => quitCalls++).copyWith(
          issueFormMode: IssueFormMode.createTitle,
        );
        final (next, cmd) = model.update(ctrlCKey());
        model = next as FoundryTuiModel;
        expect(model.showQuitConfirm, isTrue);
        expect(cmd, isNull);
        expect(quitCalls, 0);
      });

      test('q while editing a settings field inserts text, no dialog', () {
        var quitCalls = 0;
        var model = buildModel(onQuit: () => quitCalls++).copyWith(
          showSettings: true,
          settingsEditField: SettingsEditField.baseUrl,
        );
        final (next, cmd) = model.update(charKey('q'));
        model = next as FoundryTuiModel;
        expect(model.showQuitConfirm, isFalse);
        expect(cmd, isNull);
        expect(quitCalls, 0);
        expect(model.settingsBuffer, 'q');
      });

      test('Ctrl+C while editing a settings field opens quit confirmation without quitting',
          () {
        var quitCalls = 0;
        var model = buildModel(onQuit: () => quitCalls++).copyWith(
          showSettings: true,
          settingsEditField: SettingsEditField.baseUrl,
        );
        final (next, cmd) = model.update(ctrlCKey());
        model = next as FoundryTuiModel;
        expect(model.showQuitConfirm, isTrue);
        expect(cmd, isNull);
        expect(quitCalls, 0);
      });

      test('warns about a running run', () {
        final model = buildModel(
          activeRun: makeRun(runId: 'run-1', issueNumber: 1),
        ).copyWith(showQuitConfirm: true);
        final content = model.view().content;
        expect(content, contains('Quit Foundry?'));
        expect(content, contains('Quitting now may lose work'));
        expect(content, contains('1 run running'));
      });

      test('warns about awaitingInput and awaitingApproval runs', () {
        final model = buildModel(
          history: [
            makeRun(
              runId: 'run-awaiting-input',
              issueNumber: 1,
              outcome: RunOutcome.awaitingInput,
            ),
            makeRun(
              runId: 'run-awaiting-approval',
              issueNumber: 2,
              outcome: RunOutcome.awaitingApproval,
              startedAt: DateTime(2026, 12, 31, 10),
            ),
          ],
        ).copyWith(showQuitConfirm: true);
        final content = model.view().content;
        expect(content, contains('Quitting now may lose work'));
        expect(content, contains('1 run awaiting input'));
        expect(content, contains('1 run awaiting approval'));
      });

      test('warns about an unsent unfocused chat draft', () {
        final model = buildModel().copyWith(
          chatInput: 'unsent draft',
          showQuitConfirm: true,
        );
        final content = model.view().content;
        expect(content, contains('Quitting now may lose work'));
        expect(content, contains('unsent chat draft'));
      });

      test('warns when chatBusy or isBusy', () {
        final chatBusyModel =
            buildModel().copyWith(chatBusy: true, showQuitConfirm: true);
        expect(chatBusyModel.view().content, contains('chat reply in progress'));
        final busyModel =
            buildModel().copyWith(isBusy: true, showQuitConfirm: true);
        expect(busyModel.view().content, contains('operation in progress'));
      });

      test('warns about in-progress form and settings edits', () {
        final formModel = buildModel().copyWith(
          issueFormMode: IssueFormMode.createTitle,
          showQuitConfirm: true,
        );
        expect(formModel.view().content, contains('in-progress issue form'));
        final settingsModel = buildModel().copyWith(
          settingsEditField: SettingsEditField.baseUrl,
          showQuitConfirm: true,
        );
        expect(settingsModel.view().content, contains('in-progress settings edit'));
      });

      test('shows only the plain prompt when idle', () {
        final model = buildModel().copyWith(showQuitConfirm: true);
        final content = model.view().content;
        expect(content, contains('Quit Foundry?'));
        expect(content, isNot(contains('Quitting now may lose work')));
        expect(content, isNot(contains('unsent chat draft')));
        expect(content, isNot(contains('running')));
      });

      test('copyWith defaults showQuitConfirm to false and preserves onQuit',
          () {
        var quitCalls = 0;
        final model = buildModel(onQuit: () => quitCalls++);
        expect(model.showQuitConfirm, isFalse);
        final copied = model.copyWith(selectedIndex: 1);
        expect(copied.showQuitConfirm, isFalse);
        expect(copied.selectedIndex, 1);
        final (opened, _) = copied.update(charKey('q'));
        final dialog = opened as FoundryTuiModel;
        expect(dialog.showQuitConfirm, isTrue);
        final (_, cmd) = dialog.update(charKey('y'));
        expect(cmd, isNotNull);
        expect(quitCalls, 1);
      });
    });
    group('open PR hotkey (o)', () {
      FactoryRun makeRun({
        required RunOutcome outcome,
        List<PrRecord> prs = const [],
      }) =>
          FactoryRun(
            runId: 'run-open-pr-1',
            repo: 'example/foundry-demo',
            issueNumber: 1,
            issueTitle: 'First issue',
            branch: 'feat/open-pr',
            baseBranch: 'main',
            worktreePath: '/tmp/wt-open-pr',
            startedAt: DateTime(2027, 1, 1),
            outcome: outcome,
            prs: prs,
          );

      test('opens PR URL from list view for awaitingApproval run', () async {
        final opened = <String>[];
        final run = makeRun(
          outcome: RunOutcome.awaitingApproval,
          prs: const [
            PrRecord(
              number: 42,
              title: 'Fix bug',
              url: 'https://github.com/example/repo/pull/42',
              headBranch: 'fix/bug',
              baseBranch: 'main',
            ),
          ],
        );
        final model = buildModel(history: [run]).copyWith(
          urlOpener: (url) async => opened.add(url),
        );

        final (next, cmd) = model.update(charKey('o'));
        final updated = next as FoundryTuiModel;
        expect(updated.statusLine, 'Opening PR #42 in browser...');
        expect(cmd, isNotNull);

        final msg = await cmd!();
        expect(msg, isNotNull);
        expect(opened, ['https://github.com/example/repo/pull/42']);

        final (done, _) = updated.update(msg!);
        expect(
          (done as FoundryTuiModel).statusLine,
          'Opened PR #42 in browser.',
        );
      });

      test('opens first PR URL from run detail view for approved run',
          () async {
        final opened = <String>[];
        final run = makeRun(
          outcome: RunOutcome.approved,
          prs: const [
            PrRecord(
              number: 7,
              title: 'Part 1',
              url: 'https://github.com/example/repo/pull/7',
              headBranch: 'feat/part-1',
              baseBranch: 'main',
            ),
            PrRecord(
              number: 8,
              title: 'Part 2',
              url: 'https://github.com/example/repo/pull/8',
              headBranch: 'feat/part-2',
              baseBranch: 'feat/part-1',
            ),
          ],
        );
        final model = buildModel(history: [run]).copyWith(
          runDetailRunId: run.runId,
          urlOpener: (url) async => opened.add(url),
        );

        expect(model.view().content, contains('o open PR'));

        final (next, cmd) = model.update(charKey('o'));
        final updated = next as FoundryTuiModel;
        expect(updated.statusLine, 'Opening PR #7 (1 of 2) in browser...');
        expect(cmd, isNotNull);

        final msg = await cmd!();
        expect(opened, ['https://github.com/example/repo/pull/7']);
        final (done, _) = updated.update(msg!);
        expect(
          (done as FoundryTuiModel).statusLine,
          'Opened PR #7 (1 of 2) in browser.',
        );
      });

      test('no-ops with status message when run has no PRs', () {
        final run = makeRun(outcome: RunOutcome.awaitingApproval);
        final model = buildModel(history: [run]).copyWith(
          urlOpener: (_) async => fail('Should not be called'),
        );

        final (next, cmd) = model.update(charKey('o'));
        expect(cmd, isNull);
        expect(
          (next as FoundryTuiModel).statusLine,
          'No PR link available for #1.',
        );
      });

      test('no-ops with status message when run outcome is not eligible', () {
        final run = makeRun(
          outcome: RunOutcome.failed,
          prs: const [
            PrRecord(
              number: 9,
              title: 'WIP',
              url: 'https://github.com/example/repo/pull/9',
              headBranch: 'wip',
              baseBranch: 'main',
            ),
          ],
        );
        final model = buildModel(history: [run]).copyWith(
          urlOpener: (_) async => fail('Should not be called'),
        );

        final (next, cmd) = model.update(charKey('o'));
        expect(cmd, isNull);
        expect(
          (next as FoundryTuiModel).statusLine,
          'Run run-open-pr-1 is not awaiting approval or completed.',
        );
      });

      test('surfaces opener failure on status line', () async {
        final run = makeRun(
          outcome: RunOutcome.awaitingApproval,
          prs: const [
            PrRecord(
              number: 12,
              title: 'Broken open',
              url: 'https://github.com/example/repo/pull/12',
              headBranch: 'fix/open',
              baseBranch: 'main',
            ),
          ],
        );
        final model = buildModel(history: [run]).copyWith(
          urlOpener: (_) async => throw Exception('boom'),
        );

        final (next, cmd) = model.update(charKey('o'));
        final msg = await cmd!();
        final (done, _) = (next as FoundryTuiModel).update(msg!);
        expect(
          (done as FoundryTuiModel).statusLine,
          contains('Failed to open PR #12'),
        );
      });

      test('help pane documents o hotkey', () {
        final model = buildModel().copyWith(showHelp: true);
        expect(model.view().content, contains('Open PR link in browser'));
      });
    });
  });
}

/// Probe model for the raw-bytes negative control: records every wheel
/// direction it receives and moves [index] like arrow keys would, so the
/// test can prove SGR wheel bytes decode to [MouseWheelMsg] through a real
/// [Program] and that FoundryTuiModel's guard is what prevents movement.
final class _WheelProbeModel extends Model {
  _WheelProbeModel(this.seen, {this.index = 0});
  final List<String> seen;
  final int index;

  @override
  Cmd? init() => null;

  @override
  (Model, Cmd?) update(Msg msg) {
    if (msg is MouseWheelMsg) {
      seen.add(msg.mouse.button.name);
      final next = switch (msg.mouse.button) {
        MouseButton.wheelDown || MouseButton.wheelRight => index + 1,
        MouseButton.wheelUp || MouseButton.wheelLeft => index - 1,
        _ => index,
      };
      return (_WheelProbeModel(seen, index: next), null);
    }
    return (this, null);
  }

  @override
  View view() => newView('probe $index');
}

/// Engine whose [run] fails asynchronously before making any progress,
/// simulating a preflight/verify throw in the TUI dispatch path.
class _ThrowingEngine extends AgentGraphEngine {
  _ThrowingEngine({
    required super.config,
    required super.llm,
    required super.github,
    required super.repoPath,
    super.dryRun,
  });

  @override
  Future<FactoryRun> run(
    GitHubIssue issue, {
    String? repo,
    String? runId,
    String? baseBranch,
    String? stackId,
    String? parentRunId,
    int? parentIssueNumber,
    void Function(RunEvent event)? onEvent,
    RunCancelToken? cancelToken,
    FactoryRun? resumeFrom,
  }) async {
    throw StateError('Cannot start run: verify not configured.');
  }
}

Future<Msg> _firstMatchingMsg(Cmd cmd) async {
  final result = await cmd();
  if (result is BatchMsg) {
    for (final child in result.cmds) {
      final msg = await child();
      if (msg != null && msg.runtimeType.toString().contains('Chat')) {
        return msg;
      }
    }
  }
  if (result != null && result.runtimeType.toString().contains('Chat')) {
    return result;
  }
  throw StateError('No chat reply message found in command result: $result');
}

class _DeferredLlmClient extends LlmClient {
  _DeferredLlmClient(this._future);

  final Future<LlmResponse> _future;

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
  }) =>
      _future;
}

class _ScriptedLlmClient extends LlmClient {
  _ScriptedLlmClient(this._responses);

  final List<LlmResponse> _responses;
  final List<List<LlmMessage>> capturedMessages = [];
  int _index = 0;

  @override
  Future<LlmResponse> complete({
    required AgentRole role,
    required List<LlmMessage> messages,
    List<ToolDefinition> tools = const [],
    bool jsonMode = false,
  }) async {
    capturedMessages.add(List<LlmMessage>.from(messages));
    return _responses[_index++];
  }
}
