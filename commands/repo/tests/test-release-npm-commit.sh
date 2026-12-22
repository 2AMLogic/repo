#!/usr/bin/env bash
# Test suite for the npm arm of the Phase 5 apply block documented in
# commands/repo/release.md — the release commit that has to carry the approved
# CHANGELOG entry together with npm's own version files (repo#1440).
#
# Usage: ./commands/repo/tests/test-release-npm-commit.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-release-push-atomic.sh: pure bash,
# no test framework, PASS/FAIL/SKIP/TOTAL counters, git fixtures built through
# lib/git-fixture.sh, and a doc-drift block pinning release.md and
# release-reference.md to what this suite implements. `pnpm test` delegates to
# this file via hooks/repo/tests/run.sh.
#
# WHY THIS FILE EXISTS (repo#1440): Phase 5 step 1 inserts the approved entry
# into the tracked CHANGELOG.md, and step 3 then ran npm's default,
# self-committing bump —
#
#     npm)  npm version <level> -m "chore: bump version to %s" ;;
#
# — which refuses any dirty tree. On the tree step 1 had just edited, npm
# exited 1 with "Git working directory not clean.", the manifest stayed at the
# old version and no tag existed: the npm release path stopped on its own
# approved changelog edit.
#
# release.md is prose an agent reads, not code a harness executes, so the apply
# block is lifted VERBATIM out of the published Markdown (the ```bash block of
# Phase 5 step 3) and run here against real npm in scratch projects — the same
# way test-release-push-atomic.sh runs the published Phase 6 push (repo#858). A
# hand transcription would keep passing while the published block drifted back.

set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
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
# The apply block under test — Phase 5 step 3's ```bash block exactly as
# release.md ships it. The first sed runs from the step-3 list item through the
# closing fence of its block, the second keeps only the fenced block, and the
# third strips the two fence lines and the three-space list indent. The suite
# asserts on (and runs) the published bytes, never a re-typed copy of them.
# ---------------------------------------------------------------------------
PUBLISHED_APPLY_BLOCK="$SCRATCH/published-phase5-apply.sh"
sed -n '/^3\. \*\*Show version-bearing files\*\*/,/^   ```$/p' "$RELEASE_MD" \
    | sed -n '/^   ```bash$/,/^   ```$/p' \
    | sed -e '1d' -e '$d' -e 's/^   //' > "$PUBLISHED_APPLY_BLOCK"

APPROVED_ENTRY="Approved entry: the release commit must carry this line."

# The HOME the published block runs under (see run_published_apply): an empty
# directory, so neither npm nor git reads the host user's configuration.
mkdir -p "$SCRATCH/home"

identify() {
    git -C "$1" config user.email "test@example.invalid"
    git -C "$1" config user.name "Release npm Test"
}

# write_lock <file> -> the lockfile npm itself writes for this dependency-free
# project (`npm install --package-lock-only`, lockfileVersion 3): the version
# appears twice, at the root and under packages[""].
write_lock() {
    cat > "$1" <<'EOF'
{
  "name": "release-npm-fixture",
  "version": "1.0.0",
  "lockfileVersion": 3,
  "requires": true,
  "packages": {
    "": {
      "name": "release-npm-fixture",
      "version": "1.0.0"
    }
  }
}
EOF
}

