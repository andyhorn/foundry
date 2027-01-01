# Spec: Embed Run Graph Pane in Issues View

## Summary

Replace the standalone full-screen graph overlay (`showGraph` / `g`) with an embedded **Run pane** inside the **Issues** view. When the highlighted issue has an active (non-terminal) run, its graph node status, loop counts, outcome/reason, and recent logs are visible right in Issues.

## Agreed Design

1. **Remove the full-screen graph overlay**
   - Remove `showGraph`, `graphReturnView`, standalone `_buildGraphPane` overlay rendering, and the global `g` keybinding from `lib/src/tui/foundry_tui.dart`.
   - The run graph lives solely inside the **Issues** view.

2. **Visibility rule**
   - Show the Run pane whenever the highlighted issue has a non-terminal / active run: `running`, `queued`, `awaitingApproval`, `held`, `failed`, or `changesRequested`.
   - Hide the Run pane for `approved` runs or issues with no run.

3. **Layout inside Issues view**
   - **Side chat closed (default):** left column = Issues list; right column = Issue detail on top + Run pane below.
   - **Side chat open (`c`):** left column = Issues list + Issue detail + Run pane stacked (hiding the Run pane only when terminal height is too small to remain readable); right column = Agent Chat.

4. **Run pane contents**
   - Compact node checklist/status (`GraphNode.values` with status icon and style), loop counts (`planLoops`, `buildLoops`), and outcome/reason.
   - Tail of recent logs for the *highlighted* issue's run (requires per-run log storage instead of a single shared `liveLogs` buffer).

5. **Issues list indicators**
   - Show a compact status icon + state tag next to issues with an active run (spinner for `running`, `⧗` queued, `⏸` awaiting, `✗` failed/held/changes requested).

6. **Contextual keybindings in Issues**
   - When the highlighted issue has an active Run pane:
     - `r`: resume/retry if resumable or failed; start a new run when no active run exists
     - `f`: restart run
     - `x`: stop run
     - `[` / `]` or `PgUp` / `PgDn`: scroll logs

7. **Navigation & entry points**
   - Starting a new run from **Issues** (`r` / `Enter`): stay in **Issues** and immediately show the embedded Run pane for that issue.
   - Pressing `Enter` on a workstream in **Chat** or a run in **History**:
     - If `awaitingApproval`, jump directly to **Approval**.
     - Otherwise, if the issue is in the open `issues` list, jump to **Issues** and select that issue (showing its Run pane).
     - If the issue is closed, approved, or missing from the open `issues` list, stay in **History** and show a status message.

8. **Documentation**
   - Update TUI keybinding and view descriptions in `README.md` to reflect the removal of the Graph overlay and the new Issues Run pane behavior.

## Tickets

1. [01-per-run-logs-and-lookup.md](issues/01-per-run-logs-and-lookup.md)
2. [02-embed-run-pane-in-issues.md](issues/02-embed-run-pane-in-issues.md)
3. [03-contextual-run-keys-and-remove-graph-overlay.md](issues/03-contextual-run-keys-and-remove-graph-overlay.md)
