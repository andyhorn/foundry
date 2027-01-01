# 01: Track per-run logs and active-run lookup by issue

Status: resolved

## Scope

Prepare the TUI state model so the **Issues** view can accurately show status, indicators, and logs for whichever issue is currently highlighted — even when multiple runs exist concurrently.

## Files

- `lib/src/tui/foundry_tui.dart`
- `lib/src/tui/workstream_board.dart` (optional helper if it keeps lookup/ranking cohesive)

## Acceptance Criteria

- Store live logs per `runId` (e.g., `Map<String, List<String>>`) instead of only a single shared `liveLogs` buffer, so switching between issues shows the highlighted issue's own logs.
- Keep `logScrollOffset` scoped/reset cleanly when the highlighted issue's run changes.
- Provide a helper to resolve the active/non-terminal run for a given `issueNumber` (matching `running`, `queued`, `awaitingApproval`, `held`, `failed`, `changesRequested`; returning `null` for `approved` or no run).
- In `_buildIssuesList`, display a compact status icon + state tag next to issues that have an active run:
  - `running`: spinner frame
  - `queued`: `⧗`
  - `awaitingApproval`: `⏸`
  - `failed` / `held` / `changesRequested`: `✗`
- Add unit tests covering per-run log isolation, active-run lookup (including hiding `approved` runs), and Issues list indicators.
