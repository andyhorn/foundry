# Spec: Agent-Initiated Messages & Notifications

## Summary

Allow factory agents (`planner`, `planReviewer`, `builder`, `codeReviewer`, `prReviewer`, and `issueReviewer`) to proactively send non-blocking notifications (`notify_human`) or ask blocking questions (`ask_human`) during a run. Messages appear in the persisted per-issue/per-run **Agent Chat** pane; whenever that pane is not visible, Foundry triggers a TUI unread/awaiting-input indicator and an OS notification / terminal bell.

## Agreed Design

1. **Trigger & scope**
   - Explicit agent tool calls only (no automatic/deterministic escalation messages).
   - Available to `planner`, `planReviewer`, `builder`, `codeReviewer`, `prReviewer`, and `issueReviewer` (excluding `triage` and `summarizer`).
   - Two tools:
     - `notify_human`: non-blocking informational message (`message`, optional `severity`/`category`). Run continues immediately.
     - `ask_human`: blocking question (`message`, optional quick-reply `options: List<String>`). Run pauses until the human replies.
   - Soft rate limits configurable in `foundry.yaml` (`max_asks_per_run`, `max_notifies_per_run`). Exceeding a cap returns a tool message to the agent rather than failing the run.

2. **Persisted per-issue/per-run chat history**
   - Persist Issue/Run Agent Chat threads under `.foundry/` alongside `.foundry/runs/<runId>.json` snapshots (replacing the current in-memory global-only `chatMessages` buffer).
   - Each message stores: sender (role/human/tool), text, timestamp, unread flag, kind (`notify` / `ask` / `reply` / `chat`), and for `ask` messages: question ID, optional `options`, and answer state.

3. **Pause & resume on `ask_human`**
   - New run outcome: `RunOutcome.awaitingInput`.
   - When `ask_human` fires, persist the paused state (including pending question metadata and node context) atomically to disk.
   - Free the `RunScheduler` concurrency slot so other queued runs can proceed.
   - On reply, persist the answer, inject it as context/tool output into the paused node, and re-schedule the run so it resumes seamlessly (surviving process restarts).

4. **CLI behavior**
   - During `foundry run <issue#>`:
     - If stdin is an interactive TTY: prompt immediately (supporting quick-reply option selection or free text) and continue the run.
     - If non-interactive / detached: persist paused state, emit notification, print the question and `foundry reply <run-id> "<answer>"` command, and exit cleanly.
   - New CLI command: `foundry reply <run-id> "<answer>"` records the reply and resumes the paused run.

5. **TUI experience & visibility-gated notifications**
   - Display agent-initiated messages directly inside the **Issue/Run Agent Chat** pane.
   - When a run is paused with `awaitingInput`, typing in its Agent Chat pane (or selecting a quick-reply option) sends the answer directly to the paused run and auto-resumes it.
   - Whenever the target Issue/Run Agent Chat pane is **not visible** (side pane closed, viewing a different issue, or on another view):
     - Show an unread / awaiting-input badge on the issue/workstream and a footer alert in the TUI.
     - Emit an OS desktop notification (e.g. `osascript` on macOS) and/or terminal bell (`\a`), configurable in `foundry.yaml`.

6. **Configuration (`foundry.yaml`)**
   - `notifications:` block (OS notification enabled, terminal bell enabled).
   - `max_asks_per_run` and `max_notifies_per_run` soft caps with sensible defaults.

## Tickets

1. [01-message-store-and-config.md](issues/01-message-store-and-config.md)
2. [02-agent-tools-and-pause-resume.md](issues/02-agent-tools-and-pause-resume.md)
3. [03-cli-prompt-and-reply-command.md](issues/03-cli-prompt-and-reply-command.md)
4. [04-tui-chat-pane-and-notifications.md](issues/04-tui-chat-pane-and-notifications.md)
