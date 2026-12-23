# Work Plan

Prioritized roadmap generated from current GitHub label state, maintained automatically by the Guide triage agent. Regenerated whenever label state changes; do not hand-edit the generated region below.

<!-- guide:plan-body:start -->
_Generated: 2026-12-23T11:45:36Z (snapshot; compare against live labels)_
## Operator Attention: Merge-Risk-Hold Pileup

Judge-approved PRs under a hold (`loom:blocked` or `loom:operator`) — a human merge decision, or the prerequisite shown, is missing.

- **#1154**: feat(agy): add .agents/hooks.json bridge, AGENTS.md block, and handoff *(held: champion merge-risk hold)*
- **#1314**: fix: deny catastrophic gh repo verbs separated by a blank run or tab *(held: champion merge-risk hold)*
- **#1340**: fix: clear CDPATH in script-dir lookups across hooks and scripts *(held: champion merge-risk hold)*
- **#1378**: fix: refuse a resync whose pin helper cannot read .repo/resync-ignore *(held: champion merge-risk hold)*
- **#1385**: docs: fix Loom guard selection wording in README and guard reference *(held: Operator ruling requires PR #1386 to merge first)*
- **#1396**: fix(guard): handle whitespace in recursive storage commands *(held: champion merge-risk hold)*
- **#1401**: fix(guard): keep the write command whole across an inner shell's command boundary *(held: champion merge-risk hold)*
- **#1412**: fix(install): list reference guides and per-command Codex skills in the --dry-run preview *(held: champion merge-risk hold)*
- **#1446**: fix(install): replace a symlinked destination instead of writing through it *(held: champion merge-risk hold)*
- **#1472**: chore: resync installed Loom surfaces to v0.20.161 *(held: champion merge-risk hold)*
- **#1474**: fix(resync): report and repair a copied hook that lost its execute bit *(held: champion merge-risk hold)*
- **#1476**: fix(resync): keep a stale Codex skill dir that holds consumer files *(held: champion merge-risk hold)*
- **#1480**: fix: read the branch, not a same-named tag, in the prune loss check *(held: champion merge-risk hold)*
- **#1508**: fix: name /repo:sudo's drop-in so sudo reads it and verify the grant *(held: champion merge-risk hold)*
- **#1510**: fix(guard): resolve the rm command word behind compound keywords *(held: champion merge-risk hold)*
- **#1514**: fix: match the copy installer pointer preview to apply *(held: champion merge-risk hold)*
- **#1518**: docs(guard): record the line-continuation limit of the primary-checkout resolver *(held: champion merge-risk hold)*
- **#1522**: fix(install): list only enabled symlinks in linked CLAUDE.md *(held: champion merge-risk hold)*
- **#1536**: fix: publish read-only host version trees *(held: champion merge-risk hold)*
- **#1537**: fix(guard): check checkout-write destinations in their shell context *(held: champion merge-risk hold)*
- **#1538**: fix(guard): deny SQL DDL that echo or printf pipes to a client *(held: champion merge-risk hold)*
- **#1542**: feat: cut releases on main from per-PR changelog files instead of a VERSION bump on each PR *(held: champion merge-risk hold)*
- **#1543**: fix(guard): track a subshell written directly after a shell keyword *(held: champion merge-risk hold)*

## Very Important

`loom:very-important` (one counts per workspace); every stage takes these first.

_None._

## Important

`loom:important`; taken before unlabelled work.

- **#1458**: Preserve local files beside a stale Codex skill during resync
- **#1460**: Detect and repair missing execute permissions during copy-mode resync
- **#1464**: Refresh the tracked Loom surfaces to the current Loom release

## Ready

Human-approved issues (`loom:issue`) ready for implementation — excluding held (`loom:blocked`/`loom:operator`/`loom:frozen`), `loom:building`, and issues with an open linked PR (native admission `OPEN_PR`; listed under Issues with Open PRs).

_None._

## Issues with Open PRs (Not Dispatchable)

`loom:issue` issues an open linked PR already holds — native admission would refuse them (`OPEN_PR`); listed with the PR and its stage, not counted above.

_None._

## In Progress

Issues currently being built (`loom:building`).

