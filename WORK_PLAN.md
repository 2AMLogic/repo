# Work Plan

Prioritized roadmap generated from current GitHub label state, maintained automatically by the Guide triage agent. Regenerated whenever label state changes; do not hand-edit the generated region below.

<!-- guide:plan-body:start -->
_Generated: 2026-12-07T19:05:10Z (snapshot; compare against live labels)_
## Operator Attention: Merge-Risk-Hold Pileup

Judge-approved PRs under a hold (`loom:blocked` or `loom:operator`) — a human merge decision, or the prerequisite shown, is missing.

- **#891**: fix(guard): port Loom write-confinement, SQL exec-gate, mkdir and cargo-clean fixes *(held: blocked)*
- **#918**: fix: keep quoted heredoc bodies inert in the primary-checkout rule *(held: blocked)*
- **#934**: fix(guard): treat <> read-write redirection as a write target *(held: blocked)*
- **#939**: fix(guard): read cp/mv -t/--target-directory as the write destination *(held: blocked)*
- **#954**: fix(guard): mask comparison '>' inside [[ ]], (( )) and $(( )) *(held: blocked)*
- **#958**: fix(guard): name a write idiom by the word a wrapper chain runs *(held: blocked)*
- **#961**: fix(guard): see a write idiom inside a ( ) subshell or { } brace group *(held: blocked)*
- **#964**: feat: confine curl/wget/dd/unzip/tar/rsync writes into main checkout *(held: blocked)*
- **#969**: fix(guard): name a write idiom by the word the segment runs *(held: blocked)*
- **#970**: fix(guard): segment the command after an opener left unclosed at end of input *(held: blocked)*
- **#979**: fix(guard): blank shell comments before the write-confinement scan *(held: blocked)*
- **#999**: fix(guard): classify a heredoc opened inside a command substitution by its own command word *(held: blocked)*
- **#1000**: fix(guard): mask heredoc prose so a quote cannot hide later writes *(held: blocked)*
- **#1003**: fix(guard): see >| clobber-override redirection as a write target *(held: blocked)*
- **#1004**: fix(guard): record an active span close that follows a backslash run *(held: blocked)*
- **#1011**: fix(guard): fail closed when the write-target scan fails *(held: blocked)*
- **#1013**: fix(guard): name a write idiom by the word bash executes, not the raw first token *(held: blocked)*
- **#1014**: fix(guard): fail closed on unresolved write targets under a checkout ancestor *(held: blocked)*
- **#1020**: fix(guard): end an ANSI-C string at its real close in the checkout and index lexers *(held: blocked)*
- **#1024**: fix(guard): redact a text-flag value only where bash reads the flag as a word *(held: blocked)*
- **#1031**: fix(guard): blank $( ) body comments before the write-confinement scan *(held: blocked)*
- **#1039**: fix(guard): judge a zsh >! clobber redirection under both shells *(held: blocked)*
- **#1041**: fix(guard): track quotes when finding the end of a command substitution *(held: blocked)*
- **#1044**: fix(guard): decode an ANSI-C cd or git -C operand before the cwd probe *(held: blocked)*
- **#1046**: fix(guard): end a data-sink command at an unquoted shell comment *(held: blocked)*
- **#1051**: fix(guard): fail closed when the rm-target scan fails *(held: blocked)*
- **#1052**: fix(guard): track quoting per shell level in write-target masking *(held: blocked)*
- **#1066**: fix(guard): judge all write targets, deny past a 500-record ceiling *(held: blocked)*
- **#1111**: fix(guard): keep sink output visible to the catastrophic scan when it reaches an executor without a pipe *(held: blocked)*

## Very Important

`loom:very-important` (one counts per workspace); every stage takes these first.

- **#1022**: guard: a quote inside a shell comment opens an echo data span in strip_datasink_literals (comment-blind lexer, catastrophic payload allowed)

## Important

`loom:important`; taken before unlabelled work.

