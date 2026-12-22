#!/usr/bin/env bash
# Test suite for /repo:reset's stash recipe — step 1's Stash action and step
# 2's stash review, as published in commands/repo/reset.md (repo#1459).
#
# Usage: ./commands/repo/tests/test-reset-stash-untracked.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-update-tools-landing.sh: pure bash,
# no test framework, PASS/FAIL/SKIP/TOTAL counters via lib/assert.sh, git
# fixtures built through lib/git-fixture.sh, no network. `pnpm test` delegates
# to this file via hooks/repo/tests/run.sh.
#
# WHY THIS FILE EXISTS (repo#1459): step 1 counts untracked files as dirty —
# its inventory is `git diff`, `git diff --cached` AND `git ls-files --others
# --exclude-standard` — but its Stash action said `git stash push -m "..."`,
# which ignores untracked files. On a tree whose only change is an untracked
# draft, that prints "No local changes to save", exits 0 and creates no stash,
# leaving the draft in the tree while the run reports success. With tracked
# edits as well it saved those and left the draft behind — a partial stash.
# Step 2's review (`git stash show --stat <ref>`) hid the same files: a stash
# made with --include-untracked keeps them in a third parent the plain form
# does not display, so an untracked-only stash showed as empty — the one most
# likely to be dropped.
#
# reset.md is prose an agent reads, so the published blocks are lifted VERBATIM
# out of the Markdown and run here in disposable repos: the step-1 inventory,
# then the stash block, then the branch switch step 4 performs. A hand
# transcription would keep passing while the published recipe drifted back
# (repo#858).
#
# The contract under test:
#   1  an untracked-only tree: a stash is created, it holds the draft, and the
#      tree is clean afterwards
#   2  a tree with staged, unstaged, untracked and ignored work: every path the
#      inventory reports is captured, the ignored files stay in place, and
#      applying the stash gives the tree back exactly
#   3  the stash review shows staged, unstaged and untracked work separately
#   4  a stash push that exits non-zero stops the reset before the switch
#   5  a stash push that exits 0 but leaves work behind stops it just the same
#   6  the published text still says all of the above

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
RESET_MD="$REPO_ROOT/commands/repo/reset.md"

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

if [[ ! -f "$RESET_MD" ]]; then
    echo "FATAL: reset.md not found at $RESET_MD" >&2
    exit 1
fi
REAL_GIT="$(command -v git 2>/dev/null || true)"
if [[ -z "$REAL_GIT" ]]; then
    echo "FATAL: git is required to run these tests" >&2
    exit 1
fi

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# ---------------------------------------------------------------------------
# The recipe under test — lifted out of reset.md.
#
# lift_block <literal> prints the first ```bash block containing <literal>,
# fence lines removed, otherwise exactly as published. Each literal is a line
# only its own block carries, so prose edits and block reordering cannot
# redirect a lift; section 0 fails loudly if a lift ever comes back empty.
# ---------------------------------------------------------------------------
lift_block() {
    awk -v needle="$1" '
        /^[[:space:]]*```bash$/ { inblock = 1; buf = ""; found = 0; next }
        inblock && /^[[:space:]]*```$/ {
            if (found) { printf "%s", buf; exit }
            inblock = 0; next
        }
        inblock {
            buf = buf $0 "\n"
            if (index($0, needle)) found = 1
        }
    ' "$RESET_MD"
}

# Step 1's initial dirty check and the inventory the Stash action covers.
LIFT_INITIAL="$(lift_block 'git fetch --all --prune')"
LIFT_DIRTY="$(lift_block 'git ls-files --others --exclude-standard')"
# Step 1's Stash action: stash with the untracked files, then prove it.
LIFT_GATE="$(lift_block 'git stash push --include-untracked -m')"
# Step 2's per-stash preview.
LIFT_REVIEW="$(lift_block 'git rev-list --parents --no-walk')"

# ---------------------------------------------------------------------------
# Fixture
# ---------------------------------------------------------------------------

identify() {
    git -C "$1" config user.email "test@example.invalid"
    git -C "$1" config user.name "Reset Stash Test"
}

