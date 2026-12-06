#!/usr/bin/env bash
# Regression suite for the ports into .loom/hooks/guard-destructive-generic.sh
# (Loom's vendored fallback guard). It began with the echo/printf data-sink
# redaction (issue #305, porting the #53 fix) and grew one section per port.
#
# Usage: ./.loom/hooks/tests/test-guard-destructive-generic.sh
#
# guard-destructive-generic.sh is a VENDORED fallback copy of Repo Skills'
# canonical hooks/repo/guard-destructive.sh (see that file's own header:
# "DO NOT hand-edit generic pattern behavior here — send fixes upstream").
# Before #305 it had NO dedicated test file at all in .loom/hooks/tests/
# (only test-guard-background-subagents.sh, test-guard-loom-workspace.sh,
# test-guard-worktree-paths.sh, test-methodology-inject.sh, and
# test-skill-router.sh existed here). #305 fixed an echo/printf false
# positive by porting the canonical guard's #53 fix — since Loom's dispatcher
# (.loom/hooks/guard-destructive.sh) cannot yet select the canonical guard in
# a repo like this one (probe (c), #5916, is permanently inert), every session
# that falls back to THIS file needs the fix too. A resync later re-vendored
# the file over that port; the copy now reaches the same verdict through its
# own #6068 echo/printf masking plus the inert-pipe carve-out (issue #1059).
#
# Each section mirrors the matching rows of hooks/repo/tests/
# test-guard-destructive.sh (the canonical guard's own suite) for ONE port —
# never a full port of that suite's ~1400+ cases. The two guards are also
# compared verdict by verdict by commands/repo/tests/test-guard-equivalence.sh.
#
# Covered here:
#   (a) the exact `rm -rf /` inside quoted echo JSON data -> allow (the #305
#       repro: a guard self-test payload piped into a guard script), the
#       inert-pipe carve-out that restores it, and that carve-out's floor
#   (b) a real, un-quoted-as-data destructive command -> still denied
#   (c) `echo '<payload>' | sh` (data piped into a shell that would execute
#       it) -> still denied (the pipe-destination rule)
#   (d) a quoted redirect target after echo/printf -> still confined
#       correctly by Bash-tool write confinement (the `redir` flag /
#       repo#197 case — the redaction must never blind write-target
#       extraction to a real destination path)
#   (e) heredoc-wrapped `--body "$(cat <<'EOF' … EOF)"` values that quote an
#       example command (Loom #317 / PR #322) -> allow, and the nested
#       `$(…)`/backtick floor -> still denied
#   (f) a bare `>`/`<` comparison inside a python/perl/ruby/node heredoc is
#       not a redirection (repo#331 / PR #374), and a write-mode marker in
#       that body is still confined
#   ...plus later ports into this pinned copy (qsplit's single-quote fix
#   #447, the group-token write idioms repo#941, the `-f`-loaded awk program
#   Loom #16766), each in its own section below.
#
# Every section of this file pins a PORT into the copy above, so the suite is
# the regression net for exactly the failure that shaped it: a resync once
# re-vendored the file over three of those ports (issue #1059 -- the #305,
# #317 and #331 sections went red for four months because nothing ran them).
# hooks/repo/tests/run.sh now delegates this suite, so a reverted port turns
# `pnpm test` red on both CI jobs instead of waiting for someone to run the
# file by hand. The summary therefore ends with the runner's standard
# Total/Passed/Failed block (its `suite_count` reads those lines); the
# `N/M passed` line and the exit status are kept for standalone use.
#
# The hook under test is the canonical source at .loom/hooks/ (there is no
# defaults/ mirror for this file — it is the Repo-Skills-vendored fallback
# guard itself, see its own header comment), copied into an isolated temp
# git tree so write-confinement's real-filesystem worktree checks
# (.loom-managed sentinel, git worktree) resolve there instead of against
# this actual repo checkout. Exit 0 = all pass, 1 = fail.

set -euo pipefail

# --- Ambient guard-env neutralization (mirrors the #134 block in
# hooks/repo/tests/test-guard-destructive.sh) --------------------------------
# A Loom-dispatched session exports LOOM_FORCE_SCOPE, LOOM_WORKTREE_PATH,
# LOOM_ROLE ... into every shell it spawns, and under run.sh this suite
# inherits whatever the CI job provides. Those are exactly the toggles the
# no-env rows below exercise the DEFAULT for, so an ambient value would
# silently redefine "default" without a line of this file changing. Unset
# every toggle this guard reads, so a verdict never depends on the calling
# shell. A row that needs a non-default value (assert_deny_tag's decision
# log) still sets it explicitly on the guard's own command line.
for _guard_env_var in \
    LOOM_GUARD_READONLY_FASTPATH LOOM_GUARD_SQL LOOM_GUARD_CLOUD \
    LOOM_GUARD_REVERSIBLE_GH LOOM_GUARD_DECISION_LOG \
    LOOM_GUARD_DECISION_LOG_FILE LOOM_RM_SCOPE LOOM_FORCE_SCOPE \
    LOOM_DEFAULT_BRANCH LOOM_GUARD_STASH_SCOPE LOOM_GUARD_CARGO_CLEAN \
    LOOM_GUARD_SCRATCH_ROOT LOOM_GUARD_WORKTREE_ISOLATION \
    LOOM_WORKTREE_ROOT LOOM_WORKTREE_PATH LOOM_ROLE; do
    unset "$_guard_env_var"
done
unset _guard_env_var CARGO_TARGET_DIR

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
SRC_HOOK="$REPO_ROOT/.loom/hooks/guard-destructive-generic.sh"

PASS=0
FAIL=0
TOTAL=0

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

TMPROOT="$(mktemp -d)"
trap 'rm -rf "$TMPROOT"' EXIT
git -C "$TMPROOT" init -q
git -C "$TMPROOT" -c user.email=test@example.com -c user.name=test \
    commit -q --allow-empty -m init
mkdir -p "$TMPROOT/.loom/hooks"
cp "$SRC_HOOK" "$TMPROOT/.loom/hooks/guard-destructive-generic.sh"
chmod +x "$TMPROOT/.loom/hooks/guard-destructive-generic.sh"
HOOK="$TMPROOT/.loom/hooks/guard-destructive-generic.sh"

pass() { PASS=$((PASS + 1)); TOTAL=$((TOTAL + 1)); printf "${GREEN}PASS${NC} %s\n" "$1"; }
fail() { FAIL=$((FAIL + 1)); TOTAL=$((TOTAL + 1)); printf "${RED}FAIL${NC} %s\n" "$1"; }

# Build the real PreToolUse JSON shape Claude Code hands a Bash PreToolUse
# hook (matches hooks/repo/tests/test-guard-destructive.sh's make_input()).
make_input() {
    local cmd="$1" cwd="${2:-$TMPROOT}"
    jq -n --arg cmd "$cmd" --arg cwd "$cwd" '{
        tool_name: "Bash",
        tool_input: { command: $cmd },
        cwd: $cwd
    }'
}

run_hook() {
    local cmd="$1" cwd="${2:-$TMPROOT}"
    local exit_code=0 output
    output=$(make_input "$cmd" "$cwd" | "$HOOK" 2>&1) || exit_code=$?
    printf '%s|%s' "$exit_code" "$output"
}

assert_allow() {
    local desc="$1" cmd="$2" cwd="${3:-$TMPROOT}"
    local result code out
    result=$(run_hook "$cmd" "$cwd")
    code="${result%%|*}"; out="${result#*|}"
    if [[ "$code" == "0" ]] && ! echo "$out" | jq -e '.hookSpecificOutput.permissionDecision' >/dev/null 2>&1; then
        pass "$desc"
    else
        fail "$desc (expected allow: exit 0 + no decision, got exit=$code output=$out)"
    fi
}

