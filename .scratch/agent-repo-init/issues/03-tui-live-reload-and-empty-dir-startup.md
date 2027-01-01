# 03: TUI live reload and empty-directory startup

Status: ready-for-agent
Blocked by: 02

## Problem

When `foundry tui` is launched in a brand-new directory (no `.git` or no GitHub remote), startup currently hits a `gh repo view` error when loading issues. Additionally, after Agent Chat creates a GitHub repo or writes `foundry.yaml`, the TUI needs to pick up those changes without requiring a manual restart.

## Scope

- In `lib/src/tui/foundry_tui.dart`:
  - **Empty-directory startup**: When `_loadIssuesCmd()` fails because the directory is not a git repo or has no GitHub remote configured, treat it gracefully (empty issue list and a calm status hint pointing the user to Agent Chat, rather than a loud error banner) so Chat is cleanly usable immediately.
  - **Live update on `ChatReply`**:
    - When `createdRepo` is set, update the TUI's active `repo` to the new `owner/repo` and trigger `_loadIssuesCmd()`.
    - When `configMutated` is true, reload `FoundryConfig.load(repoPath, configPath: configPath)` and rebuild/update the `engine` / `chatAgent` config state cleanly.
- Add tests covering:
  - Graceful handling of missing git repo / remote during issue load.
  - Updating active `repo` and reloading config when `ChatReply` reports `createdRepo` / `configMutated`.

## Acceptance Criteria

- Launching `foundry tui` in an empty directory opens cleanly with Agent Chat ready to use and no fatal/noisy error banner.
- After the agent runs `create_github_repo`, the TUI tracks the new `owner/repo` and refreshes issues automatically.
- After the agent runs `init_foundry_config`, the TUI reloads `foundry.yaml` without requiring a restart.
- Relevant tests pass.

## Comments
