#!/usr/bin/env bash

set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
ASSERT_SH="$SCRIPT_DIR/../../../commands/repo/tests/lib/assert.sh"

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

MIGRATED_SUITES=(
    commands/repo/tests/test-branches-loss-check.sh
    commands/repo/tests/test-changelog-merged-work-check.sh
    commands/repo/tests/test-changelog-version-heading.sh
    commands/repo/tests/test-check-label-descriptions.sh
    commands/repo/tests/test-early-sync-switch.sh
    commands/repo/tests/test-git-fixture-hermeticity.sh
    commands/repo/tests/test-gitignore-anchoring.sh
    commands/repo/tests/test-global-install.sh
    commands/repo/tests/test-guard-entry-forms.sh
    commands/repo/tests/test-install-dev-to-copy.sh
    commands/repo/tests/test-installer-contract.sh
    commands/repo/tests/test-linked-install.sh
    commands/repo/tests/test-loom-quarantine-destination.sh
    commands/repo/tests/test-no-positional-params.sh
    commands/repo/tests/test-release-cargo-workspace.sh
    commands/repo/tests/test-release-notes-extraction.sh
    commands/repo/tests/test-release-npm-commit.sh
    commands/repo/tests/test-release-preflight-branch.sh
    commands/repo/tests/test-release-push-atomic.sh
    commands/repo/tests/test-release-reachable-tag.sh
    commands/repo/tests/test-release-selfcommit-arms.sh
    commands/repo/tests/test-release-version-citation-check.sh
    commands/repo/tests/test-repo-scrub-forks.sh
    commands/repo/tests/test-reset-stash-untracked.sh
    commands/repo/tests/test-resync-ignore.sh
    commands/repo/tests/test-resync-installed.sh
    commands/repo/tests/test-scrub-contract.sh
    commands/repo/tests/test-tidy-keep-tiers.sh
    commands/repo/tests/test-tidy-mcp-dist-demotion.sh
    commands/repo/tests/test-tidy-scan-batching.sh
    commands/repo/tests/test-update-tools-landing.sh
    commands/repo/tests/test-verify-fix-persistence.sh
    commands/repo/tests/test-version-script.sh
    hooks/repo/tests/test-guard-engine.sh
    hooks/repo/tests/test-guard-engine-heredoc-confinement.sh
    hooks/repo/tests/test-install-claude-md-markers.sh
    hooks/repo/tests/test-install-codex-skill.sh
    hooks/repo/tests/test-install-guard-coexistence.sh
    hooks/repo/tests/test-install-sessionstart-abs-spelling.sh
    hooks/repo/tests/test-install-sidecar-untracking.sh
    hooks/repo/tests/test-no-bare-cd-dirname.sh
    hooks/repo/tests/test-no-pipe-grep-q.sh
    hooks/repo/tests/test-session-start-handoff.sh
    hooks/repo/tests/test-shell-wrapper.sh
    hooks/repo/tests/test-skill-parity.sh
    hooks/repo/tests/test-uninstall-gitignore-rules.sh
)

REPRESENTATIVE_SUITES=(
    commands/repo/tests/test-changelog-version-heading.sh
    hooks/repo/tests/test-shell-wrapper.sh
)

make_mock_bin() {
    local dir="$1" mode="$2" with_rm="${3:-yes}"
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
        notdir-ok)
            cat > "$dir/mktemp" <<'EOF'
#!/bin/sh
printf '%s\n' "$MOCK_NOTDIR_PATH"
EOF
            ;;
        canon-fail)
            cat > "$dir/mktemp" <<'EOF'
#!/bin/sh
mkdir "$MOCK_CANON_DIR" && printf '%s\n' "$MOCK_CANON_DIR"
EOF
            ;;
        relative-ok)
            cat > "$dir/mktemp" <<'EOF'
#!/bin/sh
mkdir "rel link/scratch dir" && printf '%s\n' "rel link/scratch dir"
EOF
            ;;
    esac
    chmod +x "$dir/mktemp"
    if [[ "$with_rm" == "yes" ]]; then
        cat > "$dir/rm" <<'EOF'
