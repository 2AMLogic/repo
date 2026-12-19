#!/usr/bin/env bash
# test-check-main-clean-linked-worktree.sh - check-main-clean.sh and REGISTERED
# linked worktrees inside the primary checkout (repo#1141).
#
# A sibling of test-check-main-clean.sh (frozen by the file-size ratchet) and
# of test-check-main-clean-build-trees.sh, sharing their harness. The failure
# it pins: a registered linked worktree created in the primary checkout but
# outside the gitignored `.loom/worktrees/` (`.loom-wt-929/`) is an untracked
# directory in main's status, so the check reported a peer sweep's live
# worktree as builder contamination and `--quarantine` could never clear it.
#
# Verified behavior:
#   - with only registered linked worktrees inside the primary checkout and
#     nothing else dirty, the plain check exits 0 and prints each as
#     `informational: registered worktree <path> (branch <b>)` — also when
#     invoked from inside an issue worktree, and through a symlinked main root
#   - with such a worktree plus a real stray file, it exits 3 and the offending
#     list names only the stray (plain and --baseline modes); --snapshot
#     records main's own dirt only
#   - mixed case with --quarantine: the stray is rescued to a stash holding no
#     worktree path, the script returns 4, and the linked worktree stays
#     registered with its branch, tracked edit and untracked files intact —
#     for the builder recipe (--allow-no-baseline) and the sweep form
#     (--baseline), with the worktree appearing AFTER the snapshot
#   - --quarantine with only the worktree present is a no-op (exit 0, no stash)
#   - detection is by Git's registration, never by name: an unregistered
#     `.loom-wt-*` directory is still reported, even beside a registered
#     sibling whose name is its prefix, and so is a stale (prunable)
#     registration whose `.git` file is gone
#   - a detached and a locked worktree are live registrations too; a worktree
#     outside the primary checkout is not reported at all
#   - a registered worktree under `.loom/worktrees/` in a repo whose
#     .gitignore omits it stays covered by the Loom-owned filter alone: it is
#     not re-reported as informational
#   - a worktree directory name containing a space is matched and reported whole
#   - the documented boundary: an untracked PARENT directory that git collapses
#     (`?? lanes/` for `lanes/wt-1/`) is not the worktree's own path, so it
#     stays reported
#
# Usage:
#   ./.loom/scripts/tests/test-check-main-clean-linked-worktree.sh

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPERS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SCRIPT="$HELPERS_DIR/check-main-clean.sh"
# --quarantine asks `loom-daemon stashes build-trees` which cargo build trees to
# exclude, so the quarantine cases need THIS checkout's build. FATAL, not a
# skip, without one (same contract as test-check-main-clean-build-trees.sh).
# shellcheck source=lib/require-daemon-bin.sh
source "$SCRIPT_DIR/lib/require-daemon-bin.sh"
loom_test_require_daemon_bin --self-only "$HELPERS_DIR" "stashes"

source "$SCRIPT_DIR/lib/assert.sh"

# A throwaway git repo with one commit and a tracked source file. Its
# .gitignore omits `.loom-wt-*` on purpose: that is the condition the incident
# was observed under, and a gitignore entry would hide the unregistered case.
make_repo_with_source() {
    local dir
    dir=$(mktemp -d)
    git -C "$dir" init -q
    git -C "$dir" config user.email t@t.t
    git -C "$dir" config user.name test
    printf '.loom/worktrees/\n.loom/sweep-checkpoint/\n' > "$dir/.gitignore"
    printf 'original tracked content\n' > "$dir/tracked_source.py"
    git -C "$dir" add .gitignore tracked_source.py
    git -C "$dir" commit -q -m init
    echo "$dir"
}

# stash_files <repo> -> every path in stash@{0}'s worktree, index and untracked trees.
stash_files() {
    local r
    for r in 'stash@{0}' 'stash@{0}^2' 'stash@{0}^3'; do
        git -C "$1" ls-tree -r --name-only "$r" 2>/dev/null || true
    done
}