# build_repo <name> -> sets REPO and CASE_DIR.
#   main        two commits: tracked.txt + .gitignore (*.log), then older.txt
#   stash@{0}   a tracked-only stash made BEFORE the test, so the stash under
#               test has to land on top of it and push this one to stash@{1}
#   HEAD        feature/dirty at main's tip — the branch step 4 switches away
#   junk.log    on disk, ignored: never dirty, and must never be stashed
build_repo() {
    CASE_DIR="$SCRATCH/$1-case"
    REPO="$SCRATCH/$1"
    mkdir -p "$CASE_DIR"
    git_fixture_init "$REPO" -b main
    identify "$REPO"
    printf 'base\n' > "$REPO/tracked.txt"
    printf '*.log\n' > "$REPO/.gitignore"
    git -C "$REPO" add -A
    git -C "$REPO" commit -qm "base"
    printf 'older\n' > "$REPO/older.txt"
    git -C "$REPO" add -A
    git -C "$REPO" commit -qm "older"
    printf 'stashed earlier\n' >> "$REPO/tracked.txt"
    git -C "$REPO" stash push -q -m "older wip"
    git -C "$REPO" checkout -q -b feature/dirty
    printf 'ignored\n' > "$REPO/junk.log"
}

# compose <message> -> $CASE_DIR/inventory.sh (the published inventory,
# printing the dirty set) and $CASE_DIR/gate.sh (the published stash block
# with its message filled in, then the branch switch step 4 performs). An
# empty lift makes every gate run exit 99 instead of passing on the bare
# markers.
compose() {
    local gate="${LIFT_GATE//<descriptive message>/$1}"
    {
        printf '%s\n' "$LIFT_DIRTY"
        printf '%s\n' 'printf "%s\n" "$dirty"'
    } > "$CASE_DIR/inventory.sh"
    if [[ -z "$LIFT_GATE" ]]; then
        printf '%s\n' 'echo "FATAL: the stash block was not lifted from reset.md" >&2; exit 99' \
            > "$CASE_DIR/gate.sh"
        return 0
    fi
    {
        printf '%s\n' "$gate"
        printf '%s\n' 'echo "GATE_PASSED"'
        printf '%s\n' 'git checkout -q main && echo "SWITCHED_TO_MAIN"'
    } > "$CASE_DIR/gate.sh"
}

# run_gate [stub-bin-dir] -> fills RUN_RC and RUN_OUT. A stub dir is put first
# on PATH for the gate run only.
run_gate() {
    local stub="${1:-}"
    RUN_OUT="$(
        cd "$REPO" || exit 99
        if [ -n "$stub" ]; then PATH="$stub:$PATH"; fi
        bash "$CASE_DIR/gate.sh" 2>&1
    )"
    RUN_RC=$?
    return 0
}

# reached <marker> -> yes | no
reached() { case "$RUN_OUT" in *"$1"*) echo yes ;; *) echo no ;; esac; }

# inventory -> the dirty set exactly as step 1 computes it, sorted
inventory() {
    (cd "$REPO" && bash "$CASE_DIR/inventory.sh" 2>/dev/null) | sed '/^$/d' | LC_ALL=C sort
}

n_stashes() { git -C "$REPO" stash list | wc -l | tr -d ' '; }
on_branch() { git -C "$REPO" symbolic-ref --short HEAD; }
porcelain() { git -C "$REPO" status --porcelain --untracked-files=all | LC_ALL=C sort; }

# stash_paths [<ref>] -> every path the stash holds: working-tree changes
# (against ^1), index changes (against ^1) and the untracked files (^3).
# The stash is resolved to its commit first: a stash@{N} selector would make
# each diff warn that the reflog is younger than the stash.
stash_paths() {
    local ref="${1:-}" sha
    [ -n "$ref" ] || ref='stash@{0}'
    sha="$(git -C "$REPO" rev-parse --verify -q "$ref" 2>/dev/null)" || { echo absent; return 0; }
    {
        git -C "$REPO" diff --name-only "$sha^1" "$sha" 2>/dev/null
        git -C "$REPO" diff --name-only "$sha^1" "$sha^2" 2>/dev/null
        git -C "$REPO" ls-tree -r --name-only "$sha^3" 2>/dev/null
    } | sed '/^$/d' | LC_ALL=C sort -u
}

# snapshot -> the porcelain status plus "<path> <blob-sha>" for every dirty
# path that exists on disk: what applying the stash has to give back.
snapshot() {
    local p
    porcelain
    inventory | while IFS= read -r p; do
        [ -f "$REPO/$p" ] && printf '%s %s\n' "$p" "$(git -C "$REPO" hash-object -- "$REPO/$p")"
    done
}

# The marker stands in for the keep/apply/drop choice after a complete preview.
review() (
    local cmd="${LIFT_REVIEW//<ref>/$1}"
    cd "$REPO" || exit 99
    [ -n "$cmd" ] || exit 99
    eval "$cmd"
    echo REVIEW_COMPLETE
)

