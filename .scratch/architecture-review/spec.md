# Architecture Review (2026-12-31)

Summary of deepening opportunities surfaced during the `/improve-codebase-architecture` review of `foundry`.

Source report: `/var/folders/l8/0gmbj3_j0493_gpz47r_xszm0000gn/T/architecture-review-20261231-203646.html`

## Tickets

| # | Ticket | Strength | Dependency category | Status |
| --- | --- | --- | --- | --- |
| 01 | [Consolidate run lifecycle transitions into AgentGraphEngine](issues/01-consolidate-run-lifecycle-transitions.md) | Strong (Top recommendation) | `in-process` | `resolved` |
| 02 | [Deepen LlmClient and share the tool-calling loop](issues/02-deepen-llm-client-and-tool-loop.md) | Strong | `ports & adapters` | `resolved` |
| 03 | [Decompose FoundryTuiModel into deep in-process modules](issues/03-decompose-foundry-tui-model.md) | Strong | `in-process` | `resolved` |
| 04 | [Deduplicate write guards and test WorkspaceTools through execute](issues/04-test-workspace-tools-execute.md) | Worth exploring | `local-substitutable` | `resolved` |
| 05 | [Co-locate foundry.yaml schema and test untested I/O modules](issues/05-colocate-config-schema-and-test-io.md) | Worth exploring | `local-substitutable` | `resolved` |
| 06 | [Collapse 16 dryRun branches and repeated JSON steps](issues/06-collapse-dryrun-and-json-steps.md) | Speculative | `local-substitutable` | `wontfix` |

## Vocabulary

Tickets use the `codebase-design` vocabulary: **module**, **interface**, **implementation**, **depth**, **deep**, **shallow**, **seam**, **adapter**, **leverage**, **locality**.
