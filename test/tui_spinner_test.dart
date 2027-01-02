import 'dart:io';

import 'package:dart_tui/dart_tui.dart';
import 'package:foundry/foundry.dart';
import 'package:test/test.dart';

/// Spinner consistency tests for issue #39.
///
/// The single periodic tick source is `every(spinnerFrameInterval, ...)`:
/// scheduled once from `FoundryTuiModel.init()` and re-armed exactly once,
/// unconditionally, by the `_RunTickMsg` handler (dart_tui's `every` is
/// one-shot, so the handler must return it again for the chain to
/// continue). No other `update()` branch schedules a spinner tick, so
/// repeated `update()` calls cannot stack duplicate tick chains.
/// dart_tui's `Cmd` is an opaque `FutureOr<Msg?> Function()` closure, so
/// `init()` / `update()` return values cannot be inspected to prove that
/// exactly one `every(spinnerFrameInterval, ...)` chain exists; the
/// automated tests below instead prove the observable half of that
/// contract: the tick handler increments `spinnerTick` by exactly one and
/// returns a non-null follow-up Cmd (the re-arm, plus any run-event
/// follow-ups), non-tick messages never advance it, and all render sites
/// derive their frame from the same tick. The remaining scheduling half
/// (the `every` chain itself) is verified by hand:
///
/// 1. Run the TUI with only `chatBusy` active (send a chat message) and
///    confirm the chat spinner advances.
/// 2. Run the TUI with only `modelsLoading` active (open Settings with an
///    LM Studio provider) and confirm the models spinner advances.
/// 3. Run the TUI with only summary loading active (navigate issues) and
///    confirm the "Summarizing…" spinner advances.
/// 4. Press many unrelated keys while a spinner is visible and confirm the
///    spinner does not accelerate (no duplicate tick chains).
void main() {
  FoundryTuiModel buildModel({
    List<GitHubIssue>? issues,
    List<FactoryRun>? history,
    FactoryRun? activeRun,
  }) {
    final tempDir = Directory.systemTemp.createTempSync('foundry_spinner_test_');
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
    );
  }

  KeyPressMsg charKey(String ch) =>
      KeyPressMsg(TeaKey(code: KeyCode.rune, text: ch));

  KeyPressMsg specialKey(KeyCode code) => KeyPressMsg(TeaKey(code: code));

  List<String> plainLines(FoundryTuiModel model) => model
      .view()
      .content
      .replaceAll(RegExp(r'\x1b\[[0-9;]*m'), '')
      .split('\n')
      .map((l) => l.trimRight())
      .toList();

  /// Extracts the spinner frame from the line containing [marker], or null
  /// when no such line exists.
  String? frameOnLine(List<String> lines, String marker) {
    for (final line in lines) {
      if (line.contains(marker)) {
        for (final frame in const ['▁', '▂', '▃', '▄', '▅', '▆', '▇', '█']) {
          if (line.contains(frame)) return frame;
        }
        return null;
      }
    }
    return null;
  }

  /// A running run for issue #1 with one node in the running state, so the
  /// run pane renders a node spinner and the issues list renders a running
  /// status icon.
  FactoryRun runningRun() => FactoryRun(
        runId: 'issue-1-running',
        repo: 'example/foundry-demo',
        issueNumber: 1,
        issueTitle: 'First issue',
        branch: 'foundry/issue-1-running',
        baseBranch: 'main',
        worktreePath: '/tmp/wt1',
        startedAt: DateTime(2026, 12, 31, 9),
        outcome: RunOutcome.running,
        nodeStatuses: {
          for (final n in GraphNode.values)
            n: n == GraphNode.plan ? NodeStatus.running : NodeStatus.pending,
        },
      );

  group('spinner frame mapping', () {
    const expected = [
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
    ];

    test('spinnerFrameForTick maps ticks 0-13 and wraps after 14', () {
      for (var tick = 0; tick < expected.length; tick++) {
        expect(spinnerFrameForTick(tick), expected[tick], reason: 'tick $tick');
      }
      expect(spinnerFrameForTick(14), '▁');
      expect(spinnerFrameForTick(15), '▂');
      expect(spinnerFrameForTick(27), '▂');
      expect(spinnerFrameForTick(28), '▁');
    });

    test('model.spinnerFrame derives from spinnerTick via copyWith', () {
      final base = buildModel();
      for (var tick = 0; tick < expected.length; tick++) {
        expect(
          base.copyWith(spinnerTick: tick).spinnerFrame,
          expected[tick],
          reason: 'tick $tick',
        );
      }
      expect(base.copyWith(spinnerTick: 14).spinnerFrame, '▁');
      expect(base.copyWith(spinnerTick: 15).spinnerFrame, '▂');
      expect(base.copyWith(spinnerTick: 27).spinnerFrame, '▂');
      expect(base.copyWith(spinnerTick: 28).spinnerFrame, '▁');
    });

    test('spinnerFrameInterval is the single 120ms definition', () {
      expect(spinnerFrameInterval, const Duration(milliseconds: 120));
    });
  });

  group('tick handler', () {
    test('spinnerTickMsg increments spinnerTick by exactly one', () {
      var model = buildModel().copyWith(spinnerTick: 4);
      final (next, cmd) = model.update(model.spinnerTickMsg());
      model = next as FoundryTuiModel;
      expect(model.spinnerTick, 5);
      expect(model.spinnerFrame, '▆');
      // The handler re-arms the single periodic source exactly once
      // (dart_tui's `every` is one-shot), so it must return a non-null
      // follow-up Cmd even with no queued run events.
      expect(cmd, isNotNull);
    });

    test('tick handler re-arms the periodic source on every dispatch', () {
      // AC-2 / AC-5: the sole periodic source is `every(spinnerFrameInterval,
      // ...)` scheduled once from init() and re-armed exactly once by this
      // handler. With no queued run events the returned Cmd must be
      // non-null on every dispatch (the re-arm), so the chain continues
      // instead of stopping after one frame.
      var model = buildModel();
      for (var i = 1; i <= 16; i++) {
        final (next, cmd) = model.update(model.spinnerTickMsg());
        model = next as FoundryTuiModel;
        expect(model.spinnerTick, i);
        expect(cmd, isNotNull, reason: 'tick $i must re-arm the periodic source');
      }
    });

    test('repeated tick dispatches each increment once', () {
      var model = buildModel();
      for (var i = 1; i <= 16; i++) {
        final (next, _) = model.update(model.spinnerTickMsg());
        model = next as FoundryTuiModel;
        expect(model.spinnerTick, i);
      }
      expect(model.spinnerFrame, '▃'); // tick 16 wraps to frame 2
    });

    test('tick advances with only chatBusy, only modelsLoading, or only summary loading', () {
      // AC-5: the re-arm is unconditional, so the tick advances (and the
      // chain continues) with any single spinner-visible state active,
      // without isBusy or an active run.
      final chatOnly = buildModel().copyWith(chatBusy: true);
      final (chatNext, chatCmd) = chatOnly.update(chatOnly.spinnerTickMsg());
      expect((chatNext as FoundryTuiModel).spinnerTick, 1);
      expect(chatCmd, isNotNull);

      final modelsOnly = buildModel().copyWith(modelsLoading: true);
      final (modelsNext, modelsCmd) = modelsOnly.update(modelsOnly.spinnerTickMsg());
      expect((modelsNext as FoundryTuiModel).spinnerTick, 1);
      expect(modelsCmd, isNotNull);

      final summaryOnly = buildModel().copyWith(summaryLoadingIssues: {1});
      final (summaryNext, summaryCmd) = summaryOnly.update(summaryOnly.spinnerTickMsg());
      expect((summaryNext as FoundryTuiModel).spinnerTick, 1);
      expect(summaryCmd, isNotNull);
    });
  });

  group('unrelated messages do not advance the spinner', () {
    test('key presses leave spinnerTick and spinnerFrame unchanged', () {
      var model = buildModel().copyWith(spinnerTick: 3, isBusy: true);

      void dispatch(Msg msg) {
        final (next, _) = model.update(msg);
        model = next as FoundryTuiModel;
        expect(model.spinnerTick, 3, reason: 'after $msg');
        expect(model.spinnerFrame, '▄');
      }

      // Issues navigation.
      dispatch(charKey('j'));
      dispatch(charKey('k'));
      dispatch(specialKey(KeyCode.down));
      dispatch(specialKey(KeyCode.up));
      dispatch(charKey('w'));
      dispatch(charKey('['));
      dispatch(charKey(']'));
      // Help / settings toggles.
      dispatch(charKey('?'));
      dispatch(charKey('?'));
      dispatch(charKey('s'));
      dispatch(charKey('s'));
      // Chat focus, then chat-local keys.
      dispatch(charKey('c'));
      dispatch(charKey('h'));
      dispatch(charKey('i'));
      dispatch(specialKey(KeyCode.enter));
      dispatch(specialKey(KeyCode.tab));
      dispatch(specialKey(KeyCode.escape));
    });

    test('WindowSizeMsg leaves spinnerTick unchanged', () {
      final model = buildModel().copyWith(spinnerTick: 7);
      final (next, cmd) = model.update(WindowSizeMsg(120, 40));
      final updated = next as FoundryTuiModel;
      expect(updated.spinnerTick, 7);
      expect(updated.spinnerFrame, '█');
      expect(updated.width, 120);
      expect(updated.height, 40);
      // A resize must not schedule a spinner tick (or any Cmd).
      expect(cmd, isNull);
    });

    test('completion messages leave spinnerTick and spinnerFrame unchanged', () {
      final base = buildModel().copyWith(
        spinnerTick: 5,
        isBusy: true,
        chatBusy: true,
        chatRequestId: 3,
        modelsLoading: true,
        summaryLoadingIssues: {1},
      );

      void dispatch(Msg msg) {
        final (next, _) = base.update(msg);
        final updated = next as FoundryTuiModel;
        expect(updated.spinnerTick, 5, reason: 'after $msg');
        expect(updated.spinnerFrame, '▆');
      }

      dispatch(base.modelsLoadedMsg(['model-a']));
      dispatch(base.modelsErrorMsg('boom'));
      dispatch(
        base.summaryLoadedMsg(
          issueNumber: 1,
          fingerprint: IssueSummaryCache.fingerprintFor(base.selectedIssue!),
          summary: 'Loaded summary',
        ),
      );
      dispatch(base.summaryErrorMsg(issueNumber: 1));
      dispatch(
        base.chatReplyMsg(reply: const ChatReply(reply: 'ok'), requestId: 3),
      );
      dispatch(base.chatErrorMsg(message: 'boom', requestId: 3));
      dispatch(base.runEventMsg(const LogEvent(runId: 'run-1', message: 'log line')));
    });

    test('non-tick updates return no spinner tick command', () {
      // AC-2 / AC-5: only init() and the _RunTickMsg handler schedule the
      // periodic source. Cmd is opaque, so this asserts the observable
      // proxy: non-tick updates that do not legitimately need a follow-up
      // Cmd return null, and none of them advances spinnerTick.
      // Both issues already summary-loading, so navigation does not
      // legitimately schedule a summary-debounce Cmd either.
      final model = buildModel()
          .copyWith(spinnerTick: 2, isBusy: true, summaryLoadingIssues: {1, 2});
      for (final msg in [
        WindowSizeMsg(120, 40),
        charKey('j'),
        charKey('k'),
        specialKey(KeyCode.down),
        specialKey(KeyCode.up),
        charKey('w'),
        charKey('['),
        charKey(']'),
        charKey('?'),
        charKey('?'),
        charKey('s'),
        charKey('s'),
      ]) {
        final (next, cmd) = model.update(msg);
        expect((next as FoundryTuiModel).spinnerTick, 2, reason: 'after $msg');
        expect(cmd, isNull, reason: 'after $msg');
      }
    });

    test('repeated view() calls without a tick produce an identical frame', () {
      final model = buildModel().copyWith(
        spinnerTick: 13,
        isBusy: true,
        chatBusy: true,
        showChat: true,
        summaryLoadingIssues: {1},
      );
      final first = model.view().content;
      final second = model.view().content;
      final third = model.view().content;
      expect(second, first);
      expect(third, first);
      expect(model.spinnerTick, 13);
      expect(first, contains('▂'));
    });
  });

  group('cross-pane consistency', () {
    test('all visible spinners show the same frame and advance together', () {
      final run = runningRun();
      final model = buildModel(activeRun: run).copyWith(
        width: 140,
        height: 40,
        showChat: true,
        isBusy: true,
        chatBusy: true,
        summaryLoadingIssues: {1},
        spinnerTick: 13,
      );

      final lines = plainLines(model);
      // Header "working" spinner (isBusy || chatBusy).
      expect(frameOnLine(lines, 'working'), '▂');
      // Chat status spinner (chatBusy).
      expect(frameOnLine(lines, 'thinking...'), '▂');
      // Summary caption spinner (summaryLoadingIssues).
      expect(frameOnLine(lines, 'Summarizing…'), '▂');
      // Issues-list running icon for the active run.
      expect(frameOnLine(lines, '#1 First issue'), '▂');

      // Exactly one occurrence per spinner site, no other frames present.
      final content = lines.join('\n');
      expect('▂'.allMatches(content).length, 4);
      for (final frame in const ['▁', '▃', '▄', '▅', '▆', '▇', '█']) {
        expect(content, isNot(contains(frame)), reason: 'frame $frame');
      }

      // Run-detail node spinner (NodeStatus.running) uses the same frame.
      final detailLines = plainLines(model.copyWith(runDetailRunId: run.runId));
      expect(frameOnLine(detailLines, 'Plan'), '▂');

      // Advancing by one tick wraps every site to the first frame.
      final (next, _) = model.update(model.spinnerTickMsg());
      final advanced = next as FoundryTuiModel;
      expect(advanced.spinnerTick, 14);
      final advancedLines = plainLines(advanced);
      expect(frameOnLine(advancedLines, 'working'), '▁');
      expect(frameOnLine(advancedLines, 'thinking...'), '▁');
      expect(frameOnLine(advancedLines, 'Summarizing…'), '▁');
      expect(frameOnLine(advancedLines, '#1 First issue'), '▁');
      final advancedContent = advancedLines.join('\n');
      expect('▁'.allMatches(advancedContent).length, 4);
      expect(advancedContent, isNot(contains('▂')));

      final advancedDetailLines =
          plainLines(advanced.copyWith(runDetailRunId: run.runId));
      expect(frameOnLine(advancedDetailLines, 'Plan'), '▁');
    });

    test('a generic 0 to 1 advance moves every site by exactly one frame', () {
      final run = runningRun();
      final model = buildModel(activeRun: run).copyWith(
        width: 140,
        height: 40,
        showChat: true,
        isBusy: true,
        chatBusy: true,
        summaryLoadingIssues: {1},
        spinnerTick: 0,
      );
      final before = plainLines(model);
      expect(frameOnLine(before, 'working'), '▁');
      expect(frameOnLine(before, 'thinking...'), '▁');
      expect(frameOnLine(before, 'Summarizing…'), '▁');
      expect(frameOnLine(before, '#1 First issue'), '▁');
      expect(
        frameOnLine(plainLines(model.copyWith(runDetailRunId: run.runId)), 'Plan'),
        '▁',
      );

      final (next, _) = model.update(model.spinnerTickMsg());
      final afterModel = next as FoundryTuiModel;
      final after = plainLines(afterModel);
      expect(frameOnLine(after, 'working'), '▂');
      expect(frameOnLine(after, 'thinking...'), '▂');
      expect(frameOnLine(after, 'Summarizing…'), '▂');
      expect(frameOnLine(after, '#1 First issue'), '▂');
      expect(
        frameOnLine(
          plainLines(afterModel.copyWith(runDetailRunId: run.runId)),
          'Plan',
        ),
        '▂',
      );
    });

    test('settings modelsLoading spinner matches spinnerFrameForTick', () {
      final model = buildModel().copyWith(
        showSettings: true,
        modelsLoading: true,
        spinnerTick: 13,
      );
      final lines = plainLines(model);
      expect(frameOnLine(lines, 'Available Models'), '▂');
      expect(frameOnLine(lines, 'Available Models'), spinnerFrameForTick(13));

      final (next, _) = model.update(model.spinnerTickMsg());
      final advancedLines = plainLines(next as FoundryTuiModel);
      expect(frameOnLine(advancedLines, 'Available Models'), '▁');
      expect(frameOnLine(advancedLines, 'Available Models'), spinnerFrameForTick(14));
    });
  });

  group('tick scheduling regression guard', () {
    test('foundry_tui.dart only schedules _RunTickMsg in init() and _RunTickMsg handler', () {
      final raw = File('lib/src/tui/foundry_tui.dart').readAsStringSync();
      // Strip block and line comments so prose mentions do not trigger false positives.
      final code = raw
          .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
          .replaceAll(RegExp(r'//.*$', multiLine: true), '');

      // No stray tick(..., _RunTickMsg) calls anywhere, including multi-line calls.
      final strayTicks = RegExp(r'\btick\s*\([^;]*?_RunTickMsg\b')
          .allMatches(code)
          .map((m) => m.group(0)!.replaceAll(RegExp(r'\s+'), ' '))
          .toList();
      expect(strayTicks, isEmpty, reason: 'stray tick() calls found');

      // Only init() and the _RunTickMsg handler schedule every(..., _RunTickMsg).
      final everySchedules = RegExp(r'\bevery\s*\([^;]*?_RunTickMsg\b')
          .allMatches(code)
          .map((m) => m.group(0)!.replaceAll(RegExp(r'\s+'), ' '))
          .toList();
      expect(
        everySchedules,
        hasLength(2),
        reason: 'expected exactly init() and _RunTickMsg handler, got $everySchedules',
      );
      for (final match in everySchedules) {
        expect(
          match,
          contains('every(spinnerFrameInterval, (_) => const _RunTickMsg'),
        );
      }
    });
  });
}