assert_deny() {
    local desc="$1" cmd="$2" cwd="${3:-$TMPROOT}"
    local result out
    result=$(run_hook "$cmd" "$cwd")
    out="${result#*|}"
    if echo "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        pass "$desc"
    else
        fail "$desc (expected deny, got: $out)"
    fi
}

echo ""
echo "=== guard-destructive-generic.sh: echo/printf data-sink redaction (#305, ports #53) ==="
echo ""

# Danger phrase assembled at runtime so this file's own Bash-tool invocation
# is never itself flagged by the guard governing THIS session (mirrors
# hooks/repo/tests/test-guard-destructive.sh's _DS_DANGER convention).
_DS_DANGER="rm -r""f /"

# (a) The confirmed #305 repro: a JSON self-test payload piped into a guard
# script. The dangerous command appears ONLY as single-quoted JSON DATA to
# echo, and the pipe target is not a shell, so it must be ALLOWED.
assert_allow "(a) #305/#53: echo JSON self-test payload piped into a guard script is allowed" \
    "$(printf 'echo %s%s%s | .loom/hooks/guard-destructive-generic.sh' \
        "'" '{"tool_name":"Bash","tool_input":{"command":"'"$_DS_DANGER"'"}}' "'")"

assert_allow "(a) #53: single-quoted danger as a plain echo argument is allowed" \
    "echo '$_DS_DANGER'"

assert_allow "(a) #53: double-quoted danger as a plain echo argument is allowed" \
    "echo \"$_DS_DANGER\""

assert_allow "(a) #53: printf is a data sink too" \
    "printf '%s' '$_DS_DANGER'"

# Ask-tier mirror: an ask-phrase quoted as echo data must not false-ask.
assert_allow "(a) #53 ask-tier: echo mentioning 'kubectl delete' does not false-ask" \
    "echo 'to clean up, run kubectl delete deployment foo'"

# (b) SAFETY FLOOR: a real, un-quoted-as-data destructive command must still
# deny — the redaction must never widen a deny into an allow.
assert_deny "(b) safety: a bare dangerous command still denies" \
    "$_DS_DANGER"

assert_deny "(b) safety: echo \"\$(<danger>)\" command substitution still denies" \
    "echo \"\$($_DS_DANGER)\""

assert_deny "(b) safety: echo with backtick substitution still denies" \
    "echo \"\`$_DS_DANGER\`\""

assert_deny "(b) safety: bash -c '<danger>' still denies (not a data sink)" \
    "bash -c '$_DS_DANGER'"

assert_deny "(b) safety: sh -c '<danger>' still denies (not a data sink)" \
    "sh -c '$_DS_DANGER'"

assert_deny "(b) safety: echo 'ok' | tee f ; <danger> still denies (separate segment)" \
    "echo 'ok' | tee f ; $_DS_DANGER"

# (c) Data PIPED into a shell that would execute it must still deny: the
# command_has_shell_segment() gate skips the redaction so the raw scan sees it.
assert_deny "(c) safety: echo '<danger>' | sh still denies (piped to shell)" \
    "echo '$_DS_DANGER' | sh"

assert_deny "(c) safety: echo '<danger>' | bash still denies (piped to shell)" \
    "echo '$_DS_DANGER' | bash"

assert_deny "(c) safety: printf '<danger>' | sh still denies (piped to shell)" \
    "printf '%s' '$_DS_DANGER' | sh"

# --- INERT PIPE TARGETS (issue #1059). The copy's #6068 pipe-destination rule
# fails closed on ANY `|`, which re-exposed the #305 repro above after a
# resync re-vendored the file over the #309 port. A pipe is now carved out of
# that rule when EVERY segment of the command is led by a sink that never
# executes its standard input (dsink_pipe_inert() in the guard). The first
# row is the same repro through the plainest inert sink.
assert_allow "(a) #305: echo JSON self-test payload piped into cat is allowed (inert sink)" \
    "$(printf 'echo %s%s%s | cat' \
        "'" '{"tool_name":"Bash","tool_input":{"command":"'"$_DS_DANGER"'"}}' "'")"

assert_allow "(a) #305: single-quoted danger piped into tee is allowed (inert sink)" \
    "echo '$_DS_DANGER' | tee out.txt"

# --- SAFETY FLOOR of the carve-out: it is STRICTER than the canonical guard's
# shell-segment gate, which redacts for every non-shell pipe target. One
# non-allowlisted command word anywhere in the command -- a shell later in
# the pipeline, a program that runs its input, an unrelated command -- keeps
# the whole span visible to the raw scan.
assert_deny "(a) safety: echo '<danger>' | cat | sh still denies (a shell later in the pipeline)" \
    "echo '$_DS_DANGER' | cat | sh"

assert_deny "(a) safety: echo '<danger>' | xargs still denies (xargs runs its input)" \
    "echo '$_DS_DANGER' | xargs"

assert_deny "(a) safety: echo '<danger>' | ssh myhost still denies (the remote shell runs it)" \
    "echo '$_DS_DANGER' | ssh myhost"

assert_deny "(a) safety: echo '<danger>' | sudo -s still denies (a root shell reads stdin)" \
    "echo '$_DS_DANGER' | sudo -s"

assert_deny "(a) safety: echo '<danger>' | cat; ls still denies (a non-inert segment anywhere)" \
    "echo '$_DS_DANGER' | cat; ls"

echo ""
echo "=== (d) write confinement / repo#197: quoted redirect target after echo/printf ==="
echo ""

# The `redir` flag inside strip_datasink_literals() must keep a quoted
# redirect TARGET visible after echo/printf, even though the preceding quoted
# echo/printf ARGUMENT is redacted — otherwise Bash-tool write confinement
# goes blind to a real destination path and a write into the main checkout
# from a builder worktree silently falls through from deny to allow.
#
# Fixture: a throwaway git repo with a REAL linked worktree at the default
# worktree.sh layout (<repo>/.loom/worktrees/issue-N) carrying the
# `.loom-managed` sentinel, mirroring
# hooks/repo/tests/test-guard-destructive.sh's make_wt_confinement_repo().
make_wt_confinement_repo() {
    local main wt branch
    main=$(mktemp -d 2>/dev/null)
    git -C "$main" init -q >/dev/null 2>&1
    git -C "$main" -c user.email=test@example.com -c user.name=test \
        commit -q --allow-empty -m init >/dev/null 2>&1
    mkdir -p "$main/.loom/worktrees"
    wt="$main/.loom/worktrees/issue-1"
    branch="wtc-$(basename "$main")"
    git -C "$main" worktree add -q -b "$branch" "$wt" >/dev/null 2>&1
    touch "$wt/.loom-managed"
    printf '%s %s' "$main" "$wt"
}

# shellcheck disable=SC2046 # main/wt are mktemp paths, never contain IFS chars
read -r WTC_MAIN WTC_WT <<< "$(make_wt_confinement_repo)"

assert_deny "(d) repo#197: quoted echo arg + quoted redirect target into main checkout still denies" \
    "echo \"hi\" > \"$WTC_MAIN/evil.sh\"" "$WTC_WT"

assert_deny "(d) repo#197: quoted printf arg + quoted redirect target into main checkout still denies" \
    "printf '%s' \"hi\" > \"$WTC_MAIN/evil.sh\"" "$WTC_WT"

