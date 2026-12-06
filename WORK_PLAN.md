# Work Plan

Prioritized roadmap generated from current GitHub label state, maintained automatically by the Guide triage agent. Regenerated whenever label state changes; do not hand-edit the generated region below.

<!-- guide:plan-body:start -->
_Generated: 2026-12-06T04:23:16Z (snapshot; compare against live labels)_
## Operator Attention: Merge-Risk-Hold Pileup

Judge-approved PRs under a hold (`loom:blocked` or `loom:operator`) — a human merge decision, or the prerequisite shown, is missing.

- **#770**: fix: cut CHANGELOG version headings on bump and gate on a matching heading *(held: operator decision on CI workflow changes, merge conflict)*
- **#905**: fix(install): write hook commands quoted and heal bare ones *(held: installer changes to consumer hook commands, merge conflict)*
- **#918**: fix: keep quoted heredoc bodies inert in the primary-checkout rule *(held: heredoc handling in the primary checkout, merge conflict)*
- **#919**: fix(guard): ask instead of hard-denying IAM and single-resource cloud deletes *(held: confirmation policy for cloud deletions, merge conflict)*
- **#934**: fix(guard): treat <> read-write redirection as a write target *(held: read-write redirection handling, merge conflict)*
- **#937**: fix(guard): split a stdin operator glued to a write operand off that operand *(held: write targets adjacent to input redirection)*

## Very Important

`loom:very-important` (one counts per workspace); every stage takes these first.

_None._

## Important

`loom:important`; taken before unlabelled work.

- **#769**: CHANGELOG has no version headings since 0.16.2; tagged bumps never cut one

## Ready

Human-approved issues (`loom:issue`) ready for implementation — excluding held (`loom:blocked`/`loom:operator`/`loom:frozen`), `loom:building`, and issues with an open linked PR (native admission `OPEN_PR`; listed under Issues with Open PRs).

_None._

## Issues with Open PRs (Not Dispatchable)

`loom:issue` issues an open linked PR already holds — native admission would refuse them (`OPEN_PR`); listed with the PR and its stage, not counted above.

- **#769**: CHANGELOG has no version headings since 0.16.2; tagged bumps never cut one — open PR #770 (held)

## In Progress

Issues currently being built (`loom:building`).

- **#880**: Linked install mode: reference implementation (install.sh --host / --link)
- **#906**: Two guard test suites fail on a clean checkout of main when run locally on macOS
- **#913**: Keep quoted heredoc text inert in the primary-checkout guard
- **#914**: guard: re-file cloud-delete deny->ask retiering (Loom #4216), needs unattended-ask evidence
- **#916**: Recognize quoted Git commands in the primary-checkout guard
- **#921**: Allow supported PR and issue comment writers in the primary-checkout guard
- **#926**: Make install.sh, uninstall.sh, resync-installed.sh and version.sh immune to an exported CDPATH
- **#930**: Track read-write redirection targets in worktree confinement
- **#932**: Preserve write targets adjacent to input redirections
- **#935**: Recognize write operands adjacent to output redirections
- **#936**: Resolve explicit target directories for file operations
- **#941**: Recognize file operations inside shell groups
- **#942**: Preserve shell command boundaries after quoted literal text
- **#945**: Recognize wrapped file operations in worktree confinement
- **#946**: Extend write-destination coverage to additional file, archive, and Git commands
- **#948**: Distinguish comparison operators from file redirections
- **#953**: Recognize file operations in shell control structures
- **#956**: Preserve nested write targets during literal-text redaction

## PRs Awaiting Review

PRs waiting on Judge (`loom:review-requested`).

- **#888**: fix(guard): judge each rm operand in the directory the rm runs in *(blocked by 2AMLogic/loom#16539)*
- **#950**: fix(guard): see a > or >> glued to a write operand as an operator
- **#954**: fix(guard): mask comparison '>' inside [[ ]], (( )) and $(( ))

## Approved (Awaiting Merge)

PRs that passed review (`loom:pr`); unmarked PRs are queued for Champion auto-merge, PRs marked `*(held …)*` are not (the hold decides).