- **#966**: guard: an escaped quote inside an ANSI-C $'…' string inverts the quote parity of the rest of the command — $'a\'' ; cp … <primary>/e.sh allows a write into the main checkout (worktree confinement)
- **#988**: guard: extract_write_targets() fails OPEN when its awk invocation fails (worktree confinement silently disabled)
- **#1015**: guard: a cd inside a command substitution is not tracked, so a relative write after it is judged from the enclosing cwd (worktree confinement)
- **#1021**: guard: the --body cat-heredoc pre-pass masks a body that is then piped to a shell (catastrophic payload allowed)
- **#1023**: guard: digit-delimited and other unrecognized heredoc openers hide the write after the body from worktree confinement (heredoc_delim_at)
- **#1038**: guard: a flag assembled by command substitution hides a catastrophic rm and a force push from the text scans
- **#1054**: Guard relative writes using the parent directory after subshells and the caller directory for functions
- **#1059**: guard: six rows of the vendored guard's own test suite fail on main, so the suite cannot show a regression
- **#1091**: check-installed-surface-version-bump: a one-commit no-surface-change marker exempts a whole PR, and a bump colliding with an already-released version is a silent no-op
- **#1094**: guard: quoted echo data routed to an executor by process substitution or a file is still redacted
- **#1103**: guard: the catastrophic anchor misses a command-substitution opener, so `echo $(gh repo delete …)` and the backtick form are allowed
- **#1106**: guard: a reserved word or wrapper in front of a shell or ssh hides it from command_has_shell_segment()
- **#1107**: Vendored loom 'never hand-bump VERSION' guidance contradicts this repo's required PR-side bump

## Ready

Human-approved issues (`loom:issue`) ready for implementation — excluding held (`loom:blocked`/`loom:operator`/`loom:frozen`), `loom:building`, and issues with an open linked PR (native admission `OPEN_PR`; listed under Issues with Open PRs).

- **#1038**: guard: a flag assembled by command substitution hides a catastrophic rm and a force push from the text scans
- **#1054**: Guard relative writes using the parent directory after subshells and the caller directory for functions
- **#1099**: guard-destructive: a cp/mv destination cut by a space inside an unquoted expansion is judged by its trailing fragment
- **#1108**: guard: a line continuation inside a redirection operator hides the write target (echo hi>\<newline><primary>/evil.sh allows) (worktree confinement)

## Issues with Open PRs (Not Dispatchable)

`loom:issue` issues an open linked PR already holds — native admission would refuse them (`OPEN_PR`); listed with the PR and its stage, not counted above.

- **#1040**: guard: the $( … ) body ends at a case-pattern ")" and the rest of the body is hidden inside double quotes, so echo "$(case $x in *) git read-tree HEAD ;; esac)" is allowed — open PR #1065 (review)
- **#1043**: guard: primary-checkout mutation allows `cd -L <dir> && git commit` and `cd -P <dir> && git commit` (a cd option is read as the directory) — open PR #1063 (review)

## In Progress

Issues currently being built (`loom:building`).

