#!/usr/bin/env bash
# Test suite for the reachable release tag contract in commands/repo/release.md
# (repo#1462): Phase 1.5, Phase 3 and the Phase 5 coverage check read only the
# tags reachable from HEAD, and Phase 5 verifies the expected tag by name.
#
# Usage: ./commands/repo/tests/test-release-reachable-tag.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# WHY THIS FILE EXISTS (repo#1462): release.md selected the previous release
# with `git for-each-ref --sort=-v:refname --count=1 … refs/tags` over every
# tag in the repository, whichever branch carried it. A preview branch that
# diverged before v1.1.0 and held v2.0.0 therefore set the baseline of a
# release cut from the default branch: Phase 3 compared HEAD with v2.0.0,
# listed a commit v1.1.0 had already released as new and showed the
# preview-only file as deleted, and Phase 1.5 asked for a `2.0.0` changelog
# heading there. Phase 5's verification printed the highest tag of all, so an
# unrelated higher tag stood in for the release tag and a missing one went
# unnoticed.
#
# release.md is prose an agent reads, not code a harness imports, so a hand
# transcription would prove nothing about what ships: the blocks below are
# lifted VERBATIM out of release.md and run, the way the other release.md
# suites do (repo#858). Structured like test-changelog-merged-work-check.sh:
# pure bash (bash 3.2 + BSD awk/sed compatible), no test framework,
# PASS/FAIL/TOTAL counters, scratch-git fixtures. `pnpm test` delegates to this
# file via hooks/repo/tests/run.sh.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
RELEASE_MD="$REPO_ROOT/commands/repo/release.md"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/TOTAL counters and color vars are
# shared across the repo test suites — see lib/assert.sh (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"

# Fixture hermeticity (repo#518): a Loom-dispatched session exports
# core.hooksPath via GIT_CONFIG_* env pairs pointing at loom-daemon's
# provenance hooks, which the fixture repos below would otherwise inherit —
# the commit-msg hook appends `Loom-Story: <repo>#<N>` trailers, and the
# coverage check reads every `#N` out of a commit's %B. See
# lib/git-fixture.sh for the full mechanism.
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

if [[ ! -f "$RELEASE_MD" ]]; then
    echo "FATAL: release.md not found at $RELEASE_MD" >&2
    exit 1
fi

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# The interactive confirmation between phases can start a fresh shell, so each
# block runs in its own bash. extract_phase_block lifts the first bash block of
# a phase; extract_step_block lifts the bash block under one numbered step.
extract_phase_block() {
    awk -v phase="$1" '
        /^## Phase / { selected = ($3 == phase) }
        selected && /^[[:space:]]*```bash$/ { block = 1; next }
        block && /^[[:space:]]*```$/ { exit }
        block { print }
    ' "$RELEASE_MD"
}
extract_step_block() {
    awk -v phase="$1" -v step="$2" '
        /^## Phase / { selected = ($3 == phase); under_step = 0 }
        selected && index($0, step ". **") == 1 { under_step = 1 }
        under_step && /^[[:space:]]*```bash$/ { block = 1; next }
        block && /^[[:space:]]*```$/ { exit }
        block { print }
    ' "$RELEASE_MD"
}

extract_phase_block 1.5 > "$SCRATCH/headers.sh"
extract_phase_block 3 > "$SCRATCH/gather.sh"
extract_phase_block 5 > "$SCRATCH/coverage.sh"
extract_step_block 5 4 > "$SCRATCH/verify.sh"
for block in headers gather coverage verify; do
    if [[ ! -s "$SCRATCH/$block.sh" ]]; then
        echo "FATAL: could not lift the $block block out of $RELEASE_MD" >&2
        exit 1
    fi
done

COVERED="ok: every in-scope merged PR is referenced in this release's CHANGELOG entry"
NO_REACHABLE="no tags reachable from HEAD"

# Each runner: <repo> [version] -> the block's output, its exit status kept.
run_headers()  ( cd "$1" || exit 1; bash "$SCRATCH/headers.sh" )
run_gather()   ( cd "$1" || exit 1; bash "$SCRATCH/gather.sh" )
run_coverage() ( cd "$1" || exit 1; bash "$SCRATCH/coverage.sh" )
run_verify()   ( cd "$1" || exit 1; NEW="$2" bash "$SCRATCH/verify.sh" )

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
    git -C "$REPO" config user.name "Reachable Tag Test"
}

