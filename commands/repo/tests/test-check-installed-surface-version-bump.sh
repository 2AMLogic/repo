#!/usr/bin/env bash
# Test suite for scripts/check-installed-surface-version-bump.sh — the gate
# with two verdicts about this repo's installed surface (commands/, skills/,
# hooks/, lib/, install.sh, uninstall.sh, scripts/repo/) and VERSION (#387,
# #416). Its default mode reports a watched change that is waiting for a
# release and not covered by the `<!-- loom:no-surface-change -->` marker —
# what scripts/cut-release.sh asks on main; `--forbid-bump` fails a pull
# request that changes a version value (#1427).
#
# Structured like .loom/scripts/tests/test-check-defaults-version-bump.sh
# (the vendored upstream sibling this wrapper mirrors the contract of): a
# throwaway scratch git repo fixture, exercised against every branch of the
# gate's decision tree. `pnpm test` delegates to this file via
# hooks/repo/tests/run.sh.
#
# Usage: ./commands/repo/tests/test-check-installed-surface-version-bump.sh
# Exit code 0 = all tests pass, 1 = failures detected.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/check-installed-surface-version-bump.sh"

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

if [[ ! -x "$SCRIPT" ]]; then
    echo "FATAL: check-installed-surface-version-bump.sh missing or not executable at $SCRIPT" >&2
    exit 1
fi

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/test-installed-surface-version-bump.XXXXXX")"
trap 'rm -rf "$WORKDIR" 2>/dev/null || true' EXIT

export GIT_AUTHOR_NAME="test" GIT_AUTHOR_EMAIL="test@example.com"
export GIT_COMMITTER_NAME="test" GIT_COMMITTER_EMAIL="test@example.com"

REPO="$WORKDIR/repo"

# Fresh repo with a base commit carrying commands/foo.md and VERSION=1.0.0,
# tagged "base". Callers add more commits on top and diff against "base".
make_fixture() {
    make_fixture_version 1.0.0
}

# Like make_fixture, but the base commit carries an explicit VERSION value.
# Pass "none" to omit VERSION from the base commit entirely.
make_fixture_version() {
    local v="${1:-1.0.0}"
    rm -rf "$REPO"
    git_fixture_init "$REPO"
    git -C "$REPO" checkout -q -b main
    mkdir -p "$REPO/commands/repo"
    echo "hello" > "$REPO/commands/repo/foo.md"
    if [[ "$v" != "none" ]]; then
        echo "$v" > "$REPO/VERSION"
    fi
    echo "unrelated" > "$REPO/README.md"
    git -C "$REPO" add -A
    git -C "$REPO" commit -q -m "base"
    git -C "$REPO" tag base
}

MARKER='<!-- loom:no-surface-change -->'

# commit_line <path> <line> <message> [marked]
#
# Append <line> to <path> (creating its directories as needed) and commit it
# on the fixture's current branch. A 4th argument puts the no-surface-change
# marker in the commit message.
commit_line() {
    local path="$1" line="$2" msg="$3" marked="${4:-}"
    mkdir -p "$REPO/$(dirname "$path")"
    echo "$line" >> "$REPO/$path"
    git -C "$REPO" add -A
    if [[ -n "$marked" ]]; then
        git -C "$REPO" commit -q -m "$msg

$MARKER"
    else
        git -C "$REPO" commit -q -m "$msg"
    fi
}

# set_version <version> <message>
set_version() {
    echo "$1" > "$REPO/VERSION"
    git -C "$REPO" commit -q -am "$2"
}

# run_gate <base-ref> <head-ref> [pr-body] -> OUT, RC. PR_BODY is empty unless
# given, which is what a merge_group run supplies (#843).
run_gate() {
    local base="$1" head="$2" body="${3:-}"
    RC=0
    OUT="$(cd "$REPO" && PR_BODY="$body" "$SCRIPT" --base "$base" --head "$head" 2>&1)" || RC=$?
}

short_sha() {
    git -C "$REPO" rev-parse --short "$1"
}

echo "check-installed-surface-version-bump.sh test suite"
echo "===================================================="
echo ""

# ---------------------------------------------------------------------------
echo "-- case 1: no watched-surface change passes --"
# ---------------------------------------------------------------------------
make_fixture
echo "more" >> "$REPO/README.md"
git -C "$REPO" commit -q -am "readme only"
OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)"
STATUS=$?
assert_eq "no watched change exits 0" "0" "$STATUS"
assert_contains "no watched change prints OK" "$OUT" "OK"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 2: a VERSION bump does not cover a watched-surface change (#1669) --"
# ---------------------------------------------------------------------------
# The gate does not read VERSION: scripts/cut-release.sh decides which commits
# are releases, and asks the gate only about the others.
make_fixture
echo "changed" >> "$REPO/commands/repo/foo.md"
echo "1.0.1" > "$REPO/VERSION"
git -C "$REPO" commit -q -am "bump"
RC=0
ERR_OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)" || RC=$?
assert_eq "watched change + VERSION bump exits 1" "1" "$RC"
assert_contains "watched change + VERSION bump lists the changed file" "$ERR_OUT" "commands/repo/foo.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 3: watched-surface change without a VERSION bump fails --"
# ---------------------------------------------------------------------------
make_fixture
echo "changed" >> "$REPO/commands/repo/foo.md"
git -C "$REPO" commit -q -am "command change, no bump"
ERR_OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1 >/dev/null)"
RC=0
( cd "$REPO" && "$SCRIPT" --base base >/dev/null 2>&1 ) || RC=$?
assert_eq "unbumped watched change exits 1" "1" "$RC"
assert_contains "failure output lists the changed file" "$ERR_OUT" "commands/repo/foo.md"
assert_contains "failure output names the release that main cuts for this change" "$ERR_OUT" "cut-release.sh"
assert_not_contains "failure output no longer tells a pull request to bump" "$ERR_OUT" "version.sh bump patch"
assert_contains "failure output mentions the no-surface-change marker escape hatch" "$ERR_OUT" "loom:no-surface-change"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 4: skills/, hooks/, lib/, install.sh, uninstall.sh, scripts/repo/ are all watched --"
# ---------------------------------------------------------------------------
for path in "skills/repo/SKILL.md" "hooks/repo/guard.sh" "lib/foo.sh" "install.sh" "uninstall.sh" "scripts/repo/repo-scrub-forks.sh" "policies/default.json"; do
    make_fixture
    mkdir -p "$REPO/$(dirname "$path")"
    echo "changed" >> "$REPO/$path"
    git -C "$REPO" add -A
    git -C "$REPO" commit -q -m "touch $path, no bump"
    RC=0
    ERR_OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)" || RC=$?
    assert_eq "unbumped $path change exits 1" "1" "$RC"
    assert_contains "failure output lists $path" "$ERR_OUT" "$path"
