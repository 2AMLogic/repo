#!/usr/bin/env bash
# Test suite for the Phase 6 push block documented in commands/repo/release.md
# — the one atomic push that publishes the release branch and its tag together
# (repo#1379).
#
# Usage: ./commands/repo/tests/test-release-push-atomic.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-release-notes-extraction.sh: pure
# bash, no test framework, PASS/FAIL/TOTAL counters, git fixtures built through
# lib/git-fixture.sh against a local bare remote, and a doc-drift block pinning
# release.md and release-reference.md to what this suite implements. `pnpm test`
# delegates to this file via hooks/repo/tests/run.sh.
#
# WHY THIS FILE EXISTS (repo#1379): Phase 6 used to publish the branch and the
# tag as two independent pushes —
#
#     git push origin "$(git symbolic-ref --short HEAD)" --follow-tags
#     if ! git ls-remote --exit-code --tags origin "refs/tags/v$NEW"; then
#       git push origin "v$NEW"   # handles lightweight tags
#     fi
#
# — and nothing tied the second to the first. When the branch push was rejected
# because the remote had advanced, the block went on, the tag push succeeded,
# and the block exited 0: the tag landed on a commit the release branch never
# accepted, and a tag-triggered release workflow could publish it.
#
# release.md is prose an agent reads, not code a harness executes, so the push
# block is lifted VERBATIM out of the published Markdown (the first ```bash
# block after `## Phase 6`) and run here against a local bare remote — the same
# way test-release-notes-extraction.sh runs the published
# extract_release_notes() (repo#858). A hand transcription would keep passing
# while the published block drifted back.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
RELEASE_MD="$REPO_ROOT/commands/repo/release.md"
RELEASE_REFERENCE_MD="$REPO_ROOT/skills/repo/references/release-reference.md"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see lib/assert.sh (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"

# Fixture hermeticity (repo#518): a Loom-dispatched session overrides
# core.hooksPath through GIT_CONFIG_* env pairs (loom-daemon's provenance
# hooks), which fixture repos inherit unless the override is scrubbed — see
# lib/git-fixture.sh.
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

for f in "$RELEASE_MD" "$RELEASE_REFERENCE_MD"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: $(basename "$f") not found at $f" >&2
        exit 1
    fi
done

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# ---------------------------------------------------------------------------
# The push under test — the Phase 6 push block exactly as release.md ships it.
# The first sed runs from the `## Phase 6` heading through the closing fence of
# that phase's first ```bash block, the second keeps only the fenced block, and
# the third strips the two fence lines. The suite asserts on (and runs) the
# published bytes, never a re-typed copy of them.
# ---------------------------------------------------------------------------
PUBLISHED_PUSH_BLOCK="$SCRATCH/published-phase6-push.sh"
sed -n '/^## Phase 6/,/^```$/p' "$RELEASE_MD" \
    | sed -n '/^```bash$/,/^```$/p' \
    | sed '1d;$d' > "$PUBLISHED_PUSH_BLOCK"

VER="0.1.0"
TAG="v$VER"

identify() {
    git -C "$1" config user.email "test@example.invalid"
    git -C "$1" config user.name "Release Push Test"
}

# build_fixture <case-name> <lightweight|annotated|none> [diverged|tag-taken]
#
#   $SCRATCH/<case>/origin.git   bare remote
#   $SCRATCH/<case>/release      clone on main: BASE -> RELEASE_COMMIT, tagged
#                                $TAG per <tag-kind>, remote `origin` set
#
#   (no third arg)  origin/main is BASE, so the release push is a fast-forward.
#   diverged        a second clone pushed UPSTREAM past BASE first: the branch
#                   push is rejected (`fetch first`) — the reported case.
#   tag-taken       origin already holds $TAG at BASE: the tag push is rejected
#                   (`already exists`) while the branch is a fast-forward.
build_fixture() {
    local case_dir="$SCRATCH/$1" tag_kind="$2" mode="${3:-}" other
    ORIGIN="$case_dir/origin.git"
    REL="$case_dir/release"
    git_fixture_init "$ORIGIN" --bare -b main
    git_fixture_init "$REL" -b main
    identify "$REL"
    printf 'base\n' > "$REL/README.md"
    git -C "$REL" add -A
    git -C "$REL" commit -qm "base"
    git -C "$REL" remote add origin "$ORIGIN"
    git -C "$REL" push -q -u origin main
    BASE="$(git -C "$REL" rev-parse HEAD)"
    if [[ "$mode" == diverged ]]; then
        other="$case_dir/upstream"
        git clone -q "$ORIGIN" "$other" 2>/dev/null
        git_fixture_harden "$other"
        identify "$other"
        printf 'upstream\n' > "$other/UPSTREAM.md"
        git -C "$other" add -A
        git -C "$other" commit -qm "upstream moved on"
        git -C "$other" push -q origin main
    elif [[ "$mode" == tag-taken ]]; then
        git -C "$REL" push -q origin "$BASE:refs/tags/$TAG"
    fi
    printf 'release\n' > "$REL/RELEASE.md"
    git -C "$REL" add -A
    git -C "$REL" commit -qm "chore: release $TAG"
    RELEASE_COMMIT="$(git -C "$REL" rev-parse HEAD)"
    case "$tag_kind" in
        lightweight) git -C "$REL" tag "$TAG" ;;
        annotated)   git -C "$REL" tag -a "$TAG" -m "$TAG" ;;
    esac
}

