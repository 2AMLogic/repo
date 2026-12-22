#!/usr/bin/env bash
# Test suite for the merged-work coverage check documented in
# commands/repo/release.md Phase 5 step 2 — the advisory check that flags a
# merged PR in the release range whose #N appears nowhere in the CHANGELOG.md
# entry Phase 5 step 1 just inserted.
#
# Usage: ./commands/repo/tests/test-changelog-merged-work-check.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-release-version-citation-check.sh:
# pure bash, no test framework, PASS/FAIL/TOTAL counters, a scratch-git
# fixture harness, and a doc-drift block pinning this file's prose against
# what this suite implements. `pnpm test` delegates to this file via
# hooks/repo/tests/run.sh.
#
# The block is pasted into whatever shell runs the release, so the cases at
# the end run it under bash and under `zsh -f` (repo#1502). Bash word-splits
# an unquoted scalar and zsh does not: `for sha in $commits` handed zsh one
# argument holding every SHA, Git rejected it, the unchecked read looked like
# a filtered-out commit, and the check reported every PR covered.
#
# WHY THIS FILE EXISTS (repo#229): Phase 1.5's CHANGELOG completeness gate
# checks one direction only — for each of the last ~5 SHIPPED tags, does
# CHANGELOG.md have a matching version header? It does not check the reverse:
# does the work merged since the last tag have an entry at ALL? At v0.9.0, 41
# commits shipped since v0.8.1 and roughly 13 PRs of real user-facing work had
# no CHANGELOG line anywhere — including two safety-relevant regressions
# (#182: EC2 instances launched with KeyName: None, unreachable by SSH by
# design; #171: `down` could terminate a repurposed fleet host's disk with no
# guard). Both shipped silently and were caught only because the operator
# asked for the gap to be closed by hand.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
RELEASE_MD="$REPO_ROOT/commands/repo/release.md"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see lib/assert.sh (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"

# Fixture hermeticity (repo#518): a Loom-dispatched session exports
# core.hooksPath via GIT_CONFIG_* env pairs pointing at loom-daemon's
# provenance hooks, which the fixture repos below would otherwise inherit —
# the commit-msg hook appends `Loom-Story: <repo>#<N>` trailers, injecting a #N
# that case 5 (a commit citing NO number) asserts is absent. See
# lib/git-fixture.sh for the full mechanism.
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

if [[ ! -f "$RELEASE_MD" ]]; then
    echo "FATAL: release.md not found at $RELEASE_MD" >&2
    exit 1
fi

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# The interactive confirmation between phases can start a fresh shell.
extract_phase_block() {
    awk -v phase="$1" '
        /^## Phase / { selected = ($3 == phase) }
        selected && /^[[:space:]]*```bash$/ { block = 1; next }
        block && /^[[:space:]]*```$/ { exit }
        block { print }
    ' "$RELEASE_MD"
}

extract_phase_block 3 > "$SCRATCH/gather.sh"
extract_phase_block 5 > "$SCRATCH/coverage.sh"
run_coverage_block() {   # <shell>
    case "$1" in
        bash) bash "$SCRATCH/coverage.sh" ;;
        zsh)  "$ZSH_BIN" -f "$SCRATCH/coverage.sh" ;;
    esac
}
check_merged_work_coverage() (   # <repo> [shell, default bash]
    cd "$1" || exit 1
    bash "$SCRATCH/gather.sh" > "$SCRATCH/gathered" || exit 1
    run_coverage_block "${2:-bash}"
)
COVERED="ok: every in-scope merged PR is referenced in this release's CHANGELOG entry"

# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------

REPO=""

build_repo() {   # <name>
    local root="$SCRATCH/$1"
    # git_fixture_init = `git init -q -b main <root>` + hook neutralization, so
    # every `git -C "$REPO" commit …` call site below is hook-free without
    # having to pass `-c core.hooksPath=…` to each of them (repo#518).
    git_fixture_init "$root" -b main
    REPO="$root"
    git -C "$REPO" config user.email "test@example.invalid"
    git -C "$REPO" config user.name "Merged Work Coverage Test"
}

commit_all() {   # <message>
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "$1"
}

