#!/usr/bin/env bash
# Test suite for the /repo:update-tools landing recipe — the checkout-selection
# and commit blocks published in commands/repo/update-tools.md steps 4–5
# (repo#1404).
#
# Usage: ./commands/repo/tests/test-update-tools-landing.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-release-push-atomic.sh: pure bash,
# no test framework, PASS/FAIL/TOTAL counters via lib/assert.sh, git fixtures
# built through lib/git-fixture.sh against a local bare remote, and no network
# (gh itself is stubbed). `pnpm test` delegates to this file via
# hooks/repo/tests/run.sh.
#
# WHY THIS FILE EXISTS (repo#1404): the published recipe used to decide where
# an update lands AFTER the installer had run, from two conditions that
# disagreed. `--branch` (FORCE_BRANCH=1) only fed the protection detector, and
# the detector was consulted only when the current branch WAS the default:
#
#     if [ "$CUR" != "$DEFAULT" ]; then git -C <this-repo> commit …; fi
#     if [ "$CUR" = "$DEFAULT" ] && default_branch_requires_pr; then …worktree…; fi
#
# So from `feature/topic` the flag committed on `feature/topic` and created no
# tooling branch at all. And when an issue number was in scope the worktree arm
# reconstructed the helper's directory as `.loom/worktrees/issue-$N` instead of
# reading the `worktreePath` the helper reports — on an external worktree root
# that path does not exist, and `git -C <constructed> symbolic-ref` exited 128.
#
# update-tools.md is prose an agent reads, so the landing blocks are lifted
# VERBATIM out of the published Markdown (each found by a literal line it
# carries) and run here in the recipe's own order against disposable repos —
# a hand transcription would keep passing while the published recipe drifted
# back (repo#858). Since repo#1248 the step 4–5 blocks are published in
# skills/repo/references/update-tools-{update,landing}.md, which the command
# points at from the step that needs them, so the lifts read the command with
# its guides spliced back in (lib/followups-surface.sh).

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
UPDATE_MD="$REPO_ROOT/commands/repo/update-tools.md"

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

if [[ ! -f "$UPDATE_MD" ]]; then
    echo "FATAL: update-tools.md not found at $UPDATE_MD" >&2
    exit 1
fi
if ! command -v jq >/dev/null 2>&1; then
    # The managed arm parses the helper's JSON document with jq.
    echo "FATAL: jq is required" >&2
    exit 1
fi

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# shellcheck source=lib/followups-surface.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/followups-surface.sh"
UPDATE_SURFACE="$SCRATCH/update-tools-surface.md"
build_doc_surface "$UPDATE_MD" "$REPO_ROOT/skills/repo/references" "$UPDATE_SURFACE"
UPDATE_MD="$UPDATE_SURFACE"

TOOL="demo"
NEW="2.0.0"
MSG="chore(tooling): update $TOOL 1.0.0→$NEW"
TOOL_BRANCH="tooling/update-$TOOL-$NEW"      # the fallback arm creates this literal name
MANAGED_BRANCH="feature/$TOOL_BRANCH"        # worktree.sh's feature/ prefix yields this
FALLBACK_WT_REL=".loom/worktrees/tooling-update-$TOOL-$NEW"
MANAGED_WT_REL=".loom/worktrees/consumer-9f2c/issue-1034"   # a PREFIXED helper path

# ---------------------------------------------------------------------------
# The recipe under test — lifted out of update-tools.md.
#
# lift_block <literal> prints the first ```bash block containing <literal>,
# fence lines removed, otherwise exactly as published (list-item indentation
# included — bash does not care). Each literal is a line only its own block
# carries, so prose edits and block reordering cannot redirect a lift; case 0
# fails loudly if a lift ever comes back empty or wrong.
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
    ' "$UPDATE_MD"
}

