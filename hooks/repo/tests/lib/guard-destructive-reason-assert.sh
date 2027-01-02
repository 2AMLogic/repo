#!/usr/bin/env bash
# guard-destructive-reason-assert.sh -- assert_ask_reason_matches and the two
# print helpers of a reason assertion's FAIL block, defined once for every
# suite that calls them (repo#1673).
#
# Sourced, never executed, by test-guard-destructive.sh, by
# guard-destructive-harness.sh for test-guard-destructive-force-scope.sh, and
# by test-guard-destructive-reason-assert.sh, which checks the verdicts and the
# FAIL block printed here. The two suites each carried a copy of the assertion,
# fixed one at a time for the same flake (repo#1178, repo#1198): the harness's
# still labeled character counts as bytes and started the later lines of a
# multi-line command or reason at column 0.
#
# The sourcing suite supplies:
#   run_guard <cmd> [cwd]   prints the guard's output; an empty or omitted
#                           <cwd> means the suite's own default directory
#   PASS FAIL TOTAL         its counters
#   RED GREEN NC            its color escapes
#
# Portability: bash 3.2 clean (macOS stock). No associative arrays, no ${x,,}.

# print_labeled <label> <text>: one `       <label>: <text>` line, with each
# further line of a multi-line <text> indented under it, so that no line of a
# FAIL block starts at column 0: run.sh's print_failures used to drop the rest
# of a block there (repo#1555).
print_labeled() {
    printf '       %s: %s\n' "$1" "$2" | sed '1!s/^/                /'
}

# print_raw <what> <text>: the captured bytes, escaped onto one indented line.
# The length is a real byte count: ${#var} counts characters in a UTF-8 locale
# (repo#1198), and wc -c reads to EOF, so this pipe has no early-exit reader.
print_raw() {
    printf '       Raw %s (%s bytes): %q\n' "$1" "$(printf %s "$2" | wc -c | tr -d ' ')" "$2"
}

# Assert the guard asks AND the ask reason matches an extended regex.
# assert_ask_reason_matches <description> <cmd> <pattern> [cwd]
assert_ask_reason_matches() {
    local description="$1"
    local cmd="$2"
    local pattern="$3"
    TOTAL=$((TOTAL + 1))

    local output reason decision decision_ok=0
    # The default directory is run_guard's to choose: REPO_ROOT in one suite,
    # the harness's throwaway TEST_REPO in the other.
    output=$(run_guard "$cmd" "${4:-}") || true
    reason=$(jq -r '.hookSpecificOutput.permissionDecisionReason // empty' <<<"$output" 2>/dev/null) || reason=""
    if jq -e '.hookSpecificOutput.permissionDecision == "ask"' >/dev/null 2>&1 <<<"$output"; then
        decision_ok=1
    fi

    if [[ "$decision_ok" -eq 1 ]] && grep -qE "$pattern" <<<"$reason"; then
        PASS=$((PASS + 1))
        echo -e "  ${GREEN}PASS${NC}: $description"
    else
        FAIL=$((FAIL + 1))
        echo -e "  ${RED}FAIL${NC}: $description"
        print_labeled Command "$cmd"
        print_labeled Expected "ask with reason matching /$pattern/"
        if [[ -z "$output" ]]; then
            echo "       Failed condition: the guard printed no output"
        elif ! jq -e . >/dev/null 2>&1 <<<"$output"; then
            echo "       Failed condition: the captured output is not parseable JSON"
        elif [[ "$decision_ok" -eq 0 ]]; then
            decision=$(jq -r '.hookSpecificOutput.permissionDecision // "null"' <<<"$output" 2>/dev/null) || decision="null"
            echo "       Failed condition: permissionDecision is not \"ask\" (got: $decision)"
        else
            echo "       Failed condition: the reason does not match the pattern"
        fi
        print_raw reason "$reason"
        print_raw output "$output"
    fi
}
