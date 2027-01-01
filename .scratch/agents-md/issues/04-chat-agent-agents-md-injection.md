# 04: Inject `AGENTS.md` into `FactoryChatAgent`

Status: resolved
Blocked by: 01

## Problem

`FactoryChatAgent` already has read-only `list_files` and `read_file` tools, but it does not load or inject the target repository's `AGENTS.md` into its system prompt.

## Scope

- In `lib/src/engine/factory_chat_agent.dart`:
  - Resolve the root path (`engine?.repoPath ?? runStore.repoPath`).
  - Load root `AGENTS.md` using the helper from Ticket 01 and append the formatted instructions block to the system prompt constructed in `send(...)`.
  - Keep existing repository guardrails (read-only repo access, `guarded_paths` guidance) intact and clearly taking precedence over `AGENTS.md`.
  - Silently omit the block when `AGENTS.md` is absent or empty.
- Add unit tests verifying:
  - `FactoryChatAgent` system prompt includes `AGENTS.md` verbatim when present.
  - Existing guardrails remain present alongside `AGENTS.md`.
  - Missing/empty `AGENTS.md` leaves the system prompt without an `AGENTS.md` block.

## Acceptance Criteria

- `FactoryChatAgent.send(...)` includes root `AGENTS.md` verbatim when present in the repo.
- Precedence rules and existing `guarded_paths` guidance remain intact.
- Missing or empty `AGENTS.md` is silently omitted.
- Unit tests pass.

## Comments
