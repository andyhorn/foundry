# 02: Add read-only `list_files`/`read_file` tool loop for pipeline roles

Status: resolved

## Problem

Read-only pipeline roles (`triage`, `issueReviewer`, `planner`, `planReviewer`, `codeReviewer`, `prReviewer`) currently run as single-shot `llm.complete(jsonMode: true)` calls with no tools. When `AGENTS.md` references additional files (such as `docs/agents/domain.md` or `docs/agents/triage-labels.md`), these roles cannot read them.

## Scope

- Define a shared read-only tool list on `WorkspaceTools` (e.g. `WorkspaceTools.readOnlyTools`) containing `list_files` and `read_file` — respecting existing worktree/repo sandboxing and `GuardedPaths` checks.
- Add a helper in `AgentGraphEngine` (`lib/src/engine/agent_graph.dart`) for running a read-only JSON-returning role:
  - Fixed default turn budget of `10` turns (no new `foundry.yaml` key).
  - In `dryRun` or when `llm.isMock`, perform a single `llm.complete(jsonMode: true)` call (skip the tool loop).
  - Otherwise, run `runToolLoop(...)` with `WorkspaceTools.readOnlyTools` (without `jsonMode` during tool turns), executing calls via `WorkspaceTools` rooted at `wtPath` (or `repoPath` for standalone `triageIssue(...)`).
  - Pass `cancelToken?.onCancel` / `isCancelled` through when invoked inside a factory run.
  - Keep `list_files`/`read_file` available even when `AGENTS.md` is absent.
  - If `runToolLoop` hits the 10-turn limit, make **one final tool-less `llm.complete(jsonMode: true)` call** asking the model to return its JSON answer based on what it has already read.
  - Parse the returned JSON object with `LlmClient.parseJsonObject(...)`.
- Wire `triageIssue`, `_reviewIssue`, `_createPlan`, `_reviewPlan`, `_reviewCode`, and `_reviewPrs` to use this helper.
- Add unit tests covering:
  - Read-only role invokes `read_file` / `list_files` via tool loop and parses JSON from the final reply.
  - Hitting the 10-turn limit triggers exactly one final tool-less `jsonMode: true` call.
  - `dryRun` / mock mode skips the tool loop.
  - `list_files` / `read_file` remain sandboxed against guarded paths and path traversal.

## Acceptance Criteria

- `triage`, `issueReviewer`, `planner`, `planReviewer`, `codeReviewer`, and `prReviewer` can call `list_files` and `read_file` inside the target repo/worktree.
- Read-only roles cannot invoke write or command tools.
- Turn limit of 10 falls back to a single final tool-less `jsonMode: true` completion.
- `dryRun` / mock runs continue to skip tool loops.
- All new and existing tests pass.

## Comments