# build_fixture <case-name> <lock|shrinkwrap|ignored-lock|none> [scripts-json]
#
#   $SCRATCH/<case>/project   npm project on main at 1.0.0 with a tracked
#                             CHANGELOG.md, committed as BASE, and then Phase 5
#                             step 1 applied on top: the approved entry is
#                             inserted and left uncommitted.
#
#   lock          a tracked package-lock.json
#   shrinkwrap    a tracked npm-shrinkwrap.json (npm reads it instead)
#   ignored-lock  a package-lock.json on disk that .gitignore excludes
#   none          no lockfile at all
#
#   [scripts-json] is the body of package.json's "scripts" object, for the
#   cases that need an npm lifecycle script.
build_fixture() {
    local case_dir="$SCRATCH/$1" lock_kind="$2" scripts="${3:-}" extra=""
    REL="$case_dir/project"
    git_fixture_init "$REL" -b main
    identify "$REL"
    [[ -n "$scripts" ]] && extra="$(printf ',\n  "scripts": { %s }' "$scripts")"
    printf '{\n  "name": "release-npm-fixture",\n  "version": "1.0.0",\n  "private": true%s\n}\n' \
        "$extra" > "$REL/package.json"
    printf '# Changelog\n\n## 1.0.0 (2026-01-01)\n\n- First release.\n' > "$REL/CHANGELOG.md"
    case "$lock_kind" in
        lock)         write_lock "$REL/package-lock.json" ;;
        shrinkwrap)   write_lock "$REL/npm-shrinkwrap.json" ;;
        ignored-lock) printf 'package-lock.json\n' > "$REL/.gitignore" ;;
    esac
    git -C "$REL" add -A
    git -C "$REL" commit -qm "base"
    BASE="$(git -C "$REL" rev-parse HEAD)"
    # Written after the base commit so it never becomes tracked: .gitignore
    # already covers it, so the tree is clean, as Phase 1 requires.
    [[ "$lock_kind" == ignored-lock ]] && write_lock "$REL/package-lock.json"
    # Phase 5 step 1 — insert the approved entry into the tracked CHANGELOG.md.
    printf '# Changelog\n\n## 1.0.1 (2026-12-21)\n\n- %s\n\n## 1.0.0 (2026-01-01)\n\n- First release.\n' \
        "$APPROVED_ENTRY" > "$REL/CHANGELOG.md"
}

# run_published_apply <level> <new-version> -> sets APPLY_RC, APPLY_OUT and
# NEXT_STEP_REACHED for the current fixture.
#
# Fills the block's `<level>` placeholder the way the operator's Phase 3 choice
# does, then sources it inside a subshell whose NEXT step stands in for Phase 5
# step 4 and Phase 6: if the block fails without ending the shell, that step is
# reached. npm is isolated from the host: inherited npm_* / NPM_* variables are
# dropped (`pnpm test` exports a set of them) and HOME, the cache and both
# npmrc paths point into the scratch directory, so a host `git-tag-version` or
# `sign-git-tag` setting cannot change what the published command does.
run_published_apply() {
    local level="$1" new="$2" block var
    block="$(dirname "$REL")/apply.sh"
    sed "s/<level>/$level/g" "$PUBLISHED_APPLY_BLOCK" > "$block"
    NEXT_STEP_REACHED=0
    APPLY_OUT="$(
        {
            cd "$REL" || exit 99
            for var in ${!npm_@} ${!NPM_@}; do unset "$var"; done
            export HOME="$SCRATCH/home"
            export npm_config_cache="$SCRATCH/npm-cache"
            export npm_config_userconfig="$SCRATCH/npmrc-user"
            export npm_config_globalconfig="$SCRATCH/npmrc-global"
            export npm_config_update_notifier=false
            # shellcheck disable=SC2034  # both are read by the block sourced below
            VERSION_TOOL="npm" NEW="$new"
            # shellcheck disable=SC1090  # lifted from release.md at run time (repo#858)
            . "$block"
            echo "NEXT_STEP_REACHED"
        } 2>&1
    )"
    APPLY_RC=$?
    [[ "$APPLY_OUT" == *"NEXT_STEP_REACHED"* ]] && NEXT_STEP_REACHED=1
    return 0
}

apply_rc_class() {
    if [[ "$APPLY_RC" -ne 0 ]]; then echo "non-zero"; else echo "zero"; fi
}

# json_at <rev> <file> <js-expression over the parsed document `j`>
json_at() {
    git -C "$REL" show "$1:$2" 2>/dev/null \
        | node -e 'const j = JSON.parse(require("fs").readFileSync(0, "utf8")); console.log('"$3"')' 2>/dev/null
}

tag_commit()   { git -C "$REL" rev-parse -q --verify "refs/tags/$1^{commit}" 2>/dev/null; }
head_commit()  { git -C "$REL" rev-parse HEAD; }
porcelain()    { git -C "$REL" status --porcelain; }
all_tags()     { git -C "$REL" tag --list; }
# The files the commits after BASE touch, space-joined in sorted order.
commit_files() { git -C "$REL" diff --name-only "$BASE" HEAD | sort | tr '\n' ' ' | sed 's/ $//'; }

