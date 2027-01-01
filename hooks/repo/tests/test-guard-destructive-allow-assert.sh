#!/usr/bin/env bash
# hooks/repo/tests/test-guard-destructive-allow-assert.sh
#
# Regression suite for the four plain allow assertions (repo#1677):
#
#     assert_allow, assert_allow_env   in test-guard-destructive.sh
#     assert_allow, assert_allow_env   in lib/guard-destructive-harness.sh
#
# Each used to fold the guard's stderr into its stdout and pass when
# `jq -e '.hookSpecificOutput.permissionDecision'` failed. A warning ahead of a
# denial stopped jq on a parse error, so the denial counted as an allow, and so
# did stdout that is not JSON, `{}` and a lone newline. All four now take their
# verdict from lib/guard-allow-assert.sh: exit 0 and not one byte on stdout.
#
# Nothing here runs the real guard. A stand-in answers as $FAKE_GUARD_MODE says
# and records the payload and one environment variable it was given. The
# harness reaches it through LOOM_GUARD_OVERRIDE, as a differential run does.
# The monolith hard-codes its GUARD path, so its helpers are lifted out by
# name, as test-guard-destructive-reason-assert.sh does. A control runs the
# former condition over the same stand-in, so the FAIL cases cannot be ones the
# old assertions already caught.
#
# Delegated from run.sh; self-contained, so it stays runnable standalone:
#   ./hooks/repo/tests/test-guard-destructive-allow-assert.sh
# Exit status: 0 if all cases pass, 1 otherwise.

set -euo pipefail

TESTS_DIR="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MONOLITH="$TESTS_DIR/test-guard-destructive.sh"
ALLOW_LIB="$TESTS_DIR/lib/guard-allow-assert.sh"
NL=$'\n'

if ! SCRATCH="$(mktemp -d)" || [[ -z "$SCRATCH" || ! -d "$SCRATCH" ]]; then
    echo "FATAL: failed to allocate scratch directory (mktemp -d)" >&2
    exit 1
fi
export FAKE_GUARD_DIR="$SCRATCH"
export LOOM_GUARD_OVERRIDE="$SCRATCH/guard"

cat > "$LOOM_GUARD_OVERRIDE" <<'GUARD'
#!/usr/bin/env bash
cat > "$FAKE_GUARD_DIR/payload"
printf '%s' "${FAKE_GUARD_PROBE-unset}" > "$FAKE_GUARD_DIR/probe"
decision() {
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"%s","permissionDecisionReason":"fixture"}}\n' "$1"
}
case "${FAKE_GUARD_MODE-}" in
    silent) ;;
    warned) echo warning >&2 ;;
    deny) decision deny ;;
    warned-deny) echo warning >&2; decision deny ;;
    ask) decision ask ;;
    malformed) echo 'not json' ;;
    empty-object) echo '{}' ;;
    newline) echo ;;
    nonzero) exit 3 ;;
    *) echo "unknown FAKE_GUARD_MODE: ${FAKE_GUARD_MODE-unset}" >&2; exit 64 ;;
esac
GUARD
chmod +x "$LOOM_GUARD_OVERRIDE"

# shellcheck source=lib/guard-destructive-harness.sh
. "$TESTS_DIR/lib/guard-destructive-harness.sh"
# shellcheck source=../../../commands/repo/tests/lib/assert.sh
. "$TESTS_DIR/../../../commands/repo/tests/lib/assert.sh"

# Only the cases below set these, whatever the caller exported.
unset FAKE_GUARD_MODE FAKE_GUARD_PROBE
# shellcheck disable=SC2034  # read by the harness's make_input
GUARD_TEST_SESSION_ID=""

# mode|verdict|text the FAIL block must hold|what the stand-in does
MODES="silent|PASS||exits 0 with nothing on stdout
warned|PASS||warns on stderr and prints nothing on stdout
deny|FAIL||denies
warned-deny|FAIL|stderr (8 bytes): |warns on stderr, then denies
ask|FAIL||asks
malformed|FAIL|stdout (9 bytes): |prints stdout that is not JSON
empty-object|FAIL|stdout (3 bytes): |prints {}
newline|FAIL|stdout (1 bytes): |prints a lone newline
nonzero|FAIL|Exit code: 3|exits 3 in silence"