review_section() {
    printf '%s\n' "$REVIEW_OUT" | awk -v title="$1" '/:$/ { show = ($0 == title); next } show'
}

echo "/repo:reset stash recipe test suite"
echo "====================================="
echo ""

# ---------------------------------------------------------------------------
echo "-- the lifts: the published recipe is what this suite runs --"
# ---------------------------------------------------------------------------
if [[ -n "$LIFT_GATE" ]]; then
    ok "reset.md publishes a stash block with \`git stash push --include-untracked -m\`"
else
    no "reset.md publishes a stash block with \`git stash push --include-untracked -m\`" \
        "the lift came back empty — step 1's Stash action no longer stashes untracked files"
fi
PUSH_LINE="$(printf '%s\n' "$LIFT_GATE" | grep -F 'git stash push' | grep -v '^[[:space:]]*#' | head -1)"
assert_contains "the stash command carries --include-untracked" "$PUSH_LINE" \
    'git stash push --include-untracked -m'
assert_not_contains "the stash command is not the old plain form" "$PUSH_LINE" 'git stash push -m'
assert_not_contains "the stash command never adds ignored files (--all)" "$PUSH_LINE" '--all'
assert_contains "the stash block rechecks the tree with git status --porcelain" "$LIFT_GATE" \
    'git status --porcelain'
assert_contains "the stash block reads the status exit code, not only its text" "$LIFT_GATE" '|| rc=$?'
assert_contains "the stash block stops on a failed push" "$LIFT_GATE" 'ERROR: git stash push failed'
assert_contains "the stash block stops on a still-dirty tree" "$LIFT_GATE" 'ERROR: stash incomplete'
if [[ -n "$LIFT_DIRTY" ]]; then
    ok "reset.md publishes the step-1 inventory this suite compares against"
else
    no "reset.md publishes the step-1 inventory this suite compares against" "the lift came back empty"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- control: the previously published recipe, on this git --"
# ---------------------------------------------------------------------------
# Proof the fixtures reproduce the defect, so the cases below are not passing
# vacuously: if git ever changes here, these fail and say so.
build_repo control-untracked-only
printf 'draft\n' > "$REPO/draft.md"
assert_eq "fixture: an untracked file alone makes the tree dirty" "?? draft.md" "$(porcelain)"
OLD_RC=0
OLD_OUT="$(git -C "$REPO" stash push -m "wip" 2>&1)" || OLD_RC=$?
assert_eq "control: plain \`git stash push -m\` exits 0 on an untracked-only tree" "0" "$OLD_RC"
assert_contains "control: …while saying it saved nothing" "$OLD_OUT" "No local changes to save"
assert_eq "control: no stash exists afterwards" "1" "$(n_stashes)"
assert_eq "control: the draft is still in the working tree" "?? draft.md" "$(porcelain)"

build_repo control-partial
printf 'edited\n' >> "$REPO/tracked.txt"
printf 'draft\n' > "$REPO/draft.md"
git -C "$REPO" stash push -q -m "wip" >/dev/null 2>&1
assert_eq "control: with a tracked edit too, the plain push saves the tracked part only" \
    "?? draft.md" "$(porcelain)"

# And the review gap: a stash that holds nothing but untracked files displays
# as empty without the flag.
build_repo control-review
printf 'draft\n' > "$REPO/draft.md"
git -C "$REPO" stash push -q --include-untracked -m "untracked only" >/dev/null 2>&1
assert_eq "control: the --include-untracked stash took the draft" "" "$(porcelain)"
assert_eq "control: plain \`git stash show --stat <ref>\` prints nothing for it" "" \
    "$(git -C "$REPO" stash show --stat 'stash@{0}' 2>&1)"
assert_contains "control: the draft is in the stash's third parent" \
    "$(git -C "$REPO" ls-tree -r --name-only 'stash@{0}^3' 2>&1)" "draft.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- untracked-only tree: the stash takes the draft and the reset goes on --"
# ---------------------------------------------------------------------------
build_repo untracked-only
git -C "$REPO" config status.showUntrackedFiles no
printf 'draft\n' > "$REPO/draft.md"
compose "wip: draft"
assert_eq "the published initial check finds the draft even when status hides untracked files" \
    "?? draft.md" "$(cd "$REPO" && bash -c "$LIFT_INITIAL")"