- **#770**: fix: cut CHANGELOG version headings on bump and gate on a matching heading — closes #769 *(held: operator decision on CI workflow changes, merge conflict)*
- **#905**: fix(install): write hook commands quoted and heal bare ones *(held: installer changes to consumer hook commands, merge conflict)*
- **#910**: test: isolate guard suites from HOME, git config and worktree state — closes #906
- **#918**: fix: keep quoted heredoc bodies inert in the primary-checkout rule — closes #913 *(held: heredoc handling in the primary checkout, merge conflict)*
- **#919**: fix(guard): ask instead of hard-denying IAM and single-resource cloud deletes — closes #914 *(held: confirmation policy for cloud deletions, merge conflict)*
- **#923**: fix(guard): deny a quoted git command word in the primary checkout — closes #916
- **#924**: fix(guard): admit stdin comment writers and apostrophe --body — closes #921
- **#929**: fix(installer): clear CDPATH before resolving relative paths — closes #926
- **#934**: fix(guard): treat <> read-write redirection as a write target — closes #930 *(held: read-write redirection handling, merge conflict)*
- **#937**: fix(guard): split a stdin operator glued to a write operand off that operand — closes #932 *(held: write targets adjacent to input redirection)*
- **#939**: fix(guard): read cp/mv -t/--target-directory as the write destination — closes #936

## Proposed

Issues carrying `loom:curated`.

- **#478**: Live-verify org-policy's absent/inaccessible heuristic against a real organization *(curated)* *(held)*
- **#565**: repo:remote: support short-lived or brokered GitHub credentials instead of a long-lived PAT on the VM *(curated)* *(held)*
- **#638**: Repo Skills: make Dependabot (with cooldown) the default provider again; Renovate becomes opt-in (2am#4351) *(curated)* *(held)*
- **#769**: CHANGELOG has no version headings since 0.16.2; tagged bumps never cut one *(curated)*
- **#880**: Linked install mode: reference implementation (install.sh --host / --link) *(curated)*
- **#906**: Two guard test suites fail on a clean checkout of main when run locally on macOS *(curated)*
- **#913**: Keep quoted heredoc text inert in the primary-checkout guard *(curated)*
- **#914**: guard: re-file cloud-delete deny->ask retiering (Loom #4216), needs unattended-ask evidence *(curated)*
- **#915**: guard: run the controlled unattended-ask probe on Claude Code 2.1.336+ (headless sentinel hook) *(curated)* *(held)*
- **#916**: Recognize quoted Git commands in the primary-checkout guard *(curated)*
- **#917**: Correct a false write denial for a heredoc passed to tee *(curated)* *(held after PR #931 merged, pending operator verification)*
- **#921**: Allow supported PR and issue comment writers in the primary-checkout guard *(curated)*
- **#926**: Make install.sh, uninstall.sh, resync-installed.sh and version.sh immune to an exported CDPATH *(curated)*
- **#930**: Track read-write redirection targets in worktree confinement *(curated)*
- **#932**: Preserve write targets adjacent to input redirections *(curated)*
- **#933**: Track named file-descriptor redirections in worktree confinement *(curated)*
- **#935**: Recognize write operands adjacent to output redirections *(curated)*
- **#936**: Resolve explicit target directories for file operations *(curated)*
- **#938**: Handle additional file-operation option spellings when resolving destinations *(curated)*
- **#941**: Recognize file operations inside shell groups *(curated)*
- **#942**: Preserve shell command boundaries after quoted literal text *(curated)*
- **#945**: Recognize wrapped file operations in worktree confinement *(curated)*
- **#946**: Extend write-destination coverage to additional file, archive, and Git commands *(curated)*
- **#947**: Refresh the vendored guard after the output-redirection fix *(curated)*
- **#948**: Distinguish comparison operators from file redirections *(curated)*
- **#949**: Keep heredoc text inert following a shell assignment *(curated)*
- **#952**: Resolve commands invoked through sudo options *(curated)* *(held)*
- **#953**: Recognize file operations in shell control structures *(curated)*
- **#956**: Preserve nested write targets during literal-text redaction *(curated)*
- **#957**: Resolve directory changes within shell groups *(curated)*

## Proposed (Architect / Hermit)

_None._

## Epics

_None._

## Backlog Balance

| Bucket | Count |
|------|-------|
| Operator merge-risk holds | 6 |
| Very important | 0 |
| Important | 1 |
| Ready (`loom:issue`, net of holds/building/open-linked-PRs) | 0 |
| In Progress (`loom:building`) | 18 |
| Held, no other bucket | 7 |
| PRs awaiting review | 3 |
| Approved PRs awaiting merge | 11 |
| Curated | 30 |
| Architect / Hermit proposals | 0 |
| Active epics | 0 |
<!-- guide:plan-body:end -->
