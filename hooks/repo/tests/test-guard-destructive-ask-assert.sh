#!/usr/bin/env bash
# hooks/repo/tests/test-guard-destructive-ask-assert.sh
#
# Regression suite for repo#1700: a correct `ask` failed the force-scope suite
# on a pull request that touched neither the guard nor its tests. Two faults
# met.
#
#   1. force_op_possible(), the guard's force precheck, fed `grep -qE` from
#      `echo "$scan" |`. grep -q exits at its first match, so an echo with
#      lines left to write met a closed pipe and, where SIGPIPE is ignored,
#      printed `echo: write error: Broken pipe` on the hook's stderr.
#   2. assert_ask and assert_ask_env in lib/guard-destructive-harness.sh read
#      the decision from a capture that held stderr as well as stdout. That
#      one line ahead of the JSON stopped jq from parsing it.
#
# Part 1 lifts force_op_possible() out of the guard by name and calls it with
# SIGPIPE ignored on the recovery command of the failed case, its last line
# padded far past any pipe buffer so the outcome does not depend on timing. A
# control runs the pipe spelling over the same text, to prove the fixture
# still trips it on this host.
#
# Part 2 points the harness at a stub guard that prints a canned decision on
# stdout and a canned warning on stderr, and checks the verdict and the FAIL
# block of both helpers.
#
# Delegated from run.sh; runnable standalone:
#   ./hooks/repo/tests/test-guard-destructive-ask-assert.sh
# Exit status: 0 if all cases pass, 1 otherwise.
#
# Portability: bash 3.2 clean (macOS stock).

set -euo pipefail

TESTS_DIR="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/guard-destructive-harness.sh
. "$TESTS_DIR/lib/guard-destructive-harness.sh"
# shellcheck source=../../../commands/repo/tests/lib/assert.sh
. "$TESTS_DIR/../../../commands/repo/tests/lib/assert.sh"

NL=$'\n'

# =========================================================================
# Part 1: the force precheck
# =========================================================================

echo "-- the force precheck with SIGPIPE ignored --"

# Lifted from the guard the harness selected, so a run against a pre-fix copy
# (LOOM_GUARD_OVERRIDE) reports that copy's precheck.
PRECHECK_SRC="$(sed -n '/^force_op_possible() {$/,/^}$/p' "$GUARD")"
if [[ -n "$PRECHECK_SRC" ]]; then
    ok "force_op_possible() lifts from the guard by name"
else
    no "force_op_possible() lifts from the guard by name" "no top-level definition in $GUARD"
fi
eval "$PRECHECK_SRC"

# The recovery command of the case that failed (recovery_command in
# test-guard-destructive-force-scope.sh): `--hard` is on line three of four.
# shellcheck disable=SC2016  # command text for the guard, never expanded here
RECOVERY='WORKTREE_ABS="$(pwd)"
git -C "$WORKTREE_ABS" fetch origin
git -C "$WORKTREE_ABS" reset --hard origin/main
git -C "$WORKTREE_ABS" branch --set-upstream-to=origin/main'
# 1 MiB on the last line: many times any host's pipe buffer (64 KiB on Linux,
# 16 KiB on macOS), so a writer cannot finish before grep -q has exited on
# line three.
PAD="$(printf '%1048576s' '')"
LONG="$RECOVERY$PAD"
LONG_SOFT="${RECOVERY/--hard/--soft}$PAD"

# precheck <function> <text> -> $precheck_rc and $precheck_err: the status and
# the stderr of one call made the way the guard makes it, without errexit or
# pipefail, and with SIGPIPE ignored as on the runner that failed.
precheck() {
    precheck_rc=0
    precheck_err="$( ( set +e +o pipefail; trap '' PIPE; "$1" "$2" ) 2>&1 >/dev/null )" || precheck_rc=$?
}

# The spelling the precheck used to end in.
pipe_form() { echo "$1" | grep -qE -- '--hard'; }  # loom:pipe-grep-ok

precheck pipe_form "$LONG"
if [[ $precheck_rc -eq 0 && -n "$precheck_err" ]]; then
    ok "control: the pipe spelling matches the padded command and writes a diagnostic on stderr"
else
    no "control: the pipe spelling matches the padded command and writes a diagnostic on stderr" \
        "status $precheck_rc, stderr [$precheck_err]: the fixture does not trip the early close here, so the cases below prove nothing"
fi

precheck force_op_possible "$RECOVERY"
assert_eq "the recovery command is a possible force operation" "0" "$precheck_rc"
assert_eq "... and the precheck writes nothing on stderr" "" "$precheck_err"

precheck force_op_possible "$LONG"
assert_eq "with a 1 MiB last line it still matches on line three" "0" "$precheck_rc"
assert_eq "... and still writes nothing on stderr" "" "$precheck_err"

precheck force_op_possible "$LONG_SOFT"
assert_eq "the same text with --soft in place of --hard stays a nonmatch" "1" "$precheck_rc"
assert_eq "... and a nonmatch is silent too" "" "$precheck_err"

# =========================================================================
# Part 2: assert_ask and assert_ask_env
# =========================================================================

