# 03: Wire contextual Issues run keys, remove graph overlay, and update docs

Status: resolved
Blocked by: 02

## Scope

Remove the standalone full-screen graph overlay (`showGraph`, `graphReturnView`, global `g`), move run controls into **Issues**, update **Chat** / **History** `Enter` navigation, and update documentation.

## Files

- `lib/src/tui/foundry_tui.dart`
- `README.md`
- `test/` (update existing TUI tests referencing `showGraph` / `g`)

## Acceptance Criteria

- Remove `showGraph`, `graphReturnView`, `_buildGraphPane` overlay branch, and the global `g` keybinding.
- Contextual keybindings in **Issues** when the highlighted issue has an active Run pane:
  - `r`: resume/retry if resumable or failed; start a new run when no active run exists.
  - `f`: restart run.
  - `x`: stop run.
  - `[` / `]` or `PgUp` / `PgDn`: scroll logs in the Run pane.
- Starting a new run from **Issues** (`r` / `Enter`) stays in **Issues** and immediately shows the embedded Run pane for that issue.
- Pressing `Enter` on a workstream in **Chat** or a run in **History**:
  - If `awaitingApproval`, jump directly to **Approval**.
  - Otherwise, if the issue is in the open `issues` list, jump to **Issues** and select that issue (showing its Run pane).
  - If the issue is closed, approved, or missing from the open `issues` list, stay in **History** and display a clear status message.
- Update TUI keybindings and view descriptions in `README.md`.
- All existing and new tests pass (`dart test`).
