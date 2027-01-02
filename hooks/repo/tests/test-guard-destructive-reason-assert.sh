#!/usr/bin/env bash
# hooks/repo/tests/test-guard-destructive-reason-assert.sh
#
# Regression suite for the three reason-matching assertion helpers of the guard
# suites (repo#1178, repo#1198):
#
#     assert_ask_reason_matches    assert_deny_reason_matches
#     assert_ask_reason_lacks
#
# The first, with the print_labeled and print_raw helpers all three build their
# FAIL block from, is defined once in lib/guard-destructive-reason-assert.sh
# for test-guard-destructive.sh and the force-scope harness alike (repo#1673).
# The other two are test-guard-destructive.sh's own.
#
# Each used to judge the guard's verdict with `echo "$reason" | grep -qE` under
# `set -o pipefail`. `echo` flushes once per line and `grep -q` exits at the
# first match, so a multi-line reason that matches before its last line leaves
# a write pending when grep exits: it dies of SIGPIPE, pipefail makes that the
# pipeline's status, and a correct match reported FAIL — or, through the `!` of
# the inverted form, a forbidden match reported PASS.
#
# The monolith hard-codes its GUARD path, so nothing here runs the real guard.
# The shared file is sourced as the suites source it, the monolith's own two
# helpers are lifted out of it by name, run_guard is stubbed to return canned
# output, and each helper's printed verdict and FAIL diagnostic is checked.
# Two control cases run the old pipe spelling over the same fixture
# to prove the fixture still trips it on this host, so the cases that expect a
# correct verdict cannot pass vacuously.
#
# Delegated from run.sh; self-contained, so it stays runnable standalone:
#   ./hooks/repo/tests/test-guard-destructive-reason-assert.sh
# Exit status: 0 if all cases pass, 1 otherwise.

set -euo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MONOLITH="$SCRIPT_DIR/test-guard-destructive.sh"
SHARED="$SCRIPT_DIR/lib/guard-destructive-reason-assert.sh"
RUN_SH="$SCRIPT_DIR/run.sh"
NL=$'\n'

if ! command -v jq >/dev/null 2>&1; then
    echo "FATAL: jq is required (the helpers parse the guard's JSON with it)" >&2
    exit 1
fi

# check <status: 0=pass> <label> [detail...]
check() {
    TOTAL=$((TOTAL + 1))
    if [[ "$1" -eq 0 ]]; then
        PASS=$((PASS + 1))
        echo -e "  ${GREEN}PASS${NC}: $2"
    else
        FAIL=$((FAIL + 1))
        echo -e "  ${RED}FAIL${NC}: $2"
        shift 2
        printf '       %s\n' "$@"
    fi
}

# indent <text> -> the first 2000 characters, every line indented, so a detail
# line of THIS suite's own FAIL blocks survives print_failures too.
indent() {
    printf '%s\n' "${1:0:2000}" | sed 's/^/           /'
}

# lift_fn <name> <file> -> the top-level `<name>() { ... }` definition
lift_fn() {
    sed -n "/^$1() {/,/^}/p" "$2"
}

# define_fn <name> <file> -> 0 once <name>() is defined here, 1 when absent
define_fn() {
    local body
    body="$(lift_fn "$1" "$2")" || return 1
    [[ -n "$body" ]] || return 1
    eval "$body"
}

# The monolith's globals that its helpers read. Their PASS/FAIL/TOTAL moves
# stay inside the subshell each case runs in.
# shellcheck disable=SC2034  # REPO_ROOT is read by the lifted helpers
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
PASS=0
FAIL=0
TOTAL=0
RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

# run_guard stub: the canned output under test, instead of the real guard.
STUB_OUTPUT=""
# shellcheck disable=SC2317 # invoked indirectly, by the lifted helpers
run_guard() {
    printf '%s' "$STUB_OUTPUT"
}

# run_case <canned output> <helper> <description> <cmd> <pattern> -> $out: the
# helper's output plus a final `<<exit N>>` line. The helper runs under the
# monolith's own `set -e`, so one that dies instead of reporting is caught.
# Call it as a plain statement: inside an `if` or `||`, bash ignores errexit in
# everything the call spawns.
run_case() {
    STUB_OUTPUT="$1"
    shift
    set +e
    out="$( ( trap 'printf "<<exit %s>>\n" "$?"' EXIT; set -e; "$@" ) 2>&1 )"
    set -e
}

