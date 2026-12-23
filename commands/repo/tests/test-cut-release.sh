#!/usr/bin/env bash
# Test suite for scripts/cut-release.sh — the decision
# .github/workflows/tag-version.yml runs on main after every merge (#1427).
#
# A pull request no longer bumps VERSION or edits CHANGELOG.md: it leaves its
# changelog entry in changelog.d/<name>.md and main cuts the release. This
# suite builds that history in a scratch git fixture — a main that receives
# merge commits shaped like the forge's — and runs the copied script against
# it: what is judged (every first-parent commit since the last VERSION bump,
# each as a merge of its own, with its pull request's body read from the
# forge), what is cut (one bump that folds every pending entry) and what is
# refused (a dirty tree, a shallow clone, a forge lookup that fails).
#
# The forge is a fake `gh` first on PATH: it answers the one call the script
# makes with the pull-request body registered for that merge commit, and runs
# the script's own jq filter through the real jq.
#
# Structured like commands/repo/tests/test-version-script.sh: pure bash, no
# test framework, PASS/FAIL counters via lib/assert.sh, a scratch-git fixture.
# `pnpm test` delegates to this file via hooks/repo/tests/run.sh.
#
# Usage: ./commands/repo/tests/test-cut-release.sh
# Exit code 0 = all tests pass, 1 = failures detected.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
CUT="$REPO_ROOT/scripts/cut-release.sh"
VERSION_SH="$REPO_ROOT/scripts/version.sh"
GATE="$REPO_ROOT/scripts/check-installed-surface-version-bump.sh"
HEADING_CHECK="$REPO_ROOT/scripts/check-changelog-version.sh"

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

for f in "$CUT" "$VERSION_SH" "$GATE" "$HEADING_CHECK"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: $f not found" >&2
        exit 1
    fi
done

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/test-cut-release.XXXXXX")"
trap 'rm -rf "$WORKDIR" 2>/dev/null || true' EXIT

export GIT_AUTHOR_NAME="test" GIT_AUTHOR_EMAIL="test@example.com"
export GIT_COMMITTER_NAME="test" GIT_COMMITTER_EMAIL="test@example.com"

MARKER='<!-- loom:no-surface-change -->'

REPO="$WORKDIR/repo"
GHDIR="$WORKDIR/gh"
BODIES="$WORKDIR/bodies"       # <merge sha> -> the pull request's body

# The fake forge. It stands in for `gh api` only, and fails every other call,
# so a script that starts asking the forge for anything else fails here first.
mkdir -p "$GHDIR" "$BODIES"
cat > "$GHDIR/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "${1:-}" = api ] || { echo "fake gh: only 'gh api' is supported (got: $*)" >&2; exit 1; }
path="$2"
shift 2
[ "${1:-}" = --jq ] || { echo "fake gh: expected --jq (got: $*)" >&2; exit 1; }
if [ -n "${FAKE_GH_FAIL:-}" ]; then
    echo "fake gh: HTTP 502 Bad Gateway" >&2
    exit 1
fi
# repos/<owner>/<repo>/commits/<sha>/pulls — anything else is not the call
# the script is supposed to make.
[[ "$path" =~ ^repos/[^/]+/[^/]+/commits/[0-9a-f]{40}/pulls$ ]] \
    || { echo "fake gh: unexpected path: $path" >&2; exit 1; }
sha="${path%/pulls}"
sha="${sha##*/}"
if [ ! -f "$FAKE_GH_BODIES/$sha" ]; then
    echo "[]"
    exit 0
fi
body="$(cat "$FAKE_GH_BODIES/$sha")"
printf '[{"number": 1, "state": "closed", "merge_commit_sha": "%s", "body": %s}]' \
    "$sha" "$(jq -Rn --arg b "$body" '$b')" | jq -r "$2"
EOF
chmod +x "$GHDIR/gh"
export PATH="$GHDIR:$PATH"
export FAKE_GH_BODIES="$BODIES"
export GITHUB_REPOSITORY="example/repo"

# make_main: a fixture main at VERSION 1.0.0 with the four scripts copied in
# at the paths the real ones have, so each resolves its siblings the way it
# does in this repo. The base commit added VERSION, so it is the last bump.
make_main() {
    rm -rf "$REPO"
    git_fixture_init "$REPO"
    git -C "$REPO" checkout -q -b main
    mkdir -p "$REPO/scripts" "$REPO/commands/repo"
    cp "$CUT" "$VERSION_SH" "$GATE" "$HEADING_CHECK" "$REPO/scripts/"
    printf '%s\n' "1.0.0" > "$REPO/VERSION"
    printf '{\n  "name": "fixture",\n  "version": "1.0.0"\n}\n' > "$REPO/package.json"
    printf '# Changelog\n\n## Unreleased\n\n## 1.0.0 (2026-01-01)\n\n- base\n' > "$REPO/CHANGELOG.md"
    echo "hello" > "$REPO/commands/repo/foo.md"
    echo "unrelated" > "$REPO/README.md"
    git -C "$REPO" add -A
    git -C "$REPO" commit -q -m "base"
}

