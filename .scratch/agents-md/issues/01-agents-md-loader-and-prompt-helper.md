# 01: Add root `AGENTS.md` loader and system-prompt helper

Status: resolved

## Problem

Foundry currently has no shared helper for reading a target repository's root `AGENTS.md` or appending it to an agent's system prompt with consistent precedence framing.

## Scope

- Add a small focused helper (e.g. `lib/src/engine/repo_instructions.dart`) that:
  - Reads `<rootPath>/AGENTS.md` synchronously or asynchronously if it exists.
  - Returns `null` when the file is missing, unreadable, or empty/whitespace-only (no throw, no warning).
  - Returns the full file contents verbatim (no truncation cap).
  - Formats a system prompt extension via a helper (e.g. `appendRepoInstructions(String basePrompt, String? agentsMd)`) that:
    - Returns `basePrompt` unchanged when `agentsMd` is `null` or blank.
    - Otherwise appends a clearly delimited `AGENTS.md` block stating:
      - Foundry guardrails always take precedence (guarded paths, read-only role restrictions, git policy, required JSON output formats).
      - The agent may use `read_file` and `list_files` to inspect any files referenced by `AGENTS.md` when needed.
- Add unit tests covering:
  - Missing `AGENTS.md` returns `null` and leaves the prompt unchanged.
  - Empty/whitespace-only `AGENTS.md` returns `null` and leaves the prompt unchanged.
  - Non-empty `AGENTS.md` is included verbatim with precedence and tool guidance framing.

## Acceptance Criteria

- Root `AGENTS.md` is read verbatim from the supplied directory path.
- Missing or empty `AGENTS.md` produces no error, warning, or prompt modification.
- Formatted prompt block explicitly states Foundry guardrails take precedence and points agents to `read_file`/`list_files`.
- Unit tests cover all helper cases.

## Comments
