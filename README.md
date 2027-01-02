# Foundry

A mini software factory CLI & TUI written in Dart, powered by local models via **LM Studio** and GitHub via `gh`.

## Flow

```
Issue Selected
  ├─ Triage (decision, labels, questions)
  └─ Factory Run (isolated git worktree & branch)
       ├─ 1. Issue Review & Scope
       ├─ 2. Plan  ⇄  Plan Review (up to max_plan_loops)
       ├─ 3. Build → Verify → Code Review (up to max_build_loops)
       ├─ 4. Open PR (single or stacked per plan slice)
       ├─ 5. PR Review
       └─ 6. Awaiting Human Approval
```

## Quick Start

```bash
dart pub get

# Try everything offline with mock GitHub & mock LLM adapters
dart run bin/foundry.dart --mock issues
dart run bin/foundry.dart --mock triage 101
dart run bin/foundry.dart --mock run 101
dart run bin/foundry.dart --mock tui
```

## Real Usage (LM Studio + `gh`)

1. Start LM Studio's local server (default: `http://localhost:1234/v1`).
2. Ensure `gh auth status` is authenticated.
3. Copy `foundry.yaml.example` to `foundry.yaml` in your target repo and customize `verify` commands and model names.
4. Run Foundry:

```bash
dart run bin/foundry.dart -C /path/to/repo issues
dart run bin/foundry.dart -C /path/to/repo triage 42 --comment --label
dart run bin/foundry.dart -C /path/to/repo run 42
dart run bin/foundry.dart -C /path/to/repo tui
```

## CLI Commands

| Command | Description |
| --- | --- |
| `tui` | Launch the full-screen `dart_tui` dashboard (default) |
| `issues` | List open GitHub issues |
| `triage <issue#>` | Triage an issue (`--comment`, `--label`) |
| `run <issue#>` | Run the full agent graph in an isolated git worktree |
| `status [run-id]` | Show recorded runs or details for one run |
| `approve <run-id>` | Approve (`--merge`, `--merge-method`, `--delete-branch`, `--cleanup`) or `--reject` a run |
| `clean <run-id>` | Remove a run's isolated git worktree (`--delete-branch`) |
| `models` | List models available from LM Studio (showing mapped roles) |
| `doctor` | Check `gh` auth, LM Studio `/models`, JSON output & tool calling |
| `init` | Scaffold `foundry.yaml` in the target repo (`--base-url`, `--model`, `--force`) |

## TUI Keybindings

**Issues & Runs (Left 2/3 Pane):**
- `↑`/`↓` or `j`/`k`: Select issue (or closed/unlisted run)
- `n`: Create new issue
- `e`: Edit selected issue
- `d`: Close selected issue (or clean worktree in Other Runs)
- `D` (`Shift+D`): Delete selected issue or run (with `y/N` confirmation)
- `t`: Triage selected issue
- `r`: Pull issue into factory (or resume/retry an active non-terminal run)
- `Enter`: Open run details for the selected run (status, counters, stepper, logs); no-op when no run is selected
- `Esc`: Close the run detail view and return to the list
- `[` / `]` or `PgUp`/`PgDn`: Scroll logs in the run detail view (only while it is open)
- `f`: Restart the active run for the selected issue
- `x`: Dequeue a queued run, stop the active run, or request changes when awaiting approval
- `a` / `m`: Approve / Approve & Merge (when awaiting approval)
- `w`: Toggle closed/unlisted runs list
- `K` (`Shift+K`): Move selected queued run up in the queue
- `P` (`Shift+P`): Bulk-prune stale runs (approved, superseded, closed-issue) & clean worktrees/branches (with `y/N` confirmation)
- `Ctrl+Shift+↑` / `Ctrl+Shift+↓`: Resize Issues & Details panes

**Agent Chat (Right 1/3 Pane):**
- `c`: Toggle the **Agent Chat** pane (hides it when visible; shows and focuses it when hidden; preserves history & in-flight replies)
- `i`: Focus **Issues** pane (when not typing)
- `Tab`: Toggle focus between **Issues** and **Agent Chat** (when chat is visible)
- `Alt+[` / `Alt+]`: Move focus left / right (when chat is visible)
- `↑`/`↓` or `PgUp`/`PgDn`: Scroll chat history
- `Enter`: Send message (`/clear` resets history)
- `Esc`: Cancel generation, unfocus, and close the **Agent Chat** pane

**General:**
- `R` (`Shift+R`): Refresh issues, runs & PR states
- `Opt/Alt+Shift+←` / `Opt/Alt+Shift+→`: Resize left/right panes (when chat is visible)
- `s`: Open Settings (provider, model, URL, timeout)
- `?`: Toggle full keybindings help pane
- `q` / `Ctrl+C`: Quit (asks for confirmation)