# pr_branch <name>: start pull-request branch pr-<name> off main.
pr_branch() { git -C "$REPO" checkout -q -b "pr-$1" main; }

# commit_edits <message> [marked]: commit everything, with the
# no-surface-change marker in the message when a second argument is given.
commit_edits() {
    git -C "$REPO" add -A
    if [[ -n "${2:-}" ]]; then
        git -C "$REPO" commit -q -m "$1

$MARKER"
    else
        git -C "$REPO" commit -q -m "$1"
    fi
}

# surface_change [path]: an unmarked change to the installed surface.
surface_change() {
    local path="${1:-commands/repo/foo.md}"
    mkdir -p "$REPO/$(dirname "$path")"
    echo "changed" >> "$REPO/$path"
    git -C "$REPO" commit -q -am "feat: change installed behavior"
}

# test_only_change <marked?>: a watched change that does not alter installed
# behavior (a test file), marked when given an argument.
test_only_change() {
    mkdir -p "$REPO/commands/repo/tests"
    echo "# test" >> "$REPO/commands/repo/tests/inner.sh"
    if [[ -n "${1:-}" ]]; then
        commit_edits "test: edit a test" marked
    else
        commit_edits "test: edit a test"
    fi
}

# fragment <file-name> <text>: leave a pull request's changelog entry in
# changelog.d/.
fragment() {
    mkdir -p "$REPO/changelog.d"
    printf '%s\n' "$2" > "$REPO/changelog.d/$1"
}

# land <name>: merge pr-<name> into main with a merge commit, as the forge does.
land() {
    git -C "$REPO" checkout -q main
    git -C "$REPO" merge -q --no-ff --no-edit "pr-$1" >/dev/null
}

# with_body <text>: register <text> as the body of the pull request that
# produced the merge commit main is on now.
with_body() { printf '%s' "$1" > "$BODIES/$(head_sha)"; }

head_sha() { git -C "$REPO" rev-parse HEAD; }
head_subject() { git -C "$REPO" log -1 --format=%s; }
version() { tr -d '[:space:]' < "$REPO/VERSION"; }

# run_cut <args...>: run the fixture's cut-release.sh, capturing both streams
# in OUT and the exit status in RC.
run_cut() {
    RC=0
    OUT="$(cd "$REPO" && ./scripts/cut-release.sh "$@" 2>&1)" || RC=$?
}

# normalized_changelog: CHANGELOG.md with the date of the heading just cut
# replaced by DATE, so a case can compare the whole file.
normalized_changelog() {
    sed -E 's/^(## [0-9]+\.[0-9]+\.[0-9]+ \()[0-9]{4}-[0-9]{2}-[0-9]{2}\)/\1DATE)/' "$REPO/CHANGELOG.md"
}

echo "cut-release.sh test suite"
echo "=========================="

# ---------------------------------------------------------------------------
echo "-- case 1: a merge that leaves the installed surface alone cuts nothing --"
# ---------------------------------------------------------------------------
make_main
pr_branch docs
echo "more" >> "$REPO/README.md"
commit_edits "docs: readme"
land docs
BEFORE="$(head_sha)"
run_cut
assert_eq "no watched change exits 0" "0" "$RC"
assert_contains "no watched change reports nothing to release" "$OUT" "nothing to release"
assert_eq "no watched change leaves main where it was" "$BEFORE" "$(head_sha)"
assert_eq "no watched change leaves VERSION alone" "1.0.0" "$(version)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 2: an unmarked installed-surface merge cuts a release that folds the pending entries --"
# ---------------------------------------------------------------------------
make_main
pr_branch a
surface_change
fragment "10-a.md" '- **a (#10).** works now'
commit_edits "docs: changelog entry"
land a
BEFORE="$(head_sha)"
run_cut
assert_eq "a due release exits 0" "0" "$RC"
assert_contains "the due merge is named" "$OUT" "release due"
assert_contains "the due merge is named by its short sha" "$OUT" "$(git -C "$REPO" rev-parse --short "$BEFORE")"
assert_contains "the gate's reason is shown" "$OUT" "without a VERSION bump"
assert_contains "the new version is reported" "$OUT" "release 1.0.1 is commit"
assert_eq "VERSION moves to the next patch" "1.0.1" "$(version)"
assert_eq "the release is one commit on top of main" "$BEFORE" "$(git -C "$REPO" rev-parse HEAD^)"
assert_eq "the release commit carries version.sh's message" "chore: bump version to 1.0.1" "$(head_subject)"
assert_eq "the release commit holds the version files, the changelog and the folded entry" \
    $'CHANGELOG.md\nVERSION\nchangelog.d/10-a.md\npackage.json' \
    "$(git -C "$REPO" show --format= --name-only HEAD)"
