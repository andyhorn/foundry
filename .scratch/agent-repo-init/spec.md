# Spec: Agent Repo Initialization Tools

## Summary

Enable users to create a new directory, launch `foundry tui`, and use **Agent Chat** to initialize a local git repository, create a GitHub remote via `gh`, and scaffold Foundry configuration — with no new manual CLI commands or scripts.

## Agreed Design

1. **Three composable, idempotent Agent Chat tools** (in `FactoryChatAgent`, `lib/src/engine/factory_chat_agent.dart`)
   - All tools skip and report what already exists rather than failing or overwriting (unless `force: true` is passed where applicable).
   - **`init_git_repo`**
     - Optional parameter: `default_branch` (defaults to `'main'`).
     - If `.git` already exists in the working directory, skip initialization and report the current branch.
     - Otherwise run `git init -b <default_branch>`.
   - **`create_github_repo`**
     - Optional parameters:
       - `name` (defaults to the directory basename)
       - `owner` (omitted creates under the authenticated personal account; pass an org/user to override)
       - `private` (defaults to `false` — **public by default**)
       - `description`
       - `remote` (defaults to `'origin'`)
     - **Does not commit or push automatically.**
     - If the specified `<remote>` already exists locally, skip creation and report the existing remote URL.
     - Otherwise create the remote via `gh repo create [owner/]<name> --public|--private --source=. --remote=<remote>` (plus `--description` when provided) and return the created `owner/repo` and URL.
   - **`init_foundry_config`**
     - Optional parameters: `repo` (falls back to active/inferred repo), `force` (defaults to `false`).
     - Keep minimal: reuse `FoundryConfig.defaultYaml(...)` writing `repo` (if known), `default_model`, `base_url`, and placeholder `verify`. Skip if `foundry.yaml` already exists unless `force: true`.
     - Ensure `.foundry/` is present in `.gitignore` (create `.gitignore` if missing, or append `.foundry/` if not already listed).

2. **`GitHubClient.createRepo`** (`lib/src/github/github_client.dart`)
   - Add a `createRepo` method to `GitHubClient`, implemented in `GhCliGitHubClient` (calling `gh repo create`) and `MockGitHubClient` (returning a simulated repo/URL for offline testing).

3. **Agent prompt & `ChatReply` updates**
   - Update `FactoryChatAgent`'s system prompt to document `init_git_repo`, `create_github_repo`, and `init_foundry_config` while keeping general codebase tools (`list_files`, `read_file`) read-only.
   - Extend `ChatReply` so the TUI knows when a GitHub repo was created (`repoCreated` / new `owner/repo`) and when `foundry.yaml` was written (`configMutated`).

4. **TUI live updates & empty-directory startup** (`lib/src/tui/foundry_tui.dart`)
   - On `create_github_repo`: update the TUI's active `repo` to the new `owner/repo` and refresh issues.
   - On `init_foundry_config`: reload `foundry.yaml` into `engine.config` / `chatAgent`.
   - Relax startup error handling when `foundry tui` is launched in a directory with no `.git` or no GitHub remote so Agent Chat is cleanly usable right away.

5. **Out of scope**
   - New manual CLI commands or standalone scripts.
   - Automatic initial commit or push on `create_github_repo`.
   - Scaffolding `AGENTS.md` or custom `verify` commands via `init_foundry_config`.

## Tickets

Published to GitHub Issues in `andyhorn/foundry`:

1. [#1 — Add createRepo to GitHubClient](https://github.com/andyhorn/foundry/issues/1)
2. [#2 — Add repo initialization tools to FactoryChatAgent](https://github.com/andyhorn/foundry/issues/2) (blocked by #1)
3. [#3 — TUI live reload and empty-directory startup](https://github.com/andyhorn/foundry/issues/3) (blocked by #2)