- **#880**: Linked install mode: reference implementation (install.sh --host / --link)
- **#906**: Two guard test suites fail on a clean checkout of main when run locally on macOS
- **#913**: guard: quoted-heredoc body stops being inert text when any command follows the terminator (primary-checkout-mutation false deny)
- **#916**: guard: primary-checkout rule does not fire on a quoted git command word ("git" commit / 'git' commit are allowed in the primary checkout during an agent step)
- **#926**: Make install.sh, uninstall.sh, resync-installed.sh and version.sh immune to an exported CDPATH
- **#930**: guard: <> read-write redirection into the main checkout is not seen as a write (worktree confinement)
- **#935**: guard: '>' glued to a write operand (<primary>>out, dst><primary>/log) hides the write in extract_write_targets()
- **#936**: guard: cp/mv -t DIR and --target-directory=DIR into the main checkout are not seen as writes (worktree confinement)
- **#940**: guard: >| clobber-override redirection into the main checkout is not seen as a write (worktree confinement)
- **#941**: guard: a write idiom behind a `(` or `{` token is not seen (`{ cp … <main>/x; }`, `( cp … <main>/x )`) (worktree confinement)
- **#942**: guard: an unclosed quoted '$(' keeps every later separator from splitting, hiding the write after it (`echo '$(' ; cp … <main>/x`) (worktree confinement)
- **#943**: guard: `>&word` with a file word writes the file but is treated as an fd dup (`echo hi>&<main>/x`, `exec>&<main>/x`) (worktree confinement)
- **#945**: guard: write idioms behind env/time/command/nice/nohup/builtin wrappers are not seen (`env cp … <main>/x`) (worktree confinement)
- **#946**: guard: common writing commands are outside the write-idiom list (`dd of=`, `wget -O`, `curl -o`, `rsync`, `tar -C`, `git -C`) (worktree confinement)
- **#948**: guard: a spaced `>` comparison inside `[[ ]]`, `(( ))` or `$(( ))` is read as a redirection (false worktree-write-confinement deny)
- **#949**: guard: `V=/x && cat > FILE <<'EOF'` leaves the heredoc body visible to the write scan (false worktree-write-confinement deny)
- **#953**: guard: a write idiom after a reserved word is not seen (then cp … <main>/x, ! cp …, do cp …, a case arm, a function body)
- **#955**: Vendored guard copy still misses a write idiom behind a `(` or `{` group token (port #941 the way #947 tracks #935, and upstream)
- **#956**: guard: echo/printf data-sink redaction blanks quoted write targets inside unquoted $(...) and <(...)/ >(...) (worktree confinement)
- **#957**: Guard: track the working directory after a literal cd in subshells and brace groups
- **#959**: guard: unparenthesized case arm ')' inside $(...) closes subst_depth() and mask_expr_gt() CMD frame early
- **#963**: guard: confine write-class git -C <primary> subcommands in the force-op scan (pull, merge, checkout, reset --hard, apply, stash pop)
- **#966**: guard: an escaped quote inside an ANSI-C $'…' string inverts the quote parity of the rest of the command — $'a\'' ; cp … <primary>/e.sh allows a write into the main checkout (worktree confinement)
- **#967**: guard: an escaped quote inside a single-quoted span INSIDE a live $( ) leaves the substitution open to the walk — echo "$(echo 'a\' ; cp … <primary>/x)" allows the write (worktree confinement)
- **#968**: Fix worktree write confinement after shell comments in interpreter-fed heredocs
- **#971**: install: preserve literal dollar signs when migrating absolute SessionStart hook paths
- **#974**: guard: an interpreter-fed heredoc inside a command substitution (V=$(bash <<'EOF') is classified as an inert sink, so a main-checkout write in its body allows
- **#976**: guard: an interpreter payload passed as an argument (eval "…", bash -c "…", sh -c "…") is invisible to the write scan, allowing a write into the main checkout (worktree confinement)
- **#977**: Profile and bound guard parse time for repeated unclosed substitutions
- **#980**: guard: a shell comment inside a $( ) body hides the write after it — x=$(echo hi # don't) then cp … <primary>/e.sh allows (worktree confinement)
- **#981**: guard: an apostrophe on a live line of an unquoted-delimiter data heredoc hides the write after it — cat <<EOF / It's $(date) / cp … <primary>/e.sh allows (worktree confinement)
- **#982**: guard: an active quoted span closed after an escaped backslash re-opens at its real close — `echo "$(id)\\" && cp … <primary>/e.sh; echo "z"` allows the write (worktree confinement)
- **#988**: guard: extract_write_targets() fails OPEN when its awk invocation fails (worktree confinement silently disabled)
- **#990**: guard: the Loom-ported lexers still end an ANSI-C string at its first escaped quote (primary-checkout mutation and the git index scan allow behind it)
- **#991**: guard: a write idiom whose command word is quoted, escaped or path-spelled is not seen ('cp' … <primary>/x, "cp", c''p, $'cp', \cp, /bin/cp) (worktree confinement)
- **#992**: guard: strip_literal_text() pairs a text flag quote with a quote belonging to an earlier-closed string, blanking a live cp from the write scan (worktree confinement)
- **#993**: guard: after cd into the primary checkout, a relative target with an unresolved component behind a leading .. is allowed on its known prefix (../$X/e.sh) (worktree confinement)
- **#996**: Enforce worktree write confinement for interpreter-fed heredocs after shell grammar prefixes and before closing parentheses
- **#1002**: guard: zsh clobber spellings `>!` and `>>!` into the main checkout are not seen as writes (worktree confinement)
- **#1005**: Guard worktree writes and lifecycle commands across shell comments and quoted substitutions
- **#1007**: guard: the git index scan finds the end of a $( … ) body without tracking quotes, so `x=$(y='a)' ; git read-tree HEAD)` is allowed
- **#1009**: guard: an ANSI-C `cd` or `git -C` operand is not decoded, so the primary-checkout guard drops the commit behind it (`cd $'ab' && git commit -m x` is allowed)
- **#1012**: guard: adjacent allow shapes found while fixing #991 (redirection at the command word, tab separator, brace expansion, assignment value with a space) (worktree confinement)
- **#1015**: guard: a cd inside a command substitution is not tracked, so a relative write after it is judged from the enclosing cwd (worktree confinement)
- **#1017**: guard: extract_write_targets output is truncated to 20 targets, so 20 harmless redirects hide a later write into the primary checkout (worktree confinement)
- **#1021**: guard: the --body cat-heredoc pre-pass masks a body that is then piped to a shell (catastrophic payload allowed)
- **#1022**: guard: a quote inside a shell comment opens an echo data span in strip_datasink_literals (comment-blind lexer, catastrophic payload allowed)
- **#1023**: guard: digit-delimited and other unrecognized heredoc openers hide the write after the body from worktree confinement (heredoc_delim_at)
- **#1025**: install: an absolute spelling of our own guard-destructive.sh is deferred to as another tool's guard
- **#1026**: guard-destructive: the rm-target scanner's exit status is discarded behind `| head -20` (the repo#988 pattern)
- **#1028**: guard: an apostrophe inside a nested double-quoted string of a closed "$( )" leaves the rest of the command inside single quotes for mask_ws() — echo "$(echo "it's")" ; cp … <primary>/e.sh allows the write (worktree confinement)
- **#1045**: guard: the lifecycle check misses a sudo behind env assignments and a process-substitution body
- **#1048**: guard: a separator inside a double-quoted string that carries a substitution becomes a command boundary, so a later relative write false-denies with unknown-cwd — echo "$(date) ; x" ; echo y > out.log
- **#1049**: guard: a quoted write target whose substitution holds a nested double-quoted string false-denies from the main checkout — echo x > "/tmp/a $(echo "it's") b"
- **#1059**: guard: six rows of the vendored guard's own test suite fail on main, so the suite cannot show a regression
- **#1061**: guard: primary-checkout mutation allows `cd <worktree> </missing; git commit` (a failed redirection open skips the cd, the scan still adopts its directory)
- **#1064**: guard: an unquoted ")" inside a braced parameter expansion ends the $( … ) body, so echo "$(echo ${y//)/} ; git read-tree HEAD)" is allowed
- **#1069**: guard: canonical guard redacts echo data piped into a non-shell executor (ssh, sudo -s, docker run -i, su, script, rlwrap)
- **#1072**: guard: primary-checkout mutation allows `cd <missing-dir>; git commit` (a failed cd leaves the shell in the primary checkout, the scan adopts the missing directory and drops the record)
- **#1074**: guard: write-confinement allows `cd <worktree> -L; touch x` from outside the worktree (trailing cd option skipped)
- **#1075**: guard: quoted command word containing whitespace inverts quote parity in strip_datasink_literals (worktree confinement)
- **#1076**: guard: the force-op scan asks with unknown-cwd after a quoted string holding a separator and a substitution — cd <outside> ; echo "$(date) ; x" ; git reset --hard
- **#1078**: Guard: preserve the absolute write target when a quoted parameter default contains nested quotes
- **#1080**: guard: a backslash-continued heredoc opener line has its continuation masked as body, hiding the write on it (found while fixing #1023)
- **#1088**: guard: preserve the working directory of a process substitution when later command text resembles an internal marker
- **#1090**: guard: primary-checkout mutation allows a commit after `cd "$VAR"` when $VAR expands empty (the cd succeeds without moving; the scan keeps an unresolved path text instead of failing closed)
- **#1091**: check-installed-surface-version-bump: a one-commit no-surface-change marker exempts a whole PR, and a bump colliding with an already-released version is a silent no-op
- **#1094**: guard: quoted echo data routed to an executor by process substitution or a file is still redacted
- **#1098**: Keep worktree write scanning accurate across shell comments and heredocs
- **#1103**: guard: the catastrophic anchor misses a command-substitution opener, so `echo $(gh repo delete …)` and the backtick form are allowed
- **#1115**: Fix heredoc body boundaries after multiline quoted openers in the Bash guard

