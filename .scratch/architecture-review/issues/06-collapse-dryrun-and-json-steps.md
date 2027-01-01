# 06: Collapse 16 dryRun branches and repeated JSON steps

Status: wontfix
Strength: Speculative
Category: local-substitutable

## Files

- `lib/src/engine/agent_graph.dart` — 16 `dryRun` branches (`lines 74, 90, 116, 184, 292, 335, 500, 518, 557, 610, 704, 727, 804, 837, 854, 903`) and 6 repeated `complete(jsonMode: true) -> parseJsonObject -> fromJson` steps (`triageIssue`, `_reviewIssue`, `_createPlan`, `_reviewPlan`, `_reviewCode`, `_reviewPrs`)
- Duplicated `_strList` helpers:
  - `lib/src/models/factory_state.dart:389-390`
  - `lib/src/models/issue.dart:114-119` (`_toStringList`)
  - `lib/src/engine/factory_chat_agent.dart:731-732`
  - `lib/src/config/foundry_config.dart:218-223`

## Problem

Sixteen `dryRun` branches split live and test execution inside `AgentGraphEngine`, so `test/agent_graph_test.dart` exercises control flow without exercising the real build, verify, or worktree implementation. Six JSON steps repeat the same complete-then-parse flow, and `_strList` is copied across four files.

## Proposed direction

- Wait to introduce no-op adapters for `WorktreeManager` and `RunStore` until end-to-end graph tests justify a second adapter at those seams.
- Extract a small internal `_completeJson` helper inside `AgentGraphEngine` to collapse the repeated JSON steps.

## Wins

- **Unified execution path:** removes live vs. test divergence when end-to-end tests are added.
- **Seam discipline:** avoid speculative seams until two adapters exist.
- **Leverage:** less repetitive JSON-step boilerplate.

## Comments

- Triaged `wontfix`: introducing no-op adapters for `WorktreeManager` and `RunStore` is a hypothetical seam (only one adapter each today). Revisit only if end-to-end graph tests require replacing `dryRun`. The small `_completeJson` helper can be folded in opportunistically if those review methods are edited later.