commit_all() {   # <message>
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "$1"
}

echo "release.md reachable release tag test suite"
echo "============================================="
echo ""

# ---------------------------------------------------------------------------
echo "-- case 1: a higher tag on an unmerged preview branch does not set the baseline (#1462) --"
# ---------------------------------------------------------------------------
# main:    A --- B (v1.1.0) --- C          preview: branched at A, holds v2.0.0
# The v1.1.0 entry cites no PR number, so the coverage check flags B's #11
# whenever B lands in the release range.
build_repo "two-branch"
printf '# Changelog\n\n## 1.1.0 (2026-08-01)\n\n- Released work.\n' > "$REPO/CHANGELOG.md"
commit_all "feat: initial import (#10)"
git -C "$REPO" checkout -qb preview
printf 'preview\n' > "$REPO/preview.txt"
commit_all "feat: preview work (#20)"
git -C "$REPO" tag -a v2.0.0 -m "v2.0.0"
git -C "$REPO" checkout -q main
printf 'released\n' > "$REPO/released.txt"
commit_all "feat: released work (#11)"
git -C "$REPO" tag v1.1.0
printf 'new\n' > "$REPO/new.txt"
commit_all "fix: new work (#12)"

GATHERED="$(run_gather "$REPO")"
EXPECTED="$(git -C "$REPO" log --oneline refs/tags/v1.1.0..HEAD --
            git -C "$REPO" diff --stat refs/tags/v1.1.0 HEAD --)"
assert_eq "Phase 3 shows the log and diff from v1.1.0, the highest reachable tag" "$EXPECTED" "$GATHERED"
assert_contains "Phase 3 lists the commit after the reachable tag" "$GATHERED" "fix: new work (#12)"
assert_not_contains "Phase 3 omits the commit v1.1.0 already released" "$GATHERED" "#11"
assert_contains "Phase 3 shows the new file" "$GATHERED" "new.txt"
assert_not_contains "Phase 3 does not show the preview-only file as deleted" "$GATHERED" "preview.txt"

HEADERS="$(run_headers "$REPO")"
assert_contains "Phase 1.5 finds the reachable tag's heading" "$HEADERS" "ok: 1.1.0"
assert_not_contains "Phase 1.5 asks for no heading for the preview tag" "$HEADERS" "2.0.0"
assert_not_contains "Phase 1.5 reports nothing missing" "$HEADERS" "MISSING"

OUT="$(run_coverage "$REPO")"
assert_contains "coverage reports the new PR" "$OUT" "UNLOGGED: fix: new work (#12)"
assert_not_contains "coverage skips the PR the reachable tag already released" "$OUT" "#11"
assert_not_contains "coverage skips the preview branch's PR" "$OUT" "#20"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 2: a release candidate already at its own annotated tag has nothing to release --"
# ---------------------------------------------------------------------------
# Same fixture: HEAD tagged v1.2.0. Only an annotated reachable tag being
# selected leaves the range empty; v1.1.0 or v2.0.0 as the baseline would not.
git -C "$REPO" tag -a v1.2.0 -m "v1.2.0"
assert_eq "Phase 3 lists no commit when HEAD is the reachable tag" "" "$(run_gather "$REPO")"
assert_eq "coverage has no commit to cover at the tag" "$COVERED" "$(run_coverage "$REPO")"

HEADERS="$(run_headers "$REPO")"
assert_contains "Phase 1.5 still checks the reachable tag at HEAD" "$HEADERS" "MISSING: 1.2.0"
assert_not_contains "Phase 1.5 still ignores the preview tag" "$HEADERS" "2.0.0"

# A missing older heading must be reported separately from the latest heading,
# including in zsh, which does not split an unquoted variable by default.
printf '# Changelog\n\n## 1.2.0 (2026-08-02)\n' > "$REPO/CHANGELOG.md"
EXPECTED="$(printf 'ok: 1.2.0\nMISSING: 1.1.0\n')"
assert_eq "bash: Phase 1.5 checks each reachable tag separately" "$EXPECTED" "$(run_headers "$REPO")"
if command -v zsh >/dev/null 2>&1; then
    HEADERS="$(cd "$REPO" && zsh -f "$SCRATCH/headers.sh")"
    assert_eq "zsh: Phase 1.5 checks each reachable tag separately" "$EXPECTED" "$HEADERS"
else
    skip "zsh: Phase 1.5 checks each reachable tag separately" "zsh is not installed"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- case 3: a checkout whose only tags sit on an unrelated branch takes the first-release path --"