assert_eq "the pending entry now sits under the new heading" \
    $'# Changelog\n\n## Unreleased\n\n## 1.0.1 (DATE)\n\n- **a (#10).** works now\n\n## 1.0.0 (DATE)\n\n- base' \
    "$(normalized_changelog)"
assert_eq "the folded entry is gone from the working tree" "" "$(ls "$REPO/changelog.d" 2>/dev/null)"
assert_contains "the release commit passes version.sh check" "$OUT" "ok: 1.0.1"
assert_contains "the release commit passes the changelog heading check" "$OUT" "ok: CHANGELOG.md has a heading for 1.0.1"
assert_eq "the release commit leaves nothing uncommitted" "" "$(git -C "$REPO" status --porcelain)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 3: running again finds nothing to release --"
# ---------------------------------------------------------------------------
BEFORE="$(head_sha)"
run_cut
assert_eq "a second run exits 0" "0" "$RC"
assert_contains "a second run reports nothing to release" "$OUT" "nothing to release"
assert_eq "a second run leaves main where it was" "$BEFORE" "$(head_sha)"
assert_eq "a second run leaves VERSION at the release" "1.0.1" "$(version)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 4: a watched change covered by a commit marker cuts nothing --"
# ---------------------------------------------------------------------------
make_main
pr_branch t
test_only_change marked
fragment "11-t.md" '- a test-only change (#11)'
commit_edits "docs: changelog entry"
land t
BEFORE="$(head_sha)"
run_cut
assert_eq "a marked test-only merge exits 0" "0" "$RC"
assert_contains "a marked test-only merge reports nothing to release" "$OUT" "nothing to release"
assert_eq "a marked test-only merge leaves main where it was" "$BEFORE" "$(head_sha)"
assert_eq "a marked test-only merge's entry waits for the next release" "11-t.md" "$(ls "$REPO/changelog.d")"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 5: a marker that lives only in the pull request body is honored through the forge --"
# ---------------------------------------------------------------------------
make_main
pr_branch t
test_only_change
land t
with_body "test-only edits

$MARKER"
BEFORE="$(head_sha)"
run_cut
assert_eq "a body marker exits 0" "0" "$RC"
assert_contains "a body marker reports nothing to release" "$OUT" "nothing to release"
assert_eq "a body marker leaves main where it was" "$BEFORE" "$(head_sha)"

# The same merge with no marker in its body is a release: the body was what
# covered it, not the test file.
make_main
pr_branch t
test_only_change
land t
with_body "## Summary

test-only edits, no marker"
run_cut
assert_eq "a body without the marker exits 0" "0" "$RC"
assert_not_contains "a body without the marker is a release" "$OUT" "nothing to release"
assert_eq "a body without the marker cuts the release" "1.0.1" "$(version)"

# Without a forge to ask, the same merge's commit markers decide alone.
make_main
pr_branch t
test_only_change
land t
with_body "test-only edits

$MARKER"
GITHUB_REPOSITORY='' run_cut
assert_eq "no forge: exits 0" "0" "$RC"
assert_contains "no forge: says the commit markers decide alone" "$OUT" "commit markers decide alone"
assert_eq "no forge: the body marker cannot be seen, so the release is cut" "1.0.1" "$(version)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 6: every merge since the last bump is judged; one release covers them all --"
# ---------------------------------------------------------------------------
make_main
pr_branch m
test_only_change marked
fragment "20-m.md" '- marked (#20)'
commit_edits "docs: changelog entry"
land m
pr_branch s
surface_change "lib/x.sh"
fragment "21-s.md" '- surface (#21)'
commit_edits "docs: changelog entry"
land s
BEFORE="$(head_sha)"
run_cut
assert_eq "one due merge among several exits 0" "0" "$RC"
assert_eq "one release covers the whole range" "1.0.1" "$(version)"
assert_eq "one release commit is added" "$BEFORE" "$(git -C "$REPO" rev-parse HEAD^)"
assert_contains "the pending entries are all folded, in file-name order" "$(cat "$REPO/CHANGELOG.md")" $'- marked (#20)\n- surface (#21)'
assert_eq "no pending entry is left behind" "" "$(ls "$REPO/changelog.d" 2>/dev/null)"

