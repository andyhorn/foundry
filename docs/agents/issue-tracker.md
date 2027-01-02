# Issue tracker: GitHub Issues

Issues and specs for this repo are tracked in **GitHub Issues** (`andyhorn/foundry`) using the `gh` CLI.

## Conventions

- Create and manage issues with `gh issue create`, `gh issue view`, `gh issue list`, `gh issue edit`, `gh issue comment`, and `gh issue close`.
- Apply triage state using the labels documented in `docs/agents/triage-labels.md` (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`).
- Record dependencies between issues using a `Blocked by: #<N>` line near the top of the issue body.
- Record parent-child hierarchy (Spec → implementation tickets) using **both**:
  1. A **native GitHub sub-issue link** (canonical source of truth), attached to the parent issue via the GitHub UI or GraphQL `addSubIssue` mutation.
  2. A `Parent: #<N>` line near the top of the child issue body (alongside `Blocked by: #<N>`), so hierarchy is visible in `gh issue list`, mocks, and plain-text tools without extra API calls.
- Keep hierarchy and dependencies separate:
  - `Parent: #<N>` means containment (a child ticket belongs to a parent Spec/tracking issue).
  - `Blocked by: #<N>` means execution ordering (a sibling dependency).
  - Never use arbitrary task-list checkboxes (`- [ ] ... #<N>`) in Acceptance Criteria to denote child issues.
- Parent Spec issues use a `Spec:` title prefix and may include a `## Tickets` section listing child issues for human readability.
- When parsing legacy issues, accept `Parent spec: #<N>`, `Parent map: #<N>`, `Spec: #<N>`, `Part of #<N>`, `Sub-issue of #<N>`, and a `## Parent` heading line referencing `#<N>`. Only infer parent→child links from explicit `## Sub-issues`, `## Children`, or `## Tickets` sections.
- Specs may be referenced in issue bodies or posted as a parent tracking issue.
- Legacy pre-migration markdown tickets may still exist under `.scratch/`; new work should be filed as GitHub Issues.

## When a skill says "publish to the issue tracker"

Create a new GitHub Issue with `gh issue create`, passing the appropriate triage label(s) from `docs/agents/triage-labels.md`.

## When a skill says "fetch the relevant ticket"

Run `gh issue view <number>` (or `gh issue view <number> --comments`) for the referenced issue number.
