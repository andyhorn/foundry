# 01: Shared verify config validation and run preflight

Status: resolved

## Problem

`foundry init` writes `echo "Add your verify commands here"` and `foundry.yaml.example` writes `echo "Configure verify commands in foundry.yaml"`. Runs currently proceed past these placeholders and only discover the problem late (for example, during review).

## Scope

- In `lib/src/config/foundry_config.dart`:
  - Define the default init placeholder as a constant used by both YAML scaffolding and validation.
  - Recognize known placeholders (`echo "Add your verify commands here"` and `echo "Configure verify commands in foundry.yaml"`, trimmed).
  - Expose a validation helper returning an error message (or list of issues) when `verify` is empty or contains a known placeholder.
- In `lib/src/engine/agent_graph.dart` (before creating a worktree or invoking agents in `run`):
  - When `!dryRun`, fail fast with a clear error message if `config.verify` fails validation.
  - Keep `--mock` / `dryRun` mode bypassing this check.
- Add unit tests covering:
  - empty `verify` list
  - init placeholder
  - example placeholder
  - real verify command(s)
  - `dryRun: true` bypass in `AgentGraphEngine.run`
  - non-dry-run failing fast before creating a worktree.

## Acceptance Criteria

- Real runs fail immediately before worktree creation when `verify` is empty or uses a known placeholder.
- Mock / `dryRun` runs continue to succeed unchanged.
- `foundry.yaml` init output uses the same constant checked by validation.

## Comments