LIFT_DETECT="$(lift_block 'default_branch_requires_pr() {')"
LIFT_SELECT="$(lift_block 'LAND_SHAPE="tooling"')"
LIFT_PREVIEW="$(lift_block '"$LAND/<tool-root>/scripts/resync-installed.sh" --dry-run')"
LIFT_APPLY="$(lift_block '# apply after the confirmation and snapshot gates')"
LIFT_PRE="$(lift_block '> /tmp/update-tools-pre.txt')"
LIFT_POST="$(lift_block '> /tmp/update-tools-post.txt')"
LIFT_DEFAULT="$(lift_block '"$LAND_SHAPE" = "default"')"
LIFT_FEATURE="$(lift_block '"$LAND_SHAPE" = "feature"')"
LIFT_TOOLING="$(lift_block "Landed on '\$BRANCH' in \$LAND")"

identify() {
    git -C "$1" config user.email "test@example.invalid"
    git -C "$1" config user.name "Update Tools Landing Test"
}

# subst <text> -> <text> with the recipe's placeholders resolved for the
# current fixture. The recipe's literal /tmp/update-tools-* scratch files are
# redirected under the case directory so two concurrent runs cannot share them.
subst() {
    local s="$1"
    s="${s//<this-repo>/$REPO}"
    s="${s//<source>/$SRC}"
    s="${s//<tool-root>/.loom}"
    s="${s//<tool>/$TOOL}"
    s="${s//<new>/$NEW}"
    s="${s//\/tmp\/update-tools-/$CASE_DIR/update-tools-}"
    printf '%s\n' "$s"
}

# compose_landing -> $CASE_DIR/landing.sh: the published blocks in the order
# the recipe prescribes — select the checkout, preview, snapshot it, run the updater,
# snapshot again and stage, then the three commit blocks (each keyed on the
# shape, so only the selected one fires). $MSG is the only line written here
# rather than lifted: its block is a per-tool table, not landing logic.
compose_landing() {
    {
        subst "$LIFT_DETECT"
        subst "$LIFT_SELECT"
        subst "$LIFT_PREVIEW"
        # The fixture represents an operator who confirmed the preview.
        subst "$LIFT_PRE"
        subst "$LIFT_APPLY"
        subst "$LIFT_POST"
        printf 'MSG=%s\n' "'$MSG'"
        subst "$LIFT_DEFAULT"
        subst "$LIFT_FEATURE"
        subst "$LIFT_TOOLING"
        printf '%s\n' 'echo "LANDING_END"'
        printf '%s\n' 'echo "LAND=$LAND"'
        printf '%s\n' 'echo "BRANCH=${BRANCH:-}"'
        printf '%s\n' 'echo "LAND_SHAPE=$LAND_SHAPE"'
    } > "$CASE_DIR/landing.sh"
}

