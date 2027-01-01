# Spec: Verify Preflight Check & Guarded-Paths Agent Guidance

## Summary

Prevent Foundry runs from wasting LLM loops when `foundry.yaml` still has an empty or placeholder `verify:` configuration (such as the default line written by `foundry init`), and teach `FactoryChatAgent` to distinguish guarded config files (which must be fixed externally) from unguarded repo files (which can be tracked as issues).

## Agreed Design

1. **Shared verify config validation**
   - Add a pure helper on `FoundryConfig` (e.g., `validateVerify()` / `verifyPlaceholderCommands`) that checks whether `verify` is:
     - empty, or
     - contains a known `init`/example placeholder `echo` command:
       - `echo "Add your verify commands here"`
       - `echo "Configure verify commands in foundry.yaml"`
   - Reuse the single placeholder constant between `FoundryConfig.initTemplate` (or template generator) and validation so they cannot drift.

2. **Fail-fast run preflight (bypassed in `--mock` mode)**
   - Before starting a real run (creating a worktree or invoking agents), validate `config.verify` and fail fast with an actionable error pointing to `foundry.yaml` and the offending placeholder(s).
   - Skip this check in `--mock` / `dryRun` mode so offline mock runs continue to work.

3. **`foundry doctor` verify check**
   - In `_cmdDoctor` (`lib/src/cli/foundry_cli.dart`), report `✓ verify: N command(s) configured` when valid, or `✗ verify: ...` (setting `allOk = false`) with remediation instructions when empty or using a known placeholder.
   - Skip in `--mock` mode (matching existing `doctor` behavior).

4. **`FactoryChatAgent` guarded-paths guidance**
   - Keep `FactoryChatAgent` read-only for repository files (`list_files`, `read_file`).
   - Pass `engine?.config.guardedPaths ?? const ['foundry.yaml']` into the system prompt constructed in `FactoryChatAgent.send`.
   - Instruct the agent that:
     - It cannot edit repository files directly.
     - Files matching `guarded_paths` (such as `foundry.yaml`) cannot be modified by the Builder either, so updating an issue will not let a factory run fix them — advise fixing them externally.
     - Missing or placeholder verification scripts in *unguarded* repo paths should be tracked as a separate GitHub issue rather than folded into an unrelated issue.

## Tickets

1. [01-verify-config-validation-and-preflight.md](issues/01-verify-config-validation-and-preflight.md)
2. [02-doctor-verify-check.md](issues/02-doctor-verify-check.md)
3. [03-chat-agent-guarded-paths-guidance.md](issues/03-chat-agent-guarded-paths-guidance.md)