# assert_no_release <label> [expected staged paths] -> the release stopped before commit and tag.
assert_no_release() {
    assert_eq "$1: the apply block exits non-zero" "non-zero" "$(apply_rc_class)"
    assert_eq "$1: the step after the block is never reached" "0" "$NEXT_STEP_REACHED"
    assert_eq "$1: no release tag was created" "" "$(all_tags)"
    assert_eq "$1: no commit was made" "$BASE" "$(head_commit)"
    assert_eq "$1: expected paths left staged" "${2:-}" "$(git -C "$REL" diff --cached --name-only)"
}

echo "release.md Phase 5 npm release-commit test suite"
echo "================================================="
echo ""

# ---------------------------------------------------------------------------
echo "-- case 0: the published apply block was lifted intact --"
# ---------------------------------------------------------------------------
# If release.md is ever restructured so the lift above captures nothing (or a
# different block), every later case would run the wrong code; fail here,
# loudly, instead.
LIFTED="$(cat "$PUBLISHED_APPLY_BLOCK")"
assert_matches "lifted block is not empty" "$LIFTED" '.'
assert_contains "lifted block is Phase 5's tool dispatch" "$LIFTED" 'case "$VERSION_TOOL" in'
assert_matches "lifted block has an npm arm" "$LIFTED" '^[[:space:]]*npm\)'
assert_contains "lifted block bumps npm in files-only mode" "$LIFTED" '--no-git-tag-version'
assert_not_contains "lifted block no longer runs npm's self-committing bump" \
    "$LIFTED" 'npm version <level> -m'

if ! command -v npm >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1; then
    skip "behaviour cases 1-12 (the published npm arm against real npm)" "npm or node not installed"
else

# ---------------------------------------------------------------------------
echo ""
echo "-- case 1: tracked changelog + package lock -> one release commit, tagged --"
# ---------------------------------------------------------------------------
# The reported case: 1.0.0, a tracked CHANGELOG.md and package-lock.json, the
# approved entry already inserted, and a patch release.
build_fixture c1 lock
assert_eq "fixture: step 1 left exactly the approved CHANGELOG edit uncommitted" \
    " M CHANGELOG.md" "$(porcelain)"
assert_eq "fixture: no tag exists yet" "" "$(all_tags)"

run_published_apply patch 1.0.1
assert_eq "lockfile: the apply block exits zero" "zero" "$(apply_rc_class)"
assert_eq "lockfile: the step after the block is reached" "1" "$NEXT_STEP_REACHED"
assert_eq "lockfile: v1.0.1 is the only tag" "v1.0.1" "$(all_tags)"
assert_eq "lockfile: v1.0.1 is an annotated tag" "tag" "$(git -C "$REL" cat-file -t v1.0.1 2>/dev/null)"
assert_eq "lockfile: v1.0.1 points at HEAD" "$(head_commit)" "$(tag_commit v1.0.1)"
assert_eq "lockfile: HEAD is a single new commit on top of the base" \
    "$BASE" "$(git -C "$REL" rev-parse -q --verify 'HEAD^' 2>/dev/null)"
assert_eq "lockfile: exactly one commit was added" "1" "$(git -C "$REL" rev-list --count "$BASE..HEAD")"
assert_eq "lockfile: that commit holds the changelog and both package files" \
    "CHANGELOG.md package-lock.json package.json" "$(commit_files)"
assert_contains "lockfile: the tagged CHANGELOG.md carries the approved entry" \
    "$(git -C "$REL" show v1.0.1:CHANGELOG.md 2>/dev/null)" "$APPROVED_ENTRY"
assert_eq "lockfile: the tagged package.json is at 1.0.1" "1.0.1" "$(json_at v1.0.1 package.json 'j.version')"
assert_eq "lockfile: the tagged package-lock.json is at 1.0.1 (root and packages[\"\"])" \
    "1.0.1 1.0.1" "$(json_at v1.0.1 package-lock.json 'j.version, j.packages[""].version')"