## PRs Awaiting Review

PRs waiting on Judge (`loom:review-requested`).

- **#888**: fix(guard): judge each rm operand in the directory the rm runs in
- **#929**: fix(installer): clear CDPATH before resolving relative paths
- **#962**: fix(guard): keep case arms inside command substitutions
- **#975**: fix(guard): classify heredocs by their receiving commands
- **#995**: fix(guard): close inner single-quoted spans at their next quote
- **#1016**: fix: scan eval and sh -c command strings for worktree writes
- **#1063**: fix(guard): read cd options as options in the primary-checkout scan
- **#1065**: fix(guard): find the end of a $( … ) body behind a case pattern
- **#1073**: fix: deny primary-checkout mutations after a redirected cd
- **#1077**: fix(guard): restore three reverted ports in the vendored guard and run its suite in CI
- **#1083**: fix(guard): read whole-word heredoc delimiters in the write guard
- **#1086**: fix(guard): read braced expansions as one word in substitution walks
- **#1089**: fix(guard): track quoting per shell level in the write-target scanner
- **#1092**: fix(guard): keep process substitutions in their own directory
- **#1095**: fix(guard): require an inert pipe target after a piped data sink
- **#1100**: fix(guard): deny primary-checkout mutations after a cd to a directory that is not there
- **#1104**: fix(guard): read the whole shell word before classifying a data sink
- **#1112**: fix: keep the force-op cwd across a quoted separator and a newline assignment value
- **#1116**: fix(guard): start masked heredoc bodies after a continued opener line
- **#1119**: fix(guard): scan a --body heredoc body when a shell is present
- **#1128**: fix(guard): deny primary-checkout mutations after cd "$UNSET"