#!/bin/sh
if [ -n "${MOCK_RM_LOG:-}" ]; then
    printf 'rm' >> "$MOCK_RM_LOG"
    for arg in "$@"; do
        printf '|%s' "$arg" >> "$MOCK_RM_LOG"
    done
    printf '\n' >> "$MOCK_RM_LOG"
fi
exit 0
EOF
        chmod +x "$dir/rm"
    fi
}

write_cd_stub() {
    cat > "$1" <<'EOF'
cd() {
    local arg
    for arg in "$@"; do
        case "$arg" in -*) continue ;; esac
        if [[ "$arg" == "$MOCK_CANON_DIR" ]]; then
            echo "mock-cd: cannot enter scratch directory" >&2
            return 1
        fi
    done
    builtin cd "$@"
}
EOF
}

write_alloc_probe() {
    cat > "$1" <<'EOF'
. "$1" && alloc_scratch
EOF
}

run_suite() {
    local suite="$1" mode="$2"
    local stdout_file stderr_file
    CASE_DIR="$SCRATCH/cases/${suite//\//__}-$mode"
    WORKDIR="$CASE_DIR/work"
    MOCK_CANON_DIR="$CASE_DIR/canon parent/scratch dir"
    RM_LOG="$CASE_DIR/rm.log"
    stdout_file="$CASE_DIR/stdout.txt"
    stderr_file="$CASE_DIR/stderr.txt"
    RC=0

    make_mock_bin "$CASE_DIR/bin" "$mode"
    mkdir -p "$WORKDIR"
    if [[ "$mode" == "notdir-ok" ]]; then
        : > "$CASE_DIR/notdir"
    fi
    if [[ "$mode" == "canon-fail" ]]; then
        mkdir -p "$CASE_DIR/canon parent"
        write_cd_stub "$CASE_DIR/cd-stub.sh"
    fi
    printf 'keep-me\n' > "$WORKDIR/sentinel"
    : > "$RM_LOG"

    (
        cd "$WORKDIR" || exit 99
        unset BASH_ENV
        if [[ "$mode" == "canon-fail" ]]; then
            PATH="$CASE_DIR/bin:$PATH" \
                MOCK_RM_LOG="$RM_LOG" \
                MOCK_CANON_DIR="$MOCK_CANON_DIR" \
                MOCK_NOTDIR_PATH="$CASE_DIR/notdir" \
                BASH_ENV="$CASE_DIR/cd-stub.sh" \
                "$BASH_BIN" "$REPO_ROOT/$suite"
        else
            PATH="$CASE_DIR/bin:$PATH" \
                MOCK_RM_LOG="$RM_LOG" \
                MOCK_CANON_DIR="$MOCK_CANON_DIR" \
                MOCK_NOTDIR_PATH="$CASE_DIR/notdir" \
                "$BASH_BIN" "$REPO_ROOT/$suite"
        fi
    ) >"$stdout_file" 2>"$stderr_file" || RC=$?

    OUT_TEXT="$(cat "$stdout_file")"
    ERR_TEXT="$(cat "$stderr_file")"
    RM_CALLS="$(cat "$RM_LOG")"
}

assert_caller_intact() {
    if [[ -d "$WORKDIR" && -f "$WORKDIR/sentinel" ]]; then
        assert_eq "$1: sentinel file intact" "keep-me" "$(cat "$WORKDIR/sentinel")"
        assert_eq "$1: working directory unmodified" "sentinel" "$(ls -A "$WORKDIR")"
    else
        no "$1: sentinel file intact" "workdir or sentinel missing at $WORKDIR/sentinel"
    fi
}

