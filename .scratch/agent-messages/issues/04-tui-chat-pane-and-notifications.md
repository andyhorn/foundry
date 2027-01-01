# 04: TUI Issue/Run Agent Chat Pane & Visibility-Gated Notifications

Status: ready-for-agent
Blocked by: 02

## Scope

- Wire `FoundryTuiModel` (`lib/src/tui/foundry_tui.dart`) to load and display persisted per-issue/per-run messages from `ChatStore` inside the Issue/Run Agent Chat pane.
- Render `notify_human` messages and `ask_human` prompts (including numbered quick-reply `options` when present).
- When the selected run is `awaitingInput`:
  - Submitting text in the Agent Chat pane (or choosing a quick-reply option) sends the answer directly to the paused run and auto-resumes it via `RunScheduler`.
- Mark messages read when the corresponding Issue/Run Agent Chat pane is visible.
- When a new `notify_human` or `ask_human` arrives and that Issue/Run's Agent Chat pane is **not visible**:
  - Show an unread / awaiting-input badge on the issue/workstream and a footer alert.
  - Invoke `Notifier` (OS notification and/or terminal bell per `foundry.yaml`).

## Acceptance Criteria

- Messages appear in the Issue/Run Agent Chat pane and persist across view switches and restarts.
- Replying while `awaitingInput` answers the question and resumes the run without routing through `FactoryChatAgent`.
- Notifications and unread badges fire if and only if the target Issue/Run Agent Chat pane is hidden/unfocused.
- Viewing the pane clears unread indicators for that thread.