# add_linked_worktree <repo> <worktree-dir> <branch>|--detach
# Registers a linked worktree and gives it what a live peer's worktree has: a
# tracked edit and an untracked file.
add_linked_worktree() {
    local wt="$2"
    if [[ "$3" == "--detach" ]]; then
        git -C "$1" worktree add -q --detach "$wt"
    else
        git -C "$1" worktree add -q "$wt" -b "$3"
    fi
    printf 'peer tracked edit\n' >> "$wt/tracked_source.py"
    printf 'peer untracked\n' > "$wt/peer_notes.txt"
}

# worktree_intact <repo> <worktree-dir> <branch>|--detach -> 0 when the linked
# worktree is still registered, on its branch, with both of its files intact.
worktree_intact() {
    local wt="$2" head
    [[ -f "$wt/.git" && -f "$wt/peer_notes.txt" ]] || return 1
    [[ "$(cat "$wt/peer_notes.txt")" == "peer untracked" ]] || return 1
    [[ "$(cat "$wt/tracked_source.py")" == *"peer tracked edit"* ]] || return 1
    head=$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null) || return 1
    if [[ "$3" == "--detach" ]]; then [[ "$head" == "HEAD" ]]; else [[ "$head" == "$3" ]]; fi
}

# informational_lines <output> -> only the `informational: registered worktree` lines.
informational_lines() {
    grep 'informational: registered worktree' <<<"$1" || true
}

# -------- Test 1141a: only registered linked worktrees -> exit 0, informational --------
echo "Test 1141a: only registered linked worktrees in main -> exit 0, reported as informational"
REPO=$(make_repo_with_source)
REPO_PHYS=$(cd "$REPO" && pwd -P)
add_linked_worktree "$REPO" "$REPO/.loom-wt-929" feature/issue-929
add_linked_worktree "$REPO" "$REPO/.loom-wt-det" --detach
add_linked_worktree "$REPO" "$REPO/.loom-wt-locked" feature/locked
git -C "$REPO" worktree lock .loom-wt-locked
# A worktree OUTSIDE the primary checkout never reaches main's status.
OUTSIDE="$REPO_PHYS/../outside-wt"
add_linked_worktree "$REPO" "$OUTSIDE" feature/outside

# Sanity: git really does list them as untracked dirt in main — the condition
# the incident was observed under.
RAW_STATUS=$(git -C "$REPO" status --porcelain)
if grep -q '^?? \.loom-wt-929/$' <<<"$RAW_STATUS" && grep -q '^?? \.loom-wt-det/$' <<<"$RAW_STATUS" \
    && grep -q '^?? \.loom-wt-locked/$' <<<"$RAW_STATUS" && ! grep -q 'outside-wt' <<<"$RAW_STATUS"; then
    pass "fixture: main's status lists the three in-root worktrees as untracked, not the outside one"
else
    fail "fixture: expected the in-root worktrees as untracked dirt in main; status='$RAW_STATUS'"
fi

out=$( cd "$REPO" && "$SCRIPT" 2>&1 ); RC=$?
if [[ "$RC" -eq 0 ]]; then
    pass "exit 0 when only registered linked worktrees are present"
else
    fail "expected 0, got $RC; out=$out"
fi
INFO=$(informational_lines "$out")
if [[ "$(printf '%s\n' "$INFO" | grep -c 'informational: registered worktree')" -eq 3 ]] \
    && grep -qF "informational: registered worktree $REPO_PHYS/.loom-wt-929 (branch feature/issue-929)" <<<"$INFO" \
    && grep -qF "informational: registered worktree $REPO_PHYS/.loom-wt-det (detached)" <<<"$INFO" \
    && grep -qF "informational: registered worktree $REPO_PHYS/.loom-wt-locked (branch feature/locked)" <<<"$INFO"; then
    pass "each in-root worktree is printed once as informational, with its branch (detached for a detached one)"
