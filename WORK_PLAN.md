# Work Plan

Prioritized roadmap generated from current GitHub label state, maintained automatically by the Guide triage agent. Regenerated whenever label state changes; do not hand-edit the generated region below.

<!-- guide:plan-body:start -->
_Generated: 2027-01-01T12:45:18Z (snapshot; compare against live labels)_
## Operator Attention: Merge-Risk-Hold Pileup

Judge-approved PRs under a hold (`loom:blocked` or `loom:operator`) — a human merge decision, or the prerequisite shown, is missing.

- **#1636**: fix(install): honor existing Bash guards in dry runs *(held: champion merge-risk hold)*
- **#1637**: fix: clean up shell rc copies after wrapper previews *(held: champion merge-risk hold)*
- **#1647**: fix: preserve settings symlinks and permissions when removing hooks *(held: champion merge-risk hold)*
- **#1648**: refactor: reuse payload destinations when linking a copied skill *(held: champion merge-risk hold)*
- **#1653**: fix: preserve legacy install timestamps during copy resync *(held: champion merge-risk hold)*
- **#1655**: fix(install): leave the mode of a pinned hook or helper alone *(held: champion merge-risk hold)*
- **#1672**: fix(install): skip symlinked Codex command directories *(held: champion merge-risk hold)*
- **#1678**: fix(install): record --global directories on the write, not the preview *(held: champion merge-risk hold)*

## Very Important

`loom:very-important` (one counts per workspace); every stage takes these first.

- **#1657**: Limit Codex reference cleanup to legacy command names so resync and reinstall keep local notes

## Important

`loom:important`; taken before unlabelled work.

- **#1628**: Make the Rust guard the default engine, with the bash guard as fallback *(held)*
- **#1640**: Share the gitignore sweep so resync warns about ignored Codex command skills
- **#1643**: Share pinned guard assertions and reject failed Bash comparisons
- **#1649**: Share one rc-file editor between the Claude and Codex wrappers so --shell-wrapper keeps a symlinked .zshrc *(held)*
- **#1659**: Replace the resync-ignore hit list with one flag per declaration to avoid false dead pin warnings *(held)*
- **#1660**: Reuse install_file for Codex reference guides to avoid writing through symlinks
- **#1662**: Share the installer’s pin reporting so it names skipped Codex command skills
- **#1663**: Share the Markdown block writer so a lone END marker cannot break the next install
- **#1664**: Share the linked metadata reader so copy installs keep --no-guard and resync detects edits
- **#1666**: Share resync’s file comparison so a directory cannot pass as a synced skill *(held)*
- **#1667**: Merge the two Codex command loops to prevent writes into another checkout
- **#1668**: Remove simulated mkdir from --global previews so uninstall preserves user-created directories
- **#1675**: Remove the second skills.json ownership check so --global keeps custom entries on uninstall and channel changes
- **#1676**: Replace newline-delimited paths in uninstall.sh with one Codex directory scan
- **#1677**: Replace four inverted jq checks so a warning cannot hide a guard denial
- **#1682**: Render install metadata once and stop writing through file links
- **#1683**: test flake: test-guard-destructive.sh part 4 exits 5 without a summary on Linux
- **#1684**: Share the Codex renderer so a failed body read cannot replace the router
- **#1685**: Keep generated Codex skills out of directories linked at SKILL.md
- **#1687**: Reuse the handoff hook insertion logic so install.sh adds one guard across repeated Bash groups
- **#1690**: Stop recreating the Codex references directory so upgrades preserve its permissions
- **#1692**: Fold codex_dir_is_ours into the shared marker check to stop deletions through symlinked parents
- **#1693**: Remove recursive cleanup of repo-remote so upgrades preserve local files

## Ready

Human-approved issues (`loom:issue`) ready for implementation — excluding held (`loom:blocked`/`loom:operator`/`loom:frozen`), `loom:building`, and issues with an open linked PR (native admission `OPEN_PR`; listed under Issues with Open PRs).

_None._

## Issues with Open PRs (Not Dispatchable)

`loom:issue` issues an open linked PR already holds — native admission would refuse them (`OPEN_PR`); listed with the PR and its stage, not counted above.

_None._

## In Progress

Issues currently being built (`loom:building`).

