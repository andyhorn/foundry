# 04: Deduplicate write guards and test WorkspaceTools through execute

Status: resolved
Strength: Worth exploring
Category: local-substitutable

## Files

- `lib/src/tools/workspace_tools.dart:106-218` (`execute`, `_listFiles`, `_readFile`, `_writeFile`, `_editFile`, `_resolveSafe`, `_runCommand`)
- `lib/src/tools/git_policy.dart:1-160`
- `lib/src/tools/guarded_paths.dart:1-44`
- `lib/src/engine/agent_graph.dart:621` (calls static `WorkspaceTools.runShellCommand`)
- `test/workspace_tools_test.dart:1-49`

## Problem

The interface callers actually rely on—`WorkspaceTools.execute`—has zero tests. Path traversal rejection (`_resolveSafe`), `guardedPaths` blocking, `!role.canWrite` denial, `edit_file` target-not-found, output truncation, and `GitPolicy` denial inside `_runCommand` are all untested. `_writeFile` and `_editFile` also duplicate the same role/path/guard preamble.

## Proposed direction

- Extract the duplicated `_writeFile`/`_editFile` preamble into one internal write-guard helper inside `WorkspaceTools`.
- Add tests directly against `WorkspaceTools.execute` using a temp directory (`local-substitutable`).
- Keep `GitPolicy` and `GuardedPaths` as internal seams rather than expanding public surface area.

## Wins

- **Interface is the test surface:** tests match what callers actually invoke.
- **Locality:** one write-guard helper for both file-write operations.
- **Coverage:** sandbox and policy bugs get caught where they live.

## Comments

- Implemented: extracted `_checkWriteTarget` in `WorkspaceTools` (`lib/src/tools/workspace_tools.dart`) shared by `_writeFile` and `_editFile`, and added temp-dir tests exercising `WorkspaceTools.execute` (write/list/read/edit, read-only role denial, guarded path blocking, path traversal rejection, missing edit target, `GitPolicy` denial) in `test/workspace_tools_test.dart`.
