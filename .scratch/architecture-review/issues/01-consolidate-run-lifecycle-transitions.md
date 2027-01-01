# 01: Consolidate run lifecycle transitions into AgentGraphEngine

Status: resolved
Strength: Strong (Top recommendation)
Category: in-process

## Files

- `lib/src/engine/agent_graph.dart:161-168` (`finishCancelled`), `786-875` (`approveRun`, `rejectRun`, `stopRun`, `cleanRun`, `deleteRun`)
- `lib/src/engine/factory_chat_agent.dart:548-654` (`approve_run`, `reject_run`, `stop_run`, `clean_run`, `delete_run` tool handlers)
- `lib/src/tui/foundry_tui.dart:1303-1318` (`'a'` key handler), `1345-1384` (`'x'` key handler)
- `lib/src/cli/foundry_cli.dart:257-302` (`_cmdApprove`, `_cmdClean`)

## Problem

Run lifecycle invariants (valid outcome transitions, `dryRun` gating, `nodeStatuses` updates, log entries, `RunStore` persistence, active-node failure marking) leak across four modules. `FactoryChatAgent` checks `if (engine != null)` and duplicates the mutation implementation inline. `FoundryTuiModel`'s `'a'` handler mutates `run.outcome`, `run.nodeStatuses[GraphNode.awaitApproval]`, `run.log(...)`, and `engine.runStore.save(run)` directly instead of calling `engine.approveRun`. `FactoryChatAgent` checks `run.outcome != RunOutcome.awaitingApproval`, while `engine.approveRun` and `rejectRun` do not enforce outcome preconditions, and `finishCancelled` duplicates `stopRun`.

## Proposed direction

Make `AgentGraphEngine` the single deep seam for run lifecycle transitions:

- Enforce outcome preconditions inside `approveRun`, `rejectRun`, `stopRun`, `cleanRun`, and `deleteRun`.
- Reuse `stopRun` from `finishCancelled`.
- Delete the duplicated mutation fallback branches in `FactoryChatAgent` and the direct field mutations in `FoundryTuiModel`'s `'a'` handler.

## Wins

- **Locality:** one transition implementation to fix and reason about.
- **Leverage:** CLI, TUI, and chat agent share one seam.
- **Testability:** tests hit one interface instead of duplicating precondition checks.
- **Drift eliminated:** deleting fallback branches removes active behavioral drift.

## Comments

- Implemented: `AgentGraphEngine` now enforces `StateError` outcome preconditions in `approveRun`, `rejectRun`, `stopRun`, `cleanRun`, and `deleteRun`; `finishCancelled` reuses `stopRun`.
- Removed duplicated inline mutation fallback branches from `FactoryChatAgent` and replaced direct field mutations in `FoundryTuiModel`'s `'a'` handler with `engine.approveRun(run)`.
- Added precondition tests in `test/agent_graph_test.dart` and updated `FactoryChatAgent` tests in `test/tui_model_test.dart` to pass a real `AgentGraphEngine`.