assert_eq "lockfile: the working tree is clean" "" "$(porcelain)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 2: no lockfile -> changelog + manifest committed, none invented --"
# ---------------------------------------------------------------------------
build_fixture c2 none
run_published_apply patch 1.0.1
assert_eq "no lockfile: the apply block exits zero" "zero" "$(apply_rc_class)"
assert_eq "no lockfile: v1.0.1 points at HEAD" "$(head_commit)" "$(tag_commit v1.0.1)"
assert_eq "no lockfile: exactly one commit was added" "1" "$(git -C "$REL" rev-list --count "$BASE..HEAD")"
assert_eq "no lockfile: that commit holds the changelog and the manifest" \
    "CHANGELOG.md package.json" "$(commit_files)"
assert_contains "no lockfile: the tagged CHANGELOG.md carries the approved entry" \
    "$(git -C "$REL" show v1.0.1:CHANGELOG.md 2>/dev/null)" "$APPROVED_ENTRY"
assert_eq "no lockfile: the tagged package.json is at 1.0.1" "1.0.1" "$(json_at v1.0.1 package.json 'j.version')"
if [[ ! -e "$REL/package-lock.json" && ! -e "$REL/npm-shrinkwrap.json" ]]; then
    ok "no lockfile: the bump created no lockfile"
else
    no "no lockfile: the bump created no lockfile" "$(ls -A "$REL")"
fi
assert_eq "no lockfile: the working tree is clean" "" "$(porcelain)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 3: no lockfile, npm bump fails -> no commit, no release tag --"
# ---------------------------------------------------------------------------
# A failing `preversion` script makes `npm version` exit non-zero before it
# writes anything.
build_fixture c3 none '"preversion": "exit 1"'
run_published_apply patch 1.0.1
assert_no_release "failed bump"
assert_eq "failed bump: package.json still reads 1.0.0" "1.0.0" \
    "$(node -p 'require(process.argv[1]).version' "$REL/package.json" 2>/dev/null)"
assert_eq "failed bump: the approved CHANGELOG edit is still in the working tree" \
    " M CHANGELOG.md" "$(porcelain)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 4: npm fails after writing the manifest -> still no commit, no tag --"
# ---------------------------------------------------------------------------
# A failing `version` script runs AFTER npm has rewritten package.json, so the
# manifest already reads the requested version: only npm's exit status says the
# bump failed.
build_fixture c4 none '"version": "exit 1"'
run_published_apply patch 1.0.1
assert_eq "fixture: npm had already written 1.0.1 when it failed" "1.0.1" \
    "$(node -p 'require(process.argv[1]).version' "$REL/package.json" 2>/dev/null)"
assert_no_release "bump failed after the write"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 5: the bump lands on another version than confirmed -> no commit, no tag --"
# ---------------------------------------------------------------------------
# The operator confirmed 1.1.0 in Phase 3, but the level applied is a patch.
build_fixture c5 lock
run_published_apply patch 1.1.0
assert_no_release "version mismatch"
assert_contains "version mismatch: the error names the version found" "$APPLY_OUT" "1.0.1"
assert_contains "version mismatch: the error names the version expected" "$APPLY_OUT" "1.1.0"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 6: the release commit is refused -> no release tag --"
# ---------------------------------------------------------------------------
# Never tag an uncommitted bump: a pre-commit hook rejects the commit.
build_fixture c6 lock
HOOKS_DIR="$(git -C "$REL" config core.hooksPath)"
printf '#!/bin/sh\necho "pre-commit: rejected" >&2\nexit 1\n' > "$HOOKS_DIR/pre-commit"
chmod +x "$HOOKS_DIR/pre-commit"
run_published_apply patch 1.0.1
assert_eq "refused commit: the apply block exits non-zero" "non-zero" "$(apply_rc_class)"
assert_eq "refused commit: the step after the block is never reached" "0" "$NEXT_STEP_REACHED"
assert_eq "refused commit: no commit was made" "$BASE" "$(head_commit)"
assert_eq "refused commit: no release tag was created" "" "$(all_tags)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 7: a lockfile git ignores is left out; a tracked shrinkwrap goes in --"
# ---------------------------------------------------------------------------
build_fixture c7a ignored-lock
assert_eq "fixture: the ignored lockfile keeps the tree at the one CHANGELOG edit" \
    " M CHANGELOG.md" "$(porcelain)"