# body_of <helper output> -> the helper's output without its `<<exit N>>` line
body_of() {
    printf '%s\n' "${1%"$NL"<<exit *}"
}

# rc_of <helper output> -> the exit status run_case appended
rc_of() {
    local last="${1##*"$NL"}"
    last="${last#<<exit }"
    printf '%s\n' "${last%>>}"
}

# verdict_of <helper output> -> PASS, FAIL, or empty when no case line printed.
# No pipe here: the block can be megabytes, and a reader that stops early
# would SIGPIPE the writer under pipefail — the bug this suite is about.
verdict_of() {
    local first="${1%%"$NL"*}"
    first="$(strip_ansi "$first")"
    case "$first" in
        "  PASS:"*) printf 'PASS\n' ;;
        "  FAIL:"*) printf 'FAIL\n' ;;
    esac
}

# expect_verdict <PASS|FAIL> <label> <helper output>
expect_verdict() {
    local want="$1" label="$2" out="$3" got
    got="$(verdict_of "$out")"
    if [[ "$got" == "$want" ]]; then
        check 0 "$label"
    else
        check 1 "$label" \
            "expected the helper to report $want; it reported ${got:-no PASS/FAIL case line} and exited $(rc_of "$out")" \
            "$(indent "$out")"
    fi
}

# expect_in <helper output> <text> <label>
expect_in() {
    if [[ "$1" == *"$2"* ]]; then
        check 0 "$3"
    else
        check 1 "$3" "expected the FAIL block to contain: $2" "$(indent "$1")"
    fi
}

# block_is_indented <helper output> -> 0 when every line after the FAIL line
# starts with whitespace; print_failures drops the rest of a FAIL block at its
# first column-0 line.
block_is_indented() {
    local body line
    body="$(body_of "$1")"
    while IFS= read -r line; do
        [[ "$line" == [[:space:]]* ]] || return 1
    done <<<"${body#*"$NL"}"
}

# decision_json <decision> <reason> -> the JSON shape the helpers parse
decision_json() {
    printf '%s' "$2" | jq -R -s -c --arg d "$1" \
        '{hookSpecificOutput: {permissionDecision: $d, permissionDecisionReason: .}}'
}

echo "-- loading the helpers --"

# shellcheck source=lib/guard-destructive-reason-assert.sh
. "$SHARED"

missing=""
for fn in print_labeled print_raw assert_ask_reason_matches; do
    declare -F "$fn" >/dev/null || missing="$missing $fn(shared)"
done
for fn in assert_deny_reason_matches assert_ask_reason_lacks; do
    define_fn "$fn" "$MONOLITH" || missing="$missing $fn(monolith)"
done
LABEL="the shared file defines assert_ask_reason_matches and the two print helpers; the other two reason helpers lift from the monolith by name"
if [[ -z "$missing" ]]; then
    check 0 "$LABEL"
else
    check 1 "$LABEL" \
        "no definition in lib/guard-destructive-reason-assert.sh (shared) or top-level one in test-guard-destructive.sh (monolith) for:$missing"
fi