# remote_ref <ref> -> the SHA the bare remote holds for <ref>, or empty.
# `^{commit}` peels an annotated tag, so a tag ref and a branch ref can both be
# compared with RELEASE_COMMIT.
remote_ref() { git -C "$ORIGIN" rev-parse -q --verify "$1" 2>/dev/null; }

# run_published_push -> sets PUSH_RC and RELEASE_STEP_REACHED for the current
# fixture. Sources the published block inside a subshell whose NEXT step stands
# in for the `gh release create` block that follows it in Phase 6: if the block
# fails without ending the shell, that step is reached — the reported defect.
run_published_push() {
    local out
    RELEASE_STEP_REACHED=0
    out="$(
        cd "$REL" || exit 99
        # shellcheck disable=SC2034  # NEW is read by the block sourced on the next lines
        NEW="$VER"
        # shellcheck disable=SC1090  # lifted from release.md at run time (repo#858)
        . "$PUBLISHED_PUSH_BLOCK"
        echo "RELEASE_STEP_REACHED"
    )"
    PUSH_RC=$?
    [[ "$out" == *"RELEASE_STEP_REACHED"* ]] && RELEASE_STEP_REACHED=1
    return 0
}

# nonzero? -> "non-zero" when PUSH_RC is not 0, else "zero"
push_rc_class() {
    if [[ "$PUSH_RC" -ne 0 ]]; then echo "non-zero"; else echo "zero"; fi
}

echo "release.md Phase 6 atomic push test suite"
echo "=========================================="
echo ""

# ---------------------------------------------------------------------------
echo "-- case 0: the published push block was lifted intact --"
# ---------------------------------------------------------------------------
# If release.md is ever restructured so the lift above captures nothing (or a
# different block), every later case would run the wrong code; fail here,
# loudly, instead.
LIFTED="$(cat "$PUBLISHED_PUSH_BLOCK")"
assert_matches "lifted block is not empty" "$LIFTED" '.'
assert_contains "lifted block is Phase 6's push: one atomic push of the branch and the tag" \
    "$LIFTED" 'git push --atomic origin "$(git symbolic-ref --short HEAD)" "refs/tags/v$NEW"'
assert_not_contains "lifted block has no second, independent tag push" \
    "$LIFTED" 'git push origin "v$NEW"'
assert_not_contains "lifted block no longer relies on --follow-tags (annotated tags only)" \
    "$LIFTED" '--follow-tags'
assert_not_contains "lifted block has no ls-remote probe" "$LIFTED" 'ls-remote'
assert_contains "lifted block ends the shell when the push fails, so nothing after it in the same shell runs" \
    "$LIFTED" 'exit 1'

# ---------------------------------------------------------------------------
echo ""
echo "-- case 1: diverged branch, lightweight tag -> rejected, remote untouched --"
# ---------------------------------------------------------------------------
build_fixture c1 lightweight diverged
REMOTE_MAIN_BEFORE="$(remote_ref refs/heads/main)"
if git -C "$REL" merge-base --is-ancestor "$REMOTE_MAIN_BEFORE" "$RELEASE_COMMIT" 2>/dev/null; then
    FAST_FORWARDABLE=yes
else
    FAST_FORWARDABLE=no
fi
assert_eq "fixture: the release clone does not contain the remote's main (branch push is not a fast-forward)" \
    "no" "$FAST_FORWARDABLE"
assert_eq "fixture: the release clone is on main" "main" "$(git -C "$REL" symbolic-ref --short HEAD)"
assert_eq "fixture: the tag points at the release commit" \
    "$RELEASE_COMMIT" "$(git -C "$REL" rev-parse "$TAG^{commit}")"

run_published_push
assert_eq "diverged branch: the Phase 6 push block exits non-zero" "non-zero" "$(push_rc_class)"
assert_eq "diverged branch: the release step after the block is never reached" "0" "$RELEASE_STEP_REACHED"
assert_eq "diverged branch: the tag is absent from the remote" "" "$(remote_ref "refs/tags/$TAG")"
assert_eq "diverged branch: the remote's main is unchanged" \
    "$REMOTE_MAIN_BEFORE" "$(remote_ref refs/heads/main)"
assert_eq "diverged branch: the local branch and tag survive for a retry" \
    "$RELEASE_COMMIT" "$(git -C "$REL" rev-parse "$TAG^{commit}")"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 2: diverged branch, annotated tag -> rejected, remote untouched --"
