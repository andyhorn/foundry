# 03: CLI Interactive Prompt & `foundry reply` Command

Status: ready-for-agent
Blocked by: 02

## Scope

- In `foundry run <issue#>` (`lib/src/cli/foundry_cli.dart`):
  - When `ask_human` fires on an interactive TTY, prompt inline on stdin (displaying numbered `options` if provided, allowing choice or free text) and continue the run.
  - When non-interactive (no TTY), persist `awaitingInput`, trigger `Notifier`, print the question and `foundry reply <run-id> "<answer>"` hint, and exit 0.
- Add `foundry reply <run-id> "<answer>"` command to record the answer on the pending question and resume the run.

## Acceptance Criteria

- Interactive CLI run prompts the user and continues with their response.
- Non-interactive CLI run exits cleanly with `awaitingInput` persisted and a clear `foundry reply` instruction.
- `foundry reply <run-id> "<answer>"` records the reply in `ChatStore`, clears pending input, and resumes the run.
- Tests cover non-interactive exit and `foundry reply` handling (including invalid/non-paused run errors).