run_published_apply patch 1.0.1
assert_eq "ignored lockfile: the apply block exits zero" "zero" "$(apply_rc_class)"
assert_eq "ignored lockfile: v1.0.1 points at HEAD" "$(head_commit)" "$(tag_commit v1.0.1)"
assert_eq "ignored lockfile: the commit holds the changelog and the manifest only" \
    "CHANGELOG.md package.json" "$(commit_files)"
assert_eq "ignored lockfile: npm still rewrote it on disk" "1.0.1" \
    "$(node -p 'require(process.argv[1]).version' "$REL/package-lock.json" 2>/dev/null)"
assert_eq "ignored lockfile: the working tree is clean" "" "$(porcelain)"

build_fixture c7b shrinkwrap
run_published_apply patch 1.0.1
assert_eq "shrinkwrap: the apply block exits zero" "zero" "$(apply_rc_class)"
assert_eq "shrinkwrap: v1.0.1 points at HEAD" "$(head_commit)" "$(tag_commit v1.0.1)"
assert_eq "shrinkwrap: the commit holds the changelog, the manifest and the shrinkwrap" \
    "CHANGELOG.md npm-shrinkwrap.json package.json" "$(commit_files)"
assert_eq "shrinkwrap: the tagged npm-shrinkwrap.json is at 1.0.1 (root and packages[\"\"])" \
    "1.0.1 1.0.1" "$(json_at v1.0.1 npm-shrinkwrap.json 'j.version, j.packages[""].version')"
assert_eq "shrinkwrap: the working tree is clean" "" "$(porcelain)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 8: what a \`version\` script stages joins the release commit --"
# ---------------------------------------------------------------------------
# npm's documented build idiom ("version": "npm run build && git add -A dist").
# A self-committing `npm version` commits what the script staged; the explicit
# release commit has to keep doing so, or the tree is left dirty behind the tag.
build_fixture c8 lock '"version": "echo built > dist.txt && git add dist.txt"'
run_published_apply patch 1.0.1
assert_eq "version script: the apply block exits zero" "zero" "$(apply_rc_class)"
assert_eq "version script: v1.0.1 points at HEAD" "$(head_commit)" "$(tag_commit v1.0.1)"
assert_eq "version script: exactly one commit was added" "1" "$(git -C "$REL" rev-list --count "$BASE..HEAD")"
assert_eq "version script: the staged build output is in the release commit" \
    "CHANGELOG.md dist.txt package-lock.json package.json" "$(commit_files)"
assert_eq "version script: the working tree is clean" "" "$(porcelain)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 9: lifecycle scripts replace or remove the approved changelog --"
# ---------------------------------------------------------------------------
build_fixture c9a lock '"version": "echo regenerated > CHANGELOG.md && git add CHANGELOG.md"'
run_published_apply patch 1.0.1
assert_no_release "regenerated changelog" "CHANGELOG.md"
assert_contains "regenerated changelog: operator is told what to review" "$APPLY_OUT" "review CHANGELOG.md"

build_fixture c9b none '"postversion": "rm CHANGELOG.md"'
run_published_apply patch 1.0.1
assert_no_release "removed changelog" "CHANGELOG.md"
assert_contains "removed changelog: operator is told what to review" "$APPLY_OUT" "review CHANGELOG.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 10: a successful commit hook restages an old release file --"
# ---------------------------------------------------------------------------
for release_file in CHANGELOG.md package.json package-lock.json npm-shrinkwrap.json; do
    lock_kind=lock
    [[ "$release_file" == npm-shrinkwrap.json ]] && lock_kind=shrinkwrap
    build_fixture "c10-$release_file" "$lock_kind"
    hook="$(git -C "$REL" config core.hooksPath)/pre-commit"
    # Restore only the index entry. The working copy still has the approved data.
    printf '#!/bin/sh\ngit restore --staged -- "%s"\n' "$release_file" > "$hook"
    chmod +x "$hook"
    run_published_apply patch 1.0.1
    assert_eq "$release_file: the hook succeeded and left the commit for inspection" \
        "$BASE" "$(git -C "$REL" rev-parse --verify 'HEAD^' 2>/dev/null)"
    assert_eq "$release_file: the commit contains the file the hook staged" \
        "$(git -C "$REL" rev-parse "$BASE:$release_file")" "$(git -C "$REL" rev-parse "HEAD:$release_file")"
    assert_eq "$release_file: the apply block exits non-zero" "non-zero" "$(apply_rc_class)"
    assert_eq "$release_file: the push phase is never reached" "0" "$NEXT_STEP_REACHED"
    assert_eq "$release_file: no release tag was created" "" "$(all_tags)"
    assert_contains "$release_file: the error identifies the commit to inspect" \
        "$APPLY_OUT" "Inspect local commit $(head_commit)"