echo "release.md merged-work coverage check test suite"
echo "=================================================="
echo ""

# The coverage block runs in bash and, when installed, `zsh -f` — the same
# discovery and skip as test-release-cargo-workspace.sh. Cases 1-8 stay
# bash-only; every case from 9 on runs once per shell.
ZSH_BIN=""
SHELLS=(bash)
if ZSH_BIN="$(command -v zsh)"; then
    SHELLS+=(zsh)
else
    skip "zsh: every two-shell case below" "zsh is not installed"
fi

# ---------------------------------------------------------------------------
echo "-- case 1: a merged fix: PR absent from the draft is flagged --"
# ---------------------------------------------------------------------------
build_repo "case1"
cat > "$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## 0.1.0 (2026-08-01)

Initial cut.
EOF
commit_all "M0: base"
git -C "$REPO" tag v0.1.0

cat >> "$REPO/CHANGELOG.md" <<'EOF'

## 0.2.0 (2026-08-10)

- Some unrelated entry (#200).
EOF
git -C "$REPO" commit -aqm "fix: gate repo-remote down behind the fleet-marker guard (#171)"

OUT="$(check_merged_work_coverage "$REPO")"
assert_contains "an unreferenced fix: PR is flagged" "$OUT" "UNLOGGED: fix: gate repo-remote down behind the fleet-marker guard (#171)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 2: docs:/chore:/test: prefixed commits are excluded by default --"
# ---------------------------------------------------------------------------
build_repo "case2"
cat > "$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## 0.1.0 (2026-08-01)

Initial cut.
EOF
commit_all "M0: base"
git -C "$REPO" tag v0.1.0

git -C "$REPO" commit --allow-empty -qm "docs: update WORK_LOG, WORK_PLAN, and README (#172)"
git -C "$REPO" commit --allow-empty -qm "chore: bump a dependency (#173)"
git -C "$REPO" commit --allow-empty -qm "test: add coverage for the parser (#175)"
git -C "$REPO" commit --allow-empty -qm "build(deps): bump ubuntu from 24.04 to 26.04 (#176)"

OUT="$(check_merged_work_coverage "$REPO")"
assert_eq "docs:/chore:/test:/build: commits produce no findings" "$COVERED" "$OUT"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 3: a PR number present in both the log and the draft is not flagged --"
# ---------------------------------------------------------------------------
build_repo "case3"
cat > "$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## 0.1.0 (2026-08-01)

Initial cut.
EOF
commit_all "M0: base"
git -C "$REPO" tag v0.1.0

cat >> "$REPO/CHANGELOG.md" <<'EOF'

## 0.2.0 (2026-08-10)

- Resolve-or-create a security group with verified SSH ingress (#181).
EOF
git -C "$REPO" commit -aqm "fix(repo-remote): resolve-or-create a security group with verified SSH ingress (#181)"

OUT="$(check_merged_work_coverage "$REPO")"
assert_eq "a PR already cited in the draft is not flagged" "$COVERED" "$OUT"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 4: advisory only — never a non-zero/blocking exit --"
# ---------------------------------------------------------------------------
# Reuse case1's fixture, which has a genuine finding, and confirm the check
# function itself still exits 0 — the finding is reported, never enforced.
check_merged_work_coverage "$SCRATCH/case1" >/dev/null
CASE4_STATUS=$?
assert_eq "the check exits 0 even when it has findings" "0" "$CASE4_STATUS"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 5: a commit with no #N anywhere is skipped, not flagged --"
# ---------------------------------------------------------------------------
build_repo "case5"
cat > "$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## 0.1.0 (2026-08-01)

Initial cut.
EOF
commit_all "M0: base"
git -C "$REPO" tag v0.1.0

git -C "$REPO" commit --allow-empty -qm "fix: local cleanup with no tracked PR reference"

OUT="$(check_merged_work_coverage "$REPO")"
assert_eq "a numberless fix: commit produces no finding (nothing to cross-reference)" "$COVERED" "$OUT"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 6: a commit citing multiple #Ns is cleared if ANY of them is logged --"
# ---------------------------------------------------------------------------
build_repo "case6"
cat > "$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## 0.1.0 (2026-08-01)

Initial cut.
EOF
commit_all "M0: base"
git -C "$REPO" tag v0.1.0

cat >> "$REPO/CHANGELOG.md" <<'EOF'

## 0.2.0 (2026-08-10)

- Closes the tracked gap (#188).
EOF
git -C "$REPO" commit -aqm "$(printf 'fix: port write confinement (#192)\n\nCloses #188')"

OUT="$(check_merged_work_coverage "$REPO")"
assert_eq "logged via a body-cited number even though the trailing PR number is not" "$COVERED" "$OUT"

# Same shape, but NEITHER number is cited anywhere in the draft -> flagged.
build_repo "case6b"
cat > "$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## 0.1.0 (2026-08-01)

Initial cut.
EOF
commit_all "M0: base"
git -C "$REPO" tag v0.1.0
git -C "$REPO" commit --allow-empty -qm "$(printf 'fix: port write confinement (#192)\n\nCloses #188')"
OUT="$(check_merged_work_coverage "$REPO")"
assert_contains "flagged when NEITHER cited number is in the draft" "$OUT" "UNLOGGED: fix: port write confinement (#192)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 7: a revert pair does not produce a spurious double-flag --"
# ---------------------------------------------------------------------------
build_repo "case7"
cat > "$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## 0.1.0 (2026-08-01)

Initial cut.
EOF
commit_all "M0: base"
git -C "$REPO" tag v0.1.0

git -C "$REPO" commit --allow-empty -qm "fix: risky change that gets reverted (#300)"
git -C "$REPO" commit --allow-empty -qm "$(printf 'Revert "fix: risky change that gets reverted (#300)" (#301)\n\nThis reverts commit deadbeef.')"

OUT="$(check_merged_work_coverage "$REPO")"
UNLOGGED_COUNT="$(printf '%s\n' "$OUT" | grep -c '^[[:space:]]*UNLOGGED:')"
assert_eq "only the fix: commit is flagged, not its Revert (subject prefix excludes it)" "1" "$UNLOGGED_COUNT"
assert_contains "the flagged line is the original fix:, not the revert" "$OUT" "UNLOGGED: fix: risky change that gets reverted (#300)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 8: first release, tag at HEAD, and one new commit (#1428) --"
# ---------------------------------------------------------------------------
build_repo "release-history"
printf '# Changelog\n' > "$REPO/CHANGELOG.md"
commit_all "feat: initial import (#101)"
printf 'hello\n' > "$REPO/greeting.txt"
commit_all "docs: add example"

OUT="$(check_merged_work_coverage "$REPO")"
GATHERED="$(cat "$SCRATCH/gathered")"
assert_contains "first release includes the root commit" "$GATHERED" "feat: initial import (#101)"
assert_contains "first release includes the second commit" "$GATHERED" "docs: add example"
assert_contains "first release diff includes the root file" "$GATHERED" "CHANGELOG.md"
assert_contains "first release diff includes the second file" "$GATHERED" "greeting.txt"
assert_contains "coverage includes the first release's root PR" "$OUT" "UNLOGGED: feat: initial import (#101)"

git -C "$REPO" tag v1.0.0
OUT="$(check_merged_work_coverage "$REPO")"
assert_eq "tag at HEAD leaves no commits or diff to release" "" "$(cat "$SCRATCH/gathered")"
assert_eq "tag at HEAD leaves no PRs to cover" "$COVERED" "$OUT"

printf 'world\n' >> "$REPO/greeting.txt"
commit_all "fix: finish example (#102)"
OUT="$(check_merged_work_coverage "$REPO")"
EXPECTED="$(git -C "$REPO" log -1 --oneline
            git -C "$REPO" diff --stat HEAD^ HEAD)"
assert_eq "only the new commit and its diff are gathered" "$EXPECTED" "$(cat "$SCRATCH/gathered")"
assert_contains "coverage reports the new PR" "$OUT" "UNLOGGED: fix: finish example (#102)"
assert_not_contains "coverage excludes the released PR" "$OUT" "#101"

# An unborn HEAD prevents Git from selecting a reachable tag.
build_repo "unreadable-range"
OUT="$(cd "$REPO" && bash "$SCRATCH/coverage.sh" 2>&1)"
assert_eq "an unreadable range remains advisory" "0" "$?"
assert_contains "coverage reports that Git could not enumerate the range" "$OUT" "coverage could not be checked"
assert_not_contains "an unreadable range does not report clean coverage" "$OUT" "$COVERED"

# ---------------------------------------------------------------------------
echo ""
echo "-- cases 9-12: the lifted block under bash and zsh -f (repo#1502) --"
# ---------------------------------------------------------------------------
# Bash word-splits an unquoted scalar and zsh does not. Iterating
# `for sha in $commits` handed zsh one argument holding both SHAs, and
# `for n in $nums` one pattern holding both numbers, which grep read as the
# bare prefix `#12`: either fixture printed the all-covered line over an
# unlogged PR. The block now reads both lists line by line and checks every
# Git read, so a read it could not make is reported instead of reading as a
# commit outside the filter.

SHIM_BIN="$SCRATCH/shim-bin"
STDERR_FILE="$SCRATCH/stderr"
RANGE_WARNING="warning: changelog coverage could not be checked because Git could not read the release range"
COMMIT_WARNING="warning: changelog coverage could not read commit"
COMPLETE_WARNING="warning: changelog coverage could not be completed because Git could not read every commit in the release range"

# tagged_repo <name> <draft bullet>: a base commit tagged v0.1.0 and an
# uncommitted draft 0.2.0 entry holding <draft bullet>, the shape of the two
# reported fixtures.
tagged_repo() {   # <name> <draft bullet>
    build_repo "$1"
    cat > "$REPO/CHANGELOG.md" <<'EOF'
# Changelog

## 0.1.0 (2026-08-01)

Initial cut.
EOF
    commit_all "M0: base"
    git -C "$REPO" tag v0.1.0
    printf '\n## 0.2.0 (2026-08-10)\n\n- %s\n' "$2" >> "$REPO/CHANGELOG.md"
}

# expect_both <label> <repo> <expected stdout>: the gather block in bash, then
# the coverage block once per shell; exit 0 and exactly <expected stdout>.
expect_both() {   # <label> <repo> <expected stdout>
    local shell out rc
    for shell in "${SHELLS[@]}"; do
        out="$(check_merged_work_coverage "$2" "$shell")"; rc=$?
        assert_eq "$shell: $1 (exit status)" "0" "$rc"
        assert_eq "$shell: $1" "$3" "$out"
    done
}

# write_git_shim <glob over "git $*">: a `git` first on PATH that fails the
# one invocation whose joined arguments match and delegates the rest.
write_git_shim() {   # <glob over "git $*">
    local real_git
    real_git="$(command -v git)"
    mkdir -p "$SHIM_BIN"
    cat > "$SHIM_BIN/git" <<SHIM
#!/usr/bin/env bash
refused='$1'
case "git \$*" in
    \$refused) echo "fixture git shim: refusing git \$*" >&2; exit 128 ;;
esac
exec "$real_git" "\$@"
SHIM
    chmod +x "$SHIM_BIN/git"
}

run_shimmed() (   # <repo> <shell> [<refused git call>]
    cd "$1" || exit 1
    write_git_shim "${3:-git shim-never-matches *}"
    PATH="$SHIM_BIN:$PATH" run_coverage_block "$2"
)

# expect_advisory_failure <label> <repo> <refused git call> <expected warning>
# [<expected stdout>]: the coverage block alone with the shim on PATH, once
# per shell. A read Git refuses must stay advisory — exit 0, the warning on
# stderr, no all-covered line — whether or not another commit is flagged.
expect_advisory_failure() {   # <label> <repo> <refused git call> <expected warning> [<expected stdout>]
    local shell out rc
    for shell in "${SHELLS[@]}"; do
        out="$(run_shimmed "$2" "$shell" "$3" 2>"$STDERR_FILE")"; rc=$?
        assert_eq "$shell: $1 (exit status)" "0" "$rc"
        assert_contains "$shell: $1 (warning)" "$(cat "$STDERR_FILE")" "$4"
        assert_eq "$shell: $1 (findings, no all-covered line)" "${5:-}" "$out"
    done
}

echo ""
echo "-- case 9: two unreferenced commits yield two findings in either shell --"
tagged_repo "case9" "Some unrelated entry (#200)."
git -C "$REPO" commit --allow-empty -qm "fix: first pending change (#12)"
git -C "$REPO" commit --allow-empty -qm "fix: second pending change (#13)"
TWO_FINDINGS="  UNLOGGED: fix: second pending change (#13)
  UNLOGGED: fix: first pending change (#12)"
expect_both "two unreferenced commits are both flagged, newest first" "$REPO" "$TWO_FINDINGS"

# The failure cases below inject Git errors through a shim, so a shim that
# refuses nothing must leave this answer untouched.
for shell in "${SHELLS[@]}"; do
    assert_eq "$shell: a delegating git shim changes nothing" "$TWO_FINDINGS" "$(run_shimmed "$REPO" "$shell")"
done

tagged_repo "case9-backslash" "Some unrelated entry (#200)."
git -C "$REPO" commit --allow-empty -qm "fix: first pending change (#12)"
git -C "$REPO" commit --allow-empty -qm 'fix: handle C:\cache (#13)'
expect_both "literal backslashes preserve the complete subject and separate findings" "$REPO" \
    '  UNLOGGED: fix: handle C:\cache (#13)
  UNLOGGED: fix: first pending change (#12)'

echo ""
echo "-- case 10: a commit citing #12 and #13 is flagged when only #120 is logged --"
tagged_repo "case10" "Some unrelated entry (#120)."
git -C "$REPO" commit --allow-empty -qm "fix: another change (#12) (#13)"
expect_both "a #120 entry covers neither #12 nor #13" "$REPO" "  UNLOGGED: fix: another change (#12) (#13)"

echo ""
echo "-- case 11: positive controls read the same in either shell --"
tagged_repo "case11-logged-12" "Some unrelated entry (#12)."
git -C "$REPO" commit --allow-empty -qm "fix: another change (#12) (#13)"
expect_both "an exact #12 entry covers a commit citing #12 and #13" "$REPO" "$COVERED"

tagged_repo "case11-logged-13" "Some unrelated entry (#13)."
git -C "$REPO" commit --allow-empty -qm "fix: another change (#12) (#13)"
expect_both "an exact #13 entry covers a commit citing #12 and #13" "$REPO" "$COVERED"

tagged_repo "case11-body" "Closes the tracked gap (#188)."
git -C "$REPO" commit --allow-empty -qm "$(printf 'fix: port write confinement (#192)\n\nCloses #188')"
expect_both "a body-cited number that is logged covers the commit" "$REPO" "$COVERED"

tagged_repo "case11-filtered" "Some unrelated entry (#200)."
git -C "$REPO" commit --allow-empty -qm "fix: local cleanup with no tracked PR reference"
git -C "$REPO" commit --allow-empty -qm "docs: update WORK_LOG (#172)"
git -C "$REPO" commit --allow-empty -qm "chore: bump a dependency (#173)"
git -C "$REPO" commit --allow-empty -qm "test: add coverage for the parser (#175)"
git -C "$REPO" commit --allow-empty -qm "build(deps): bump ubuntu from 24.04 to 26.04 (#176)"
expect_both "a numberless fix: and filtered subjects produce no finding" "$REPO" "$COVERED"

build_repo "case11-history"
printf '# Changelog\n' > "$REPO/CHANGELOG.md"
commit_all "feat: initial import (#101)"
printf 'hello\n' > "$REPO/greeting.txt"
commit_all "docs: add example"
expect_both "a first release flags its root PR" "$REPO" "  UNLOGGED: feat: initial import (#101)"
git -C "$REPO" tag v1.0.0
expect_both "a tag at HEAD leaves an empty range, which is covered" "$REPO" "$COVERED"

echo ""
echo "-- case 12: a read Git refuses is advisory and withholds the all-covered line --"
# An unborn HEAD fails reachable-tag selection before any commit is examined.
build_repo "unborn"
expect_advisory_failure "an unborn HEAD" "$REPO" "" "$RANGE_WARNING"
expect_advisory_failure "an unreadable tag" "$SCRATCH/case10" "git for-each-ref *" "$RANGE_WARNING"
# Refuse range enumeration after successful tag selection. Require the shim's
# diagnostic as well as the block's warning so an earlier failure cannot pass.
expect_advisory_failure "an unreadable tagged range" "$SCRATCH/case10" "git log --format=%H *" \
    "fixture git shim: refusing git log --format=%H refs/tags/v0.1.0..HEAD --
$RANGE_WARNING"

# A subject or body Git will not hand over: the commit it belongs to is
# neither flagged nor reported as covered.
case10_sha="$(git -C "$SCRATCH/case10" rev-parse HEAD)"
UNREAD_COMMIT_WARNINGS="$COMMIT_WARNING $case10_sha
$COMPLETE_WARNING"
expect_advisory_failure "an unreadable subject" "$SCRATCH/case10" "git log -1 --format=%s *" "$UNREAD_COMMIT_WARNINGS"
expect_advisory_failure "an unreadable body" "$SCRATCH/case10" "git log -1 --format=%B *" "$UNREAD_COMMIT_WARNINGS"

# A refused read beside a real finding: the finding is still reported, and
# the all-covered line still stays back.
case9_head="$(git -C "$SCRATCH/case9" rev-parse HEAD)"
expect_advisory_failure "an unreadable commit beside a finding" "$SCRATCH/case9" \
    "git log -1 --format=%s $case9_head" "$COMMIT_WARNING $case9_head
$COMPLETE_WARNING" "  UNLOGGED: fix: first pending change (#12)"

# ---------------------------------------------------------------------------
echo ""
echo "-- doc drift: release.md still specifies what this suite implements --"
# ---------------------------------------------------------------------------
MD="$(cat "$RELEASE_MD")"

assert_contains "release.md documents the Merged-work coverage check" \
    "$MD" "**Merged-work coverage check (advisory).**"
assert_contains "release.md places it inside Phase 5 — Apply" \
    "$MD" "## Phase 5 — Apply"
assert_contains "release.md states the check is advisory-only" \
    "$MD" "**Advisory only — report and continue,"
assert_contains "release.md scopes the filter to feat/fix/security by default" \
    "$MD" "FILTER='^(feat|fix|security)(\\(|:)'"
assert_contains "release.md reuses the Unreleased fold's #N dedup key" \
    "$MD" "grep -oE '#[0-9]+' | tr -d '#' | sort -u"
assert_contains "release.md's finding line is tagged UNLOGGED" \
    "$MD" "printf '  UNLOGGED: %s\n' \"\$subject\""
assert_contains "release.md skips commits with no #N to cross-reference" \
    "$MD" '[ -n "$nums" ] || continue   # no #N anywhere'
assert_contains "release.md reads the commit list one SHA per line" \
    "$MD" 'while IFS= read -r sha'
assert_contains "release.md feeds the commit loop with a quoted here-string" \
    "$MD" 'done <<< "$commits"'
assert_contains "release.md reads the issue numbers one number per line" \
    "$MD" 'while IFS= read -r n'
assert_contains "release.md feeds the number loop with a quoted here-string" \
    "$MD" 'done <<< "$nums"'
assert_contains "release.md reports a commit Git would not read" \
    "$MD" 'changelog coverage could not read commit $sha'
assert_contains "release.md names the motivating #182 EC2-key-pair regression" \
    "$MD" "#182"
assert_contains "release.md names the motivating #171 fleet-teardown regression" \
    "$MD" "#171"
assert_contains "release.md names the docs: WORK_LOG exclusion example" \
    "$MD" 'docs: update WORK_LOG'

# ---------------------------------------------------------------------------
echo ""
echo "========================================="
echo "  Total:  $TOTAL"
printf "  ${GREEN}Passed${NC}: %s\n" "$PASS"
printf "  ${RED}Failed${NC}: %s\n" "$FAIL"
echo "========================================="

if [[ $FAIL -gt 0 ]]; then
    printf "\n${RED}TESTS FAILED${NC}\n"
    exit 1
fi
printf "\n${GREEN}ALL TESTS PASSED${NC}\n"
exit 0
