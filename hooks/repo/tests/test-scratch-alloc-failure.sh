#!/usr/bin/env bash

set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

source "$SCRIPT_DIR/../../../commands/repo/tests/lib/assert.sh"

if ! SCRATCH_RAW="$(mktemp -d)" || [[ -z "$SCRATCH_RAW" || ! -d "$SCRATCH_RAW" ]]; then
    echo "FATAL: failed to allocate scratch directory (mktemp -d)" >&2
    exit 1
fi
if ! SCRATCH="$(CDPATH='' cd -- "$SCRATCH_RAW" && pwd -P)" || [[ -z "$SCRATCH" ]]; then
    rm -rf -- "$SCRATCH_RAW" 2>/dev/null || true
    echo "FATAL: failed to canonicalize scratch directory: $SCRATCH_RAW" >&2
    exit 1
fi
trap 'rm -rf "$SCRATCH"' EXIT

BASH_BIN="${BASH:-bash}"

make_mock_bin() {
    local dir="$1" mode="$2"
    mkdir -p "$dir"
    case "$mode" in
        fail)
            cat > "$dir/mktemp" <<'EOF'
#!/bin/sh
echo "mock-mktemp: read-only file system" >&2
exit 1
EOF
            ;;
        silent-fail)
            cat > "$dir/mktemp" <<'EOF'
#!/bin/sh
exit 1
EOF
            ;;
        empty-ok)
            cat > "$dir/mktemp" <<'EOF'
#!/bin/sh
exit 0
EOF
            ;;
    esac
    cat > "$dir/rm" <<'EOF'
#!/bin/sh
if [ -n "${MOCK_RM_LOG:-}" ]; then
    printf 'rm' >> "$MOCK_RM_LOG"
    for arg in "$@"; do
        printf ' %s' "$arg" >> "$MOCK_RM_LOG"
    done
    printf '\n' >> "$MOCK_RM_LOG"
fi
exit 0
EOF
    chmod +x "$dir/mktemp" "$dir/rm"
}

check_suite_failure() {
    local suite="$1" mode="$2" expect_alloc_msg="$3"
    local label="$suite ($mode)"
    local suite_path="$REPO_ROOT/hooks/repo/tests/$suite"
    local case_dir="$SCRATCH/${suite%.sh}-${mode}"
    local mock_bin="$case_dir/bin"
    local workdir="$case_dir/work"
    local rm_log="$case_dir/rm.log"
    local out_file="$case_dir/stdout.txt"
    local err_file="$case_dir/stderr.txt"
    local rc=0 out_text err_text rm_calls entries

    make_mock_bin "$mock_bin" "$mode"
    mkdir -p "$workdir"
    printf 'keep-me\n' > "$workdir/sentinel"
    : > "$rm_log"

    (
        cd "$workdir" || exit 99
        PATH="$mock_bin:$PATH" MOCK_RM_LOG="$rm_log" "$BASH_BIN" "$suite_path"
    ) >"$out_file" 2>"$err_file" || rc=$?

    out_text="$(cat "$out_file")"
    err_text="$(cat "$err_file")"
    rm_calls="$(cat "$rm_log")"

    if [[ "$rc" -ne 0 ]]; then
        ok "$label: exits nonzero ($rc)"
    else
        no "$label: exits nonzero" "got exit 0"
    fi

    assert_contains "$label: prints allocation failure diagnostic to stderr" "$err_text" "failed to allocate scratch directory"
    if [[ -n "$expect_alloc_msg" ]]; then
        assert_contains "$label: preserves mktemp stderr diagnostic" "$err_text" "$expect_alloc_msg"
    fi
    assert_eq "$label: runs no checks (stdout empty)" "" "$out_text"

    if [[ -d "$workdir" && -f "$workdir/sentinel" ]]; then
        assert_eq "$label: sentinel file intact" "keep-me" "$(cat "$workdir/sentinel")"
        entries="$(ls -A "$workdir")"
        assert_eq "$label: working directory unmodified" "sentinel" "$entries"
    else
        no "$label: sentinel file intact" "workdir or sentinel missing at $workdir/sentinel"
    fi

    assert_eq "$label: no rm call recorded" "" "$rm_calls"
}

echo "scratch allocation failure regression test suite"
echo "================================================"

for suite in \
    test-no-bare-cd-dirname.sh \
    test-no-pipe-grep-q.sh \
    test-guard-engine.sh; do
    check_suite_failure "$suite" "fail" "mock-mktemp: read-only file system"
done

check_suite_failure "test-no-bare-cd-dirname.sh" "silent-fail" ""
check_suite_failure "test-no-bare-cd-dirname.sh" "empty-ok" ""

echo ""
echo "========================================="
echo "  Total:  $TOTAL"
printf "  %bPassed%b: %s\n" "$GREEN" "$NC" "$PASS"
printf "  %bFailed%b: %s\n" "$RED" "$NC" "$FAIL"
echo "========================================="

if [[ $FAIL -gt 0 ]]; then
    printf "\n%bTESTS FAILED%b\n" "$RED" "$NC"
    exit 1
fi
printf "\n%bALL TESTS PASSED%b\n" "$GREEN" "$NC"
exit 0
