import 'dart:async';
import 'dart:io';

import 'package:dart_tui/dart_tui.dart';
import 'package:meta/meta.dart';

import '../config/foundry_config.dart';
import '../engine/agent_graph.dart';
import '../engine/agent_role.dart';
import '../engine/factory_chat_agent.dart';
import '../engine/issue_summary_cache.dart';
import '../engine/notifier.dart';
import '../engine/run_scheduler.dart';
import '../engine/stack_dependencies.dart';
import '../github/github_client.dart';
import '../llm/llm_client.dart';
import '../llm/lm_studio_client.dart';
import '../llm/mock_llm_client.dart';
import '../models/agent_chat.dart';
import '../models/events.dart';
import '../models/factory_state.dart';
import '../models/issue.dart';
import 'issue_tree.dart';
import 'line_editor.dart';
import 'settings_state.dart';
import 'workstream_board.dart';

/// Top-level views in the Foundry TUI.
enum TuiView {
  chat('Chat'),
  issues('Issues');

  const TuiView(this.label);
  final String label;
}

/// Inline form state used for manual issue create/edit/delete inside Issues view.
enum IssueFormMode {
  none,
  createTitle,
  createBody,
  editTitle,
  editBody,
  confirmDelete,
}

/// Editable text field inside the Settings menu.
enum SettingsEditField {
  none,
  baseUrl,
  customModel,
  timeoutSeconds,
  roleModel,
}

final class _IssuesLoadedMsg extends Msg {
  const _IssuesLoadedMsg(this.issues, {this.repo = '', this.statusOverride});
  final List<GitHubIssue> issues;
  final String repo;
  final String? statusOverride;
}

final class _HistoryLoadedMsg extends Msg {
  const _HistoryLoadedMsg(this.runs);
  final List<FactoryRun> runs;
}

final class _PrStatesLoadedMsg extends Msg {
  const _PrStatesLoadedMsg(this.states);
  final Map<int, String> states;
}

final class _RunsDirChangedMsg extends Msg {
  const _RunsDirChangedMsg();
}

final class _ModelsLoadedMsg extends Msg {
  const _ModelsLoadedMsg(this.models);
  final List<String> models;
}

final class _ModelsErrorMsg extends Msg {
  const _ModelsErrorMsg(this.message);
  final String message;
}

final class _TriageDoneMsg extends Msg {
  const _TriageDoneMsg(this.result);
  final TriageResult result;
}

final class _IssueActionDoneMsg extends Msg {
  const _IssueActionDoneMsg(this.statusMessage);
  final String statusMessage;
}

final class _RunDeletedMsg extends Msg {
  const _RunDeletedMsg(this.runId, this.statusMessage);
  final String runId;
  final String statusMessage;
}

final class _PruneDoneMsg extends Msg {
  const _PruneDoneMsg(this.deletedRunIds, this.statusMessage);
  final Set<String> deletedRunIds;
  final String statusMessage;
}

final class _RunEventMsg extends Msg {
  const _RunEventMsg(this.event);
  final RunEvent event;
}

final class _MergeDoneMsg extends Msg {
  const _MergeDoneMsg(this.run);
  final FactoryRun run;
}

/// Completion of a chat request. Public so tests can drive the real
/// `update()` path; production code creates these only in `_sendChatCmd`.
final class ChatReplyMsg extends Msg {
  const ChatReplyMsg(this.reply, {required this.requestId});
  final ChatReply reply;
  final int requestId;
}

/// Failure of a chat request. Public so tests can drive the real
/// `update()` path; production code creates these only in `_sendChatCmd`.
final class ChatErrorMsg extends Msg {
  const ChatErrorMsg(this.message, {required this.requestId});
  final String message;
  final int requestId;
}

final class _ErrorMsg extends Msg {
  const _ErrorMsg(this.message);
  final String message;
}

/// A reserved run whose dispatch failed or was dropped before `engine.run`
/// made progress. The scheduler has already reverted it to queued and
/// released its slot; the model just surfaces the error.
final class _DispatchRolledBackMsg extends Msg {
  const _DispatchRolledBackMsg(this.runId, this.message);
  final String runId;
  final String message;
}

final class _RunTickMsg extends Msg {
  const _RunTickMsg();
}

final class _SummaryDebounceMsg extends Msg {
  const _SummaryDebounceMsg({
    required this.issueNumber,
    required this.fingerprint,
    required this.requestId,
  });
  final int issueNumber;
  final String fingerprint;
  final int requestId;
}

final class _SummaryLoadedMsg extends Msg {
  const _SummaryLoadedMsg({
    required this.issueNumber,
    required this.fingerprint,
    required this.summary,
  });
  final int issueNumber;
  final String fingerprint;
  final String summary;
}

final class _SummaryErrorMsg extends Msg {
  const _SummaryErrorMsg({required this.issueNumber});
  final int issueNumber;
}

final class _SummariesCacheLoadedMsg extends Msg {
  const _SummariesCacheLoadedMsg(this.entries);
  final Map<int, CachedIssueSummary> entries;
}

/// Cohesive Foundry color palette using `dart_tui`'s [Style].
final class _Palette {
  static const accent = Style(
    foregroundRgb: RgbColor(245, 166, 35),
    isBold: true,
  );
  static const header = Style(
    foregroundRgb: RgbColor(248, 250, 252),
    backgroundRgb: RgbColor(30, 36, 48),
    isBold: true,
  );
  static const badgeMock = Style(
    foregroundRgb: RgbColor(250, 204, 21),
    backgroundRgb: RgbColor(66, 52, 16),
    isBold: true,
  );
  static const badgeLive = Style(
    foregroundRgb: RgbColor(74, 222, 128),
    backgroundRgb: RgbColor(20, 56, 36),
    isBold: true,
  );
  static const border = Style(
    foregroundRgb: RgbColor(75, 85, 105),
  );
  static const muted = Style(
    foregroundRgb: RgbColor(138, 148, 166),
  );
  static const ok = Style(
    foregroundRgb: RgbColor(74, 222, 128),
    isBold: true,
  );
  static const warn = Style(
    foregroundRgb: RgbColor(250, 204, 21),
    isBold: true,
  );
  static const err = Style(
    foregroundRgb: RgbColor(248, 113, 113),
    isBold: true,
  );
  static const selectedRow = Style(
    foregroundRgb: RgbColor(255, 255, 255),
    backgroundRgb: RgbColor(45, 58, 78),
    isBold: true,
  );
  static const sectionTitle = Style(
    foregroundRgb: RgbColor(147, 197, 253),
    isBold: true,
  );
  static const userLabel = Style(
    foregroundRgb: RgbColor(125, 211, 252),
    isBold: true,
  );
  static const footerBar = Style(
    foregroundRgb: RgbColor(190, 200, 216),
    backgroundRgb: RgbColor(24, 29, 39),
  );
}