# Quotes, a backslash and a second line: the command must arrive as written.
CMD="printf '%s\\n' \"a b\"${NL}git push -f origin +feature/x"
DESC="the case under test"

# run_case <mode> <helper> <args...> -> $out: what the helper printed, then a
# `<<counts TOTAL PASS FAIL>>` line. The helper runs in a subshell, so the
# counts it moves start at zero and stay out of this suite's own.
run_case() {
    local mode="$1"
    shift
    : > "$SCRATCH/payload"
    : > "$SCRATCH/probe"
    out="$( (
        TOTAL=0; PASS=0; FAIL=0
        export FAKE_GUARD_MODE="$mode"
        "$@"
        printf '<<counts %s %s %s>>\n' "$TOTAL" "$PASS" "$FAIL"
    ) 2>&1 )" || true
}

# expect_case <PASS|FAIL> <label> [text] -> $out opens with that verdict for
# $DESC, moved the counters once, and on a FAIL holds the text.
expect_case() {
    local want="$1" label="$2" text="${3:-}" colour="$GREEN" counts="1 1 0" line
    if [[ "$want" == FAIL ]]; then
        colour="$RED"
        counts="1 0 1"
    fi
    line="$(printf '  %b%s%b: %s' "$colour" "$want" "$NC" "$DESC")"
    if [[ "$want" == PASS && "$out" != "$line$NL<<counts $counts>>" ]]; then
        no "$label" "expected only a PASS line and counts [$counts], got:$NL$out"
    elif [[ "${out%%"$NL"*}" != "$line" || "${out##*"$NL"}" != "<<counts $counts>>" ]]; then
        no "$label" "expected a $want line first and counts [$counts], got:$NL$out"
    elif [[ "$out" != *"$text"* ]]; then
        no "$label" "expected the FAIL block to hold [$text], got:$NL$out"
    else
        ok "$label"
    fi
}

# expect_request <label> <cwd> <probe> [session id] -> the stand-in was sent
# exactly this payload, and saw $FAKE_GUARD_PROBE as <probe>.
expect_request() {
    local want got
    want="$(jq -cSn --arg cmd "$CMD" --arg cwd "$2" --arg sid "${4:-}" '
        {tool_name: "Bash", tool_input: {command: $cmd}, cwd: $cwd}
        + (if $sid == "" then {} else {session_id: $sid} end)') probe=$3"
    got="$(jq -cS . "$SCRATCH/payload" 2>&1) probe=$(cat "$SCRATCH/probe")"
    assert_eq "$1" "$want" "$got"
}

# former_allow <mode> -> the condition all four helpers used to test.
former_allow() {
    local output exit_code=0
    output=$(FAKE_GUARD_MODE="$1" "$GUARD" 2>&1 </dev/null) || exit_code=$?
    [[ $exit_code -eq 0 ]] && \
       ! echo "$output" | jq -e '.hookSpecificOutput.permissionDecision' >/dev/null 2>&1
}

# controls <suite name> <that suite's default cwd>: every case, for the
# assert_allow and assert_allow_env defined at the time of the call.
controls() {
    local suite="$1" default_cwd="$2" mode want text what

    echo "-- $suite: verdicts --"
    while IFS='|' read -r mode want text what; do
        run_case "$mode" assert_allow "$DESC" "$CMD"
        expect_case "$want" "$suite assert_allow: $want when the guard $what" "$text"
        run_case "$mode" assert_allow_env "$DESC" "FAKE_GUARD_PROBE=a b" "$CMD"
        expect_case "$want" "$suite assert_allow_env: $want when the guard $what" "$text"
    done <<< "$MODES"

    echo "-- $suite: the request the guard receives --"
    run_case silent assert_allow "$DESC" "$CMD"
    expect_request "$suite assert_allow: an omitted cwd is the suite default" "$default_cwd" unset
    run_case silent assert_allow "$DESC" "$CMD" ""
    expect_request "$suite assert_allow: an empty cwd is the suite default" "$default_cwd" unset
    run_case silent assert_allow "$DESC" "$CMD" "/explicit/cwd dir"
    expect_request "$suite assert_allow: an explicit cwd is sent as given" "/explicit/cwd dir" unset
    run_case silent assert_allow_env "$DESC" "" "$CMD"
    expect_request "$suite assert_allow_env: no assignment and an omitted cwd" "$default_cwd" unset
    run_case silent assert_allow_env "$DESC" "FAKE_GUARD_PROBE=a b" "$CMD" ""
    expect_request "$suite assert_allow_env: the assignment reaches the guard; an empty cwd is the suite default" \
        "$default_cwd" "a b"
    run_case silent assert_allow_env "$DESC" "FAKE_GUARD_PROBE=a b" "$CMD" "/explicit/cwd dir"
    expect_request "$suite assert_allow_env: the assignment and an explicit cwd" "/explicit/cwd dir" "a b"
}