## Approved (Awaiting Merge)

PRs that passed review (`loom:pr`); unmarked PRs are queued for Champion auto-merge, PRs marked `*(held …)*` are not (the hold decides).

- **#891**: fix(guard): port Loom write-confinement, SQL exec-gate, mkdir and cargo-clean fixes *(held: blocked)*
- **#910**: test: isolate guard suites from HOME, git config and worktree state
- **#918**: fix: keep quoted heredoc bodies inert in the primary-checkout rule *(held: blocked)*
- **#934**: fix(guard): treat <> read-write redirection as a write target *(held: blocked)*
- **#939**: fix(guard): read cp/mv -t/--target-directory as the write destination *(held: blocked)*
- **#954**: fix(guard): mask comparison '>' inside [[ ]], (( )) and $(( )) *(held: blocked)*
- **#958**: fix(guard): name a write idiom by the word a wrapper chain runs *(held: blocked)*
- **#961**: fix(guard): see a write idiom inside a ( ) subshell or { } brace group *(held: blocked)*
- **#964**: feat: confine curl/wget/dd/unzip/tar/rsync writes into main checkout *(held: blocked)*
- **#969**: fix(guard): name a write idiom by the word the segment runs *(held: blocked)*
- **#970**: fix(guard): segment the command after an opener left unclosed at end of input *(held: blocked)*
- **#979**: fix(guard): blank shell comments before the write-confinement scan *(held: blocked)*
- **#999**: fix(guard): classify a heredoc opened inside a command substitution by its own command word *(held: blocked)*
- **#1000**: fix(guard): mask heredoc prose so a quote cannot hide later writes *(held: blocked)*
- **#1003**: fix(guard): see >| clobber-override redirection as a write target *(held: blocked)*
- **#1004**: fix(guard): record an active span close that follows a backslash run *(held: blocked)*
- **#1011**: fix(guard): fail closed when the write-target scan fails *(held: blocked)*
- **#1013**: fix(guard): name a write idiom by the word bash executes, not the raw first token *(held: blocked)*
- **#1014**: fix(guard): fail closed on unresolved write targets under a checkout ancestor *(held: blocked)*
- **#1020**: fix(guard): end an ANSI-C string at its real close in the checkout and index lexers *(held: blocked)*
- **#1024**: fix(guard): redact a text-flag value only where bash reads the flag as a word *(held: blocked)*
- **#1031**: fix(guard): blank $( ) body comments before the write-confinement scan *(held: blocked)*
- **#1036**: fix(install): rewrite our absolute guard entry instead of deferring
- **#1039**: fix(guard): judge a zsh >! clobber redirection under both shells *(held: blocked)*
- **#1041**: fix(guard): track quotes when finding the end of a command substitution *(held: blocked)*
- **#1044**: fix(guard): decode an ANSI-C cd or git -C operand before the cwd probe *(held: blocked)*
- **#1046**: fix(guard): end a data-sink command at an unquoted shell comment *(held: blocked)*
- **#1051**: fix(guard): fail closed when the rm-target scan fails *(held: blocked)*
- **#1052**: fix(guard): track quoting per shell level in write-target masking *(held: blocked)*
- **#1060**: fix(guard): see write idioms behind ( ) and { } in the vendored guard
- **#1066**: fix(guard): judge all write targets, deny past a 500-record ceiling *(held: blocked)*
- **#1105**: fix: scope a commit's no-surface-change marker to the paths that commit changes
- **#1111**: fix(guard): keep sink output visible to the catastrophic scan when it reaches an executor without a pipe *(held: blocked)*

## Proposed

Issues carrying `loom:curated`.

