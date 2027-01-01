# 02: Render embedded Run pane inside Issues view

Status: resolved
Blocked by: 01

## Scope

Add a compact Run pane rendered directly inside the **Issues** view when the highlighted issue has an active (non-terminal) run.

## Files

- `lib/src/tui/foundry_tui.dart`

## Acceptance Criteria

- When the highlighted issue has an active/non-terminal run (`running`, `queued`, `awaitingApproval`, `held`, `failed`, `changesRequested`):
  - **Side chat closed:** left column = Issues list; right column = Issue detail on top + Run pane below.
  - **Side chat open (`c`):** left column = Issues list + Issue detail + Run pane stacked (hide the Run pane gracefully if terminal height is too small to remain readable); right column = Agent Chat.
- When the highlighted issue has no run or only an `approved` run, the Run pane is hidden and Issues uses the full existing layout.
- Run pane displays:
  - Compact `GraphNode.values` checklist with status icon and style.
  - Loop counts (`planLoops`, `buildLoops`) and outcome/reason.
  - Tail of recent logs for that specific run, respecting `logScrollOffset`.
- Update footer hints in **Issues** when an active Run pane is visible.
- Add widget/view rendering tests covering:
  - No run / approved run (Run pane hidden)
  - Active run with side chat closed (split right column)
  - Active run with side chat open (stacked left column, plus small-height fallback)
