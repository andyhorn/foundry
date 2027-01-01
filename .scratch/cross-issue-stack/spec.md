# Spec: Cross-Issue Stack Feature

## Summary

Allow Foundry to build, update, and merge multiple dependent GitHub issues as a linear PR stack (`main ← #1 ← #2 ← #3`), with explicit CLI/TUI triggers and automatic `Blocked by: #N` chaining.

## Agreed Design

1. **Entry Points** (all feed the same linear stack model)
   - **CLI**: `foundry stack <issue#> <issue#> ...` (explicit ordered list).
   - **TUI**: toggle issues into an ordered selection with `Space`, then press `S` (`Shift+S`) to enqueue them as a stack in selection order.
   - **Auto-detect `Blocked by: #N`**: when pulling an open issue that declares `Blocked by: #N`:
     - If `#N` is open with an existing run, chain onto it.
     - If `#N` is open with no run yet, enqueue `#N` first (showing the resolved stack order).
     - **Linear stacks only in v1**: fail fast with a clear error on multiple blockers (`Blocked by: #1, #2`) or cycles.

2. **Data Model & Scheduler**
   - Persist optional stack fields on `FactoryRun`: `stackId`, `parentRunId`, `parentIssueNumber`.
   - Force **1 PR per issue** when `run.stackId != null` (keep `pr_mode: stacked` for standalone single-issue runs).
   - Hold downstream runs in `queued`/blocked state until the parent finishes opening its PR (`awaitingApproval` or later).
   - Branch each child run from its parent's head branch and open its PR targeting that branch.
   - If a parent fails or pauses for human input, keep downstream runs blocked until the parent is resumed/retried (or manually cancelled).

3. **Updating, Rebase & Merge Semantics**
   - **Parent updated after child branched**: automatically rebase downstream branch(es) onto the updated parent branch, push with `--force-with-lease`, and re-run `verify` (stopping cleanly with instructions on conflict).
   - **Individual bottom-up merge**: when merging a parent PR, retarget the next child PR's base branch to `main` via `gh pr edit <n> --base main` and run `git rebase --onto` onto `main` (stopping cleanly with instructions on conflict).
   - **Bulk "merge stack"**: once the stack's PRs are approved/ready, merge them bottom-up using the same retarget + rebase step between each merge.

4. **GitHub Client Additions**
   - Add `updatePullRequestBase(int number, {required String baseBranch, String? repo})` to `GitHubClient`, `GhCliGitHubClient`, and `MockGitHubClient`.

5. **Out of Scope for v1**
   - Arbitrary DAGs / multiple blockers per issue.
   - Mixing intra-issue slice stacking (`pr_mode: stacked`) inside a cross-issue stack.

## Tickets

Published to GitHub Issues in `andyhorn/foundry`:

1. [#4 — Stack: add stack metadata to FactoryRun and Blocked by parser](https://github.com/andyhorn/foundry/issues/4)
2. [#5 — Stack: chained base branches and parent gating in RunScheduler and AgentGraphEngine](https://github.com/andyhorn/foundry/issues/5) (blocked by #4)
3. [#6 — Stack: updatePullRequestBase, bottom-up retarget/rebase merge, and auto-cascade rebase](https://github.com/andyhorn/foundry/issues/6) (blocked by #5)
4. [#7 — Stack: add foundry stack CLI command and approve --merge-stack](https://github.com/andyhorn/foundry/issues/7) (blocked by #6)
5. [#8 — Stack: TUI stack selection (Space + S), Blocked by auto-chaining, and merge stack action](https://github.com/andyhorn/foundry/issues/8) (blocked by #7)