check_suite_failure() {
    local suite="$1" mode="$2" expect_mktemp_msg="$3"
    local label="$suite ($mode)"
    run_suite "$suite" "$mode"

    if [[ "$RC" -ne 0 ]]; then
        ok "$label: exits nonzero ($RC)"
    else
        no "$label: exits nonzero" "got exit 0"
    fi

    case "$mode" in
        canon-fail)
            if [[ -d "$MOCK_CANON_DIR" ]]; then
                ok "$label: mktemp created a directory before cd failed"
            else
                no "$label: mktemp created a directory before cd failed" "no directory at $MOCK_CANON_DIR"
            fi
            assert_contains "$label: prints FATAL canonicalization diagnostic to stderr" "$ERR_TEXT" "FATAL: failed to canonicalize scratch directory"
            assert_contains "$label: preserves cd failure on stderr" "$ERR_TEXT" "mock-cd:"
            assert_eq "$label: rollback removes only the directory mktemp created" "rm|-rf|--|$MOCK_CANON_DIR" "$RM_CALLS"
            ;;
        *)
            assert_contains "$label: prints FATAL allocation diagnostic to stderr" "$ERR_TEXT" "FATAL: failed to allocate scratch directory"
            if [[ -n "$expect_mktemp_msg" ]]; then
                assert_contains "$label: preserves mktemp stderr diagnostic" "$ERR_TEXT" "$expect_mktemp_msg"
            fi
            assert_eq "$label: no rm call recorded" "" "$RM_CALLS"
            ;;
    esac

    assert_eq "$label: runs no checks (stdout empty)" "" "$OUT_TEXT"
    assert_caller_intact "$label"
}

strip_ansi() { printf '%s\n' "$1" | sed $'s/\033\\[[0-9;]*m//g'; }

summary_count() { strip_ansi "$2" | awk -v f="$1:" '$1 == f { n = $2 } END { print n }'; }

check_suite_success() {
    local suite="$1"
    local label="$suite (success)"
    local case_dir="$SCRATCH/cases/${suite//\//__}-success"
    local tmp_parent="$case_dir/scratch parent"
    local rc=0 out_text

    WORKDIR="$case_dir/work"
    mkdir -p "$WORKDIR" "$tmp_parent"
    printf 'keep-me\n' > "$WORKDIR/sentinel"

    (
        cd "$WORKDIR" || exit 99
        unset BASH_ENV
        CDPATH=".:$case_dir" TMPDIR="$tmp_parent" "$BASH_BIN" "$REPO_ROOT/$suite"
    ) >"$case_dir/stdout.txt" 2>"$case_dir/stderr.txt" || rc=$?
    out_text="$(cat "$case_dir/stdout.txt")"

    if [[ "$rc" -eq 0 ]]; then
        ok "$label: exits 0"
    else
        no "$label: exits 0" "got exit $rc"
    fi
    assert_eq "$label: reports no failed check" "0" "$(summary_count Failed "$out_text")"
    assert_eq "$label: cleanup trap emptied the scratch parent" "" "$(ls -A "$tmp_parent")"
    assert_not_contains "$label: no CDPATH echo of the scratch directory in the output" "$out_text" "$tmp_parent"
    assert_caller_intact "$label"
}

check_allocator_relative() {
    local label="alloc_scratch (relative result under CDPATH)"
    local case_dir="$SCRATCH/cases/allocator-relative"
    local workdir="$case_dir/work"
    local real_parent="$case_dir/real parent"
    local expected rc=0 out_text err_text

    mkdir -p "$workdir" "$real_parent"
    ln -s "$real_parent" "$workdir/rel link"
    make_mock_bin "$case_dir/bin" "relative-ok"
    write_alloc_probe "$case_dir/probe.sh"
    expected="$(CDPATH='' cd -- "$real_parent" && pwd -P)/scratch dir"

    (
        cd "$workdir" || exit 99
        unset BASH_ENV
        PATH="$case_dir/bin:$PATH" CDPATH=. "$BASH_BIN" "$case_dir/probe.sh" "$ASSERT_SH"
    ) >"$case_dir/stdout.txt" 2>"$case_dir/stderr.txt" || rc=$?
    out_text="$(cat "$case_dir/stdout.txt")"
    err_text="$(cat "$case_dir/stderr.txt")"

    if [[ "$rc" -eq 0 ]]; then
        ok "$label: exits 0"
    else
        no "$label: exits 0" "got exit $rc"
    fi
    assert_eq "$label: prints nothing on stderr" "" "$err_text"
    assert_eq "$label: prints one line: the physical path" "$expected" "$out_text"
    if [[ -n "$out_text" && -d "$out_text" ]]; then
        ok "$label: names an existing directory"
    else
        no "$label: names an existing directory" "no directory at [$out_text]"
    fi
    rm -rf -- "$real_parent/scratch dir"
}