- **#952**: Apply Repo Skills guard policies to commands behind leading sudo options
- **#1633**: Remove the extra shell rc copy left behind by wrapper previews
- **#1634**: Remove duplicate guard checks from install.sh so --dry-run reports when Loom keeps the hook
- **#1638**: Share one settings.json hook-removal helper so uninstall.sh stops leaving hooks wired behind a symlink
- **#1639**: Remove the duplicate list of shipped files from the installer’s copy-to-link check
- **#1640**: Share the gitignore sweep so resync warns about ignored Codex command skills
- **#1641**: Consolidate six .gitignore append blocks so installer previews match the rules added
- **#1642**: Batch linked hook additions so --link --dry-run lists the dispatchers it will wire
- **#1643**: Share pinned guard assertions and reject failed Bash comparisons
- **#1644**: Remove the second installed_at lookup so resync preserves legacy install dates
- **#1646**: Move chmod into install_file so reinstall preserves permissions on pinned hooks and scripts
- **#1656**: Remove the duplicate pin check that makes resync count each Codex guide twice
- **#1657**: Limit Codex reference cleanup to legacy command names so resync and reinstall keep local notes
- **#1658**: Stop guard test partitions from overwriting 11 shared helpers
- **#1660**: Reuse install_file for Codex reference guides to avoid writing through symlinks
- **#1662**: Share the installer’s pin reporting so it names skipped Codex command skills
- **#1663**: Share the Markdown block writer so a lone END marker cannot break the next install
- **#1664**: Share the linked metadata reader so copy installs keep --no-guard and resync detects edits
- **#1667**: Merge the two Codex command loops to prevent writes into another checkout
- **#1668**: Remove simulated mkdir from --global previews so uninstall preserves user-created directories
- **#1683**: test flake: test-guard-destructive.sh part 4 exits 5 without a summary on Linux
- **#1685**: Keep generated Codex skills out of directories linked at SKILL.md

## PRs Awaiting Review

PRs waiting on Judge (`loom:review-requested`).

- **#1650**: fix(install): preview only pending root .gitignore rules *(held)*
- **#1661**: test: share pinned guard assertions and reject failed Bash comparisons
- **#1665**: fix(install): --link --dry-run lists the dispatchers the run wires (#1642) *(held)*
- **#1671**: fix: preserve guard opt-outs when linked metadata is reformatted
- **#1680**: Refuse a lone END marker in CLAUDE.md or AGENTS.md instead of appending below it
- **#1681**: fix(install): name each pinned Codex skill the install leaves alone (#1662)
- **#1686**: test(guard): define the 11 shared suite helpers once
- **#1688**: fix: warn about ignored Codex command skills during resync
- **#1689**: fix(install): write Codex reference guides through install_file so copy mode never follows a link (#1660)
- **#1691**: fix(install): keep local notes when reinstall or resync cleans up Codex references
- **#1694**: fix: report a pinned Codex reference guide once, not twice

## Approved (Awaiting Merge)

PRs that passed review (`loom:pr`); unmarked PRs are queued for Champion auto-merge, PRs marked `*(held …)*` are not (the hold decides).

- **#1636**: fix(install): honor existing Bash guards in dry runs — closes #1634 *(held: champion merge-risk hold)*
- **#1637**: fix: clean up shell rc copies after wrapper previews — closes #1633 *(held: champion merge-risk hold)*
- **#1647**: fix: preserve settings symlinks and permissions when removing hooks — closes #1638 *(held: champion merge-risk hold)*
- **#1648**: refactor: reuse payload destinations when linking a copied skill — closes #1639 *(held: champion merge-risk hold)*
- **#1653**: fix: preserve legacy install timestamps during copy resync — closes #1644 *(held: champion merge-risk hold)*
- **#1655**: fix(install): leave the mode of a pinned hook or helper alone — closes #1646 *(held: champion merge-risk hold)*
- **#1672**: fix(install): skip symlinked Codex command directories — closes #1667 *(held: champion merge-risk hold)*
- **#1678**: fix(install): record --global directories on the write, not the preview — closes #1668 *(held: champion merge-risk hold)*

## Proposed

Issues carrying `loom:curated`.