# A change pushed straight to main is judged like any other first-parent commit.
make_main
surface_change
BEFORE="$(head_sha)"
run_cut
assert_eq "a direct push to main exits 0" "0" "$RC"
assert_eq "a direct push to main cuts the release" "1.0.1" "$(version)"
assert_eq "the release sits on the pushed commit" "$BEFORE" "$(git -C "$REPO" rev-parse HEAD^)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 7: the highest level the pending entries request decides the release --"
# ---------------------------------------------------------------------------
make_main
pr_branch s
surface_change
fragment "30-s.md" '- a (#30)'
fragment "31-t.minor.md" '- b (#31)'
commit_edits "docs: changelog entries"
land s
run_cut
assert_eq "a .minor.md entry makes the release minor" "1.1.0" "$(version)"
assert_matches "the minor release's heading is cut" "$(cat "$REPO/CHANGELOG.md")" '^## 1\.1\.0 \([0-9]{4}-[0-9]{2}-[0-9]{2}\)$'

# ---------------------------------------------------------------------------
echo ""
echo "-- case 8: a merge that still carried its own VERSION bump is its own release --"
# ---------------------------------------------------------------------------
make_main
pr_branch old
surface_change
echo "1.0.1" > "$REPO/VERSION"
sed -i.bak 's/"version": "1.0.0"/"version": "1.0.1"/' "$REPO/package.json" && rm -f "$REPO/package.json.bak"
printf '# Changelog\n\n## Unreleased\n\n## 1.0.1 (2026-01-02)\n\n- old-style (#40)\n\n## 1.0.0 (2026-01-01)\n\n- base\n' > "$REPO/CHANGELOG.md"
commit_edits "chore: bump version to 1.0.1"
land old
BEFORE="$(head_sha)"
run_cut
assert_eq "a merge carrying its own bump exits 0" "0" "$RC"
assert_contains "a merge carrying its own bump reports nothing to release" "$OUT" "nothing to release"
assert_eq "a merge carrying its own bump leaves main where it was" "$BEFORE" "$(head_sha)"
assert_eq "a merge carrying its own bump keeps its VERSION" "1.0.1" "$(version)"

pr_branch s
surface_change "lib/y.sh"
fragment "41-s.md" '- after (#41)'
commit_edits "docs: changelog entry"
land s
run_cut
assert_eq "the next surface merge releases after the carried bump" "1.0.2" "$(version)"
assert_contains "the next release folds only the entry pending for it" "$(cat "$REPO/CHANGELOG.md")" "- after (#41)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 9: a forge lookup that fails stops the decision --"
# ---------------------------------------------------------------------------
make_main
pr_branch t
test_only_change
land t
with_body "test-only edits

$MARKER"
BEFORE="$(head_sha)"
FAKE_GH_FAIL=1 run_cut
assert_eq "a failed forge lookup exits 2" "2" "$RC"
assert_contains "a failed forge lookup reports the forge error" "$OUT" "HTTP 502"
assert_contains "a failed forge lookup names the merge it could not judge" "$OUT" "$(git -C "$REPO" rev-parse --short HEAD)"
assert_eq "a failed forge lookup cuts nothing on a guess" "$BEFORE" "$(head_sha)"
assert_eq "a failed forge lookup leaves VERSION alone" "1.0.0" "$(version)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 10: a dirty tree and a shallow clone are refused --"
# ---------------------------------------------------------------------------
make_main
pr_branch s
surface_change
land s
BEFORE="$(head_sha)"
echo "dirt" >> "$REPO/README.md"
run_cut
assert_eq "a dirty tree exits 2" "2" "$RC"
assert_contains "a dirty tree is named" "$OUT" "dirty"
assert_eq "a dirty tree cuts nothing" "$BEFORE" "$(head_sha)"

