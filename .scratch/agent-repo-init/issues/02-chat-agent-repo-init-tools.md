# 02: Add repo initialization tools to `FactoryChatAgent`

Status: ready-for-agent
Blocked by: 01

## Problem

When launching `foundry tui` in a new directory, Agent Chat cannot initialize a local git repository, create a GitHub remote, or scaffold Foundry configuration.

## Scope

- In `lib/src/engine/factory_chat_agent.dart`:
  - Add three tool definitions and handlers to `FactoryChatAgent`:
    1. **`init_git_repo`**
       - Params: `default_branch` (optional string, defaults to `'main'`).
       - If `.git` already exists in the repo path, skip and report the current branch (via `git branch --show-current`).
       - Otherwise run `git init -b <default_branch>` in the repo path.
    2. **`create_github_repo`**
       - Params: `name` (optional, defaults to `p.basename(repoPath)`), `owner` (optional), `private` (optional bool, default `false`), `description` (optional), `remote` (optional, default `'origin'`).
       - Check if `<remote>` already exists (e.g., `git remote get-url <remote>`); if so, skip creation and report the existing URL.
       - Otherwise call `github.createRepo(...)` (no commit, no push).
       - Surface the created `owner/repo` on `ChatReply` (e.g., `createdRepo`).
    3. **`init_foundry_config`**
       - Params: `repo` (optional; falls back to active/target repo), `force` (optional bool, default `false`).
       - Write `foundry.yaml` using `FoundryConfig.defaultYaml(...)` with `repo` (if known), current `default_model` and `base_url`, and placeholder `verify`. Skip if `foundry.yaml` already exists unless `force: true`.
       - Ensure `.foundry/` is in `.gitignore`: create `.gitignore` containing `.foundry/\n` if missing, or append `.foundry/` if no existing line matches it.
       - Surface config mutation on `ChatReply` (e.g., `configMutated`).
  - Update the system prompt constructed in `FactoryChatAgent.send` to mention the three setup tools while preserving the rule that general codebase tools (`list_files`, `read_file`) remain read-only.
- Add unit tests covering:
  - `init_git_repo` on an empty temp dir and idempotent re-run on an existing git repo.
  - `create_github_repo` defaults (public, dir basename, `origin`), existing-remote skip, and `ChatReply.createdRepo`.
  - `init_foundry_config` creating `foundry.yaml` + `.gitignore`, skipping existing `foundry.yaml` without `force`, overwriting with `force: true`, not duplicating `.foundry/` in `.gitignore`, and setting `ChatReply.configMutated`.

## Acceptance Criteria

- All three tools are registered in `FactoryChatAgent.tools` and work in live and mock paths as appropriate.
- Repeated calls are safe and non-destructive by default.
- `create_github_repo` never creates commits or pushes automatically.
- `init_foundry_config` reuses `FoundryConfig.defaultYaml(...)` and keeps `.foundry/` ignored.
- Unit tests pass.

## Comments
