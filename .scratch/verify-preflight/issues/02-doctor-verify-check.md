# 02: Check verify commands in `foundry doctor`

Status: resolved
Blocked by: 01

## Problem

`foundry doctor` checks `gh` auth, LM Studio `/models`, JSON mode, and tool calling, but does not flag an empty or placeholder `verify:` section in `foundry.yaml`.

## Scope

- In `_cmdDoctor` (`lib/src/cli/foundry_cli.dart`):
  - Reuse the verify validation helper from ticket `01`.
  - When `!mockMode && !llm.isMock`, print:
    - `✓ verify: <N> command(s) configured` when valid.
    - `✗ verify: <message>` and set `allOk = false` when empty or placeholder.
- Add/update CLI tests covering `doctor` output and exit code for placeholder vs. real verify config.

## Acceptance Criteria

- `foundry doctor` passes the verify check when valid commands are configured.
- `foundry doctor` reports a clear failure and exits non-zero when `verify` is empty or contains a known placeholder.
- `--mock` mode continues to skip the check cleanly.

## Comments