assert_eq "fixture: dirty before the gate" "draft.md" "$(inventory)"
run_gate
assert_eq "the gate exits 0" "0" "$RUN_RC"
assert_contains "git reports the stash it saved" "$RUN_OUT" "Saved working directory"
assert_eq "the gate's own pass marker is printed" "yes" "$(reached GATE_PASSED)"
assert_eq "the branch switch is reached" "yes" "$(reached SWITCHED_TO_MAIN)"
assert_eq "the run lands on the default branch" "main" "$(on_branch)"
assert_eq "the working tree is clean" "" "$(porcelain)"
assert_eq "a stash was created on top of the older one" "2" "$(n_stashes)"
assert_contains "it carries the descriptive message" \
    "$(git -C "$REPO" stash list --format='%gs' 2>/dev/null | head -1)" "wip: draft"
assert_eq "the stash holds the draft" "draft.md" "$(stash_paths)"
assert_eq "the older stash moved down, untouched" "tracked.txt" "$(stash_paths 'stash@{1}')"
assert_eq "the ignored file stays on disk" "ignored" "$(cat "$REPO/junk.log")"
REVIEW_OUT="$(review 'stash@{0}')"
assert_contains "the stash review names the untracked file" "$REVIEW_OUT" "draft.md"
REVIEW_OUT="$(review 'stash@{1}')"
assert_contains "a tracked-only stash shows its edit" "$REVIEW_OUT" "tracked.txt"
assert_contains "a stash without a third parent completes review" "$REVIEW_OUT" "REVIEW_COMPLETE"

# ---------------------------------------------------------------------------
echo ""
echo "-- staged, unstaged, untracked and ignored work --"
# ---------------------------------------------------------------------------
build_repo mixed
printf 'edited\n' >> "$REPO/tracked.txt"            # unstaged modification
rm "$REPO/older.txt"                                # unstaged deletion
printf 'staged\n' > "$REPO/staged.txt"
git -C "$REPO" add staged.txt                       # staged new file …
printf 'edited after staging\n' >> "$REPO/staged.txt"   # … with an unstaged edit on top
printf 'draft\n' > "$REPO/draft.md"                 # untracked …
mkdir "$REPO/notes"
printf 'new note\n' > "$REPO/notes/new.txt"         # … including one in a new directory
printf 'noisy\n' > "$REPO/notes/debug.log"          # ignored, next to it
compose "wip: mixed"
DIRTY_BEFORE="$(inventory)"
SNAPSHOT_BEFORE="$(snapshot)"
assert_eq "fixture: the inventory reports every path, ignored files excluded" \
    "draft.md
notes/new.txt
older.txt
staged.txt
tracked.txt" "$DIRTY_BEFORE"
run_gate
assert_eq "the gate exits 0" "0" "$RUN_RC"
assert_eq "the branch switch is reached" "yes" "$(reached SWITCHED_TO_MAIN)"
assert_eq "the working tree is clean" "" "$(porcelain)"
assert_eq "the stash holds exactly the inventory's paths" "$DIRTY_BEFORE" "$(stash_paths)"
assert_contains "…the untracked file in the new directory included" "$(stash_paths)" "notes/new.txt"
assert_not_contains "…and never the ignored file next to it" "$(stash_paths)" "debug.log"
assert_eq "the ignored files stay on disk" "ignored noisy" "$(cat "$REPO/junk.log" "$REPO/notes/debug.log" | tr '\n' ' ' | sed 's/ $//')"
REVIEW_OUT="$(review 'stash@{0}')"
for p in draft.md notes/new.txt staged.txt tracked.txt older.txt; do
    assert_contains "the stash review names $p" "$REVIEW_OUT" "$p"
done
assert_not_contains "the stash review does not list the ignored file" "$REVIEW_OUT" "debug.log"
# Applying the stash gives the operator their tree back exactly: the same
# porcelain status (staged, unstaged, deleted and untracked) and the same
# content for every path that existed. --index restores the staged/unstaged
# split the stash keeps in its index commit (^2); without it git collapses a
# file that was both into one staged blob.
git -C "$REPO" stash pop --index -q >/dev/null 2>&1
POP_RC=$?
assert_eq "the stash applies cleanly onto the switched-to branch" "0" "$POP_RC"
assert_eq "applying the stash restores the exact working-tree state" "$SNAPSHOT_BEFORE" "$(snapshot)"

build_repo index-only-edit
printf 'only in index\n' >> "$REPO/tracked.txt"
git -C "$REPO" add tracked.txt
git -C "$REPO" show HEAD:tracked.txt > "$REPO/tracked.txt"
printf 'draft\n' > "$REPO/draft.md"
git -C "$REPO" stash push -qu -m "index and draft"
REVIEW_OUT="$(review 'stash@{0}')"
assert_contains "the staged edit is visible when the working copy matches HEAD" \
    "$(review_section 'Saved index:')" "tracked.txt"