- **#478**: Live-verify org-policy's absent/inaccessible heuristic against a real organization *(curated)* *(held)*
- **#638**: Repo Skills: make Dependabot (with cooldown) the default provider again; Renovate becomes opt-in (2am#4351) *(curated)* *(held)*
- **#913**: guard: quoted-heredoc body stops being inert text when any command follows the terminator (primary-checkout-mutation false deny) *(curated)* *(held)*
- **#915**: guard: run the controlled unattended-ask probe on Claude Code 2.1.336+ (headless sentinel hook) *(curated)* *(held)*
- **#930**: guard: <> read-write redirection into the main checkout is not seen as a write (worktree confinement) *(curated)* *(held)*
- **#933**: guard: {varname}-prefixed redirection ({fd}>f, {fd}>>f, {fd}<>f) is not seen as a write (worktree confinement) *(curated)* *(held)*
- **#940**: guard: >| clobber-override redirection into the main checkout is not seen as a write (worktree confinement) *(curated)* *(held)*
- **#948**: guard: a spaced `>` comparison inside `[[ ]]`, `(( ))` or `$(( ))` is read as a redirection (false worktree-write-confinement deny) *(curated)* *(held)*
- **#949**: guard: `V=/x && cat > FILE <<'EOF'` leaves the heredoc body visible to the write scan (false worktree-write-confinement deny) *(curated)* *(held)*
- **#952**: Apply Repo Skills guard policies to commands behind leading sudo options *(curated)*
- **#957**: Guard: track the working directory after a literal cd in subshells and brace groups *(curated)* *(held)*
- **#967**: guard: an escaped quote inside a single-quoted span INSIDE a live $( ) leaves the substitution open to the walk — echo "$(echo 'a\' ; cp … <primary>/x)" allows the write (worktree confinement) *(curated)* *(held)*
- **#974**: guard: an interpreter-fed heredoc inside a command substitution (V=$(bash <<'EOF') is classified as an inert sink, so a main-checkout write in its body allows *(curated)* *(held)*
- **#976**: guard: an interpreter payload passed as an argument (eval "…", bash -c "…", sh -c "…") is invisible to the write scan, allowing a write into the main checkout (worktree confinement) *(curated)* *(held)*
- **#980**: guard: a shell comment inside a $( ) body hides the write after it — x=$(echo hi # don't) then cp … <primary>/e.sh allows (worktree confinement) *(curated)* *(held)*
- **#981**: guard: an apostrophe on a live line of an unquoted-delimiter data heredoc hides the write after it — cat <<EOF / It's $(date) / cp … <primary>/e.sh allows (worktree confinement) *(curated)* *(held)*
- **#992**: guard: strip_literal_text() pairs a text flag quote with a quote belonging to an earlier-closed string, blanking a live cp from the write scan (worktree confinement) *(curated)* *(held)*
- **#993**: guard: after cd into the primary checkout, a relative target with an unresolved component behind a leading .. is allowed on its known prefix (../$X/e.sh) (worktree confinement) *(curated)* *(held)*
- **#996**: Enforce worktree write confinement for interpreter-fed heredocs after shell grammar prefixes and before closing parentheses *(curated)* *(held)*
- **#1007**: guard: the git index scan finds the end of a $( … ) body without tracking quotes, so `x=$(y='a)' ; git read-tree HEAD)` is allowed *(curated)* *(held)*
- **#1022**: guard: a quote inside a shell comment opens an echo data span in strip_datasink_literals (comment-blind lexer, catastrophic payload allowed) *(curated)* *(held)*
- **#1026**: guard-destructive: the rm-target scanner's exit status is discarded behind `| head -20` (the repo#988 pattern) *(curated)* *(held)*
- **#1028**: guard: an apostrophe inside a nested double-quoted string of a closed "$( )" leaves the rest of the command inside single quotes for mask_ws() — echo "$(echo "it's")" ; cp … <primary>/e.sh allows the write (worktree confinement) *(curated)* *(held)*
- **#1037**: Count the closing subshell parenthesis after an ANSI-C quoted argument in pcm_parens *(curated)* *(held)*
- **#1048**: guard: a separator inside a double-quoted string that carries a substitution becomes a command boundary, so a later relative write false-denies with unknown-cwd — echo "$(date) ; x" ; echo y > out.log *(curated)* *(held)*
- **#1061**: guard: primary-checkout mutation allows `cd <worktree> </missing; git commit` (a failed redirection open skips the cd, the scan still adopts its directory) *(curated)* *(held)*
- **#1079**: guard: awk strip_cd_quoting() still walks quoting flat, so a cd argument holding a nested-quoted substitution is classed relative (false deny once #1028's masking fix lands) *(curated)* *(held)*
- **#1098**: Keep worktree write scanning accurate across shell comments and heredocs *(curated)* *(held)*
- **#1110**: guard: the data-sink redaction still hides a phrase when the shell is behind a brace group, time or a wrapper option, reads a written file on stdin, or reads a heredoc *(curated)* *(held)*
- **#1113**: guard: an interpreter named on a backslash-continued heredoc opener line is not seen, so its live body is masked (cat <<EOF \ / | bash / echo x > <primary>/e.sh allows) (worktree confinement) *(curated)* *(held)*
- **#1115**: Fix heredoc body boundaries after multiline quoted openers in the Bash guard *(curated)* *(held)*
- **#1122**: guard: a quoted <<'EOF' in a non-data-sink argument is read as a heredoc opener, so a later EOF line masks the real writes between (grep -n "<<'EOF'" f; cp … <primary>/evil.sh; EOF allows) (worktree confinement) *(curated)* *(held)*
- **#1129**: guard: a heredoc opener right after `((` has its body masked although bash executes those lines, hiding the write (found reviewing PR #1083) *(curated)* *(held)*
- **#1139**: guard: the write-target tokenizer walks a quoted ${ … } default flat — following arguments merge into one target, a space inside the default cuts the destination, and an echo redirect's tail is masked *(curated)* *(held)*
- **#1164**: guard: a separator inside a braced parameter expansion ends the cp/mv segment, so the destination after it is never judged (worktree confinement) *(curated)* *(held)*
- **#1166**: guard: a second heredoc opened on the same line is never masked, so its inert body false-denies (cat <<'A' ; cat <<'B' denies on second_target) (worktree confinement) *(curated)* *(held)*
- **#1177**: guard: a backslash-escaped separator before the destination operand of a write command cuts the destination off — `touch /tmp/a \; <primary>/f`, `mkdir -p /tmp/d \; <primary>/f`, `tee /tmp/o \; <primary>/f` allow (worktree confinement) *(curated)* *(held)*
- **#1191**: guard: a cp/mv/dd destination holding a substitution with a spaced nested double-quoted string is allowed from a worktree cwd even when its root is the main checkout *(curated)* *(held)*
- **#1212**: guard: the catastrophic anchor misses a verb split by a backslash (\gh repo delete o/r) and a quoted verb one layer deeper behind a wrapper (bash -c '"gh" repo delete o/r') *(curated)* *(held)*
- **#1293**: guard: a second redirection glued onto the first redirect's destination (`echo x >/tmp/z><primary>/evil.sh`) is never judged, so the write into the primary checkout is allowed (worktree confinement) *(curated)* *(held)*
- **#1628**: Make the Rust guard the default engine, with the bash guard as fallback *(curated)* *(held)*
- **#1683**: test flake: test-guard-destructive.sh part 4 exits 5 without a summary on Linux *(curated)*
- **#1685**: Keep generated Codex skills out of directories linked at SKILL.md *(curated)*

