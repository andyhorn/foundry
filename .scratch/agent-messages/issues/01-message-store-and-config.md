# 01: Persisted Per-Issue/Run Chat Store & Notification Config

Status: ready-for-agent

## Scope

- Add config fields to `FoundryConfig` (`lib/src/config/foundry_config.dart`) and `foundry.yaml.example`:
  - `max_asks_per_run` (default e.g. `5`)
  - `max_notifies_per_run` (default e.g. `10`)
  - `notifications` settings (`os_enabled`, `bell_enabled`)
- Add models for persisted agent chat messages and pending human questions (e.g. `AgentChatMessage`, `PendingQuestion`, `MessageKind`).
- Persist per-issue/per-run chat threads atomically under `.foundry/` (e.g. via a `ChatStore` alongside `RunStore`).
- Add `RunOutcome.awaitingInput` and pending-question metadata to `FactoryRun` (`lib/src/models/factory_state.dart`).
- Add a lightweight `Notifier` helper supporting macOS `osascript` notifications and terminal bell (`\a`).

## Acceptance Criteria

- Config loads defaults cleanly when fields are omitted and round-trips through `foundry.yaml`.
- Chat messages persist and reload atomically across restarts, including unread flags and question/answer state.
- `FactoryRun` serializes/deserializes `RunOutcome.awaitingInput` and pending question data without breaking existing snapshots.
- Unit tests cover config parsing, store persistence, unread counting, and `Notifier` gating.
