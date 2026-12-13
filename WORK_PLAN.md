# Work Plan

Prioritized roadmap generated from current GitHub label state, maintained automatically by the Guide triage agent. Regenerated whenever label state changes; do not hand-edit the generated region below.

<!-- guide:plan-body:start -->
_Generated: 2026-12-13T18:17:52Z (snapshot; compare against live labels)_
## Operator Attention: Merge-Risk-Hold Pileup

Judge-approved PRs under a hold (`loom:blocked` or `loom:operator`) — a human merge decision, or the prerequisite shown, is missing.

- **#1202**: fix: name the real pin-list file in install and uninstall diagnostics *(held: champion merge-risk hold)*
- **#1290**: fix(guard): judge write-idiom operands after a >& / <& / &> redirect (#1241) *(held: champion merge-risk hold)*
- **#1299**: fix(guard): keep a write command whole across a newline inside a word *(held: champion merge-risk hold)*
- **#1310**: fix: escaped quote inside ANSI-C quoting no longer leaves the guard's quote state open *(held: champion merge-risk hold)*
- **#1312**: fix: keep installed layout_version on resync layout mismatch (#1306) *(held: champion merge-risk hold)*
- **#1314**: fix: deny catastrophic gh repo verbs separated by a blank run or tab *(held: champion merge-risk hold)*
- **#1319**: fix: primary-checkout guard reads the first command of a case arm *(held: champion merge-risk hold)*
- **#1335**: fix(guard): close assignment, array, and brace write-scan gaps *(held: champion merge-risk hold)*
- **#1340**: fix: clear CDPATH in script-dir lookups across hooks and scripts *(held: champion merge-risk hold)*
- **#1348**: fix: refuse resync when Claude metadata is unreadable or invalid *(held: champion merge-risk hold)*
- **#1350**: fix(guard): substitute literal call arguments in function body scans *(held: champion merge-risk hold)*
- **#1353**: fix: track .claude/commands/loom so Claude-runtime Loom steps can run here *(held: champion merge-risk hold)*

## Very Important

`loom:very-important` (one counts per workspace); every stage takes these first.

_None._

## Important

`loom:important`; taken before unlabelled work.

- **#1106**: guard: a reserved word or wrapper in front of a shell or ssh hides it from command_has_shell_segment() *(held)*
- **#1352**: Claude-runtime steps do nothing here: .claude/commands/loom is gitignored and missing on most hosts

## Ready

Human-approved issues (`loom:issue`) ready for implementation — excluding held (`loom:blocked`/`loom:operator`/`loom:frozen`), `loom:building`, and issues with an open linked PR (native admission `OPEN_PR`; listed under Issues with Open PRs).

_None._

## Issues with Open PRs (Not Dispatchable)

`loom:issue` issues an open linked PR already holds — native admission would refuse them (`OPEN_PR`); listed with the PR and its stage, not counted above.

- **#1306**: A layout_version mismatch in resync-installed.sh warns once, then restamps the version so the warning cannot fire again — open PR #1312 (held)

## In Progress

Issues currently being built (`loom:building`).

- **#952**: Apply Repo Skills guard policies to commands behind leading sudo options
- **#1034**: guard: three allow shapes on the bash guard (glued redirect on an assignment word, array assignment prefix, brace in operand position) (worktree confinement)
- **#1062**: guard: the primary-checkout scan does not see the first command of a case arm, so case $x in *) git commit -m x ;; esac is allowed in the primary checkout during an agent step
- **#1125**: guard: a cp/mv destination cut by a space inside a braced parameter expansion (${A[0 + 0]}/e.sh) is judged by its trailing fragment
- **#1143**: feat(agy): add .agents/hooks.json bridge, AGENTS.md block, and runtime-aware handoff
- **#1144**: fix(skills): deduplicate .agents install-metadata, add Antigravity hygiene, and split Batch A skills
- **#1150**: Pin-list diagnostics name .claude/skills/repo/resync-ignore even when the pin came from .repo/resync-ignore
- **#1209**: guard: a newline inside a quoted word or a braced expansion still ends the cp/mv segment, so the destination after it is never judged (worktree confinement)
- **#1233**: Verify Rust guard confinement for case clauses in process substitutions
- **#1241**: guard: a `>&` redirect among a write idiom's arguments cuts its remaining operands off, so the destination is never judged (`tee a>&/tmp/z <primary>/evil.sh`, `cp … >&/tmp/z <primary>/x`) (worktree confinement)
- **#1303**: guard: the command-position anchors need exactly one blank between words, so `gh  repo delete o/r` (two blanks, or a tab, between the words) is allowed
- **#1304**: guard: an escaped quote inside $'…' leaves the quote state open, so every later write idiom is invisible (worktree confinement)
- **#1331**: Guard: substitute literal call arguments so a helper writing to "$1" is judged on its real path
- **#1339**: CDPATH-sensitive script-path lookups remain in loom.sh, two hooks, the guard and check-changelog-version.sh (outside #1302's suite scope)
- **#1345**: Resync widens a filtered install when the Claude metadata cannot be read
- **#1352**: Claude-runtime steps do nothing here: .claude/commands/loom is gitignored and missing on most hosts