- **#478**: Live-verify org-policy's absent/inaccessible heuristic against a real organization
- **#638**: Repo Skills: make Dependabot (with cooldown) the default provider again; Renovate becomes opt-in (2am#4351)
- **#880**: Linked install mode: reference implementation (install.sh --host / --link)
- **#906**: Two guard test suites fail on a clean checkout of main when run locally on macOS
- **#913**: guard: quoted-heredoc body stops being inert text when any command follows the terminator (primary-checkout-mutation false deny)
- **#915**: guard: run the controlled unattended-ask probe on Claude Code 2.1.336+ (headless sentinel hook)
- **#916**: guard: primary-checkout rule does not fire on a quoted git command word ("git" commit / 'git' commit are allowed in the primary checkout during an agent step)
- **#926**: Make install.sh, uninstall.sh, resync-installed.sh and version.sh immune to an exported CDPATH
- **#930**: guard: <> read-write redirection into the main checkout is not seen as a write (worktree confinement)
- **#933**: guard: {varname}-prefixed redirection ({fd}>f, {fd}>>f, {fd}<>f) is not seen as a write (worktree confinement)
- **#935**: guard: '>' glued to a write operand (<primary>>out, dst><primary>/log) hides the write in extract_write_targets()
- **#936**: guard: cp/mv -t DIR and --target-directory=DIR into the main checkout are not seen as writes (worktree confinement)
- **#938**: guard: option spellings creator_targets() still does not read for cp/mv/ln/install (abbreviated --t DIR, cp --sparse WHEN)
- **#940**: guard: >| clobber-override redirection into the main checkout is not seen as a write (worktree confinement)
- **#941**: guard: a write idiom behind a `(` or `{` token is not seen (`{ cp … <main>/x; }`, `( cp … <main>/x )`) (worktree confinement)
- **#942**: guard: an unclosed quoted '$(' keeps every later separator from splitting, hiding the write after it (`echo '$(' ; cp … <main>/x`) (worktree confinement)
- **#943**: guard: `>&word` with a file word writes the file but is treated as an fd dup (`echo hi>&<main>/x`, `exec>&<main>/x`) (worktree confinement)
- **#945**: guard: write idioms behind env/time/command/nice/nohup/builtin wrappers are not seen (`env cp … <main>/x`) (worktree confinement)
- **#946**: guard: common writing commands are outside the write-idiom list (`dd of=`, `wget -O`, `curl -o`, `rsync`, `tar -C`, `git -C`) (worktree confinement)
- **#947**: Vendored guard copy still misses a `>` glued to a write operand (port #935 the way #545 did, and upstream)
- **#948**: guard: a spaced `>` comparison inside `[[ ]]`, `(( ))` or `$(( ))` is read as a redirection (false worktree-write-confinement deny)
- **#949**: guard: `V=/x && cat > FILE <<'EOF'` leaves the heredoc body visible to the write scan (false worktree-write-confinement deny)
- **#952**: guard: a leading sudo with options hides the command from both scanners (sudo -n cp … <main>/x, sudo -n git reset --hard)
- **#953**: guard: a write idiom after a reserved word is not seen (then cp … <main>/x, ! cp …, do cp …, a case arm, a function body)
- **#955**: Vendored guard copy still misses a write idiom behind a `(` or `{` group token (port #941 the way #947 tracks #935, and upstream)
- **#956**: guard: echo/printf data-sink redaction blanks quoted write targets inside unquoted $(...) and <(...)/ >(...) (worktree confinement)
- **#957**: Guard: track the working directory after a literal cd in subshells and brace groups
- **#959**: guard: unparenthesized case arm ')' inside $(...) closes subst_depth() and mask_expr_gt() CMD frame early
- **#963**: guard: confine write-class git -C <primary> subcommands in the force-op scan (pull, merge, checkout, reset --hard, apply, stash pop)
- **#966**: guard: an escaped quote inside an ANSI-C $'…' string inverts the quote parity of the rest of the command — $'a\'' ; cp … <primary>/e.sh allows a write into the main checkout (worktree confinement)
- **#967**: guard: an escaped quote inside a single-quoted span INSIDE a live $( ) leaves the substitution open to the walk — echo "$(echo 'a\' ; cp … <primary>/x)" allows the write (worktree confinement)
- **#968**: Fix worktree write confinement after shell comments in interpreter-fed heredocs
- **#971**: install: preserve literal dollar signs when migrating absolute SessionStart hook paths
- **#974**: guard: an interpreter-fed heredoc inside a command substitution (V=$(bash <<'EOF') is classified as an inert sink, so a main-checkout write in its body allows
- **#976**: guard: an interpreter payload passed as an argument (eval "…", bash -c "…", sh -c "…") is invisible to the write scan, allowing a write into the main checkout (worktree confinement)
- **#977**: Profile and bound guard parse time for repeated unclosed substitutions
- **#980**: guard: a shell comment inside a $( ) body hides the write after it — x=$(echo hi # don't) then cp … <primary>/e.sh allows (worktree confinement)
- **#981**: guard: an apostrophe on a live line of an unquoted-delimiter data heredoc hides the write after it — cat <<EOF / It's $(date) / cp … <primary>/e.sh allows (worktree confinement)
- **#982**: guard: an active quoted span closed after an escaped backslash re-opens at its real close — `echo "$(id)\\" && cp … <primary>/e.sh; echo "z"` allows the write (worktree confinement)
- **#985**: guard: force-op scan does not see git inside compound commands (case arms, loops, subshells, function bodies, command substitutions)
- **#988**: guard: extract_write_targets() fails OPEN when its awk invocation fails (worktree confinement silently disabled)
- **#990**: guard: the Loom-ported lexers still end an ANSI-C string at its first escaped quote (primary-checkout mutation and the git index scan allow behind it)
- **#991**: guard: a write idiom whose command word is quoted, escaped or path-spelled is not seen ('cp' … <primary>/x, "cp", c''p, $'cp', \cp, /bin/cp) (worktree confinement)
- **#992**: guard: strip_literal_text() pairs a text flag quote with a quote belonging to an earlier-closed string, blanking a live cp from the write scan (worktree confinement)
- **#993**: guard: after cd into the primary checkout, a relative target with an unresolved component behind a leading .. is allowed on its known prefix (../$X/e.sh) (worktree confinement)
- **#996**: Enforce worktree write confinement for interpreter-fed heredocs after shell grammar prefixes and before closing parentheses
- **#1002**: guard: zsh clobber spellings `>!` and `>>!` into the main checkout are not seen as writes (worktree confinement)
- **#1005**: Guard worktree writes and lifecycle commands across shell comments and quoted substitutions
- **#1007**: guard: the git index scan finds the end of a $( … ) body without tracking quotes, so `x=$(y='a)' ; git read-tree HEAD)` is allowed
- **#1009**: guard: an ANSI-C `cd` or `git -C` operand is not decoded, so the primary-checkout guard drops the commit behind it (`cd $'ab' && git commit -m x` is allowed)
- **#1012**: guard: adjacent allow shapes found while fixing #991 (redirection at the command word, tab separator, brace expansion, assignment value with a space) (worktree confinement)
- **#1015**: guard: a cd inside a command substitution is not tracked, so a relative write after it is judged from the enclosing cwd (worktree confinement)
- **#1017**: guard: extract_write_targets output is truncated to 20 targets, so 20 harmless redirects hide a later write into the primary checkout (worktree confinement)
- **#1021**: guard: the --body cat-heredoc pre-pass masks a body that is then piped to a shell (catastrophic payload allowed)
- **#1022**: guard: a quote inside a shell comment opens an echo data span in strip_datasink_literals (comment-blind lexer, catastrophic payload allowed)
- **#1023**: guard: digit-delimited and other unrecognized heredoc openers hide the write after the body from worktree confinement (heredoc_delim_at)
- **#1025**: install: an absolute spelling of our own guard-destructive.sh is deferred to as another tool's guard
- **#1026**: guard-destructive: the rm-target scanner's exit status is discarded behind `| head -20` (the repo#988 pattern)
- **#1028**: guard: an apostrophe inside a nested double-quoted string of a closed "$( )" leaves the rest of the command inside single quotes for mask_ws() — echo "$(echo "it's")" ; cp … <primary>/e.sh allows the write (worktree confinement)
- **#1030**: guard: an interpreter-fed heredoc is still masked behind a process substitution, a redirection-first word, a mid-word ")" or coproc (found while fixing #996)
- **#1034**: guard: allow shapes adjacent to the #1012 command-position fix (glued redirect on an assignment word, array assignment prefix, brace in operand position, wrapper after a blank-bearing assignment) (worktree confinement)
- **#1038**: guard: a flag assembled by command substitution hides a catastrophic rm and a force push from the text scans
- **#1040**: guard: the $( … ) body ends at a case-pattern ")" and the rest of the body is hidden inside double quotes, so echo "$(case $x in *) git read-tree HEAD ;; esac)" is allowed
- **#1043**: guard: primary-checkout mutation allows `cd -L <dir> && git commit` and `cd -P <dir> && git commit` (a cd option is read as the directory)
- **#1045**: guard: the lifecycle check misses a sudo behind env assignments and a process-substitution body
- **#1048**: guard: a separator inside a double-quoted string that carries a substitution becomes a command boundary, so a later relative write false-denies with unknown-cwd — echo "$(date) ; x" ; echo y > out.log
- **#1049**: guard: a quoted write target whose substitution holds a nested double-quoted string false-denies from the main checkout — echo x > "/tmp/a $(echo "it's") b"
- **#1054**: Guard relative writes using the parent directory after subshells and the caller directory for functions
- **#1059**: guard: six rows of the vendored guard's own test suite fail on main, so the suite cannot show a regression
- **#1061**: guard: primary-checkout mutation allows `cd <worktree> </missing; git commit` (a failed redirection open skips the cd, the scan still adopts its directory)
- **#1064**: guard: an unquoted ")" inside a braced parameter expansion ends the $( … ) body, so echo "$(echo ${y//)/} ; git read-tree HEAD)" is allowed
- **#1069**: guard: canonical guard redacts echo data piped into a non-shell executor (ssh, sudo -s, docker run -i, su, script, rlwrap)
- **#1072**: guard: primary-checkout mutation allows `cd <missing-dir>; git commit` (a failed cd leaves the shell in the primary checkout, the scan adopts the missing directory and drops the record)
- **#1074**: guard: write-confinement allows `cd <worktree> -L; touch x` from outside the worktree (trailing cd option skipped)
- **#1075**: guard: quoted command word containing whitespace inverts quote parity in strip_datasink_literals (worktree confinement)
- **#1076**: guard: the force-op scan asks with unknown-cwd after a quoted string holding a separator and a substitution — cd <outside> ; echo "$(date) ; x" ; git reset --hard
- **#1078**: Guard: preserve the absolute write target when a quoted parameter default contains nested quotes
- **#1080**: guard: a backslash-continued heredoc opener line has its continuation masked as body, hiding the write on it (found while fixing #1023)
- **#1088**: guard: preserve the working directory of a process substitution when later command text resembles an internal marker
- **#1090**: guard: primary-checkout mutation allows a commit after `cd "$VAR"` when $VAR expands empty (the cd succeeds without moving; the scan keeps an unresolved path text instead of failing closed)
- **#1091**: check-installed-surface-version-bump: a one-commit no-surface-change marker exempts a whole PR, and a bump colliding with an already-released version is a silent no-op
- **#1094**: guard: quoted echo data routed to an executor by process substitution or a file is still redacted
- **#1098**: Keep worktree write scanning accurate across shell comments and heredocs
- **#1099**: guard-destructive: a cp/mv destination cut by a space inside an unquoted expansion is judged by its trailing fragment
- **#1103**: guard: the catastrophic anchor misses a command-substitution opener, so `echo $(gh repo delete …)` and the backtick form are allowed
- **#1107**: Vendored loom 'never hand-bump VERSION' guidance contradicts this repo's required PR-side bump
- **#1108**: guard: a line continuation inside a redirection operator hides the write target (echo hi>\<newline><primary>/evil.sh allows) (worktree confinement)
- **#1109**: guard: an empty operand hides a sed -i write target — sed -i "" "<primary>/plain.txt" allows the write (worktree confinement)
- **#1113**: guard: an interpreter named on a backslash-continued heredoc opener line is not seen, so its live body is masked (cat <<EOF \ / | bash / echo x > <primary>/e.sh allows) (worktree confinement)
- **#1114**: guard: the SQL DDL heredoc pass masks a backslash-continued opener line, hiding a client named on the continuation (cat <<EOF \ / && mysql -e … allows)
- **#1115**: Fix heredoc body boundaries after multiline quoted openers in the Bash guard
- **#1120**: guard (vendored copy): --body cat-heredoc pre-pass masks a body piped to a shell — same gap as #1021 in .loom/hooks/guard-destructive-generic.sh

## Proposed (Architect / Hermit)

_None._

## Epics

_None._

## Backlog Balance

| Bucket | Count |
|------|-------|
| Operator merge-risk holds | 29 |
| Very important | 1 |
| Important | 13 |
| Ready (`loom:issue`, net of holds/building/open-linked-PRs) | 4 |
| In Progress (`loom:building`) | 71 |
| Held, no other bucket | 21 |
| PRs awaiting review | 21 |
| Approved PRs awaiting merge | 33 |
| Curated | 92 |
| Architect / Hermit proposals | 0 |
| Active epics | 0 |
<!-- guide:plan-body:end -->
