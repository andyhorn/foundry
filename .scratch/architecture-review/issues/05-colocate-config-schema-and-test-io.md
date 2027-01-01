# 05: Co-locate foundry.yaml schema and test untested I/O modules

Status: resolved
Strength: Worth exploring
Category: local-substitutable

## Files

- `lib/src/config/foundry_config.dart:175-234` (`FoundryConfig.load`, `LmStudioConfig.fromMap`, `resolveWorktreeRoot`) — 0 tests
- `lib/src/cli/foundry_cli.dart:312-366` (`_cmdInit` duplicates `foundry.yaml` schema keys as raw strings)
- `lib/src/engine/run_store.dart:1-119` (`save`, `load`, `delete`, `listAll`) — 0 direct CRUD tests
- `lib/src/git/worktree_manager.dart:1-111` — 0 tests
- `lib/src/github/github_client.dart:78-308` (`GhCliGitHubClient`) — 0 tests
- `lib/src/cli/foundry_cli.dart:1-560` (`FoundryCli`) — 0 tests

## Problem

Core I/O and configuration modules lack direct tests, and `foundry.yaml` schema knowledge is split between `FoundryConfig.load` (reader) and `FoundryCli._cmdInit` (writer).

## Proposed direction

- Move default YAML generation onto `FoundryConfig` so schema keys live in one place.
- Add focused tests for `FoundryConfig.load` (including empty YAML), `resolveWorktreeRoot`, `RunStore` CRUD, and `WorktreeManager` against a temp `git init` repo.

## Wins

- **Locality:** one home for `foundry.yaml` schema keys.
- **Testability:** real verification of persistence, config parsing, and worktree management.

## Comments

- Implemented: added `FoundryConfig.defaultYaml(...)` in `lib/src/config/foundry_config.dart` (preserving `max_builder_turns`, `max_chat_turns`, and `merge_method: squash` from `_cmdInit`) and updated `FoundryCli._cmdInit` to call it. Added unit tests for `FoundryConfig`, `RunStore` CRUD, and `WorktreeManager` (temp `git init` repo) in `test/config_and_io_test.dart`.