- **#952**: Apply Repo Skills guard policies to commands behind leading sudo options
- **#1143**: feat(agy): add .agents/hooks.json bridge, AGENTS.md block, and runtime-aware handoff
- **#1233**: Verify Rust guard confinement for case clauses in process substitutions
- **#1297**: guard: a newline inside a word still ends the write command's segment inside $( … )/backticks and inside an interpreter-fed heredoc body (worktree confinement; left by #1209)
- **#1303**: guard: the command-position anchors need exactly one blank between words, so `gh  repo delete o/r` (two blanks, or a tab, between the words) is allowed
- **#1305**: Test that install + resync deliver skills/repo/references/ and that --dry-run previews what install writes
- **#1339**: CDPATH-sensitive script-path lookups remain in loom.sh, two hooks, the guard and check-changelog-version.sh (outside #1302's suite scope)
- **#1377**: Resync overwrites .repo/resync-ignore pins with a v0.27.8 source helper
- **#1383**: Update the two-probe guard selection descriptions in the README and configuration reference
- **#1393**: Guard handling of whitespace in recursive storage commands
- **#1415**: guard: document and test static command spelling limitations in the primary-checkout resolver
- **#1427**: Remove the per-PR VERSION bump and CHANGELOG cut: 101 of 165 bump commits since 2026-11-09 re-bumped a version another PR took first
- **#1436**: Keep a copy install from writing through dev-mode symlinks into the source clone
- **#1458**: Preserve local files beside a stale Codex skill during resync
- **#1460**: Detect and repair missing execute permissions during copy-mode resync
- **#1464**: Refresh the tracked Loom surfaces to the current Loom release
- **#1465**: Name the sudo drop-in so sudo reads it, and fail the install when it does not
- **#1470**: Use the branch ref when local prune checks encounter a same-named tag
- **#1507**: rm-scope guard does not see an rm inside a case body or behind a compound keyword
- **#1512**: Copy installer preview says CLAUDE.md is skipped when commands are tracked and skills are ignored
- **#1521**: install.sh --link --no-codex: CLAUDE.md block still says .agents/skills/repo is a committed symlink
- **#1530**: install --host: the shared payload is writable by the user sessions run as, though the contract calls it read-only
- **#1532**: Apply checkout-write policy consistently to the three reported fixture families
- **#1539**: Reconcile the 43 remaining expected denials in the v0.29.61 Bash guard baseline
- **#1545**: guard: tab-separated `ln` skips the worktree-confinement prefilter, so the write is never checked

## PRs Awaiting Review

PRs waiting on Judge (`loom:review-requested`).

- **#1336**: test: verify pinned loom-guard confinement for case in procsubs *(held)*
- **#1546**: fix(guard): accept a tab after ln in the worktree-confinement prefilter

## Approved (Awaiting Merge)

PRs that passed review (`loom:pr`); unmarked PRs are queued for Champion auto-merge, PRs marked `*(held …)*` are not (the hold decides).