else
    fail "informational lines wrong or missing; got: $(printf '%s' "$INFO"); out=$out"
fi
if ! grep -q 'outside-wt' <<<"$INFO" && ! grep -q 'Offending changes' <<<"$out" \
    && grep -q 'main worktree is clean' <<<"$out"; then
    pass "the outside worktree is not reported; nothing is called offending"
else
    fail "unexpected report; info='$INFO' out=$out"
fi

# The reported invocation: run from INSIDE an issue worktree.
git -C "$REPO" worktree add -q .loom/worktrees/issue-1109 -b feature/issue-1109
out=$( cd "$REPO/.loom/worktrees/issue-1109" && "$SCRIPT" 2>&1 ); RC=$?
if [[ "$RC" -eq 0 ]] && grep -qF "registered worktree $REPO_PHYS/.loom-wt-929 (branch feature/issue-929)" <<<"$out"; then
    pass "exit 0 with the informational line when invoked from inside an issue worktree"
else
    fail "from the issue worktree: expected 0 + informational line, got rc=$RC; out=$out"
fi

# A main root reached through a symlink (macOS /var -> /private/var): git
# spells worktree paths physically, so the check must compare realpaths.
LNK="$REPO_PHYS/../link-repo"
ln -s "$REPO_PHYS" "$LNK"
out=$( cd "$LNK" && "$SCRIPT" 2>&1 ); RC=$?
if [[ "$RC" -eq 0 ]] && grep -qF "registered worktree $REPO_PHYS/.loom-wt-929 (branch feature/issue-929)" <<<"$out"; then
    pass "a main root reached through a symlink still recognizes the worktree"
else
    fail "through a symlinked main root: expected 0 + informational line, got rc=$RC; out=$out"
fi
if worktree_intact "$REPO" "$REPO/.loom-wt-929" feature/issue-929 \
    && worktree_intact "$REPO" "$REPO/.loom-wt-det" --detach \
    && worktree_intact "$REPO" "$REPO/.loom-wt-locked" feature/locked; then
    pass "plain detection never touched any linked worktree"
else
    fail "a linked worktree was modified by a plain check"
fi
git -C "$REPO" worktree remove --force "$OUTSIDE" 2>/dev/null || rm -rf "${OUTSIDE:?}"
rm -f "${LNK:?}"
rm -rf "${REPO:?}"

# -------- Test 1141b: registered worktree + a real stray -> exit 3, only the stray --------
echo "Test 1141b: registered worktree + a real stray -> exit 3 naming only the stray"
REPO=$(make_repo_with_source)
REPO_PHYS=$(cd "$REPO" && pwd -P)
SNAP="$REPO/.loom/sweep-checkpoint/main-clean-baseline-1141b.txt"
( cd "$REPO" && "$SCRIPT" --snapshot "$SNAP" >/dev/null 2>&1 ); RC=$?
if [[ "$RC" -ne 0 ]]; then fail "Test 1141b setup: --snapshot expected 0, got $RC"; fi
add_linked_worktree "$REPO" "$REPO/.loom-wt-929" feature/issue-929
printf 'def leaked(): pass\n' > "$REPO/leaked_module.py"

out=$( cd "$REPO" && "$SCRIPT" 2>&1 ); RC=$?
offending=$(sed -n '/Offending changes:/,$p' <<<"$out")
if [[ "$RC" -eq 3 ]] \
    && grep -q 'leaked_module.py' <<<"$offending" \
    && ! grep -q '\.loom-wt-929' <<<"$offending" \
    && grep -qF "registered worktree $REPO_PHYS/.loom-wt-929 (branch feature/issue-929)" <<<"$out"; then
    pass "plain: exit 3, the offending list names only the stray, the worktree is informational"
else
    fail "plain: expected 3 naming only leaked_module.py; got rc=$RC; offending='$offending'; out=$out"
fi