check_allocator_canon_rollback() {
    local label="alloc_scratch (canonicalization rollback removes allocated dir)"
    local case_dir="$SCRATCH/cases/allocator-canon-rollback"
    local parent="$case_dir/canon parent"
    local target="$parent/scratch dir"
    local rc=0 out_text err_text

    WORKDIR="$case_dir/work"
    mkdir -p "$WORKDIR" "$parent"
    printf 'keep-me\n' > "$WORKDIR/sentinel"
    printf 'keep-sibling\n' > "$parent/sibling"
    make_mock_bin "$case_dir/bin" "canon-fail" "no"
    write_cd_stub "$case_dir/cd-stub.sh"
    write_alloc_probe "$case_dir/probe.sh"

    (
        cd "$WORKDIR" || exit 99
        PATH="$case_dir/bin:$PATH" MOCK_CANON_DIR="$target" BASH_ENV="$case_dir/cd-stub.sh" \
            "$BASH_BIN" "$case_dir/probe.sh" "$ASSERT_SH"
    ) >"$case_dir/stdout.txt" 2>"$case_dir/stderr.txt" || rc=$?
    out_text="$(cat "$case_dir/stdout.txt")"
    err_text="$(cat "$case_dir/stderr.txt")"

    if [[ "$rc" -ne 0 ]]; then
        ok "$label: exits nonzero ($rc)"
    else
        no "$label: exits nonzero" "got exit 0"
    fi
    assert_eq "$label: emits no path on stdout" "" "$out_text"
    assert_contains "$label: prints FATAL canonicalization diagnostic to stderr" "$err_text" "FATAL: failed to canonicalize scratch directory"
    if [[ ! -e "$target" ]]; then
        ok "$label: removes the allocated directory"
    else
        no "$label: removes the allocated directory" "directory still exists at $target"
    fi
    assert_eq "$label: leaves sibling untouched" "keep-sibling" "$(cat "$parent/sibling")"
    assert_caller_intact "$label"
}

echo "scratch allocation failure regression test suite"
echo "================================================"

echo "-- completeness: the list of callers matches the tree --"
adopters="$(
    for dir in commands/repo/tests hooks/repo/tests; do
        for f in "$REPO_ROOT/$dir"/*.sh; do
            rel="$dir/$(basename "$f")"
            [[ "$rel" == "hooks/repo/tests/test-scratch-alloc-failure.sh" ]] && continue
            if grep -q 'alloc_scratch' "$f"; then
                printf '%s\n' "$rel"
            fi
        done
    done | sort
)"
assert_eq "every suite that calls alloc_scratch() is exercised here" \
    "$(printf '%s\n' "${MIGRATED_SUITES[@]}" | sort)" "$adopters"

echo "-- the allocator: relative result under CDPATH and canonicalization rollback --"
check_allocator_relative
check_allocator_canon_rollback

echo "-- noisy allocation failure: every caller --"
for suite in "${MIGRATED_SUITES[@]}"; do
    check_suite_failure "$suite" "fail" "mock-mktemp: read-only file system"
done

echo "-- other allocation failures and a failed canonicalization: representative callers --"
for suite in "${REPRESENTATIVE_SUITES[@]}"; do
    check_suite_failure "$suite" "silent-fail" ""
    check_suite_failure "$suite" "empty-ok" ""
    check_suite_failure "$suite" "notdir-ok" ""
    check_suite_failure "$suite" "canon-fail" ""
done

echo "-- success: a scratch parent with spaces and an exported CDPATH --"
check_suite_success "commands/repo/tests/test-changelog-version-heading.sh"
check_suite_success "hooks/repo/tests/test-no-bare-cd-dirname.sh"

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