## Proposed (Architect / Hermit)

- **#1645**: Remove the second Bash guard run so shadow mode logs each decision once *(hermit)* *(held)*
- **#1649**: Share one rc-file editor between the Claude and Codex wrappers so --shell-wrapper keeps a symlinked .zshrc *(hermit)* *(held)*
- **#1673**: Share assert_ask_reason_matches so force-scope failures report accurate UTF-8 byte counts *(hermit)*
- **#1675**: Remove the second skills.json ownership check so --global keeps custom entries on uninstall and channel changes *(hermit)*
- **#1676**: Replace newline-delimited paths in uninstall.sh with one Codex directory scan *(hermit)*
- **#1677**: Replace four inverted jq checks so a warning cannot hide a guard denial *(hermit)*
- **#1682**: Render install metadata once and stop writing through file links *(hermit)*
- **#1684**: Share the Codex renderer so a failed body read cannot replace the router *(hermit)*
- **#1687**: Reuse the handoff hook insertion logic so install.sh adds one guard across repeated Bash groups *(hermit)*
- **#1690**: Stop recreating the Codex references directory so upgrades preserve its permissions *(hermit)*
- **#1692**: Fold codex_dir_is_ours into the shared marker check to stop deletions through symlinked parents *(hermit)*
- **#1693**: Remove recursive cleanup of repo-remote so upgrades preserve local files *(hermit)*

## Epics

_None._

## Backlog Balance

| Bucket | Count |
|------|-------|
| Operator merge-risk holds | 8 |
| Very important | 1 |
| Important | 23 |
| Ready (`loom:issue`, net of holds/building/open-linked-PRs) | 0 |
| In Progress (`loom:building`) | 22 |
| Held, no other bucket | 23 |
| PRs awaiting review | 11 |
| Approved PRs awaiting merge | 8 |
| Curated | 43 |
| Architect / Hermit proposals | 12 |
| Active epics | 0 |
<!-- guide:plan-body:end -->