## PRs Awaiting Review

PRs waiting on Judge (`loom:review-requested`).

- **#1165**: fix(guard): keep a cp/mv destination whole inside a braced expansion *(held)*
- **#1336**: test: verify pinned loom-guard confinement for case in procsubs *(held)*

## Approved (Awaiting Merge)

PRs that passed review (`loom:pr`); unmarked PRs are queued for Champion auto-merge, PRs marked `*(held …)*` are not (the hold decides).

- **#1202**: fix: name the real pin-list file in install and uninstall diagnostics — closes #1150 *(held: champion merge-risk hold)*
- **#1290**: fix(guard): judge write-idiom operands after a >& / <& / &> redirect (#1241) — closes #1241 *(held: champion merge-risk hold)*
- **#1299**: fix(guard): keep a write command whole across a newline inside a word — closes #1209 *(held: champion merge-risk hold)*
- **#1310**: fix: escaped quote inside ANSI-C quoting no longer leaves the guard's quote state open — closes #1304 *(held: champion merge-risk hold)*
- **#1312**: fix: keep installed layout_version on resync layout mismatch (#1306) — closes #1306 *(held: champion merge-risk hold)*
- **#1314**: fix: deny catastrophic gh repo verbs separated by a blank run or tab — closes #1303 *(held: champion merge-risk hold)*
- **#1319**: fix: primary-checkout guard reads the first command of a case arm — closes #1062 *(held: champion merge-risk hold)*
- **#1335**: fix(guard): close assignment, array, and brace write-scan gaps — closes #1034 *(held: champion merge-risk hold)*
- **#1340**: fix: clear CDPATH in script-dir lookups across hooks and scripts — closes #1339 *(held: champion merge-risk hold)*
- **#1348**: fix: refuse resync when Claude metadata is unreadable or invalid — closes #1345 *(held: champion merge-risk hold)*
- **#1350**: fix(guard): substitute literal call arguments in function body scans — closes #1331 *(held: champion merge-risk hold)*
- **#1353**: fix: track .claude/commands/loom so Claude-runtime Loom steps can run here — closes #1352 *(held: champion merge-risk hold)*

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
- **#1030**: guard: an interpreter-fed heredoc is still masked behind a process substitution, a redirection-first word, a mid-word ")" or coproc (found while fixing #996) *(curated)* *(held)*
- **#1034**: guard: three allow shapes on the bash guard (glued redirect on an assignment word, array assignment prefix, brace in operand position) (worktree confinement) *(curated)*
- **#1037**: Count the closing subshell parenthesis after an ANSI-C quoted argument in pcm_parens *(curated)* *(held)*
- **#1048**: guard: a separator inside a double-quoted string that carries a substitution becomes a command boundary, so a later relative write false-denies with unknown-cwd — echo "$(date) ; x" ; echo y > out.log *(curated)* *(held)*
- **#1061**: guard: primary-checkout mutation allows `cd <worktree> </missing; git commit` (a failed redirection open skips the cd, the scan still adopts its directory) *(curated)* *(held)*
- **#1062**: guard: the primary-checkout scan does not see the first command of a case arm, so case $x in *) git commit -m x ;; esac is allowed in the primary checkout during an agent step *(curated)*
- **#1079**: guard: awk strip_cd_quoting() still walks quoting flat, so a cd argument holding a nested-quoted substitution is classed relative (false deny once #1028's masking fix lands) *(curated)* *(held)*
- **#1098**: Keep worktree write scanning accurate across shell comments and heredocs *(curated)* *(held)*
- **#1110**: guard: the data-sink redaction still hides a phrase when the shell is behind a brace group, time or a wrapper option, reads a written file on stdin, or reads a heredoc *(curated)* *(held)*
- **#1113**: guard: an interpreter named on a backslash-continued heredoc opener line is not seen, so its live body is masked (cat <<EOF \ / | bash / echo x > <primary>/e.sh allows) (worktree confinement) *(curated)* *(held)*
- **#1115**: Fix heredoc body boundaries after multiline quoted openers in the Bash guard *(curated)* *(held)*
- **#1122**: guard: a quoted <<'EOF' in a non-data-sink argument is read as a heredoc opener, so a later EOF line masks the real writes between (grep -n "<<'EOF'" f; cp … <primary>/evil.sh; EOF allows) (worktree confinement) *(curated)* *(held)*
- **#1125**: guard: a cp/mv destination cut by a space inside a braced parameter expansion (${A[0 + 0]}/e.sh) is judged by its trailing fragment *(curated)*
- **#1129**: guard: a heredoc opener right after `((` has its body masked although bash executes those lines, hiding the write (found reviewing PR #1083) *(curated)* *(held)*
- **#1134**: guard: the catastrophic anchor misses the subshell and process-substitution openers, so `(gh repo delete …)` and `<(gh repo delete …)` are allowed *(curated)* *(held)*
- **#1139**: guard: the write-target tokenizer walks a quoted ${ … } default flat — following arguments merge into one target, a space inside the default cuts the destination, and an echo redirect's tail is masked *(curated)* *(held)*
- **#1150**: Pin-list diagnostics name .claude/skills/repo/resync-ignore even when the pin came from .repo/resync-ignore *(curated)*
- **#1164**: guard: a separator inside a braced parameter expansion ends the cp/mv segment, so the destination after it is never judged (worktree confinement) *(curated)* *(held)*
- **#1166**: guard: a second heredoc opened on the same line is never masked, so its inert body false-denies (cat <<'A' ; cat <<'B' denies on second_target) (worktree confinement) *(curated)* *(held)*
- **#1177**: guard: a backslash-escaped separator before the destination operand of a write command cuts the destination off — `touch /tmp/a \; <primary>/f`, `mkdir -p /tmp/d \; <primary>/f`, `tee /tmp/o \; <primary>/f` allow (worktree confinement) *(curated)* *(held)*
- **#1191**: guard: a cp/mv/dd destination holding a substitution with a spaced nested double-quoted string is allowed from a worktree cwd even when its root is the main checkout *(curated)* *(held)*
- **#1209**: guard: a newline inside a quoted word or a braced expansion still ends the cp/mv segment, so the destination after it is never judged (worktree confinement) *(curated)*
- **#1212**: guard: the catastrophic anchor misses a verb split by a backslash (\gh repo delete o/r) and a quoted verb one layer deeper behind a wrapper (bash -c '"gh" repo delete o/r') *(curated)* *(held)*
- **#1233**: Verify Rust guard confinement for case clauses in process substitutions *(curated)*
- **#1241**: guard: a `>&` redirect among a write idiom's arguments cuts its remaining operands off, so the destination is never judged (`tee a>&/tmp/z <primary>/evil.sh`, `cp … >&/tmp/z <primary>/x`) (worktree confinement) *(curated)*
- **#1248**: skills: split update-tools under Antigravity's 24,000-byte cap and add per-verb size check *(curated)* *(held)*
- **#1260**: tests: run.sh's guard-suite aggregation drops the Skipped count, so skipped guard cases are invisible in CI *(curated)* *(held)*
- **#1293**: guard: a second redirection glued onto the first redirect's destination (`echo x >/tmp/z><primary>/evil.sh`) is never judged, so the write into the primary checkout is allowed (worktree confinement) *(curated)* *(held)*
- **#1297**: guard: a newline inside a word still ends the write command's segment inside $( … )/backticks and inside an interpreter-fed heredoc body (worktree confinement; left by #1209) *(curated)* *(held)*
- **#1303**: guard: the command-position anchors need exactly one blank between words, so `gh  repo delete o/r` (two blanks, or a tab, between the words) is allowed *(curated)*
- **#1304**: guard: an escaped quote inside $'…' leaves the quote state open, so every later write idiom is invisible (worktree confinement) *(curated)*
- **#1306**: A layout_version mismatch in resync-installed.sh warns once, then restamps the version so the warning cannot fire again *(curated)*
- **#1331**: Guard: substitute literal call arguments so a helper writing to "$1" is judged on its real path *(curated)*
- **#1339**: CDPATH-sensitive script-path lookups remain in loom.sh, two hooks, the guard and check-changelog-version.sh (outside #1302's suite scope) *(curated)*
- **#1345**: Resync widens a filtered install when the Claude metadata cannot be read *(curated)*
- **#1355**: Stop shell lint suites before cleanup when scratch allocation fails *(curated)*

## Proposed (Architect / Hermit)

_None._

## Epics

_None._

## Backlog Balance

| Bucket | Count |
|------|-------|
| Operator merge-risk holds | 12 |
| Very important | 0 |
| Important | 2 |
| Ready (`loom:issue`, net of holds/building/open-linked-PRs) | 0 |
| In Progress (`loom:building`) | 16 |
| Held, no other bucket | 32 |
| PRs awaiting review | 2 |
| Approved PRs awaiting merge | 12 |
| Curated | 60 |
| Architect / Hermit proposals | 0 |
| Active epics | 0 |
<!-- guide:plan-body:end -->