- **#1154**: feat(agy): add .agents/hooks.json bridge, AGENTS.md block, and handoff — closes #1143 *(held: champion merge-risk hold)*
- **#1314**: fix: deny catastrophic gh repo verbs separated by a blank run or tab — closes #1303 *(held: champion merge-risk hold)*
- **#1340**: fix: clear CDPATH in script-dir lookups across hooks and scripts — closes #1339 *(held: champion merge-risk hold)*
- **#1378**: fix: refuse a resync whose pin helper cannot read .repo/resync-ignore — closes #1377 *(held: champion merge-risk hold)*
- **#1385**: docs: fix Loom guard selection wording in README and guard reference — closes #1383 *(held: Operator ruling requires PR #1386 to merge first)*
- **#1396**: fix(guard): handle whitespace in recursive storage commands — closes #1393 *(held: champion merge-risk hold)*
- **#1401**: fix(guard): keep the write command whole across an inner shell's command boundary — closes #1297 *(held: champion merge-risk hold)*
- **#1412**: fix(install): list reference guides and per-command Codex skills in the --dry-run preview — closes #1305 *(held: champion merge-risk hold)*
- **#1446**: fix(install): replace a symlinked destination instead of writing through it — closes #1436 *(held: champion merge-risk hold)*
- **#1472**: chore: resync installed Loom surfaces to v0.20.161 — closes #1464 *(held: champion merge-risk hold)*
- **#1474**: fix(resync): report and repair a copied hook that lost its execute bit — closes #1460 *(held: champion merge-risk hold)*
- **#1476**: fix(resync): keep a stale Codex skill dir that holds consumer files — closes #1458 *(held: champion merge-risk hold)*
- **#1480**: fix: read the branch, not a same-named tag, in the prune loss check — closes #1470 *(held: champion merge-risk hold)*
- **#1508**: fix: name /repo:sudo's drop-in so sudo reads it and verify the grant — closes #1465 *(held: champion merge-risk hold)*
- **#1510**: fix(guard): resolve the rm command word behind compound keywords — closes #1507 *(held: champion merge-risk hold)*
- **#1514**: fix: match the copy installer pointer preview to apply — closes #1512 *(held: champion merge-risk hold)*
- **#1518**: docs(guard): record the line-continuation limit of the primary-checkout resolver — closes #1415 *(held: champion merge-risk hold)*
- **#1522**: fix(install): list only enabled symlinks in linked CLAUDE.md — closes #1521 *(held: champion merge-risk hold)*
- **#1536**: fix: publish read-only host version trees — closes #1530 *(held: champion merge-risk hold)*
- **#1537**: fix(guard): check checkout-write destinations in their shell context — closes #1532 *(held: champion merge-risk hold)*
- **#1538**: fix(guard): deny SQL DDL that echo or printf pipes to a client *(held: champion merge-risk hold)*
- **#1542**: feat: cut releases on main from per-PR changelog files instead of a VERSION bump on each PR — closes #1427 *(held: champion merge-risk hold)*
- **#1543**: fix(guard): track a subshell written directly after a shell keyword — closes #1539 *(held: champion merge-risk hold)*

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
- **#1017**: guard: extract_write_targets output is truncated to 20 targets, so 20 harmless redirects hide a later write into the primary checkout (worktree confinement) *(curated)* *(held)*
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
- **#1134**: guard: the catastrophic anchor misses the subshell and process-substitution openers, so `(gh repo delete …)` and `<(gh repo delete …)` are allowed *(curated)* *(held)*
- **#1139**: guard: the write-target tokenizer walks a quoted ${ … } default flat — following arguments merge into one target, a space inside the default cuts the destination, and an echo redirect's tail is masked *(curated)* *(held)*
- **#1164**: guard: a separator inside a braced parameter expansion ends the cp/mv segment, so the destination after it is never judged (worktree confinement) *(curated)* *(held)*
- **#1166**: guard: a second heredoc opened on the same line is never masked, so its inert body false-denies (cat <<'A' ; cat <<'B' denies on second_target) (worktree confinement) *(curated)* *(held)*
- **#1177**: guard: a backslash-escaped separator before the destination operand of a write command cuts the destination off — `touch /tmp/a \; <primary>/f`, `mkdir -p /tmp/d \; <primary>/f`, `tee /tmp/o \; <primary>/f` allow (worktree confinement) *(curated)* *(held)*
- **#1191**: guard: a cp/mv/dd destination holding a substitution with a spaced nested double-quoted string is allowed from a worktree cwd even when its root is the main checkout *(curated)* *(held)*
- **#1212**: guard: the catastrophic anchor misses a verb split by a backslash (\gh repo delete o/r) and a quoted verb one layer deeper behind a wrapper (bash -c '"gh" repo delete o/r') *(curated)* *(held)*
- **#1233**: Verify Rust guard confinement for case clauses in process substitutions *(curated)*
- **#1293**: guard: a second redirection glued onto the first redirect's destination (`echo x >/tmp/z><primary>/evil.sh`) is never judged, so the write into the primary checkout is allowed (worktree confinement) *(curated)* *(held)*
- **#1297**: guard: a newline inside a word still ends the write command's segment inside $( … )/backticks and inside an interpreter-fed heredoc body (worktree confinement; left by #1209) *(curated)*
- **#1303**: guard: the command-position anchors need exactly one blank between words, so `gh  repo delete o/r` (two blanks, or a tab, between the words) is allowed *(curated)*
- **#1305**: Test that install + resync deliver skills/repo/references/ and that --dry-run previews what install writes *(curated)*
- **#1339**: CDPATH-sensitive script-path lookups remain in loom.sh, two hooks, the guard and check-changelog-version.sh (outside #1302's suite scope) *(curated)*
- **#1377**: Resync overwrites .repo/resync-ignore pins with a v0.27.8 source helper *(curated)*
- **#1383**: Update the two-probe guard selection descriptions in the README and configuration reference *(curated)*
- **#1393**: Guard handling of whitespace in recursive storage commands *(curated)*
- **#1415**: guard: document and test static command spelling limitations in the primary-checkout resolver *(curated)*
- **#1465**: Name the sudo drop-in so sudo reads it, and fail the install when it does not *(curated)*
- **#1470**: Use the branch ref when local prune checks encounter a same-named tag *(curated)*
- **#1507**: rm-scope guard does not see an rm inside a case body or behind a compound keyword *(curated)*
- **#1512**: Copy installer preview says CLAUDE.md is skipped when commands are tracked and skills are ignored *(curated)*
- **#1521**: install.sh --link --no-codex: CLAUDE.md block still says .agents/skills/repo is a committed symlink *(curated)*
- **#1530**: install --host: the shared payload is writable by the user sessions run as, though the contract calls it read-only *(curated)*
- **#1532**: Apply checkout-write policy consistently to the three reported fixture families *(curated)*
- **#1533**: Reconcile the reported recursive-delete and SQL decisions with canonical guard policy *(curated)* *(held)*
- **#1539**: Reconcile the 43 remaining expected denials in the v0.29.61 Bash guard baseline *(curated)*
- **#1545**: guard: tab-separated `ln` skips the worktree-confinement prefilter, so the write is never checked *(curated)*

## Proposed (Architect / Hermit)

_None._

## Epics

_None._

## Backlog Balance

| Bucket | Count |
|------|-------|
| Operator merge-risk holds | 23 |
| Very important | 0 |
| Important | 3 |
| Ready (`loom:issue`, net of holds/building/open-linked-PRs) | 0 |
| In Progress (`loom:building`) | 25 |
| Held, no other bucket | 30 |
| PRs awaiting review | 2 |
| Approved PRs awaiting merge | 23 |
| Curated | 61 |
| Architect / Hermit proposals | 0 |
| Active epics | 0 |
<!-- guide:plan-body:end -->
