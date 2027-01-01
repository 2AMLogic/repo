#!/usr/bin/env bash
# guard-allow-assert.sh -- the allow verdict behind assert_allow and
# assert_allow_env, in test-guard-destructive.sh and in
# guard-destructive-harness.sh (repo#1677).
#
# Sourced, never executed. The sourcing suite supplies make_input, GUARD, the
# TOTAL/PASS/FAIL counters and the RED/GREEN/NC colours.
#
# The guard allows by exiting 0 with nothing on stdout; ask and deny are its
# only decision objects (hooks/repo/guard-destructive.sh, STABLE INTERFACE). So
# the verdict reads the exit status and whether stdout holds a byte, and parses
# nothing. stdout goes to a file of its own: a command substitution drops a
# lone newline, and with stderr mixed in, a warning ahead of a denial stopped
# jq parsing, which the former negated jq lookup counted as an allow.
#
# Portability: bash 3.2 clean (macOS stock).

# One capture directory per suite process, so concurrent partitions never share
# a file. A failed allocation stops the suite here, before any case can write
# to a path built from an empty name.
if ! GUARD_ALLOW_CAPTURE_DIR="$(mktemp -d 2>/dev/null || mktemp -d -t guard-allow)" \
    || [[ -z "$GUARD_ALLOW_CAPTURE_DIR" || ! -d "$GUARD_ALLOW_CAPTURE_DIR" ]]; then
    echo "guard-allow-assert: capture-directory allocation failed (mktemp -d)" >&2
    exit 1
fi

# guard_allow_show <label> <file>: the file's byte count, then its first 2000
# bytes escaped onto one indented line. The C locale escapes every byte outside
# ASCII, so a cut inside a character still leaves text run.sh's sed can read.
# The x keeps the trailing newlines a command substitution drops.
guard_allow_show() (
    LC_ALL=C
    text="$(head -c 2000 "$2"; printf x)"
    printf '       %s (%s bytes): %q\n' "$1" "$(wc -c <"$2" | tr -d ' ')" "${text%x}"
)

# guard_assert_allow <description> <env assignment or ""> <command> <cwd> <context>
#
# Counts one case: PASS exactly when the guard exits 0 and leaves stdout empty.
# stderr is shown on a FAIL and never judged, so a warning neither hides a
# denial nor fails an allow. <context> is the Command: line of the FAIL block.
guard_assert_allow() {
    local description="$1" env_kv="$2" cmd="$3" cwd="$4" context="$5"
    local out="$GUARD_ALLOW_CAPTURE_DIR/stdout" err="$GUARD_ALLOW_CAPTURE_DIR/stderr"
    local exit_code=0
    TOTAL=$((TOTAL + 1))
    if [[ -n "$env_kv" ]]; then
        make_input "$cmd" "$cwd" | env "$env_kv" "$GUARD" >"$out" 2>"$err" || exit_code=$?
    else
        make_input "$cmd" "$cwd" | "$GUARD" >"$out" 2>"$err" || exit_code=$?
    fi
    if [[ $exit_code -eq 0 && ! -s "$out" ]]; then
        PASS=$((PASS + 1))
        echo -e "  ${GREEN}PASS${NC}: $description"
    else
        FAIL=$((FAIL + 1))
        echo -e "  ${RED}FAIL${NC}: $description"
        printf '       Command: %s\n' "$context"
        echo "       Expected: allow (exit 0, nothing on stdout)"
        echo "       Exit code: $exit_code"
        guard_allow_show stdout "$out"
        guard_allow_show stderr "$err"
    fi
}