# The sweep form: both the worktree and the stray appeared after the snapshot.
out=$( cd "$REPO" && "$SCRIPT" --baseline "$SNAP" 2>&1 ); RC=$?
offending=$(sed -n '/Offending changes:/,$p' <<<"$out")
if [[ "$RC" -eq 3 ]] \
    && grep -q 'leaked_module.py' <<<"$offending" \
    && ! grep -q '\.loom-wt-929' <<<"$offending"; then
    pass "--baseline: exit 3 naming only the stray"
else
    fail "--baseline: expected 3 naming only leaked_module.py; got rc=$RC; offending='$offending'"
fi

# A snapshot describes main's own dirt: it must not carry the worktree line.
SNAP2="$REPO/.loom/sweep-checkpoint/main-clean-baseline-1141b-2.txt"
( cd "$REPO" && "$SCRIPT" --snapshot "$SNAP2" >/dev/null 2>&1 ); RC=$?
if [[ "$RC" -eq 0 ]] && grep -q 'leaked_module.py' "$SNAP2" && ! grep -q '\.loom-wt-929' "$SNAP2"; then
    pass "--snapshot records the stray but not the registered worktree"
else
    fail "--snapshot: expected rc=0 with only main's own dirt; rc=$RC; snap='$(cat "$SNAP2" 2>/dev/null)'"
fi
if worktree_intact "$REPO" "$REPO/.loom-wt-929" feature/issue-929; then
    pass "detection left the linked worktree intact"
else
    fail "detection modified the linked worktree"
fi
rm -rf "${REPO:?}"

# -------- Test 1141c: --quarantine rescues the stray and leaves the worktree alone --------
echo "Test 1141c: --quarantine with a worktree present is a no-op (exit 0, no stash)"
REPO=$(make_repo_with_source)
add_linked_worktree "$REPO" "$REPO/.loom-wt-929" feature/issue-929
out=$( cd "$REPO" && LOOM_QUARANTINE_COMMENT=0 "$SCRIPT" --quarantine --allow-no-baseline --label "issue=1141" 2>&1 ); RC=$?
if [[ "$RC" -eq 0 && -z "$(git -C "$REPO" stash list)" ]] \
    && worktree_intact "$REPO" "$REPO/.loom-wt-929" feature/issue-929 \
    && ! grep -q '"event":"main-clean.quarantine"' <<<"$out"; then
    pass "only the worktree present: exit 0, no stash, no quarantine event, worktree intact"
else
    fail "expected 0 with no stash; got rc=$RC stashes='$(git -C "$REPO" stash list)'; out=$out"
fi
rm -rf "${REPO:?}"

echo "Test 1141d: --quarantine rescues the stray, returns 4, leaves the worktree intact (builder recipe)"
REPO=$(make_repo_with_source)
add_linked_worktree "$REPO" "$REPO/.loom-wt-929" feature/issue-929
PEER_EDIT=$(cat "$REPO/.loom-wt-929/tracked_source.py")
printf 'def leaked(): pass\n' > "$REPO/leaked_module.py"
out=$( cd "$REPO" && LOOM_QUARANTINE_COMMENT=0 "$SCRIPT" --quarantine --allow-no-baseline --label "issue=1141" 2>&1 ); RC=$?
if [[ "$RC" -eq 4 ]]; then
    pass "mixed case exits 4 (stray quarantined)"
else
    fail "expected exit 4, got $RC; out=$out"
fi
STASH_FILES=$(stash_files "$REPO")
if [[ ! -e "$REPO/leaked_module.py" ]] && grep -q '^leaked_module.py$' <<<"$STASH_FILES"; then
    pass "the stray was rescued into the stash"
else
    fail "stray not rescued; exists=$([[ -e "$REPO/leaked_module.py" ]] && echo y || echo n); stash holds: $STASH_FILES"
fi
if ! grep -q '\.loom-wt-929' <<<"$STASH_FILES"; then
    pass "no worktree path in the stash"
else
    fail "linked worktree content leaked into refs/stash: $STASH_FILES"
