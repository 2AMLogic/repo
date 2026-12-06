# Work Plan

Prioritized roadmap generated from current GitHub label state, maintained automatically by the Guide triage agent. Regenerated whenever label state changes; do not hand-edit the generated region below.

<!-- guide:plan-body:start -->
_Generated: 2026-12-06T11:02:28Z (snapshot; compare against live labels)_
## Operator Attention: Merge-Risk-Hold Pileup

Judge-approved PRs under a hold (`loom:blocked` or `loom:operator`) — a human merge decision, or the prerequisite shown, is missing.

- **#905**: fix(install): write hook commands quoted and heal bare ones *(held: installer hook commands, merge conflict)*
- **#918**: fix: keep quoted heredoc bodies inert in the primary-checkout rule *(held: primary-checkout heredoc handling, merge conflict)*
- **#970**: fix(guard): segment the command after an opener left unclosed at end of input *(held: Champion merge-risk hold)*

## Very Important

`loom:very-important` (one counts per workspace); every stage takes these first.

_None._

## Important

`loom:important`; taken before unlabelled work.

- **#769**: CHANGELOG has no version headings since 0.16.2; tagged bumps never cut one

## Ready

Human-approved issues (`loom:issue`) ready for implementation — excluding held (`loom:blocked`/`loom:operator`/`loom:frozen`), `loom:building`, and issues with an open linked PR (native admission `OPEN_PR`; listed under Issues with Open PRs).

- **#956**: Preserve nested write targets during literal-text redaction
- **#974**: Check interpreter-fed heredocs nested inside command substitutions
- **#981**: Preserve quoting boundaries in expanded heredoc data

## Issues with Open PRs (Not Dispatchable)

`loom:issue` issues an open linked PR already holds — native admission would refuse them (`OPEN_PR`); listed with the PR and its stage, not counted above.

- **#769**: CHANGELOG has no version headings since 0.16.2; tagged bumps never cut one — open PR #770 (approved)

## In Progress

Issues currently being built (`loom:building`).

- **#816**: INSTALLER-CONTRACT: re-observe loom's install-dependent cells (C3, C5-C7, C9, C10) on a host where a full loom install is allowed
- **#880**: Linked install mode: reference implementation (install.sh --host / --link)
- **#906**: Two guard test suites fail on a clean checkout of main when run locally on macOS
- **#913**: Keep quoted heredoc text inert in the primary-checkout guard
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
- **#949**: Keep heredoc text inert following a shell assignment
- **#953**: Recognize file operations in shell control structures
- **#955**: Refresh the vendored guard after the shell-group fix
- **#959**: Recognize case arms when parsing command substitutions
- **#963**: Confine Git operations that modify the primary checkout
- **#966**: Preserve shell quoting boundaries in ANSI-C strings
- **#968**: Account for shell comments when inspecting interpreter-fed heredocs
- **#971**: install: preserve literal dollar signs when migrating absolute SessionStart hook paths
- **#976**: Check command text passed as an interpreter argument

## PRs Awaiting Review

PRs waiting on Judge (`loom:review-requested`).

- **#888**: fix(guard): judge each rm operand in the directory the rm runs in *(blocked by 2AMLogic/loom#16539)*
- **#891**: fix(guard): port Loom write-confinement, SQL exec-gate, mkdir and cargo-clean fixes
- **#924**: fix(guard): admit stdin comment writers and apostrophe --body
- **#937**: fix(guard): split a stdin operator glued to a write operand off that operand
- **#950**: fix(guard): see a > or >> glued to a write operand as an operator
- **#954**: fix(guard): mask comparison '>' inside [[ ]], (( )) and $(( ))
- **#961**: fix(guard): see a write idiom inside a ( ) subshell or { } brace group
- **#962**: fix(guard): keep case arms inside command substitutions
- **#969**: fix(guard): name a write idiom by the word the segment runs
- **#975**: fix(guard): trim heredoc opener segments at both ends
- **#979**: fix(guard): blank shell comments before the write-confinement scan
- **#984**: docs: re-observe loom's installer-contract cells at a819d3f

## Approved (Awaiting Merge)

PRs that passed review (`loom:pr`); unmarked PRs are queued for Champion auto-merge, PRs marked `*(held …)*` are not (the hold decides).

- **#770**: fix: cut CHANGELOG version headings on bump and gate on a matching heading — closes #769
- **#905**: fix(install): write hook commands quoted and heal bare ones *(held: installer hook commands, merge conflict)*
- **#910**: test: isolate guard suites from HOME, git config and worktree state — closes #906
- **#918**: fix: keep quoted heredoc bodies inert in the primary-checkout rule — closes #913 *(held: primary-checkout heredoc handling, merge conflict)*
- **#929**: fix(installer): clear CDPATH before resolving relative paths — closes #926
- **#970**: fix(guard): segment the command after an opener left unclosed at end of input — closes #942 *(held: Champion merge-risk hold)*