assert_contains "the unstaged reversal is visible" \
    "$(review_section 'Working-tree changes since staging:')" "tracked.txt"
assert_contains "the same preview shows the untracked draft" "$(review_section 'Untracked files:')" "draft.md"

build_repo overlapping-path
git -C "$REPO" rm -q --cached tracked.txt
git -C "$REPO" stash push -qu -m "index deletion and untracked copy"
REVIEW_OUT="$(review 'stash@{0}')"
assert_contains "the overlapping path is shown as an index change" "$(review_section 'Saved index:')" "tracked.txt"
assert_contains "its untracked copy is also shown" "$(review_section 'Untracked files:')" "tracked.txt"
assert_contains "overlapping paths allow a complete review" "$REVIEW_OUT" "REVIEW_COMPLETE"

# Fail the final inspection after Git has printed the tracked changes.
REVIEW_RC=0
REVIEW_OUT="$(
    git() {
        if [ "$1" = ls-tree ]; then return 1; fi
        "$REAL_GIT" "$@"
    }
    review 'stash@{0}'
)" || REVIEW_RC=$?
assert_contains "some preview output is available before the read failure" "$REVIEW_OUT" "tracked.txt"
assert_matches "an unreadable untracked tree fails inspection" "$REVIEW_RC" '^[1-9][0-9]*$'
assert_not_contains "partial inspection stops before the stash decision" "$REVIEW_OUT" "REVIEW_COMPLETE"
assert_eq "the stash is retained on inspection failure" "2" "$(n_stashes)"

# The stash restores tracked paths even when an ignored file now occupies
# the same name, a parent directory, or a child of that path.
echo ""
echo "-- ignored work that a stash would overwrite --"
assert_collision_refused() {
    local label="$1" ignored_path="$2" reported_path="$3" before
    before="$(git -C "$REPO" stash list --format='%H %gs')"
    compose "wip: collision"
    run_gate
    assert_matches "$label: the stash gate refuses" "$RUN_RC" '^[1-9][0-9]*$'
    assert_contains "$label: the diagnostic names the collision" "$RUN_OUT" "$reported_path"
    if cmp -s "$CASE_DIR/original" "$REPO/$ignored_path"; then
        ok "$label: original ignored bytes survive"
    else
        no "$label: original ignored bytes survive" "$ignored_path was removed or overwritten"
    fi
    assert_eq "$label: the stash list stays unchanged" "$before" "$(git -C "$REPO" stash list --format='%H %gs')"
    assert_eq "$label: the branch switch is never reached" "no" "$(reached GATE_PASSED)"
    assert_eq "$label: HEAD stays on the working branch" "feature/dirty" "$(on_branch)"
}

# A pathspec metacharacter and a space exercise literal Git path handling.
collision='config [local]'
for deletion in staged unstaged; do
    build_repo "ignored-dir-$deletion"
    printf 'template\n' > "$REPO/$collision"
    git -C "$REPO" --literal-pathspecs add -- "$collision"
    git -C "$REPO" commit -qm "track the template"
    if [[ "$deletion" = staged ]]; then
        git -C "$REPO" --literal-pathspecs rm -q -- "$collision"
        printf '/config \\[local\\]/\n' >> "$REPO/.git/info/exclude"
        draft_name=draft
    else
        rm "$REPO/$collision"
        draft_name=draft.log
    fi
    mkdir "$REPO/$collision"
    printf 'private draft\0with binary bytes\n' > "$CASE_DIR/original"
    cp "$CASE_DIR/original" "$REPO/$collision/$draft_name"
    assert_collision_refused "$deletion file replaced by directory" "$collision/$draft_name" "$collision/$draft_name"
done

build_repo ignored-parent
mkdir "$REPO/config.log"
printf 'template\n' > "$REPO/config.log/tracked"
git -C "$REPO" add -f -- config.log/tracked
git -C "$REPO" commit -qm "track the child"
git -C "$REPO" rm -qr -- config.log
printf 'private replacement for the directory\n' > "$CASE_DIR/original"
cp "$CASE_DIR/original" "$REPO/config.log"
assert_collision_refused "ignored file replacing directory" config.log config.log

build_repo ignored-same-path
git -C "$REPO" rm --cached -q -- tracked.txt
printf '/tracked.txt\n' >> "$REPO/.git/info/exclude"
printf 'private replacement for the template\n' > "$CASE_DIR/original"
cp "$CASE_DIR/original" "$REPO/tracked.txt"
GIT_LITERAL_PATHSPECS=1 assert_collision_refused "ignored copy after staged deletion" tracked.txt tracked.txt