fi
if worktree_intact "$REPO" "$REPO/.loom-wt-929" feature/issue-929 \
    && git -C "$REPO" worktree list | grep -q '\.loom-wt-929' \
    && [[ -n "$(git -C "$REPO" branch --list feature/issue-929)" ]] \
    && [[ "$(cat "$REPO/.loom-wt-929/tracked_source.py")" == "$PEER_EDIT" ]]; then
    pass "the linked worktree is still registered, on its branch, with its tracked edit and untracked file"
else
    fail "the linked worktree did not survive the quarantine"
fi
json_line=$(grep '"event":"main-clean.quarantine"' <<<"$out" | head -1)
if [[ "$(grep -c '"event":"main-clean.quarantine"' <<<"$out")" -eq 1 ]] \
    && [[ "$json_line" == *'"result":"quarantined"'* ]] && [[ "$json_line" == *'"count":1'* ]] \
    && ! grep -q '\.loom-wt-929' <<<"$json_line"; then
    pass "exactly one quarantine event, naming one path and no worktree"
else
    fail "quarantine event wrong: $json_line"
fi
if grep -qF "registered worktree $REPO/.loom-wt-929 (branch feature/issue-929)" <<<"$out" \
    && ! grep -q '\.loom-wt-929' <<<"$(sed -n '/Stashed path(s):/,/Restore them/p' <<<"$out")"; then
    pass "the report names the worktree as informational, never as a stashed path"
else
    fail "report misnames the worktree; out=$out"
fi
out=$( cd "$REPO" && "$SCRIPT" 2>&1 ); RC=$?
if [[ "$RC" -eq 0 ]]; then
    pass "after the quarantine the check is clean (exit 0)"
else
    fail "expected 0 after the quarantine, got $RC; out=$out"
fi
rm -rf "${REPO:?}"

echo "Test 1141e: the sweep form (--baseline) with the worktree appearing after the snapshot"
REPO=$(make_repo_with_source)
SNAP="$REPO/.loom/sweep-checkpoint/main-clean-baseline-1141e.txt"
( cd "$REPO" && "$SCRIPT" --snapshot "$SNAP" >/dev/null 2>&1 ); RC=$?
if [[ "$RC" -ne 0 ]]; then fail "Test 1141e setup: --snapshot expected 0, got $RC"; fi
add_linked_worktree "$REPO" "$REPO/.loom-wt-929" feature/issue-929
PEER_EDIT=$(cat "$REPO/.loom-wt-929/tracked_source.py")
printf 'def leaked(): pass\n' > "$REPO/leaked_module.py"
out=$( cd "$REPO" && LOOM_QUARANTINE_COMMENT=0 "$SCRIPT" --baseline "$SNAP" --quarantine --label "run=R wave=1" 2>&1 ); RC=$?
STASH_FILES=$(stash_files "$REPO")
if [[ "$RC" -eq 4 && ! -e "$REPO/leaked_module.py" ]] && grep -q '^leaked_module.py$' <<<"$STASH_FILES" \
    && ! grep -q '\.loom-wt-929' <<<"$STASH_FILES"; then
    pass "--baseline: exit 4, the stray rescued, no worktree path in the stash"
else
    fail "--baseline: expected 4 with only the stray stashed; rc=$RC stash holds: $STASH_FILES; out=$out"
fi
if worktree_intact "$REPO" "$REPO/.loom-wt-929" feature/issue-929 \
    && [[ "$(cat "$REPO/.loom-wt-929/tracked_source.py")" == "$PEER_EDIT" ]] \
    && ! grep -q '"result":"failed"' <<<"$out"; then
    pass "--baseline: the worktree survived, and no residual-dirt failure was reported"
else
    fail "--baseline: worktree damaged or residual-dirt failure; out=$out"
fi
out=$( cd "$REPO" && "$SCRIPT" --baseline "$SNAP" 2>&1 ); RC=$?
if [[ "$RC" -eq 0 ]]; then
    pass "--baseline: the post-quarantine check is clean (exit 0)"
