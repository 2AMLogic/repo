# Work Plan

Prioritized roadmap generated from current GitHub label state, maintained automatically by the Guide triage agent. Regenerated whenever label state changes; do not hand-edit the generated region below.

<!-- guide:plan-body:start -->
_Generated: 2026-12-03T21:24:28Z (snapshot; compare against live labels)_
## Operator Attention: Merge-Risk-Hold Pileup

Judge-approved PRs under a hold (`loom:blocked` or `loom:operator`) — a human merge decision, or the prerequisite shown, is missing.

- **#770**: fix: cut CHANGELOG version headings on bump and gate on a matching heading *(held: operator decision on CI workflow changes, merge conflict)*

## Very Important

`loom:very-important` (one counts per workspace); every stage takes these first.

_None._

## Important

`loom:important`; taken before unlabelled work.

- **#769**: CHANGELOG has no version headings since 0.16.2; tagged bumps never cut one
- **#890**: retire_installed_files deletes unowned local files and resync --dry-run disagrees with apply

## Ready

Human-approved issues (`loom:issue`) ready for implementation — excluding held (`loom:blocked`/`loom:operator`/`loom:frozen`), `loom:building`, and issues with an open linked PR (native admission `OPEN_PR`; listed under Issues with Open PRs).

_None._

## Issues with Open PRs (Not Dispatchable)

`loom:issue` issues an open linked PR already holds — native admission would refuse them (`OPEN_PR`); listed with the PR and its stage, not counted above.

- **#769**: CHANGELOG has no version headings since 0.16.2; tagged bumps never cut one — open PR #770 (held)

## In Progress

Issues currently being built (`loom:building`).

- **#880**: Linked install mode: reference implementation (install.sh --host / --link)
- **#890**: retire_installed_files deletes unowned local files and resync --dry-run disagrees with apply

## PRs Awaiting Review

PRs waiting on Judge (`loom:review-requested`).

- **#887**: fix(guard): resolve proven managed-worktree paths in force-operation checks
- **#888**: fix(guard): judge each rm operand in the directory the rm runs in *(blocked by 2AMLogic/loom#16539)*
- **#891**: fix(guard): port Loom write-confinement, SQL exec-gate, cloud retiering, mkdir and cargo-clean fixes
- **#892**: fix: verify ownership before retiring files and align resync preview

## Approved (Awaiting Merge)

PRs that passed review (`loom:pr`); unmarked PRs are queued for Champion auto-merge, PRs marked `*(held …)*` are not (the hold decides).

- **#770**: fix: cut CHANGELOG version headings on bump and gate on a matching heading — closes #769 *(held: operator decision on CI workflow changes, merge conflict)*

## Proposed

Issues carrying `loom:curated`.

- **#478**: Live-verify org-policy's absent/inaccessible heuristic against a real organization *(curated)* *(held)*
- **#565**: repo:remote: support short-lived or brokered GitHub credentials instead of a long-lived PAT on the VM *(curated)* *(held)*
- **#638**: Repo Skills: make Dependabot (with cooldown) the default provider again; Renovate becomes opt-in (2am#4351) *(curated)* *(held)*
- **#769**: CHANGELOG has no version headings since 0.16.2; tagged bumps never cut one *(curated)*
- **#880**: Linked install mode: reference implementation (install.sh --host / --link) *(curated)*
- **#890**: retire_installed_files deletes unowned local files and resync --dry-run disagrees with apply *(curated)*

## Proposed (Architect / Hermit)

_None._

## Epics

_None._

## Backlog Balance

| Bucket | Count |
|------|-------|
| Operator merge-risk holds | 1 |
| Very important | 0 |
| Important | 2 |
| Ready (`loom:issue`, net of holds/building/open-linked-PRs) | 0 |
| In Progress (`loom:building`) | 2 |
| Held, no other bucket | 5 |
| PRs awaiting review | 4 |
| Approved PRs awaiting merge | 1 |
| Curated | 6 |
| Architect / Hermit proposals | 0 |
| Active epics | 0 |
<!-- guide:plan-body:end -->