# The unsafe file can also exist only in the index, or the ignored directory
# can be an embedded repository whose contents Git does not enumerate.
build_repo index-file
printf 'staged file\n' > "$REPO/new.txt"
git -C "$REPO" add -- new.txt
rm "$REPO/new.txt"
mkdir "$REPO/new.txt"
printf 'private draft\n' > "$CASE_DIR/original"
cp "$CASE_DIR/original" "$REPO/new.txt/draft.log"
assert_collision_refused "index-only file replaced by directory" new.txt/draft.log new.txt/draft.log

build_repo assume-unchanged
git -C "$REPO" update-index --assume-unchanged tracked.txt
rm "$REPO/tracked.txt"
mkdir "$REPO/tracked.txt"
printf 'hidden by the index flag\n' > "$CASE_DIR/original"
cp "$CASE_DIR/original" "$REPO/tracked.txt/draft.log"
printf 'another change to stash\n' >> "$REPO/older.txt"
assert_collision_refused "assume-unchanged file replaced by directory" tracked.txt/draft.log tracked.txt/draft.log

# Git can omit an in-place edit to an assumed-unchanged file from the stash
# and still restore that file from HEAD when it saves an untracked draft.
build_repo assume-unchanged-edit
git -C "$REPO" update-index --assume-unchanged tracked.txt
printf 'local edit hidden by the index flag\n' > "$CASE_DIR/original"
cp "$CASE_DIR/original" "$REPO/tracked.txt"
printf 'untracked draft\n' > "$CASE_DIR/draft"
cp "$CASE_DIR/draft" "$REPO/draft.md"
assert_eq "assumed-unchanged edit is hidden from status" "?? draft.md" "$(porcelain)"
STASHES_BEFORE="$(git -C "$REPO" stash list --format='%H %gs')"
FLAG_BEFORE="$(git -C "$REPO" ls-files -v -- tracked.txt)"
assert_eq "fixture has the assume-unchanged flag" "h tracked.txt" "$FLAG_BEFORE"
compose "wip: hidden edit and draft"
run_gate
assert_matches "assumed-unchanged edit stops the stash" "$RUN_RC" '^[1-9][0-9]*$'
assert_contains "the refusal identifies the assumed-unchanged path" "$RUN_OUT" "tracked.txt"
assert_contains "the refusal explains the index flag" "$RUN_OUT" "assumed-unchanged"
if cmp -s "$CASE_DIR/original" "$REPO/tracked.txt"; then
    ok "hidden tracked bytes survive"
else
    no "hidden tracked bytes survive" "tracked.txt was removed or overwritten"
fi
assert_eq "the index flag is preserved" "$FLAG_BEFORE" "$(git -C "$REPO" ls-files -v -- tracked.txt)"
if cmp -s "$CASE_DIR/draft" "$REPO/draft.md"; then
    ok "the untracked draft survives"
else
    no "the untracked draft survives" "draft.md was removed or overwritten"
fi
assert_eq "the stash list stays unchanged" "$STASHES_BEFORE" "$(git -C "$REPO" stash list --format='%H %gs')"
assert_eq "the branch switch is never reached" "no" "$(reached GATE_PASSED)"
assert_eq "HEAD stays on the working branch" "feature/dirty" "$(on_branch)"

build_repo ignored-embedded-repo
rm "$REPO/tracked.txt"
git_fixture_init "$REPO/tracked.txt"
printf '/tracked.txt/\n' >> "$REPO/.git/info/exclude"
printf 'embedded draft\n' > "$CASE_DIR/original"
cp "$CASE_DIR/original" "$REPO/tracked.txt/draft"
assert_collision_refused "ignored embedded repository" tracked.txt/draft tracked.txt

# On a case-insensitive volume the ignored name can have a different spelling
# from the tracked path the stash restores.
build_repo ignored-case
if [[ -f "$REPO/TRACKED.TXT" ]]; then
    git -C "$REPO" rm -q -- tracked.txt
    printf '/TRACKED.TXT\n' >> "$REPO/.git/info/exclude"
    printf 'case variant\n' > "$CASE_DIR/original"
    cp "$CASE_DIR/original" "$REPO/TRACKED.TXT"
    assert_collision_refused "case-variant ignored copy" TRACKED.TXT TRACKED.TXT
else
    skip "case-variant ignored copy" "the fixture volume is case-sensitive"
fi