done

# ---------------------------------------------------------------------------
echo ""
echo "-- case 5: scripts/repo/*.sh change without a VERSION bump fails (#416) --"
# ---------------------------------------------------------------------------
make_fixture
mkdir -p "$REPO/scripts/repo"
echo "changed" >> "$REPO/scripts/repo/resync-installed.sh"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "scripts/repo change, no bump"
RC=0
ERR_OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)" || RC=$?
assert_eq "unbumped scripts/repo/*.sh change exits 1" "1" "$RC"
assert_contains "failure output lists scripts/repo/resync-installed.sh" "$ERR_OUT" "scripts/repo/resync-installed.sh"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 6: scripts/repo/*.sh change + VERSION bump still fails --"
# ---------------------------------------------------------------------------
make_fixture
mkdir -p "$REPO/scripts/repo"
echo "changed" >> "$REPO/scripts/repo/resync-installed.sh"
echo "1.0.1" > "$REPO/VERSION"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "scripts/repo change + bump"
RC=0
ERR_OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)" || RC=$?
assert_eq "scripts/repo/*.sh change + VERSION bump exits 1" "1" "$RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 7: scripts/repo/*.sh change + no-surface-change marker passes --"
# ---------------------------------------------------------------------------
make_fixture
mkdir -p "$REPO/scripts/repo"
echo "changed" >> "$REPO/scripts/repo/resync-installed.sh"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "scripts/repo change

<!-- loom:no-surface-change -->"
OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)"
STATUS=$?
assert_eq "scripts/repo/*.sh change + marker exits 0" "0" "$STATUS"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 8: watched-surface change + PR_BODY marker passes --"
# ---------------------------------------------------------------------------
make_fixture
echo "changed" >> "$REPO/commands/repo/foo.md"
git -C "$REPO" commit -q -am "doc typo fix"
OUT="$(cd "$REPO" && PR_BODY='fixes a typo

<!-- loom:no-surface-change -->' "$SCRIPT" --base base 2>&1)"
STATUS=$?
assert_eq "PR_BODY marker exits 0" "0" "$STATUS"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 9: watched-surface change + commit-message marker passes --"
# ---------------------------------------------------------------------------
make_fixture
echo "changed" >> "$REPO/commands/repo/foo.md"
git -C "$REPO" commit -q -am "doc typo fix

<!-- loom:no-surface-change -->"
OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)"
STATUS=$?
assert_eq "commit-message marker exits 0" "0" "$STATUS"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 10: a change under scripts/ but outside scripts/repo/ never requires a bump --"
# ---------------------------------------------------------------------------
make_fixture
mkdir -p "$REPO/scripts"
echo "changed" >> "$REPO/scripts/version.sh"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "unwatched scripts/ change"
OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)"
STATUS=$?
assert_eq "unwatched scripts/ (outside scripts/repo/) change exits 0" "0" "$STATUS"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 11: usage / arg-handling --"
# ---------------------------------------------------------------------------
make_fixture
RC=0
( cd "$REPO" && "$SCRIPT" >/dev/null 2>&1 ) || RC=$?
assert_eq "missing --base exits 2" "2" "$RC"

RC=0
( cd "$REPO" && "$SCRIPT" --base does-not-exist >/dev/null 2>&1 ) || RC=$?
assert_eq "unknown --base ref exits 2" "2" "$RC"

HELP_OUT="$("$SCRIPT" --help 2>&1)"
STATUS=$?
assert_eq "--help exit code is 0" "0" "$STATUS"
assert_contains "--help mentions Usage" "$HELP_OUT" "Usage"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 12: a VERSION downgrade with a watched change fails (#835) --"
# ---------------------------------------------------------------------------
make_fixture_version 1.0.0
echo "changed" >> "$REPO/commands/repo/foo.md"
echo "0.9.9" > "$REPO/VERSION"
git -C "$REPO" commit -q -am "downgrade"
RC=0
ERR_OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)" || RC=$?
assert_eq "downgraded VERSION exits 1" "1" "$RC"
assert_contains "downgrade failure lists the changed file" "$ERR_OUT" "commands/repo/foo.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 13: a VERSION downgrade + no-surface-change marker passes --"
# ---------------------------------------------------------------------------
make_fixture_version 1.0.0
echo "changed" >> "$REPO/commands/repo/foo.md"
echo "0.9.9" > "$REPO/VERSION"
git -C "$REPO" commit -q -am "downgrade"
OUT="$(cd "$REPO" && PR_BODY='test-only edits

<!-- loom:no-surface-change -->' "$SCRIPT" --base base 2>&1)"
STATUS=$?
assert_eq "downgrade + PR_BODY marker exits 0" "0" "$STATUS"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 14: VERSION touched but rewritten to the same value still fails --"
# ---------------------------------------------------------------------------
make_fixture_version 1.0.0
echo "changed" >> "$REPO/commands/repo/foo.md"
printf '1.0.0 \n' > "$REPO/VERSION"
git -C "$REPO" commit -q -am "equal-value rewrite"
RC=0
ERR_OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)" || RC=$?
assert_eq "equal-value VERSION rewrite exits 1" "1" "$RC"
assert_contains "equal-value rewrite uses the plain no-bump failure text" "$ERR_OUT" "without a VERSION bump"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 15: VERSION newly added at head (absent at base) does not cover the change (#1669) --"
# ---------------------------------------------------------------------------
# A merge that restored a missing VERSION and changed the installed surface
# used to pass as "VERSION was added", and no release was cut for the change.
make_fixture_version none
echo "changed" >> "$REPO/commands/repo/foo.md"
echo "1.0.0" > "$REPO/VERSION"
git -C "$REPO" add -A
git -C "$REPO" commit -q -am "add VERSION"
RC=0
ERR_OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)" || RC=$?
assert_eq "newly added VERSION exits 1" "1" "$RC"
assert_contains "newly added VERSION lists the changed file" "$ERR_OUT" "commands/repo/foo.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 16: a VERSION repaired from a malformed value does not cover the change (#1669) --"
# ---------------------------------------------------------------------------
# 1.0 -> 1.0.0 sorts as an increase, so the repair used to pass as a bump.
make_fixture_version 1.0
echo "changed" >> "$REPO/commands/repo/foo.md"
echo "1.0.0" > "$REPO/VERSION"
git -C "$REPO" commit -q -am "repair VERSION"
RC=0
ERR_OUT="$(cd "$REPO" && "$SCRIPT" --base base 2>&1)" || RC=$?
assert_eq "1.0 -> 1.0.0 (a repair) exits 1" "1" "$RC"
assert_contains "repaired VERSION lists the changed file" "$ERR_OUT" "commands/repo/foo.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 17: a marker on one commit exempts only that commit's changes, not an unmarked installed change elsewhere (#1091) --"
# ---------------------------------------------------------------------------
make_fixture
commit_line "commands/repo/tests/inner.sh" "# test-only" "test: edit a test" marked
commit_line "hooks/repo/guard.sh" "run it" "fix(guard): change installed behavior"
run_gate base HEAD ''
assert_eq "marked test commit then unmarked installed change exits 1" "1" "$RC"
assert_contains "failure names the unmarked installed change" "$OUT" "hooks/repo/guard.sh"
assert_contains "failure names the commit that made it" "$OUT" "$(short_sha HEAD)"
assert_not_contains "failure does not report the covered test edit" "$OUT" "commands/repo/tests/inner.sh"
assert_contains "failure names the release that main cuts for this change" "$OUT" "cut-release.sh"

# The #995 order: the marker sits in a later commit than the installed change.
make_fixture
commit_line "hooks/repo/guard.sh" "run it" "fix(guard): change installed behavior"
commit_line "commands/repo/tests/inner.sh" "# test-only" "test: edit a test" marked
run_gate base HEAD ''
assert_eq "unmarked installed change then marked test commit exits 1" "1" "$RC"
assert_contains "failure names the unmarked installed change (later marker)" "$OUT" "hooks/repo/guard.sh"
assert_contains "failure names the earlier commit that made it" "$OUT" "$(short_sha HEAD^)"
assert_not_contains "failure does not name the covered commit" "$OUT" "$(short_sha HEAD)"
assert_not_contains "failure does not report the covered test edit (later marker)" "$OUT" "commands/repo/tests/inner.sh"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 18: a later marked edit to a file does not excuse an earlier unmarked edit to that file (#1091) --"
# ---------------------------------------------------------------------------
make_fixture
commit_line "commands/repo/foo.md" "behavior change" "fix: change installed behavior"
commit_line "commands/repo/foo.md" "typo fix" "doc: typo fix" marked
run_gate base HEAD ''
assert_eq "unmarked edit then marked edit to the same file exits 1" "1" "$RC"
assert_contains "same-file failure lists the file" "$OUT" "commands/repo/foo.md"
assert_contains "same-file failure names the unmarked commit" "$OUT" "$(short_sha HEAD^)"
assert_not_contains "same-file failure does not name the covered commit" "$OUT" "$(short_sha HEAD)"

make_fixture
commit_line "commands/repo/foo.md" "typo fix" "doc: typo fix" marked
commit_line "commands/repo/foo.md" "behavior change" "fix: change installed behavior"
run_gate base HEAD ''
assert_eq "marked edit then unmarked edit to the same file exits 1" "1" "$RC"
assert_contains "same-file failure (reverse order) lists the file" "$OUT" "commands/repo/foo.md"
assert_contains "same-file failure (reverse order) names the unmarked commit" "$OUT" "$(short_sha HEAD)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 19: a marked watched change plus an unrelated unmarked edit outside the watched paths passes --"
# ---------------------------------------------------------------------------
make_fixture
commit_line "commands/repo/foo.md" "typo fix" "doc: typo fix" marked
commit_line "README.md" "more" "docs: readme"
run_gate base HEAD ''
assert_eq "covered watched change + unmarked unwatched edit exits 0" "0" "$RC"
assert_contains "pass reports commit-marker coverage" "$OUT" "commit"
assert_not_contains "pass does not lean on the PR body" "$OUT" "PR body"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 20: every watched change covered by its own commit marker passes with an empty PR body --"
# ---------------------------------------------------------------------------
make_fixture
commit_line "commands/repo/foo.md" "typo fix" "doc: typo fix" marked
commit_line "hooks/repo/guard.sh" "# comment only" "fix(guard): comment only" marked
commit_line "skills/repo/SKILL.md" "wording" "docs: skill wording" marked
run_gate base HEAD ''
assert_eq "all watched changes covered by their own commits exits 0" "0" "$RC"
assert_contains "pass counts the covered commits" "$OUT" "3 commits"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 21: a PR-body marker still declares the whole PR on pull requests --"
# ---------------------------------------------------------------------------
make_fixture
commit_line "commands/repo/tests/inner.sh" "# test-only" "test: edit a test" marked
commit_line "hooks/repo/guard.sh" "run it" "fix(guard): change installed behavior"
run_gate base HEAD 'test-only edits

<!-- loom:no-surface-change -->'
assert_eq "PR_BODY marker exempts a mixed history" "0" "$RC"
assert_contains "PR_BODY pass names the PR body" "$OUT" "PR body"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 22: the #995 collision - base and topic bump to the same patch, a marked test change rides with an unmarked installed change --"
# ---------------------------------------------------------------------------
make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/tests/inner.sh" "# test-only" "test: gate a check" marked
commit_line "hooks/repo/guard.sh" "run it" "fix(guard): change installed behavior"
set_version 1.0.1 "chore: bump version to 1.0.1"
git -C "$REPO" checkout -q main
commit_line "CHANGELOG.md" "- main entry" "chore: main changelog"
set_version 1.0.1 "chore: bump version to 1.0.1"
# Base merges into the topic; the conflict resolution touches only CHANGELOG.md.
git -C "$REPO" checkout -q topic
commit_line "CHANGELOG.md" "- topic entry" "chore: topic changelog"
git -C "$REPO" merge --no-edit main >/dev/null 2>&1
printf -- "- main entry\n- topic entry\n" > "$REPO/CHANGELOG.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "Merge main into topic (resolve conflicts)"
assert_eq "the merge is a two-parent commit" "3" "$(git -C "$REPO" rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')"
run_gate main topic ''
assert_eq "consumed bump with a mixed history exits 1" "1" "$RC"
assert_contains "collision failure names the uncovered installed change" "$OUT" "hooks/repo/guard.sh"
assert_contains "collision failure names the release that main cuts for this change" "$OUT" "cut-release.sh"
assert_not_contains "collision failure does not report the covered test edit" "$OUT" "commands/repo/tests/inner.sh"
assert_not_contains "collision failure does not blame the unwatched conflict resolution" "$OUT" "CHANGELOG.md"
set_version 1.0.2 "chore: bump version to 1.0.2"
run_gate main topic ''
assert_eq "a strictly greater head VERSION does not cover the installed change either" "1" "$RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 23: a clean merge carries already-marked changes without needing a marker on the merge commit --"
# ---------------------------------------------------------------------------
# Both sides edit the same watched file: the merge result differs from each
# parent, but the merge wrote no line of its own.
make_fixture
printf 'l1\nl2\nl3\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" commit -q -am "layout"
git -C "$REPO" checkout -q -b topic
printf 'l1-topic\nl2\nl3\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "doc: topic line

$MARKER"
git -C "$REPO" checkout -q main
printf 'l1\nl2\nl3-main\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" commit -q -am "doc: main line"
git -C "$REPO" checkout -q topic
git -C "$REPO" merge -q --no-edit main >/dev/null 2>&1
run_gate main topic ''
assert_eq "clean merge of the same file carrying a marked change exits 0" "0" "$RC"
assert_contains "clean merge passes on commit-marker coverage" "$OUT" "covered"

make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "typo fix" "doc: typo fix" marked
git -C "$REPO" checkout -q main
commit_line "README.md" "base side" "docs: readme"
git -C "$REPO" checkout -q topic
git -C "$REPO" merge -q --no-edit main >/dev/null 2>&1
run_gate main topic ''
assert_eq "clean merge on unwatched paths carrying a marked change exits 0" "0" "$RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 24: a merge resolution that introduces its own watched edit needs coverage --"
# ---------------------------------------------------------------------------
make_fixture
printf 'l1\nl2\nl3\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" commit -q -am "layout"
git -C "$REPO" checkout -q -b topic
printf 'l1\nl2-topic\nl3\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "doc: topic line

$MARKER"
git -C "$REPO" checkout -q main
printf 'l1\nl2-main\nl3\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" commit -q -am "doc: main line"
git -C "$REPO" checkout -q topic
git -C "$REPO" merge --no-edit main >/dev/null 2>&1
printf 'l1\nl2-both\nl3\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "Merge main into topic (resolve conflicts)"
run_gate main topic ''
assert_eq "unmarked merge resolution introducing a watched edit exits 1" "1" "$RC"
assert_contains "resolution failure names the file the merge introduced" "$OUT" "commands/repo/foo.md"
assert_contains "resolution failure names the merge commit" "$OUT" "$(short_sha topic)"
assert_not_contains "resolution failure does not blame the covered topic commit" "$OUT" "$(short_sha topic^1)"
git -C "$REPO" commit -q --amend -m "Merge main into topic (resolve conflicts)

$MARKER"
run_gate main topic ''
assert_eq "merge resolution carrying its own marker exits 0" "0" "$RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 25: a synthetic merge-group head (no PR body) --"
# ---------------------------------------------------------------------------
# The queue stacks PR branches onto the base with merge commits; PR_BODY is
# empty there, so only commit-message markers can cover a watched change.
make_fixture
git -C "$REPO" checkout -q -b pr-a
commit_line "commands/repo/tests/inner.sh" "# test-only" "test: edit a test" marked
git -C "$REPO" checkout -q main
git -C "$REPO" checkout -q -b pr-b
commit_line "hooks/repo/guard.sh" "run it" "fix(guard): change installed behavior"
git -C "$REPO" checkout -q -b group main
git -C "$REPO" merge -q --no-ff --no-edit pr-a >/dev/null 2>&1
git -C "$REPO" merge -q --no-ff --no-edit pr-b >/dev/null 2>&1
run_gate main group ''
assert_eq "merge group with an uncovered watched edit fails" "1" "$RC"
assert_contains "merge-group failure names the uncovered change" "$OUT" "hooks/repo/guard.sh"
assert_contains "merge-group failure names the commit that made it" "$OUT" "$(short_sha pr-b)"
assert_not_contains "merge-group failure does not report the covered change" "$OUT" "commands/repo/tests/inner.sh"

# Both PRs edit the same watched file in different places: a clean merge
# between neighbours needs no marker of its own.
make_fixture
printf 'l1\nl2\nl3\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" commit -q -am "layout"
git -C "$REPO" checkout -q -b pr-a
printf 'l1-a\nl2\nl3\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "doc: pr-a line

$MARKER"
git -C "$REPO" checkout -q main
git -C "$REPO" checkout -q -b pr-b
printf 'l1\nl2\nl3-b\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "doc: pr-b line

$MARKER"
git -C "$REPO" checkout -q -b group main
git -C "$REPO" merge -q --no-ff --no-edit pr-a >/dev/null 2>&1
git -C "$REPO" merge -q --no-ff --no-edit pr-b >/dev/null 2>&1
run_gate main group ''
assert_eq "merge group whose watched changes are all covered exits 0" "0" "$RC"

make_fixture
git -C "$REPO" checkout -q -b pr-a
commit_line "commands/repo/tests/inner.sh" "# test-only" "test: edit a test" marked
git -C "$REPO" checkout -q main
git -C "$REPO" checkout -q -b pr-b
commit_line "hooks/repo/guard.sh" "run it" "fix(guard): change installed behavior"
set_version 1.0.1 "chore: bump version to 1.0.1"
git -C "$REPO" checkout -q -b group main
git -C "$REPO" merge -q --no-ff --no-edit pr-a >/dev/null 2>&1
git -C "$REPO" merge -q --no-ff --no-edit pr-b >/dev/null 2>&1
run_gate main group ''
assert_eq "merge group whose VERSION increased still fails on the uncovered edit" "1" "$RC"
assert_contains "bumped merge group names the uncovered change" "$OUT" "hooks/repo/guard.sh"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 26: a base that is not an ancestor of the head is refused (#1669) --"
# ---------------------------------------------------------------------------
# main moved ahead of the topic; the base..topic diff shows main's installed
# change in reverse, which no commit on the topic made. The verdict is about
# the commits a head adds to its base, so diverged refs get none.
make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/tests/inner.sh" "# test-only" "test: edit a test" marked
git -C "$REPO" checkout -q main
commit_line "hooks/repo/guard.sh" "landed on main" "fix(guard): landed on main"
git -C "$REPO" checkout -q topic
run_gate main topic ''
assert_eq "diverged refs exit 2" "2" "$RC"
assert_contains "the refusal says the base is not an ancestor" "$OUT" "not an ancestor"
assert_not_contains "diverged refs get no verdict" "$OUT" "FAIL"
run_gate main base ''
assert_eq "a base ahead of the head exits 2" "2" "$RC"
# The refusal says to merge the base into the head.
git -C "$REPO" merge -q --no-edit main >/dev/null 2>&1
run_gate main topic ''
assert_eq "the same topic with the base merged in exits 0" "0" "$RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 27: a watched edit that a later commit reverted is not part of the final diff --"
# ---------------------------------------------------------------------------
# Two unmarked commits touch foo.md and net out, so the diff carries only
# reverted.md; the unmarked commits are held to nothing.
make_fixture
commit_line "commands/repo/foo.md" "tried and reverted" "fix: tried and reverted"
commit_line "commands/repo/reverted.md" "kept" "doc: keep a comment in reverted.md" marked
printf 'hello\n' > "$REPO/commands/repo/foo.md"
git -C "$REPO" commit -q -am "revert foo.md"
run_gate base HEAD ''
assert_eq "watched edits that net out leave nothing for their unmarked commits" "0" "$RC"
assert_contains "netted-out pass counts only the commit that made a kept change" "$OUT" "1 commit"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 28: a rename keeps the history of the name it replaced --"
# ---------------------------------------------------------------------------
# An unmarked commit edits lib/old.txt; a marked commit renames it, edit intact.
make_fixture
mkdir -p "$REPO/lib"
printf 'orig line one\norig line two\norig line three\n' > "$REPO/lib/old.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "add lib/old.txt"
git -C "$REPO" tag -f base >/dev/null
git -C "$REPO" checkout -q -b topic
commit_line "lib/old.txt" "unmarked installed edit" "fix: edit old.txt"
git -C "$REPO" mv lib/old.txt lib/new.txt
git -C "$REPO" commit -q -m "refactor: rename

$MARKER"
run_gate base topic ''
assert_eq "an unmarked edit to a renamed file is not hidden by the marked rename" "1" "$RC"
assert_contains "rename failure names the old path" "$OUT" "lib/old.txt"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 29: a mode change in a merge is the merge's own change --"
# ---------------------------------------------------------------------------
make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "marked edit" "doc: marked edit" marked
git -C "$REPO" checkout -q main
commit_line "README.md" "main side" "docs: readme"
git -C "$REPO" checkout -q topic
git -C "$REPO" merge -q --no-ff --no-commit main >/dev/null 2>&1
chmod +x "$REPO/commands/repo/foo.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "Merge main into topic"
run_gate main topic ''
assert_eq "an unmarked merge that adds the executable bit exits 1" "1" "$RC"
assert_contains "mode failure names the merge commit" "$OUT" "$(short_sha topic)"
assert_contains "mode failure names the file" "$OUT" "commands/repo/foo.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 30: a shallow boundary inside the range cannot establish coverage --"
# ---------------------------------------------------------------------------
# A pull request of an unmarked edit and then a marked one, landed by a merge
# commit that carries the marker. A depth-2 clone holds the merge and both its
# parents, so the base is an ancestor of the head, but the pull request's tip
# is the shallow boundary: the unmarked commit behind it is not there to be
# held to its edit, and the marked merge must not be taken as covering it.
make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "unmarked" "fix: unmarked edit"
commit_line "commands/repo/foo.md" "marked" "doc: marked edit" marked
git -C "$REPO" checkout -q main
git -C "$REPO" merge -q --no-ff -m "Merge topic

$MARKER" topic >/dev/null 2>&1
run_gate 'main^' main ''
assert_eq "full history: a marked merge of an unmarked edit exits 1" "1" "$RC"
assert_contains "full history names the unmarked commit" "$OUT" "$(short_sha 'topic^')  commands/repo/foo.md"
SHALLOW="$WORKDIR/shallow"
rm -rf "$SHALLOW"
git clone -q --depth 2 "file://$REPO" -b main "$SHALLOW" 2>/dev/null
RC=0
OUT="$(cd "$SHALLOW" && PR_BODY="" "$SCRIPT" --base 'HEAD^' --head HEAD 2>&1)" || RC=$?
assert_eq "a shallow boundary in the range exits 1" "1" "$RC"
assert_contains "shallow-boundary failure reports the path as unattributed" "$OUT" "could not be attributed"
assert_contains "shallow-boundary failure names the file" "$OUT" "commands/repo/foo.md"
assert_contains "shallow-boundary failure says to fetch the history" "$OUT" "fetch full history"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 31: a shallow history that does not reach the base is refused (#1669) --"
# ---------------------------------------------------------------------------
# An unmarked edit, then a marked edit to the same file. In a depth-2 clone
# the unmarked commit is the shallow boundary, so nothing leads from the head
# back to the base: the marked one must not be taken as covering the whole
# change, and the gate does not answer.
make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "unmarked" "fix: unmarked edit"
commit_line "commands/repo/foo.md" "marked" "doc: marked edit" marked
run_gate base topic ''
assert_eq "full history: unmarked then marked edit to one file exits 1" "1" "$RC"
SHALLOW="$WORKDIR/shallow"
rm -rf "$SHALLOW"
git clone -q --depth 2 "file://$REPO" -b topic "$SHALLOW" 2>/dev/null
git -C "$SHALLOW" fetch -q --depth 1 origin "refs/tags/base:refs/tags/base" 2>/dev/null
RC=0
OUT="$(cd "$SHALLOW" && PR_BODY="" "$SCRIPT" --base base --head HEAD 2>&1)" || RC=$?
assert_eq "shallow history with the same edits exits 2" "2" "$RC"
assert_contains "the shallow refusal says the base is not an ancestor" "$OUT" "not an ancestor"
assert_contains "the shallow refusal says to fetch the history" "$OUT" "fetch full history"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 32: a clean merge that follows a rename is not the merge's own change --"
# ---------------------------------------------------------------------------
make_fixture
mkdir -p "$REPO/lib"
printf 'l1\nl2\nl3\n' > "$REPO/lib/old.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "add lib/old.txt"
git -C "$REPO" tag -f base >/dev/null
git -C "$REPO" checkout -q -b topic
git -C "$REPO" mv lib/old.txt lib/new.txt
git -C "$REPO" commit -q -m "refactor: rename

$MARKER"
git -C "$REPO" checkout -q main
printf 'l1\nl2\nl3\nmain\n' > "$REPO/lib/old.txt"
git -C "$REPO" commit -q -am "fix: main edits the old name"
git -C "$REPO" checkout -q topic
git -C "$REPO" merge -q --no-edit main >/dev/null 2>&1
run_gate main topic ''
assert_eq "a clean merge across a rename and an old-name edit exits 0" "0" "$RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 33: a rename follows a file added on the topic --"
make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "lib/old.txt" "content" "feat: add lib/old.txt"
git -C "$REPO" mv lib/old.txt lib/new.txt
git -C "$REPO" commit -q -m "refactor: rename

$MARKER"
run_gate base topic ''
assert_eq "unmarked addition renamed by a marked commit exits 1" "1" "$RC"
assert_contains "the unmarked addition is named" "$OUT" "lib/new.txt"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 34: an unrelated conflict does not make the merge own a clean path --"
make_fixture
git -C "$REPO" checkout -q -b topic
echo "topic" >> "$REPO/README.md"
git -C "$REPO" commit -q -am "docs: topic readme"
git -C "$REPO" checkout -q -b side base
echo "side" >> "$REPO/README.md"
git -C "$REPO" add README.md
commit_line "lib/note.txt" "note" "feat: note" marked
git -C "$REPO" checkout -q topic
git -C "$REPO" merge --no-edit side >/dev/null 2>&1
printf 'resolved\n' > "$REPO/README.md"
git -C "$REPO" add README.md
git -C "$REPO" commit -q --no-edit
run_gate base topic ''
assert_eq "a merge resolving only README.md exits 0" "0" "$RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 35: non-ASCII pathnames are compared literally --"
# The diff and each commit name the path byte for byte. A quoted display name
# on either side would match nothing: the marked edit would go unattributed.
make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "lib/café.txt" "marked" "feat: marked" marked
run_gate base topic ''
assert_eq "a UTF-8 path covered by its commit's marker exits 0" "0" "$RC"
commit_line "lib/café.txt" "unmarked" "feat: unmarked"
run_gate base topic ''
assert_eq "an unmarked edit to a UTF-8 path exits 1" "1" "$RC"
assert_contains "it is named literally against the commit that made it" "$OUT" "$(short_sha topic)  lib/café.txt"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 36: a root commit merged into the range cannot establish coverage --"
# A history with a root of its own is merged in; the root and the merge both
# carry the marker. What a parentless commit changed is not listed, so no
# commit in the range can be shown to have made the change.
make_fixture
git -C "$REPO" checkout -q --orphan other
git -C "$REPO" rm -rfq .
commit_line "lib/imported.sh" "imported" "feat: import" marked
git -C "$REPO" checkout -q main
git -C "$REPO" merge -q --allow-unrelated-histories -m "Merge other

$MARKER" other >/dev/null 2>&1
run_gate base main ''
assert_eq "a merged-in root exits 1" "1" "$RC"
assert_contains "merged-in root failure reports the path as unattributed" "$OUT" "could not be attributed"
assert_contains "merged-in root failure names the file" "$OUT" "lib/imported.sh"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 37: --forbid-bump refuses a pull request that changes VERSION (#1427) --"
# ---------------------------------------------------------------------------
# Releases are cut on main, so a version value on a pull request is either a
# duplicate of the cut to come or a stale one. This mode compares the
# extracted version VALUES of merge-base(base, head) and head, nothing else.
run_forbid() {
    local base="$1" head="$2"
    RC=0
    OUT="$(cd "$REPO" && "$SCRIPT" --forbid-bump --base "$base" --head "$head" 2>&1)" || RC=$?
}

# write_nested_package_json <override version> <version>: a package.json whose
# "overrides" entry named version comes before the root version field.
write_nested_package_json() {
    printf '{\n  "name": "fixture",\n  "overrides": {\n    "version": "%s"\n  },\n  "version": "%s"\n}\n' "$1" "$2" > "$REPO/package.json"
}

# add_package_json <version>: commit a package.json carrying <version> and move
# the base tag onto it, so a topic branch can change the value under test.
add_package_json() {
    printf '{\n  "name": "fixture",\n  "version": "%s",\n  "description": "d"\n}\n' "$1" > "$REPO/package.json"
    git -C "$REPO" add package.json
    git -C "$REPO" commit -q -m "add package.json"
    git -C "$REPO" tag -f base >/dev/null
}

make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "changed" "feat: change installed behavior"
set_version 1.0.1 "chore: bump version to 1.0.1"
run_forbid base topic
assert_eq "a PR that bumps VERSION exits 1" "1" "$RC"
assert_contains "refusal names VERSION" "$OUT" "VERSION"
assert_contains "refusal names both values" "$OUT" "1.0.0 -> 1.0.1"
assert_contains "refusal says where releases are cut" "$OUT" "cut on main"
assert_contains "refusal names the branch range it compared" "$OUT" "merge-base"

make_fixture
add_package_json 1.0.0
git -C "$REPO" checkout -q -b topic
commit_line "lib/foo.sh" "changed" "feat: change installed behavior"
printf '{\n  "name": "fixture",\n  "version": "1.0.1",\n  "description": "d"\n}\n' > "$REPO/package.json"
git -C "$REPO" commit -q -am "chore: bump package.json"
run_forbid base topic
assert_eq "a PR that bumps package.json's version exits 1" "1" "$RC"
assert_contains "refusal names package.json" "$OUT" "package.json"

make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "changed" "feat: change installed behavior"
run_forbid base topic
assert_eq "an installed-surface change with no version edit exits 0" "0" "$RC"
assert_contains "pass says no version value changed" "$OUT" "no version value changed"

make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "lib/foo.sh" "changed" "feat: change installed behavior"
git -C "$REPO" checkout -q main
set_version 1.0.1 "chore: bump version to 1.0.1"
run_forbid main topic
assert_eq "a PR whose base bumped after it branched still exits 0" "0" "$RC"

make_fixture
add_package_json 1.0.0
git -C "$REPO" checkout -q -b topic
sed -i.bak 's/"description": "d"/"description": "changed"/' "$REPO/package.json"
rm -f "$REPO/package.json.bak"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "chore: edit package.json description"
commit_line "lib/foo.sh" "changed" "feat: change installed behavior"
run_forbid base topic
assert_eq "a package.json edit that leaves the version alone exits 0" "0" "$RC"

make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "changed" "feat: change installed behavior"
printf '1.0.0 \n' > "$REPO/VERSION"
git -C "$REPO" commit -q -am "chore: rewrite VERSION to the same value"
run_forbid base topic
assert_eq "a VERSION rewritten to the same value exits 0" "0" "$RC"

make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "changed" "feat: change installed behavior"
git -C "$REPO" rm -q VERSION
git -C "$REPO" commit -q -m "chore: remove VERSION"
run_forbid base topic
assert_eq "a PR that removes VERSION exits 1" "1" "$RC"
assert_contains "removal refusal names the lost value" "$OUT" "1.0.0 -> "

make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "changed" "feat: change installed behavior"
set_version 0.9.9 "chore: downgrade"
run_forbid base topic
assert_eq "a PR that lowers VERSION exits 1" "1" "$RC"
assert_contains "downgrade refusal names both values" "$OUT" "1.0.0 -> 0.9.9"

make_fixture
RC=0
( cd "$REPO" && "$SCRIPT" --forbid-bump >/dev/null 2>&1 ) || RC=$?
assert_eq "--forbid-bump without --base exits 2" "2" "$RC"
HELP_OUT="$("$SCRIPT" --forbid-bump --help 2>&1)"
RC=$?
assert_eq "--forbid-bump --help exits 0" "0" "$RC"
assert_contains "--help documents --forbid-bump" "$HELP_OUT" "--forbid-bump"

# Only the root version field is a release, wherever it stands in the file.
make_fixture
write_nested_package_json 1.0.0 1.0.0
git -C "$REPO" add package.json
git -C "$REPO" commit -q -m "add package.json"
git -C "$REPO" tag -f base >/dev/null
git -C "$REPO" checkout -q -b topic
write_nested_package_json 1.0.0 1.0.1
git -C "$REPO" commit -q -am "chore: bump package.json"
run_forbid base topic
assert_eq "a root version changed behind a nested one exits 1" "1" "$RC"
assert_contains "refusal names the root field's values" "$OUT" "package.json: 1.0.0 -> 1.0.1"
write_nested_package_json 2.0.0 1.0.0
git -C "$REPO" commit -q -am "chore: move the override, leave the version alone"
run_forbid base topic
assert_eq "a nested version changed on its own exits 0" "0" "$RC"
echo '{ "version": ' > "$REPO/package.json"
git -C "$REPO" commit -q -am "chore: break package.json"
run_forbid base topic
assert_eq "a package.json that cannot be parsed exits 2" "2" "$RC"
assert_contains "a package.json that cannot be parsed is named" "$OUT" "package.json"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 38: the documented repair clears a refusal and keeps the branch's other edits (#1427) --"
# ---------------------------------------------------------------------------
# A branch from 1.0.0 that carries its own bump, a changelog entry and an
# unrelated package.json edit, while main has released 1.0.2 since.
make_stale_bump() {
    make_fixture
    mkdir -p "$REPO/scripts"
    cp "$REPO_ROOT/scripts/version.sh" "$REPO/scripts/"
    printf '# Changelog\n\n## Unreleased\n\n## 1.0.0 (2026-01-01)\n\n- base\n' > "$REPO/CHANGELOG.md"
    printf '{\n  "name": "fixture",\n  "version": "1.0.0",\n  "private": true,\n  "license": "MIT",\n  "description": "d"\n}\n' > "$REPO/package.json"
    git -C "$REPO" add -A
    git -C "$REPO" commit -q -m "add the release files"
    git -C "$REPO" checkout -q -b topic
    commit_line "commands/repo/foo.md" "changed" "feat: change installed behavior"
    sed -i.bak 's/"description": "d"/"description": "changed"/' "$REPO/package.json" && rm -f "$REPO/package.json.bak"
    printf '# Changelog\n\n## Unreleased\n\n- topic (#80)\n\n## 1.0.0 (2026-01-01)\n\n- base\n' > "$REPO/CHANGELOG.md"
    git -C "$REPO" commit -q -am "docs: describe the change"
    "$REPO/scripts/version.sh" bump patch >/dev/null
    git -C "$REPO" checkout -q main
    "$REPO/scripts/version.sh" bump patch >/dev/null
    "$REPO/scripts/version.sh" bump patch >/dev/null
    # The fixture is its own origin, so `git fetch origin main` has an answer.
    git -C "$REPO" remote add origin "$REPO"
    git -C "$REPO" checkout -q topic
    # What the instructions ask for first: the entry in its own file.
    mkdir -p "$REPO/changelog.d"
    echo "- topic (#80)" > "$REPO/changelog.d/80-topic.md"
}

# assert_repaired <label>: the gate passes, nothing of the branch's own is
# lost, and main's release merges in without a conflict.
assert_repaired() {
    run_forbid main topic
    assert_eq "$1: the gate passes" "0" "$RC"
    assert_contains "$1: the package.json description survives" "$(cat "$REPO/package.json")" '"description": "changed"'
    assert_eq "$1: the entry is in its own file" "- topic (#80)" "$(git -C "$REPO" show topic:changelog.d/80-topic.md)"
    assert_not_contains "$1: the branch's own release heading is gone" "$(cat "$REPO/CHANGELOG.md")" "## 1.0.1"
    assert_eq "$1: nothing is left uncommitted" "" "$(git -C "$REPO" status --porcelain)"
    git -C "$REPO" merge -q --no-edit main >/dev/null 2>&1
    assert_eq "$1: main merges in without a conflict" "0" "$?"
    assert_eq "$1: the branch then holds main's VERSION" "1.0.2" "$(cat "$REPO/VERSION")"
}

make_stale_bump
run_forbid main topic
assert_eq "a stale bump is refused" "1" "$RC"
printf '%s\n' "$OUT" | sed -nE 's/^    (git |\.\/)/\1/p' > "$WORKDIR/repair.sh"
assert_eq "the refusal prints the repair's two commands" "2" "$(grep -c . "$WORKDIR/repair.sh")"
(cd "$REPO" && bash -e "$WORKDIR/repair.sh" && git add changelog.d && git commit -q -m "chore: leave the release to main") >/dev/null 2>&1
assert_eq "the printed repair runs" "0" "$?"
assert_repaired "printed repair"

# CLAUDE.md gives the same repair as a block to run.
make_stale_bump
awk '/^```bash$/ { on = 1; next } /^```$/ { on = 0 } on' "$REPO_ROOT/CLAUDE.md" > "$WORKDIR/repair.sh"
assert_contains "CLAUDE.md's repair block is the one lifted" "$(cat "$WORKDIR/repair.sh")" "git merge-base origin/main HEAD"
(cd "$REPO" && bash -e "$WORKDIR/repair.sh") >/dev/null 2>&1
assert_eq "CLAUDE.md's repair runs" "0" "$?"
assert_repaired "CLAUDE.md's repair"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 39: a marker counts only on a line of its own (#1427) --"
# ---------------------------------------------------------------------------
# A body or message that explains the marker must not declare it: the feature
# it describes would then never be released, and the run would stay green.
make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "changed" "feat: change installed behavior"

# refused_body / accepted_body <label> <body>
refused_body() {
    run_gate base topic "$2"
    assert_eq "PR body, $1: declares nothing" "1" "$RC"
}
accepted_body() {
    run_gate base topic "$2"
    assert_eq "PR body, $1: declares the marker" "0" "$RC"
}

refused_body "quoted in a sentence" "This adds the \`$MARKER\` section to the guide."
refused_body "unquoted in a sentence" "I did not add $MARKER because behavior changes."
refused_body "alone in a code span" "\`$MARKER\`"
refused_body "in a table row" "| marker | $MARKER |"
refused_body "in a block quote" "> $MARKER"
refused_body "in a fenced block" "Add this:

\`\`\`html
$MARKER
\`\`\`

to the body."
refused_body "in a tilde fence that holds a backtick fence" "~~~~
\`\`\`
$MARKER
~~~
$MARKER
~~~~"
refused_body "indented as code" "Add this:

    $MARKER"
accepted_body "on its own line" "Test-only edits.

$MARKER"
accepted_body "on its own line in a CRLF body" "Test-only edits."$'\r\n\r\n'"$MARKER"$'\r\n'"More."
accepted_body "with blanks around it" "  $MARKER  "
accepted_body "after a fenced block has closed" "\`\`\`sh
pnpm test
\`\`\`
$MARKER"
accepted_body "after a line that quotes it" "The \`$MARKER\` line below is meant.

$MARKER"

make_fixture
git -C "$REPO" checkout -q -b topic
commit_line "commands/repo/foo.md" "changed" "feat: document the $MARKER marker"
run_gate base topic
assert_eq "a commit message that mentions the marker in a sentence declares nothing" "1" "$RC"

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