make_main
pr_branch s
surface_change
land s
SHALLOW="$WORKDIR/shallow"
git clone -q --depth 1 "file://$REPO" "$SHALLOW" 2>/dev/null
RC=0
OUT="$(cd "$SHALLOW" && ./scripts/cut-release.sh 2>&1)" || RC=$?
assert_eq "a shallow clone exits 2" "2" "$RC"
assert_contains "a shallow clone is named" "$OUT" "shallow"
assert_eq "a shallow clone cuts nothing" "1.0.0" "$(tr -d '[:space:]' < "$SHALLOW/VERSION")"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 11: the replay from #1427 — two surface PRs from one main, landed in turn --"
# ---------------------------------------------------------------------------
make_main
pr_branch a
surface_change "commands/repo/foo.md"
fragment "50-a.md" '- a (#50)'
commit_edits "docs: changelog entry"
git -C "$REPO" checkout -q main
pr_branch b
surface_change "lib/z.sh"
fragment "51-b.md" '- b (#51)'
commit_edits "docs: changelog entry"
git -C "$REPO" checkout -q main
git -C "$REPO" merge -q --no-ff --no-edit pr-a >/dev/null
run_cut
assert_eq "the replay's first release exits 0" "0" "$RC"
assert_eq "the replay's first release is 1.0.1" "1.0.1" "$(version)"
assert_contains "the replay's first release holds the first PR's entry" "$(cat "$REPO/CHANGELOG.md")" "- a (#50)"
assert_not_contains "the replay's first release does not hold the second PR's entry" "$(cat "$REPO/CHANGELOG.md")" "- b (#51)"
git -C "$REPO" merge-tree --write-tree --name-only --no-messages main pr-b >/dev/null 2>&1
assert_eq "the second PR merges cleanly after the first release" "0" "$?"
git -C "$REPO" merge -q --no-ff --no-edit pr-b >/dev/null
run_cut
assert_eq "the replay's second release exits 0" "0" "$RC"
assert_eq "the replay's second release is 1.0.2" "1.0.2" "$(version)"
assert_eq "both entries are documented under their own releases" \
    $'# Changelog\n\n## Unreleased\n\n## 1.0.2 (DATE)\n\n- b (#51)\n\n## 1.0.1 (DATE)\n\n- a (#50)\n\n## 1.0.0 (DATE)\n\n- base' \
    "$(normalized_changelog)"
(cd "$REPO" && ./scripts/version.sh check >/dev/null 2>&1)
assert_eq "version.sh check passes after both releases" "0" "$?"
(cd "$REPO" && ./scripts/check-changelog-version.sh >/dev/null 2>&1)
assert_eq "the changelog heading check passes after both releases" "0" "$?"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 12: a release that cannot be verified fails loudly --"
# ---------------------------------------------------------------------------
# A main whose CHANGELOG.md lost its Unreleased heading: version.sh still bumps
# and commits, but no heading is cut, so the heading check fails and the
# release is reported rather than handed to the workflow to push.
make_main
printf '# Changelog\n\n## 1.0.0 (2026-01-01)\n\n- base\n' > "$REPO/CHANGELOG.md"
git -C "$REPO" commit -q -am "docs: drop the Unreleased heading"
pr_branch s
surface_change
land s
run_cut
assert_eq "an unverifiable release exits 1" "1" "$RC"
assert_contains "an unverifiable release shows the failed check" "$OUT" "MISSING"
assert_contains "an unverifiable release says nothing was pushed" "$OUT" "not pushed"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 13: --dry-run reports the decision and changes nothing --"
# ---------------------------------------------------------------------------
make_main
pr_branch s
surface_change
fragment "60-s.md" '- s (#60)'
commit_edits "docs: changelog entry"
land s
BEFORE="$(head_sha)"
run_cut --dry-run
assert_eq "--dry-run exits 0" "0" "$RC"
assert_contains "--dry-run reports the release due" "$OUT" "release due"
assert_contains "--dry-run says it is a dry run" "$OUT" "dry run"
assert_eq "--dry-run leaves main where it was" "$BEFORE" "$(head_sha)"
assert_eq "--dry-run leaves VERSION alone" "1.0.0" "$(version)"
assert_eq "--dry-run leaves the pending entry in place" "60-s.md" "$(ls "$REPO/changelog.d")"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 14: usage --"
# ---------------------------------------------------------------------------
make_main
RC=0
OUT="$(cd "$REPO" && ./scripts/cut-release.sh --bogus 2>&1)" || RC=$?
assert_eq "an unknown argument exits 2" "2" "$RC"
assert_contains "an unknown argument is named" "$OUT" "--bogus"
HELP_OUT="$("$REPO/scripts/cut-release.sh" --help 2>&1)"
RC=$?
assert_eq "--help exits 0" "0" "$RC"
assert_contains "--help documents the usage" "$HELP_OUT" "cut-release.sh [--dry-run]"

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