# ---------------------------------------------------------------------------
build_repo "unrelated-tags-only"
printf '# Changelog\n' > "$REPO/CHANGELOG.md"
commit_all "feat: initial import (#30)"
git -C "$REPO" checkout -qb preview
printf 'preview\n' > "$REPO/preview.txt"
commit_all "feat: preview work (#31)"
git -C "$REPO" tag -a v2.0.0 -m "v2.0.0"
git -C "$REPO" checkout -q main
printf 'second\n' > "$REPO/second.txt"
commit_all "fix: second commit (#32)"

GATHERED="$(run_gather "$REPO")"
assert_contains "Phase 3 lists the root commit" "$GATHERED" "feat: initial import (#30)"
assert_contains "Phase 3 lists the second commit" "$GATHERED" "fix: second commit (#32)"
assert_not_contains "Phase 3 omits the unrelated branch's commit" "$GATHERED" "#31"
assert_contains "Phase 3 diffs against the empty tree: the root file" "$GATHERED" "CHANGELOG.md"
assert_contains "Phase 3 diffs against the empty tree: the second file" "$GATHERED" "second.txt"
assert_not_contains "Phase 3 does not show the unrelated branch's file as deleted" "$GATHERED" "preview.txt"

HEADERS="$(run_headers "$REPO")"
assert_contains "Phase 1.5 has no reachable tag to check" "$HEADERS" "$NO_REACHABLE"
assert_not_contains "Phase 1.5 asks for no heading from the unrelated branch" "$HEADERS" "MISSING"
assert_not_contains "Phase 1.5 never names the unrelated tag" "$HEADERS" "2.0.0"

OUT="$(run_coverage "$REPO")"
assert_contains "coverage reports the root PR" "$OUT" "UNLOGGED: feat: initial import (#30)"
assert_contains "coverage reports the second PR" "$OUT" "UNLOGGED: fix: second commit (#32)"
assert_not_contains "coverage omits the unrelated branch's PR" "$OUT" "#31"

