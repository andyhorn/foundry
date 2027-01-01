# Spec: Follow Repository `AGENTS.md` Across Foundry Agents

## Summary

Ensure every Foundry agent except `summarizer` loads and follows the target repository's root `AGENTS.md`, can inspect referenced files on demand via sandboxed read-only tools, and enforces `AGENTS.md` compliance during review stages — while preserving Foundry's built-in guardrails as higher precedence.

## Agreed Design

1. **Covered agents**
   - Included: `triage`, `issueReviewer`, `planner`, `planReviewer`, `builder`, `codeReviewer`, `prReviewer`, and `FactoryChatAgent`.
   - Excluded: `summarizer` (140-character TUI caption).

2. **Discovery & sizing**
   - Load the root `AGENTS.md` only (no recursive/nested discovery, no new `foundry.yaml` key).
   - During a factory run, read from the isolated worktree (`wtPath`), falling back to `repoPath` when `dryRun` is true and the mock worktree does not exist on disk.
   - For standalone `triageIssue(...)` and `FactoryChatAgent`, read from `repoPath`.
   - Inline the full `AGENTS.md` verbatim (no truncation cap).
   - When `AGENTS.md` is absent or empty/whitespace-only, silently omit the instructions block (no error or warning log).

3. **Prompt framing & precedence**
   - Append a clearly delimited repository-instructions block containing `AGENTS.md` to each covered agent's system prompt.
   - Explicitly state that **Foundry guardrails always take precedence** over `AGENTS.md` (guarded paths, read-only role restrictions, git policy, and required JSON output formats).
   - Tell agents they may use `read_file` and `list_files` to inspect any files referenced by `AGENTS.md` when needed.

4. **Enforcement in review roles**
   - Update `planReviewer`, `codeReviewer`, and `prReviewer` system prompts so they explicitly check compliance with `AGENTS.md` (and any referenced files they inspect) and reject/flag violations in `findings`.

5. **Read-only tools for pipeline roles**
   - Expose sandboxed `list_files` and `read_file` (reusing `WorkspaceTools` and `GuardedPaths`) to the read-only pipeline roles: `triage`, `issueReviewer`, `planner`, `planReviewer`, `codeReviewer`, and `prReviewer`.
   - Run tool turns without `jsonMode` via `runToolLoop`, then parse JSON from the final assistant reply.
   - Keep `list_files` and `read_file` available even when `AGENTS.md` is absent.
   - Use a fixed default budget of **10 turns** (no new `foundry.yaml` key for now).
   - If a read-only role exhausts the 10-turn limit without producing a final reply, make **one final tool-less `llm.complete(jsonMode: true)` call** instructing it to return its JSON answer based on what it has already read.
   - In `dryRun` / mock mode, skip tool loops so mock runs stay fast and deterministic.

## Tickets

1. [01-agents-md-loader-and-prompt-helper.md](issues/01-agents-md-loader-and-prompt-helper.md)
2. [02-read-only-tools-for-pipeline-roles.md](issues/02-read-only-tools-for-pipeline-roles.md)
3. [03-inject-agents-md-and-reviewer-checks.md](issues/03-inject-agents-md-and-reviewer-checks.md)
4. [04-chat-agent-agents-md-injection.md](issues/04-chat-agent-agents-md-injection.md)