# A second definition in a suite or in the harness would be the one that suite
# runs, with nothing here checking it: the harness's copy kept the character
# counts and column-0 lines its twin had lost (repo#1673). Only grep status 1
# means no file holds one.
DEF_RE='^[[:space:]]*(function[[:space:]]+)?(print_labeled|print_raw|assert_ask_reason_matches)[[:space:]]*\(\)'
other_files=()
for f in "$SCRIPT_DIR"/*.sh "$SCRIPT_DIR"/lib/*.sh; do
    [[ "$f" == "$SHARED" ]] || other_files+=("$f")
done
rc=0
others="$(grep -HnE "$DEF_RE" "${other_files[@]}" 2>&1)" || rc=$?
LABEL="no other file under hooks/repo/tests defines assert_ask_reason_matches or the two print helpers"
if [[ $rc -eq 1 ]]; then
    check 0 "$LABEL"
else
    check 1 "$LABEL" "grep exited $rc and printed:" "$(indent "$others")"
fi

# The two run.sh functions a FAIL block has to survive, lifted as well.
for fn in strip_ansi print_failures; do
    define_fn "$fn" "$RUN_SH" || { echo "FATAL: cannot lift $fn() from $RUN_SH" >&2; exit 1; }
done

# --- Fixtures ---------------------------------------------------------------

NEEDLE="targets protected branch"
PATTERN="force-op:protected.*$NEEDLE"
ABSENT="never-present-token"

# 512 KiB of filler on the reason's second line: several times any host's pipe
# buffer (64 KiB on Linux, 16 KiB on macOS), so the pipe spelling can never
# finish writing before grep -q has exited on its line-1 match.
FILLER="x"
while [[ ${#FILLER} -lt 300000 ]]; do
    FILLER="$FILLER$FILLER"
done
BIG_REASON="force-op:protected — 'git reset --hard' $NEEDLE (directory unknown)
$FILLER"

SMALL_REASON="force-op:protected — 'git reset --hard' $NEEDLE"
SMALL_ASK="$(decision_json ask "$SMALL_REASON")"
SMALL_DENY="$(decision_json deny "$SMALL_REASON")"
BIG_ASK="$(decision_json ask "$BIG_REASON")"
BIG_DENY="$(decision_json deny "$BIG_REASON")"

# --- Controls: the old spelling must still trip on this fixture -------------

# The pre-fix conditions, verbatim.
pipe_form_matches() { echo "$1" | grep -qE "$2"; }  # loom:pipe-grep-ok
pipe_form_lacks()   { ! echo "$1" | grep -qE "$2"; }  # loom:pipe-grep-ok

echo "-- controls: the pipe spelling on the >64 KiB fixture --"

rc=0
pipe_form_matches "$BIG_REASON" "$PATTERN" || rc=$?
if [[ $rc -ne 0 ]]; then
    check 0 "control: 'echo | grep -qE' rejects a >64 KiB reason that matches on line 1 (status $rc under pipefail)"  # loom:pipe-grep-ok
else
    DETAIL="expected a nonzero status, got 0: the fixture is too small to trip SIGPIPE here, so the PASS cases below prove nothing"
    check 1 "control: 'echo | grep -qE' rejects a >64 KiB reason that matches on line 1" "$DETAIL"  # loom:pipe-grep-ok
fi

rc=0
pipe_form_lacks "$BIG_REASON" "$PATTERN" || rc=$?
if [[ $rc -eq 0 ]]; then
    check 0 "control: the inverted '! echo | grep -qE' accepts a >64 KiB reason holding the forbidden text (the false PASS)"  # loom:pipe-grep-ok
else
    DETAIL="expected status 0 (the false PASS), got $rc: the fixture no longer reproduces the race here"
    check 1 "control: the inverted '! echo | grep -qE' accepts a >64 KiB reason holding the forbidden text (the false PASS)" "$DETAIL"  # loom:pipe-grep-ok
fi

# --- A >64 KiB reason matching on line 1 -------------------------------------

echo "-- the helpers on a >64 KiB reason --"

run_case "$BIG_ASK" assert_ask_reason_matches "big" "git reset --hard" "$PATTERN"
expect_verdict PASS "ask: a >64 KiB reason matching on line 1 PASSes" "$out"

run_case "$BIG_DENY" assert_deny_reason_matches "big" "git reset --hard" "$PATTERN"
expect_verdict PASS "deny: a >64 KiB reason matching on line 1 PASSes" "$out"

run_case "$BIG_ASK" assert_ask_reason_lacks "big" "git reset --hard" "$PATTERN"
expect_verdict FAIL "lacks: a >64 KiB reason holding the forbidden text FAILs, not false-PASSes" "$out"
expect_in "$out" "Failed condition: the reason matches the forbidden pattern" \
    "lacks: ... and names the forbidden text as the failed condition"

run_case "$BIG_ASK" assert_ask_reason_lacks "big" "git reset --hard" "$ABSENT"
expect_verdict PASS "lacks: a >64 KiB reason without the forbidden text PASSes" "$out"

# --- Ordinary sizes: the verdicts are unchanged ------------------------------

echo "-- ordinary sizes: verdicts --"

run_case "$SMALL_ASK" assert_ask_reason_matches "small" "git reset --hard" "$PATTERN"
expect_verdict PASS "ask: a matching reason PASSes" "$out"

run_case "$SMALL_DENY" assert_deny_reason_matches "small" "git reset --hard" "$PATTERN"
expect_verdict PASS "deny: a matching reason PASSes" "$out"

run_case "$SMALL_ASK" assert_ask_reason_matches "small" "git reset --hard" "$ABSENT"
expect_verdict FAIL "ask: a non-matching reason FAILs" "$out"
expect_in "$out" "Failed condition: the reason does not match the pattern" \
    "ask: ... and names the reason mismatch as the failed condition"

run_case "$SMALL_DENY" assert_deny_reason_matches "small" "git reset --hard" "$ABSENT"
expect_verdict FAIL "deny: a non-matching reason FAILs" "$out"
expect_in "$out" "Failed condition: the reason does not match the pattern" \
    "deny: ... and names the reason mismatch as the failed condition"

run_case "$SMALL_ASK" assert_ask_reason_lacks "small" "git reset --hard" "$ABSENT"
expect_verdict PASS "lacks: a reason without the forbidden text PASSes" "$out"

run_case "$SMALL_ASK" assert_ask_reason_lacks "small" "git reset --hard" "$PATTERN"
expect_verdict FAIL "lacks: a reason with the forbidden text FAILs" "$out"
expect_in "$out" "Failed condition: the reason matches the forbidden pattern" \
    "lacks: ... and names the forbidden text as the failed condition"

# --- A malformed pattern ------------------------------------------------------

echo "-- a malformed ERE --"

# `grep -qE '(unclosed'` exits 2. The old `! grep -qE` turned that into a PASS
# for `lacks` without the reason having been checked (#1228).
MALFORMED="(unclosed"

run_case "$SMALL_ASK" assert_ask_reason_lacks "malformed" "git reset --hard" "$MALFORMED"
expect_verdict FAIL "lacks: a malformed ERE FAILs, not a vacuous PASS" "$out"
expect_in "$out" "Failed condition: grep could not evaluate the pattern (exit 2"     "lacks: ... and names the grep error, not a forbidden match"

# --- Wrong decision ----------------------------------------------------------

echo "-- wrong decision --"

run_case "$SMALL_DENY" assert_ask_reason_matches "decision" "git reset --hard" "$PATTERN"
expect_verdict FAIL "ask: a deny verdict FAILs even when its reason matches" "$out"
expect_in "$out" 'Failed condition: permissionDecision is not "ask" (got: deny)' \
    "ask: ... and reports the decision it got"

run_case "$SMALL_ASK" assert_deny_reason_matches "decision" "git reset --hard" "$PATTERN"
expect_verdict FAIL "deny: an ask verdict FAILs even when its reason matches" "$out"
expect_in "$out" 'Failed condition: permissionDecision is not "deny" (got: ask)' \
    "deny: ... and reports the decision it got"

run_case "$SMALL_DENY" assert_ask_reason_lacks "decision" "git reset --hard" "$ABSENT"
expect_verdict FAIL "lacks: a deny verdict FAILs even when the reason lacks the text" "$out"
expect_in "$out" 'Failed condition: permissionDecision is not "ask" (got: deny)' \
    "lacks: ... and reports the decision it got"

run_case '{}' assert_ask_reason_matches "no decision" "git reset --hard" "$PATTERN"
expect_verdict FAIL "ask: JSON without a decision FAILs" "$out"
expect_in "$out" 'Failed condition: permissionDecision is not "ask" (got: null)' \
    "ask: ... and reports the missing decision as null"

# --- No output, stray stderr, non-JSON ---------------------------------------

echo "-- no output, stray stderr, non-JSON --"

for helper in assert_ask_reason_matches assert_deny_reason_matches assert_ask_reason_lacks; do
    run_case "" "$helper" "empty" "git reset --hard" "$PATTERN"
    expect_verdict FAIL "$helper: empty output FAILs" "$out"
    expect_in "$out" "Failed condition: the guard printed no output" \
        "$helper: ... and says the guard printed no output"
done

# run_guard folds stderr into its capture, so a stray line lands ahead of the
# JSON and the whole capture stops parsing.
STRAY_OUTPUT="warning: a stray line on stderr
$SMALL_ASK"
for helper in assert_ask_reason_matches assert_deny_reason_matches assert_ask_reason_lacks; do
    run_case "$STRAY_OUTPUT" "$helper" "stray" "git reset --hard" "$PATTERN"
    expect_verdict FAIL "$helper: stray stderr ahead of the JSON FAILs" "$out"
    expect_in "$out" "Failed condition: the captured output is not parseable JSON" \
        "$helper: ... and says the output is not parseable JSON"
done

run_case "not json at all" assert_ask_reason_matches "non-json" "git reset --hard" "$PATTERN"
expect_verdict FAIL "ask: output that is not JSON FAILs" "$out"
expect_in "$out" "Failed condition: the captured output is not parseable JSON" \
    "ask: ... and says the output is not parseable JSON"

# --- The FAIL diagnostic -----------------------------------------------------

echo "-- the FAIL diagnostic --"

# 3 + 3 + 3 ASCII bytes around one 3-byte em dash.
run_case "$(decision_json ask "abc — def")" assert_ask_reason_matches "dash" "git reset --hard" "$ABSENT"
expect_verdict FAIL "diagnostic: a reason holding an em dash FAILs on a mismatch" "$out"
expect_in "$out" "Raw reason (11 bytes): " \
    "diagnostic: a multi-byte reason reports its byte length (9 characters, 11 bytes)"

run_case "$SMALL_ASK" assert_ask_reason_matches "count" "git reset --hard" "$ABSENT"
raw_output_bytes="$(printf '%s' "$SMALL_ASK" | wc -c | tr -d ' ')"
expect_in "$out" "Raw output ($raw_output_bytes bytes): " \
    "diagnostic: the raw output line reports the captured length in bytes"

# The #1178 shape: a multi-line command (heredoc body) and a two-line reason
# whose second line is the Toggle hint. `echo -e` on either used to start that
# line at column 0, where print_failures ends the FAIL block.
ML_CMD="tee ./f917.md <<'BODY'
body text
BODY"
ML_REASON="git stash pop asks in the main checkout (the stash scope is unknown)
Toggle: set REPO_FORCE_SCOPE=off to allow it"
run_case "$(decision_json ask "$ML_REASON")" assert_ask_reason_matches "ml" "$ML_CMD" "$ABSENT"
expect_verdict FAIL "diagnostic: a two-line reason that does not match FAILs" "$out"

if block_is_indented "$out"; then
    check 0 "diagnostic: no line of the FAIL block starts at column 0 (multi-line command and reason)"
else
    check 1 "diagnostic: no line of the FAIL block starts at column 0 (multi-line command and reason)" \
        "$(indent "$out")"
fi

kept="$(print_failures "$out")"
keep_ok=1
for want in "Command: tee ./f917.md <<'BODY'" \
            "body text" \
            "Failed condition: the reason does not match the pattern" \
            "Raw reason (" \
            "Raw output ("; do
    [[ "$kept" == *"$want"* ]] || keep_ok=0
done
if [[ $keep_ok -eq 1 ]]; then
    check 0 "diagnostic: the whole FAIL block survives run.sh's print_failures"
else
    check 1 "diagnostic: the whole FAIL block survives run.sh's print_failures" \
        "print_failures kept only:" "$(printf '%s\n' "$kept" | sed 's/^/           /')"
fi

# =========================================================================
# Summary
# =========================================================================

echo ""
echo "========================================="
echo -e "  Total:  $TOTAL"
echo -e "  ${GREEN}Passed${NC}: $PASS"
echo -e "  ${RED}Failed${NC}: $FAIL"
echo "========================================="

if [[ $FAIL -gt 0 ]]; then
    echo -e "\n${RED}TESTS FAILED${NC}"
    exit 1
fi
echo -e "\n${GREEN}ALL TESTS PASSED${NC}"
exit 0