build_repo "no-tags"
printf '# Changelog\n' > "$REPO/CHANGELOG.md"
commit_all "feat: initial import (#40)"
HEADERS="$(run_headers "$REPO")"
assert_contains "Phase 1.5 has no tag to check in a repository without tags" "$HEADERS" "$NO_REACHABLE"
assert_not_contains "Phase 1.5 reports nothing missing without tags" "$HEADERS" "MISSING"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 4: Phase 5 looks the expected tag up by name and verifies its target (#1462) --"
# ---------------------------------------------------------------------------
# The release candidate is HEAD. The preview branch carries a higher tag,
# v9.0.0, that the old "highest tag of all" check would have printed instead.
build_repo "release-candidate"
printf '# Changelog\n\n## 1.2.0 (2026-08-20)\n\n- Release candidate (#50).\n' > "$REPO/CHANGELOG.md"
printf 'base\n' > "$REPO/base.txt"
commit_all "feat: initial import (#49)"
printf '1.2.0\n' > "$REPO/VERSION"
commit_all "chore: release v1.2.0"
CANDIDATE="$(git -C "$REPO" rev-parse HEAD)"
git -C "$REPO" checkout -qb preview
printf 'preview\n' > "$REPO/preview.txt"
commit_all "feat: preview work (#60)"
git -C "$REPO" tag -a v9.0.0 -m "v9.0.0"
git -C "$REPO" checkout -q main

git -C "$REPO" tag -a v1.2.0 -m "v1.2.0"
OUT="$(run_verify "$REPO" 1.2.0)"; RC=$?
assert_eq "an annotated v1.2.0 on the release commit passes beside a higher unmerged tag" "0" "$RC"
assert_contains "the check names the verified tag" "$OUT" "ok: v1.2.0 tags HEAD"

git -C "$REPO" tag -d v1.2.0 >/dev/null
git -C "$REPO" tag v1.2.0
OUT="$(run_verify "$REPO" 1.2.0)"; RC=$?
assert_eq "a lightweight v1.2.0 on the release commit passes too" "0" "$RC"
assert_contains "a lightweight tag is reported as verified" "$OUT" "ok: v1.2.0 tags HEAD"

git -C "$REPO" branch v1.2.0 "${CANDIDATE}^"
assert_eq "Phase 1.5 finds the heading when a branch shares the tag's name" "ok: 1.2.0" "$(run_headers "$REPO")"

git -C "$REPO" tag -d v1.2.0 >/dev/null
git -C "$REPO" tag v1.2.0 "${CANDIDATE}^"
OUT="$( { run_verify "$REPO" 1.2.0; } 2>&1 )"; RC=$?
assert_eq "a tag left on the commit before the release stops the release" "1" "$RC"
assert_contains "the error names the misplaced tag" "$OUT" "ERROR: release tag v1.2.0 points at"
assert_contains "the error names the commit the tag is on" "$OUT" "$(git -C "$REPO" rev-parse --short "${CANDIDATE}^")"
assert_contains "the error names HEAD as the required target" "$OUT" "not HEAD $(git -C "$REPO" rev-parse --short "$CANDIDATE")"
assert_not_contains "a misplaced tag reports no success" "$OUT" "ok: v1.2.0 tags HEAD"

git -C "$REPO" tag -d v1.2.0 >/dev/null
OUT="$( { run_verify "$REPO" 1.2.0; } 2>&1 )"; RC=$?
assert_eq "a missing release tag stops the release although other tags exist" "1" "$RC"
assert_contains "the error names the missing tag" "$OUT" "ERROR: release tag v1.2.0 does not exist"
assert_not_contains "a missing tag reports no success" "$OUT" "ok: v1.2.0 tags HEAD"

git -C "$REPO" tag -a refs/tags/v1.2.0 -m "misnamed tag" || exit 1
OUT="$( { run_verify "$REPO" 1.2.0; } 2>&1 )"; RC=$?
assert_eq "a tag named refs/tags/v1.2.0 cannot stand in for v1.2.0" "1" "$RC"
assert_contains "the exact release tag is reported missing" "$OUT" "ERROR: release tag v1.2.0 does not exist"

git -C "$REPO" tag v1.2.0 'HEAD^{tree}' || exit 1
OUT="$( { run_verify "$REPO" 1.2.0; } 2>&1 )"; RC=$?
assert_eq "a release tag pointing at a tree stops the release" "1" "$RC"
assert_contains "the error identifies the tag with no target commit" "$OUT" "ERROR: release tag v1.2.0 does not point to a commit"
git -C "$REPO" tag -d v1.2.0 >/dev/null

git -C "$REPO" tag -a v1.2.0 -m "v1.2.0"
printf '\n## Unreleased\n\n- Pending work (#51).\n' >> "$REPO/CHANGELOG.md"
OUT="$( { run_verify "$REPO" 1.2.0; } 2>&1 )"; RC=$?
assert_eq "a surviving ## Unreleased heading stops the release" "1" "$RC"
assert_contains "the error names the surviving heading" "$OUT" "Unreleased"
assert_not_contains "a surviving heading reports no success" "$OUT" "ok: v1.2.0 tags HEAD"

# ---------------------------------------------------------------------------
echo ""
echo "-- doc drift: release.md still specifies what this suite implements --"
# ---------------------------------------------------------------------------
MD="$(cat "$RELEASE_MD")"

assert_contains "release.md selects the header check's tags among those merged into HEAD" \
    "$MD" "--merged HEAD refs/tags"
assert_contains "release.md says when no tag is reachable from HEAD" \
    "$MD" "(no tags reachable from HEAD — skipping gate)"
assert_contains "release.md looks up the exact tag ref" \
    "$MD" 'git show-ref --verify --hash "refs/tags/v$NEW"'
assert_contains "release.md requires the release tag to point at HEAD" \
    "$MD" '[ "$tag_commit" = "$head_commit" ]'

# unscoped_selections <file> -> `line: text` for every version-sorted tag
# selection that is not limited to the tags merged into HEAD.
unscoped_selections() {
    awk '/--sort=-v:refname/ && !/--merged HEAD/ { print NR ": " $0 }' "$1"
}
assert_eq "every version-sorted tag selection in release.md is limited to tags merged into HEAD" \
    "" "$(unscoped_selections "$RELEASE_MD")"

# Control: the scan is not vacuous — it flags the selection this suite replaced.
cat > "$SCRATCH/control.md" <<'EOF'
last=$(git for-each-ref --sort=-v:refname --count=1 --format='%(refname)' refs/tags) || exit 1
EOF
assert_matches "the scan flags an unscoped tag selection" \
    "$(unscoped_selections "$SCRATCH/control.md")" '^1: last=\$\(git for-each-ref'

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