## Proposed

Issues carrying `loom:curated`.

- **#478**: Live-verify org-policy's absent/inaccessible heuristic against a real organization *(curated)* *(held)*
- **#638**: Repo Skills: make Dependabot (with cooldown) the default provider again; Renovate becomes opt-in (2am#4351) *(curated)* *(held)*
- **#769**: CHANGELOG has no version headings since 0.16.2; tagged bumps never cut one *(curated)*
- **#816**: INSTALLER-CONTRACT: re-observe loom's install-dependent cells (C3, C5-C7, C9, C10) on a host where a full loom install is allowed *(curated)*
- **#880**: Linked install mode: reference implementation (install.sh --host / --link) *(curated)*
- **#906**: Two guard test suites fail on a clean checkout of main when run locally on macOS *(curated)*
- **#913**: Keep quoted heredoc text inert in the primary-checkout guard *(curated)*
- **#915**: guard: run the controlled unattended-ask probe on Claude Code 2.1.336+ (headless sentinel hook) *(curated)* *(held)*
- **#916**: Recognize quoted Git commands in the primary-checkout guard *(curated)*
- **#917**: Correct a false write denial for a heredoc passed to tee *(curated)* *(held after PR #931 merged, pending operator verification)*
- **#921**: Allow supported PR and issue comment writers in the primary-checkout guard *(curated)*
- **#926**: Make install.sh, uninstall.sh, resync-installed.sh and version.sh immune to an exported CDPATH *(curated)*
- **#930**: Track read-write redirection targets in worktree confinement *(curated)*
- **#932**: Preserve write targets adjacent to input redirections *(curated)*
- **#933**: Track named file-descriptor redirections in worktree confinement *(curated)* *(held)*
- **#935**: Recognize write operands adjacent to output redirections *(curated)*
- **#936**: Resolve explicit target directories for file operations *(curated)*
- **#938**: Handle additional file-operation option spellings when resolving destinations *(curated)*
- **#940**: Handle clobber-override redirection in worktree confinement *(curated)*
- **#941**: Recognize file operations inside shell groups *(curated)*
- **#942**: Preserve shell command boundaries after quoted literal text *(curated)*
- **#945**: Recognize wrapped file operations in worktree confinement *(curated)*
- **#946**: Extend write-destination coverage to additional file, archive, and Git commands *(curated)*
- **#947**: Refresh the vendored guard after the output-redirection fix *(curated)*
- **#948**: Distinguish comparison operators from file redirections *(curated)*
- **#949**: Keep heredoc text inert following a shell assignment *(curated)*
- **#952**: Resolve commands invoked through sudo options *(curated)* *(held)*
- **#953**: Recognize file operations in shell control structures *(curated)*
- **#955**: Refresh the vendored guard after the shell-group fix *(curated)*
- **#956**: Preserve nested write targets during literal-text redaction *(curated)*
- **#959**: Recognize case arms when parsing command substitutions *(curated)*
- **#963**: Confine Git operations that modify the primary checkout *(curated)*
- **#966**: Preserve shell quoting boundaries in ANSI-C strings *(curated)*
- **#967**: Track shell quoting boundaries within command substitutions *(curated)*
- **#968**: Account for shell comments when inspecting interpreter-fed heredocs *(curated)*
- **#971**: install: preserve literal dollar signs when migrating absolute SessionStart hook paths *(curated)*
- **#974**: Check interpreter-fed heredocs nested inside command substitutions *(curated)*
- **#976**: Check command text passed as an interpreter argument *(curated)*
- **#977**: Profile and bound guard parse time for repeated unclosed substitutions *(curated)*
- **#978**: Correct macOS guard expectations for checkout-preserving fetches *(curated)*
- **#981**: Preserve quoting boundaries in expanded heredoc data *(curated)*
- **#985**: Recognize Git operations inside shell compound commands *(curated)*

## Proposed (Architect / Hermit)

_None._

## Epics

_None._

## Backlog Balance

| Bucket | Count |
|------|-------|
| Operator merge-risk holds | 3 |
| Very important | 0 |
| Important | 1 |
| Ready (`loom:issue`, net of holds/building/open-linked-PRs) | 3 |
| In Progress (`loom:building`) | 25 |
| Held, no other bucket | 7 |
| PRs awaiting review | 12 |
| Approved PRs awaiting merge | 6 |
| Curated | 42 |
| Architect / Hermit proposals | 0 |
| Active epics | 0 |
<!-- guide:plan-body:end -->