# build_fixture <case-name> <current-branch> <helper-mode> <gh-mode>
#
#   $SCRATCH/<case>/origin.git   bare remote, default branch main
#   $SCRATCH/<case>/repo         <this-repo>: main and feature/topic at one tip,
#                                origin/HEAD -> origin/main, checked out on
#                                <current-branch>, a stub updater at
#                                .loom/scripts/resync-installed.sh, and a
#                                pre-existing dirty README.md that the update
#                                commit must never absorb
#   $SCRATCH/<case>/source       <source>: a clone the recipe's `git pull` accepts
#   $SCRATCH/<case>/bin/gh       a stub gh — the real one is never reached
#
#   helper-mode  none    no .loom/scripts/worktree.sh (the ad hoc fallback arm)
#                ok      stub creates a PREFIXED worktree and reports it as JSON
#                fail    stub exits 1 with a failure document
#                nopath  stub exits 0, but its document has no worktreePath
#                stray   stub exits 0 with a worktreePath that exists but is
#                        not a checkout root (a directory inside <this-repo>)
#   gh-mode      open    the rules query answers "no rules" (unprotected)
#                closed the query fails (the recipe fails closed: protected)
build_fixture() {
    local cur="$2" helper="$3" gh_mode="$4"
    CASE_DIR="$SCRATCH/$1"
    ORIGIN="$CASE_DIR/origin.git"
    REPO="$CASE_DIR/repo"
    SRC="$CASE_DIR/source"
    mkdir -p "$CASE_DIR/bin"

    git_fixture_init "$ORIGIN" --bare -b main
    git_fixture_init "$REPO" -b main
    identify "$REPO"
    git -C "$REPO" remote add origin "$ORIGIN"
    printf '.loom/worktrees/\n' > "$REPO/.gitignore"
    printf 'consumer\n' > "$REPO/README.md"
    mkdir -p "$REPO/.loom/scripts"
    printf '1.0.0\n' > "$REPO/.loom/VERSION"

    # The tool's own updater. The real resync rows resolve their target from
    # cwd, so the checkout the stub runs in IS the checkout that got updated.
    {
        printf '%s\n' '#!/usr/bin/env bash'
        printf 'UPDATER_LOG=%q\n' "$CASE_DIR/updater.log"
        cat <<'UPDATER'
printf '%s\t%s\n' "$PWD" "$*" >> "$UPDATER_LOG"
case " $* " in
    *" --dry-run "*) echo "  would update .loom/VERSION"; exit 2 ;;
esac
echo "2.0.0" > .loom/VERSION
UPDATER
    } > "$REPO/.loom/scripts/resync-installed.sh"
    chmod +x "$REPO/.loom/scripts/resync-installed.sh"

    if [[ "$helper" != none ]]; then
        # Like the real helper on an external worktree root (worktree.root /
        # LOOM_WORKTREE_ROOT), the "ok" stub puts the checkout at a namespaced
        # path — never .loom/worktrees/issue-<N> — and only its JSON says where.
        {
            printf '%s\n' '#!/usr/bin/env bash'
            printf 'REPO=%q\nMODE=%q\n' "$REPO" "$helper"
            cat <<'HELPER'
[ "$1" = "--json" ] && shift
issue="$1"
want="$2"
wt="$REPO/.loom/worktrees/consumer-9f2c/issue-$issue"
case "$MODE" in
    ok)
        mkdir -p "$REPO/.loom/worktrees/consumer-9f2c"
        git -C "$REPO" worktree add -b "feature/$want" "$wt" origin/main >&2
        printf '{"success": true, "worktreePath": "%s", "branchName": "feature/%s", "issueNumber": %s, "sparse": false, "cone": []}\n' "$wt" "$want" "$issue"
        ;;
    fail)
        printf '{"success": false, "error": "issue %s is claimed by another sweep"}\n' "$issue"
        exit 1
        ;;
    nopath)
        printf '{"success": true, "branchName": "feature/%s", "issueNumber": %s, "sparse": false, "cone": []}\n' "$want" "$issue"
        ;;
    stray)
        mkdir -p "$REPO/.loom/worktrees/stray"
        printf '{"success": true, "worktreePath": "%s", "branchName": "feature/%s", "issueNumber": %s, "sparse": false, "cone": []}\n' "$REPO/.loom/worktrees/stray" "$want" "$issue"
        ;;
esac
HELPER
        } > "$REPO/.loom/scripts/worktree.sh"
        chmod +x "$REPO/.loom/scripts/worktree.sh"
    fi

    git -C "$REPO" add -A
    git -C "$REPO" commit -qm "consumer base"
    git -C "$REPO" push -q -u origin main
    git -C "$REPO" remote set-head origin main
    MAIN_TIP="$(git -C "$REPO" rev-parse main)"
    git -C "$REPO" checkout -q -b feature/topic
    FEATURE_TIP="$(git -C "$REPO" rev-parse feature/topic)"
    git -C "$REPO" checkout -q "$cur"
    # Pre-existing dirt: never part of the update commit.
    printf 'consumer\nlocal note\n' > "$REPO/README.md"

    git clone -q "$ORIGIN" "$SRC" 2>/dev/null
    git_fixture_harden "$SRC"

    {
        echo '#!/usr/bin/env bash'
        echo '# Stub gh (repo#1404): answers the recipe'"'"'s branch-protection queries offline.'
        if [[ "$gh_mode" == open ]]; then
            # rules/branches/<default>: no rules at all; branches/<default>/protection: none required.
            echo 'case "$*" in *"/protection "*) echo 0 ;; esac'
            echo 'exit 0'
        else
            echo 'echo "gh: stub cannot reach the forge" >&2'
            echo 'exit 1'
        fi
    } > "$CASE_DIR/bin/gh"
    chmod +x "$CASE_DIR/bin/gh"

    compose_landing
}

