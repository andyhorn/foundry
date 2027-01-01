# 02: Deepen LlmClient and share the tool-calling loop

Status: resolved
Strength: Strong
Category: ports & adapters

## Files

- `lib/src/llm/llm_client.dart:114-139` (`LlmClient`)
- Concrete-adapter checks leaking past the seam:
  - `lib/src/cli/foundry_cli.dart:152`, `374`, `414`
  - `lib/src/engine/factory_chat_agent.dart:283`
  - `lib/src/tui/foundry_tui.dart:459`, `1915`
- Bypassed seam (manual `LmStudioClient` instantiation):
  - `lib/src/cli/foundry_cli.dart:322-331` (`_cmdInit`), `442-450` (`_cmdDoctor`)
  - `lib/src/tui/foundry_tui.dart:1942-1951` (`_loadModelsCmd`)
- Duplicated tool-calling loop:
  - `lib/src/engine/agent_graph.dart:519-560` (`_build`)
  - `lib/src/engine/factory_chat_agent.dart:331-376` (`send`)

## Problem

`LlmClient` is already a real seam with 3 adapters (`LmStudioClient`, `MockLlmClient`, `_ScriptedLlmClient`), but its interface omits `listModels()` and `close()`. Callers inspect concrete adapters (`is LmStudioClient`, `is MockLlmClient`) in 6 places and construct throwaway `LmStudioClient` instances directly. Both `AgentGraphEngine._build` and `FactoryChatAgent.send` re-implement the OpenAI-style tool-calling loop (turn cap, empty `toolCalls` exit, assistant message append, tool execution, tool message append).

## Proposed direction

- Add `listModels()` and `close()` to the `LlmClient` interface and remove concrete adapter checks and throwaway instantiations across CLI, chat agent, and TUI.
- Extract one shared in-process tool-calling loop module used by both `AgentGraphEngine._build` and `FactoryChatAgent.send`.

## Wins

- **Real seam:** 3 adapters justify deepening the `LlmClient` interface.
- **Locality:** one tool-loop implementation for turn limits, cancellation, and error handling.
- **Testability:** CLI `models`/`doctor` and TUI settings can be tested without real HTTP.

## Comments

- Implemented: added `isMock`, `listModels()`, and `close()` defaults to `LlmClient`; updated `LmStudioClient`, `MockLlmClient`, and `_ScriptedLlmClient` to `extends LlmClient`.
- Replaced `is LmStudioClient` / `is MockLlmClient` checks in `FoundryCli`, `FactoryChatAgent`, and `FoundryTuiModel` with the `LlmClient` seam.
- Extracted shared `runToolLoop` into `lib/src/llm/tool_loop.dart` (exported from `lib/foundry.dart`), used by both `AgentGraphEngine._build` and `FactoryChatAgent.send`.
- Added unit tests in `test/tool_loop_test.dart`.
