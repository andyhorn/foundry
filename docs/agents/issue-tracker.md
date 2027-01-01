# Issue tracker: GitHub Issues

Issues and specs for this repo are tracked in **GitHub Issues** (`andyhorn/foundry`) using the `gh` CLI.

## Conventions

- Create and manage issues with `gh issue create`, `gh issue view`, `gh issue list`, `gh issue edit`, `gh issue comment`, and `gh issue close`.
- Apply triage state using the labels documented in `docs/agents/triage-labels.md` (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`).
- Record dependencies between issues using a `Blocked by: #<N>` line near the top of the issue body.
- Specs may be referenced in issue bodies or posted as a parent tracking issue.
- Legacy pre-migration markdown tickets may still exist under `.scratch/`; new work should be filed as GitHub Issues.

## When a skill says "publish to the issue tracker"

Create a new GitHub Issue with `gh issue create`, passing the appropriate triage label(s) from `docs/agents/triage-labels.md`.

## When a skill says "fetch the relevant ticket"

Run `gh issue view <number>` (or `gh issue view <number> --comments`) for the referenced issue number.