build_repo safe-replacement
git -C "$REPO" rm --cached -q -- tracked.txt
printf 'untracked replacement\n' > "$REPO/tracked.txt"
compose "wip: save replacement"
run_gate
assert_eq "a non-ignored replacement can still be stashed" "0" "$RUN_RC"
assert_eq "the safe replacement is saved in the untracked tree" "untracked replacement" \
    "$(git -C "$REPO" show 'stash@{0}^3:tracked.txt')"
assert_eq "the safe replacement reaches the branch switch" "yes" "$(reached SWITCHED_TO_MAIN)"

# ---------------------------------------------------------------------------
echo ""
echo "-- a failed stash push stops the reset before the branch switch --"
# ---------------------------------------------------------------------------
build_repo push-fails
printf 'draft\n' > "$REPO/draft.md"
compose "wip: draft"
# Another git process holds the index: the stash cannot save and exits non-zero.
: > "$REPO/.git/index.lock"
run_gate
rm -f "$REPO/.git/index.lock"
assert_matches "the gate exits non-zero" "$RUN_RC" '^[1-9][0-9]*$'
assert_eq "the gate's pass marker is never printed" "no" "$(reached GATE_PASSED)"
assert_eq "the branch switch is never reached" "no" "$(reached SWITCHED_TO_MAIN)"
assert_contains "the failure is reported, not swallowed" "$RUN_OUT" "ERROR: git stash push failed"
assert_eq "HEAD stays on the working branch" "feature/dirty" "$(on_branch)"
assert_eq "nothing was stashed" "1" "$(n_stashes)"
assert_eq "the tree is exactly as it was" "?? draft.md" "$(porcelain)"

# write_flag_dropping_git_stub <bin-dir>: a `git` that drops --include-untracked
# from `stash push` and passes everything else to the real git — the shape of
# the old recipe and of any git that saves only part of the set.
write_flag_dropping_git_stub() {
    mkdir -p "$1"
    {
        printf '%s\n' '#!/usr/bin/env bash'
        printf 'REAL_GIT=%q\n' "$REAL_GIT"
        cat <<'STUB'
if [ "$1" = stash ] && [ "$2" = push ]; then
    shift 2
    kept=()
    for a in "$@"; do [ "$a" = --include-untracked ] || kept+=("$a"); done
    exec "$REAL_GIT" stash push ${kept[@]+"${kept[@]}"}
fi
exec "$REAL_GIT" "$@"
STUB
    } > "$1/git"
    chmod +x "$1/git"
}

# ---------------------------------------------------------------------------
echo ""
echo "-- a push that exits 0 but leaves work behind stops it just the same --"
# ---------------------------------------------------------------------------
# Same untracked-only tree, but through the stub: exit 0, "No local changes to
# save", no new stash — what the previously published recipe produced.
build_repo saves-nothing
printf 'draft\n' > "$REPO/draft.md"
compose "wip: draft"
write_flag_dropping_git_stub "$CASE_DIR/bin"
run_gate "$CASE_DIR/bin"
assert_contains "fixture: the stubbed push really saved nothing" "$RUN_OUT" "No local changes to save"
assert_matches "the gate exits non-zero although git stash push exited 0" "$RUN_RC" '^[1-9][0-9]*$'
assert_eq "the gate's pass marker is never printed" "no" "$(reached GATE_PASSED)"
assert_eq "the branch switch is never reached" "no" "$(reached SWITCHED_TO_MAIN)"
assert_contains "the still-dirty tree is reported as an incomplete stash" "$RUN_OUT" "ERROR: stash incomplete"
assert_contains "…naming the path that was left behind" "$RUN_OUT" "?? draft.md"
assert_eq "HEAD stays on the working branch" "feature/dirty" "$(on_branch)"
assert_eq "nothing was stashed" "1" "$(n_stashes)"
assert_eq "the draft is still in the working tree" "?? draft.md" "$(porcelain)"

# The partial shape: a tracked edit saved, the untracked draft left behind.
build_repo saves-part
printf 'edited\n' >> "$REPO/tracked.txt"
printf 'draft\n' > "$REPO/draft.md"
compose "wip: draft"
write_flag_dropping_git_stub "$CASE_DIR/bin"
run_gate "$CASE_DIR/bin"
assert_contains "fixture: the tracked edit was saved" "$RUN_OUT" "Saved working directory"
assert_eq "the branch switch is never reached" "no" "$(reached SWITCHED_TO_MAIN)"
assert_contains "the incomplete stash is reported" "$RUN_OUT" "ERROR: stash incomplete"
assert_contains "…naming the draft left behind" "$RUN_OUT" "?? draft.md"
assert_eq "the partial stash exists for the operator to decide about" "2" "$(n_stashes)"
assert_eq "the draft is still in the working tree" "?? draft.md" "$(porcelain)"