echo "-- control: the former condition on the same stand-in --"
for mode in warned-deny malformed empty-object newline; do
    if former_allow "$mode"; then
        ok "control: the negated jq lookup accepts '$mode' (the false PASS)"
    else
        no "control: the negated jq lookup accepts '$mode' (the false PASS)" \
            "it rejected the mode: the stand-in no longer reproduces the bug on this host"
    fi
done
if former_allow deny; then
    no "control: the negated jq lookup rejects a denial alone" "it accepted the denial"
else
    ok "control: the negated jq lookup rejects a denial alone"
fi

controls "harness" "$TEST_REPO"

echo "-- harness: the optional session_id --"
GUARD_TEST_SESSION_ID=session-1677 run_case silent assert_allow "$DESC" "$CMD"
expect_request "harness assert_allow: GUARD_TEST_SESSION_ID is sent as session_id" "$TEST_REPO" unset session-1677
GUARD_TEST_SESSION_ID=session-1677 run_case silent assert_allow_env "$DESC" "FAKE_GUARD_PROBE=a b" "$CMD"
expect_request "harness assert_allow_env: GUARD_TEST_SESSION_ID is sent as session_id" "$TEST_REPO" "a b" session-1677

# The monolith's own three, over the harness's. GUARD stays the stand-in.
for fn in make_input assert_allow assert_allow_env; do
    body="$(sed -n "/^$fn() {/,/^}/p" "$MONOLITH")"
    [[ -n "$body" ]] || { echo "FATAL: no top-level $fn() in $MONOLITH" >&2; exit 1; }
    eval "$body"
done
controls "main suite" "$REPO_ROOT"

echo "-- the capture directory --"
# shellcheck disable=SC2016  # expanded by the second process
other_dir="$("${BASH:-bash}" -c '. "$1" && printf "%s\n" "$GUARD_ALLOW_CAPTURE_DIR"' _ "$ALLOW_LIB")" || other_dir=""
if [[ -d "$other_dir" && -d "$GUARD_ALLOW_CAPTURE_DIR" && "$other_dir" != "$GUARD_ALLOW_CAPTURE_DIR" ]]; then
    ok "a second suite process captures into a directory of its own"
else
    no "a second suite process captures into a directory of its own" \
        "this process: [$GUARD_ALLOW_CAPTURE_DIR], the second: [$other_dir]"
fi
[[ "$other_dir" == /*/* ]] && rm -rf "$other_dir"

mkdir "$SCRATCH/bin"
printf '#!/bin/sh\nexit 1\n' > "$SCRATCH/bin/mktemp"
chmod +x "$SCRATCH/bin/mktemp"
alloc_rc=0
# shellcheck disable=SC2016  # expanded by the second process
alloc_out="$(PATH="$SCRATCH/bin:$PATH" "${BASH:-bash}" -c '. "$1"; echo survived' _ "$ALLOW_LIB" 2>&1)" || alloc_rc=$?
if [[ $alloc_rc -ne 0 && "$alloc_out" == *"capture-directory allocation failed"* && "$alloc_out" != *survived* ]]; then
    ok "a failed capture-directory allocation stops the suite with a diagnostic"
else
    no "a failed capture-directory allocation stops the suite with a diagnostic" "exit $alloc_rc, output: $alloc_out"
fi

rm -rf "$SCRATCH"
print_summary