done

# ---------------------------------------------------------------------------
echo ""
echo "-- case 11: npm succeeds but leaves an invalid release lockfile --"
# ---------------------------------------------------------------------------
# Replace npm's output in a successful postversion script so the stale file
# also reproduces when the suite runs with permission to write read-only files.
while IFS='|' read -r scenario lock_kind lockfile replacement; do
    build_fixture "c11-$scenario" "$lock_kind" "\"postversion\": \"cp ../replacement.json $lockfile\""
    printf '%s\n' "$replacement" > "$(dirname "$REL")/replacement.json"
    run_published_apply patch 1.0.1
    assert_no_release "$scenario" "$(printf 'CHANGELOG.md\n%s\npackage.json' "$lockfile")"
    assert_contains "$scenario: the error names the staged lockfile" "$APPLY_OUT" "staged $lockfile"
done <<'EOF'
stale root version|lock|package-lock.json|{"version":"1.0.0","packages":{"":{"version":"1.0.1"}}}
stale root package version|shrinkwrap|npm-shrinkwrap.json|{"version":"1.0.1","packages":{"":{"version":"1.0.0"}}}
unreadable lockfile|lock|package-lock.json|not JSON
EOF

# ---------------------------------------------------------------------------
echo ""
echo "-- case 12: the working manifest was bumped but the staged manifest is stale --"
# ---------------------------------------------------------------------------
build_fixture c12 lock
git -C "$REL" update-index --assume-unchanged -- package.json || exit 1
run_published_apply patch 1.0.1
assert_eq "stale manifest: npm updated the working copy" "1.0.1" \
    "$(node -p 'require(process.argv[1]).version' "$REL/package.json")"
assert_eq "stale manifest: the index still contains the old version" "1.0.0" \
    "$(json_at '' package.json 'j.version')"
assert_no_release "stale manifest" "$(printf 'CHANGELOG.md\npackage-lock.json')"
assert_contains "stale manifest: the error names the staged manifest" "$APPLY_OUT" "staged package.json"

fi

# ---------------------------------------------------------------------------
echo ""
echo "-- doc drift: release.md and release-reference.md still specify what this suite implements --"
# ---------------------------------------------------------------------------
MD="$(cat "$RELEASE_MD")"
REF="$(cat "$RELEASE_REFERENCE_MD")"

assert_contains "release.md bumps npm in files-only mode" "$MD" '--no-git-tag-version'
assert_not_contains "release.md no longer runs the self-committing npm bump" \
    "$MD" 'npm version <level> -m'
assert_contains "release.md says why: self-committing npm refuses the tree step 1 edited" \
    "$MD" 'Git working directory not clean'
assert_contains "release.md still commits a non-self-committing bump before tagging it" \
    "$MD" 'never tag an uncommitted bump'

assert_contains "release-reference.md documents the npm apply branch" "$REF" '### `npm` apply branch'
assert_contains "release-reference.md names the files-only bump" "$REF" '--no-git-tag-version'
assert_contains "release-reference.md names npm's refusal of the edited tree" \
    "$REF" 'Git working directory not clean'
assert_contains "release-reference.md points at this suite" \
    "$REF" 'commands/repo/tests/test-release-npm-commit.sh'

# ---------------------------------------------------------------------------
echo ""
echo "========================================="
echo "  Total:  $TOTAL"
printf "  ${GREEN}Passed${NC}: %s\n" "$PASS"
printf "  ${RED}Failed${NC}: %s\n" "$FAIL"
printf "  ${YELLOW}Skipped${NC}: %s\n" "$SKIP"
echo "========================================="

if [[ $FAIL -gt 0 ]]; then
    printf "\n${RED}TESTS FAILED${NC}\n"
    exit 1
fi
printf "\n${GREEN}ALL TESTS PASSED${NC}\n"
exit 0