# Real git produces the same shape by itself: an untracked nested repository
# is not stashed. Probed on a twin first, so a git that handles it differently
# skips the case instead of failing it.
nested_fixture() {
    build_repo "$1"
    git -C "$REPO" config status.showUntrackedFiles no
    printf 'tracked edit\n' >> "$REPO/tracked.txt"
    git_fixture_init "$REPO/nested"
    printf 'tool\n' > "$REPO/nested/README.md"
}
nested_fixture nested-probe
git -C "$REPO" stash push -q --include-untracked -m probe >/dev/null 2>&1
if [ -n "$(porcelain)" ]; then
    ok "control: git leaves an untracked nested repository out of a --include-untracked stash"
    nested_fixture nested
    compose "wip: nested"
    run_gate
    assert_matches "the gate exits non-zero" "$RUN_RC" '^[1-9][0-9]*$'
    assert_eq "the branch switch is never reached" "no" "$(reached SWITCHED_TO_MAIN)"
    assert_contains "the block reports the incomplete stash" "$RUN_OUT" "ERROR: stash incomplete"
    assert_contains "the check reports the nested repository despite the local status setting" "$RUN_OUT" "?? nested/"
    assert_eq "HEAD stays on the working branch" "feature/dirty" "$(on_branch)"
    assert_eq "the nested repository is still in the working tree" "?? nested/" "$(porcelain)"
else
    skip "control: an untracked nested repository stops the reset" \
        "$(git --version) stashes an untracked nested repository; nothing is left behind to catch"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- doc drift: reset.md still says what this suite implements --"
# ---------------------------------------------------------------------------
RESET="$(flatten "$RESET_MD")"

STASH_LN="$(grep -n -F -m1 -- 'git stash push --include-untracked -m' "$RESET_MD" | cut -d: -f1)"
STEP1_LN="$(grep -n -E -m1 '^### 1\. Working tree safety check' "$RESET_MD" | cut -d: -f1)"
STEP2_LN="$(grep -n -E -m1 '^### 2\. Stash review' "$RESET_MD" | cut -d: -f1)"
if [[ -n "$STASH_LN" && -n "$STEP1_LN" && -n "$STEP2_LN" ]]; then
    assert_eq "the stash recipe lives in step 1 (the working-tree safety check)" "yes" \
        "$([[ "$STASH_LN" -gt "$STEP1_LN" && "$STASH_LN" -lt "$STEP2_LN" ]] && echo yes || echo no)"
else
    no "the stash recipe lives in step 1 (the working-tree safety check)" \
        "stash=$STASH_LN step1=$STEP1_LN step2=$STEP2_LN"
fi
assert_contains "reset.md's Stash option points at a recipe covering the whole dirty set" \
    "$RESET" 'the whole dirty set'
assert_contains "reset.md says the stash must hold staged, unstaged and untracked work" \
    "$RESET" 'staged, unstaged **and** untracked'
assert_contains "reset.md explains that the old recipe exits 0 without creating a stash" \
    "$RESET" 'exits 0 and creates no stash'
assert_contains "reset.md says the exit code alone cannot prove the tree was saved" \
    "$RESET" "exit code alone cannot tell a saved tree from an untouched one"
assert_contains "reset.md keeps ignored files out of the stash" \
    "$RESET" 'ignored files are not in the dirty inventory and stay where they are'
assert_contains "reset.md forbids -a / --all for this stash" "$RESET" 'Never -a / --all'
assert_contains "reset.md says an ERROR from the block stops the reset" \
    "$RESET" '**stops the reset here**'
assert_contains "reset.md names what is skipped after a failed or incomplete stash" \
    "$RESET" 'no stash review, no branch or worktree pruning, no branch switch'
assert_contains "reset.md hands the choice back to the operator instead of discarding" \
    "$RESET" 'Never work around it with `git stash -a`, `git clean`, `git checkout --` or `git reset --hard`'
assert_not_contains "reset.md no longer offers the plain stash recipe" \
    "$RESET" '`git stash push -m "..."`'
assert_contains "failed inspection keeps the stash and stops before a drop decision" \
    "$RESET" 'keep the stash, report the error, and stop the reset before offering Drop'
assert_contains "reset.md still keeps every stash by default" \
    "$RESET" '**keep every stash by default**'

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