echo ""
echo "-- assert_ask and assert_ask_env: the decision is stdout alone --"

# A guard that prints what the case hands it: STUB_STDERR on stderr, then
# STUB_STDOUT on stdout.
unset STUB_STDOUT STUB_STDERR
STUB_GUARD="$TEST_REPO/stub-guard"
cat > "$STUB_GUARD" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
[[ -z "${STUB_STDERR:-}" ]] || printf '%s\n' "$STUB_STDERR" >&2
[[ -z "${STUB_STDOUT:-}" ]] || printf '%s\n' "$STUB_STDOUT"
exit 0
STUB
chmod +x "$STUB_GUARD"
GUARD="$STUB_GUARD"

# decision_json <decision> -> the object the guard prints for that decision
decision_json() {
    jq -cn --arg d "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse",
        permissionDecision: $d, permissionDecisionReason: "fixture"}}'
}
ASK="$(decision_json ask)"
DENY="$(decision_json deny)"
ASK_NO_EVENT="$(jq -c 'del(.hookSpecificOutput.hookEventName)' <<<"$ASK")"
ASK_OTHER_EVENT="$(jq -c '.hookSpecificOutput.hookEventName = "PostToolUse"' <<<"$ASK")"
# The line the failed run captured ahead of the decision.
WARNING="guard-destructive.sh: line 19290: echo: write error: Broken pipe"

# run_case <helper> <args...> -> $out: what the helper printed. The helper runs
# in a subshell, so the counters it moves stay out of this suite's totals.
run_case() {
    out="$( ( "$@" ) 2>&1 )" || true
}

# stub_case <helper> <stdout> <stderr> -> $out for one call of the helper on a
# guard that prints those two texts. assert_ask_env hands the decision over in
# its env assignment, so its cases also show the assignment reaching the guard.
stub_case() {
    if [[ "$1" == assert_ask_env ]]; then
        STUB_STDERR="$3" run_case assert_ask_env "case" "STUB_STDOUT=$2" "git reset --hard"
    else
        STUB_STDOUT="$2" STUB_STDERR="$3" run_case assert_ask "case" "git reset --hard"
    fi
}

# expect_verdict <PASS|FAIL> <label> -> one case: the helper's own verdict line,
# the first line of $out, says PASS or FAIL as expected.
expect_verdict() {
    local got=""
    case "${out%%"$NL"*}" in
        *PASS*": case") got=PASS ;;
        *FAIL*": case") got=FAIL ;;
    esac
    if [[ "$got" == "$1" ]]; then
        ok "$2"
    else
        no "$2" "expected the helper to report $1; it reported ${got:-no case line}:$NL$out"
    fi
}

for helper in assert_ask assert_ask_env; do
    stub_case "$helper" "$ASK" ""
    expect_verdict PASS "$helper: an ask with nothing on stderr passes"

    stub_case "$helper" "$ASK" "$WARNING"
    expect_verdict PASS "$helper: an ask with a warning on stderr passes"

    stub_case "$helper" "$DENY" "$WARNING"
    expect_verdict FAIL "$helper: a denial with a warning on stderr fails (wrong-decision control)"
    assert_contains "$helper: ... the FAIL block shows the decision it got" "$out" '"permissionDecision":"deny"'
    assert_contains "$helper: ... and keeps the warning, labelled as stderr" "$out" "Stderr: $WARNING"

    stub_case "$helper" "$DENY" ""
    expect_verdict FAIL "$helper: a denial with nothing on stderr fails"

    stub_case "$helper" "" "$WARNING"
    expect_verdict FAIL "$helper: an empty stdout fails"

    stub_case "$helper" "" "$ASK"
    expect_verdict FAIL "$helper: an ask printed on stderr is not a decision"

    stub_case "$helper" "{}" "$WARNING"
    expect_verdict FAIL "$helper: JSON without a decision fails"

    stub_case "$helper" "not json" "$WARNING"
    expect_verdict FAIL "$helper: a stdout that is not JSON fails"

    stub_case "$helper" "$WARNING$NL$ASK" ""
    expect_verdict FAIL "$helper: a stray line ahead of the decision on stdout fails"

    # Claude Code reads one object that names its event; the guard's header
    # calls anything else invalid output. An `ask` in such a stdout is no answer.
    stub_case "$helper" "$DENY$NL$ASK" "$WARNING"
    expect_verdict FAIL "$helper: a denial ahead of the ask on stdout fails"

    stub_case "$helper" "{}$NL$ASK" "$WARNING"
    expect_verdict FAIL "$helper: an empty object ahead of the ask on stdout fails"

    stub_case "$helper" "$ASK$NL$ASK" "$WARNING"
    expect_verdict FAIL "$helper: the ask printed twice on stdout fails"

    stub_case "$helper" "$ASK_NO_EVENT" "$WARNING"
    expect_verdict FAIL "$helper: an ask without hookEventName fails"

    stub_case "$helper" "$ASK_OTHER_EVENT" "$WARNING"
    expect_verdict FAIL "$helper: an ask for another hook event fails"
done

print_summary