else
    fail "--baseline: expected 0 after the quarantine, got $RC; out=$out"
fi
rm -rf "${REPO:?}"

# -------- Test 1141f: detection is by registration, not by name --------
echo "Test 1141f: an unregistered .loom-wt-* directory is still dirt, even beside a registered sibling"
REPO=$(make_repo_with_source)
REPO_PHYS=$(cd "$REPO" && pwd -P)
# Registered, and a strict PREFIX of the unregistered directory below it.
add_linked_worktree "$REPO" "$REPO/.loom-wt-55" feature/issue-55
# Not registered: the name merely looks like a worktree path.
mkdir -p "$REPO/.loom-wt-555"
printf 'not a worktree\n' > "$REPO/.loom-wt-555/notes.txt"
out=$( cd "$REPO" && "$SCRIPT" 2>&1 ); RC=$?
offending=$(sed -n '/Offending changes:/,$p' <<<"$out")
INFO=$(informational_lines "$out")
if [[ "$RC" -eq 3 ]] \
    && grep -q '^ *?? \.loom-wt-555/$' <<<"$offending" \
    && ! grep -q '^ *?? \.loom-wt-55/$' <<<"$offending"; then
    pass "exit 3 naming the unregistered .loom-wt-555/ and not the registered .loom-wt-55/"
else
    fail "expected 3 naming only .loom-wt-555/; got rc=$RC; offending='$offending'"
fi
if [[ "$(printf '%s\n' "$INFO" | grep -c 'informational: registered worktree')" -eq 1 ]] \
    && grep -qF "registered worktree $REPO_PHYS/.loom-wt-55 (branch feature/issue-55)" <<<"$INFO"; then
    pass "only the registered sibling is informational"
else
    fail "informational lines wrong; got: $(printf '%s' "$INFO")"
fi
if worktree_intact "$REPO" "$REPO/.loom-wt-55" feature/issue-55 && [[ -f "$REPO/.loom-wt-555/notes.txt" ]]; then
    pass "detection left both directories alone"
else
    fail "detection modified a directory"
fi
rm -rf "${REPO:?}"

# -------- Test 1141g: a stale (prunable) registration is not a live worktree --------
echo "Test 1141g: a worktree whose .git file is gone is a stale registration -> still dirt"
REPO=$(make_repo_with_source)
add_linked_worktree "$REPO" "$REPO/.loom-wt-930" feature/issue-930
rm -f "$REPO/.loom-wt-930/.git"
if git -C "$REPO" worktree list --porcelain | grep -A3 'loom-wt-930$' | grep -q '^prunable'; then
    pass "fixture: the registration is prunable"
else
    fail "fixture: expected the registration to be prunable; got: $(git -C "$REPO" worktree list --porcelain)"
fi
out=$( cd "$REPO" && "$SCRIPT" 2>&1 ); RC=$?
offending=$(sed -n '/Offending changes:/,$p' <<<"$out")
if [[ "$RC" -eq 3 ]] && grep -q 'loom-wt-930' <<<"$offending" \
    && ! grep -q 'informational: registered worktree' <<<"$out"; then
    pass "exit 3 naming the stale worktree directory; it is not informational"
else
    fail "expected 3 naming .loom-wt-930/ with no informational line; got rc=$RC; out=$out"
fi
rm -rf "${REPO:?}"

