# 03: Inject `AGENTS.md` into pipeline roles and add reviewer compliance checks

Status: resolved
Blocked by: 01, 02

## Problem

Pipeline roles do not receive the target repository's `AGENTS.md`, and reviewer roles (`planReviewer`, `codeReviewer`, `prReviewer`) do not check whether plans or diffs comply with `AGENTS.md`.

## Scope

- In `lib/src/engine/agent_role.dart`:
  - Leave `summarizer` unchanged (excluded from `AGENTS.md` injection).
  - Update system prompts for `planReviewer`, `codeReviewer`, and `prReviewer` to instruct them to check compliance with `AGENTS.md` (and any referenced files they inspect) and reject/flag violations in `findings`.
- In `lib/src/engine/agent_graph.dart`:
  - Load root `AGENTS.md` using the helper from Ticket 01:
    - From `wtPath` during a factory run (falling back to `repoPath` when `dryRun` is true and the mock worktree does not exist).
    - From `repoPath` for standalone `triageIssue(...)`.
  - Append the formatted `AGENTS.md` block to the system prompt of:
    - `triage`
    - `issueReviewer`
    - `planner`
    - `planReviewer`
    - `builder`
    - `codeReviewer`
    - `prReviewer`
  - Never inject `AGENTS.md` into `summarizer`.
- Add unit tests verifying:
  - All 7 pipeline roles receive `AGENTS.md` content when present.
  - `summarizer` does **not** receive `AGENTS.md`.
  - Factory run reads `AGENTS.md` from `wtPath` (preferring worktree version over `repoPath` if they differ).
  - Reviewer role prompts (`planReviewer`, `codeReviewer`, `prReviewer`) explicitly mention checking `AGENTS.md` compliance.
  - Missing `AGENTS.md` omits the block cleanly.

## Acceptance Criteria

- `triage`, `issueReviewer`, `planner`, `planReviewer`, `builder`, `codeReviewer`, and `prReviewer` all receive root `AGENTS.md` verbatim with Foundry-precedence framing.
- `summarizer` is excluded.
- `planReviewer`, `codeReviewer`, and `prReviewer` explicitly check `AGENTS.md` compliance and report violations in `findings`.
- Factory runs load `AGENTS.md` from the worktree (`wtPath`), falling back to `repoPath` in `dryRun`.

## Comments