# ---------------------------------------------------------------------------
build_fixture c2 annotated diverged
REMOTE_MAIN_BEFORE="$(remote_ref refs/heads/main)"
assert_eq "fixture: the tag is an annotated tag object" "tag" "$(git -C "$REL" cat-file -t "$TAG")"

run_published_push
assert_eq "diverged branch, annotated tag: the Phase 6 push block exits non-zero" \
    "non-zero" "$(push_rc_class)"
assert_eq "diverged branch, annotated tag: the release step after the block is never reached" \
    "0" "$RELEASE_STEP_REACHED"
assert_eq "diverged branch, annotated tag: the tag is absent from the remote" \
    "" "$(remote_ref "refs/tags/$TAG")"
assert_eq "diverged branch, annotated tag: the remote's main is unchanged" \
    "$REMOTE_MAIN_BEFORE" "$(remote_ref refs/heads/main)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 3: happy path, lightweight tag -> branch and tag both published --"
# ---------------------------------------------------------------------------
build_fixture c3 lightweight
assert_eq "fixture: the remote's main is the release clone's base" "$BASE" "$(remote_ref refs/heads/main)"
assert_eq "fixture: the remote holds no tag yet" "" "$(remote_ref "refs/tags/$TAG")"

run_published_push
assert_eq "happy path, lightweight tag: the Phase 6 push block exits zero" "zero" "$(push_rc_class)"
assert_eq "happy path, lightweight tag: the release step after the block is reached" "1" "$RELEASE_STEP_REACHED"
assert_eq "happy path, lightweight tag: the remote's main is the release commit" \
    "$RELEASE_COMMIT" "$(remote_ref refs/heads/main)"
assert_eq "happy path, lightweight tag: the tag is on the remote at the release commit" \
    "$RELEASE_COMMIT" "$(remote_ref "refs/tags/$TAG")"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 4: happy path, annotated tag -> branch and tag object both published --"
# ---------------------------------------------------------------------------
build_fixture c4 annotated

run_published_push
assert_eq "happy path, annotated tag: the Phase 6 push block exits zero" "zero" "$(push_rc_class)"
assert_eq "happy path, annotated tag: the release step after the block is reached" "1" "$RELEASE_STEP_REACHED"
assert_eq "happy path, annotated tag: the remote's main is the release commit" \
    "$RELEASE_COMMIT" "$(remote_ref refs/heads/main)"
assert_eq "happy path, annotated tag: the tag is on the remote as a tag object" \
    "tag" "$(git -C "$ORIGIN" cat-file -t "refs/tags/$TAG")"
assert_eq "happy path, annotated tag: that tag object peels to the release commit" \
    "$RELEASE_COMMIT" "$(remote_ref "refs/tags/$TAG^{commit}")"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 5: tag already on the remote -> rejected, branch not published --"
# ---------------------------------------------------------------------------
# Atomicity cuts both ways: the branch must not go out without its tag either.
build_fixture c5 lightweight tag-taken
assert_eq "fixture: the remote already holds the tag at the base commit" "$BASE" "$(remote_ref "refs/tags/$TAG")"

run_published_push
assert_eq "taken tag: the Phase 6 push block exits non-zero" "non-zero" "$(push_rc_class)"
assert_eq "taken tag: the release step after the block is never reached" "0" "$RELEASE_STEP_REACHED"
assert_eq "taken tag: the remote's main stays at the base commit" "$BASE" "$(remote_ref refs/heads/main)"
assert_eq "taken tag: the remote's tag still points where it did" "$BASE" "$(remote_ref "refs/tags/$TAG")"

# ---------------------------------------------------------------------------
echo ""
echo "-- doc drift: release.md and release-reference.md still specify what this suite implements --"
# ---------------------------------------------------------------------------
MD="$(cat "$RELEASE_MD")"
REF="$(cat "$RELEASE_REFERENCE_MD")"

assert_contains "release.md Phase 6 pushes the branch and the tag in one atomic push" \
    "$MD" 'git push --atomic origin "$(git symbolic-ref --short HEAD)" "refs/tags/v$NEW"'
assert_not_contains "release.md no longer relies on --follow-tags (annotated tags only)" \
    "$MD" '--follow-tags'
assert_not_contains "release.md no longer follows a rejected branch push with a separate tag push" \
    "$MD" 'git push origin "v$NEW"'
assert_not_contains "release.md no longer probes the remote with ls-remote before pushing the tag" \
    "$MD" 'git ls-remote --exit-code --tags origin "refs/tags/v$NEW"'

assert_contains "release-reference.md documents the atomic push" \
    "$REF" 'git push --atomic origin "$(git symbolic-ref --short HEAD)" "refs/tags/v$NEW"'
# The reference may still NAME --follow-tags / ls-remote while explaining why
# they are gone; what must not survive is either old command form.
assert_not_contains "release-reference.md no longer prescribes the --follow-tags push" \
    "$REF" 'git push --follow-tags'
assert_not_contains "release-reference.md no longer prescribes the ls-remote tag probe" \
    "$REF" 'git ls-remote --exit-code --tags'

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