# -------- Test 1141h: a Loom-owned path is not re-reported, even if registered --------
# `.loom/worktrees/` is Loom-owned and already excluded (#3778). In a consumer
# whose .gitignore drifted, a registered worktree there shows up in status and
# is dropped by the Loom-owned filter — before the worktree filter, so it must
# not turn into an informational line.
echo "Test 1141h: a registered worktree under .loom/worktrees/ is not re-reported (stale .gitignore)"
REPO=$(mktemp -d)
git -C "$REPO" init -q
git -C "$REPO" config user.email t@t.t
git -C "$REPO" config user.name test
# A drifted loom-managed block: it ignores one .loom/ transient, and a tracked
# file under .loom/ (every real install has one) keeps status from collapsing
# the whole directory to `?? .loom/`.
printf '.loom/sweep-checkpoint/\n' > "$REPO/.gitignore"
mkdir -p "$REPO/.loom"
printf '{}\n' > "$REPO/.loom/config.json"
printf 'original tracked content\n' > "$REPO/tracked_source.py"
git -C "$REPO" add .gitignore .loom/config.json tracked_source.py
git -C "$REPO" commit -q -m init
add_linked_worktree "$REPO" "$REPO/.loom/worktrees/issue-7" feature/issue-7
if grep -q '^?? \.loom/worktrees/$' <<<"$(git -C "$REPO" status --porcelain)"; then
    pass "fixture: the worktree's directory is untracked dirt under a drifted .gitignore"
else
    fail "fixture: expected ?? .loom/worktrees/ in status; got: $(git -C "$REPO" status --porcelain)"
fi
out=$( cd "$REPO" && "$SCRIPT" 2>&1 ); RC=$?
if [[ "$RC" -eq 0 ]] && ! grep -q 'informational' <<<"$out" && grep -q 'main worktree is clean' <<<"$out"; then
    pass "exit 0 with no informational line: Loom-owned filtering already covered it"
else
    fail "expected 0 and no informational line; got rc=$RC; out=$out"
fi
rm -rf "${REPO:?}"

# -------- Test 1141i: a worktree directory name with a space --------
echo "Test 1141i: a registered worktree whose directory name contains a space"
REPO=$(make_repo_with_source)
REPO_PHYS=$(cd "$REPO" && pwd -P)
add_linked_worktree "$REPO" "$REPO/.loom-wt peer 929" feature/issue-929
out=$( cd "$REPO" && "$SCRIPT" 2>&1 ); RC=$?
if [[ "$RC" -eq 0 ]] \
    && grep -qF "registered worktree $REPO_PHYS/.loom-wt peer 929 (branch feature/issue-929)" <<<"$out" \
    && worktree_intact "$REPO" "$REPO/.loom-wt peer 929" feature/issue-929; then
    pass "exit 0, the spaced path is matched and reported whole"
else
    fail "expected 0 with the spaced path reported; got rc=$RC; out=$out"
fi
rm -rf "${REPO:?}"

# -------- Test 1141j: a collapsed untracked PARENT of a worktree is not the worktree --------
# `git status` collapses `lanes/` because nothing under it is tracked. That
# line is not the worktree's own path, so the registration rule leaves it
# reported: dropping it could hide whatever else a peer later puts in lanes/.
echo "Test 1141j: an untracked parent directory that contains the worktree is still reported"
REPO=$(make_repo_with_source)
add_linked_worktree "$REPO" "$REPO/lanes/wt-1" feature/issue-1
out=$( cd "$REPO" && "$SCRIPT" 2>&1 ); RC=$?
offending=$(sed -n '/Offending changes:/,$p' <<<"$out")
if [[ "$RC" -eq 3 ]] && grep -q '^ *?? lanes/$' <<<"$offending" \
    && ! grep -q 'informational: registered worktree' <<<"$out" \
    && worktree_intact "$REPO" "$REPO/lanes/wt-1" feature/issue-1; then
    pass "exit 3 naming lanes/ (the documented boundary); the worktree itself is untouched"
else
    fail "expected 3 naming lanes/; got rc=$RC; offending='$offending'"
fi
rm -rf "${REPO:?}"

# -------- Summary --------
echo ""
if [[ "$TESTS_FAILED" -eq 0 ]]; then
    echo -e "${GREEN}All $TESTS_PASSED/$TESTS_RUN tests passed${NC}"
    exit 0
else
    echo -e "${RED}FAILED: $TESTS_FAILED/$TESTS_RUN tests failed${NC}"
    exit 1
fi