# Control: the identical write, but landing inside the acting worktree
# itself, is allowed — the redir gate does not widen denial beyond real
# out-of-tree writes.
assert_allow "(d) repo#197: quoted echo arg + quoted redirect target inside the worktree itself is allowed" \
    "echo \"hi\" > \"$WTC_WT/scratch.txt\"" "$WTC_WT"

git -C "$WTC_MAIN" worktree remove --force "$WTC_WT" >/dev/null 2>&1 || true
rm -rf "$WTC_MAIN"

echo ""
echo "=== (e) heredoc-wrapped --body values quoting an example command (Loom issue #317) ==="
echo ""

# This repo's own recommended commit-message/PR-comment convention is
# `--body "$(cat <<'EOF' ... EOF)"` -- a QUOTED-delimiter heredoc, so no
# expansion happens inside the body. Because the whole value necessarily
# contains a literal `$(`, strip_literal_text()'s pre-existing `$(`-floor used
# to leave it completely un-redacted, re-exposing any documented
# dangerous-command example inside the heredoc body to the raw
# catastrophic/ASK scans. mask_flag_cat_heredocs() masks ONLY the body of this
# one provably-inert shape before the flag-value redaction runs.

# Danger phrases assembled at runtime so this file's own Bash-tool invocation
# is never itself flagged by the guard governing this session.
_HD_DANGER="rm -r""f /"
_HD_PB=main
_HD_FORCE="git push --force origin $_HD_PB"

# The exact issue #317 repro: a `gh pr comment` --body built with the quoted-
# delimiter heredoc idiom, whose body merely documents/quotes a dangerous
# command as fixture/example text.
assert_allow "(e) #317: gh pr comment --body heredoc quoting a dangerous-rm example is allowed" \
    "$(printf 'gh pr comment 315 --body "$(cat <<'"'"'EOF'"'"'\nfixture asserts %s is denied\nEOF\n)"' "$_HD_DANGER")"

assert_allow "(e) #317: gh pr comment --body heredoc quoting a force-push example is allowed" \
    "$(printf 'gh pr comment 315 --body "$(cat <<'"'"'EOF'"'"'\ndo not run %s\nEOF\n)"' "$_HD_FORCE")"

# The `<<-` (dash) form, and a git commit -m using the same convention.
assert_allow "(e) #317: git commit -m heredoc (<<- dash form) quoting a danger example is allowed" \
    "$(printf 'git commit -m "$(cat <<-'"'"'EOF'"'"'\n\tfixture asserts %s is denied\n\tEOF\n)"' "$_HD_DANGER")"

# --- SAFETY FLOOR: a --body value whose $(...) is NOT a quoted-delimiter
# heredoc `cat` -- real command-substitution smuggling -- must still
# hard-deny, UNMODIFIED.
assert_deny "(e) #317 safety: --body \"text \$(danger) more\" (non-heredoc \$(...)) still denies" \
    "gh issue comment 1 --body \"text \$($_HD_DANGER) more\""

# --- SAFETY FLOOR: a heredoc body that ITSELF carries a real $(...)/backtick
# substitution must still hard-deny -- proves the fix does not widen the
# exclusion past the provably-inert heredoc-cat shape (per shell semantics a
# single-quoted heredoc delimiter does NOT expand $()/backticks in the body,
# so this nested payload never actually executes -- but the guard still
# denies it as a deliberately conservative floor).
assert_deny "(e) #317 safety: heredoc body nesting a real \$(danger) substitution still denies" \
    "$(printf 'gh pr comment 315 --body "$(cat <<'"'"'EOF'"'"'\n$(%s)\nEOF\n)"' "$_HD_DANGER")"

