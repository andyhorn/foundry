# 03: Add guarded-paths guidance to `FactoryChatAgent`

Status: resolved

## Problem

`FactoryChatAgent` is read-only for repository files, and files listed in `guarded_paths` (like `foundry.yaml`) are blocked from edits by the Builder during runs. Without this context in the system prompt, the agent can give misleading advice (such as updating an issue to fix a guarded config file).

## Scope

- In `lib/src/engine/factory_chat_agent.dart`:
  - Keep `FactoryChatAgent` read-only for repo files (do not add write tools).
  - Include the active `guarded_paths` list (`engine?.config.guardedPaths ?? const ['foundry.yaml']`) in the system prompt built in `send(...)`.
  - State clearly:
    - Repo files are read-only to this assistant.
    - Guarded paths cannot be edited by the Builder either — recommend fixing them externally rather than updating an issue.
    - Missing or placeholder verification scripts in unguarded repo paths should be tracked as a separate GitHub issue.
- Add a unit test verifying the system prompt includes configured `guarded_paths` and the read-only/external-fix guidance.

## Acceptance Criteria

- System prompt includes the active `guarded_paths` values.
- Agent remains read-only for repo files.
- Tests verify prompt construction with default and custom `guarded_paths`.

## Comments