const _spinnerFrames = [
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

/// The single definition site for the spinner frame interval.
///
/// Every spinner in the TUI advances at this rate and no other rate: all
/// render sites derive their frame exclusively from [FoundryTuiModel.spinnerTick]
/// via [spinnerFrameForTick], and the tick is driven by exactly one periodic
/// chain — `every(spinnerFrameInterval, ...)` scheduled once from
/// [FoundryTuiModel.init] and re-armed exactly once, unconditionally, by the
/// `_RunTickMsg` handler (dart_tui's `every` is one-shot: it sends a single
/// message, so the handler must return it again for the chain to continue).
/// No other `update()` branch schedules a spinner tick, so repeated
/// `update()` calls cannot stack duplicate tick chains. There is no
/// intentional rate difference between spinner sites.
///
/// 120 ms per frame gives ~8.3 fps (~1.68 s per full 14-frame cycle).
const Duration spinnerFrameInterval = Duration(milliseconds: 120);

/// The spinner frame for [tick], wrapping after the 14-frame cycle.
///
/// This is the only place `_spinnerFrames` is indexed; every render site
/// must go through this helper (or [FoundryTuiModel.spinnerFrame]) so all
/// spinners show the same frame for the same tick.
String spinnerFrameForTick(int tick) => _spinnerFrames[tick % _spinnerFrames.length];

/// Elm-style model powering Foundry's single-view terminal UI.
///
/// The left ~2/3 stacks the navigable Issues list (with an inline AI summary
/// caption for the highlighted issue and each run's status rendered inline
/// on its row) above the Issue detail. The right ~1/3 hosts a persistent
/// Agent Chat pane. Press `w` to swap the Issues list to closed/unlisted
/// runs, and Enter on a focused run to open its detail view.
final class FoundryTuiModel extends Model {
  FoundryTuiModel({
    required this.engine,
    required this.github,
    RunScheduler? scheduler,
    FactoryChatAgent? chatAgent,
    IssueSummaryCache? summaryCache,
    this.repo,
    this.configPath,
    this.mockMode = false,
    this.activeView = TuiView.issues,
    this.issues = const [],
    this.selectedIndex = 0,
    this.selectedStackIssues = const [],
    this.showChat = false,
    this.showClosedRuns = false,
    this.closedRunIndex = 0,
    this.showHelp = false,
    this.showSettings = false,
    this.settingsIndex = 0,
    this.settingsEditField = SettingsEditField.none,
    this.settingsEditRole,
    this.settingsBuffer = '',
    this.availableModels = const [],
    this.modelsLoading = false,
    this.modelsError,
    this.chatFocused = false,
    this.chatInput = '',
    this.chatMessages = const [],
    this.pendingChatMessages = const [],
    this.chatScrollOffset = 0,
    this.issueFormMode = IssueFormMode.none,
    this.formBuffer = '',
    this.pendingIssueTitle = '',
    this.historyRuns = const [],
    this.triageResults = const {},
    this.issueSummaries = const {},
    this.summaryLoadingIssues = const {},
    this.summaryErrorIssues = const {},
    this.summaryRequestId = 0,
    this.activeRun,
    this.activeRunCancelToken,
    this.pendingDeleteRun,
    this.pendingPrunePlan,
    this.liveLogs = const [],
    this.runLogs = const {},
    this.logScrollOffset = 0,
    this.spinnerTick = 0,
    this.statusLine = 'Loading issues...',
    this.isBusy = false,
    this.chatBusy = false,
    this.chatRequestId = 0,
    this.width = 104,
    this.height = 32,
    this.leftPaneRatio = 0.67,
    this.issuesListRatio = 0.55,
    this.prStates = const {},
    this.chatPaneRatio = 0.60,
    this.watchRuns = false,
    this.watchCancel,
    this.onQuit,
    this.urlOpener,
    this.resolvedRepo = '',
    this.eventQueue,
    this.runEventQueues = const {},
    this.runDetailRunId,
    this.showQuitConfirm = false,
  })  : scheduler = scheduler ?? RunScheduler(engine: engine),
        summaryCache = summaryCache ?? IssueSummaryCache(engine.repoPath),
        chatAgent = chatAgent ??
            FactoryChatAgent(
              llm: engine.llm,
              github: github,
              runStore: engine.runStore,
              engine: engine,
              repo: repo,
            );

  final AgentGraphEngine engine;
  final RunScheduler scheduler;
  final GitHubClient github;
  final FactoryChatAgent chatAgent;
  final IssueSummaryCache summaryCache;
  final String? repo;
  final String? configPath;
  final bool mockMode;
  final TuiView activeView;
  final List<GitHubIssue> issues;
  final int selectedIndex;
  final List<int> selectedStackIssues;
  final bool showChat;
  final bool showClosedRuns;
  final int closedRunIndex;
  final bool showHelp;
  final bool showSettings;
  final int settingsIndex;
  final SettingsEditField settingsEditField;
  final AgentRole? settingsEditRole;
  final String settingsBuffer;
  final List<String> availableModels;
  final bool modelsLoading;
  final String? modelsError;
  final bool chatFocused;
  final String chatInput;
  final List<ChatMessage> chatMessages;

  /// FIFO queue of chat texts entered while a reply is in flight. They are
  /// dispatched one at a time as completions arrive, and are never shown as
  /// sent `You:` messages until dispatched.
  final List<String> pendingChatMessages;
  final int chatScrollOffset;
  final IssueFormMode issueFormMode;
  final String formBuffer;
  final String pendingIssueTitle;
  final List<FactoryRun> historyRuns;
  final Map<int, TriageResult> triageResults;
  final Map<int, CachedIssueSummary> issueSummaries;
  final Set<int> summaryLoadingIssues;
  final Set<int> summaryErrorIssues;
  final int summaryRequestId;
  final FactoryRun? activeRun;
  final RunCancelToken? activeRunCancelToken;
  final FactoryRun? pendingDeleteRun;
  final PrunePlan? pendingPrunePlan;
  final List<String> liveLogs;
  final Map<String, List<String>> runLogs;
  final int logScrollOffset;
  final int spinnerTick;
  final String statusLine;
  final bool isBusy;
  final bool chatBusy;
  final int chatRequestId;
  final int width;
  final int height;
  final double leftPaneRatio;
  final double issuesListRatio;
  final Map<int, String> prStates;
  final double chatPaneRatio;
  final bool watchRuns;
  final Future<void>? watchCancel;
  final void Function()? onQuit;
  final Future<void> Function(String url)? urlOpener;
  final String resolvedRepo;
  final List<RunEvent>? eventQueue;
  final Map<String, List<RunEvent>> runEventQueues;
  final bool showQuitConfirm;

  /// Run id whose detail view is currently open, or `null` when the list
  /// view is shown. Set/cleared only via [copyWith].
  final String? runDetailRunId;

  FoundryTuiModel copyWith({
    TuiView? activeView,
    List<GitHubIssue>? issues,
    int? selectedIndex,
    List<int>? selectedStackIssues,
    bool? showChat,
    bool? showClosedRuns,
    int? closedRunIndex,
    bool? showHelp,
    bool? showSettings,
    int? settingsIndex,
    SettingsEditField? settingsEditField,
    AgentRole? settingsEditRole,
    bool clearSettingsEditRole = false,
    String? settingsBuffer,
    List<String>? availableModels,
    bool? modelsLoading,
    String? modelsError,
    bool clearModelsError = false,
    AgentGraphEngine? engine,
    RunScheduler? scheduler,
    FactoryChatAgent? chatAgent,
    IssueSummaryCache? summaryCache,
    bool? mockMode,
    bool? chatFocused,
    String? chatInput,
    List<ChatMessage>? chatMessages,
    List<String>? pendingChatMessages,
    int? chatScrollOffset,
    IssueFormMode? issueFormMode,
    String? formBuffer,
    String? pendingIssueTitle,
    List<FactoryRun>? historyRuns,
    Map<int, TriageResult>? triageResults,
    Map<int, CachedIssueSummary>? issueSummaries,
    Set<int>? summaryLoadingIssues,
    Set<int>? summaryErrorIssues,
    int? summaryRequestId,
    FactoryRun? activeRun,
    bool clearActiveRun = false,
    RunCancelToken? activeRunCancelToken,
    bool clearCancelToken = false,
    FactoryRun? pendingDeleteRun,
    bool clearPendingDeleteRun = false,
    PrunePlan? pendingPrunePlan,
    bool clearPendingPrunePlan = false,
    List<String>? liveLogs,
    Map<String, List<String>>? runLogs,
    int? logScrollOffset,
    int? spinnerTick,
    String? statusLine,
    bool? isBusy,
    bool? chatBusy,
    int? chatRequestId,
    int? width,
    int? height,
    double? leftPaneRatio,
    double? issuesListRatio,
    Map<int, String>? prStates,
    double? chatPaneRatio,
    bool? watchRuns,
    Future<void>? watchCancel,
    void Function()? onQuit,
    Future<void> Function(String url)? urlOpener,
    String? resolvedRepo,
    List<RunEvent>? eventQueue,
    Map<String, List<RunEvent>>? runEventQueues,
    String? runDetailRunId,
    bool clearRunDetailRunId = false,
    bool? showQuitConfirm,
  }) =>
      FoundryTuiModel(
        engine: engine ?? this.engine,
        scheduler: scheduler ?? this.scheduler,
        github: github,
        chatAgent: chatAgent ?? this.chatAgent,
        summaryCache: summaryCache ?? this.summaryCache,
        repo: repo,
        configPath: configPath,
        mockMode: mockMode ?? this.mockMode,
        activeView: activeView ?? this.activeView,
        issues: issues ?? this.issues,
        selectedIndex: selectedIndex ?? this.selectedIndex,
        selectedStackIssues: selectedStackIssues ?? this.selectedStackIssues,
        showChat: showChat ?? this.showChat,
        showClosedRuns: showClosedRuns ?? this.showClosedRuns,
        closedRunIndex: closedRunIndex ?? this.closedRunIndex,
        showHelp: showHelp ?? this.showHelp,
        showSettings: showSettings ?? this.showSettings,
        settingsIndex: settingsIndex ?? this.settingsIndex,
        settingsEditField: settingsEditField ?? this.settingsEditField,
        settingsEditRole: clearSettingsEditRole
            ? null
            : (settingsEditRole ?? this.settingsEditRole),
        settingsBuffer: settingsBuffer ?? this.settingsBuffer,
        availableModels: availableModels ?? this.availableModels,
        modelsLoading: modelsLoading ?? this.modelsLoading,
        modelsError: clearModelsError ? null : (modelsError ?? this.modelsError),
        chatFocused: chatFocused ?? this.chatFocused,
        chatInput: chatInput ?? this.chatInput,
        chatMessages: chatMessages ?? this.chatMessages,
        pendingChatMessages: pendingChatMessages ?? this.pendingChatMessages,
        chatScrollOffset: chatScrollOffset ?? this.chatScrollOffset,
        issueFormMode: issueFormMode ?? this.issueFormMode,
        formBuffer: formBuffer ?? this.formBuffer,
        pendingIssueTitle: pendingIssueTitle ?? this.pendingIssueTitle,
        historyRuns: historyRuns ?? this.historyRuns,
        triageResults: triageResults ?? this.triageResults,
        issueSummaries: issueSummaries ?? this.issueSummaries,
        summaryLoadingIssues: summaryLoadingIssues ?? this.summaryLoadingIssues,
        summaryErrorIssues: summaryErrorIssues ?? this.summaryErrorIssues,
        summaryRequestId: summaryRequestId ?? this.summaryRequestId,
        activeRun: clearActiveRun ? null : (activeRun ?? this.activeRun),
        activeRunCancelToken: clearCancelToken
            ? null
            : (activeRunCancelToken ?? this.activeRunCancelToken),
        pendingDeleteRun: clearPendingDeleteRun
            ? null
            : (pendingDeleteRun ?? this.pendingDeleteRun),
        pendingPrunePlan: clearPendingPrunePlan
            ? null
            : (pendingPrunePlan ?? this.pendingPrunePlan),
        liveLogs: liveLogs ?? this.liveLogs,
        runLogs: runLogs ?? this.runLogs,
        logScrollOffset: logScrollOffset ?? this.logScrollOffset,
        spinnerTick: spinnerTick ?? this.spinnerTick,
        statusLine: statusLine ?? this.statusLine,
        isBusy: isBusy ?? this.isBusy,
        chatBusy: chatBusy ?? this.chatBusy,
        chatRequestId: chatRequestId ?? this.chatRequestId,
        width: width ?? this.width,
        height: height ?? this.height,
        leftPaneRatio: leftPaneRatio ?? this.leftPaneRatio,
        issuesListRatio: issuesListRatio ?? this.issuesListRatio,
        prStates: prStates ?? this.prStates,
        chatPaneRatio: chatPaneRatio ?? this.chatPaneRatio,
        watchRuns: watchRuns ?? this.watchRuns,
        watchCancel: watchCancel ?? this.watchCancel,
        onQuit: onQuit ?? this.onQuit,
        urlOpener: urlOpener ?? this.urlOpener,
        resolvedRepo: resolvedRepo ?? this.resolvedRepo,
        eventQueue: eventQueue ?? this.eventQueue,
        runEventQueues: runEventQueues ?? this.runEventQueues,
        runDetailRunId: clearRunDetailRunId
            ? null
            : (runDetailRunId ?? this.runDetailRunId),
        showQuitConfirm: showQuitConfirm ?? this.showQuitConfirm,
      );

  /// The current spinner frame, derived exclusively from [spinnerTick].
  ///
  /// Every spinner render site must use this (or [spinnerFrameForTick]) so
  /// all spinners advance in lockstep; never index `_spinnerFrames` directly
  /// or derive a frame from a local counter or the wall clock.
  String get spinnerFrame => spinnerFrameForTick(spinnerTick);

  /// Builds the sole spinner tick message, for tests.
  @visibleForTesting
  Msg spinnerTickMsg() => const _RunTickMsg();

  /// Builds a models-loaded message, for tests.
  @visibleForTesting
  Msg modelsLoadedMsg(List<String> models) => _ModelsLoadedMsg(models);

  /// Builds a models-error message, for tests.
  @visibleForTesting
  Msg modelsErrorMsg(String message) => _ModelsErrorMsg(message);

  /// Builds a summary-loaded message, for tests.
  @visibleForTesting
  Msg summaryLoadedMsg({
    required int issueNumber,
    required String fingerprint,
    required String summary,
  }) =>
      _SummaryLoadedMsg(
        issueNumber: issueNumber,
        fingerprint: fingerprint,
        summary: summary,
      );

  /// Builds a summary-error message, for tests.
  @visibleForTesting
  Msg summaryErrorMsg({required int issueNumber}) =>
      _SummaryErrorMsg(issueNumber: issueNumber);

  /// Builds a chat-reply message, for tests.
  @visibleForTesting
  Msg chatReplyMsg({required ChatReply reply, required int requestId}) =>
      ChatReplyMsg(reply, requestId: requestId);

  /// Builds a chat-error message, for tests.
  @visibleForTesting
  Msg chatErrorMsg({required String message, required int requestId}) =>
      ChatErrorMsg(message, requestId: requestId);

  /// Builds a run-event message, for tests.
  @visibleForTesting
  Msg runEventMsg(RunEvent event) => _RunEventMsg(event);

  /// Issues projected into a parent/child tree for display and navigation.
  List<IssueTreeNode> get issueTreeNodes => IssueTree.build(issues);

  IssueTreeNode? get selectedIssueNode {
    final nodes = issueTreeNodes;
    if (nodes.isEmpty) return null;
    return nodes[selectedIndex.clamp(0, nodes.length - 1)];
  }

  GitHubIssue? get selectedIssue => selectedIssueNode?.issue;

  /// Non-approved runs shown in the Chat tab's right-side Workstreams pane.
  ///
  /// Deduplicates by `issueNumber`, keeping only the latest run per issue
  /// (so retrying an issue replaces its previous row instead of appending a
  /// duplicate).
  List<FactoryRun> get activeWorkstreams => WorkstreamBoard.project(
        historyRuns: historyRuns,
        activeRun: activeRun,
        prStates: prStates,
      );

  /// Number of runs currently awaiting human input (`ask_human`).
  int get awaitingInputCount => activeWorkstreams
      .where((r) => r.outcome == RunOutcome.awaitingInput)
      .length;

  /// Total unread agent messages across all persisted issue threads.
  int get totalUnreadMessages => engine.chatStore.totalUnread();

  /// Returns `true` when the Agent Chat pane for [issueNumber] is visibly open.
  bool isIssueChatVisible(int issueNumber) =>
      showChat &&
      !showClosedRuns &&
      !showSettings &&
      !showHelp &&
      selectedIssue?.number == issueNumber;

  /// Merges persisted agent messages (`notify_human`, `ask_human`, `reply`) for
  /// [contextIssue] with the current in-memory chat history.
  List<ChatMessage> _displayedChatMessages(GitHubIssue? contextIssue) {
    if (contextIssue == null) return chatMessages;
    final persisted = engine.chatStore.loadForIssue(contextIssue.number);
    if (persisted.isEmpty) return chatMessages;
    final formatted = <ChatMessage>[];
    for (final msg in persisted) {
      if (msg.kind == MessageKind.notify) {
        final sev = msg.severity != null && msg.severity != 'info'
            ? ' [${msg.severity}]'
            : '';
        formatted.add(
          ChatMessage(
            sender: '${msg.sender}$sev',
            text: msg.text,
          ),
        );
      } else if (msg.kind == MessageKind.ask) {
        final buf = StringBuffer('? ${msg.text}');
        if (!msg.answered && msg.options.isNotEmpty) {
          for (var i = 0; i < msg.options.length; i++) {
            buf.write('\n  ${i + 1}) ${msg.options[i]}');
          }
          buf.write('\n(Reply with a number or free text)');
        }
        formatted.add(ChatMessage(sender: msg.sender, text: buf.toString()));
      } else if (msg.kind == MessageKind.reply) {
        formatted.add(ChatMessage(sender: msg.sender, text: msg.text));
      }
    }
    if (formatted.isEmpty) return chatMessages;
    return [...formatted, ...chatMessages];
  }

  /// Number of active workstreams currently waiting for human approval.
  int get awaitingApprovalCount => activeWorkstreams
      .where((r) => r.outcome == RunOutcome.awaitingApproval)
      .length;

  /// Returns the latest non-approved run for [issueNumber], or `null` if none.
  FactoryRun? runForIssue(int issueNumber) => WorkstreamBoard.forIssue(
        issueNumber,
        historyRuns: historyRuns,
        activeRun: activeRun,
        prStates: prStates,
      );

  /// Returns the latest run for [issueNumber] across all outcomes (including
  /// [RunOutcome.approved] with no open PR), or `null` if the issue has no run.
  FactoryRun? latestRunForIssue(int issueNumber) =>
      WorkstreamBoard.latestRunForIssue(
        issueNumber,
        historyRuns: historyRuns,
        activeRun: activeRun,
      );

  /// Non-approved runs for closed/unlisted issues (not present in [issues]).
  List<FactoryRun> get closedRuns {
    final openNumbers = issues.map((i) => i.number).toSet();
    return activeWorkstreams
        .where((r) => !openNumbers.contains(r.issueNumber))
        .toList();
  }

  FactoryRun? get selectedClosedRun {
    final list = closedRuns;
    if (list.isEmpty) return null;
    return list[closedRunIndex.clamp(0, list.length - 1)];
  }

  /// Active/non-terminal run for the currently highlighted issue, if any.
  FactoryRun? get selectedIssueRun {
    final issue = selectedIssue;
    if (issue == null) return null;
    return runForIssue(issue.number);
  }

  /// Currently focused run based on whether closed/unlisted runs are shown.
  FactoryRun? get focusedRun =>
      showClosedRuns ? selectedClosedRun : selectedIssueRun;

  /// The latest run matching the opened detail view's runId, if any.
  ///
  /// Searches [historyRuns] and [activeRun] (the active run wins ties) so
  /// the detail view always shows the freshest snapshot for the opened run.
  /// Returns `null` when no detail view is open or the run has disappeared.
  FactoryRun? get detailRun {
    final id = runDetailRunId;
    if (id == null) return null;
    if (activeRun?.runId == id) return activeRun;
    FactoryRun? latest;
    for (final run in historyRuns) {
      if (run.runId != id) continue;
      if (latest == null || run.startedAt.isAfter(latest.startedAt)) {
        latest = run;
      }
    }
    return latest;
  }

  /// Footer hint for the `x` key on [run]: `x dequeue` for queued runs,
  /// `x stop` for running runs, and no hint for other outcomes.
  String? _xHintFor(FactoryRun? run) => switch (run?.outcome) {
        RunOutcome.queued => 'x dequeue',
        RunOutcome.running => 'x stop',
        _ => null,
      };

  /// Returns an immediate summary for [issue] from existing artifacts or cache,
  /// or `null` if none is available yet.
  String? existingSummaryFor(GitHubIssue issue) {
    final runBrief = runForIssue(issue.number)?.issueBrief?.summary.trim();
    if (runBrief != null && runBrief.isNotEmpty) return runBrief;
    final triage = triageResults[issue.number]?.summary.trim();
    if (triage != null && triage.isNotEmpty) return triage;
    final cached = issueSummaries[issue.number];
    if (cached != null &&
        cached.fingerprint == IssueSummaryCache.fingerprintFor(issue) &&
        cached.summary.trim().isNotEmpty) {
      return cached.summary.trim();
    }
    return null;
  }

  /// Returns live logs accumulated for [run], falling back to persisted logs.
  List<String> logsForRun(FactoryRun run) => runLogs[run.runId] ?? run.logs;

  Map<String, List<String>> _withRunLogs(String runId, List<String> logs) => {
        ...runLogs,
        runId: List<String>.from(logs),
      };

  Map<String, List<String>> _appendRunLog(
    String runId,
    String message, {
    List<String> fallback = const [],
  }) {
    final existing = runLogs[runId] ?? fallback;
    final next = List<String>.from(existing)..add(message);
    if (next.length > 400) next.removeAt(0);
    return {
      ...runLogs,
      runId: next,
    };
  }

  LlmProvider get currentProvider =>
      engine.llm.isMock ? LlmProvider.mock : LlmProvider.lmStudio;

  SettingsLayout get _settingsLayout =>
      SettingsLayout(availableModels: availableModels);

  @override
  Cmd? init() {
    scheduler.recoverStaleRuns();
    final (_, launches) = _dispatchQueuedLaunches();
    return batch([
      _loadIssuesCmd(),
      _loadHistoryCmd(),
      _loadPrStatesCmd(),
      _loadSummaryCacheCmd(),
      if (watchRuns) _watchRunsCmd(),
      ...launches,
      // The single periodic spinner tick source. It is scheduled exactly
      // once here, unconditionally (not gated on any busy/loading state),
      // so the spinner advances whenever any spinner-visible state is
      // active. dart_tui's `every` is one-shot, so the _RunTickMsg handler
      // re-arms it exactly once per tick; no other update() branch does,
      // so repeated update() calls cannot stack duplicate tick chains.
      every(spinnerFrameInterval, (_) => const _RunTickMsg()),
    ]);
  }

  @override
  (Model, Cmd?) update(Msg msg) {
    // Wheel/trackpad input: dart_tui 3.7.1 only delivers it as a distinct
    // MouseWheelMsg when mouse reporting is enabled (see runFoundryTui,
    // which passes withMouseCellMotion()). With mouse reporting off, the
    // terminal instead emulates wheel/trackpad scroll as plain up/down
    // arrow keys, which _handleKey would turn into Issues selection moves.
    // Swallow every wheel direction here so the Issues list never moves on
    // wheel/trackpad input; physical arrow keys and j/k still navigate.
    // Other panes keep their keyboard scrolling ([ ] for run logs, arrows
    // for Agent Chat), and wheel events are no-ops there too.
    if (msg is MouseWheelMsg &&
        _isWheelButton(msg.mouse.button) &&
        activeView == TuiView.issues &&
        !chatFocused &&
        !showClosedRuns &&
        !showHelp &&
        !showSettings &&
        issueFormMode == IssueFormMode.none &&
        pendingDeleteRun == null &&
        pendingPrunePlan == null) {
      return (this, null);
    }
    switch (msg) {
      case WindowSizeMsg(:final width, :final height):
        return (copyWith(width: width, height: height), null);

      case _SummariesCacheLoadedMsg(:final entries):
        final merged = {...entries, ...issueSummaries};
        final next = copyWith(issueSummaries: merged);
        final (withSummary, cmd) = next._maybeScheduleSummary();
        return (withSummary, cmd);

      case _SummaryDebounceMsg(:final issueNumber, :final fingerprint, :final requestId):
        if (requestId != summaryRequestId) return (this, null);
        final issue = issues.where((i) => i.number == issueNumber).firstOrNull;
        if (issue == null) return (this, null);
        if (IssueSummaryCache.fingerprintFor(issue) != fingerprint) {
          return (this, null);
        }
        if (existingSummaryFor(issue) != null ||
            summaryLoadingIssues.contains(issueNumber)) {
          return (this, null);
        }
        final nextLoading = {...summaryLoadingIssues, issueNumber};
        final nextErrors = Set<int>.from(summaryErrorIssues)..remove(issueNumber);
        return (
          copyWith(
            summaryLoadingIssues: nextLoading,
            summaryErrorIssues: nextErrors,
          ),
          _summarizeIssueCmd(issue, fingerprint),
        );

      case _SummaryLoadedMsg(:final issueNumber, :final fingerprint, :final summary):
        final nextSummaries = {
          ...issueSummaries,
          issueNumber: CachedIssueSummary(
            fingerprint: fingerprint,
            summary: summary,
            updatedAt: DateTime.now(),
          ),
        };
        final nextLoading = Set<int>.from(summaryLoadingIssues)..remove(issueNumber);
        final nextErrors = Set<int>.from(summaryErrorIssues)..remove(issueNumber);
        return (
          copyWith(
            issueSummaries: nextSummaries,
            summaryLoadingIssues: nextLoading,
            summaryErrorIssues: nextErrors,
          ),
          _saveSummaryCacheCmd(nextSummaries),
        );

      case _SummaryErrorMsg(:final issueNumber):
        final nextLoading = Set<int>.from(summaryLoadingIssues)..remove(issueNumber);
        final nextErrors = {...summaryErrorIssues, issueNumber};
        return (
          copyWith(
            summaryLoadingIssues: nextLoading,
            summaryErrorIssues: nextErrors,
          ),
          null,
        );

      case _IssuesLoadedMsg(:final issues, :final repo, :final statusOverride):
        final nextIdx =
            issues.isEmpty ? 0 : selectedIndex.clamp(0, issues.length - 1);
        final updated = copyWith(
          issues: issues,
          resolvedRepo: repo.isNotEmpty ? repo : resolvedRepo,
          selectedIndex: nextIdx,
          isBusy: false,
          statusLine: statusOverride ?? 'Loaded ${issues.length} issue(s).',
        );
        final closed = updated.closedRuns;
        final clampedClosedIdx =
            closed.isEmpty ? 0 : closedRunIndex.clamp(0, closed.length - 1);
        return updated
            .copyWith(closedRunIndex: clampedClosedIdx)
            ._maybeScheduleSummary();

      case _HistoryLoadedMsg(:final runs):
        final updated = copyWith(historyRuns: runs);
        final closed = updated.closedRuns;
        final nextClosedIdx =
            closed.isEmpty ? 0 : closedRunIndex.clamp(0, closed.length - 1);
        return (
          updated.copyWith(closedRunIndex: nextClosedIdx),
          null,
        );

      case _PrStatesLoadedMsg(:final states):
        return (copyWith(prStates: states), null);

      case _RunsDirChangedMsg():
        return (
          this,
          batch([
            _loadHistoryCmd(),
            if (watchRuns) _watchRunsCmd(),
          ]),
        );

      case _ModelsLoadedMsg(:final models):
        return (
          copyWith(
            availableModels: models,
            modelsLoading: false,
            clearModelsError: true,
            statusLine: 'Loaded ${models.length} model(s) from LM Studio.',
          ),
          null,
        );

      case _ModelsErrorMsg(:final message):
        return (
          copyWith(
            modelsLoading: false,
            modelsError: message,
            statusLine: 'Error loading models: $message',
          ),
          null,
        );

      case _TriageDoneMsg(:final result):
        final nextTriage = {...triageResults, result.issueNumber: result};
        return (
          copyWith(
            triageResults: nextTriage,
            isBusy: false,
            statusLine:
                'Triaged #${result.issueNumber}: ${result.decision.name} (${result.complexity})',
          ),
          null,
        );

      case _IssueActionDoneMsg(:final statusMessage):
        return (
          copyWith(
            isBusy: true,
            issueFormMode: IssueFormMode.none,
            formBuffer: '',
            pendingIssueTitle: '',
            statusLine: statusMessage,
          ),
          _loadIssuesCmd(),
        );

      case _RunDeletedMsg(:final runId, :final statusMessage):
        final isActive = activeRun?.runId == runId;
        final nextHistory =
            historyRuns.where((r) => r.runId != runId).toList();
        return (
          copyWith(
            isBusy: false,
            clearActiveRun: isActive,
            historyRuns: nextHistory,
            clearPendingDeleteRun: true,
            statusLine: statusMessage,
          ),
          _loadHistoryCmd(),
        );

      case _PruneDoneMsg(:final deletedRunIds, :final statusMessage):
        final isActiveDeleted =
            activeRun != null && deletedRunIds.contains(activeRun!.runId);
        final nextHistory = historyRuns
            .where((r) => !deletedRunIds.contains(r.runId))
            .toList();
        return (
          copyWith(
            isBusy: false,
            clearActiveRun: isActiveDeleted,
            historyRuns: nextHistory,
            clearPendingPrunePlan: true,
            statusLine: statusMessage,
          ),
          _loadHistoryCmd(),
        );

      case _RunEventMsg(:final event):
        return _applyRunEvent(event);

      case _MergeDoneMsg(:final run):
        final nextPrStates = {
          ...prStates,
          for (final pr in run.prs) pr.number: 'MERGED',
        };
        return (
          copyWith(
            clearActiveRun: activeRun?.runId == run.runId,
            prStates: nextPrStates,
            isBusy: false,
            liveLogs: [...liveLogs, '✓ Approved & merged run ${run.runId}.'],
            runLogs: _appendRunLog(
              run.runId,
              '✓ Approved & merged run ${run.runId}.',
              fallback: run.logs,
            ),
            statusLine: 'Approved & merged #${run.issueNumber} (${run.runId}).',
          ),
          batch([_loadHistoryCmd(), _loadIssuesCmd(), _loadPrStatesCmd()]),
        );

      case ChatReplyMsg(:final reply, :final requestId):
        if (requestId != chatRequestId) return (this, null);
        final nextMsgs = [
          ...chatMessages,
          for (final note in reply.toolNotes)
            ChatMessage(sender: 'tool', text: note, isTool: true),
          ChatMessage(sender: 'agent', text: reply.reply),
        ];
        final (chatW, _) = _chatPaneSize();
        final nextScrollOffset = chatScrollOffset > 0
            ? chatScrollOffset +
                (_wrapChatMessages(nextMsgs, chatW).length -
                    _wrapChatMessages(chatMessages, chatW).length)
            : 0;
        final followUps = <Cmd>[];
        if (reply.issuesMutated || reply.runsMutated || reply.createdRepo != null) {
          followUps.add(_loadIssuesCmd());
        }
        if (reply.runsMutated) followUps.add(_loadHistoryCmd());
        var nextModel = copyWith(
          chatMessages: nextMsgs,
          chatScrollOffset: nextScrollOffset,
          chatBusy: false,
          resolvedRepo: reply.createdRepo ?? resolvedRepo,
          chatRequestId: chatRequestId + 1,
          statusLine: reply.retryIssueNumber != null
              ? 'Starting retry run for #${reply.retryIssueNumber}...'
              : reply.createdRepo != null
                  ? 'Created repo ${reply.createdRepo}.'
                  : reply.configMutated
                      ? 'Reloaded foundry.yaml.'
                      : reply.runsMutated
                          ? 'Workstreams updated via chat.'
                          : reply.issuesMutated
                              ? 'Issues updated via chat — refreshing.'
                              : 'Agent replied.',
        );
        if (reply.configMutated) {
          final reloaded = FoundryConfig.load(
            engine.repoPath,
            configPath: configPath,
          );
          final (reloadedModel, closeCmd) = nextModel._applyLlmSettings(
            provider: reloaded.provider,
            config: reloaded,
            statusLine: nextModel.statusLine,
            persist: false,
          );
          nextModel = reloadedModel;
          if (closeCmd != null) followUps.add(closeCmd);
        } else if (reply.createdRepo != null) {
          final nextChat = FactoryChatAgent(
            llm: nextModel.engine.llm,
            github: nextModel.github,
            runStore: nextModel.engine.runStore,
            engine: nextModel.engine,
            repo: reply.createdRepo,
          );
          nextModel = nextModel.copyWith(chatAgent: nextChat);
        }
        final stopId = reply.stopRunId;
        if (stopId != null) {
          final cancelled = scheduler.cancel(stopId);
          nextModel = nextModel.copyWith(
            isBusy: scheduler.activeCount > 0,
            clearCancelToken: scheduler.activeCount == 0,
            statusLine: cancelled
                ? 'Stopped run $stopId.'
                : 'Could not stop run $stopId.',
          );
          followUps.add(_loadHistoryCmd());
        }
        final retryNum = reply.retryIssueNumber;
        if (retryNum != null) {
          final resumeRun = reply.resumeRunId != null
              ? engine.runStore.load(reply.resumeRunId!)
              : null;
          final cachedIssue =
              issues.where((i) => i.number == retryNum).firstOrNull ??
                  GitHubIssue(
                    number: retryNum,
                    title: resumeRun?.issueTitle ?? 'Issue #$retryNum',
                    body: '',
                    state: 'open',
                    labels: const [],
                    url: '',
                  );
          final result = scheduler.enqueue(
            cachedIssue,
            repo: resolvedRepo.isNotEmpty ? resolvedRepo : repo,
            resumeFrom: resumeRun,
          );
          if (result.wasStarted) {
            final queue = <RunEvent>[];
            final nextQueues =
                Map<String, List<RunEvent>>.from(nextModel.runEventQueues)
                  ..[result.run.runId] = queue;
            final startLog = resumeRun != null
                ? 'Resuming Foundry run ${result.run.runId} for #$retryNum...'
                : 'Restarting Foundry run for #$retryNum...';
            nextModel = nextModel.copyWith(
              isBusy: true,
              activeRun: result.run,
              activeRunCancelToken: result.cancelToken,
              runEventQueues: nextQueues,
              eventQueue: queue,
              liveLogs: [startLog],
              runLogs: nextModel._withRunLogs(result.run.runId, [startLog]),
              logScrollOffset: 0,
              statusLine: result.message ?? 'Starting #$retryNum...',
            );
            followUps.add(
              _launchRunCmd(
                cachedIssue,
                queue,
                runId: result.run.runId,
                cancelToken: result.cancelToken,
                resumeFrom: resumeRun,
              ),
            );
            followUps.add(_loadHistoryCmd());
          } else {
            nextModel = nextModel.copyWith(
              statusLine: result.message ?? 'Queued #$retryNum.',
            );
            followUps.add(_loadHistoryCmd());
          }
        }
        final (drainedModel, drainCmd) =
            _drainPendingChatMessage(nextModel, followUps);
        return (drainedModel, drainCmd);

      case ChatErrorMsg(:final message, :final requestId):
        if (requestId != chatRequestId) return (this, null);
        final nextModel = copyWith(
          chatMessages: [
            ...chatMessages,
            ChatMessage(sender: 'agent', text: 'Error: $message'),
          ],
          chatBusy: false,
          chatRequestId: chatRequestId + 1,
          statusLine: 'Error: $message',
        );
        final (drainedModel, drainCmd) =
            _drainPendingChatMessage(nextModel, const <Cmd>[]);
        return (drainedModel, drainCmd);

      case _RunTickMsg():
        // The sole spinnerTick increment. This handler also drains one
        // queued run event per tick (its other duty). It re-arms the
        // single `every(spinnerFrameInterval, ...)` chain exactly once,
        // unconditionally (never gated on isBusy/chatBusy/modelsLoading/
        // summaryLoadingIssues/activeRun), because dart_tui's `every` is
        // one-shot: without the re-arm the spinner would stop after one
        // frame. No other update() branch schedules a spinner tick, so
        // repeated update() calls cannot stack duplicate tick chains.
        var nextModel = copyWith(spinnerTick: spinnerTick + 1);
        final followUps = <Cmd>[];
        final activeQueues = <String, List<RunEvent>>{};
        for (final entry in runEventQueues.entries) {
          if (entry.value.isNotEmpty) {
            final next = entry.value.removeAt(0);
            final (updated, cmd) = nextModel._applyRunEvent(next);
            nextModel = updated as FoundryTuiModel;
            if (cmd != null) followUps.add(cmd);
          }
          if (entry.value.isNotEmpty || scheduler.isActive(entry.key)) {
            activeQueues[entry.key] = entry.value;
          }
        }
        final queue = eventQueue;
        if (queue != null && queue.isNotEmpty) {
          final next = queue.removeAt(0);
          final (updated, cmd) = nextModel._applyRunEvent(next);
          nextModel = updated as FoundryTuiModel;
          if (cmd != null) followUps.add(cmd);
        }
        nextModel = nextModel.copyWith(runEventQueues: activeQueues);
        // Re-arm the single periodic spinner source exactly once,
        // unconditionally, alongside any run-event follow-ups. This is
        // the only place besides init() that schedules a spinner tick.
        followUps.add(every(spinnerFrameInterval, (_) => const _RunTickMsg()));
        return (nextModel, batch(followUps));

      case _ErrorMsg(:final message):
        return (
          copyWith(
            isBusy: false,
            chatBusy: false,
            clearCancelToken: true,
            statusLine: 'Error: $message',
          ),
          null,
        );

      case _DispatchRolledBackMsg(:final message):
        return (
          copyWith(
            isBusy: scheduler.activeCount > 0,
            clearCancelToken: scheduler.activeCount == 0,
            statusLine: 'Error: $message',
          ),
          _loadHistoryCmd(),
        );

      case KeyPressMsg():
        if (showQuitConfirm) {
          return _handleQuitConfirmKey(msg.key);
        }
        if (runDetailRunId != null) {
          return _handleRunDetailKey(msg.key);
        }
        if (pendingPrunePlan != null) {
          return _handlePruneConfirmKey(msg.key);
        }
        if (pendingDeleteRun != null) {
          return _handleDeleteRunConfirmKey(msg.key);
        }
        if (issueFormMode != IssueFormMode.none) {
          return _handleIssueFormKey(msg);
        }
        if (showSettings) {
          return _handleSettingsKey(msg);
        }
        if (chatFocused) return _handleChatKey(msg);
        return _handleKey(msg.key);

      default:
        return (this, null);
    }
  }

  /// Dispatches the head of [pendingChatMessages] after an active chat
  /// completion, if any remain. [base] already carries the completion's
  /// appended message(s) and the advanced [chatRequestId]; [followUps] are
  /// the completion's own follow-up commands. When the queue is empty the
  /// model is returned unchanged (idle, no dispatch command). When a head is
  /// dispatched, the returned model keeps `chatBusy` true, resets
  /// `chatScrollOffset` to 0, and the returned command batches the follow-ups
  /// with the new `_sendChatCmd` (built from the updated history and the
  /// *current* `selectedIssue`/`focusedRun`) plus a tick.
  (FoundryTuiModel, Cmd?) _drainPendingChatMessage(
    FoundryTuiModel base,
    List<Cmd> followUps,
  ) {
    if (base.pendingChatMessages.isEmpty) {
      return (base, followUps.isEmpty ? null : batch(followUps));
    }
    final head = base.pendingChatMessages.first;
    final updatedHistory = [
      ...base.chatMessages,
      ChatMessage(sender: 'you', text: head),
    ];
    final focusedIssue = base.selectedIssue;
    final focusedTriage = focusedIssue != null
        ? base.triageResults[focusedIssue.number]
        : null;
    final nextModel = base.copyWith(
      chatMessages: updatedHistory,
      pendingChatMessages: base.pendingChatMessages.sublist(1),
      chatScrollOffset: 0,
      chatBusy: true,
      statusLine: 'Thinking...',
    );
    return (
      nextModel,
      batch([
        ...followUps,
        _sendChatCmd(
          updatedHistory,
          requestId: base.chatRequestId,
          focusedIssue: focusedIssue,
          focusedTriage: focusedTriage,
          focusedRun: base.focusedRun,
        ),
      ]),
    );
  }

  /// Whether [button] is a wheel/trackpad scroll direction.
  static bool _isWheelButton(MouseButton button) =>
      button == MouseButton.wheelUp ||
      button == MouseButton.wheelDown ||
      button == MouseButton.wheelLeft ||
      button == MouseButton.wheelRight;

  Cmd _quitCmd() {
    scheduler.cancelAllActive();
    activeRunCancelToken?.cancel();
    onQuit?.call();
    final currentLlm = engine.llm;
    if (currentLlm is LmStudioClient) {
      currentLlm.close();
    }
    return () => quit();
  }

  /// Handles keys while the quit-confirmation dialog is open.
  ///
  /// `y`/`Enter` confirm through the existing quit path; `n`/`Esc`/`q`
  /// dismiss the dialog preserving all other state; every other key
  /// (including `Ctrl+C`) is ignored so the dialog cannot stack or reopen.
  (Model, Cmd?) _handleQuitConfirmKey(String key) {
    if (key == 'y' || key == 'Y' || key == 'enter') {
      return (copyWith(showQuitConfirm: false), _quitCmd());
    }
    if (key == 'n' || key == 'N' || key == 'esc' || key == 'q') {
      return (copyWith(showQuitConfirm: false), null);
    }
    return (this, null);
  }

  /// Human-readable reasons quitting now would lose work, or empty when idle.
  ///
  /// Covers active/awaiting runs, an unsent chat draft, busy operations, and
  /// in-progress form/settings edits (the latter two only reachable via
  /// direct state construction, since text-entry modes never open the dialog).
  List<String> get quitAtRiskReasons {
    final reasons = <String>[];
    final atRisk = activeWorkstreams.where(
      (r) =>
          r.outcome == RunOutcome.running ||
          r.outcome == RunOutcome.awaitingInput ||
          r.outcome == RunOutcome.awaitingApproval,
    );
    for (final outcome in RunOutcome.values) {
      final count = atRisk.where((r) => r.outcome == outcome).length;
      if (count == 0) continue;
      final label = switch (outcome) {
        RunOutcome.running => 'running',
        RunOutcome.awaitingInput => 'awaiting input',
        RunOutcome.awaitingApproval => 'awaiting approval',
        _ => outcome.name,
      };
      reasons.add('$count run${count == 1 ? '' : 's'} $label');
    }
    if (chatInput.isNotEmpty) reasons.add('unsent chat draft');
    if (chatBusy) reasons.add('chat reply in progress');
    if (isBusy) reasons.add('operation in progress');
    if (issueFormMode != IssueFormMode.none) {
      reasons.add('in-progress issue form');
    }
    if (settingsEditField != SettingsEditField.none) {
      reasons.add('in-progress settings edit');
    }
    return reasons;
  }

  /// Handles keys while the run detail view is open.
  ///
  /// `Esc` closes only the detail view, preserving selection, scroll
  /// offsets, chat history/draft, and all other state. `[`/`]` and
  /// `PgUp`/`PgDn` scroll the log tail only. `o` opens the PR link in the
  /// browser for awaiting-approval or approved runs. `q`/`Ctrl+C` delegate
  /// to the quit-confirmation flow without clearing the detail flag. Every
  /// other key is ignored.
  (Model, Cmd?) _handleRunDetailKey(String key) {
    switch (key) {
      case 'esc':
        return (copyWith(clearRunDetailRunId: true), null);
      case '[' || 'pageup' || 'pgup':
        return (
          copyWith(logScrollOffset: (logScrollOffset + 4).clamp(0, 500)),
          null,
        );
      case ']' || 'pagedown' || 'pgdown' || 'pgdn':
        return (
          copyWith(logScrollOffset: (logScrollOffset - 4).clamp(0, 500)),
          null,
        );
      case 'o':
        return _openPrForRun(detailRun);
      case 'q' || 'ctrl+c':
        return (copyWith(showQuitConfirm: true), null);
      default:
        return (this, null);
    }
  }

  static bool _canOpenPr(FactoryRun? run) =>
      run != null &&
      (run.outcome == RunOutcome.awaitingApproval ||
          run.outcome == RunOutcome.approved) &&
      run.prs.any((pr) => pr.url.trim().isNotEmpty);

  /// Opens the primary PR URL for [run] in the system browser when [run] is
  /// awaiting approval or approved (completed).
  (Model, Cmd?) _openPrForRun(FactoryRun? run) {
    if (run == null) {
      return (copyWith(statusLine: 'No run selected.'), null);
    }
    if (run.outcome != RunOutcome.awaitingApproval &&
        run.outcome != RunOutcome.approved) {
      return (
        copyWith(
          statusLine:
              'Run ${run.runId} is not awaiting approval or completed.',
        ),
        null,
      );
    }
    final prs = run.prs.where((pr) => pr.url.trim().isNotEmpty).toList();
    if (prs.isEmpty) {
      return (
        copyWith(
          statusLine: 'No PR link available for #${run.issueNumber}.',
        ),
        null,
      );
    }
    final pr = prs.first;
    final multiSuffix = prs.length > 1 ? ' (1 of ${prs.length})' : '';
    final opener = urlOpener ?? _defaultOpenUrl;
    return (
      copyWith(
        statusLine: 'Opening PR #${pr.number}$multiSuffix in browser...',
      ),
      () async {
        try {
          await opener(pr.url);
          return _IssueActionDoneMsg(
            'Opened PR #${pr.number}$multiSuffix in browser.',
          );
        } catch (e) {
          return _ErrorMsg('Failed to open PR #${pr.number}: $e');
        }
      },
    );
  }

  static Future<void> _defaultOpenUrl(String url) async {
    final ProcessResult result;
    if (Platform.isMacOS) {
      result = await Process.run('open', [url]);
    } else if (Platform.isWindows) {
      result = await Process.run('cmd', ['/c', 'start', '', url]);
    } else {
      result = await Process.run('xdg-open', [url]);
    }
    if (result.exitCode != 0) {
      final stderr = result.stderr.toString().trim();
      throw ProcessException(
        Platform.isMacOS
            ? 'open'
            : (Platform.isWindows ? 'cmd' : 'xdg-open'),
        [url],
        stderr.isNotEmpty ? stderr : 'Exit code ${result.exitCode}',
        result.exitCode,
      );
    }
  }

  (Model, Cmd?) _handleDeleteRunConfirmKey(String key) {
    if (key == 'ctrl+c') return (copyWith(showQuitConfirm: true), null);
    final run = pendingDeleteRun;
    if (run == null) {
      return (copyWith(clearPendingDeleteRun: true), null);
    }
    if (key == 'y' || key == 'Y') {
      return (
        copyWith(
          clearPendingDeleteRun: true,
          isBusy: true,
          statusLine: 'Deleting run ${run.runId} & cleaning up...',
        ),
        _deleteRunCmd(run),
      );
    }
    return (
      copyWith(
        clearPendingDeleteRun: true,
        statusLine: 'Delete run cancelled.',
      ),
      null,
    );
  }

  (Model, Cmd?) _handlePruneConfirmKey(String key) {
    if (key == 'ctrl+c') return (copyWith(showQuitConfirm: true), null);
    final plan = pendingPrunePlan;
    if (plan == null || plan.isEmpty) {
      return (copyWith(clearPendingPrunePlan: true), null);
    }
    if (key == 'y' || key == 'Y') {
      return (
        copyWith(
          clearPendingPrunePlan: true,
          isBusy: true,
          statusLine: 'Pruning ${plan.total} stale run(s) & cleaning up...',
        ),
        _pruneRunsCmd(plan),
      );
    }
    return (
      copyWith(
        clearPendingPrunePlan: true,
        statusLine: 'Prune cancelled.',
      ),
      null,
    );
  }

  /// Normalizes a [TeaKey] into the `(key, text)` pair passed to
  /// [LineEditor.applyKey] by every text-input field.
  ///
  /// `dart_tui` already renders `KeyMod.ctrl`/`superKey`/`meta` backspace
  /// presses as `ctrl+backspace`/`super+backspace`/`meta+backspace` via
  /// [TeaKey.keystroke], and ctrl-modified rune keys as `ctrl+w`/`ctrl+u`,
  /// so those pass through unchanged. This helper additionally canonicalizes
  /// any `command+` alias (some terminals report the Command key that way)
  /// to `super+`, and falls back to the raw keystroke otherwise, so all
  /// editing branches share one derivation instead of ad-hoc handling.
  static (String, String) _editingKey(TeaKey event) {
    final key = event.keystroke();
    if (key.startsWith('command+')) {
      return ('super+${key.substring('command+'.length)}', event.text);
    }
    return (key, event.text);
  }

  (Model, Cmd?) _handleIssueFormKey(KeyPressMsg msg) {
    final key = msg.key;
    if (key == 'ctrl+c') return (copyWith(showQuitConfirm: true), null);
    if (key == 'esc') {
      return (
        copyWith(
          issueFormMode: IssueFormMode.none,
          formBuffer: '',
          pendingIssueTitle: '',
          statusLine: 'Cancelled.',
        ),
        null,
      );
    }

    if (issueFormMode == IssueFormMode.confirmDelete) {
      if (key == 'y' || key == 'Y') {
        final issue = selectedIssue;
        if (issue == null) {
          return (copyWith(issueFormMode: IssueFormMode.none), null);
        }
        return (
          copyWith(
            issueFormMode: IssueFormMode.none,
            isBusy: true,
            statusLine: 'Deleting #${issue.number}...',
          ),
          _deleteIssueCmd(issue.number),
        );
      }
      return (
        copyWith(issueFormMode: IssueFormMode.none, statusLine: 'Delete cancelled.'),
        null,
      );
    }

    if (key == 'enter') {
      final text = formBuffer.trim();
      switch (issueFormMode) {
        case IssueFormMode.createTitle:
          if (text.isEmpty) {
            return (copyWith(statusLine: 'Title cannot be empty.'), null);
          }
          return (
            copyWith(
              issueFormMode: IssueFormMode.createBody,
              pendingIssueTitle: text,
              formBuffer: '',
              statusLine: 'Enter issue body (Enter to create, Esc to cancel).',
            ),
            null,
          );
        case IssueFormMode.createBody:
          return (
            copyWith(
              issueFormMode: IssueFormMode.none,
              isBusy: true,
              statusLine: 'Creating issue...',
            ),
            _createIssueCmd(pendingIssueTitle, text),
          );
        case IssueFormMode.editTitle:
          final issue = selectedIssue;
          if (issue == null) {
            return (copyWith(issueFormMode: IssueFormMode.none), null);
          }
          return (
            copyWith(
              issueFormMode: IssueFormMode.editBody,
              pendingIssueTitle: text.isEmpty ? issue.title : text,
              formBuffer: issue.body,
              statusLine: 'Edit issue body (Enter to save, Esc to cancel).',
            ),
            null,
          );
        case IssueFormMode.editBody:
          final issue = selectedIssue;
          if (issue == null) {
            return (copyWith(issueFormMode: IssueFormMode.none), null);
          }
          return (
            copyWith(
              issueFormMode: IssueFormMode.none,
              isBusy: true,
              statusLine: 'Updating #${issue.number}...',
            ),
            _updateIssueCmd(issue.number, pendingIssueTitle, text),
          );
        default:
          return (this, null);
      }
    }

    final (editKey, editText) = _editingKey(msg.keyEvent);
    final edited = LineEditor.applyKey(
      formBuffer,
      key: editKey,
      text: editText,
    );
    if (edited != null) {
      return (copyWith(formBuffer: edited), null);
    }
    return (this, null);
  }

  static bool _isFocusIssuesChord(String key) => switch (key) {
        'cmd+shift+[' ||
        'cmd+{' ||
        'cmd+shift+{' ||
        'super+shift+[' ||
        'super+{' ||
        'super+shift+{' ||
        'meta+shift+[' ||
        'meta+{' ||
        'meta+shift+{' ||
        'alt+[' ||
        'alt+{' ||
        'alt+shift+[' =>
          true,
        _ => false,
      };

  static bool _isFocusChatChord(String key) => switch (key) {
        'cmd+shift+]' ||
        'cmd+}' ||
        'cmd+shift+}' ||
        'super+shift+]' ||
        'super+}' ||
        'super+shift+}' ||
        'meta+shift+]' ||
        'meta+}' ||
        'meta+shift+}' ||
        'alt+]' ||
        'alt+}' ||
        'alt+shift+]' =>
          true,
        _ => false,
      };

  (Model, Cmd?) _handleChatKey(KeyPressMsg msg) {
    final key = msg.key;
    if (key == 'ctrl+c') return (copyWith(showQuitConfirm: true), null);
    if (key == 'alt+shift+left' || key == 'shift+alt+left') {
      return (_resizePanes(-0.04), null);
    }
    if (key == 'alt+shift+right' || key == 'shift+alt+right') {
      return (_resizePanes(0.04), null);
    }
    if (key == 'ctrl+shift+up' || key == 'shift+ctrl+up') {
      return (_resizeIssuesPanes(-0.04), null);
    }
    if (key == 'ctrl+shift+down' || key == 'shift+ctrl+down') {
      return (_resizeIssuesPanes(0.04), null);
    }
    if (key == 'tab' || key == 'shift+tab' || _isFocusIssuesChord(key)) {
      return (
        copyWith(
          chatFocused: false,
          showChat: width < 72 ? false : showChat,
          statusLine: 'Issues focused.',
        ),
        null,
      );
    }
    if (_isFocusChatChord(key)) {
      return (this, null);
    }
    if (key == 'up') {
      return (_scrollChat(1), null);
    }
    if (key == 'down') {
      return (_scrollChat(-1), null);
    }
    if (key == 'pageup' || key == 'pgup') {
      return (_scrollChat(4), null);
    }
    if (key == 'pagedown' || key == 'pgdown' || key == 'pgdn') {
      return (_scrollChat(-4), null);
    }
    if (key == 'esc') {
      if (chatBusy) {
        return (
          copyWith(
            chatBusy: false,
            chatRequestId: chatRequestId + 1,
            chatFocused: false,
            showChat: false,
            statusLine: 'Cancelled generation and closed chat.',
          ),
          null,
        );
      }
      return (
        copyWith(
          chatFocused: false,
          showChat: false,
          statusLine: 'Chat hidden.',
        ),
        null,
      );
    }
    if (key == 'enter') {
      final text = chatInput.trim();
      if (text.isEmpty) return (this, null);
      if (text == '/clear') {
        if (selectedIssue != null) {
          engine.chatStore.clearIssue(selectedIssue!.number);
        }
        return (
          copyWith(
            chatMessages: const [],
            pendingChatMessages: const [],
            chatScrollOffset: 0,
            chatInput: '',
            // While busy, leave chatBusy/chatRequestId untouched so the
            // in-flight completion still lands (and idles with an empty
            // queue); when idle, invalidate any stale completion as before.
            chatRequestId: chatBusy ? chatRequestId : chatRequestId + 1,
            statusLine: 'Cleared chat history.',
          ),
          null,
        );
      }
      if (chatBusy) {
        final nextQueue = [...pendingChatMessages, text];
        return (
          copyWith(
            pendingChatMessages: nextQueue,
            chatInput: '',
            statusLine: 'Queued message (${nextQueue.length} waiting).',
          ),
          null,
        );
      }
      if (pendingChatMessages.isNotEmpty) {
        // Post-Esc drain: dispatch the queue head first and enqueue the new
        // input behind any remaining queued messages.
        final head = pendingChatMessages.first;
        final remaining = pendingChatMessages.sublist(1);
        final nextRequestId = chatRequestId + 1;
        final updatedHistory = [
          ...chatMessages,
          ChatMessage(sender: 'you', text: head),
        ];
        final focusedIssue = selectedIssue;
        final focusedTriage = focusedIssue != null
            ? triageResults[focusedIssue.number]
            : null;
        return (
          copyWith(
            chatMessages: updatedHistory,
            pendingChatMessages: [...remaining, text],
            chatScrollOffset: 0,
            chatInput: '',
            chatBusy: true,
            chatRequestId: nextRequestId,
            statusLine: 'Thinking...',
          ),
          batch([
            _sendChatCmd(
              updatedHistory,
              requestId: nextRequestId,
              focusedIssue: focusedIssue,
              focusedTriage: focusedTriage,
              focusedRun: focusedRun,
            ),
          ]),
        );
      }

      // Direct answer to a paused run's blocking ask_human question.
      final pausedRun = selectedIssueRun;
      final focusedIssue = selectedIssue;
      if (focusedIssue != null &&
          pausedRun != null &&
          pausedRun.outcome == RunOutcome.awaitingInput &&
          pausedRun.pendingQuestion != null) {
        final q = pausedRun.pendingQuestion!;
        final idx = int.tryParse(text);
        final answer = (idx != null && idx >= 1 && idx <= q.options.length)
            ? q.options[idx - 1]
            : text;
        engine.replyToRun(pausedRun, answer);
        engine.chatStore.markRead(focusedIssue.number);
        final enq = scheduler.enqueue(
          focusedIssue,
          repo: repo,
          resumeFrom: pausedRun,
        );
        final followUps = <Cmd>[_loadHistoryCmd()];
        var nextQueues = runEventQueues;
        if (enq.wasStarted && enq.cancelToken != null) {
          final queue = <RunEvent>[];
          nextQueues = Map<String, List<RunEvent>>.from(runEventQueues)
            ..[enq.run.runId] = queue;
          followUps.add(
            _launchRunCmd(
              focusedIssue,
              queue,
              runId: enq.run.runId,
              cancelToken: enq.cancelToken,
              resumeFrom: pausedRun,
            ),
          );
        }
        return (
          copyWith(
            activeRun: enq.run,
            runEventQueues: nextQueues,
            isBusy: scheduler.activeCount > 0,
            chatInput: '',
            chatScrollOffset: 0,
            statusLine: 'Replied to #${focusedIssue.number}: resuming...',
          ),
          batch(followUps),
        );
      }

      final nextRequestId = chatRequestId + 1;
      final updatedHistory = [
        ...chatMessages,
        ChatMessage(sender: 'you', text: text),
      ];
      final focusedTriage = focusedIssue != null
          ? triageResults[focusedIssue.number]
          : null;
      return (
        copyWith(
          chatMessages: updatedHistory,
          chatScrollOffset: 0,
          chatInput: '',
          chatBusy: true,
          chatRequestId: nextRequestId,
          statusLine: 'Thinking...',
        ),
        _sendChatCmd(
          updatedHistory,
          requestId: nextRequestId,
          focusedIssue: focusedIssue,
          focusedTriage: focusedTriage,
          focusedRun: focusedRun,
        ),
      );
    }
    final (editKey, editText) = _editingKey(msg.keyEvent);
    final edited = LineEditor.applyKey(
      chatInput,
      key: editKey,
      text: editText,
    );
    if (edited != null) {
      return (copyWith(chatInput: edited), null);
    }
    return (this, null);
  }

  (Model, Cmd?) _handleKey(String key) {
    if (_isFocusChatChord(key)) {
      if (!showChat) return (this, null);
      return (
        copyWith(
          chatFocused: true,
          showHelp: false,
          showSettings: false,
          statusLine: 'Chat focused.',
        ),
        null,
      );
    }
    if (_isFocusIssuesChord(key)) {
      return (
        copyWith(
          chatFocused: false,
          showHelp: false,
          statusLine: 'Issues focused.',
        ),
        null,
      );
    }

    switch (key) {
      case 'q' || 'ctrl+c':
        return (copyWith(showQuitConfirm: true), null);

      case 'alt+shift+left' || 'shift+alt+left':
        return (_resizePanes(-0.04), null);

      case 'alt+shift+right' || 'shift+alt+right':
        return (_resizePanes(0.04), null);

      case 'ctrl+shift+up' || 'shift+ctrl+up':
        return (_resizeIssuesPanes(-0.04), null);

      case 'ctrl+shift+down' || 'shift+ctrl+down':
        return (_resizeIssuesPanes(0.04), null);

      case 'c':
        if (showChat) {
          return (
            copyWith(
              showChat: false,
              chatFocused: false,
              showHelp: false,
              statusLine: 'Chat hidden.',
            ),
            null,
          );
        }
        return (
          copyWith(
            showChat: true,
            chatFocused: true,
            showHelp: false,
            statusLine: 'Chat focused.',
          ),
          null,
        );

      case 'i':
        return (
          copyWith(
            chatFocused: false,
            showClosedRuns: false,
            showHelp: false,
            statusLine: 'Issues focused.',
          ),
          null,
        );

      case 'w':
        final opening = !showClosedRuns;
        final closed = closedRuns;
        final nextIdx =
            closed.isEmpty ? 0 : closedRunIndex.clamp(0, closed.length - 1);
        return (
          copyWith(
            showClosedRuns: opening,
            closedRunIndex: nextIdx,
            chatFocused: false,
            showHelp: false,
            logScrollOffset: 0,
            statusLine: opening
                ? 'Showing ${closed.length} closed/unlisted run(s).'
                : 'Back to open issues.',
          ),
          null,
        );

      case '?':
        return (
          copyWith(
            showHelp: !showHelp,
            showSettings: false,
            settingsEditField: SettingsEditField.none,
            statusLine: !showHelp ? 'Help open.' : 'Closed help.',
          ),
          null,
        );

      case 's':
        final opening = !showSettings;
        final shouldLoadModels = opening &&
            currentProvider == LlmProvider.lmStudio &&
            availableModels.isEmpty &&
            !modelsLoading;
        return (
          copyWith(
            showSettings: opening,
            showHelp: false,
            settingsEditField: SettingsEditField.none,
            settingsBuffer: '',
            modelsLoading: shouldLoadModels ? true : modelsLoading,
            clearModelsError: shouldLoadModels,
            statusLine: opening ? 'Settings open.' : 'Closed settings.',
          ),
          shouldLoadModels ? _loadModelsCmd(engine.config.lmStudio) : null,
        );

      case 'esc':
        if (chatBusy) {
          return (
            copyWith(
              chatBusy: false,
              chatRequestId: chatRequestId + 1,
              statusLine: 'Cancelled generation.',
            ),
            null,
          );
        }
        if (showSettings) {
          return (
            copyWith(
              showSettings: false,
              settingsEditField: SettingsEditField.none,
              settingsBuffer: '',
              statusLine: 'Closed settings.',
            ),
            null,
          );
        }
        if (showHelp) {
          return (copyWith(showHelp: false, statusLine: 'Closed help.'), null);
        }
        if (showClosedRuns) {
          return (
            copyWith(
              showClosedRuns: false,
              logScrollOffset: 0,
              statusLine: 'Back to open issues.',
            ),
            null,
          );
        }
        return (this, null);

      case 'tab' || 'shift+tab':
        if (!showChat) return (this, null);
        return (
          copyWith(
            chatFocused: !chatFocused,
            showHelp: false,
            statusLine: !chatFocused ? 'Chat focused.' : 'Issues focused.',
          ),
          null,
        );

      case 'up' || 'k':
        if (showClosedRuns) {
          final closed = closedRuns;
          if (closed.isEmpty) return (this, null);
          final nextIdx = (closedRunIndex - 1).clamp(0, closed.length - 1);
          return (
            copyWith(
              closedRunIndex: nextIdx,
              logScrollOffset: nextIdx == closedRunIndex ? logScrollOffset : 0,
            ),
            null,
          );
        }
        if (issues.isEmpty) return (this, null);
        final nextIdx = (selectedIndex - 1).clamp(0, issues.length - 1);
        final updated = copyWith(
          selectedIndex: nextIdx,
          logScrollOffset: nextIdx == selectedIndex ? logScrollOffset : 0,
        );
        return nextIdx == selectedIndex
            ? (updated, null)
            : updated._maybeScheduleSummary();

      case 'down' || 'j':
        if (showClosedRuns) {
          final closed = closedRuns;
          if (closed.isEmpty) return (this, null);
          final nextIdx = (closedRunIndex + 1).clamp(0, closed.length - 1);
          return (
            copyWith(
              closedRunIndex: nextIdx,
              logScrollOffset: nextIdx == closedRunIndex ? logScrollOffset : 0,
            ),
            null,
          );
        }
        if (issues.isEmpty) return (this, null);
        final nextIdx = (selectedIndex + 1).clamp(0, issues.length - 1);
        final updated = copyWith(
          selectedIndex: nextIdx,
          logScrollOffset: nextIdx == selectedIndex ? logScrollOffset : 0,
        );
        return nextIdx == selectedIndex
            ? (updated, null)
            : updated._maybeScheduleSummary();

      case '[' || 'pageup' || 'pgup':
      case ']' || 'pagedown' || 'pgdown':
        // Log scrolling only applies while the run detail view is open;
        // _handleRunDetailKey handles it there. No-op in the list view.
        return (this, null);

      case 'n':
        if (!showClosedRuns && !isBusy) {
          return (
            copyWith(
              issueFormMode: IssueFormMode.createTitle,
              formBuffer: '',
              pendingIssueTitle: '',
              chatFocused: false,
              statusLine: 'New issue title (Enter next, Esc cancel).',
            ),
            null,
          );
        }
        return (this, null);

      case 'e':
        if (!showClosedRuns && !isBusy && selectedIssue != null) {
          return (
            copyWith(
              issueFormMode: IssueFormMode.editTitle,
              formBuffer: selectedIssue!.title,
              pendingIssueTitle: selectedIssue!.title,
              chatFocused: false,
              statusLine: 'Edit issue title (Enter next, Esc cancel).',
            ),
            null,
          );
        }
        return (this, null);

      case 'd':
        if (showClosedRuns && !isBusy) {
          final run = selectedClosedRun;
          if (run == null) return (this, null);
          if (run.outcome == RunOutcome.running) {
            return (
              copyWith(statusLine: 'Cannot clean #${run.issueNumber} while running.'),
              null,
            );
          }
          return (
            copyWith(
              isBusy: true,
              statusLine: 'Cleaning worktree for ${run.runId}...',
            ),
            _cleanRunCmd(run),
          );
        }
        if (!showClosedRuns && !isBusy && selectedIssue != null) {
          final num = selectedIssue!.number;
          return (
            copyWith(isBusy: true, statusLine: 'Closing #$num...'),
            _closeIssueCmd(num),
          );
        }
        return (this, null);

      case 'D':
        if (showClosedRuns && !isBusy) {
          final run = selectedClosedRun;
          if (run == null) return (this, null);
          if (run.outcome == RunOutcome.running) {
            return (
              copyWith(
                statusLine: 'Stop #${run.issueNumber} (x) before deleting.',
              ),
              null,
            );
          }
          return (
            copyWith(
              pendingDeleteRun: run,
              chatFocused: false,
              statusLine:
                  'Delete run ${run.runId} (#${run.issueNumber}) & clean worktree/branch? (y/N)',
            ),
            null,
          );
        }
        if (!showClosedRuns && !isBusy && selectedIssue != null) {
          return (
            copyWith(
              issueFormMode: IssueFormMode.confirmDelete,
              chatFocused: false,
              statusLine:
                  'Permanently delete #${selectedIssue!.number}? (y/N)',
            ),
            null,
          );
        }
        return (this, null);

      case 'P':
        if (!isBusy) {
          final openNumbers = issues.map((i) => i.number).toSet();
          final plan = WorkstreamBoard.planPrune(
            historyRuns: historyRuns,
            openIssueNumbers: openNumbers,
            activeRun: activeRun,
          );
          if (plan.isEmpty) {
            return (
              copyWith(statusLine: 'No stale runs to prune.'),
              null,
            );
          }
          final noun = plan.total == 1 ? 'run' : 'runs';
          return (
            copyWith(
              pendingPrunePlan: plan,
              chatFocused: false,
              statusLine:
                  'Prune ${plan.describe()} ($noun) & clean worktrees/branches? (y/N)',
            ),
            null,
          );
        }
        return (this, null);

      case 'K':
        if (showHelp) return (this, null);
        return _moveFocusedQueuedRunUp();

      case 'R':
        if (isBusy) return (this, null);
        return (
          copyWith(isBusy: true, statusLine: 'Refreshing issues & history...'),
          batch([_loadIssuesCmd(), _loadHistoryCmd(), _loadPrStatesCmd()]),
        );

      case 't':
        if (showClosedRuns) return (this, null);
        final issue = selectedIssue;
        if (issue == null || isBusy) return (this, null);
        return (
          copyWith(isBusy: true, statusLine: 'Triaging #${issue.number}...'),
          _triageCmd(issue),
        );

      case 'enter':
        // Enter opens the run detail view when a run is focused and no
        // other mode is active. Enter with no run selected is a no-op.
        if (runDetailRunId == null &&
            !chatFocused &&
            issueFormMode == IssueFormMode.none &&
            !showHelp &&
            !showSettings &&
            pendingDeleteRun == null &&
            pendingPrunePlan == null &&
            !showQuitConfirm) {
          final run = focusedRun;
          if (run != null) {
            return (copyWith(runDetailRunId: run.runId), null);
          }
          return (this, null);
        }
        if (showClosedRuns) {
          final run = selectedClosedRun;
          if (run == null || isBusy) return (this, null);
          return _startRetryForRun(
            run,
            resume: AgentGraphEngine.canResume(run),
          );
        }
        return _startRunForSelected();

      case 'r':
        final run = focusedRun;
        if (run != null) {
          if (isBusy ||
              run.outcome == RunOutcome.running ||
              run.outcome == RunOutcome.queued) {
            return (this, null);
          }
          return _startRetryForRun(
            run,
            resume: AgentGraphEngine.canResume(run),
          );
        }
        if (showClosedRuns) return (this, null);
        return _startRunForSelected();

      case 'f':
        final run = focusedRun;
        if (run == null || isBusy || run.outcome == RunOutcome.running) {
          return (this, null);
        }
        return _startRetryForRun(run, resume: false);

      case 'o':
        return _openPrForRun(focusedRun);

      case 'a':
        final run = focusedRun;
        if (run != null && run.outcome == RunOutcome.awaitingApproval) {
          unawaited(engine.approveRun(run));
          return (
            copyWith(
              clearActiveRun: activeRun?.runId == run.runId,
              liveLogs: [...liveLogs, '✓ Approved run ${run.runId}.'],
              runLogs: _appendRunLog(
                run.runId,
                '✓ Approved run ${run.runId}.',
                fallback: run.logs,
              ),
              statusLine: 'Approved #${run.issueNumber} (${run.runId}).',
            ),
            batch([_loadHistoryCmd(), _loadIssuesCmd()]),
          );
        }
        return (this, null);

      case ' ':
        final issue = selectedIssue;
        if (issue == null || showClosedRuns) return (this, null);
        final next = List<int>.from(selectedStackIssues);
        if (next.contains(issue.number)) {
          next.remove(issue.number);
        } else {
          next.add(issue.number);
        }
        final label = next.isEmpty
            ? 'Stack selection cleared.'
            : 'Stack selection: ${next.map((n) => '#$n').join(' -> ')} (press S to enqueue).';
        return (
          copyWith(selectedStackIssues: next, statusLine: label),
          null,
        );

      case 'S':
        if (selectedStackIssues.isEmpty) {
          return (
            copyWith(
              statusLine:
                  'Select issues with Space first, then press S to enqueue a stack.',
            ),
            null,
          );
        }
        final ordered = <GitHubIssue>[];
        for (final num in selectedStackIssues) {
          final found = issues.where((i) => i.number == num).firstOrNull;
          if (found != null) ordered.add(found);
        }
        if (ordered.isEmpty) return (this, null);
        try {
          for (final issue in ordered) {
            parseSingleBlockedBy(issue.body, issueNumber: issue.number);
          }
        } on StackDependencyException catch (e) {
          return (copyWith(statusLine: e.message), null);
        }
        final results = scheduler.enqueueStack(
          ordered,
          repo: resolvedRepo.isNotEmpty ? resolvedRepo : repo,
        );
        final orderLabel = ordered.map((i) => '#${i.number}').join(' -> ');
        final started = results.where((r) => r.wasStarted).firstOrNull;
        if (started == null) {
          return (
            copyWith(
              selectedStackIssues: const [],
              statusLine: 'Enqueued stack: $orderLabel.',
            ),
            _loadHistoryCmd(),
          );
        }
        final firstIssue =
            ordered.firstWhere((i) => i.number == started.run.issueNumber);
        final queue = <RunEvent>[];
        final nextQueues = Map<String, List<RunEvent>>.from(runEventQueues)
          ..[started.run.runId] = queue;
        return (
          copyWith(
            selectedStackIssues: const [],
            isBusy: true,
            activeRun: started.run,
            activeRunCancelToken: started.cancelToken,
            chatFocused: false,
            liveLogs: ['Starting stack ($orderLabel)...'],
            runLogs: _withRunLogs(
              started.run.runId,
              ['Starting stack ($orderLabel)...'],
            ),
            logScrollOffset: 0,
            runEventQueues: nextQueues,
            eventQueue: queue,
            statusLine: 'Running stack: $orderLabel...',
          ),
          batch([
            _launchRunCmd(
              firstIssue,
              queue,
              runId: started.run.runId,
              cancelToken: started.cancelToken,
              baseBranch: started.run.baseBranch,
              stackId: started.run.stackId,
              parentRunId: started.run.parentRunId,
              parentIssueNumber: started.run.parentIssueNumber,
            ),
            _loadHistoryCmd(),
          ]),
        );

      case 'M':
        final run = focusedRun;
        if (run != null &&
            run.outcome == RunOutcome.awaitingApproval &&
            !isBusy) {
          return (
            copyWith(
              isBusy: true,
              statusLine: 'Merging stack containing #${run.issueNumber}...',
            ),
            _mergeStackCmd(run),
          );
        }
        return (this, null);

      case 'm':
        final run = focusedRun;
        if (run != null &&
            run.outcome == RunOutcome.awaitingApproval &&
            !isBusy) {
          return (
            copyWith(
              isBusy: true,
              statusLine: 'Merging PR(s) for #${run.issueNumber}...',
            ),
            _mergeRunCmd(run),
          );
        }
        return (this, null);

      case 'x':
        final run = focusedRun;
        if (run != null && run.outcome == RunOutcome.queued) {
          final issueNumber = run.issueNumber;
          final dequeued = scheduler.dequeue(run.runId);
          final refreshed = scheduler.runStore.listAll();
          if (dequeued) {
            return (
              copyWith(
                historyRuns: refreshed,
                statusLine: 'Dequeued #$issueNumber.',
              ),
              null,
            );
          }
          return (copyWith(historyRuns: refreshed), null);
        }
        if (run != null && run.outcome == RunOutcome.running) {
          final isLegacyActive =
              activeRun?.runId == run.runId && activeRunCancelToken != null;
          if (isLegacyActive) {
            activeRunCancelToken!.cancel();
            engine.stopRun(run);
          }
          final cancelledByScheduler = scheduler.cancel(run.runId);
          if (!isLegacyActive && !cancelledByScheduler) {
            return (
              copyWith(
                statusLine:
                    'Could not stop #${run.issueNumber} (${run.runId}).',
              ),
              null,
            );
          }
          final stillActive = scheduler.activeCount > 0;
          const cancelMsg = '✗ Cancelled by user.';
          return (
            copyWith(
              activeRun: activeRun?.runId == run.runId ? run : activeRun,
              isBusy: stillActive,
              clearCancelToken: !stillActive,
              liveLogs: activeRun?.runId == run.runId
                  ? [...liveLogs, cancelMsg]
                  : liveLogs,
              runLogs: _appendRunLog(
                run.runId,
                cancelMsg,
                fallback: run.logs,
              ),
              statusLine: 'Stopped #${run.issueNumber} (${run.runId}).',
            ),
            _loadHistoryCmd(),
          );
        }
        if (run != null && run.outcome == RunOutcome.awaitingApproval) {
          engine.rejectRun(run);
          final msg = '✗ Changes requested on run ${run.runId}.';
          return (
            copyWith(
              activeRun: run,
              liveLogs: [...liveLogs, msg],
              runLogs: _appendRunLog(
                run.runId,
                msg,
                fallback: run.logs,
              ),
              statusLine: 'Requested changes for #${run.issueNumber}.',
            ),
            _loadHistoryCmd(),
          );
        }
        return (this, null);

      default:
        return (this, null);
    }
  }

  (Map<String, List<RunEvent>>, List<Cmd>) _dispatchQueuedLaunches() {
    final launches = scheduler.nextToDispatch();
    final nextQueues = Map<String, List<RunEvent>>.from(runEventQueues);
    final cmds = <Cmd>[];
    for (final launch in launches) {
      final queue = <RunEvent>[];
      nextQueues[launch.run.runId] = queue;
      final cached = issues
          .where((i) => i.number == launch.run.issueNumber)
          .firstOrNull;
      final issue = cached ??
          GitHubIssue(
            number: launch.run.issueNumber,
            title: launch.run.issueTitle,
            body: '',
            state: 'open',
            labels: const [],
            url: '',
          );
      cmds.add(
        _launchRunCmd(
          issue,
          queue,
          runId: launch.run.runId,
          cancelToken: launch.cancelToken,
          resumeFrom: launch.isResume ? launch.run : null,
        ),
      );
    }
    return (nextQueues, cmds);
  }

  /// Moves the [focusedRun] one position up in the queue (Shift+K).
  ///
  /// Pre-checks report an explanatory [statusLine] without mutating state;
  /// on success the history is refreshed from the shared run store and
  /// selection is recomputed by runId so the same run stays focused.
  (Model, Cmd?) _moveFocusedQueuedRunUp() {
    final run = focusedRun;
    if (run == null) {
      return (copyWith(statusLine: 'No run selected to move up.'), null);
    }
    final position = scheduler.queuePosition(run.runId);
    if (position == null) {
      return (
        copyWith(
          statusLine:
              '#${run.issueNumber} is not queued, so it cannot be moved up.',
        ),
        null,
      );
    }
    if (position == 1) {
      return (
        copyWith(
          statusLine: '#${run.issueNumber} is already first in the queue.',
        ),
        null,
      );
    }
    if (!scheduler.moveQueuedUp(run.runId)) {
      return (
        copyWith(
          statusLine: '#${run.issueNumber} could not be moved up in the queue.',
        ),
        null,
      );
    }
    final movedRunId = run.runId;
    final refreshed = copyWith(historyRuns: scheduler.runStore.listAll());
    final newClosedIdx = refreshed.closedRuns.indexWhere((r) => r.runId == movedRunId);
    final newPosition = scheduler.queuePosition(movedRunId) ?? position - 1;
    return (
      refreshed.copyWith(
        closedRunIndex: newClosedIdx >= 0
            ? newClosedIdx
            : closedRunIndex.clamp(0, (refreshed.closedRuns.length - 1).clamp(0, 1 << 30)),
        statusLine: 'Moved #${run.issueNumber} up to position $newPosition.',
      ),
      null,
    );
  }

  (Model, Cmd?) _startRetryForRun(FactoryRun run, {bool resume = true}) {
    final resumeFrom = resume && AgentGraphEngine.canResume(run) ? run : null;
    final issue = issues.where((i) => i.number == run.issueNumber).firstOrNull ??
        GitHubIssue(
          number: run.issueNumber,
          title: run.issueTitle,
          body: '',
          state: 'open',
          labels: const [],
          url: '',
        );
    final result = scheduler.enqueue(
      issue,
      repo: resolvedRepo.isNotEmpty ? resolvedRepo : repo,
      resumeFrom: resumeFrom,
    );
    if (!result.wasStarted) {
      return (
        copyWith(
          chatFocused: false,
          statusLine: result.message ?? 'Queued #${run.issueNumber}.',
        ),
        _loadHistoryCmd(),
      );
    }
    final queue = <RunEvent>[];
    final nextQueues = Map<String, List<RunEvent>>.from(runEventQueues)
      ..[result.run.runId] = queue;
    final label = resumeFrom != null ? 'Resuming' : 'Restarting';
    final startLog = '$label Foundry run for #${run.issueNumber}...';
    return (
      copyWith(
        isBusy: true,
        activeRun: result.run,
        activeRunCancelToken: result.cancelToken,
        chatFocused: false,
        liveLogs: [startLog],
        runLogs: _withRunLogs(result.run.runId, [startLog]),
        logScrollOffset: 0,
        runEventQueues: nextQueues,
        eventQueue: queue,
        statusLine: '$label factory graph for #${run.issueNumber}...',
      ),
      batch([
        _launchRunCmd(
          issue,
          queue,
          runId: result.run.runId,
          cancelToken: result.cancelToken,
          resumeFrom: resumeFrom,
        ),
        _loadHistoryCmd(),
      ]),
    );
  }

  (Model, Cmd?) _startRunForSelected() {
    final issue = selectedIssue;
    if (issue == null) return (this, null);

    int? parentIssueNum;
    try {
      parentIssueNum = parseSingleBlockedBy(
        issue.body,
        issueNumber: issue.number,
      );
    } on StackDependencyException catch (e) {
      return (copyWith(statusLine: e.message), null);
    }

    final targetRepo = resolvedRepo.isNotEmpty ? resolvedRepo : repo;
    final EnqueueResult result;
    if (parentIssueNum != null) {
      final existingParentRun = historyRuns
          .where((r) => r.issueNumber == parentIssueNum)
          .firstOrNull;
      if (existingParentRun != null &&
          (existingParentRun.outcome == RunOutcome.queued ||
              existingParentRun.outcome == RunOutcome.running ||
              existingParentRun.outcome == RunOutcome.awaitingApproval ||
              existingParentRun.outcome == RunOutcome.awaitingInput ||
              existingParentRun.outcome == RunOutcome.changesRequested)) {
        final stackResults = scheduler.enqueueStack(
          [issue],
          repo: targetRepo,
          initialParent: existingParentRun,
        );
        result = stackResults.first;
      } else {
        final parentIssue =
            issues.where((i) => i.number == parentIssueNum).firstOrNull;
        if (parentIssue != null) {
          final chain = <GitHubIssue>[parentIssue, issue];
          final stackResults = scheduler.enqueueStack(chain, repo: targetRepo);
          final firstStarted =
              stackResults.where((r) => r.wasStarted).firstOrNull;
          if (firstStarted != null) {
            final startIssue = chain.firstWhere(
              (i) => i.number == firstStarted.run.issueNumber,
            );
            final queue = <RunEvent>[];
            final nextQueues = Map<String, List<RunEvent>>.from(runEventQueues)
              ..[firstStarted.run.runId] = queue;
            final orderLabel = chain.map((i) => '#${i.number}').join(' -> ');
            return (
              copyWith(
                isBusy: true,
                activeRun: firstStarted.run,
                activeRunCancelToken: firstStarted.cancelToken,
                chatFocused: false,
                liveLogs: ['Auto-chained stack ($orderLabel)...'],
                runLogs: _withRunLogs(
                  firstStarted.run.runId,
                  ['Auto-chained stack ($orderLabel)...'],
                ),
                logScrollOffset: 0,
                runEventQueues: nextQueues,
                eventQueue: queue,
                statusLine: 'Auto-chained stack: $orderLabel...',
              ),
              batch([
                _launchRunCmd(
                  startIssue,
                  queue,
                  runId: firstStarted.run.runId,
                  cancelToken: firstStarted.cancelToken,
                  baseBranch: firstStarted.run.baseBranch,
                  stackId: firstStarted.run.stackId,
                  parentRunId: firstStarted.run.parentRunId,
                  parentIssueNumber: firstStarted.run.parentIssueNumber,
                ),
                _loadHistoryCmd(),
              ]),
            );
          }
          result = stackResults.last;
        } else {
          result = scheduler.enqueue(issue, repo: targetRepo);
        }
      }
    } else {
      result = scheduler.enqueue(issue, repo: targetRepo);
    }

    if (!result.wasStarted) {
      return (
        copyWith(
          chatFocused: false,
          statusLine: result.message ?? 'Queued #${issue.number}.',
        ),
        _loadHistoryCmd(),
      );
    }
    final queue = <RunEvent>[];
    final nextQueues = Map<String, List<RunEvent>>.from(runEventQueues)
      ..[result.run.runId] = queue;
    final startLog = 'Starting Foundry run for #${issue.number}...';
    return (
      copyWith(
        isBusy: true,
        activeRun: result.run,
        activeRunCancelToken: result.cancelToken,
        chatFocused: false,
        liveLogs: [startLog],
        runLogs: _withRunLogs(result.run.runId, [startLog]),
        logScrollOffset: 0,
        runEventQueues: nextQueues,
        eventQueue: queue,
        statusLine: 'Running factory graph for #${issue.number}...',
      ),
      batch([
        _launchRunCmd(
          issue,
          queue,
          runId: result.run.runId,
          cancelToken: result.cancelToken,
          baseBranch: result.run.baseBranch,
          stackId: result.run.stackId,
          parentRunId: result.run.parentRunId,
          parentIssueNumber: result.run.parentIssueNumber,
        ),
        _loadHistoryCmd(),
      ]),
    );
  }

  (Model, Cmd?) _applyRunEvent(RunEvent event) {
    final nextLogs = List<String>.from(liveLogs);
    var nextRunLogs = runLogs;
    FactoryRun? nextRun = activeRun;
    final isViewedRun = activeRun == null || activeRun!.runId == event.runId;
    var nextBusy = isBusy;
    var nextView = activeView;
    var nextSelectedIndex = selectedIndex;
    var nextStatus = statusLine;
    final followUps = <Cmd>[];

    var nextQueues = runEventQueues;
    switch (event) {
      case NodeStartedEvent(:final node, :final iteration):
        if (isViewedRun) {
          nextRun ??= _placeholderRun();
          nextRun.currentNode = node;
          nextRun.nodeStatuses[node] = NodeStatus.running;
          nextStatus = 'Running ${node.label} (loop $iteration)...';
        }
      case NodeCompletedEvent(:final node, :final status, :final message):
        if (isViewedRun) {
          nextRun ??= _placeholderRun();
          nextRun.nodeStatuses[node] = status;
          nextStatus = '${node.label}: $message';
        }
      case LogEvent(:final message):
        nextRunLogs = _appendRunLog(event.runId, message);
        if (isViewedRun) {
          nextLogs.add(message);
          if (nextLogs.length > 400) nextLogs.removeAt(0);
        }
      case AgentMessageEvent(
          :final issueNumber,
          :final role,
          :final message,
          :final isQuestion,
        ):
        if (isIssueChatVisible(issueNumber)) {
          engine.chatStore.markRead(issueNumber);
          nextStatus = isQuestion
              ? '? #$issueNumber ($role): $message'
              : '💬 #$issueNumber ($role): $message';
        } else {
          final prefix = isQuestion ? '? #$issueNumber' : '💬 #$issueNumber';
          nextStatus = '$prefix ($role): $message';
          final notifier = Notifier(config: engine.config.notifications);
          final title = isQuestion
              ? 'Foundry #$issueNumber: $role asks'
              : 'Foundry #$issueNumber: $role';
          unawaited(notifier.notify(title: title, body: message));
        }
      case RunFinishedEvent(:final run):
        scheduler.markFinished(event.runId);
        if (isViewedRun) {
          nextRun = run;
          nextStatus = 'Run finished: ${run.outcome.name} (${run.reason ?? ''})';
          if (run.outcome == RunOutcome.awaitingApproval ||
              run.outcome == RunOutcome.awaitingInput) {
            final issueIdx =
                issues.indexWhere((i) => i.number == run.issueNumber);
            nextView = TuiView.issues;
            if (issueIdx >= 0) {
              nextSelectedIndex = issueIdx;
            }
          }
        } else {
          nextStatus =
              '#${run.issueNumber} finished: ${run.outcome.name} (${run.reason ?? ''})';
        }
        final (dispatchedQueues, launched) = _dispatchQueuedLaunches();
        nextQueues = dispatchedQueues;
        if (launched.isNotEmpty) {
          followUps.addAll(launched);
        }
        nextBusy = scheduler.activeCount > 0;
        followUps.add(_loadHistoryCmd());
      case PlanRejectedEvent(:final reason):
        if (isViewedRun) {
          nextStatus = 'Plan rejected: $reason';
        }
      case CodeRejectedToBuildEvent(:final source, :final reason):
        if (isViewedRun) {
          nextStatus = '${source.label} rejected: $reason';
        }
      case HeartbeatEvent(:final stage):
        if (isViewedRun) {
          nextStatus = 'Heartbeat: ${stage.wireName}';
        }
      case WaitStateChangedEvent(:final state):
        if (isViewedRun) {
          nextStatus = 'Wait state: ${state.wireName}';
        }
    }

    return (
      copyWith(
        activeRun: nextRun,
        selectedIndex: nextSelectedIndex,
        liveLogs: nextLogs,
        runLogs: nextRunLogs,
        isBusy: nextBusy,
        clearCancelToken:
            event is RunFinishedEvent && scheduler.activeCount == 0,
        activeView: nextView,
        runEventQueues: nextQueues,
        statusLine: nextStatus,
      ),
      followUps.isEmpty ? null : batch(followUps),
    );
  }

  FactoryRun _placeholderRun() {
    final issue = selectedIssue;
    return FactoryRun(
      runId: 'pending',
      repo: resolvedRepo,
      issueNumber: issue?.number ?? 0,
      issueTitle: issue?.title ?? '',
      branch: 'foundry/pending',
      baseBranch: 'main',
      worktreePath: '',
      startedAt: DateTime.now(),
    );
  }

  static bool isNoRepoError(Object error) {
    final msg = error.toString().toLowerCase();
    return msg.contains('not a git repository') ||
        msg.contains('no git remotes found') ||
        msg.contains('could not determine') ||
        msg.contains('no github remotes') ||
        msg.contains('does not have any commits');
  }

  Cmd _loadIssuesCmd() => () async {
        try {
          final targetRepo = (repo != null && repo!.isNotEmpty)
              ? repo!
              : (resolvedRepo.isNotEmpty
                  ? resolvedRepo
                  : await github.currentRepo());
          final list = await github.listIssues(repo: targetRepo);
          return _IssuesLoadedMsg(list, repo: targetRepo);
        } catch (e) {
          if (isNoRepoError(e)) {
            return const _IssuesLoadedMsg(
              [],
              statusOverride:
                  'No git repo / GitHub remote yet — open Agent Chat (c) to initialize.',
            );
          }
          return _ErrorMsg(e.toString());
        }
      };

  (Model, Cmd?) _handleSettingsKey(KeyPressMsg msg) {
    final key = msg.key;
    if (key == 'ctrl+c') return (copyWith(showQuitConfirm: true), null);

    if (settingsEditField != SettingsEditField.none) {
      if (key == 'esc') {
        return (
          copyWith(
            settingsEditField: SettingsEditField.none,
            settingsBuffer: '',
            statusLine: 'Edit cancelled.',
          ),
          null,
        );
      }
      if (key == 'enter') {
        final value = settingsBuffer.trim();
        switch (settingsEditField) {
          case SettingsEditField.baseUrl:
            if (value.isEmpty) {
              return (
                copyWith(statusLine: 'Base URL cannot be empty.'),
                null,
              );
            }
            final nextConfig = engine.config.copyWith(
              lmStudio: engine.config.lmStudio.copyWith(baseUrl: value),
            );
            final (updated, closeCmd) = _applyLlmSettings(
              provider: currentProvider,
              config: nextConfig,
              statusLine: 'Base URL set to $value.',
            );
            final loadCmd = currentProvider == LlmProvider.lmStudio
                ? _loadModelsCmd(nextConfig.lmStudio)
                : null;
            return (
              updated.copyWith(
                settingsEditField: SettingsEditField.none,
                settingsBuffer: '',
                availableModels: const [],
                modelsLoading: currentProvider == LlmProvider.lmStudio,
                clearModelsError: true,
              ),
              batch([?closeCmd, ?loadCmd]),
            );
          case SettingsEditField.customModel:
            if (value.isEmpty) {
              return (copyWith(statusLine: 'Model ID cannot be empty.'), null);
            }
            final nextConfig = engine.config.copyWith(
              lmStudio: engine.config.lmStudio.copyWith(defaultModel: value),
            );
            final (updated, closeCmd) = _applyLlmSettings(
              provider: currentProvider,
              config: nextConfig,
              statusLine: 'Model set to $value.',
            );
            return (
              updated.copyWith(
                settingsEditField: SettingsEditField.none,
                settingsBuffer: '',
              ),
              closeCmd,
            );
          case SettingsEditField.timeoutSeconds:
            final parsed = int.tryParse(value);
            if (parsed == null || parsed <= 0) {
              return (
                copyWith(statusLine: 'Timeout must be a positive integer.'),
                null,
              );
            }
            final nextConfig = engine.config.copyWith(
              lmStudio: engine.config.lmStudio.copyWith(timeoutSeconds: parsed),
            );
            final (updated, closeCmd) = _applyLlmSettings(
              provider: currentProvider,
              config: nextConfig,
              statusLine: 'Timeout set to ${parsed}s.',
            );
            return (
              updated.copyWith(
                settingsEditField: SettingsEditField.none,
                settingsBuffer: '',
              ),
              closeCmd,
            );
          case SettingsEditField.roleModel:
            final role = settingsEditRole;
            if (role == null) {
              return (
                copyWith(
                  settingsEditField: SettingsEditField.none,
                  clearSettingsEditRole: true,
                  settingsBuffer: '',
                ),
                null,
              );
            }
            final nextModels = Map<String, String>.from(engine.config.lmStudio.models);
            if (value.isEmpty || value == 'default') {
              nextModels.remove(role.key);
            } else {
              nextModels[role.key] = value;
            }
            final nextConfig = engine.config.copyWith(
              lmStudio: engine.config.lmStudio.copyWith(models: nextModels),
            );
            final label = value.isEmpty || value == 'default' ? '(default)' : value;
            final (updated, closeCmd) = _applyLlmSettings(
              provider: currentProvider,
              config: nextConfig,
              statusLine: '${role.displayName} model set to $label.',
            );
            return (
              updated.copyWith(
                settingsEditField: SettingsEditField.none,
                clearSettingsEditRole: true,
                settingsBuffer: '',
              ),
              closeCmd,
            );
          case SettingsEditField.none:
            return (this, null);
        }
      }
      final (editKey, editText) = _editingKey(msg.keyEvent);
      final edited = LineEditor.applyKey(
        settingsBuffer,
        key: editKey,
        text: editText,
      );
      if (edited != null) {
        return (copyWith(settingsBuffer: edited), null);
      }
      return (this, null);
    }

    switch (key) {
      case 'q' || 'ctrl+c':
        return (copyWith(showQuitConfirm: true), null);

      case 'esc' || 's':
        return (
          copyWith(
            showSettings: false,
            settingsEditField: SettingsEditField.none,
            settingsBuffer: '',
            statusLine: 'Closed settings.',
          ),
          null,
        );

      case 'up' || 'k':
        return (
          copyWith(settingsIndex: _settingsLayout.moveIndex(settingsIndex, -1)),
          null,
        );

      case 'down' || 'j':
        return (
          copyWith(settingsIndex: _settingsLayout.moveIndex(settingsIndex, 1)),
          null,
        );

      case 'R' || 'r':
        if (modelsLoading) return (this, null);
        return (
          copyWith(
            modelsLoading: true,
            clearModelsError: true,
            statusLine: 'Fetching models from LM Studio...',
          ),
          _loadModelsCmd(engine.config.lmStudio),
        );

      case 'p':
        return _toggleProvider();

      case 'e' || 'right' || 'tab':
        if (_settingsLayout.rowKind(settingsIndex) ==
            SettingsRowKind.mergeMethod) {
          return _cycleMergeMethod();
        }
        if (_settingsLayout.rowKind(settingsIndex) ==
            SettingsRowKind.maxConcurrentRuns) {
          return _cycleMaxConcurrentRuns();
        }
        final role = _settingsLayout.roleAt(settingsIndex);
        if (role != null) {
          return _cycleRoleEffort(role);
        }
        return (this, null);

      case 'm':
        final role = _settingsLayout.roleAt(settingsIndex);
        if (role != null && availableModels.isNotEmpty) {
          return _cycleRoleModel(role);
        }
        return (this, null);

      case 'enter':
        switch (_settingsLayout.rowKind(settingsIndex)) {
          case SettingsRowKind.provider:
            return _toggleProvider();
          case SettingsRowKind.baseUrl:
            return (
              copyWith(
                settingsEditField: SettingsEditField.baseUrl,
                settingsBuffer: engine.config.lmStudio.baseUrl,
                statusLine: 'Edit base URL (Enter apply, Esc cancel).',
              ),
              null,
            );
          case SettingsRowKind.timeoutSeconds:
            return (
              copyWith(
                settingsEditField: SettingsEditField.timeoutSeconds,
                settingsBuffer: '${engine.config.lmStudio.timeoutSeconds}',
                statusLine: 'Edit timeout in seconds (Enter apply, Esc cancel).',
              ),
              null,
            );
          case SettingsRowKind.defaultModel:
            return (
              copyWith(
                settingsEditField: SettingsEditField.customModel,
                settingsBuffer: engine.config.lmStudio.defaultModel,
                statusLine: 'Enter model ID (Enter apply, Esc cancel).',
              ),
              null,
            );
          case SettingsRowKind.mergeMethod:
            return _cycleMergeMethod();
          case SettingsRowKind.maxConcurrentRuns:
            return _cycleMaxConcurrentRuns();
          case SettingsRowKind.role:
            final role = _settingsLayout.roleAt(settingsIndex)!;
            final existing = engine.config.lmStudio.models[role.key] ?? '';
            return (
              copyWith(
                settingsEditField: SettingsEditField.roleModel,
                settingsEditRole: role,
                settingsBuffer: existing,
                statusLine:
                    '${role.displayName} model ID (blank = default, Enter apply, Esc cancel).',
              ),
              null,
            );
          case SettingsRowKind.fetchedModel:
            final chosen = _settingsLayout.modelAt(settingsIndex);
            if (chosen == null) return (this, null);
            final nextConfig = engine.config.copyWith(
              lmStudio: engine.config.lmStudio.copyWith(defaultModel: chosen),
            );
            return _applyLlmSettings(
              provider: LlmProvider.lmStudio,
              config: nextConfig,
              statusLine: 'Default model set to $chosen.',
            );
        }

      default:
        return (this, null);
    }
  }

  (FoundryTuiModel, Cmd?) _cycleMergeMethod() {
    const methods = MergeMethod.values;
    final idx = methods.indexOf(engine.config.mergeMethod);
    final next = methods[(idx + 1) % methods.length];
    final nextConfig = engine.config.copyWith(mergeMethod: next);
    return _applyLlmSettings(
      provider: currentProvider,
      config: nextConfig,
      statusLine: 'Merge method set to ${next.value}.',
    );
  }

  (FoundryTuiModel, Cmd?) _cycleMaxConcurrentRuns() {
    final current = engine.config.maxConcurrentRuns;
    final next = current >= 8 ? 1 : current + 1;
    final nextConfig = engine.config.copyWith(maxConcurrentRuns: next);
    final (updated, closeCmd) = _applyLlmSettings(
      provider: currentProvider,
      config: nextConfig,
      statusLine: 'Max concurrent runs set to $next.',
    );
    final (nextQueues, launches) = updated._dispatchQueuedLaunches();
    final cmds = <Cmd>[
      if (closeCmd != null) closeCmd,
      ...launches,
    ];
    return (
      updated.copyWith(
        isBusy: updated.isBusy || updated.scheduler.activeCount > 0,
        runEventQueues: nextQueues,
      ),
      cmds.isEmpty ? null : batch(cmds),
    );
  }

  (FoundryTuiModel, Cmd?) _cycleRoleEffort(AgentRole role) {
    final lm = engine.config.lmStudio;
    final current = lm.efforts[role.key] ?? 'default';
    final levels = LmStudioConfig.effortLevels;
    final idx = levels.indexOf(current);
    final next = levels[(idx + 1) % levels.length];
    final nextEfforts = Map<String, String>.from(lm.efforts);
    if (next == 'default') {
      nextEfforts.remove(role.key);
    } else {
      nextEfforts[role.key] = next;
    }
    final nextConfig = engine.config.copyWith(
      lmStudio: lm.copyWith(efforts: nextEfforts),
    );
    return _applyLlmSettings(
      provider: currentProvider,
      config: nextConfig,
      statusLine: '${role.displayName} effort set to $next.',
    );
  }

  (FoundryTuiModel, Cmd?) _cycleRoleModel(AgentRole role) {
    final lm = engine.config.lmStudio;
    final choices = ['default', ...availableModels];
    final current = lm.models[role.key] ?? 'default';
    final idx = choices.indexOf(current);
    final next = choices[(idx + 1) % choices.length];
    final nextModels = Map<String, String>.from(lm.models);
    if (next == 'default') {
      nextModels.remove(role.key);
    } else {
      nextModels[role.key] = next;
    }
    final nextConfig = engine.config.copyWith(
      lmStudio: lm.copyWith(models: nextModels),
    );
    return _applyLlmSettings(
      provider: currentProvider,
      config: nextConfig,
      statusLine:
          '${role.displayName} model set to ${next == 'default' ? '(default)' : next}.',
    );
  }

  (Model, Cmd?) _toggleProvider() {
    final nextProvider = currentProvider == LlmProvider.lmStudio
        ? LlmProvider.mock
        : LlmProvider.lmStudio;
    final (updated, closeCmd) = _applyLlmSettings(
      provider: nextProvider,
      config: engine.config,
      statusLine: 'Switched provider to ${nextProvider.label}.',
    );
    final shouldLoad =
        nextProvider == LlmProvider.lmStudio && availableModels.isEmpty;
    return (
      shouldLoad ? updated.copyWith(modelsLoading: true, clearModelsError: true) : updated,
      batch([
        ?closeCmd,
        if (shouldLoad) _loadModelsCmd(engine.config.lmStudio),
      ]),
    );
  }

  (FoundryTuiModel, Cmd?) _applyLlmSettings({
    required LlmProvider provider,
    required FoundryConfig config,
    required String statusLine,
    bool persist = true,
  }) {
    final nextConfig = config.copyWith(provider: provider);
    var effectiveStatus = statusLine;
    if (persist) {
      try {
        FoundryConfig.persistSettings(
          engine.repoPath,
          provider: provider,
          lmStudio: nextConfig.lmStudio,
          mergeMethod: nextConfig.mergeMethod,
          maxConcurrentRuns: nextConfig.maxConcurrentRuns,
          configPath: configPath,
        );
        effectiveStatus = '$statusLine (saved)';
      } catch (e) {
        effectiveStatus = '$statusLine (save failed: $e)';
      }
    }
    final previousLlm = engine.llm;
    final LlmClient nextLlm = provider == LlmProvider.mock
        ? MockLlmClient()
        : LmStudioClient(config: nextConfig.lmStudio);
    final Cmd? closeCmd = previousLlm != nextLlm
        ? () {
            previousLlm.close();
            return null;
          }
        : null;
    final nextEngine = AgentGraphEngine(
      config: nextConfig,
      llm: nextLlm,
      github: github,
      repoPath: engine.repoPath,
      runStore: engine.runStore,
      worktrees: engine.worktrees,
      dryRun: provider == LlmProvider.mock,
    );
    scheduler.updateEngine(nextEngine);
    final nextChat = FactoryChatAgent(
      llm: nextLlm,
      github: github,
      runStore: engine.runStore,
      engine: nextEngine,
      repo: repo,
    );
    return (
      copyWith(
        engine: nextEngine,
        chatAgent: nextChat,
        mockMode: provider == LlmProvider.mock,
        statusLine: effectiveStatus,
      ),
      closeCmd,
    );
  }

  Cmd _loadModelsCmd(LmStudioConfig config) => () async {
        final client = LmStudioClient(config: config);
        try {
          final models = await client.listModels();
          return _ModelsLoadedMsg(models);
        } catch (e) {
          return _ModelsErrorMsg(e.toString());
        } finally {
          client.close();
        }
      };

  FoundryTuiModel _resizePanes(double delta) {
    if (!showChat) return this;
    return copyWith(
      leftPaneRatio: (leftPaneRatio + delta).clamp(0.30, 0.80),
    );
  }

  FoundryTuiModel _resizeIssuesPanes(double delta) {
    if (showClosedRuns || runDetailRunId != null) return this;
    return copyWith(
      issuesListRatio: (issuesListRatio + delta).clamp(0.20, 0.80),
    );
  }

  (FoundryTuiModel, Cmd?) _maybeScheduleSummary() {
    final issue = selectedIssue;
    if (issue == null) return (this, null);
    if (existingSummaryFor(issue) != null ||
        summaryLoadingIssues.contains(issue.number) ||
        summaryErrorIssues.contains(issue.number)) {
      return (this, null);
    }
    final nextRequestId = summaryRequestId + 1;
    final fingerprint = IssueSummaryCache.fingerprintFor(issue);
    final issueNumber = issue.number;
    return (
      copyWith(summaryRequestId: nextRequestId),
      () async {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        return _SummaryDebounceMsg(
          issueNumber: issueNumber,
          fingerprint: fingerprint,
          requestId: nextRequestId,
        );
      },
    );
  }

  Cmd _loadSummaryCacheCmd() => () {
        return _SummariesCacheLoadedMsg(summaryCache.loadAll());
      };

  Cmd _saveSummaryCacheCmd(Map<int, CachedIssueSummary> entries) => () {
        try {
          summaryCache.saveAll(entries);
        } catch (_) {
          // Best-effort cache write.
        }
        return null;
      };

  Cmd _summarizeIssueCmd(GitHubIssue issue, String fingerprint) => () async {
        try {
          final summary = await engine.summarizeIssue(issue);
          if (summary.trim().isEmpty) {
            return _SummaryErrorMsg(issueNumber: issue.number);
          }
          return _SummaryLoadedMsg(
            issueNumber: issue.number,
            fingerprint: fingerprint,
            summary: summary,
          );
        } catch (_) {
          return _SummaryErrorMsg(issueNumber: issue.number);
        }
      };

  Cmd _loadHistoryCmd() => () {
        try {
          return _HistoryLoadedMsg(engine.runStore.listAll());
        } catch (_) {
          return const _HistoryLoadedMsg([]);
        }
      };

  Cmd _loadPrStatesCmd() => () async {
        try {
          final targetRepo = resolvedRepo.isNotEmpty ? resolvedRepo : repo;
          final states = await github.listPullRequestStates(repo: targetRepo);
          return _PrStatesLoadedMsg(states);
        } catch (_) {
          return const _PrStatesLoadedMsg({});
        }
      };

  Cmd _watchRunsCmd() => () async {
        final changed = await engine.runStore.waitForChange(cancel: watchCancel);
        return changed ? const _RunsDirChangedMsg() : null;
      };

  Cmd _triageCmd(GitHubIssue issue) => () async {
        try {
          final result = await engine.triageIssue(issue, repo: resolvedRepo);
          return _TriageDoneMsg(result);
        } catch (e) {
          return _ErrorMsg(e.toString());
        }
      };

  Cmd _createIssueCmd(String title, String body) => () async {
        try {
          final created = await github.createIssue(
            title: title,
            body: body,
            repo: resolvedRepo.isNotEmpty ? resolvedRepo : repo,
          );
          return _IssueActionDoneMsg('Created #${created.number}: ${created.title}');
        } catch (e) {
          return _ErrorMsg(e.toString());
        }
      };

  Cmd _updateIssueCmd(int number, String title, String body) => () async {
        try {
          await github.updateIssue(
            number,
            title: title,
            body: body,
            repo: resolvedRepo.isNotEmpty ? resolvedRepo : repo,
          );
          return _IssueActionDoneMsg('Updated #$number.');
        } catch (e) {
          return _ErrorMsg(e.toString());
        }
      };

  Cmd _closeIssueCmd(int number) => () async {
        try {
          await github.closeIssue(
            number,
            repo: resolvedRepo.isNotEmpty ? resolvedRepo : repo,
          );
          return _IssueActionDoneMsg('Closed #$number.');
        } catch (e) {
          return _ErrorMsg(e.toString());
        }
      };

  Cmd _deleteIssueCmd(int number) => () async {
        try {
          await github.deleteIssue(
            number,
            repo: resolvedRepo.isNotEmpty ? resolvedRepo : repo,
          );
          return _IssueActionDoneMsg('Deleted #$number.');
        } catch (e) {
          return _ErrorMsg(e.toString());
        }
      };

  Cmd _sendChatCmd(
    List<ChatMessage> history, {
    required int requestId,
    GitHubIssue? focusedIssue,
    TriageResult? focusedTriage,
    FactoryRun? focusedRun,
  }) =>
      () async {
        try {
          final reply = await chatAgent.send(
            history,
            repoOverride: resolvedRepo.isNotEmpty ? resolvedRepo : repo,
            focusedIssue: focusedIssue,
            focusedTriage: focusedTriage,
            focusedRun: focusedRun,
          );
          return ChatReplyMsg(reply, requestId: requestId);
        } catch (e) {
          return ChatErrorMsg(e.toString(), requestId: requestId);
        }
      };

  /// Single dispatch path for every reserved run (enqueue-started and
  /// [ScheduledLaunch] alike).
  ///
  /// On success the run finalises itself via [RunFinishedEvent], which
  /// releases the slot. On error, [RunScheduler.rollbackDispatch] reverts a
  /// no-progress run to queued and releases its slot; if the run already
  /// made progress (or is terminal), the slot is released via
  /// [RunScheduler.markFinished] and the error is surfaced instead.
  Cmd _launchRunCmd(
    GitHubIssue issue,
    List<RunEvent> queue, {
    String? runId,
    RunCancelToken? cancelToken,
    FactoryRun? resumeFrom,
    String? baseBranch,
    String? stackId,
    String? parentRunId,
    int? parentIssueNumber,
  }) =>
      () async {
        try {
          final run = await engine.run(
            issue,
            repo: resolvedRepo,
            runId: runId,
            baseBranch: baseBranch,
            stackId: stackId,
            parentRunId: parentRunId,
            parentIssueNumber: parentIssueNumber,
            onEvent: queue.add,
            cancelToken: cancelToken,
            resumeFrom: resumeFrom,
          );
          return _RunEventMsg(RunFinishedEvent(runId: run.runId, run: run));
        } catch (e) {
          if (runId != null && scheduler.rollbackDispatch(runId)) {
            return _DispatchRolledBackMsg(runId, e.toString());
          }
          if (runId != null) scheduler.markFinished(runId);
          return _ErrorMsg(e.toString());
        }
      };

  Cmd _deleteRunCmd(FactoryRun run) => () async {
        try {
          await engine.deleteRun(run, deleteBranch: true);
          return _RunDeletedMsg(
            run.runId,
            'Deleted run ${run.runId} and cleaned up worktree/branch.',
          );
        } catch (e) {
          return _ErrorMsg(e.toString());
        }
      };

  Cmd _pruneRunsCmd(PrunePlan plan) => () async {
        final deletedIds = <String>{};
        var failures = 0;
        for (final run in plan.all) {
          try {
            await engine.deleteRun(run, deleteBranch: true);
            deletedIds.add(run.runId);
          } catch (_) {
            failures++;
          }
        }
        final noun = deletedIds.length == 1 ? 'run' : 'runs';
        final msg = failures == 0
            ? 'Pruned ${deletedIds.length} stale $noun (${plan.describe()}).'
            : 'Pruned ${deletedIds.length} stale $noun ($failures failed).';
        return _PruneDoneMsg(deletedIds, msg);
      };

  Cmd _cleanRunCmd(FactoryRun run) => () async {
        try {
          await engine.cleanRun(run);
          return _IssueActionDoneMsg('Cleaned worktree for ${run.runId}.');
        } catch (e) {
          return _ErrorMsg(e.toString());
        }
      };

  Cmd _mergeStackCmd(FactoryRun run) => () async {
        try {
          await engine.mergeStack(
            run,
            mergeMethod: engine.config.mergeMethod.value,
          );
          return _MergeDoneMsg(run);
        } catch (e) {
          return _ErrorMsg(e.toString());
        }
      };

  Cmd _mergeRunCmd(FactoryRun run) => () async {
        try {
          await engine.approveRun(
            run,
            merge: true,
            mergeMethod: engine.config.mergeMethod.value,
          );
          return _MergeDoneMsg(run);
        } catch (e) {
          return _ErrorMsg(e.toString());
        }
      };

  @override
  View view() {
    final totalW = width > 20 ? width : 104;
    final totalH = height > 8 ? height : 32;
    final repoLabel = resolvedRepo.isEmpty ? (repo ?? 'auto') : resolvedRepo;
    final modeText = mockMode ? ' MOCK ' : ' LM STUDIO ';
    final badge = mockMode
        ? _Palette.badgeMock.render(modeText)
        : _Palette.badgeLive.render(modeText);
    final awaiting = awaitingApprovalCount;
    final unread = totalUnreadMessages;
    final unreadPlain = unread > 0 ? ' │ 💬 $unread ' : '';
    final unreadRendered = unread > 0
        ? '${_Palette.border.render(' │ ')}'
            '${_Palette.warn.render('💬 $unread ')}'
        : '';
    final awaitingPlain = awaiting > 0 ? ' │ ⏸ $awaiting awaiting ' : '';
    final awaitingRendered = awaiting > 0
        ? '${_Palette.border.render(' │ ')}'
            '${_Palette.accent.render('⏸ $awaiting awaiting ')}'
        : '';
    final working = isBusy || chatBusy;
    final workPlain = working
        ? '$spinnerFrame working '
        : '';
    final workRendered = working ? _Palette.warn.render(workPlain) : '';
    final leftHeaderPlain =
        ' ⚒ FOUNDRY │ $repoLabel │ $modeText$awaitingPlain$unreadPlain';
    final headerPad =
        (totalW - leftHeaderPlain.length - workPlain.length).clamp(0, totalW);
    final headerLine = _Palette.header.render(
      '${_Palette.accent.render(' ⚒ FOUNDRY ')}'
      '${_Palette.border.render('│')}'
      ' $repoLabel '
      '${_Palette.border.render('│')} '
      '$badge'
      '$awaitingRendered'
      '$unreadRendered'
      '${' ' * headerPad}'
      '$workRendered',
    );

    final rule = _Palette.border.render('─' * totalW);
    // Reserve header (1) + top rule (1) + bottom rule (1) + footer (1).
    final bodyHeight = (totalH - 4).clamp(4, totalH);

    final bodyLines = showQuitConfirm
        ? _overlayQuitConfirm(totalW, bodyHeight)
        : detailRun != null
            ? _buildRunDetailView(detailRun!, totalW, bodyHeight)
            : showSettings
                ? _buildSettingsPane(totalW, bodyHeight)
                : showHelp
                    ? _buildHelpPane(totalW, bodyHeight)
                    : _buildMainView(totalW, bodyHeight);

    final buf = StringBuffer()
      ..writeln(headerLine)
      ..writeln(rule);

    for (var i = 0; i < bodyHeight; i++) {
      buf.writeln(i < bodyLines.length ? bodyLines[i] : ''.padRight(totalW));
    }

    final statusPrefix = statusLine.startsWith('Error:') ? '!' : '•';
    final hintsText = showQuitConfirm
        ? 'y / Enter confirm · n / Esc / q cancel'
        : detailRun != null
            ? '${_canOpenPr(detailRun) ? 'o open PR · ' : ''}[ / ] PgUp/PgDn scroll logs · Esc back to list · q quit'
            : pendingPrunePlan != null || pendingDeleteRun != null
                ? 'y confirm · any key cancel'
                : issueFormMode != IssueFormMode.none
                    ? issueFormMode == IssueFormMode.confirmDelete
                        ? 'y confirm · any key cancel'
                        : 'Enter continue · Esc cancel'
                    : showSettings
                        ? settingsEditField != SettingsEditField.none
                            ? 'Enter apply · Esc cancel'
                            : '↑/↓ select · Enter edit · m model · e effort · r refresh · Esc close'
                        : chatFocused
                            ? '↑/↓ PgUp/PgDn scroll · Enter send · /clear · Tab/Esc issues'
                            : showHelp
                                ? '?/Esc close'
                                : showClosedRuns
                                    ? switch (selectedClosedRun?.outcome) {
                                        RunOutcome.queued ||
                                            RunOutcome.running =>
                                          '${_xHintFor(selectedClosedRun)} · w issues · P prune · ${showChat ? 'c hide chat' : 'c chat'} · ? help',
                                        RunOutcome.awaitingApproval =>
                                          'a approve · m merge · x reject · w issues · ? help',
                                        final o? when o != RunOutcome.approved =>
                                          'r resume · f restart · d clean · D del · P prune · w issues',
                                        _ =>
                                          'w issues · P prune · ${showChat ? 'c hide chat' : 'c chat'} · s settings · ? help',
                                      }
                                    : switch (selectedIssueRun?.outcome) {
                                        RunOutcome.queued ||
                                            RunOutcome.running =>
                                          '${_xHintFor(selectedIssueRun)} · w runs · ${showChat ? 'c hide chat' : 'c chat'} · ? help',
                                        RunOutcome.awaitingApproval =>
                                          'a approve · m merge · x reject · ? help',
                                        final o? when o != RunOutcome.approved =>
                                          AgentGraphEngine.canResume(
                                                  selectedIssueRun!)
                                              ? 'r resume · f restart · ${showChat ? 'c hide chat' : 'c chat'} · ? help'
                                              : 'r retry · f restart · ${showChat ? 'c hide chat' : 'c chat'} · ? help',
                                        _ =>
                                          'n new · e edit · d close · w runs · P prune · ${showChat ? 'c hide chat' : 'c chat'} · s settings · ? help',
                                      };

    final statusMaxW = (totalW - hintsText.length - 4).clamp(10, totalW);
    final statusLeft = _truncate(' $statusPrefix $statusLine', statusMaxW);
    final gap =
        (totalW - statusLeft.length - hintsText.length - 1).clamp(1, totalW);
    final footerText = '$statusLeft${' ' * gap}$hintsText ';
    final footerStyle =
        statusLine.startsWith('Error:') ? _Palette.err : _Palette.footerBar;
    buf
      ..writeln(rule)
      ..write(footerStyle.render(_pad(footerText, totalW)));

    return View(
      content: buf.toString(),
      altScreen: true,
      windowTitle: 'Foundry — $repoLabel',
    );
  }

  /// Centers the quit-confirmation modal in the body area.
  ///
  /// Shows a plain `Quit Foundry?` prompt when idle, or a warning naming the
  /// work at risk when [quitAtRiskReasons] is non-empty.
  List<String> _overlayQuitConfirm(int totalW, int bodyHeight) {
    final reasons = quitAtRiskReasons;
    final modalW = (totalW - 16).clamp(32, 56);
    final innerW = modalW - 2;
    final lines = <String>[
      _styledPad(' Quit Foundry? ', innerW, _Palette.err),
      '',
      if (reasons.isEmpty)
        _styledPad(' Are you sure you want to quit?', innerW, _Palette.muted)
      else ...[
        _styledPad(' Quitting now may lose work:', innerW, _Palette.warn),
        for (final reason in reasons)
          _styledPad('  • $reason', innerW, _Palette.warn),
      ],
      '',
      _styledPad(' y / Enter: quit    n / Esc / q: cancel', innerW, _Palette.accent),
    ];
    final modalH = lines.length + 2;
    final top = ((bodyHeight - modalH) / 2).floor().clamp(0, bodyHeight);
    final left = ((totalW - modalW) / 2).floor().clamp(0, totalW);
    final border = _Palette.border.render;
    final modal = <String>[
      border('┌${'─' * innerW}┐'),
      for (final line in lines) '${border('│')}$line${border('│')}',
      border('└${'─' * innerW}┘'),
    ];
    final out = <String>[];
    for (var i = 0; i < bodyHeight; i++) {
      final modalRow = i - top;
      if (modalRow < 0 || modalRow >= modal.length) {
        out.add(''.padRight(totalW));
      } else {
        final row = modal[modalRow];
        out.add('${' ' * left}$row${' ' * (totalW - left - row.length).clamp(0, totalW)}');
      }
    }
    return out;
  }

  List<String> _buildMainView(int w, int h) {
    final formActive = issueFormMode != IssueFormMode.none;
    final mainH = formActive ? (h - 2).clamp(2, h) : h;

    List<String> rows;
    if (w < 72) {
      // Narrow terminal: flip full-width between Issues and Chat.
      rows = showChat && chatFocused
          ? _buildChatPane(w, mainH, contextIssue: selectedIssue)
          : showClosedRuns
              ? _buildClosedRunsLeftPane(w, mainH)
              : _buildIssuesListAndDetail(w, mainH);
    } else if (!showChat) {
      rows = showClosedRuns
          ? _buildClosedRunsLeftPane(w, mainH)
          : _buildIssuesListAndDetail(w, mainH);
    } else {
      final leftW =
          (w * leftPaneRatio).floor().clamp(30, (w - 26).clamp(30, w));
      final rightW = (w - leftW - 3).clamp(22, w);
      final leftLines = showClosedRuns
          ? _buildClosedRunsLeftPane(leftW, mainH)
          : _buildIssuesListAndDetail(leftW, mainH);
      final rightLines = _buildChatPane(
        rightW,
        mainH,
        contextIssue: selectedIssue,
      );
      final vSep = _Palette.border.render(' │ ');
      rows = [
        for (var i = 0; i < mainH; i++)
          '${i < leftLines.length ? leftLines[i] : ''.padRight(leftW)}'
          '$vSep'
          '${i < rightLines.length ? rightLines[i] : ''.padRight(rightW)}',
      ];
    }

    if (formActive) {
      final label = switch (issueFormMode) {
        IssueFormMode.createTitle => 'New issue title: $formBuffer▌',
        IssueFormMode.createBody => 'New issue body: $formBuffer▌',
        IssueFormMode.editTitle => 'Edit #${selectedIssue?.number} title: $formBuffer▌',
        IssueFormMode.editBody => 'Edit #${selectedIssue?.number} body: $formBuffer▌',
        IssueFormMode.confirmDelete =>
          'Permanently delete #${selectedIssue?.number} "${selectedIssue?.title}"? [y/N]',
        IssueFormMode.none => '',
      };
      final style = issueFormMode == IssueFormMode.confirmDelete
          ? _Palette.err
          : _Palette.selectedRow;
      rows
        ..add(_Palette.border.render('─' * w))
        ..add(_styledPad(' $label', w, style));
    }

    return rows;
  }

  List<String> _buildClosedRunsLeftPane(int w, int h) {
    final runs = closedRuns;
    final selectedRun = selectedClosedRun;
    if (selectedRun == null) {
      return [
        _styledPad(
          'OTHER RUNS (0)  [w/Esc back to issues]',
          w,
          _Palette.sectionTitle,
        ),
        ''.padRight(w),
        _styledPad(
          '  No closed or unlisted issue runs.',
          w,
          _Palette.muted,
        ),
      ];
    }

    final lines = <String>[
      _styledPad(
        'OTHER RUNS (${runs.length})  [w/Esc back to issues]',
        w,
        _Palette.sectionTitle,
      ),
      ''.padRight(w),
    ];

    final clampedIdx = closedRunIndex.clamp(0, runs.length - 1);
    for (var i = 0; i < runs.length && lines.length < h; i++) {
      final run = runs[i];
      final isSelected = i == clampedIdx;
      final cursor = isSelected ? '▸ ' : '  ';
      final text = _runRowText(
        cursor: cursor,
        identity: '#${run.issueNumber} ${run.issueTitle}',
        run: run,
        w: w,
      );
      lines.add(
        isSelected
            ? _styledPad(text, w, _Palette.selectedRow)
            : _styledPad(text, w, _runOutcomeStyle(run.outcome)),
      );
    }
    return lines;
  }

  List<String> _buildIssuesList(int w, int h) {
    final lines = <String>[
      _styledPad('ISSUES (${issues.length})', w, _Palette.sectionTitle),
      ''.padRight(w),
    ];
    final nodes = issueTreeNodes;
    if (nodes.isEmpty) {
      lines.add(
        _styledPad(
          isBusy ? '  Loading...' : '  No open issues. Press n to create one.',
          w,
          _Palette.muted,
        ),
      );
      return lines;
    }
    final unreadByIssue = engine.chatStore.unreadCounts();
    final bodyH = (h - lines.length).clamp(0, h);
    if (bodyH == 0) return lines;
    final clampedIdx = selectedIndex.clamp(0, nodes.length - 1);
    final selectedNode = nodes[clampedIdx];
    final selectedCaption = _summaryCaptionFor(selectedNode.issue);
    final captionIndent = '    ${'   ' * selectedNode.depth}';
    final selectedCaptionLines = selectedCaption == null
        ? const <String>[]
        : _wrap(selectedCaption, (w - captionIndent.length).clamp(12, w))
            .take(2)
            .toList();
    final selectedHeight = (1 + selectedCaptionLines.length).clamp(1, bodyH);
    final otherRows = bodyH - selectedHeight;
    final start = (clampedIdx - otherRows).clamp(0, clampedIdx);
    for (var i = start; i < nodes.length && lines.length < h; i++) {
      final node = nodes[i];
      final issue = node.issue;
      final isSelected = i == clampedIdx;
      final cursor = isSelected ? '▸ ' : '  ';
      final run = latestRunForIssue(issue.number);
      final unread = unreadByIssue[issue.number] ?? 0;
      final unreadTag = unread > 0 ? ' [💬$unread]' : '';
      final triage = triageResults[issue.number];
      final triageTag = triage != null ? ' [${triage.decision.name}]' : '';
      final identity =
          '${node.treePrefix}#${issue.number} ${issue.title}$unreadTag$triageTag';
      final text = _runRowText(
        cursor: cursor,
        identity: identity,
        run: run,
        w: w,
      );
      lines.add(
        isSelected
            ? _styledPad(text, w, _Palette.selectedRow)
            : run != null
                ? _styledPad(text, w, _runOutcomeStyle(run.outcome))
                : _pad(text, w),
      );
      if (isSelected && lines.length < h) {
        for (final captionLine in selectedCaptionLines) {
          if (lines.length >= h) break;
          lines.add(_styledPad('$captionIndent$captionLine', w, _Palette.muted));
        }
      }
    }
    return lines;
  }

  String? _summaryCaptionFor(GitHubIssue issue) {
    final existing = existingSummaryFor(issue);
    if (existing != null) return existing;
    if (summaryLoadingIssues.contains(issue.number)) {
      return '$spinnerFrame Summarizing…';
    }
    if (summaryErrorIssues.contains(issue.number)) {
      return 'Summary unavailable';
    }
    return null;
  }

  String _runStatusIcon(RunOutcome outcome) => switch (outcome) {
        RunOutcome.running => spinnerFrame,
        RunOutcome.queued => '⧗',
        RunOutcome.awaitingInput => '?',
        RunOutcome.awaitingApproval => '⏸',
        RunOutcome.changesRequested => '↩',
        RunOutcome.held => '⏸',
        RunOutcome.failed => '✗',
        RunOutcome.approved => '✓',
      };

  static String _runOutcomeTag(RunOutcome outcome) => switch (outcome) {
        RunOutcome.running => 'running',
        RunOutcome.queued => 'queued',
        RunOutcome.awaitingInput => 'awaiting input',
        RunOutcome.awaitingApproval => 'awaiting approval',
        RunOutcome.changesRequested => 'changes requested',
        RunOutcome.held => 'held',
        RunOutcome.failed => 'failed',
        RunOutcome.approved => 'approved',
      };

  static Style _runOutcomeStyle(RunOutcome outcome) => switch (outcome) {
        RunOutcome.running => _Palette.warn,
        RunOutcome.queued => _Palette.muted,
        RunOutcome.awaitingInput => _Palette.warn,
        RunOutcome.awaitingApproval => _Palette.accent,
        RunOutcome.changesRequested ||
        RunOutcome.held ||
        RunOutcome.failed =>
          _Palette.err,
        RunOutcome.approved => _Palette.ok,
      };

  /// Status pill for a run row using the shared icon + label mapping
  /// (e.g. `⠋ running · Build`, `✗ failed`, `⏸ awaiting approval`, `? awaiting input`).
  String _runStatusPill(FactoryRun run) {
    final icon = _runStatusIcon(run.outcome);
    final label = _runOutcomeTag(run.outcome);
    if (run.outcome == RunOutcome.running) {
      final nodeLabel = _runCurrentNodeLabel(run);
      if (nodeLabel != null) return '$icon $label · $nodeLabel';
    }
    return '$icon $label';
  }

  /// Short current-node label for [run], or `null` when no node is active.
  String? _runCurrentNodeLabel(FactoryRun run) =>
      run.currentNode == null ? null : _shortNodeLabel(run.currentNode);

  /// Human-readable elapsed time for [run] (from [FactoryRun.completedAt]
  /// when present, otherwise now).
  String _runElapsedLabel(FactoryRun run) {
    final end = run.completedAt ?? DateTime.now();
    final d = end.difference(run.startedAt);
    if (d.inDays > 0) return '${d.inDays}d ${d.inHours % 24}h';
    if (d.inHours > 0) return '${d.inHours}h ${d.inMinutes % 60}m';
    if (d.inMinutes > 0) return '${d.inMinutes}m';
    return '${d.inSeconds}s';
  }

  /// `plan N · build M` counters, or `null` when neither loop has run.
  String? _runCountersLabel(FactoryRun run) =>
      (run.planLoops > 0 || run.buildLoops > 0)
          ? 'plan ${run.planLoops} · build ${run.buildLoops}'
          : null;

  /// Contextual token shown on a run row when relevant: [FactoryRun.reason]
  /// for failed/held, and PR number(s) for awaitingApproval/approved.
  String? _runContextualToken(FactoryRun run) => switch (run.outcome) {
        RunOutcome.failed || RunOutcome.held =>
          (run.reason != null && run.reason!.isNotEmpty) ? run.reason : null,
        RunOutcome.awaitingApproval || RunOutcome.approved => run.prs.isEmpty
            ? null
            : run.prs.length == 1
                ? 'PR #${run.prs.first.number}'
                : 'PRs ${run.prs.map((p) => '#${p.number}').join(', ')}',
        _ => null,
      };

  /// Builds a pill-first list row: cursor, status pill, identity, then
  /// trailing tokens (elapsed, current node, counters, contextual token).
  ///
  /// When the row exceeds [w], trailing tokens are dropped in the order
  /// contextual token, counters, node, elapsed, and only then is the
  /// identity truncated — the status pill is never truncated away.
  String _runRowText({
    required String cursor,
    required String identity,
    required FactoryRun? run,
    required int w,
  }) {
    if (run == null) return _pad('$cursor$identity', w);
    final pill = _runStatusPill(run);
    final prefix = '$cursor$pill ';
    if (prefix.length >= w) return _pad(pill, w);
    final kept = <String?>[
      _runContextualToken(run),
      _runCountersLabel(run),
      if (run.outcome != RunOutcome.running) _runCurrentNodeLabel(run),
      _runElapsedLabel(run),
    ].whereType<String>().toList();
    String assemble(String id) {
      final suffix = kept.isEmpty ? '' : ' · ${kept.join(' · ')}';
      return '$prefix$id$suffix';
    }

    var text = assemble(identity);
    while (text.length > w && kept.isNotEmpty) {
      kept.removeAt(0);
      text = assemble(identity);
    }
    if (text.length > w) {
      final idBudget = (w - prefix.length).clamp(1, w);
      text = '$prefix${_truncate(identity, idBudget)}';
    }
    return _pad(text, w);
  }

  List<String> _buildIssuesListAndDetail(int w, int h) {
    final listH = (h * issuesListRatio).floor().clamp(3, (h - 2).clamp(3, h));
    final lines = _buildIssuesList(w, listH);
    while (lines.length < listH) {
      lines.add(''.padRight(w));
    }
    lines.add(_Palette.border.render('─' * w));
    final detail = _buildIssueDetail(w, (h - listH - 1).clamp(1, h));
    lines.addAll(detail);
    return lines;
  }

  List<String> _buildIssueDetail(int w, int h) {
    final lines = <String>[];
    final node = selectedIssueNode;
    final issue = node?.issue;
    if (issue == null) {
      lines.add(_styledPad('No issue selected.', w, _Palette.muted));
      return lines;
    }
    final parentNumber = node?.parentNumber;
    final metaParts = <String>[
      if (parentNumber != null) 'Parent: #$parentNumber',
      'Labels: ${issue.labels.isEmpty ? '(none)' : issue.labels.join(', ')}',
    ];
    lines
      ..add(_styledPad('#${issue.number}: ${issue.title}', w, _Palette.accent))
      ..add(
        _styledPad(
          metaParts.join('  ·  '),
          w,
          _Palette.muted,
        ),
      )
      ..add(''.padRight(w));
    for (final line in _wrap(issue.body.trim(), w)) {
      if (lines.length >= h - 4) break;
      lines.add(_pad(line, w));
    }

    final triage = triageResults[issue.number];
    if (triage != null && lines.length < h - 2) {
      final decisionStyle = switch (triage.decision) {
        TriageDecision.accept => _Palette.ok,
        TriageDecision.needsInfo || TriageDecision.defer => _Palette.warn,
        TriageDecision.reject => _Palette.err,
      };
      lines
        ..add(''.padRight(w))
        ..add(_styledPad('── Triage Result ──', w, _Palette.sectionTitle))
        ..add(
          _styledPad(
            'Decision: ${triage.decision.name.toUpperCase()}  ·  Complexity: ${triage.complexity}',
            w,
            decisionStyle,
          ),
        );
      for (final line in _wrap(triage.summary, w)) {
        if (lines.length >= h - 1) break;
        lines.add(_pad(line, w));
      }
      if (lines.length < h) {
        lines.add(
          _styledPad(
            '[r] Run in factory  [c] Discuss  [e] Edit  [d] Close',
            w,
            _Palette.accent,
          ),
        );
      }
    }
    return lines;
  }

  static String _shortNodeLabel(GraphNode? node) => switch (node) {
        GraphNode.issueReview => 'Scope',
        GraphNode.plan => 'Plan',
        GraphNode.planReview => 'Plan Rev',
        GraphNode.build => 'Build',
        GraphNode.verify => 'Verify',
        GraphNode.codeReview => 'Review',
        GraphNode.openPr => 'Open PR',
        GraphNode.prReview => 'PR Rev',
        GraphNode.awaitApproval => 'Approval',
        null => 'Starting',
      };

  static String _stripLogTimestamp(String line) {
    final trimmed = line.trim();
    if (trimmed.length > 11 &&
        trimmed.startsWith('[') &&
        trimmed[9] == ']' &&
        trimmed[10] == ' ') {
      return trimmed.substring(11);
    }
    return trimmed;
  }

  (int, int) _chatPaneSize() {
    final totalW = width > 20 ? width : 104;
    final totalH = height > 8 ? height : 32;
    final bodyHeight = (totalH - 4).clamp(4, totalH);
    final mainH = issueFormMode != IssueFormMode.none
        ? (bodyHeight - 2).clamp(2, bodyHeight)
        : bodyHeight;
    if (totalW < 72) return (totalW, mainH);
    final leftW =
        (totalW * leftPaneRatio).floor().clamp(30, (totalW - 26).clamp(30, totalW));
    final rightW = (totalW - leftW - 3).clamp(22, totalW);
    return (rightW, mainH);
  }

  List<(String, Style)> _wrapChatMessages(List<ChatMessage> messages, int w) {
    final wrapped = <(String, Style)>[];
    for (final msg in messages) {
      if (msg.sender == 'tool') {
        for (final line in _wrapWithPrefix(msg.text, '⚙ ', w)) {
          wrapped.add((line, _Palette.muted));
        }
        continue;
      }
      final (label, style) = switch (msg.sender) {
        'you' => ('You:', _Palette.userLabel),
        _ => ('Agent:', _Palette.accent),
      };
      wrapped.add((label, style));
      for (final bodyLine in _wrap(msg.text, w)) {
        wrapped.add((bodyLine, style));
      }
      wrapped.add(('', _Palette.muted));
    }
    return wrapped;
  }

  List<String> _chatInputLines(int w, int h) {
    final allInputLines = chatFocused
        ? _wrapWithPrefix('$chatInput▌', '> ', w)
        : const ['> '];
    final maxInputRows = (h ~/ 3).clamp(1, 5);
    return allInputLines.length > maxInputRows
        ? allInputLines.sublist(allInputLines.length - maxInputRows)
        : allInputLines;
  }

  FoundryTuiModel _scrollChat(int delta) {
    final (chatW, chatH) = _chatPaneSize();
    final wrapped = _wrapChatMessages(chatMessages, chatW);
    final inputLines = _chatInputLines(chatW, chatH);
    final bottomRows = 2 + inputLines.length;
    final room = (chatH - 2 - bottomRows).clamp(1, chatH);
    final maxOffset = (wrapped.length - room).clamp(0, wrapped.length);
    final nextOffset = (chatScrollOffset + delta).clamp(0, maxOffset);
    if (nextOffset == chatScrollOffset) return this;
    return copyWith(chatScrollOffset: nextOffset);
  }

  List<String> _buildChatPane(
    int w,
    int h, {
    GitHubIssue? contextIssue,
  }) {
    if (contextIssue != null && isIssueChatVisible(contextIssue.number)) {
      engine.chatStore.markRead(contextIssue.number);
    }
    final displayMessages = _displayedChatMessages(contextIssue);
    final wrapped = _wrapChatMessages(displayMessages, w);
    final promptStyle = chatFocused ? _Palette.selectedRow : _Palette.muted;
    final visibleInputLines = _chatInputLines(w, h);

    // Reserve status ("Ready" / thinking / awaiting input) + divider + wrapped input rows.
    final bottomRows = 2 + visibleInputLines.length;
    final room = (h - 2 - bottomRows).clamp(1, h);
    final maxOffset = (wrapped.length - room).clamp(0, wrapped.length);
    final effectiveOffset = chatScrollOffset.clamp(0, maxOffset);
    final end = (wrapped.length - effectiveOffset).clamp(0, wrapped.length);
    final start = (end - room).clamp(0, end);

    final issueCtx = contextIssue != null ? ' · #${contextIssue.number}' : '';
    final scrollCtx = effectiveOffset > 0 ? ' · ↑$effectiveOffset' : '';
    final awaitingInput = contextIssue != null &&
        selectedIssueRun?.outcome == RunOutcome.awaitingInput &&
        selectedIssueRun?.pendingQuestion != null;
    final inputCtx = awaitingInput ? ' · REPLY NEEDED' : '';
    final title = 'AGENT CHAT$issueCtx$inputCtx$scrollCtx';
    final lines = <String>[
      _styledPad(title, w, awaitingInput ? _Palette.warn : _Palette.sectionTitle),
      ''.padRight(w),
    ];

    for (final (text, style) in wrapped.sublist(start, end)) {
      lines.add(text.isEmpty ? ''.padRight(w) : _styledPad(text, w, style));
    }

    // Queued messages stay visible above the input, outside the
    // chatScrollOffset-trimmed history window, and are never shown as sent
    // `You:` messages.
    final queuedLines = <String>[];
    for (final queued in pendingChatMessages) {
      for (final line in _wrapWithPrefix(queued, 'queued: ', w)) {
        queuedLines.add(_styledPad(line, w, _Palette.muted));
      }
    }
    final queuedRows = queuedLines.length;
    final historyRoom = (h - 2 - bottomRows - queuedRows).clamp(0, h);
    while (lines.length < 2 + historyRoom) {
      lines.add(''.padRight(w));
    }
    lines.addAll(queuedLines);

    final statusRow = awaitingInput
        ? _styledPad(
            'Awaiting your reply to resume run',
            w,
            _Palette.warn,
          )
        : chatBusy
            ? _styledPad(
                'Agent: $spinnerFrame thinking...',
                w,
                _Palette.warn,
              )
            : _styledPad('Agent: Ready', w, _Palette.muted);

    final inputRule = _Palette.border.render('─' * w);
    lines
      ..add(statusRow)
      ..add(inputRule);
    for (final inputLine in visibleInputLines) {
      lines.add(_styledPad(inputLine, w, promptStyle));
    }
    return lines;
  }

  /// Full-screen run detail view, opened with Enter on a focused run.
  ///
  /// Shows the status pill/outcome, current node, elapsed time, plan/build
  /// counters (flush right), pipeline stepper/node checklist, progress bar,
  /// approval summary, reason/question context, and the scrollable log tail.
  List<String> _buildRunDetailView(FactoryRun run, int w, int h) {
    final lines = <String>[];
    final icon = _runStatusIcon(run.outcome);
    final nodeLabel = _runCurrentNodeLabel(run);
    final leftMeta = <String>[
      if (nodeLabel != null) 'node: $nodeLabel',
      'elapsed ${_runElapsedLabel(run)}',
    ].join(' · ');
    final counters = _runCountersLabel(run);
    lines.add(
      _styledPad(
        'RUN ${_runOutcomeTag(run.outcome).toUpperCase()} $icon · #${run.issueNumber} ${run.issueTitle} · ${run.runId}',
        w,
        _runOutcomeStyle(run.outcome),
      ),
    );
    if (counters != null && counters.isNotEmpty) {
      final leftPart = leftMeta.isNotEmpty ? ' $leftMeta' : '';
      final gap = w - leftPart.length - counters.length;
      if (gap >= 1) {
        lines.add(_styledPad('$leftPart${' ' * gap}$counters', w, _Palette.muted));
      } else {
        lines.add(_styledPad('$leftPart · $counters', w, _Palette.muted));
      }
    } else if (leftMeta.isNotEmpty) {
      lines.add(_styledPad(' $leftMeta', w, _Palette.muted));
    }
    if (run.outcome == RunOutcome.failed || run.outcome == RunOutcome.held) {
      if (run.reason != null && run.reason!.isNotEmpty) {
        lines.add(_styledPad(' Reason: ${run.reason}', w, _Palette.err));
      }
    }
    if (run.outcome == RunOutcome.awaitingInput &&
        run.pendingQuestion != null) {
      lines.add(_styledPad('── Pending Question ──', w, _Palette.sectionTitle));
      for (final line in _wrap(run.pendingQuestion!.message, w)) {
        if (lines.length >= h - 2) break;
        lines.add(_styledPad(' $line', w, _Palette.warn));
      }
      for (var i = 0; i < run.pendingQuestion!.options.length; i++) {
        if (lines.length >= h - 2) break;
        lines.add(_styledPad('  ${i + 1}) ${run.pendingQuestion!.options[i]}', w, _Palette.muted));
      }
    }

    if (run.outcome == RunOutcome.awaitingApproval) {
      lines.addAll(_buildApprovalSummaryLines(run, w, h - lines.length));
    } else {
      // Compact node checklist: 3 columns when wide enough, else 1 per line.
      final nodes = GraphNode.values;
      if (w >= 46) {
        final colW = (w ~/ 3).clamp(12, w);
        for (var i = 0; i < nodes.length && lines.length < h - 2; i += 3) {
          final buf = StringBuffer();
          var usedW = 0;
          for (var j = i; j < i + 3 && j < nodes.length; j++) {
            final node = nodes[j];
            final status = run.nodeStatuses[node] ?? NodeStatus.pending;
            final (icon, style) = _nodeIconAndStyle(status);
            final cell = _pad('$icon ${_shortNodeLabel(node)}', colW);
            buf.write(style.render(cell));
            usedW += cell.length;
          }
          if (usedW < w) buf.write(''.padRight(w - usedW));
          lines.add(buf.toString());
        }
      } else {
        for (final node in nodes) {
          if (lines.length >= h - 2) break;
          final status = run.nodeStatuses[node] ?? NodeStatus.pending;
          final (icon, style) = _nodeIconAndStyle(status);
          final arrow =
              node == GraphNode.planReview || node == GraphNode.codeReview
                  ? ' ↺'
                  : '';
          lines.add(_styledPad(' $icon ${node.label}$arrow', w, style));
        }
      }
    }

    // Progress bar: fraction of nodes passed (or running).
    if (lines.length < h - 1) {
      final done = run.nodeStatuses.values
          .where((s) => s == NodeStatus.passed || s == NodeStatus.running)
          .length;
      final total = GraphNode.values.length;
      final barW = (w - 12).clamp(8, 40);
      final filled = (done * barW / total).round().clamp(0, barW);
      final bar = '${'█' * filled}${'░' * (barW - filled)}';
      lines.add(
        _styledPad(' Progress $bar $done/$total', w, _Palette.muted),
      );
    }

    final partitioned = _partitionRunLogs(logsForRun(run));
    if (run.outcome == RunOutcome.running &&
        partitioned.lastTool != null &&
        lines.length < h) {
      final countLabel = partitioned.toolCount == 1
          ? '1 call'
          : '${partitioned.toolCount} calls';
      lines.add(
        _styledPad(
          'last tool: ${partitioned.lastTool} ($countLabel)',
          w,
          _Palette.muted,
        ),
      );
    }

    final remaining = h - lines.length;
    if (remaining >= 2) {
      final logHeader = logScrollOffset > 0
          ? '── Logs (+$logScrollOffset, [ / ] scroll) ──'
          : '── Recent Logs ([ / ] scroll) ──';
      lines.add(_styledPad(logHeader, w, _Palette.sectionTitle));

      final logs = partitioned.entries;
      final room = (h - lines.length).clamp(1, h);
      final total = logs.length;
      final maxOffset = (total - room).clamp(0, 500);
      final effectiveOffset = logScrollOffset.clamp(0, maxOffset);
      final end = (total - effectiveOffset).clamp(0, total);
      final start = (end - room).clamp(0, end);

      if (logs.isEmpty) {
        lines.add(_styledPad('  (no logs yet)', w, _Palette.muted));
      } else {
        for (final entry in logs.sublist(start, end)) {
          lines.add(_styledPad(entry, w, _Palette.muted));
        }
      }
    }
    return lines;
  }

  static ({List<String> entries, String? lastTool, int toolCount})
      _partitionRunLogs(List<String> logs) {
    final entries = <String>[];
    String? lastTool;
    var toolCount = 0;
    for (final line in logs) {
      final stripped = _stripLogTimestamp(line).trimLeft();
      if (stripped.startsWith('tool: ')) {
        toolCount++;
        lastTool = stripped.substring('tool: '.length).trim();
      } else {
        entries.add(line);
      }
    }
    return (entries: entries, lastTool: lastTool, toolCount: toolCount);
  }

  List<String> _buildApprovalSummaryLines(
    FactoryRun run,
    int w,
    int maxLines,
  ) {
    final lines = <String>[];
    if (maxLines <= 0) return lines;

    void addLine(String line) {
      if (lines.length < maxLines) lines.add(line);
    }

    addLine(
      _styledPad(
        'Branch: ${run.branch} → ${run.baseBranch}',
        w,
        _Palette.muted,
      ),
    );
    final canOpenPr = _canOpenPr(run);
    addLine(
      _styledPad(
        '── Pull Requests (${run.prs.length})${canOpenPr ? '  [o: open in browser]' : ''} ──',
        w,
        _Palette.sectionTitle,
      ),
    );

    if (run.prs.isEmpty) {
      addLine(_styledPad('  (none opened yet)', w, _Palette.muted));
    } else {
      final prReview =
          run.reviews.where((r) => r.node == GraphNode.prReview).lastOrNull;
      for (final pr in run.prs) {
        final state = prReview == null
            ? 'open'
            : (prReview.approved ? 'approved' : 'changes requested');
        addLine(_pad('  #${pr.number} ${pr.title} ($state)', w));
        addLine(
          _styledPad(
            '    ${pr.headBranch} → ${pr.baseBranch}',
            w,
            _Palette.muted,
          ),
        );
        addLine(_styledPad('    ${pr.url}', w, _Palette.muted));
      }
    }

    final prReview =
        run.reviews.where((r) => r.node == GraphNode.prReview).lastOrNull;
    if (prReview != null && lines.length < maxLines) {
      final vStyle = prReview.approved ? _Palette.ok : _Palette.err;
      addLine(
        _styledPad(
          '── PR Review Verdict (${prReview.approved ? 'APPROVED' : 'REJECTED'}) ──',
          w,
          vStyle,
        ),
      );
      for (final line in _wrap(prReview.summary, w)) {
        if (lines.length >= maxLines - 1) break;
        addLine(_pad(line, w));
      }
    }

    addLine(
      _styledPad(
        '[a] Approve  [m] Approve & Merge  [M] Merge Stack  [x] Request Changes',
        w,
        _Palette.accent,
      ),
    );
    return lines;
  }

  (String, Style) _nodeIconAndStyle(NodeStatus status) => switch (status) {
        NodeStatus.pending => ('·', _Palette.muted),
        NodeStatus.running => (
            spinnerFrame,
            _Palette.warn,
          ),
        NodeStatus.passed => ('✓', _Palette.ok),
        NodeStatus.failed => ('✗', _Palette.err),
        NodeStatus.waiting => ('⏸', _Palette.accent),
        NodeStatus.skipped => ('⊘', _Palette.muted),
      };

  List<String> _buildSettingsPane(int w, int h) {
    final lm = engine.config.lmStudio;
    final provider = currentProvider;
    final headerLines = <String>[
      _styledPad('SETTINGS — Provider, Models & Roles  (saved to foundry.yaml · s/Esc to close)', w, _Palette.sectionTitle),
      _Palette.border.render('─' * w),
      _styledPad(
        'Active: ${provider.label}  ·  Default: ${lm.defaultModel}  ·  Timeout: ${lm.timeoutSeconds}s',
        w,
        _Palette.accent,
      ),
      ''.padRight(w),
    ];

    final entries = <(int? rowIdx, String rendered)>[];

    void addRow(int idx, String label, String value, {Style? valueStyle}) {
      final isSelected = idx == settingsIndex;
      final cursor = isSelected ? '▸ ' : '  ';
      final text = '$cursor${label.padRight(16)} $value';
      entries.add((
        idx,
        isSelected
            ? _styledPad(text, w, _Palette.selectedRow)
            : _styledPad(text, w, valueStyle ?? _Palette.muted),
      ));
    }

    addRow(
      0,
      'Provider',
      '${provider.label}  (Enter/p to toggle LM Studio ↔ Mock)',
      valueStyle: provider == LlmProvider.mock ? _Palette.warn : _Palette.ok,
    );
    addRow(
      1,
      'Base URL',
      settingsEditField == SettingsEditField.baseUrl
          ? '$settingsBuffer▌'
          : lm.baseUrl,
    );
    addRow(
      2,
      'Timeout (s)',
      settingsEditField == SettingsEditField.timeoutSeconds
          ? '$settingsBuffer▌'
          : '${lm.timeoutSeconds}',
    );
    addRow(
      3,
      'Default model',
      settingsEditField == SettingsEditField.customModel
          ? '$settingsBuffer▌'
          : lm.defaultModel,
    );
    addRow(
      4,
      'Merge method',
      '${engine.config.mergeMethod.value}  (${engine.config.mergeMethod.label} · Enter/→ to cycle)',
      valueStyle: _Palette.ok,
    );
    addRow(
      5,
      'Max concurrent runs',
      '${engine.config.maxConcurrentRuns}  (1–8 · Enter/→ to cycle)',
      valueStyle: _Palette.ok,
    );

    entries
      ..add((null, ''.padRight(w)))
      ..add((
        null,
        _styledPad(
          '── Agent Roles  (Enter model · m cycle model · e/Tab effort) ──',
          w,
          _Palette.sectionTitle,
        ),
      ));

    for (var i = 0; i < AgentRole.values.length; i++) {
      final role = AgentRole.values[i];
      final rowIdx = SettingsLayout.roleStart + i;
      final isEditing = settingsEditField == SettingsEditField.roleModel &&
          settingsEditRole == role;
      final modelOverride = lm.models[role.key];
      final modelLabel = isEditing
          ? '$settingsBuffer▌'
          : (modelOverride ?? '(default)');
      final effortLabel = lm.efforts[role.key] ?? 'default';
      addRow(
        rowIdx,
        role.displayName,
        '${modelLabel.padRight(28)} effort: $effortLabel',
        valueStyle: modelOverride != null || effortLabel != 'default'
            ? _Palette.ok
            : _Palette.muted,
      );
    }

    entries
      ..add((null, ''.padRight(w)))
      ..add((
        null,
        _styledPad(
          modelsLoading
              ? '── Available Models ($spinnerFrame loading...) ──'
              : '── Available Models (${availableModels.length})  [Enter sets default · r refresh] ──',
          w,
          _Palette.sectionTitle,
        ),
      ));

    if (modelsError != null) {
      entries.add((null, _styledPad('  Error: $modelsError', w, _Palette.err)));
    } else if (availableModels.isEmpty) {
      entries.add((
        null,
        _styledPad(
          provider == LlmProvider.mock
              ? '  Switch provider to LM Studio or press r to fetch models.'
              : '  No models loaded yet. Press r to query /models.',
          w,
          _Palette.muted,
        ),
      ));
    } else {
      for (var i = 0; i < availableModels.length; i++) {
        final modelId = availableModels[i];
        final rowIdx = _settingsLayout.modelStart + i;
        final isSelected = rowIdx == settingsIndex;
        final isActive = modelId == lm.defaultModel;
        final cursor = isSelected ? '▸ ' : '  ';
        final mark = isActive ? '✓ ' : '  ';
        final text = '$cursor$mark$modelId';
        entries.add((
          rowIdx,
          isSelected
              ? _styledPad(text, w, _Palette.selectedRow)
              : _styledPad(text, w, isActive ? _Palette.ok : _Palette.muted),
        ));
      }
    }

    final bodyBudget = (h - headerLines.length).clamp(1, h);
    final selectedEntryPos = entries.indexWhere((e) => e.$1 == settingsIndex);
    var start = 0;
    if (selectedEntryPos >= bodyBudget) {
      start = (selectedEntryPos - bodyBudget + 1)
          .clamp(0, (entries.length - bodyBudget).clamp(0, entries.length));
    }
    final end = (start + bodyBudget).clamp(0, entries.length);
    return [
      ...headerLines,
      for (final entry in entries.sublist(start, end)) entry.$2,
    ];
  }

  List<String> _buildHelpPane(int w, int h) {
    final lines = <String>[
      _styledPad('KEYBINDINGS  (? or Esc to close)', w, _Palette.sectionTitle),
      ''.padRight(w),
      _styledPad('── Issues & Runs (Left 2/3 Pane) ──', w, _Palette.accent),
      _pad('  ↑/↓ or j/k    Select issue (or closed run)', w),
      _pad('  n             Create new issue', w),
      _pad('  e             Edit selected issue', w),
      _pad('  d             Close issue (or clean worktree in Other Runs)', w),
      _pad('  D (Shift+D)   Delete issue or run (with y/N confirm)', w),
      _pad('  t             Triage selected issue', w),
      _pad('  r             Pull issue into factory (or resume/retry)', w),
      _pad('  Enter         Open run details (no-op when no run selected)', w),
      _pad('  Esc           Close run details and return to the list', w),
      _pad('  [ / ]         Scroll run logs in the detail view (PgUp/PgDn)', w),
      _pad('  f             Restart active run for selected issue', w),
      _pad('  x             Stop active run (or reject awaiting)', w),
      _pad('  a / m         Approve / Merge (awaitingApproval)', w),
      _pad('  o             Open PR link in browser (awaitingApproval/approved)', w),
      _pad('  w             Toggle closed/unlisted runs list', w),
      _pad('  K (Shift+K)   Move selected queued run up in the queue', w),
      _pad('  P (Shift+P)   Prune stale runs & worktrees (y/N)', w),
      ''.padRight(w),
      _styledPad('── Agent Chat (Right 1/3 Pane) ──', w, _Palette.accent),
      _pad('  c             Toggle Agent Chat pane (shows & focuses when hidden)', w),
      _pad('  i             Focus issues pane (when not typing)', w),
      _pad('  Tab           Toggle focus between Issues and Chat (when visible)', w),
      _pad('  Alt+[/]       Move focus left / right (Cmd+Shift+[/] if supported)', w),
      _pad('  ↑/↓           Scroll chat history 1 line', w),
      _pad('  PgUp/PgDn     Scroll chat history 4 lines', w),
      _pad('  Enter         Send message (/clear resets chat)', w),
      _pad('  Esc           Cancel generation, unfocus, and close chat pane', w),
      ''.padRight(w),
      _styledPad('── General ──', w, _Palette.accent),
      _pad('  R (Shift+R)     Refresh issues & history', w),
      _pad('  Opt+Shift+←/→   Resize left/right panes', w),
      _pad('  s               Open Settings (provider, model, URL, timeout)', w),
      _pad('  ?               Toggle this help pane', w),
      _pad('  q / Ctrl+C      Quit Foundry (asks for confirmation)', w),
    ];
    return lines.take(h).toList();
  }

  static String _styledPad(String text, int width, Style style) =>
      style.render(_pad(text, width));

  static String _pad(String text, int width) {
    final clipped = _truncate(text, width);
    return clipped.length >= width ? clipped : clipped.padRight(width);
  }

  static String _truncate(String text, int max) {
    if (text.length <= max) return text;
    if (max <= 3) return text.substring(0, max);
    return '${text.substring(0, max - 3)}...';
  }

  static List<String> _wrapWithPrefix(
    String text,
    String prefix,
    int maxWidth,
  ) {
    if (text.isEmpty) return [prefix];
    if (maxWidth <= 0) return ['$prefix$text'];
    final firstWidth = (maxWidth - prefix.length).clamp(1, maxWidth);
    final out = <String>[];
    var isFirst = true;
    for (final rawLine in text.split('\n')) {
      final trimmedRight = rawLine.trimRight();
      if (trimmedRight.isEmpty) {
        out.add(isFirst ? prefix : '');
        isFirst = false;
        continue;
      }
      final words = trimmedRight.split(RegExp(r'\s+'));
      var current = '';
      var limit = isFirst ? firstWidth : maxWidth;
      for (final word in words) {
        if (word.isEmpty) continue;
        if (current.isEmpty) {
          var remaining = word;
          while (remaining.length > limit) {
            final chunk = remaining.substring(0, limit);
            out.add(isFirst ? '$prefix$chunk' : chunk);
            remaining = remaining.substring(limit);
            isFirst = false;
            limit = maxWidth;
          }
          current = remaining;
        } else if (current.length + 1 + word.length <= limit) {
          current = '$current $word';
        } else {
          out.add(isFirst ? '$prefix$current' : current);
          isFirst = false;
          limit = maxWidth;
          var remaining = word;
          while (remaining.length > limit) {
            out.add(remaining.substring(0, limit));
            remaining = remaining.substring(limit);
          }
          current = remaining;
        }
      }
      if (current.isNotEmpty) {
        out.add(isFirst ? '$prefix$current' : current);
        isFirst = false;
      }
    }
    return out;
  }

  static List<String> _wrap(String text, int maxWidth) {
    if (text.isEmpty) return const ['(empty)'];
    if (maxWidth <= 0) return [text];
    final out = <String>[];
    for (final rawLine in text.split('\n')) {
      final trimmedRight = rawLine.trimRight();
      if (trimmedRight.isEmpty) {
        out.add('');
        continue;
      }
      final words = trimmedRight.split(RegExp(r'\s+'));
      var current = '';
      for (final word in words) {
        if (word.isEmpty) continue;
        if (current.isEmpty) {
          if (word.length <= maxWidth) {
            current = word;
          } else {
            var remaining = word;
            while (remaining.length > maxWidth) {
              out.add(remaining.substring(0, maxWidth));
              remaining = remaining.substring(maxWidth);
            }
            current = remaining;
          }
        } else if (current.length + 1 + word.length <= maxWidth) {
          current = '$current $word';
        } else {
          out.add(current);
          if (word.length <= maxWidth) {
            current = word;
          } else {
            var remaining = word;
            while (remaining.length > maxWidth) {
              out.add(remaining.substring(0, maxWidth));
              remaining = remaining.substring(maxWidth);
            }
            current = remaining;
          }
        }
      }
      if (current.isNotEmpty) out.add(current);
    }
    return out;
  }
}

/// Launches the full-screen chat-first Foundry TUI.
Future<void> runFoundryTui({
  required AgentGraphEngine engine,
  required GitHubClient github,
  String? repo,
  String? configPath,
  bool mockMode = false,
  bool altScreen = true,
}) async {
  final cancelCompleter = Completer<void>();
  void cancelWatcher() {
    if (!cancelCompleter.isCompleted) {
      cancelCompleter.complete();
    }
  }

  try {
    // Mouse reporting is enabled (withMouseCellMotion) so dart_tui 3.7.1
    // delivers wheel/trackpad input as distinct MouseWheelMsg events instead
    // of letting the terminal emulate it as up/down arrow keys. FoundryTuiModel
    // swallows wheel events for the Issues list (see update()), while physical
    // arrow keys and j/k still navigate and [ ] / chat arrows still scroll.
    await Program(
      options: [
        if (altScreen) withAltScreen(),
        withMouseCellMotion(),
      ],
    ).run(
      FoundryTuiModel(
        engine: engine,
        github: github,
        repo: repo,
        configPath: configPath,
        mockMode: mockMode,
        watchRuns: true,
        watchCancel: cancelCompleter.future,
        onQuit: cancelWatcher,
      ),
    );
  } finally {
    cancelWatcher();
  }
}