assert_deny "(e) #317 safety: heredoc body nesting a backtick substitution still denies" \
    "$(printf 'gh pr comment 315 --body "$(cat <<'"'"'EOF'"'"'\n\`%s\`\nEOF\n)"' "$_HD_DANGER")"

# --- SAFETY FLOOR: an UNQUOTED heredoc delimiter really is expanded by the
# shell, so it must NOT be treated as inert -- pre-existing behavior,
# unchanged by this fix.
assert_deny "(e) #317 safety: unquoted heredoc delimiter (\$(cat <<EOF ... EOF)) still denies" \
    "$(printf 'gh pr comment 315 --body "$(cat <<EOF\n%s\nEOF\n)"' "$_HD_DANGER")"

# --- SAFETY FLOOR: a real command chained after the heredoc but still INSIDE
# the $(...) substitution genuinely executes, so it must not be masked away.
assert_deny "(e) #317 safety: a real command chained after the heredoc inside \$(...) still denies" \
    "$(printf 'gh pr comment 315 --body "$(cat <<'"'"'EOF'"'"'\nharmless prose\nEOF\n%s\n)"' "$_HD_DANGER")"

echo ""
echo "=== (f) structured-interpreter heredoc bodies (repo#331 -> repo#371 vendored port) ==="
echo ""

# repo#331's fix (interpreter_opener_kind() / structured_body_has_write_marker())
# landed only in the canonical hooks/repo/guard-destructive.sh; repo#371 ports
# it here so this vendored fallback stops misreading a bare Python/Perl/Ruby/
# JS `>`/`<` comparison inside an interpreter-fed heredoc as a shell redirect.
# Mirrors the equivalent "worktree-write-confinement: structured-interpreter
# heredoc bodies (repo#331)" section in
# hooks/repo/tests/test-guard-destructive.sh (a narrow subset, consistent with
# this file's own deliberately-narrow scope described in the header above).
read -r WTC331_MAIN WTC331_WT <<< "$(make_wt_confinement_repo)"

# ---- False-positive regression: the exact reported repro must now allow ----
WTC331_BARE_GT_CMD=$(cat <<'WTC331_OUTER_EOF'
python3 - <<'PYEOF'
depth = 3
i = 0
while depth > 0 and i < 10:
    depth -= 1
    i += 1
print(depth)
PYEOF
WTC331_OUTER_EOF
)
assert_allow "(f) #331: bare '>'/'<' comparison operators inside a python heredoc are not a redirection" \
    "$WTC331_BARE_GT_CMD" "$WTC331_MAIN"

# ---- Safety floor: a heredoc body that DOES perform a write-mode operation
# ---- still denies.
WTC331_OPEN_W_CMD=$(cat <<'WTC331_OUTER_EOF'
python3 - <<'PYEOF'
f = open("evil.py", "w")
f.write("pwned")
PYEOF
WTC331_OUTER_EOF
)
assert_deny "(f) #331 safety floor: python heredoc with explicit write-mode open(f, \"w\") still denies" \
    "$WTC331_OPEN_W_CMD" "$WTC331_MAIN"

# Regression guard for the marker itself: a comma-free, DEFAULT (read) mode
# `open(...)` whose filename happens to start with a mode letter ("w"/"a"/"x")
# must NOT be misread as a write-mode marker.
WTC331_OPEN_READ_CMD=$(cat <<'WTC331_OUTER_EOF'
python3 - <<'PYEOF'
data = open("write_report.txt").read()
print(len(data))
PYEOF
WTC331_OUTER_EOF
)
assert_allow "(f) #331 regression: default-mode open() of a filename starting with a mode letter stays allowed" \
    "$WTC331_OPEN_READ_CMD" "$WTC331_MAIN"

WTC331_OS_REMOVE_CMD=$(cat <<'WTC331_OUTER_EOF'
python3 - <<'PYEOF'
import os
os.remove("evil.py")
PYEOF
WTC331_OUTER_EOF
)
assert_deny "(f) #331 safety floor: python heredoc with os.remove(...) still denies" \
    "$WTC331_OS_REMOVE_CMD" "$WTC331_MAIN"

WTC331_PERL_UNLINK_CMD=$(cat <<'WTC331_OUTER_EOF'
perl - <<'PYEOF'
unlink("evil.txt");
PYEOF
WTC331_OUTER_EOF
)
assert_deny "(f) #331 safety floor: perl heredoc with bare unlink(...) still denies (no dotted stdlib namespace to qualify it)" \
    "$WTC331_PERL_UNLINK_CMD" "$WTC331_MAIN"

# A genuine shell `>`/`>>` redirection at the outer, heredoc-CONSUMING shell
# level (bash-fed, not structured) still denies -- pre-existing #5351
# coverage, unaffected by this change (interpreter_opener_kind() classifies
# bash/sh/zsh/dash/ksh as "shell", not "structured").
WTC331_BASH_REDIRECT_CMD=$(cat <<'WTC331_OUTER_EOF'
bash <<'PYEOF'
echo pwned > evil.sh
PYEOF
WTC331_OUTER_EOF
)
assert_deny "(f) #331: genuine bash-fed heredoc redirection into the main checkout still denies" \
    "$WTC331_BASH_REDIRECT_CMD" "$WTC331_MAIN"

# Issue #1059: the rows below pin the write-marker branch as it stands in
# Loom's defaults/ copy (forward-ported there with repo#722 for Loom #16442),
# which this pinned copy lags. The marker scan is not keyed to the delimiter,
# and a structured token never shadows a later shell.
WTC331_RMTREE_CMD=$(cat <<'WTC331_OUTER_EOF'
python3 - <<'PYEOF'
import shutil
shutil.rmtree("build")
PYEOF
WTC331_OUTER_EOF
)
assert_deny "(f) #331 safety floor: python heredoc with shutil.rmtree(...) still denies" \
    "$WTC331_RMTREE_CMD" "$WTC331_MAIN"

WTC331_UNQ_OPEN_W_CMD=$(cat <<'WTC331_OUTER_EOF'
python3 - <<PYEOF
open("evil.py", "w")
PYEOF
WTC331_OUTER_EOF
)
assert_deny "(f) #331 safety floor: unquoted-delimiter python heredoc with explicit write-mode open(...) still denies" \
    "$WTC331_UNQ_OPEN_W_CMD" "$WTC331_MAIN"

WTC331_LATER_SHELL_CMD=$(cat <<'WTC331_OUTER_EOF'
python3 -c pass; bash <<'PYEOF'
echo pwned > evil.sh
PYEOF
WTC331_OUTER_EOF
)
assert_deny "(f) #331: a shell that follows a python token on the opener line still owns the heredoc -- its redirection into the main checkout denies" \
    "$WTC331_LATER_SHELL_CMD" "$WTC331_MAIN"

# The opaque target stands for the cwd: run from the managed worktree itself,
# the same write-marker heredoc is allowed, so the deny never widens past the
# main-checkout confinement rule it stands in for.
assert_allow "(f) #331: write-marker python heredoc run from the worktree itself is allowed" \
    "$WTC331_OPEN_W_CMD" "$WTC331_WT"

git -C "$WTC331_MAIN" worktree remove --force "$WTC331_WT" >/dev/null 2>&1 || true
if [[ -n "$WTC331_MAIN" && "$WTC331_MAIN" != "/" && -d "$WTC331_MAIN" ]]; then
    rm -rf "$WTC331_MAIN"
fi

echo ""
echo "=== qsplit(): single-quoted spans are inert at the top level (#447, ports #443/#450/#453) ==="
echo ""

# HEADER CONTRACT. qsplit() used to keep separators ACTIVE inside ANY quoted
# span whose text merely contained a dollar-paren or backtick -- including
# SINGLE-quoted spans, where bash performs no expansion at all. A literal `;`
# in quoted DATA leaked out as a phantom top-level boundary and the tail was
# classified as a real command (false deny of `ssh h '...; rm ...'` and
# `echo '...; rm ...'`). Single-quoted spans reached at the TOP LEVEL are now
# always inert. The fix is NOT the bare `qc == SQ || ...` one-liner: that
# regresses on #450 (apostrophe inside a still-open live DQ span) and #453
# (a nested-substitution DQ close mistaken for the outer close), so qsplit()
# tracks where the widest active span REALLY ends (`actend`, depth-aware, the
# analogue of the canonical acn/trusted_close()) and the SQ term is gated on
# `i > actend`. DQ and unquoted spans keep the #113 separator-active floor.
#
# Danger phrases assembled at runtime so this file never contains the literal
# string a naive scan of the harness's own Bash call would flag.
_Q447_RM="rm -r""f /dev/shm/orphaned-build-dir"   # outside-repo absolute path
_Q447_RM_ETC="rm -r""f /etc/orphaned-build-dir"
_Q447_RMVAR="rm -r""f \"\$TMPDIR\""
_Q447_HALT="ha""lt"
_Q447_BT='`mktemp -d`'

assert_shell_accepts() {
    local desc="$1" cmd="$2"
    if bash -n <<<"$cmd" 2>/dev/null; then pass "$desc"; else fail "$desc (bash -n rejected it)"; fi
}

# 1. deny -> allow: the issue repro shapes.
assert_allow "#447: ssh with a single-quoted mktemp+rm remote payload is allowed" \
    "ssh myhost 'TMPDIR=\$(mktemp -d); $_Q447_RMVAR'"
assert_allow "#447: ssh with a single-quoted \$( ) then a literal-path rm is allowed" \
    "ssh myhost 'X=\$(true); $_Q447_RM'"
assert_allow "#447: ssh with a single-quoted backtick then a literal-path rm is allowed" \
    "ssh myhost 'X=$_Q447_BT; $_Q447_RM'"
assert_allow "#447: single-quoted \$( ) then an rm inside a plain echo argument is allowed" \
    "echo 'X=\$(true); $_Q447_RM'"
assert_allow "#447: single-quoted \$( ) then a &&-separated rm is allowed" \
    "echo 'X=\$(true) && $_Q447_RM'"
assert_allow "#447: single-quoted \$( ) then a ;-separated lifecycle word in a grep pattern is allowed" \
    "grep -E 'X=\$(true); $_Q447_HALT ' file"

# 2. CONTROLS (#113 floor): DQ and unquoted substitution smuggling still denies.
assert_deny "#447 control: DOUBLE-quoted \$( ) then a ;-separated rm still denies" \
    "echo \"X=\$(true); $_Q447_RM\""
assert_deny "#447 control: DOUBLE-quoted backtick then a ;-separated rm still denies" \
    "echo \"X=$_Q447_BT; $_Q447_RM\""
assert_deny "#447 control: UNQUOTED \$( ) then a ;-separated rm still denies" \
    "echo X=\$(true); $_Q447_RM"
assert_deny "#447 control: single-quoted span closes before a REAL ;-separated rm denies" \
    "echo 'X=\$(true)' ; $_Q447_RM"
assert_deny "#447 control: single-quoted span closes before a REAL ;-separated lifecycle word denies" \
    "echo 'X=\$(true)' ; $_Q447_HALT"

# 3. #450: apostrophes inside a still-open LIVE double-quoted span are literal
#    text; the substitution between them really executes. Must still deny.
_Q447_A="echo \"don't \$(true; $_Q447_RM) won't\""
assert_shell_accepts "#447/#450: flat shape is parseable (so the deny matters)" "$_Q447_A"
assert_deny "#447/#450: apostrophes inside a live DQ span do not make the \$( ) inert" "$_Q447_A"

# 4. #453: a DQ nested one substitution level deeper is a PHANTOM close; the
#    bare `qc == SQ ||` one-liner allowed all three of these.
_Q447_NA="echo \"x \$(echo \"y'z \$(true; $_Q447_RM) w'v\") q\""
_Q447_NB="echo \"\$(echo \"a'b \$(true; $_Q447_RM) c'd\")\""
_Q447_NC="echo \"\$(cat \"f'g \$(true; $_Q447_RM_ETC) h'i\")\""
assert_shell_accepts "#447/#453: nested shape A is parseable" "$_Q447_NA"
assert_deny "#447/#453: nested shape A (leading text before nested \$( )) denies" "$_Q447_NA"
assert_shell_accepts "#447/#453: nested shape B is parseable" "$_Q447_NB"
assert_deny "#447/#453: nested shape B (substitution opens the span) denies" "$_Q447_NB"
assert_shell_accepts "#447/#453: nested shape C is parseable" "$_Q447_NC"
assert_deny "#447/#453: nested shape C (/etc target, cat inner command) denies" "$_Q447_NC"

echo ""
echo "=== write idiom behind a ( ) / { } group token (repo#941 -> vendored port, repo#955) ==="
echo ""

# qsplit() splits a command on `; | &` only, so the command that OPENS a
# `( ... )` subshell or a `{ ... }` brace group begins its segment with the
# opener of the group -- `{ cp ...`, `( cp ...`, `(cp ...` glued -- and every
# command-word-keyed idiom loop in extract_write_targets() (tee / sed -i / cp /
# mv / mkdir) matches on toks[1]. No idiom fired, so every grouped write below
# was ALLOWED from a worktree cwd while bash performed the write into the main
# checkout. The canonical guard peels the opener off the head of the segment
# before the assignment scan and takes the closer off the token stream after
# the split (repo#941, 2AMLogic/repo#961); this section pins the port into the
# vendored copy (repo#955).
#
# Every DENY row is checked on its REASON as well: the confinement tier names
# the resolved destination, so a deny that fires on a mangled operand -- a
# paren, a `)>log` glue -- rather than on the real target does not pass.

# Assert a DENY whose reason matches an extended regex.
assert_deny_reason_matches() {
    local desc="$1" cmd="$2" pattern="$3" cwd="${4:-$TMPROOT}"
    local result out reason
    result=$(run_hook "$cmd" "$cwd")
    out="${result#*|}"
    reason=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)
    if printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 && \
       printf '%s\n' "$reason" | grep -qE -- "$pattern"; then
        pass "$desc"
    else
        fail "$desc (expected deny with reason matching /$pattern/, got: $out)"
    fi
}

# Assert a DENY that fired from one rule tier, read from the decision log's
# stable `pattern` tag (issue #3771). A deny from another tier -- the
# catastrophic pattern scan, an unresolved-variable refusal -- is a different
# verdict and must not satisfy a confinement row.
assert_deny_tag() {
    local desc="$1" cmd="$2" cwd="$3" want_tag="$4"
    local logdir log out decision got_tag=""
    logdir=$(mktemp -d 2>/dev/null)
    log="$logdir/decisions.log"
    out=$(make_input "$cmd" "$cwd" | \
        env LOOM_GUARD_DECISION_LOG=1 LOOM_GUARD_DECISION_LOG_FILE="$log" "$HOOK" 2>&1) || true
    decision=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // ""' 2>/dev/null)
    got_tag=$(tail -1 "$log" 2>/dev/null | jq -r '.pattern' 2>/dev/null) || got_tag=""
    rm -rf "$logdir"
    if [[ "$decision" == "deny" && "$got_tag" == "$want_tag" ]]; then
        pass "$desc"
    else
        fail "$desc (expected deny with tag '$want_tag', got decision '$decision' tag '$got_tag': $out)"
    fi
}

read -r WTC941_MAIN WTC941_WT <<< "$(make_wt_confinement_repo)"
_M941="${WTC941_MAIN//./\\.}"
_M941_EVIL="write to '$_M941/evil\\.sh' resolves to the main repository checkout"

# ---- The rows of the report, each run from the worktree cwd. --------------
assert_deny_reason_matches "repo#941 control: cp <main>/evil.sh denies and names the file" \
    "cp /tmp/src.txt $WTC941_MAIN/evil.sh" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: { cp <main>/evil.sh; } denies and names the file" \
    "{ cp /tmp/src.txt $WTC941_MAIN/evil.sh; }" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: ( cp <main>/evil.sh ) denies and names the file" \
    "( cp /tmp/src.txt $WTC941_MAIN/evil.sh )" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: (cp <main>/evil.sh) -- opener and closer glued -- names the file without the parens" \
    "(cp /tmp/src.txt $WTC941_MAIN/evil.sh)" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: ( mkdir <main>/d941 ) denies and names the directory" \
    "( mkdir $WTC941_MAIN/d941 )" \
    "write to '$_M941/d941' resolves to the main repository checkout" "$WTC941_WT"
assert_deny_reason_matches "repo#941: cd <main> && { mkdir rel.d; } denies and names the resolved directory" \
    "cd $WTC941_MAIN && { mkdir rel.d; }" \
    "write to '$_M941/rel\\.d' resolves to the main repository checkout" "$WTC941_WT"

# The same five grouped writes are confined by the write-confinement tier
# specifically, not by some other scan that happens to deny.
for _g941 in "{ cp /tmp/src.txt $WTC941_MAIN/evil.sh; }" "( cp /tmp/src.txt $WTC941_MAIN/evil.sh )" \
            "(cp /tmp/src.txt $WTC941_MAIN/evil.sh)" "( mkdir $WTC941_MAIN/d941 )" \
            "cd $WTC941_MAIN && { mkdir rel.d; }"; do
    assert_deny_tag "repo#941 confinement tier: $_g941" "$_g941" "$WTC941_WT" "worktree-write-confinement"
done
unset _g941

# The report's out-of-tree row keeps allowing: the closer is grammar, never
# the copy's destination.
assert_allow "repo#941: ( cd /tmp && cp /tmp/src.txt /tmp/dst ) allows" \
    "( cd /tmp && cp /tmp/src.txt /tmp/dst )" "$WTC941_WT"

# ---- Every command-word-keyed idiom this copy recognizes, behind an opener. ----
assert_deny_reason_matches "repo#941: ( sed -i s/a/b/ <main>/evil.sh ) denies and names the file" \
    "( sed -i s/a/b/ $WTC941_MAIN/evil.sh )" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: ( mv /tmp/src.txt <main>/evil.sh ) denies and names the file" \
    "( mv /tmp/src.txt $WTC941_MAIN/evil.sh )" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941 control (the pipe already split a tee segment): ( echo x | tee <main>/evil.sh ) denies and names the file" \
    "( echo x | tee $WTC941_MAIN/evil.sh )" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941 control (the pipe already split a tee segment): { echo x | tee <main>/evil.sh; } denies and names the file" \
    "{ echo x | tee $WTC941_MAIN/evil.sh; }" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: (sudo cp <main>/evil.sh) -- sudo behind the opener -- names the file" \
    "(sudo cp /tmp/src.txt $WTC941_MAIN/evil.sh)" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: ( cp /tmp/src.txt '<main>/evil.sh' ) -- single-quoted target -- names the file" \
    "( cp /tmp/src.txt '$WTC941_MAIN/evil.sh' )" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: ( V=x cp <main>/evil.sh ) -- assignment prefix inside the group -- names the file" \
    "( V=x cp /tmp/src.txt $WTC941_MAIN/evil.sh )" "$_M941_EVIL" "$WTC941_WT"
# A closer glued to the redirection of the group is split off that operator.
# The operator is then a word of its own -- a redirection, never a cp/mv
# operand -- so the copy is judged on its real destination and the redirect
# on its own target. From the worktree both land inside the worktree.
assert_allow "repo#941: ( cp /tmp/src.txt out.txt )>log allows from the worktree" \
    "( cp /tmp/src.txt out.txt )>log" "$WTC941_WT"
assert_deny_reason_matches "repo#941: ( cp /tmp/src.txt out.txt )>log from the main checkout names the copy destination" \
    "( cp /tmp/src.txt out.txt )>log" \
    "write to '$_M941/out\\.txt' resolves to the main repository checkout" "$WTC941_MAIN"
assert_deny_reason_matches "repo#941: ( cp /tmp/src.txt <main>/evil.sh )>/tmp/log names the copy destination" \
    "( cp /tmp/src.txt $WTC941_MAIN/evil.sh )>/tmp/log" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: ( cp /tmp/src.txt <main>/evil.sh ) > /tmp/log names the copy destination" \
    "( cp /tmp/src.txt $WTC941_MAIN/evil.sh ) > /tmp/log" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: ( mv /tmp/src.txt <main>/evil.sh ) 2>/tmp/log names the copy destination" \
    "( mv /tmp/src.txt $WTC941_MAIN/evil.sh ) 2>/tmp/log" "$_M941_EVIL" "$WTC941_WT"

# The same displacement without any group. An unquoted `>`/`>>` with no fd
# prefix used to be taken for the LAST operand of cp/mv -- the destination --
# so the redirect target displaced the real one and the copy was judged on
# the log. It is a redirection now, for the copy's operands, exactly as the
# numbered forms already were (#6326).
assert_deny_reason_matches "repo#955: cp <main>/evil.sh > /tmp/log names the copy destination, not the redirect target" \
    "cp /tmp/src.txt $WTC941_MAIN/evil.sh > /tmp/log" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#955: cp <main>/evil.sh >/tmp/log (attached) names the copy destination" \
    "cp /tmp/src.txt $WTC941_MAIN/evil.sh >/tmp/log" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#955: mv /tmp/src.txt <main>/evil.sh >> /tmp/log names the copy destination" \
    "mv /tmp/src.txt $WTC941_MAIN/evil.sh >> /tmp/log" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#955 control: a redirect target in the main checkout is still judged on its own" \
    "cp /tmp/src.txt /tmp/dst > $WTC941_MAIN/log" \
    "write to '$_M941/log' resolves to the main repository checkout" "$WTC941_WT"
assert_allow "repo#955 control: cp with a stdout redirect inside the worktree allows" \
    "cp /tmp/src.txt out.txt > log.txt" "$WTC941_WT"
assert_allow "repo#955 control: cp with a stdout redirect to /tmp allows" \
    "cp /tmp/src.txt out.txt > /tmp/loom-955-log" "$WTC941_WT"

# ---- The older tokenizer's substitution path. subst_heads() re-emits the
# ---- head of a backtick substitution as its own segment, and a head that
# ---- opens with a group token reaches the same peel. Group-only shapes (a
# ---- glued `>` belongs to #947), asserted unconditionally.
assert_deny_reason_matches "repo#941: backtick head (cp <main>/evil.sh) denies and names the file without the paren" \
    "echo \`(cp /tmp/src.txt $WTC941_MAIN/evil.sh)\`" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941: backtick head ( mkdir <main>/d941 ) denies and names the directory" \
    "echo \`( mkdir $WTC941_MAIN/d941 )\`" \
    "write to '$_M941/d941' resolves to the main repository checkout" "$WTC941_WT"
assert_deny_reason_matches "repo#941: backtick head { cp <main>/evil.sh; } denies and names the file" \
    "echo \`{ cp /tmp/src.txt $WTC941_MAIN/evil.sh; }\`" "$_M941_EVIL" "$WTC941_WT"
assert_allow "repo#941 control: backtick head (cp /tmp/src.txt /tmp/dst) allows" \
    "echo \`(cp /tmp/src.txt /tmp/dst)\`" "$WTC941_WT"

# ---- Binding scope. All rows use write idioms inspected by the hook.
assert_allow "repo#941 scope: the child uses its own literal directory" \
    "D=$WTC941_MAIN; ( D=/tmp/inner; cp /tmp/src.txt \"\$D/file\" )" "$WTC941_WT"
assert_deny_reason_matches "repo#941 scope: a child destination resolves to its own checkout path" \
    "D=/tmp/outer; ( D=$WTC941_MAIN; cp /tmp/src.txt \"\$D/evil.sh\" )" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941 scope: nested subshells restore the enclosing binding" \
    "( D=$WTC941_MAIN; (D=/tmp/inner); cp /tmp/src.txt \"\$D/evil.sh\" )" "$_M941_EVIL" "$WTC941_WT"
assert_allow "repo#941 scope: a brace group shares its shell binding" \
    '{ D=/tmp/outer; }; mkdir "$D/file"' "$WTC941_WT"
assert_allow "repo#941 scope: a subshell reassignment to the main checkout does not reach the parent" \
    "D=/tmp/safe; ( D=\"$WTC941_MAIN\" ); cp /tmp/src.txt \"\$D/ok.sh\"" "$WTC941_WT"
assert_deny_reason_matches "repo#941 scope: a subshell reassignment cannot hide the parent main-checkout binding" \
    "D=\"$WTC941_MAIN\"; ( D=/tmp/inner ); cp /tmp/src.txt \"\$D/evil.sh\"" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941 scope: a binding assigned in a brace group resolves inside it, naming the file" \
    "{ V=\"$WTC941_MAIN\"; cp /tmp/src.txt \"\$V/evil.sh\"; }" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941 scope: a binding assigned in a brace group still resolves after it, naming the file" \
    "{ V=\"$WTC941_MAIN\"; }; cp /tmp/src.txt \"\$V/evil.sh\"" "$_M941_EVIL" "$WTC941_WT"
# A child-only binding expires when the subshell closes.
assert_deny_tag "repo#941 scope: a subshell-only binding is unresolved in the parent" \
    "(D=/tmp/inner); mkdir \"\$D/file\"" "$WTC941_WT" "worktree-write-confinement-unresolved-var"
assert_allow "repo#941 scope: a child-only literal resolves inside the group" \
    '( V=/tmp/inner; cp /tmp/src.txt "$V/file" )' "$WTC941_WT"
assert_deny_tag "repo#941 scope: an unknown child value shadows its known parent" \
    'D=/tmp/outer; ( D=$UNKNOWN; mkdir "$D/file" )' "$WTC941_WT" "worktree-write-confinement-unresolved-var"
assert_allow "repo#941 scope: closing a child with a computed value restores the literal parent" \
    'D=/tmp/outer; ( D=$(pwd) ); mkdir "$D/file"' "$WTC941_WT"
assert_deny_tag "repo#941 scope: a conditional child assignment remains unresolved" \
    'D=/tmp/outer; ( false && D=/tmp/inner; mkdir "$D/file" )' "$WTC941_WT" "worktree-write-confinement-unresolved-var"
assert_deny_reason_matches "repo#941 scope: a group redirect expands in its parent" \
    "D=$WTC941_MAIN; ( D=/tmp/inner ) > \"\$D/evil.sh\"" "$_M941_EVIL" "$WTC941_WT"
# A conflicting value poisons the name inside a brace group as it does
# outside (#4914): the flat scan cannot tell which binding the write sees.
assert_deny_tag "repo#941 scope: conflicting assignments across a brace group leave the name unresolved" \
    "D=/tmp/outer; { D=\"$WTC941_MAIN\"; }; cp /tmp/src.txt \"\$D/evil.sh\"" "$WTC941_WT" "worktree-write-confinement-unresolved-var"
# The cwd is not re-bound by the peel: a cd behind either opener is left
# untracked (the flat tracker cannot tell whether it ran or outlived the
# group), so relative writes keep the verdicts they had before the peel. The
# segment still reaches the redirection scan, which judged its redirects then.
assert_deny_reason_matches "repo#941 scope: a redirect on a cd behind a brace opener is still judged" \
    "{ cd /tmp > \"$WTC941_MAIN/x\"; }" \
    "write to '$_M941/x' resolves to the main repository checkout" "$WTC941_WT"
assert_deny_reason_matches "repo#941 scope: a redirect on a cd behind a subshell opener is still judged" \
    "( cd /tmp 2> \"$WTC941_MAIN/x\" )" \
    "write to '$_M941/x' resolves to the main repository checkout" "$WTC941_WT"
assert_allow "repo#941 scope: a subshell cd does not outlive the group" \
    "( cd \"$WTC941_MAIN\" ); cp /tmp/src.txt rel.sh" "$WTC941_WT"

# ---- Adjacent closers (2AMLogic/repo#961 review finding 2). Each `)` of a
# ---- nested group is consumed, spaced or not, so the destination is the
# ---- real one from either enclosing checkout.
assert_allow "repo#941 closers: nested subshells with spaced closers keep an out-of-tree destination" \
    "( ( cp /tmp/src.txt /tmp/dst ) )" "$WTC941_MAIN"
assert_allow "repo#941 closers: nested subshells with adjacent closers keep an out-of-tree destination" \
    "( ( cp /tmp/src.txt /tmp/dst ))" "$WTC941_MAIN"
assert_allow "repo#941 closers: nested subshells with glued closers keep an out-of-tree destination" \
    "( (cp /tmp/src.txt /tmp/dst))" "$WTC941_MAIN"
assert_allow "repo#941 closers: adjacent closers glued to a redirect keep an out-of-tree destination" \
    "( ( cp /tmp/src.txt /tmp/dst))>/tmp/log" "$WTC941_MAIN"
assert_allow "repo#941 closers: nested subshells with spaced closers allow from the worktree too" \
    "( ( cp /tmp/src.txt /tmp/dst ) )" "$WTC941_WT"
# The same shapes, naming a real main-checkout target: the idiom behind TWO
# openers is seen, and no paren survives in the named path.
assert_deny_reason_matches "repo#941 closers: ( ( cp <main>/evil.sh )) names the file without the parens" \
    "( ( cp /tmp/src.txt $WTC941_MAIN/evil.sh ))" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941 closers: ( ( cp <main>/evil.sh ) ) names the file" \
    "( ( cp /tmp/src.txt $WTC941_MAIN/evil.sh ) )" "$_M941_EVIL" "$WTC941_WT"
assert_deny_reason_matches "repo#941 closers: adjacent openers with separate closers are real nested subshells" \
    "((cp /tmp/src.txt $WTC941_MAIN/evil.sh) )" "$_M941_EVIL" "$WTC941_WT"
assert_allow "repo#941 arithmetic: a variable named cp is an arithmetic operand" \
    '(( cp + 1 ))' "$WTC941_MAIN"
assert_allow "repo#941 arithmetic: logical operands stay in the arithmetic command" \
    '(( count && cp + 1 ))' "$WTC941_MAIN"
assert_allow "repo#941 arithmetic: an expansion with a command-like operand stays literal in the fixture" \
    'echo "$(( cp + 1 ))" > /tmp/loom-941-log' "$WTC941_MAIN"
assert_deny_reason_matches "repo#941 arithmetic: a redirect after the expression uses its own destination" \
    "(( cp + 1 )) > $WTC941_MAIN/evil.sh" "$_M941_EVIL" "$WTC941_WT"

# ---- Out-of-tree groups keep allowing, and a paren that is DATA is never
# ---- taken for a closer. A false deny on any of these is a new regression.
assert_allow "repo#941 control: ( cp /tmp/src.txt out.txt ) inside the worktree allows" \
    "( cp /tmp/src.txt out.txt )" "$WTC941_WT"
assert_allow "repo#941 control: { cp /tmp/src.txt out.txt; } > log allows" \
    "{ cp /tmp/src.txt out.txt; } > log" "$WTC941_WT"
assert_allow "repo#941 control: ( cp /tmp/src.txt out.txt; ) > log allows" \
    "( cp /tmp/src.txt out.txt; ) > log" "$WTC941_WT"
assert_allow "repo#941 control: ( cp /tmp/src.txt out.txt ) 2> err allows" \
    "( cp /tmp/src.txt out.txt ) 2> err" "$WTC941_WT"
assert_allow "repo#941 control: ( mkdir -p /tmp/d ) allows" \
    "( mkdir -p /tmp/d )" "$WTC941_WT"
assert_allow "repo#941 control: ( echo hi; ) allows" \
    "( echo hi; )" "$WTC941_WT"
assert_allow "repo#941 control: a quoted paren in an out-of-tree destination is data" \
    "( cp /tmp/src.txt '/tmp/loom-941-dst)' )" "$WTC941_WT"
assert_deny_reason_matches "repo#941 control: a quoted paren in a main-checkout destination stays part of the named file" \
    "( cp /tmp/src.txt \"$WTC941_MAIN/evil).sh\" )" \
    "write to '$_M941/evil\\)\\.sh' resolves to the main repository checkout" "$WTC941_WT"
assert_allow "repo#941 control: arithmetic parens inside a group are not closers" \
    '( echo $((1+2)) > /tmp/loom-941-log )' "$WTC941_WT"
assert_deny_reason_matches "repo#941 control: ( cp /tmp/src.txt out.txt ) > <main>/log names the redirect target" \
    "( cp /tmp/src.txt out.txt ) > $WTC941_MAIN/log" \
    "write to '$_M941/log' resolves to the main repository checkout" "$WTC941_WT"

git -C "$WTC941_MAIN" worktree remove --force "$WTC941_WT" >/dev/null 2>&1 || true
rm -rf "$WTC941_MAIN"

echo ""
echo "=== write-target scan: awk program via -f temp file (Loom #16766 -> vendored port, repo#955) ==="
echo ""

# Linux caps one argv string at 32 pages (131,072 bytes on 4 KiB pages). The
# seven shared snippets plus the write-target scanner inline were 130,796
# bytes -- 276 bytes under the cap -- and passed to awk as ONE argument. The
# first cut of the repo#941 port above pushed the program over: execve failed
# with E2BIG, the scan printed nothing, and every write in the previous
# section was ALLOWED. _run_awk_prog() now hands the program to `awk -f`
# through a private temp file (Loom #16766), so no argv element depends on
# how large the program grows.
#
# An awk shell function injected through BASH_ENV records, per awk call, the
# longest argv element and whether -f was used. Ratchet bound: 64 KiB, half
# the cap -- well above the next-largest program in this file (~30 KiB) and
# well below the write-target scanner's, so putting the scanner back into
# argv fails this on every platform, not only where execve refuses it.
read -r WTC955_MAIN WTC955_WT <<< "$(make_wt_confinement_repo)"
_R955_DIR=$(mktemp -d 2>/dev/null)
_R955_TMP="$_R955_DIR/tmp"
mkdir -p "$_R955_TMP"
_R955_LOG="$_R955_DIR/awk-argv.log"
_R955_ENV="$_R955_DIR/measure-awk.bash"
cat >"$_R955_ENV" <<'R955_EOF'
awk() {
    local _a _len _max=0 _has_f=0
    for _a in "$@"; do
        [[ "$_a" == "-f" ]] && _has_f=1
        _len=$(LC_ALL=C printf '%s' "$_a" | wc -c | tr -d ' ')
        if (( _len > _max )); then _max=$_len; fi
    done
    printf '%s %s\n' "$_max" "$_has_f" >> "$LOOM_955_LOG"
    command awk "$@"
}
R955_EOF
: > "$_R955_LOG"
_R955_OUT=$(make_input "cp /tmp/src.txt $WTC955_MAIN/evil.sh" "$WTC955_WT" | \
    env TMPDIR="$_R955_TMP" BASH_ENV="$_R955_ENV" LOOM_955_LOG="$_R955_LOG" "$HOOK" 2>&1) || true
_R955_MAX=0
_R955_SAW_F=0
_R955_CALLS=0
while read -r _r955_len _r955_f; do
    [[ -n "$_r955_len" ]] || continue
    _R955_CALLS=$((_R955_CALLS + 1))
    if (( _r955_len > _R955_MAX )); then _R955_MAX=$_r955_len; fi
    if [[ "$_r955_f" == "1" ]]; then _R955_SAW_F=1; fi
done < "$_R955_LOG"
_R955_BOUND=65536
if printf '%s' "$_R955_OUT" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 && \
   (( _R955_CALLS > 0 && _R955_SAW_F == 1 && _R955_MAX <= _R955_BOUND )); then
    pass "Loom #16766 ratchet: the write-target scan still denies, loads via -f, and the longest awk argv is ${_R955_MAX} B <= ${_R955_BOUND} B"
else
    fail "Loom #16766 ratchet: expected a confinement deny with -f used and every awk argv <= ${_R955_BOUND} B; got calls=$_R955_CALLS saw_f=$_R955_SAW_F max=${_R955_MAX} B output=$_R955_OUT"
fi
_R955_LEAKED=$(find "$_R955_TMP" -name 'loom-guard-awk.*' 2>/dev/null)
if [[ -z "$_R955_LEAKED" ]]; then
    pass "Loom #16766 cleanup: no loom-guard-awk.* temp file is left behind"
else
    fail "Loom #16766 cleanup: temp files leaked: $_R955_LEAKED"
fi
# Fail just the scanner's private program file. A directory in place of the
# file gives a portable write error without filling a filesystem.
cat > "$_R955_ENV" <<'R955_EOF'
mktemp() {
    case "$1" in
        */loom-guard-awk.XXXXXX)
            if [[ "$FAIL_PASS" == 1 || -e "$TMPDIR/first-pass" ]]; then
                case "$FAIL_STAGE" in
                    create) return 1 ;;
                    write) printf '%s\n' "$TMPDIR"; return 0 ;;
                esac
            fi
            : > "$TMPDIR/first-pass"
            ;;
    esac
    command mktemp "$@"
}
R955_EOF
_R955_CMD='cat <<EOF
$(mkdir example)
EOF'
for _r955_pass in 1 2; do
    for _r955_stage in create write; do
        rm -f "$_R955_TMP/first-pass"
        BASH_ENV="$_R955_ENV" TMPDIR="$_R955_TMP" FAIL_PASS="$_r955_pass" FAIL_STAGE="$_r955_stage" \
            assert_deny_tag "repo#955 scan pass $_r955_pass: $_r955_stage failure denies in a managed checkout" \
            "$_R955_CMD" "$WTC955_WT" "worktree-write-confinement-incomplete-scan"
    done
done
BASH_ENV="$_R955_ENV" TMPDIR="$_R955_TMP" FAIL_PASS=1 FAIL_STAGE=create \
    assert_allow "repo#955 scan failure: an unmanaged checkout allows an ordinary write" 'mkdir example' "$TMPROOT"
rm -rf "$_R955_DIR"
git -C "$WTC955_MAIN" worktree remove --force "$WTC955_WT" >/dev/null 2>&1 || true
rm -rf "$WTC955_MAIN"

echo ""
echo "=== (g) which tier denies the re-ported safety rows (issue #1059) ==="
echo ""

# The (e) and (f) safety rows went green again in #1059. A deny is only the
# intended one if it came from the tier that owns the row: (f) from the
# write-confinement scan under the opaque-heredoc tag repo#722 introduced, (e)
# from the catastrophic pattern scan. assert_deny_tag() and
# assert_deny_reason_matches() are the repo#941 section's helpers above.
read -r WTC1059_MAIN WTC1059_WT <<< "$(make_wt_confinement_repo)"

assert_deny_tag "(g) #331: python heredoc open(..., \"w\") denies from confinement as an opaque heredoc write" \
    "$WTC331_OPEN_W_CMD" "$WTC1059_MAIN" "worktree-write-confinement-opaque-heredoc"
assert_deny_tag "(g) #331: python heredoc os.remove(...) denies from confinement as an opaque heredoc write" \
    "$WTC331_OS_REMOVE_CMD" "$WTC1059_MAIN" "worktree-write-confinement-opaque-heredoc"
assert_deny_tag "(g) #331: perl heredoc unlink(...) denies from confinement as an opaque heredoc write" \
    "$WTC331_PERL_UNLINK_CMD" "$WTC1059_MAIN" "worktree-write-confinement-opaque-heredoc"
assert_deny_tag "(g) #331: unquoted-delimiter write-marker heredoc denies from confinement as an opaque heredoc write" \
    "$WTC331_UNQ_OPEN_W_CMD" "$WTC1059_MAIN" "worktree-write-confinement-opaque-heredoc"
# The shell-owned body is confined by the ORDINARY write target it carries,
# not by the opaque stand-in.
assert_deny_tag "(g) #331: a heredoc a later bash segment owns denies with the plain confinement tag" \
    "$WTC331_LATER_SHELL_CMD" "$WTC1059_MAIN" "worktree-write-confinement"

_HD1059_NESTED_CMD="$(printf 'gh pr comment 315 --body "$(cat <<'"'"'EOF'"'"'\n$(%s)\nEOF\n)"' "$_HD_DANGER")"
assert_deny_reason_matches "(g) #317: nested \$(danger) in a quoted heredoc body denies on the catastrophic pattern scan" \
    "$_HD1059_NESTED_CMD" "Command matches dangerous pattern: rm" "$WTC1059_WT"
unset _HD1059_NESTED_CMD

git -C "$WTC1059_MAIN" worktree remove --force "$WTC1059_WT" >/dev/null 2>&1 || true
rm -rf "$WTC1059_MAIN"

echo ""
echo "=== $PASS/$TOTAL passed ==="

# hooks/repo/tests/run.sh folds this suite into `pnpm test` and reads the
# three lines below (its suite_count / print_failures helpers). Keep them the
# last thing printed, exactly once.
echo ""
echo "========================================="
echo "  Total:  $TOTAL"
printf "  ${GREEN}Passed${NC}: %s\n" "$PASS"
printf "  ${RED}Failed${NC}: %s\n" "$FAIL"
echo "========================================="
[[ "$FAIL" -eq 0 ]]
