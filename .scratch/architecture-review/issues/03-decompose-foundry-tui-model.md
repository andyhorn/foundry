# 03: Decompose FoundryTuiModel into deep in-process modules

Status: resolved
Strength: Strong
Category: in-process

## Files

- `lib/src/tui/foundry_tui.dart:187-3117` (39 fields on `FoundryTuiModel`, 42 params on `copyWith` at `293-402`)
- Duplicated text-input handling:
  - `_handleIssueFormKey` (`lines 768-776, 842-850`)
  - `_handleChatKey` (`lines 891-899, 954-962`)
  - `_handleSettingsKey` (`lines 1572-1582, 1690-1701`)
- Settings state, index arithmetic, key handling, and sync side effect inside `update()`:
  - `lines 461-466, 1559-1940, 2816-2970` (`_applyLlmSettings` calls `previousLlm.close()` synchronously)
- Workstream projection & card formatting:
  - `lines 411-457, 2389-2561`
- Text layout helpers:
  - `_styledPad`, `_pad`, `_truncate`, `_wrap` (`lines 3015-3078`)

## Problem

Understanding, navigating, or testing any single TUI concept (workstream deduplication, settings row math, inline issue form, text wrapping) requires stepping through one 3,117-line module where unrelated state fields sit in a flat interface. Text-input editing is duplicated in three key handlers, and `_applyLlmSettings` performs a synchronous `previousLlm.close()` side effect inside `update()`.

## Proposed direction

Extract pure, deep in-process modules behind `FoundryTuiModel`:

- `LineEditor` replacing the 3 duplicated text-input key handlers.
- `WorkstreamBoard` owning deduplication, outcome ranking, progress-bar formatting, and context extraction.
- `SettingsState` hiding row-index math behind semantic actions, with `LlmClient.close()` moved into a `Cmd` instead of running synchronously inside `update()`.

## Wins

- **Locality:** edit and reason about each TUI concept independently.
- **Testability:** test each extracted module directly without constructing a 39-field `FoundryTuiModel`.
- **Purity:** restores pure `update()` by moving client closing to a `Cmd`.
- **Leverage:** one `LineEditor` implementation replaces 3 handlers.

## Comments

- Implemented: extracted `LineEditor` (`lib/src/tui/line_editor.dart`), `WorkstreamBoard` (`lib/src/tui/workstream_board.dart`), and `SettingsLayout` (`lib/src/tui/settings_state.dart`) and exported them from `lib/foundry.dart`.
- Replaced the 3 duplicated text-input key handlers in `FoundryTuiModel` with `LineEditor.applyKey`, `activeWorkstreams` with `WorkstreamBoard.project`, and raw settings index math with `SettingsLayout`.
- Moved `previousLlm.close()` out of pure `update()` into a returned `Cmd`.
- Added unit tests in `test/tui_modules_test.dart`.
