# 01: Add `createRepo` to `GitHubClient`

Status: ready-for-agent

## Problem

`GitHubClient` (`lib/src/github/github_client.dart`) currently supports issues and PRs, but has no method to create a GitHub repository and wire up a git remote via `gh repo create`.

## Scope

- Add a result type (e.g., `CreatedRepo` with `nameWithOwner`, `url`, `remote`, and `alreadyExisted` or equivalent) and a `createRepo` method on `GitHubClient`:
  - `required String name`
  - `String? owner` (optional; defaults to authenticated personal account)
  - `bool isPrivate = false` (**public by default**)
  - `String? description`
  - `String remote = 'origin'`
- Implement `createRepo` in `GhCliGitHubClient`:
  - Target slug is `owner != null && owner.isNotEmpty ? '$owner/$name' : name`.
  - Invoke `gh repo create <slug> --public|--private --source=. --remote=<remote>` (adding `--description <description>` when non-empty).
  - Do **not** pass `--push` or create commits.
  - Return the created `nameWithOwner` and URL (from stdout/view).
- Implement `createRepo` in `MockGitHubClient` so offline tests and `--mock` mode work without shelling out to `gh`.
- Add unit tests verifying:
  - `gh` argument construction for public vs private, with/without `owner`, with/without `description`, custom `remote`.
  - `MockGitHubClient.createRepo` return value and behavior.

## Acceptance Criteria

- `GhCliGitHubClient.createRepo` builds the expected `gh repo create` command with `--public` by default and no `--push`.
- `owner` and `description` are passed only when provided.
- `MockGitHubClient.createRepo` succeeds offline and returns a consistent `owner/repo` and URL.
- Unit tests pass.

## Comments
