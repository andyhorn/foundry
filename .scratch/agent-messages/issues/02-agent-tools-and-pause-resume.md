# 02: `notify_human` / `ask_human` Tools & Pause/Resume

Status: ready-for-agent
Blocked by: 01

## Scope

- Define `notify_human` (`message`, optional `severity`) and `ask_human` (`message`, optional `options: List<String>`) tools.
- Expose both tools to `issueReviewer`, `planner`, `planReviewer`, `builder`, `codeReviewer`, and `prReviewer` (excluding `triage` and `summarizer`).
- Enforce `max_asks_per_run` and `max_notifies_per_run` soft caps, returning an explanatory tool message when exceeded.
- When `notify_human` is called: append to `ChatStore`, emit a `RunEvent`, continue execution.
- When `ask_human` is called: append to `ChatStore`, persist `RunOutcome.awaitingInput` with pending question metadata, emit a `RunEvent`, and exit the node cleanly so `RunScheduler` frees the concurrency slot.
- Support resuming an `awaitingInput` run once answered by injecting the human reply into the paused node's context/tool output.

## Acceptance Criteria

- `notify_human` does not interrupt the run and records the message in `ChatStore`.
- `ask_human` pauses the run with `RunOutcome.awaitingInput`, frees the scheduler slot, and resumes cleanly when a reply is recorded.
- Rate limits block excess calls with a tool result message instead of throwing.
- Unit/integration tests cover both tools, rate limits, slot release, and checkpoint resume across a fresh engine instance.