# run_landing <force> <issue> <no-commit> -> runs landing.sh inside <this-repo>
# with the flag variables the recipe documents, and fills RUN_RC, RUN_OUT,
# REACHED_END, OUT_LAND, OUT_BRANCH and OUT_SHAPE for the assertions.
run_landing() {
    RUN_OUT="$(
        cd "$REPO" || exit 99
        FORCE_BRANCH="$1" ISSUE_NUMBER="$2" NO_COMMIT="$3" LOOM_FORGE_TYPE=github \
            PATH="$CASE_DIR/bin:$PATH" bash "$CASE_DIR/landing.sh" 2>&1
    )"
    RUN_RC=$?
    REACHED_END=0
    [[ "$RUN_OUT" == *"LANDING_END"* ]] && REACHED_END=1
    OUT_LAND="$(printf '%s\n' "$RUN_OUT" | sed -n 's/^LAND=//p')"
    OUT_BRANCH="$(printf '%s\n' "$RUN_OUT" | sed -n 's/^BRANCH=//p')"
    OUT_SHAPE="$(printf '%s\n' "$RUN_OUT" | sed -n 's/^LAND_SHAPE=//p')"
    return 0
}

rc_class() {
    if [[ "$RUN_RC" -ne 0 ]]; then echo "non-zero"; else echo "zero"; fi
}
tip() { git -C "$REPO" rev-parse "$1"; }
heads() { git -C "$REPO" for-each-ref --format='%(refname:short)' refs/heads | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
n_worktrees() { git -C "$REPO" worktree list --porcelain | sed -n '/^worktree /p' | wc -l | tr -d ' '; }
# past_origin_main <ref> -> commits on <ref> beyond origin/main, or "absent"
past_origin_main() {
    if git -C "$REPO" rev-parse -q --verify "$1" >/dev/null 2>&1; then
        git -C "$REPO" rev-list --count "origin/main..$1"
    else
        echo "absent"
    fi
}
# subject_of / files_in_head_commit <ref> -> that commit's subject / file list,
# or "absent" — never a git "unknown revision" fatal on the missing branch.
subject_of() {
    if [ "$(past_origin_main "$1")" = absent ]; then echo "absent"; return 0; fi
    git -C "$REPO" log -1 --format=%s "$1"
}
files_in_head_commit() {
    if [ "$(past_origin_main "$1")" = absent ]; then echo "absent"; return 0; fi
    git -C "$REPO" show --name-only --format= "$1" | tr '\n' ' ' | sed 's/ $//'
}
# head_of <dir> -> the branch checked out there, or "none" for an empty or
# missing path. `git -C ""` would silently resolve to this suite's own cwd.
head_of() {
    if [[ -n "$1" && -d "$1" ]]; then git -C "$1" symbolic-ref --short HEAD; else echo "none"; fi
}
# updater_cwds -> the distinct checkouts the stub updater ran in
updater_cwds() { cut -f1 "$CASE_DIR/updater.log" 2>/dev/null | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//'; }
# updater_arg <n> -> the arguments of the stub updater's n-th run
updater_arg() { sed -n "${1}p" "$CASE_DIR/updater.log" 2>/dev/null | cut -f2; }

assert_stopped_before_update() {  # <label>
    assert_eq "$1: the recipe stops with a non-zero status" "non-zero" "$(rc_class)"
    assert_eq "$1: nothing after the checkout selection ran" "0" "$REACHED_END"
    assert_matches "$1: the stop says why, and that it precedes the update" "$RUN_OUT" 'ERROR: .*stopping before any update'
    assert_eq "$1: the updater never ran — not even the preview" "" "$(updater_cwds)"
    assert_eq "$1: no commit landed anywhere" "feature/topic main" "$(heads)"
    assert_eq "$1: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
    assert_eq "$1: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
    assert_eq "$1: no worktree was created" "1" "$(n_worktrees)"
    assert_eq "$1: <this-repo>'s working tree is untouched" "1.0.0" "$(cat "$REPO/.loom/VERSION")"
    assert_eq "$1: nothing is staged in <this-repo>" "" "$(git -C "$REPO" diff --cached --name-only)"
}

echo "update-tools.md landing recipe test suite"
echo "=========================================="
echo ""

# ---------------------------------------------------------------------------
echo "-- case 0: the published landing blocks were lifted intact --"
# ---------------------------------------------------------------------------
# If update-tools.md is ever restructured so a lift comes back empty (or
# captures a different block), every later case would run the wrong code; fail
# here, loudly, instead.
assert_matches "the protection-detector block was lifted" "$LIFT_DETECT" 'default_branch_requires_pr\(\) \{'
assert_contains "the detector still honors FORCE_BRANCH before any forge query" \
    "$LIFT_DETECT" 'PROTECTION_SOURCE="--branch forced the branch + PR path (detection skipped)"'
assert_contains "the detector still mirrors land-resync-commit.sh: rules API first, legacy protection second, fail closed on error" \
    "$LIFT_DETECT" 'rules API call failed — assumed protected (fail closed)'
assert_matches "the checkout-selection block was lifted" "$LIFT_SELECT" 'LAND_SHAPE="tooling"'
assert_contains "the managed arm asks the helper for JSON" "$LIFT_SELECT" 'worktree.sh --json "$ISSUE_NUMBER" "$WANT_BRANCH"'
assert_contains "the managed arm reads worktreePath from that JSON" "$LIFT_SELECT" "jq -r '.worktreePath // empty'"
assert_contains "the branch lookup asks the worktree, never the requested name" "$LIFT_SELECT" 'BRANCH="$(git -C "$WT" symbolic-ref --short HEAD)"'
assert_matches "the preview block was lifted" "$LIFT_PREVIEW" '"\$LAND/<tool-root>/scripts/resync-installed.sh" --dry-run'
assert_eq "the preview block contains only the dry-run invocation" "1" \
    "$(grep -cF '"$LAND/<tool-root>/scripts/resync-installed.sh"' <<< "$LIFT_PREVIEW")"
assert_matches "the separate apply block was lifted" "$LIFT_APPLY" '"\$LAND/<tool-root>/scripts/resync-installed.sh"[[:space:]]+# apply'
assert_matches "the pre-update snapshot block was lifted" "$LIFT_PRE" 'git -C "\$LAND" status --porcelain.*update-tools-pre.txt'
assert_matches "the post-update snapshot block was lifted" "$LIFT_POST" 'git -C "\$LAND" status --porcelain.*update-tools-post.txt'
assert_matches "the default-shape commit block was lifted" "$LIFT_DEFAULT" '"\$LAND_SHAPE" = "default"'
assert_matches "the feature-shape commit block was lifted" "$LIFT_FEATURE" '"\$LAND_SHAPE" = "feature"'
assert_matches "the tooling-shape commit block was lifted" "$LIFT_TOOLING" '"\$LAND_SHAPE" = "tooling"'
assert_matches "…and it is the commit block, not the selection block that shares its condition" "$LIFT_TOOLING" 'git -C "\$LAND" commit -m "\$MSG"'

# ---------------------------------------------------------------------------
echo ""
echo "-- case 1: --branch from feature/topic, no issue number -> one commit on a new tooling/* branch, none on feature/topic --"
# ---------------------------------------------------------------------------
build_fixture c1 feature/topic none open
run_landing 1 "" 0
assert_eq "case 1: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 1: the landing blocks were all reached" "1" "$REACHED_END"
assert_eq "case 1: the landing shape is tooling" "tooling" "$OUT_SHAPE"
assert_eq "case 1: the landing checkout is a tooling worktree, not <this-repo>" \
    "$REPO/$FALLBACK_WT_REL" "$OUT_LAND"
assert_eq "case 1: the branch lookup read the worktree's actual branch" "$TOOL_BRANCH" "$OUT_BRANCH"
assert_eq "case 1: exactly one commit landed on the new tooling branch" "1" "$(past_origin_main "$TOOL_BRANCH")"
assert_eq "case 1: that commit is the update commit" "$MSG" "$(subject_of "$TOOL_BRANCH")"
assert_eq "case 1: it touches only the installer's footprint" ".loom/VERSION" "$(files_in_head_commit "$TOOL_BRANCH")"
assert_eq "case 1: feature/topic keeps its original tip — nothing landed there" "$FEATURE_TIP" "$(tip feature/topic)"
assert_eq "case 1: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_eq "case 1: the remote's main is untouched" "$MAIN_TIP" "$(git -C "$ORIGIN" rev-parse refs/heads/main)"
assert_eq "case 1: the tooling branch is the only branch added" "feature/topic main $TOOL_BRANCH" "$(heads)"
assert_eq "case 1: preview and apply both ran in the landing checkout — the same one the commit landed in" \
    "$OUT_LAND" "$(updater_cwds)"
assert_eq "case 1: the preview is the dry-run" "--dry-run" "$(updater_arg 1)"
assert_eq "case 1: the apply follows it" "" "$(updater_arg 2)"
assert_eq "case 1: the update was NOT applied to <this-repo>'s working tree" "1.0.0" "$(cat "$REPO/.loom/VERSION")"
assert_eq "case 1: nothing is staged in <this-repo>" "" "$(git -C "$REPO" diff --cached --name-only)"
assert_eq "case 1: exactly one worktree was created" "2" "$(n_worktrees)"
assert_eq "case 1: the worktree sits on the tooling branch" "$TOOL_BRANCH" "$(head_of "$OUT_LAND")"
assert_contains "case 1: the report names the branch and the forced reason" "$RUN_OUT" "Landed on '$TOOL_BRANCH' in $OUT_LAND instead of 'feature/topic' (--branch forced the branch + PR path (detection skipped))."

# ---------------------------------------------------------------------------
echo ""
echo "-- case 2: --branch with an issue number, helper returns a prefixed worktreePath -> lookup, preview, apply and commit all use it --"
# ---------------------------------------------------------------------------
build_fixture c2 feature/topic ok open
MANAGED_WT="$REPO/$MANAGED_WT_REL"
run_landing 1 1034 0
assert_eq "case 2: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 2: the landing blocks were all reached" "1" "$REACHED_END"
assert_eq "case 2: the landing shape is tooling" "tooling" "$OUT_SHAPE"
assert_eq "case 2: the landing checkout is the worktreePath the helper reported" "$MANAGED_WT" "$OUT_LAND"
assert_not_contains "case 2: …not the path reconstructed from the issue number" "$OUT_LAND" "/.loom/worktrees/issue-1034"
assert_eq "case 2: the branch lookup ran against the reported path and found the helper-prefixed branch" \
    "$MANAGED_BRANCH" "$OUT_BRANCH"
assert_eq "case 2: preview and apply both ran in the reported path" "$MANAGED_WT" "$(updater_cwds)"
assert_eq "case 2: exactly one commit landed on the helper-prefixed tooling branch" "1" "$(past_origin_main "$MANAGED_BRANCH")"
assert_eq "case 2: that commit is the update commit" "$MSG" "$(subject_of "$MANAGED_BRANCH")"
assert_eq "case 2: it touches only the installer's footprint" ".loom/VERSION" "$(files_in_head_commit "$MANAGED_BRANCH")"
assert_eq "case 2: the commit is checked out in the reported worktree" "$MANAGED_BRANCH" "$(head_of "$MANAGED_WT")"
assert_eq "case 2: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
assert_eq "case 2: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_eq "case 2: no literal tooling/* branch was created on the managed arm" "$MANAGED_BRANCH feature/topic main" "$(heads)"
assert_eq "case 2: the update was not applied to <this-repo>" "1.0.0" "$(cat "$REPO/.loom/VERSION")"
assert_eq "case 2: exactly one worktree was created" "2" "$(n_worktrees)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 3: helper fails -> stop before any update or commit --"
# ---------------------------------------------------------------------------
build_fixture c3 feature/topic fail open
run_landing 1 1034 0
assert_stopped_before_update "case 3"
assert_matches "case 3: the stop names the helper" "$RUN_OUT" 'ERROR: worktree\.sh could not prepare'

# ---------------------------------------------------------------------------
echo ""
echo "-- case 4: helper succeeds but reports no worktreePath -> stop before any update or commit --"
# ---------------------------------------------------------------------------
build_fixture c4 feature/topic nopath open
run_landing 1 1034 0
assert_stopped_before_update "case 4"
assert_matches "case 4: the stop names the unusable answer" "$RUN_OUT" 'ERROR: no usable tooling worktree'

# ---------------------------------------------------------------------------
echo ""
echo "-- case 5: helper reports an existing directory inside <this-repo> -> stop, never commit there --"
# ---------------------------------------------------------------------------
# `git -C` walks up out of a non-checkout directory, so the old shape would
# have resolved <this-repo> itself and committed on feature/topic.
build_fixture c5 feature/topic stray open
run_landing 1 1034 0
assert_stopped_before_update "case 5"
assert_matches "case 5: the stop names the unusable answer" "$RUN_OUT" 'ERROR: no usable tooling worktree'

# ---------------------------------------------------------------------------
echo ""
echo "-- case 6 (control): feature/topic without --branch -> the update commits on feature/topic, nothing else --"
# ---------------------------------------------------------------------------
build_fixture c6 feature/topic none open
run_landing 0 "" 0
assert_eq "case 6: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 6: the landing blocks were all reached" "1" "$REACHED_END"
assert_eq "case 6: the landing shape is feature" "feature" "$OUT_SHAPE"
assert_eq "case 6: the landing checkout is <this-repo> itself" "$REPO" "$OUT_LAND"
assert_eq "case 6: one commit landed on feature/topic" "1" "$(past_origin_main feature/topic)"
assert_eq "case 6: that commit is the update commit" "$MSG" "$(subject_of feature/topic)"
assert_eq "case 6: it touches only the installer's footprint — the dirty README.md stayed out" \
    ".loom/VERSION" "$(files_in_head_commit feature/topic)"
assert_eq "case 6: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_eq "case 6: no tooling branch was created" "feature/topic main" "$(heads)"
assert_eq "case 6: no worktree was created" "1" "$(n_worktrees)"
assert_eq "case 6: preview and apply ran in <this-repo>" "$REPO" "$(updater_cwds)"
assert_eq "case 6: the pre-existing dirt is still uncommitted" " M README.md" "$(git -C "$REPO" status --porcelain)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 7 (control): --branch from the default branch, no issue number -> the plain-worktree fallback --"
# ---------------------------------------------------------------------------
build_fixture c7 main none open
run_landing 1 "" 0
assert_eq "case 7: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 7: the landing blocks were all reached" "1" "$REACHED_END"
assert_eq "case 7: the landing shape is tooling" "tooling" "$OUT_SHAPE"
assert_eq "case 7: the landing checkout is the fallback worktree" "$REPO/$FALLBACK_WT_REL" "$OUT_LAND"
assert_eq "case 7: the fallback takes the requested name literally" "$TOOL_BRANCH" "$OUT_BRANCH"
assert_eq "case 7: exactly one commit landed on the tooling branch" "1" "$(past_origin_main "$TOOL_BRANCH")"
assert_eq "case 7: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_eq "case 7: preview and apply ran in the worktree" "$OUT_LAND" "$(updater_cwds)"
assert_eq "case 7: the update was not applied to <this-repo>" "1.0.0" "$(cat "$REPO/.loom/VERSION")"
assert_eq "case 7: exactly one worktree was created" "2" "$(n_worktrees)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 8 (control): default branch, unprotected, no --branch -> the original fast-forward landing --"
# ---------------------------------------------------------------------------
build_fixture c8 main none open
run_landing 0 "" 0
assert_eq "case 8: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 8: the landing blocks were all reached" "1" "$REACHED_END"
assert_eq "case 8: the landing shape is default" "default" "$OUT_SHAPE"
assert_eq "case 8: the landing checkout is <this-repo>" "$REPO" "$OUT_LAND"
assert_eq "case 8: main advanced by exactly the update commit" "1" "$(past_origin_main main)"
assert_eq "case 8: that commit is the update commit" "$MSG" "$(subject_of main)"
assert_eq "case 8: it touches only the installer's footprint" ".loom/VERSION" "$(files_in_head_commit main)"
assert_eq "case 8: the short-lived tooling branch is gone again" "feature/topic main" "$(heads)"
assert_eq "case 8: no worktree was created" "1" "$(n_worktrees)"
assert_eq "case 8: <this-repo> is back on main" "main" "$(git -C "$REPO" symbolic-ref --short HEAD)"
assert_eq "case 8: the remote's main is untouched — nothing was pushed" "$MAIN_TIP" "$(git -C "$ORIGIN" rev-parse refs/heads/main)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 9 (control): default branch, detection fails closed, no --branch -> tooling worktree --"
# ---------------------------------------------------------------------------
build_fixture c9 main none closed
run_landing 0 "" 0
assert_eq "case 9: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 9: the landing blocks were all reached" "1" "$REACHED_END"
assert_eq "case 9: the landing shape is tooling" "tooling" "$OUT_SHAPE"
assert_eq "case 9: exactly one commit landed on the tooling branch" "1" "$(past_origin_main "$TOOL_BRANCH")"
assert_eq "case 9: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_contains "case 9: the report quotes the detector's reason" "$RUN_OUT" \
    "instead of 'main' (rules API call failed — assumed protected (fail closed))."

# ---------------------------------------------------------------------------
echo ""
echo "-- case 10: --branch with --no-commit -> nothing to land, so no worktree and no commit --"
# ---------------------------------------------------------------------------
build_fixture c10 feature/topic none open
run_landing 1 "" 1
assert_eq "case 10: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 10: the landing blocks were all reached" "1" "$REACHED_END"
assert_eq "case 10: the landing shape is uncommitted" "uncommitted" "$OUT_SHAPE"
assert_eq "case 10: the update ran in <this-repo> — no worktree for a run that lands nothing" "$REPO" "$(updater_cwds)"
assert_eq "case 10: the working tree carries the update, uncommitted" "2.0.0" "$(cat "$REPO/.loom/VERSION")"
assert_eq "case 10: nothing was committed anywhere" "feature/topic main" "$(heads)"
assert_eq "case 10: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
assert_eq "case 10: no worktree was created" "1" "$(n_worktrees)"

# ---------------------------------------------------------------------------
echo ""
echo "-- doc drift: update-tools.md still specifies what this suite implements --"
# ---------------------------------------------------------------------------
MD="$(cat "$UPDATE_MD")"
STEP5="$(sed -n '/^### 5\. Land the update/,$p' "$UPDATE_MD")"

assert_not_contains "step 5 addresses no checkout as the literal <this-repo> — everything goes through \$LAND" \
    "$STEP5" 'git -C <this-repo>'
assert_not_contains "the recipe no longer reconstructs the helper's worktree directory from the issue number" \
    "$MD" 'WT="<this-repo>/.loom/worktrees/issue-$ISSUE_NUMBER"'
# Line-leading `if`: the selection block's own `elif [ "$CUR" != "$DEFAULT" ]`
# legitimately contains that substring, so a plain substring check would
# fail the fix itself.
assert_eq "no block keys a commit on the current branch alone any more" "" \
    "$(grep -nE '^[[:space:]]*if \[ "\$CUR" != "\$DEFAULT" \]; then' <<< "$MD" || true)"
assert_eq "no block gates the worktree arm on being on the default branch any more" "" \
    "$(grep -nE '^[[:space:]]*if \[ "\$CUR" = "\$DEFAULT" \] && default_branch_requires_pr; then' <<< "$MD" || true)"
assert_contains "item 2's cross-check runs in the landing checkout" "$MD" 'git -C "$LAND" diff --stat --cached'
assert_contains "the update block enters the landing checkout before the cwd-based resync rows" \
    "$LIFT_PREVIEW" 'cd "$LAND"'
assert_contains "the installer rows take the landing checkout as their target" "$LIFT_APPLY" 'install-anvil.sh "$LAND"'
assert_contains "the squad row takes the landing checkout as its target" \
    "$LIFT_APPLY" 'bash <SQUAD_HOME>/current/install.sh [--no-codex] [--no-link] "$LAND"'
assert_contains "the dry-run capture runs in the landing checkout" \
    "$MD" '( cd "$LAND" && "$LAND/.loom/scripts/resync-installed.sh" --dry-run )'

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
