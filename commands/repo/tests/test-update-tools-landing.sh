#!/usr/bin/env bash
# Test suite for the /repo:update-tools landing recipe — the checkout-selection,
# resync-staging, local-modification-check and commit blocks published in
# commands/repo/update-tools.md steps 4–5 (repo#1404, repo#1611).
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
# WHY THE REAL HELPERS RUN HERE TOO (repo#1611): the stub worktree.sh below
# never reuses an existing worktree, and the stub updater never refuses a
# linked one — so two defects of the published recipe were invisible:
#
#   1. worktree.sh's "directory already exists" arm hands back an OCCUPIED
#      issue-N worktree on `feature/issue-N` while its JSON still names the
#      REQUESTED branch, so `--branch` read that as the landing branch and
#      committed on the issue's own branch;
#   2. Loom's real resync-installed.sh resolves its target against the PRIMARY
#      checkout and exits 1 ("Refusing to run") from a linked worktree — which
#      $LAND always is on the tooling shape — so the preview failed, the apply
#      failed, and the local-modification check's pipeline swallowed that exit
#      1 as an EMPTY flagged set ("no local modifications").
#
# Cases 11–13 therefore run the REAL `.loom/scripts/worktree.sh` and
# `.loom/scripts/resync-installed.sh` from this repo's own installed payload.
# That is hermetic without loom-daemon, and without the network: the helpers
# resolve their daemon through `LOOM_DAEMON_SELF_BIN`, which the suite points
# at an inert stub (exit 2 for every subcommand — what a daemon too old for it
# returns), the mode each call site documents as "skip / fail open". The
# helpers' own shell logic then runs exactly as on a host with no daemon: no
# lock delegation, no lease, no forge probe, no stale-worktree reset.
#
# update-tools.md is prose an agent reads, so the landing blocks are lifted
# VERBATIM out of the published Markdown (each found by a literal line it
# carries) and run here in the recipe's own order against disposable repos —
# a hand transcription would keep passing while the published recipe drifted
# back (repo#858). Since repo#1248 the step 4–5 blocks are published in
# skills/repo/references/update-tools-{update,landing}.md, which the command
# points at from the step that needs them, so the lifts read the command with
# its guides spliced back in (lib/followups-surface.sh).
#
# WHY THE STAGED-FAILURE SCENARIOS RUN (repo#1614): the staged Loom path used
# to carry on past a refused commit, subtract $LAND's dirty paths from the
# staging checkout's status (dropping an upstream change wherever a local
# edit overlapped it), name one fixed --output path for every invocation, and
# force-remove the staging worktree at the end of all of it — reporting
# "Landed on" each time. So after case 12 the same real-resync fixture is run
# again with a pre-commit hook that refuses, with an overlapping local edit
# and unrelated dirt, with a first invocation's apply left pending, with a
# post-commit hook that dirties the staging worktree after its commit, and as
# a no-op; each asserts on branch tips, the kept worktree's index and commit,
# and the first invocation's files.
#
# WHY THEY RUN AGAIN UNDER GIT SETTINGS THAT HIDE OR STASH (repo#1616): the
# footprint snapshots read a bare `status --porcelain`, which
# status.showUntrackedFiles=no empties of every new file, and a plain
# `worktree remove` consults the same setting before it calls a worktree clean
# — so a resync that created a file landed a commit without it, and a
# post-commit hook's leftover was deleted with its worktree, each under
# "Landed on". The fast-forward honoured merge.autoStash (stash the local
# edit, land the commit, exit 0 with the re-application left as an index
# conflict) and git's default of silently replacing an ignored file. So the
# same fixture runs with status.showUntrackedFiles=no, with an ignored local
# file and — under merge.autoStash — a tracked local edit on an incoming
# path, and with the no-op path's own removal refused; case 15 runs the direct
# update's post − pre under the same setting.
#
# WHY THE REAL REPO SKILLS RESYNC RUNS (repo#1619): the local-modification
# check selected `would update` lines from the dry run, but Repo Skills'
# resync-installed.sh never prints that — an overwrite is `would sync`, a new
# file `would add`, a retirement `would drop` — so for Repo Skills the flagged
# set was always empty, and a committed local patch to an installed command
# was erased under "no local modifications". The stub updater printed
# `would update` in both modes, so it could not catch this. It now spells the
# repo-skills mode's record as the real script does, and case 16 installs this
# repo's own surfaces into a scratch consumer and runs the lifted check
# against the REAL script's dry run; case 17 feeds Loom's record shapes — a
# parenthesised detail, a create, a removal, a blocked file — through the same
# block from a transcript stub.
#
# WHY THE PRE-STAGED AND OFF-BRANCH SCENARIOS RUN (repo#1622): the staged path
# staged its footprint with `git add` without looking at the staging worktree's
# index, so a checkout hook's staged content was staged over and committed; and
# the tooling block never checked that $LAND was still on $BRANCH, so with that
# checkout switched elsewhere it committed, fast-forwarded the branch it found,
# printed "Landed on" and dropped the staging worktree. So after the failure
# scenarios the same real-resync fixture runs with a post-checkout hook that
# stages a file in the staging worktree, and the lifted tooling block runs
# alone with $LAND switched away — staged, in its direct shape, through a
# switch during the fast-forward, and on its no-op path — with a clean run as
# the control.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
UPDATE_MD="$REPO_ROOT/commands/repo/update-tools.md"
# The real helpers, as a consumer repo installs them.
REAL_LOOM_SCRIPTS="$REPO_ROOT/.loom/scripts"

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

NEW="2.0.0"
ISSUE_N=1034
# The recipe's Loom staging worktree lives at a path private to each
# invocation (mktemp -d, repo#1614), so no fixture can reconstruct it: read it
# back from the updater's own log after each run (run_landing sets STAGE).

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
LIFT_STAGE="$(lift_block 'RESYNC+=("--output"')"
LIFT_PREVIEW="$(lift_block '"${RESYNC[@]}" --dry-run    # preview drift')"
LIFT_LOCALMOD="$(lift_block '/tmp/update-tools-dryrun.txt 2>&1; rc=$?')"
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
    s="${s//<tool-root>/$TOOL_ROOT}"
    s="${s//<tool>/$TOOL}"
    s="${s//<new>/$NEW}"
    s="${s//\/tmp\/update-tools-/$CASE_DIR/update-tools-}"
    printf '%s\n' "$s"
}

# compose_landing -> $CASE_DIR/landing.sh: the published blocks in the order
# the recipe prescribes — select the checkout, bind the resync form, preview,
# capture the local-modification set, snapshot, run the updater, snapshot again
# and stage, then the three commit blocks (each keyed on the shape, so only the
# selected one fires). $MSG is the only line written here rather than lifted:
# its block is a per-tool table, not landing logic.
compose_landing() {
    {
        subst "$LIFT_DETECT"
        subst "$LIFT_SELECT"
        subst "$LIFT_STAGE"
        subst "$LIFT_PREVIEW"
        subst "$LIFT_LOCALMOD"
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
        printf '%s\n' 'echo "APPLY=${APPLY:-}"'
    } > "$CASE_DIR/landing.sh"
}

# Per-case knobs. Set one right before its build_fixture call; build_fixture
# reads them and resets each to its default when it is done.
TOOL_CASE=demo             # <tool>: names the tooling branch and the commit subject
TOOL_ROOT=".loom"          # the resync row's <tool-root>
UPDATER=stub               # stub | real: which resync-installed.sh is installed
OCCUPIED=""                # branch: pre-create the issue-$ISSUE_N worktree on it
THIS_REPO_LINKED=0         # 1: <this-repo> is itself a linked worktree
UPDATER_MODE=loom          # stub shape: loom (primary-resolving, refuses linked) | repo-skills (cwd-resolving)
UPDATER_NOOP=0             # 1: the stub updater writes nothing — an already-current tool
UPDATER_CREATES=""         # stub shape: a repo-relative path the apply creates, besides $REL

# build_fixture <case-name> <current-branch> <helper-mode> <gh-mode>
#
#   $SCRATCH/<case>/origin.git   bare remote, default branch main
#   $SCRATCH/<case>/repo         <this-repo>: main and feature/topic at one tip,
#                                origin/HEAD -> origin/main, checked out on
#                                <current-branch>, an updater at
#                                $TOOL_ROOT/scripts/resync-installed.sh, and a
#                                pre-existing dirty README.md that the update
#                                commit must never absorb
#   $SCRATCH/<case>/source       <source>: a clone the recipe's `git pull` accepts
#   $SCRATCH/<case>/bin/gh       a stub gh — the real one is never reached
#   $SCRATCH/<case>/bin/loom-daemon
#                                an inert stub for the real helpers' daemon
#                                lookups (LOOM_DAEMON_SELF_BIN): exit 2 to
#                                everything, logging to daemon.log
#
#   helper-mode  none    no .loom/scripts/worktree.sh (the ad hoc fallback arm)
#                ok      stub creates a PREFIXED worktree and reports it as JSON
#                fail    stub exits 1 with a failure document
#                nopath  stub exits 0, but its document has no worktreePath
#                stray   stub exits 0 with a worktreePath that exists but is
#                        not a checkout root (a directory inside <this-repo>)
#                real    this repo's own installed .loom/scripts/worktree.sh
#                        (+ lib/), run with the daemon stub
#   gh-mode      open    the rules query answers "no rules" (unprotected)
#                closed the query fails (the recipe fails closed: protected)
build_fixture() {
    local cur="$2" helper="$3" gh_mode="$4"
    local updater="$UPDATER" tool_root="$TOOL_ROOT" occupied="$OCCUPIED" linked="$THIS_REPO_LINKED" updater_mode="$UPDATER_MODE" noop="$UPDATER_NOOP" creates="$UPDATER_CREATES"
    local main
    CASE_DIR="$SCRATCH/$1"
    ORIGIN="$CASE_DIR/origin.git"
    REPO="$CASE_DIR/repo"
    SRC="$CASE_DIR/source"
    REL="$tool_root/VERSION"             # the stub updater's footprint, repo-relative
    mkdir -p "$CASE_DIR/bin"

    git_fixture_scrub_env
    git_fixture_init "$ORIGIN" --bare -b main
    # <this-repo> is either the primary checkout itself, or a linked worktree of
    # a primary at $CASE_DIR/primary (the `linked` knob: the shape an operator
    # standing in .loom/worktrees/issue-N is in).
    if [[ "$linked" = 1 ]]; then main="$CASE_DIR/primary"; else main="$REPO"; fi
    git_fixture_init "$main" -b main
    identify "$main"
    git -C "$main" remote add origin "$ORIGIN"
    printf '.loom/worktrees/\n.loom/loom-source-path\n' > "$main/.gitignore"
    printf 'consumer\n' > "$main/README.md"
    # A Loom-managed repo, whatever the tool under test: the fallback arm puts
    # its worktree under <this-repo>/.loom/worktrees only when .loom/ exists.
    mkdir -p "$main/.loom"

    # The tool's own updater. The real resync rows resolve their target from
    # cwd, so the checkout the updater runs in IS the checkout that gets updated.
    mkdir -p "$main/$tool_root/scripts"
    printf '1.0.0\n' > "$main/$REL"
    if [[ "$helper" = real || "$updater" = real ]]; then
        # The lib/ the real helpers source. Copied once: `cp -R lib dest/` with
        # dest/lib already present would nest a second copy inside it.
        mkdir -p "$main/.loom/scripts"
        cp -R "$REAL_LOOM_SCRIPTS/lib" "$main/.loom/scripts/"
    fi
    if [[ "$updater" = real ]]; then
        install_real_resync "$main"
    else
        write_stub_updater "$main/$tool_root/scripts/resync-installed.sh" "$updater_mode" "$REL" "$noop" "$creates"
    fi

    if [[ "$helper" = real ]]; then
        # The repo's own installed helper — what a consumer carries. Its daemon
        # lookups resolve through LOOM_DAEMON_SELF_BIN (hermetic_env), so none
        # of them reaches a daemon, a lease or the forge.
        cp "$REAL_LOOM_SCRIPTS/worktree.sh" "$main/.loom/scripts/"
        chmod +x "$main/.loom/scripts/worktree.sh"
    elif [[ "$helper" != none ]]; then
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
        } > "$main/.loom/scripts/worktree.sh"
        chmod +x "$main/.loom/scripts/worktree.sh"
    fi

    git -C "$main" add -A
    git -C "$main" commit -qm "consumer base"
    git -C "$main" push -q -u origin main
    git -C "$main" remote set-head origin main
    MAIN_TIP="$(git -C "$main" rev-parse main)"
    git -C "$main" checkout -q -b feature/topic
    FEATURE_TIP="$(git -C "$main" rev-parse feature/topic)"
    if [[ "$linked" = 1 ]]; then
        git -C "$main" checkout -q -b idle
        git -C "$main" worktree add -q "$REPO" "$cur"
    else
        git -C "$main" checkout -q "$cur"
    fi
    # Pre-existing dirt: never part of the update commit.
    printf 'consumer\nlocal note\n' > "$REPO/README.md"
    OCCUPIED_TIP=""
    if [[ -n "$occupied" ]]; then
        # An occupied issue worktree, as a Builder mid-issue leaves it: the
        # directory worktree.sh keys on the issue number, on the issue's branch.
        git -C "$main" worktree add -q -b "$occupied" "$REPO/.loom/worktrees/issue-$ISSUE_N" origin/main
        OCCUPIED_TIP="$(git -C "$REPO/.loom/worktrees/issue-$ISSUE_N" rev-parse HEAD)"
    fi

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

    {
        echo '#!/usr/bin/env bash'
        echo '# Inert loom-daemon for the REAL .loom/scripts helpers (repo#1611): exit 2,'
        echo '# nothing on stdout — what a daemon too old for a subcommand returns, which'
        echo '# every call site treats as "skip / fail open". Never reaches a forge or lease.'
        echo 'printf "%s\n" "$*" >> "${STUB_LOG:-/dev/null}"'
        echo 'exit 2'
    } > "$CASE_DIR/bin/loom-daemon"
    chmod +x "$CASE_DIR/bin/loom-daemon"
    : > "$CASE_DIR/daemon.log"

    TOOL="$TOOL_CASE"
    MSG="chore(tooling): update $TOOL 1.0.0→$NEW"
    TOOL_BRANCH="tooling/update-$TOOL-$NEW"      # the fallback arm creates this literal name
    MANAGED_BRANCH="feature/$TOOL_BRANCH"        # worktree.sh's feature/ prefix yields this
    FALLBACK_WT_REL=".loom/worktrees/tooling-update-$TOOL-$NEW"
    MANAGED_WT_REL=".loom/worktrees/consumer-9f2c/issue-$ISSUE_N"   # a PREFIXED helper path
    REAL_WT_REL=".loom/worktrees/issue-$ISSUE_N"                    # the real helper's default path

    compose_landing
    # The per-case knobs are read once, above; reset them so the next case
    # starts from the defaults whether or not it sets any.
    TOOL_CASE=demo; TOOL_ROOT=".loom"; UPDATER=stub; OCCUPIED=""; THIS_REPO_LINKED=0; UPDATER_MODE=loom; UPDATER_NOOP=0; UPDATER_CREATES=""
}

# write_stub_updater <path> <mode> <rel> — a stand-in for a C7
# resync-installed.sh modelling exactly the two behaviors the recipe depends
# on for its two rows:
#   loom        Loom-shaped: the target resolves against the PRIMARY checkout
#               (git rev-parse --git-common-dir), so from a linked worktree it
#               REFUSES (exit 1) unless given --output <dir> or --allow-worktree.
#               --output <dir> (which must not exist) is a disposable detached
#               worktree based on the invoking checkout's HEAD that the update
#               is written into instead; --dry-run --output creates and removes
#               it. --allow-worktree writes the PRIMARY checkout — the hazard
#               the recipe must never reach for.
#   repo-skills Repo-Skills-shaped: the target is the git top level of cwd;
#               writes land in the worktree it stands in. No refusal, no --output.
#               Its dry-run spells the overwrite `would sync`, as the real
#               script does (repo#1619); the loom shape's is `would update`.
#   <noop>=1    the loom-shaped stub reports nothing to update and writes
#               nothing (an already-current tool), staged or not.
#   <creates>   a repo-relative path the apply creates in addition — new
#               installer output, untracked until the landing stages it.
write_stub_updater() {
    local path="$1" mode="$2" rel="$3" noop="${4:-0}" creates="${5:-}"
    {
        printf '%s\n' '#!/usr/bin/env bash'
        printf 'UPDATER_LOG=%q\nMODE=%q\nREL=%q\nNOOP=%q\nCREATES=%q\n' "$CASE_DIR/updater.log" "$mode" "$rel" "$noop" "$creates"
        cat <<'UPDATER'
printf '%s\t%s\n' "$PWD" "$*" >> "$UPDATER_LOG"
DRY=0; OUT=""; ALLOW=0
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY=1 ;;
        --output) OUT="${2:-}"; shift ;;
        --allow-worktree) ALLOW=1 ;;
    esac
    shift
done
TOP="$(git rev-parse --show-toplevel)"
if [ "$MODE" = loom ]; then
    COMMON="$(cd "$(git rev-parse --git-common-dir)" && pwd -P)"
    PRIMARY="${COMMON%/.git}"
    if [ "$(cd "$TOP" && pwd -P)" != "$PRIMARY" ]; then
        if [ -n "$OUT" ]; then
            [ ! -e "$OUT" ] || { echo "ERROR: --output directory already exists: $OUT" >&2; exit 1; }
            git -C "$PRIMARY" worktree add --detach -q "$OUT" "$(git rev-parse HEAD)" || exit 1
            TOP="$OUT"
            if [ "$DRY" = 1 ]; then
                [ "$NOOP" = 1 ] || echo "  would update $REL"
                git -C "$PRIMARY" worktree remove --force "$OUT"
                [ "$NOOP" = 1 ] && exit 0
                exit 2
            fi
        elif [ "$ALLOW" = 1 ]; then
            echo "WARN: writing the MAIN checkout (--allow-worktree)" >&2
            TOP="$PRIMARY"
        else
            echo "ERROR: Refusing to run: invoked from a linked git worktree." >&2
            exit 1
        fi
    fi
fi
if [ "$DRY" = 1 ]; then
    [ "$NOOP" = 1 ] && exit 0
    VERB=update; [ "$MODE" = repo-skills ] && VERB=sync
    echo "  would $VERB $REL"; exit 2
fi
[ "$NOOP" = 1 ] && exit 0
echo "2.0.0" > "$TOP/$REL"
if [ -n "$CREATES" ]; then
    mkdir -p "$TOP/$(dirname "$CREATES")"
    echo "new output" > "$TOP/$CREATES"
fi
UPDATER
    } > "$path"
    chmod +x "$path"
}

# install_real_resync <primary> — this repo's own installed Loom
# resync-installed.sh (with the lib/ it sources) as <this-repo>'s updater, a
# stand-in Loom source clone for it to sync FROM, and the gitignored
# .loom/loom-source-path sidecar that points the real script at that clone.
# Drift the real script will report: scripts/payload.sh (installed v1, source
# v2 — `would update`) and scripts/new.sh (`would create`).
#
# The real script is installed unmodified beside its lib/ as
# resync-installed.real.sh (it finds lib/ relative to its own directory), and
# the C7 entry point is a two-line wrapper that records the invocation — cwd
# and arguments, the same updater.log the stub writes — and execs it. That is
# the only seam: the test can assert how the RECIPE invoked the real script.
install_real_resync() {
    local main="$1" src="$CASE_DIR/loom-source"
    cp "$REAL_LOOM_SCRIPTS/resync-installed.sh" "$main/.loom/scripts/resync-installed.real.sh"
    {
        printf '%s\n' '#!/usr/bin/env bash'
        printf 'UPDATER_LOG=%q\n' "$CASE_DIR/updater.log"
        cat <<'WRAPPER'
printf '%s\t%s\n' "$PWD" "$*" >> "$UPDATER_LOG"
exec bash "$(dirname "${BASH_SOURCE[0]}")/resync-installed.real.sh" "$@"
WRAPPER
    } > "$main/.loom/scripts/resync-installed.sh"
    chmod +x "$main/.loom/scripts/resync-installed.sh"
    printf 'payload v1\n' > "$main/.loom/scripts/payload.sh"

    git_fixture_init "$src" -b main
    identify "$src"
    mkdir -p "$src/defaults/scripts/lib"
    printf '{"name": "loom", "version": "1.1.0"}\n' > "$src/package.json"
    printf 'payload v1\n' > "$src/defaults/scripts/payload.sh"
    git -C "$src" add -A
    git -C "$src" commit -qm "chore: install Loom v1.0.0"
    printf 'payload v1\npayload v2 addition\n' > "$src/defaults/scripts/payload.sh"
    printf 'new in v2\n' > "$src/defaults/scripts/new.sh"
    git -C "$src" add -A
    git -C "$src" commit -qm "chore: payload v1.1.0"
    # The real script reads the sidecar from the PRIMARY checkout's .loom/.
    mkdir -p "$main/.loom"
    printf '%s\n' "$src" > "$main/.loom/loom-source-path"
}

# repo_skills_install <source> <target> — a copy-mode install of this repo's
# own installable surfaces, as a consumer carries them (the fixture shape of
# commands/repo/tests/test-resync-installed.sh): <source> is a committed clone
# of those surfaces, <target> the consumer repo install.sh writes into, with
# HOME redirected so nothing reaches the developer's own. The installed
# resync-installed.sh then resolves <source> through the sidecar install.sh
# records — no --source needed, exactly as the recipe's bare RESYNC row runs it.
repo_skills_install() {
    local src="$1" tgt="$2"
    mkdir -p "$src/lib" "$src/skills/repo" "$src/commands/repo" "$src/hooks/repo" "$src/scripts/repo" "$tgt" "$CASE_DIR/home"
    cp "$REPO_ROOT/install.sh" "$REPO_ROOT/uninstall.sh" "$REPO_ROOT/VERSION" "$src/"
    cp "$REPO_ROOT"/lib/*.sh "$src/lib/"
    cp "$REPO_ROOT/skills/repo/SKILL.md" "$src/skills/repo/"
    cp -R "$REPO_ROOT/skills/repo/references" "$src/skills/repo/"
    cp "$REPO_ROOT"/commands/repo/*.md "$src/commands/repo/"
    cp "$REPO_ROOT"/hooks/repo/*.sh "$src/hooks/repo/"
    cp "$REPO_ROOT"/scripts/repo/*.sh "$REPO_ROOT"/scripts/repo/*.py "$src/scripts/repo/"
    chmod +x "$src/install.sh" "$src/uninstall.sh" "$src"/scripts/repo/*.sh "$src"/scripts/repo/*.py
    git_fixture_init "$src"
    git -C "$src" add -A >/dev/null 2>&1
    git -C "$src" -c user.email=test@example.invalid -c user.name="Update Tools Landing Test" commit -qm "fixture"
    git_fixture_init "$tgt"
    identify "$tgt"
    ( cd "$tgt" && HOME="$CASE_DIR/home" bash "$src/install.sh" -y "$tgt" ) >/dev/null 2>&1
}

# run_localmod <checkout> <resync-script> — only the lifted local-modification
# block, run in <checkout> with $RESYNC bound to <resync-script>, exactly as
# the recipe binds it for a bare (non-staged) row. Fills RUN_RC and RUN_OUT;
# the dry-run transcript and the flagged set are the recipe's own two files
# under $CASE_DIR.
run_localmod() {
    {
        printf 'LAND=%q\n' "$1"
        printf 'RESYNC=(%q)\n' "$2"
        subst "$LIFT_LOCALMOD"
        printf '%s\n' 'echo "LOCALMOD_END"'
    } > "$CASE_DIR/localmod.sh"
    RUN_OUT="$(cd "$1" && hermetic_env bash "$CASE_DIR/localmod.sh" 2>&1)"
    RUN_RC=$?
}

# hermetic_env <cmd...> — run with the environment the real helpers need to be
# hermetic: a Loom session's worktree-root, project-root and claim overrides
# removed, the host-level config tier disabled (an explicit empty
# LOOM_CONFIG_DEFAULTS_FILE — a fleet host's defaults.json could otherwise
# relocate the fixture's worktree root), and every daemon lookup
# (LOOM_DAEMON_SELF_BIN, PATH) pointed at the inert stub.
hermetic_env() {
    env -u LOOM_WORKTREE_ROOT -u LOOM_SWEEP_CLAIM_OWNED -u LOOM_SWEEP_LEASE_RENEW_DISPATCHED \
        -u LOOM_DAEMON_BIN -u LOOM_TOOLS_BIN -u LOOM_PROJECT_ROOT \
        LOOM_CONFIG_DEFAULTS_FILE= \
        LOOM_DAEMON_SELF_BIN="$CASE_DIR/bin/loom-daemon" STUB_LOG="$CASE_DIR/daemon.log" \
        PATH="$CASE_DIR/bin:$PATH" "$@"
}

# run_landing <force> <issue> <no-commit> -> runs landing.sh inside <this-repo>
# with the flag variables the recipe documents, and fills RUN_RC, RUN_OUT,
# REACHED_END, OUT_LAND, OUT_BRANCH, OUT_SHAPE and OUT_APPLY for the assertions.
run_landing() {
    RUN_OUT="$(
        cd "$REPO" || exit 99
        hermetic_env FORCE_BRANCH="$1" ISSUE_NUMBER="$2" NO_COMMIT="$3" LOOM_FORGE_TYPE=github \
            bash "$CASE_DIR/landing.sh" 2>&1
    )"
    RUN_RC=$?
    # The staging worktree's path is private to the invocation (mktemp -d):
    # the updater logged it as the --output argument of its most recent run.
    STAGE="$(stage_path)"
    REACHED_END=0
    [[ "$RUN_OUT" == *"LANDING_END"* ]] && REACHED_END=1
    OUT_LAND="$(printf '%s\n' "$RUN_OUT" | sed -n 's/^LAND=//p')"
    OUT_BRANCH="$(printf '%s\n' "$RUN_OUT" | sed -n 's/^BRANCH=//p')"
    OUT_SHAPE="$(printf '%s\n' "$RUN_OUT" | sed -n 's/^LAND_SHAPE=//p')"
    OUT_APPLY="$(printf '%s\n' "$RUN_OUT" | sed -n 's/^APPLY=//p')"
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
# updater_cwds -> the distinct checkouts the updater ran in
updater_cwds() { cut -f1 "$CASE_DIR/updater.log" 2>/dev/null | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//'; }
# updater_arg <n> -> the arguments of the updater's n-th run
updater_arg() { sed -n "${1}p" "$CASE_DIR/updater.log" 2>/dev/null | cut -f2; }
# stage_path -> the --output path of the updater's most recent run, i.e. this
# invocation's staging worktree; "" when the run staged nothing.
stage_path() { sed -n '$s/.*--output \([^ ]*\).*/\1/p' "$CASE_DIR/updater.log" 2>/dev/null; }
updater_runs() { if [ -f "$CASE_DIR/updater.log" ]; then wc -l < "$CASE_DIR/updater.log" | tr -d ' '; else echo 0; fi; }
# would_update -> the set the recipe's local-modification check captured
would_update() { tr '\n' ' ' < "$CASE_DIR/update-tools-would-update.txt" 2>/dev/null | sed 's/ $//'; }

# assert_stopped_before_update <label> [expected-heads] [expected-worktrees]
assert_stopped_before_update() {  # <label>
    assert_eq "$1: the recipe stops with a non-zero status" "non-zero" "$(rc_class)"
    assert_eq "$1: nothing after the checkout selection ran" "0" "$REACHED_END"
    assert_matches "$1: the stop says why, and that it precedes the update" "$RUN_OUT" 'ERROR: .*stopping before any update'
    assert_eq "$1: the updater never ran — not even the preview" "" "$(updater_cwds)"
    assert_eq "$1: no commit landed anywhere" "${2:-feature/topic main}" "$(heads)"
    assert_eq "$1: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
    assert_eq "$1: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
    assert_eq "$1: no worktree was created" "${3:-1}" "$(n_worktrees)"
    assert_eq "$1: <this-repo>'s working tree is untouched" "1.0.0" "$(cat "$REPO/$REL")"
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
assert_contains "…and the lookup's answer is verified against the only two tooling names (repo#1611)" "$LIFT_SELECT" \
    '[ "$BRANCH" != "$WANT_BRANCH" ] && [ "$BRANCH" != "feature/$WANT_BRANCH" ]; then'
assert_contains "the selection block binds \$APPLY once, for every later block" "$LIFT_SELECT" 'APPLY="$LAND"'
assert_matches "the resync-staging block was lifted" "$LIFT_STAGE" 'RESYNC\+=\("--output"'
assert_contains "the staging block keys on the tooling shape AND Loom's tool root — Repo Skills' row never stages" "$LIFT_STAGE" \
    '[ "$LAND_SHAPE" = "tooling" ] && [ "<tool-root>" = .loom ]; then'
assert_matches "the staging block reserves a private parent per invocation (repo#1614) — never a fixed --output path" "$LIFT_STAGE" \
    'STAGING_ROOT="\$\(mktemp -d /tmp/update-tools-loom-XXXXXXXX\)"'
assert_contains "…whose failure stops the run" "$LIFT_STAGE" 'could not reserve a Loom staging directory'
assert_contains "the staging block rebinds \$APPLY to a worktree under that parent — absent, as --output requires" "$LIFT_STAGE" 'APPLY="$STAGING_ROOT/worktree"'
assert_contains "…and passes it quoted, as one argument" "$LIFT_STAGE" 'RESYNC+=("--output" "$APPLY")'
assert_not_contains "the staging block no longer names the fixed path every invocation used to share" "$LIFT_STAGE" '/tmp/update-tools-loom-staging'
assert_matches "the preview block was lifted" "$LIFT_PREVIEW" '"\$\{RESYNC\[@\]\}" --dry-run[[:space:]]+# preview drift'
assert_not_contains "the preview block invokes the resync through \$RESYNC, never the script path directly (repo#1611)" \
    "$LIFT_PREVIEW" 'resync-installed.sh" --dry-run'
assert_contains "the preview block enters the landing checkout before the cwd-based resync rows" "$LIFT_PREVIEW" 'cd "$LAND"'
assert_matches "the local-modification block was lifted" "$LIFT_LOCALMOD" '"\$\{RESYNC\[@\]\}" --dry-run \) > /tmp/update-tools-dryrun\.txt 2>&1; rc=\$\?'
assert_contains "…and it runs the SAME resync the preview ran" "$LIFT_LOCALMOD" '"${RESYNC[@]}" --dry-run'
assert_contains "…accepts in-sync and drift as the only two answers" "$LIFT_LOCALMOD" '0|2) ;;'
assert_matches "…and stops on anything else instead of filtering an empty set" "$LIFT_LOCALMOD" 'ERROR: the resync --dry-run exited \$rc'
assert_contains "the filter selects both tools' overwrite records — Loom's \`would update\` and Repo Skills' \`would sync\` (repo#1619)" \
    "$LIFT_LOCALMOD" 's/^[[:space:]]*would (update|sync)[[:space:]]+([^[:space:]]+).*/\2/p'
assert_contains "…as the record's first whitespace-delimited field, so a parenthesised detail never enters the set" \
    "$LIFT_LOCALMOD" '([^[:space:]]+).*/\2/p'
assert_contains "…and it drops the pointer blocks' version-token restamp, which preserves the rest of the file and has no source path for step 2 to diff" \
    "$LIFT_LOCALMOD" 'would sync[[:space:]]+(CLAUDE|AGENTS)\.md([[:space:]]|$)/d'
assert_not_contains "the filter is no longer \`would update\` alone — Repo Skills never prints it, so that set was always empty (repo#1619)" \
    "$LIFT_LOCALMOD" 's/^[[:space:]]*would update[[:space:]]*//p'
assert_matches "the separate apply block was lifted" "$LIFT_APPLY" '"\$\{RESYNC\[@\]\}"[[:space:]]+# apply'
assert_contains "the apply block checks the staged resync's exit status (repo#1614)" "$LIFT_APPLY" 'rc=0; "${RESYNC[@]}" || rc=$?'
assert_contains "…letting only a complete apply (0, or 75's non-essential check) through" "$LIFT_APPLY" '0|75) ;;'
assert_matches "…and stopping on anything else, before step 5 stages a partial update" "$LIFT_APPLY" 'ERROR: the staged resync exited \$rc'
assert_matches "the pre-update snapshot block was lifted" "$LIFT_PRE" 'git -C "\$LAND" status --porcelain.*update-tools-pre.txt'
assert_contains "…for a direct update only — Loom's staged form has no pre-list to subtract (repo#1614)" "$LIFT_PRE" 'if [ "$APPLY" = "$LAND" ]; then'
assert_matches "the post-update snapshot block was lifted — in \$APPLY, the checkout the updater wrote into" "$LIFT_POST" \
    'git -C "\$APPLY" status --porcelain.*update-tools-post.txt'
assert_contains "…and stages there too" "$LIFT_POST" 'git -C "$APPLY" add --'
assert_contains "a staged update's footprint is the staging checkout's own status — nothing subtracted (repo#1614)" "$LIFT_POST" \
    'if [ "$APPLY" != "$LAND" ]; then'
assert_contains "…written straight into the changed list, the file every later block reads" "$LIFT_POST" \
    "git -C \"\$APPLY\" status --porcelain --untracked-files=all | sed 's/^...//' | sort > /tmp/update-tools-changed.txt"
assert_eq "every footprint snapshot lists untracked files explicitly — a bare status obeys status.showUntrackedFiles=no and drops a new file (repo#1616)" "3" \
    "$(grep -c -- 'status --porcelain --untracked-files=all | sed' <<< "$LIFT_PRE$LIFT_POST")"
assert_eq "…so the post − pre subtraction is the direct branch's alone, and appears once" "1" "$(grep -c 'comm -13 ' <<< "$LIFT_POST")"
assert_eq "…and the staged branch, before the else, subtracts nothing" "0" \
    "$(sed '/^[[:space:]]*else$/,$d' <<< "$LIFT_POST" | grep -c 'comm -13' || true)"
assert_eq "…while the direct branch keeps post − pre verbatim" "1" \
    "$(sed -n '/^[[:space:]]*else$/,$p' <<< "$LIFT_POST" | grep -c 'comm -13 /tmp/update-tools-pre.txt /tmp/update-tools-post.txt > /tmp/update-tools-changed.txt' || true)"
assert_contains "a failed staging stops the run (repo#1614)" "$LIFT_POST" '|| { echo "ERROR: could not stage'
assert_matches "the default-shape commit block was lifted" "$LIFT_DEFAULT" '"\$LAND_SHAPE" = "default"'
assert_matches "the feature-shape commit block was lifted" "$LIFT_FEATURE" '"\$LAND_SHAPE" = "feature"'
assert_matches "the tooling-shape commit block was lifted" "$LIFT_TOOLING" '"\$LAND_SHAPE" = "tooling"'
assert_matches "…it commits in \$APPLY, not blindly in \$LAND" "$LIFT_TOOLING" 'git -C "\$APPLY" commit -m "\$MSG"'
assert_contains "…and a refused commit stops the run instead of being stepped over (repo#1614)" "$LIFT_TOOLING" \
    '|| { echo "ERROR: the commit was refused.'
assert_contains "…and brings a staged commit onto the tooling branch by fast-forward — with no autostash and no overwrite of ignored files, which merge.autoStash and git's default each let step over a local overlap (repo#1616)" "$LIFT_TOOLING" \
    'merge --ff-only --no-autostash --no-overwrite-ignore "$(git -C "$APPLY" rev-parse HEAD)"'
assert_contains "…before dropping the staging worktree" "$LIFT_TOOLING" 'worktree remove "$APPLY"'
assert_eq "…and both removals restore git's own untracked-file check, which status.showUntrackedFiles=no turns off (repo#1616)" "2" \
    "$(grep -c -- '-c status.showUntrackedFiles=normal worktree remove "\$APPLY"' <<< "$LIFT_TOOLING")"
assert_eq "…with a plain remove — never --force, which discards uncommitted changes (repo#1614)" "" \
    "$(grep -nE -- 'worktree remove[[:space:]]+(-f|--force)([[:space:]]|$)' <<< "$LIFT_TOOLING" || true)"
assert_contains "a no-op lands nothing and says so (repo#1614): keyed on the empty changed list" "$LIFT_TOOLING" \
    'if [ ! -s /tmp/update-tools-changed.txt ]; then'
noop_branch=no
[[ "$LIFT_TOOLING" =~ echo\ \"already\ current[^\"]*\"$'\n'[[:space:]]*else$'\n' ]] && noop_branch=yes
assert_eq "…its report closes the no-op branch, immediately followed by the committing one" "yes" "$noop_branch"
landed_after_fi=no
[[ "$LIFT_TOOLING" =~ fi$'\n'[[:space:]]+echo\ \"Landed\ on ]] && landed_after_fi=yes
assert_eq "…so 'Landed on' sits inside the committing branch, past its closing fi — never after the no-op report" "yes" "$landed_after_fi"
for lift in LIFT_DETECT LIFT_SELECT LIFT_STAGE LIFT_PREVIEW LIFT_LOCALMOD LIFT_APPLY LIFT_PRE LIFT_POST LIFT_DEFAULT LIFT_FEATURE LIFT_TOOLING; do
    # As an ARGUMENT (quoted, in an array, line-continued, or last on the line) —
    # the prose may name the flag to say it is never used.
    assert_eq "no lifted block passes --allow-worktree to the resync ($lift): it writes the primary checkout" "" \
        "$(grep -nE -- '--allow-worktree(["[:space:]]*\)|"|\\|$)' <<< "${!lift}" || true)"
done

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
assert_eq "case 1: it touches only the installer's footprint" "$REL" "$(files_in_head_commit "$TOOL_BRANCH")"
assert_eq "case 1: feature/topic keeps its original tip — nothing landed there" "$FEATURE_TIP" "$(tip feature/topic)"
assert_eq "case 1: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_eq "case 1: the remote's main is untouched" "$MAIN_TIP" "$(git -C "$ORIGIN" rev-parse refs/heads/main)"
assert_eq "case 1: the tooling branch is the only branch added" "feature/topic main $TOOL_BRANCH" "$(heads)"
assert_eq "case 1: preview, local-modification check and apply all ran in the landing checkout — the one the commit landed in" \
    "$OUT_LAND" "$(updater_cwds)"
assert_eq "case 1: three resync runs: preview, flagged-set capture, apply" "3" "$(updater_runs)"
assert_eq "case 1: the preview is the dry-run, staged through --output — \$LAND is a linked worktree" \
    "--output $STAGE --dry-run" "$(updater_arg 1)"
assert_eq "case 1: the flagged-set capture re-runs the same staged dry-run" "$(updater_arg 1)" "$(updater_arg 2)"
assert_eq "case 1: the apply is the same command without --dry-run" "--output $STAGE" "$(updater_arg 3)"
assert_eq "case 1: \$APPLY followed the writes into the staging worktree" "$STAGE" "$OUT_APPLY"
assert_eq "case 1: the staged commit reached the tooling branch by fast-forward — its tip is the worktree's HEAD" \
    "$(git -C "$OUT_LAND" rev-parse HEAD)" "$(tip "$TOOL_BRANCH")"
assert_eq "case 1: the staging worktree was dropped once its commit was on the branch" "gone" "$([[ -e "$STAGE" ]] && echo present || echo gone)"
assert_eq "case 1: the flagged set was captured from the linked landing worktree — not an empty 'no local modifications'" \
    "$REL" "$(would_update)"
assert_eq "case 1: the update was NOT applied to <this-repo>'s working tree" "1.0.0" "$(cat "$REPO/$REL")"
assert_eq "case 1: nothing is staged in <this-repo>" "" "$(git -C "$REPO" diff --cached --name-only)"
assert_eq "case 1: exactly one worktree was created — and kept" "2" "$(n_worktrees)"
assert_eq "case 1: the worktree sits on the tooling branch" "$TOOL_BRANCH" "$(head_of "$OUT_LAND")"
assert_contains "case 1: the report names the branch and the forced reason" "$RUN_OUT" "Landed on '$TOOL_BRANCH' in $OUT_LAND instead of 'feature/topic' (--branch forced the branch + PR path (detection skipped))."

# ---------------------------------------------------------------------------
echo ""
echo "-- case 2: --branch with an issue number, helper returns a prefixed worktreePath -> lookup, preview, apply and commit all use it --"
# ---------------------------------------------------------------------------
build_fixture c2 feature/topic ok open
MANAGED_WT="$REPO/$MANAGED_WT_REL"
run_landing 1 "$ISSUE_N" 0
assert_eq "case 2: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 2: the landing blocks were all reached" "1" "$REACHED_END"
assert_eq "case 2: the landing shape is tooling" "tooling" "$OUT_SHAPE"
assert_eq "case 2: the landing checkout is the worktreePath the helper reported" "$MANAGED_WT" "$OUT_LAND"
assert_not_contains "case 2: …not the path reconstructed from the issue number" "$OUT_LAND" "/.loom/worktrees/issue-$ISSUE_N"
assert_eq "case 2: the branch lookup ran against the reported path and found the helper-prefixed branch" \
    "$MANAGED_BRANCH" "$OUT_BRANCH"
assert_eq "case 2: preview, flagged-set capture and apply all ran in the reported path" "$MANAGED_WT" "$(updater_cwds)"
assert_eq "case 2: the resync was staged — the reported path is a linked worktree" "--output $STAGE --dry-run" "$(updater_arg 1)"
assert_eq "case 2: exactly one commit landed on the helper-prefixed tooling branch" "1" "$(past_origin_main "$MANAGED_BRANCH")"
assert_eq "case 2: that commit is the update commit" "$MSG" "$(subject_of "$MANAGED_BRANCH")"
assert_eq "case 2: it touches only the installer's footprint" "$REL" "$(files_in_head_commit "$MANAGED_BRANCH")"
assert_eq "case 2: the commit is checked out in the reported worktree — the staged commit was fast-forwarded onto its branch" \
    "$MANAGED_BRANCH" "$(head_of "$MANAGED_WT")"
assert_eq "case 2: the staging worktree is gone" "gone" "$([[ -e "$STAGE" ]] && echo present || echo gone)"
assert_eq "case 2: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
assert_eq "case 2: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_eq "case 2: no literal tooling/* branch was created on the managed arm" "$MANAGED_BRANCH feature/topic main" "$(heads)"
assert_eq "case 2: the update was not applied to <this-repo>" "1.0.0" "$(cat "$REPO/$REL")"
assert_eq "case 2: exactly one worktree was created — and kept" "2" "$(n_worktrees)"
assert_eq "case 2: the flagged set was captured" "$REL" "$(would_update)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 3: helper fails -> stop before any update or commit --"
# ---------------------------------------------------------------------------
build_fixture c3 feature/topic fail open
run_landing 1 "$ISSUE_N" 0
assert_stopped_before_update "case 3"
assert_matches "case 3: the stop names the helper" "$RUN_OUT" 'ERROR: worktree\.sh could not prepare'

# ---------------------------------------------------------------------------
echo ""
echo "-- case 4: helper succeeds but reports no worktreePath -> stop before any update or commit --"
# ---------------------------------------------------------------------------
build_fixture c4 feature/topic nopath open
run_landing 1 "$ISSUE_N" 0
assert_stopped_before_update "case 4"
assert_matches "case 4: the stop names the unusable answer" "$RUN_OUT" 'ERROR: no usable tooling worktree'

# ---------------------------------------------------------------------------
echo ""
echo "-- case 5: helper reports an existing directory inside <this-repo> -> stop, never commit there --"
# ---------------------------------------------------------------------------
# `git -C` walks up out of a non-checkout directory, so the old shape would
# have resolved <this-repo> itself and committed on feature/topic.
build_fixture c5 feature/topic stray open
run_landing 1 "$ISSUE_N" 0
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
assert_eq "case 6: so is \$APPLY — no staging outside the tooling shape" "$REPO" "$OUT_APPLY"
assert_eq "case 6: one commit landed on feature/topic" "1" "$(past_origin_main feature/topic)"
assert_eq "case 6: that commit is the update commit" "$MSG" "$(subject_of feature/topic)"
assert_eq "case 6: it touches only the installer's footprint — the dirty README.md stayed out" \
    "$REL" "$(files_in_head_commit feature/topic)"
assert_eq "case 6: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_eq "case 6: no tooling branch was created" "feature/topic main" "$(heads)"
assert_eq "case 6: no worktree was created" "1" "$(n_worktrees)"
assert_eq "case 6: preview, flagged-set capture and apply ran in <this-repo>" "$REPO" "$(updater_cwds)"
assert_eq "case 6: the bare resync ran — --output is the tooling shape's form only" "--dry-run" "$(updater_arg 1)"
assert_eq "case 6: the flagged set was captured" "$REL" "$(would_update)"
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
assert_eq "case 7: preview, flagged-set capture and apply ran in the worktree" "$OUT_LAND" "$(updater_cwds)"
assert_eq "case 7: the update was not applied to <this-repo>" "1.0.0" "$(cat "$REPO/$REL")"
assert_eq "case 7: exactly one worktree was created — and kept" "2" "$(n_worktrees)"
assert_eq "case 7: the staging worktree is gone" "gone" "$([[ -e "$STAGE" ]] && echo present || echo gone)"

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
assert_eq "case 8: it touches only the installer's footprint" "$REL" "$(files_in_head_commit main)"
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
assert_eq "case 10: the bare resync ran — nothing is staged outside the tooling shape" "" "$(updater_arg 3)"
assert_eq "case 10: the working tree carries the update, uncommitted" "2.0.0" "$(cat "$REPO/$REL")"
assert_eq "case 10: nothing was committed anywhere" "feature/topic main" "$(heads)"
assert_eq "case 10: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
assert_eq "case 10: no worktree was created" "1" "$(n_worktrees)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 11 (repo#1611, real worktree.sh): --branch with an issue number whose worktree already exists on feature/issue-N -> stop, never commit there --"
# ---------------------------------------------------------------------------
# The real helper's "directory already exists" arm hands the occupied worktree
# back AS IS — on feature/issue-1034 — while its JSON names the REQUESTED
# branch. The recipe must read the branch the worktree is actually on, see it
# is no tooling branch, and stop before anything is previewed or applied.
# The updater is Repo-Skills-shaped on purpose: that row writes into whatever
# linked worktree it stands in, so it is the row on which the old recipe's
# mislanding — the update committed on the issue's own branch — is visible.
# (A Loom-shaped updater would refuse the linked worktree first and mask it.)
TOOL_CASE=repo-skills
TOOL_ROOT=.claude/skills/repo; UPDATER_MODE=repo-skills; OCCUPIED="feature/issue-$ISSUE_N"
build_fixture c11 feature/topic real open
OCC_WT="$REPO/$REAL_WT_REL"
run_landing 1 "$ISSUE_N" 0
assert_stopped_before_update "case 11" "feature/issue-$ISSUE_N feature/topic main" 2
assert_contains "case 11: the stop names the branch the worktree is actually on" "$RUN_OUT" \
    "ERROR: the worktree at '$OCC_WT' is on 'feature/issue-$ISSUE_N', not a tooling branch"
assert_contains "case 11: …and that the helper reused the issue worktree" "$RUN_OUT" "worktree.sh reused the existing issue-$ISSUE_N worktree"
assert_eq "case 11: the occupied worktree keeps its tip — feature/issue-N got no commit" "$OCCUPIED_TIP" "$(tip "feature/issue-$ISSUE_N")"
assert_eq "case 11: the occupied worktree's working tree is unchanged" "" "$(git -C "$OCC_WT" status --porcelain)"
assert_eq "case 11: no tooling branch exists — the helper created nothing, and neither did the recipe" \
    "absent" "$(past_origin_main "$TOOL_BRANCH")"
assert_contains "case 11: the real helper ran: its own reuse warning is in the transcript" "$RUN_OUT" "Worktree already exists at: $OCC_WT"
assert_eq "case 11: the real helper's daemon lookups all hit the stub — its reuse arm asked it about the worktree" \
    "yes" "$(grep -q '^worktree-existing --help' "$CASE_DIR/daemon.log" && echo yes || echo no)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 12 (repo#1611, real resync-installed.sh): in a linked worktree the bare dry-run refuses; staged through --output it completes --"
# ---------------------------------------------------------------------------
# The contract the recipe's staging block exists for, shown with the real
# script before the recipe runs: from a linked worktree, without --output, it
# exits 1 having written nothing; with --output, its dry-run exits 2 and leaves
# no staging worktree behind.
TOOL_CASE=loom
UPDATER=real
build_fixture c12 feature/topic real open
PROBE_WT="$CASE_DIR/probe-wt"
git -C "$REPO" worktree add -q -b probe/topic "$PROBE_WT" feature/topic
RESYNC="$PROBE_WT/.loom/scripts/resync-installed.sh"
PROBE_OUT="$(cd "$PROBE_WT" && hermetic_env bash "$RESYNC" --dry-run 2>&1)"; PROBE_RC=$?
assert_eq "case 12: bare --dry-run from a linked worktree: the real resync exits 1" "1" "$PROBE_RC"
assert_contains "case 12: …saying why" "$PROBE_OUT" "Refusing to run: invoked from a linked git worktree."
assert_eq "case 12: …and writes nothing: the primary checkout's installed copy is still v1" "payload v1" "$(cat "$REPO/.loom/scripts/payload.sh")"
PROBE_STAGE="$CASE_DIR/probe-staging"
PROBE_OUT="$(cd "$PROBE_WT" && hermetic_env bash "$RESYNC" --dry-run --output "$PROBE_STAGE" 2>&1)"; PROBE_RC=$?
assert_matches "case 12: --dry-run --output from the same worktree completes: exit 0 or 2, never the refusal" "[02]" "$PROBE_RC"
assert_not_contains "case 12: …without a word of refusal" "$PROBE_OUT" "Refusing to run"
assert_contains "case 12: …reporting the drift" "$PROBE_OUT" "would update scripts/payload.sh"
assert_eq "case 12: the preview's staging worktree is removed again — a preview leaves no residue" "gone" "$([[ -e "$PROBE_STAGE" ]] && echo present || echo gone)"
assert_eq "case 12: the primary checkout's working tree is untouched by the staged preview" " M README.md" "$(git -C "$REPO" status --porcelain)"
git -C "$REPO" worktree remove --force "$PROBE_WT"
git -C "$REPO" branch -D probe/topic >/dev/null

# …and the recipe itself, end to end, on the same fixture: the real helper
# creates the tooling worktree, the real resync stages into it through
# --output, and the staged commit is what lands on the tooling branch.
: > "$CASE_DIR/updater.log"   # the probes above logged too; count the recipe's runs only
run_landing 1 "$ISSUE_N" 0
REAL_WT="$REPO/$REAL_WT_REL"
assert_eq "case 12: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 12: the landing blocks were all reached" "1" "$REACHED_END"
assert_eq "case 12: the landing shape is tooling" "tooling" "$OUT_SHAPE"
assert_eq "case 12: the real helper created the tooling worktree at its default path" "$REAL_WT" "$OUT_LAND"
assert_eq "case 12: on the feature/-prefixed tooling branch" "$MANAGED_BRANCH" "$OUT_BRANCH"
assert_eq "case 12: the resync was invoked through --output — the shape's staged form" "--output $STAGE --dry-run" "$(updater_arg 1)"
assert_eq "case 12: three real resync runs: preview, flagged-set capture, apply" "3" "$(updater_runs)"
assert_eq "case 12: all from the landing checkout" "$REAL_WT" "$(updater_cwds)"
assert_eq "case 12: \$APPLY was the staging worktree" "$STAGE" "$OUT_APPLY"
assert_eq "case 12: the flagged set is what the drift implies — captured from a linked landing worktree, not empty" \
    "scripts/payload.sh" "$(would_update)"
assert_eq "case 12: exactly one commit landed on the tooling branch" "1" "$(past_origin_main "$MANAGED_BRANCH")"
assert_eq "case 12: that commit is the update commit" "$MSG" "$(subject_of "$MANAGED_BRANCH")"
assert_contains "case 12: it carries the resync's staged result — the file the dry-run said it would update" \
    " $(files_in_head_commit "$MANAGED_BRANCH") " " .loom/scripts/payload.sh "
assert_eq "case 12: …with the source's content" "payload v1
payload v2 addition" "$(git -C "$REAL_WT" show "$MANAGED_BRANCH:.loom/scripts/payload.sh")"
assert_eq "case 12: the commit holds exactly the paths the footprint isolation staged in \$APPLY — no more, no less" \
    "$(LC_ALL=C sort "$CASE_DIR/update-tools-changed.txt" | tr '\n' ' ' | sed 's/ $//')" \
    "$(git -C "$REAL_WT" show --name-only --format= "$MANAGED_BRANCH" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
assert_eq "case 12: the commit is checked out in the tooling worktree — the staged commit was fast-forwarded onto its branch" \
    "$(git -C "$REAL_WT" rev-parse HEAD)" "$(tip "$MANAGED_BRANCH")"
assert_eq "case 12: the staging worktree was dropped" "gone" "$([[ -e "$STAGE" ]] && echo present || echo gone)"
assert_eq "case 12: …and the private parent directory reserved for it (repo#1614)" "gone" "$([[ -e "$(dirname "$STAGE")" ]] && echo present || echo gone)"
assert_matches "case 12: the staging path is this invocation's own, never the fixed name every run used to share" \
    "$STAGE" "/update-tools-loom-[A-Za-z0-9]{8}/worktree\$"
assert_not_contains "case 12: …which is not the old shared name" "$STAGE" "/update-tools-loom-staging"
assert_eq "case 12: the primary checkout is left unmodified — its working tree carries only the pre-existing dirt" \
    " M README.md" "$(git -C "$REPO" status --porcelain)"
assert_eq "case 12: …its installed copy was not written" "payload v1" "$(cat "$REPO/.loom/scripts/payload.sh")"
assert_eq "case 12: …and nothing of it is staged" "" "$(git -C "$REPO" diff --cached --name-only)"
assert_eq "case 12: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
assert_eq "case 12: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_eq "case 12: the remote's main is untouched — nothing was pushed" "$MAIN_TIP" "$(git -C "$ORIGIN" rev-parse refs/heads/main)"
assert_eq "case 12: exactly the tooling worktree was created — and kept" "2" "$(n_worktrees)"
assert_contains "case 12: the report names the branch and the forced reason" "$RUN_OUT" "Landed on '$MANAGED_BRANCH' in $REAL_WT instead of"

# ---------------------------------------------------------------------------
echo ""
echo "-- staged resync under failure and concurrency (repo#1614, real resync-installed.sh): refused commit, overlapping local edit, unrelated dirt, a pending first invocation, a dirtied staging worktree, a no-op -- and the same under status.showUntrackedFiles=no, an ignored local file and merge.autoStash (repo#1616) --"
# ---------------------------------------------------------------------------
# One fixture shape for all of them: the tooling worktree already exists on the
# tooling branch (worktree.sh hands it back as is), so a scenario can dirty it
# before the run. A failing run must exit non-zero WITHOUT "Landed on", leave
# the tooling branch tip alone (unless the stop says the update did land), and
# keep the staging worktree — with its index (commit refused), its commit
# (fast-forward refused) or an uncommitted file (remove refused) — naming its
# path. $STAGE is this run's staging path, read back from the updater log; a
# first invocation's is captured from the same log before the second run
# starts.
for scenario in rejected overlap ignored-overlap autostash-overlap untracked-hidden \
    unrelated collision dirty-cleanup hidden-cleanup noop prestaged; do
    TOOL_CASE=loom
    OCCUPIED="feature/tooling/update-$TOOL_CASE-$NEW"
    case "$scenario" in
        noop) UPDATER=stub; UPDATER_MODE=loom; UPDATER_NOOP=1 ;;
        *) UPDATER=real ;;
    esac
    build_fixture "$scenario" feature/topic real open
    wt="$REPO/.loom/worktrees/issue-$ISSUE_N"
    original_tip="$(git -C "$wt" rev-parse HEAD)"
    # Git settings an operator may carry. None may change what lands: the
    # setting lives in the shared config, so the tooling worktree, the primary
    # checkout and every staging worktree all see it.
    case "$scenario" in
        untracked-hidden|hidden-cleanup|noop) git -C "$REPO" config status.showUntrackedFiles no ;;
        autostash-overlap) git -C "$REPO" config merge.autoStash true ;;
    esac
    case "$scenario" in
        prestaged)
            # A post-checkout hook that STAGES a file of its own in every
            # detached worktree it runs in — the resync's --output staging
            # checkout (repo#1622). Loom withholds its own commit recipe for
            # exactly this index; step 5's `git add` used to run over it and
            # the commit carried whatever was staged.
            mkdir -p "$CASE_DIR/hooks"
            printf '#!/bin/sh\ngit symbolic-ref -q HEAD >/dev/null 2>&1 && exit 0\nprintf "hook\\n" > hook-staged.txt\ngit add hook-staged.txt\n' > "$CASE_DIR/hooks/post-checkout"
            chmod +x "$CASE_DIR/hooks/post-checkout"
            git -C "$REPO" config core.hooksPath "$CASE_DIR/hooks"
            ;;
        ignored-overlap)
            # A local-only file at a path the update creates, ignored by an
            # uncommitted rule in the tooling worktree's own .gitignore. Git
            # replaces an ignored file with a merge's result by default.
            printf '/.loom/scripts/new.sh\n' >> "$wt/.gitignore"
            printf 'local only\n' > "$wt/.loom/scripts/new.sh"
            ;;
        autostash-overlap)
            # The same overlapping edit as `overlap`, under merge.autoStash.
            printf 'local edit\n' >> "$wt/.loom/scripts/payload.sh"
            ;;
        rejected)
            # A pre-commit hook that refuses every commit, as a failing gate would.
            mkdir -p "$CASE_DIR/hooks"
            printf '#!/bin/sh\necho "pre-commit: refused by the fixture" >&2\nexit 1\n' > "$CASE_DIR/hooks/pre-commit"
            chmod +x "$CASE_DIR/hooks/pre-commit"
            git -C "$REPO" config core.hooksPath "$CASE_DIR/hooks"
            ;;
        overlap)
            # A local edit to a file the resync updates, plus dirt it never touches.
            printf 'local edit\n' >> "$wt/.loom/scripts/payload.sh"
            printf 'local note\n' >> "$wt/README.md"
            ;;
        unrelated)
            # Dirt the resync never touches.
            printf 'local note\n' >> "$wt/README.md"
            ;;
        collision)
            # A first invocation stopped between its staged apply and step 5:
            # only the staging and apply blocks, run from the same checkout.
            {
                printf 'LAND=%q\nLAND_SHAPE=tooling\n' "$wt"
                subst "$LIFT_STAGE"
                subst "$LIFT_APPLY"
            } > "$CASE_DIR/first.sh"
            (cd "$wt" && hermetic_env bash "$CASE_DIR/first.sh") > "$CASE_DIR/first.log" 2>&1; first_rc=$?
            assert_eq "collision: the first invocation's staged apply completed" "0" "$first_rc"
            first_stage="$(stage_path)"
            assert_eq "collision: it left a pending staging worktree holding the update" "new in v2" "$(cat "$first_stage/.loom/scripts/new.sh")"
            ;;
        dirty-cleanup|hidden-cleanup)
            # A post-commit hook that leaves an untracked file behind in the
            # checkout it ran in — so the staging worktree is not clean when
            # the tooling block comes to drop it after the fast-forward.
            mkdir -p "$CASE_DIR/hooks"
            printf '#!/bin/sh\n: > "$(git rev-parse --show-toplevel)/post-commit-artifact.txt"\n' > "$CASE_DIR/hooks/post-commit"
            chmod +x "$CASE_DIR/hooks/post-commit"
            git -C "$REPO" config core.hooksPath "$CASE_DIR/hooks"
            ;;
    esac
    run_landing 1 "$ISSUE_N" 0
    assert_matches "$scenario: the staging path is private to this invocation" "$STAGE" "/update-tools-loom-[A-Za-z0-9]{8}/worktree\$"
    if [[ "$scenario" = rejected || "$scenario" = prestaged || "$scenario" = *overlap ]]; then
        assert_eq "$scenario: the failure is reported — non-zero status" "non-zero" "$(rc_class)"
        assert_eq "$scenario: …before the landing blocks ran to their end" "0" "$REACHED_END"
        assert_not_contains "$scenario: no success is claimed" "$RUN_OUT" "Landed on"
        assert_not_contains "$scenario: …nor a no-op" "$RUN_OUT" "already current"
        assert_eq "$scenario: the tooling branch keeps its original tip" "$original_tip" "$(tip "$MANAGED_BRANCH")"
        assert_eq "$scenario: the staging worktree is kept — this checkout, the tooling worktree and it" "3" "$(n_worktrees)"
        assert_contains "$scenario: the stop names the staging worktree" "$RUN_OUT" "$STAGE"
        assert_eq "$scenario: its parent directory is kept with it" "present" "$([[ -e "$(dirname "$STAGE")" ]] && echo present || echo gone)"
        assert_eq "$scenario: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
        assert_eq "$scenario: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
        assert_eq "$scenario: the primary checkout's working tree carries only the pre-existing dirt" " M README.md" "$(git -C "$REPO" status --porcelain)"
    fi
    case "$scenario" in
        prestaged)
            assert_contains "prestaged: the stop names the staged content a checkout hook left" "$RUN_OUT" \
                "ERROR: the staging worktree $STAGE already holds STAGED changes that are not this update's — a checkout hook left them."
            assert_contains "prestaged: …and that nothing was staged or committed, the worktree kept" "$RUN_OUT" \
                "Nothing was staged or committed, and $STAGE is kept."
            assert_contains "prestaged: …and how to inspect the index and the working tree" "$RUN_OUT" "git -C $STAGE diff --cached) and working tree (git -C $STAGE diff)"
            assert_eq "prestaged: the hook's index entry is intact — still exactly what it staged" "hook" "$(git -C "$STAGE" show :hook-staged.txt)"
            assert_eq "prestaged: the staged set is exactly what the hook staged — the recipe added nothing" "hook-staged.txt" "$(git -C "$STAGE" diff --cached --name-only)"
            assert_eq "prestaged: the working tree still holds the complete update the resync wrote" "payload v1
payload v2 addition" "$(cat "$STAGE/.loom/scripts/payload.sh")"
            assert_eq "prestaged: …its new file too, untracked and unstaged" "?? .loom/scripts/new.sh" "$(git -C "$STAGE" status --porcelain --untracked-files=all | sed -n '/new.sh/p')"
            assert_contains "prestaged: …and the updated payload, unstaged" "$(git -C "$STAGE" status --porcelain)" " M .loom/scripts/payload.sh"
            assert_eq "prestaged: nothing was committed there — it still sits on the tooling branch's tip" "$original_tip" "$(git -C "$STAGE" rev-parse HEAD)"
            assert_eq "prestaged: the tooling worktree is untouched" "" "$(git -C "$wt" status --porcelain)"
            ;;
        rejected)
            assert_contains "rejected: the hook's refusal is in the transcript" "$RUN_OUT" "pre-commit: refused by the fixture"
            assert_contains "rejected: the stop says the commit was refused" "$RUN_OUT" "ERROR: the commit was refused."
            assert_eq "rejected: the staging worktree's index still holds the complete update — the updated payload" "payload v1
payload v2 addition" "$(git -C "$STAGE" show :.loom/scripts/payload.sh)"
            assert_eq "rejected: …and the new file" "new in v2" "$(git -C "$STAGE" show :.loom/scripts/new.sh)"
            assert_eq "rejected: nothing was committed there — it still sits on the tooling branch's tip" "$original_tip" "$(git -C "$STAGE" rev-parse HEAD)"
            assert_eq "rejected: the tooling worktree is untouched" "" "$(git -C "$wt" status --porcelain)"
            ;;
        overlap)
            assert_contains "overlap: the stop says the fast-forward was refused" "$RUN_OUT" "ERROR: '$MANAGED_BRANCH' refused the fast-forward."
            assert_contains "overlap: …and git's own reason: the local edit would be overwritten" "$RUN_OUT" "would be overwritten by merge"
            assert_contains "overlap: the local edit is preserved in the tooling worktree" "$(cat "$wt/.loom/scripts/payload.sh")" "local edit"
            assert_contains "overlap: …uncommitted, as it was" "$(git -C "$wt" status --porcelain)" " M .loom/scripts/payload.sh"
            assert_eq "overlap: the staging worktree holds the COMPLETE update commit — the updated payload, not the v1 the old subtraction left" "payload v1
payload v2 addition" "$(git -C "$STAGE" show HEAD:.loom/scripts/payload.sh)"
            assert_eq "overlap: …and the new file" "new in v2" "$(git -C "$STAGE" show HEAD:.loom/scripts/new.sh)"
            assert_not_contains "overlap: the unrelated README edit stayed out of that commit" "$(git -C "$STAGE" show --name-only --format= HEAD)" "README.md"
            assert_contains "overlap: …and is still uncommitted in the tooling worktree" "$(git -C "$wt" status --porcelain)" " M README.md"
            assert_eq "overlap: that commit sits one ahead of the tooling branch — based on its tip, ready to fast-forward once the edit is resolved" "1" \
                "$(git -C "$STAGE" rev-list --count "$MANAGED_BRANCH..HEAD")"
            ;;
        ignored-overlap)
            assert_contains "ignored-overlap: the stop says the fast-forward was refused" "$RUN_OUT" "ERROR: '$MANAGED_BRANCH' refused the fast-forward."
            assert_contains "ignored-overlap: git's own reason names the ignored file" "$RUN_OUT" ".loom/scripts/new.sh"
            assert_eq "ignored-overlap: the local-only file is intact — not replaced by the update's content" "local only" "$(cat "$wt/.loom/scripts/new.sh")"
            assert_eq "ignored-overlap: …still ignored and untracked, exactly as the operator left it" ".loom/scripts/new.sh" \
                "$(git -C "$wt" ls-files --others --ignored --exclude-standard)"
            assert_eq "ignored-overlap: …and the ignore rule is still the operator's uncommitted edit" " M .gitignore" "$(git -C "$wt" status --porcelain)"
            assert_eq "ignored-overlap: the index has no unmerged path" "" "$(git -C "$wt" diff --name-only --diff-filter=U)"
            assert_eq "ignored-overlap: nothing was stashed" "" "$(git -C "$wt" stash list)"
            assert_eq "ignored-overlap: the staging worktree holds the COMPLETE update commit — the updated payload" "payload v1
payload v2 addition" "$(git -C "$STAGE" show HEAD:.loom/scripts/payload.sh)"
            assert_eq "ignored-overlap: …and the new file" "new in v2" "$(git -C "$STAGE" show HEAD:.loom/scripts/new.sh)"
            assert_eq "ignored-overlap: that commit sits one ahead of the tooling branch — based on its tip, ready to fast-forward once the file is moved aside" "1" \
                "$(git -C "$STAGE" rev-list --count "$MANAGED_BRANCH..HEAD")"
            assert_contains "ignored-overlap: the recovery named in the stop keeps the protections — no ignored-file overwrite" "$RUN_OUT" "retry the merge (keep --no-autostash --no-overwrite-ignore)"
            ;;
        autostash-overlap)
            assert_contains "autostash-overlap: the stop says the fast-forward was refused" "$RUN_OUT" "ERROR: '$MANAGED_BRANCH' refused the fast-forward."
            assert_contains "autostash-overlap: git's own reason: the local edit would be overwritten" "$RUN_OUT" "would be overwritten by merge"
            assert_eq "autostash-overlap: the local edit is intact in the tooling worktree — neither overwritten nor torn into conflict markers" "payload v1
local edit" "$(cat "$wt/.loom/scripts/payload.sh")"
            assert_eq "autostash-overlap: …uncommitted and unconflicted, as it was" " M .loom/scripts/payload.sh" "$(git -C "$wt" status --porcelain)"
            assert_eq "autostash-overlap: the index has no unmerged path" "" "$(git -C "$wt" diff --name-only --diff-filter=U)"
            assert_eq "autostash-overlap: merge.autoStash stashed nothing — the stash is as it was" "" "$(git -C "$wt" stash list)"
            assert_eq "autostash-overlap: the staging worktree holds the COMPLETE update commit — the updated payload" "payload v1
payload v2 addition" "$(git -C "$STAGE" show HEAD:.loom/scripts/payload.sh)"
            assert_eq "autostash-overlap: …and the new file" "new in v2" "$(git -C "$STAGE" show HEAD:.loom/scripts/new.sh)"
            assert_eq "autostash-overlap: that commit sits one ahead of the tooling branch — based on its tip, ready to fast-forward once the edit is resolved" "1" \
                "$(git -C "$STAGE" rev-list --count "$MANAGED_BRANCH..HEAD")"
            assert_contains "autostash-overlap: the recovery named in the stop keeps the protections — no autostash" "$RUN_OUT" "retry the merge (keep --no-autostash --no-overwrite-ignore)"
            ;;
        untracked-hidden)
            assert_eq "untracked-hidden: the run succeeds" "zero" "$(rc_class)"
            assert_eq "untracked-hidden: …to the end" "1" "$REACHED_END"
            assert_contains "untracked-hidden: …and reports the landing" "$RUN_OUT" "Landed on '$MANAGED_BRANCH' in $wt instead of"
            assert_eq "untracked-hidden: the new file is in the landed commit — hidden from a bare status, not from the footprint" "new in v2" \
                "$(git -C "$wt" show HEAD:.loom/scripts/new.sh)"
            assert_eq "untracked-hidden: …with the updated payload: the complete update" "payload v1
payload v2 addition" "$(git -C "$wt" show HEAD:.loom/scripts/payload.sh)"
            assert_eq "untracked-hidden: by exactly one commit" "1" "$(past_origin_main "$MANAGED_BRANCH")"
            assert_eq "untracked-hidden: the staging worktree was dropped — clean staging is removed normally" "gone" "$([[ -e "$STAGE" ]] && echo present || echo gone)"
            assert_eq "untracked-hidden: …and its parent directory" "gone" "$([[ -e "$(dirname "$STAGE")" ]] && echo present || echo gone)"
            assert_eq "untracked-hidden: exactly the tooling worktree remains" "2" "$(n_worktrees)"
            assert_eq "untracked-hidden: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
            ;;
        unrelated)
            assert_eq "unrelated: the run succeeds — dirt the update never touches is no obstacle" "zero" "$(rc_class)"
            assert_contains "unrelated: …and reports the landing" "$RUN_OUT" "Landed on '$MANAGED_BRANCH' in $wt instead of"
            assert_eq "unrelated: one commit landed on the tooling branch" "1" "$(past_origin_main "$MANAGED_BRANCH")"
            assert_not_contains "unrelated: the operator's README edit stayed out of the update commit" "$(files_in_head_commit "$MANAGED_BRANCH")" "README.md"
            assert_contains "unrelated: …which carries the resync's paths" " $(files_in_head_commit "$MANAGED_BRANCH") " " .loom/scripts/payload.sh "
            assert_contains "unrelated: the edit is still in the tooling worktree, uncommitted" "$(git -C "$wt" status --porcelain)" " M README.md"
            assert_eq "unrelated: the staging worktree was dropped" "gone" "$([[ -e "$STAGE" ]] && echo present || echo gone)"
            assert_eq "unrelated: exactly the tooling worktree remains" "2" "$(n_worktrees)"
            ;;
        collision)
            assert_eq "collision: the second invocation succeeds on its own path" "zero" "$(rc_class)"
            assert_eq "collision: the first staging worktree is still registered" "3" "$(n_worktrees)"
            assert_eq "collision: …and still holds its apply — the new file" "new in v2" "$(cat "$first_stage/.loom/scripts/new.sh")"
            assert_eq "collision: …and the updated payload" "payload v1
payload v2 addition" "$(cat "$first_stage/.loom/scripts/payload.sh")"
            assert_eq "collision: the second invocation bound a distinct staging path" "yes" "$([[ -n "$STAGE" && "$STAGE" != "$first_stage" ]] && echo yes || echo no)"
            assert_eq "collision: …whose worktree is gone now that its commit landed" "gone" "$([[ -e "$STAGE" ]] && echo present || echo gone)"
            assert_eq "collision: the update landed on the tooling branch" "new in v2" "$(git -C "$wt" show HEAD:.loom/scripts/new.sh)"
            assert_eq "collision: by exactly one commit" "1" "$(past_origin_main "$MANAGED_BRANCH")"
            assert_eq "collision: that commit was made by the second run alone — one ahead of the tip the first run staged against" "$original_tip" \
                "$(git -C "$wt" rev-parse HEAD^)"
            ;;
        dirty-cleanup|hidden-cleanup)
            assert_eq "$scenario: the run reports the leftover — non-zero status, nothing claimed as cleanly landed" "non-zero" "$(rc_class)"
            assert_not_contains "$scenario: …no clean 'Landed on'" "$RUN_OUT" "Landed on"
            assert_eq "$scenario: …before the landing blocks ran to their end" "0" "$REACHED_END"
            assert_contains "$scenario: the stop says the update DID land" "$RUN_OUT" "ERROR: the update landed on '$MANAGED_BRANCH', but the staging worktree at $STAGE could not be removed"
            assert_eq "$scenario: …it did: the tooling branch carries the update" "new in v2" "$(git -C "$wt" show HEAD:.loom/scripts/new.sh)"
            assert_eq "$scenario: …the complete update — the updated payload too" "payload v1
payload v2 addition" "$(git -C "$wt" show HEAD:.loom/scripts/payload.sh)"
            assert_eq "$scenario: …by exactly one commit" "1" "$(past_origin_main "$MANAGED_BRANCH")"
            assert_eq "$scenario: the staging worktree is kept, not force-removed" "3" "$(n_worktrees)"
            assert_eq "$scenario: …with the hook's uncommitted file intact inside it" "present" "$([[ -e "$STAGE/post-commit-artifact.txt" ]] && echo present || echo gone)"
            assert_contains "$scenario: git's own reason is in the transcript" "$RUN_OUT" "use --force to delete it"
            assert_contains "$scenario: the stop says how to inspect it — listing untracked files whatever the config hides" "$RUN_OUT" "git -C $STAGE status --untracked-files=all"
            assert_eq "$scenario: the artifact never reached the update commit" "" "$(git -C "$wt" ls-tree --name-only HEAD post-commit-artifact.txt)"
            assert_eq "$scenario: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
            assert_eq "$scenario: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
            ;;
        noop)
            assert_eq "noop: the run succeeds" "zero" "$(rc_class)"
            assert_eq "noop: …to the end" "1" "$REACHED_END"
            assert_contains "noop: it reports the tool as already current" "$RUN_OUT" "already current"
            assert_not_contains "noop: …not a landing — nothing was committed" "$RUN_OUT" "Landed on"
            assert_eq "noop: the tooling branch keeps its original tip" "$original_tip" "$(tip "$MANAGED_BRANCH")"
            assert_eq "noop: the staging worktree of this run is gone — a clean one is removed normally, status.showUntrackedFiles=no or not" "gone" "$([[ -e "$STAGE" ]] && echo present || echo gone)"
            assert_eq "noop: …and its parent directory" "gone" "$([[ -e "$(dirname "$STAGE")" ]] && echo present || echo gone)"
            assert_eq "noop: exactly the tooling worktree remains" "2" "$(n_worktrees)"
            assert_eq "noop: nothing is staged in the tooling worktree" "" "$(git -C "$wt" diff --cached --name-only)"
            ;;
    esac
done

# ---------------------------------------------------------------------------
echo ""
echo "-- the tooling block lands on \$BRANCH or not at all (repo#1622): \$LAND switched away, the direct shape, a switch during the merge, the no-op path — and a control --"
# ---------------------------------------------------------------------------
# The tooling block never checked that $LAND was still on $BRANCH. With that
# checkout switched elsewhere it committed, fast-forwarded whatever branch it
# found, printed "Landed on '$BRANCH'" and dropped the staging worktree. The
# lifted block runs alone here, on the state step 5 leaves: a tooling worktree
# on its branch, and a detached staging worktree ($APPLY) holding the staged
# update; the changed list names the staged paths.
TOOL_CASE=loom
OCCUPIED="feature/tooling/update-$TOOL_CASE-$NEW"
build_fixture off-branch feature/topic real open
wt="$REPO/.loom/worktrees/issue-$ISSUE_N"
original_tip="$(git -C "$wt" rev-parse HEAD)"
git -C "$wt" switch -q -c other-tooling-branch
git -C "$wt" switch -q "$MANAGED_BRANCH"
OTHER_BRANCH=other-tooling-branch
stage="$CASE_DIR/update-tools-loom-offbranch/worktree"
mkdir -p "$(dirname "$stage")"
git -C "$REPO" worktree add -q --detach "$stage" "$original_tip"
printf 'payload v1\npayload v2 addition\n' > "$stage/.loom/scripts/payload.sh"
printf 'new in v2\n' > "$stage/.loom/scripts/new.sh"
git -C "$stage" add .loom/scripts/payload.sh .loom/scripts/new.sh
printf '.loom/scripts/new.sh\n.loom/scripts/payload.sh\n' > "$CASE_DIR/update-tools-changed.txt"
{
    printf 'LAND=%q\nAPPLY=%q\nLAND_SHAPE=tooling\nBRANCH=%q\nCUR=feature/topic\nPROTECTION_SOURCE=fixture\nMSG=%s\n' \
        "$wt" "$stage" "$MANAGED_BRANCH" "'$MSG'"
    subst "$LIFT_TOOLING"
} > "$CASE_DIR/off-branch.sh"
run_off_branch() {  # [script] -> RUN_OUT / RUN_RC, run from the tooling worktree
    RUN_OUT="$(cd "$wt" && hermetic_env bash "${1:-$CASE_DIR/off-branch.sh}" 2>&1)"; RUN_RC=$?
}
# A `git` shim that switches $LAND to another branch the moment the block
# issues its fast-forward — after the on-branch check, before the merge.
mkdir -p "$CASE_DIR/switch-bin"
REAL_GIT="$(command -v git)"
{
    printf '%s\n' '#!/usr/bin/env bash'
    printf 'WT=%q\nOTHER=%q\nREAL_GIT=%q\n' "$wt" "$OTHER_BRANCH" "$REAL_GIT"
    cat <<'SWITCH_SHIM'
merging=
for arg in "$@"; do [ "$arg" = merge ] && merging=1; done
if [ -n "$merging" ] && [ "$1" = -C ] && [ "$2" = "$WT" ]; then
    git -C "$WT" switch -q "$OTHER" || exit 1
fi
exec "$REAL_GIT" "$@"
SWITCH_SHIM
} > "$CASE_DIR/switch-bin/git"
chmod +x "$CASE_DIR/switch-bin/git"

# The published text, pinned: the check precedes the commit, the verification
# precedes the removal and the report.
line_of() { grep -nF -- "$2" <<< "$1" | head -1 | cut -d: -f1; }
check_line="$(line_of "$LIFT_TOOLING" 'land_branch=$(git -C "$LAND" symbolic-ref --quiet --short HEAD 2>/dev/null) || land_branch=')"
commit_line="$(line_of "$LIFT_TOOLING" 'git -C "$APPLY" commit -m "$MSG"')"
merge_line="$(line_of "$LIFT_TOOLING" 'merge --ff-only --no-autostash --no-overwrite-ignore')"
verify_line="$(line_of "$LIFT_TOOLING" 'merge-base --is-ancestor "$update_commit" "refs/heads/$BRANCH"')"
remove_line="$(grep -nF -- 'worktree remove "$APPLY"' <<< "$LIFT_TOOLING" | tail -1 | cut -d: -f1)"
landed_pattern='echo "Landed on'
landed_line="$(line_of "$LIFT_TOOLING" "$landed_pattern")"
assert_matches "the tooling block reads which branch \$LAND is on" "$LIFT_TOOLING" \
    'land_branch=\$\(git -C "\$LAND" symbolic-ref --quiet --short HEAD 2>/dev/null\) \|\| land_branch='
assert_contains "…and keeps the branch unless it is \$BRANCH" "$LIFT_TOOLING" '[ "$land_branch" != "$BRANCH" ]'
assert_matches "the tooling block verifies that \$BRANCH holds the update commit" "$LIFT_TOOLING" \
    'git -C "\$LAND" merge-base --is-ancestor "\$update_commit" "refs/heads/\$BRANCH"'
assert_eq "the on-branch check precedes the commit" yes "$([[ -n "$check_line" && "$check_line" -lt "$commit_line" ]] && echo yes || echo no)"
assert_eq "the verification follows the fast-forward" yes "$([[ -n "$verify_line" && "$verify_line" -gt "$merge_line" ]] && echo yes || echo no)"
assert_eq "…and precedes the staging worktree's removal" yes "$([[ -n "$remove_line" && "$verify_line" -lt "$remove_line" ]] && echo yes || echo no)"
assert_eq "…and the landing report" yes "$([[ -n "$landed_line" && "$verify_line" -lt "$landed_line" ]] && echo yes || echo no)"

# The staging block, pinned the same way: on the staged path the index must be
# HEAD's before the footprint is read or anything is staged.
index_line="$(line_of "$LIFT_POST" 'diff --cached --quiet --no-ext-diff --ignore-submodules=none HEAD -- || index_state=$?')"
add_line="$(line_of "$LIFT_POST" 'git -C "$APPLY" add --')"
assert_contains "the staging block compares the staging index with HEAD" "$LIFT_POST" \
    'git -C "$APPLY" diff --cached --quiet --no-ext-diff --ignore-submodules=none HEAD -- || index_state=$?'
assert_contains "…and stops when it differs" "$LIFT_POST" 'if [ "$index_state" -eq 1 ]; then'
assert_contains "…and when it cannot be read" "$LIFT_POST" 'elif [ "$index_state" -ne 0 ]; then'
assert_eq "…before anything is staged" yes "$([[ -n "$index_line" && "$index_line" -lt "$add_line" ]] && echo yes || echo no)"
assert_eq "the staged path's index check runs only there — the direct path keeps post − pre" "1" "$(grep -c -- 'diff --cached --quiet' <<< "$LIFT_POST")"
LANDING_MD="$(cat "$UPDATE_MD")"
assert_contains "the landing guide says the staged path requires the index to be HEAD's first" "$LANDING_MD" \
    'On the staged path the block first requires the staging index to still be'
assert_contains "the landing guide says the tooling block verifies which branch \$LAND is on" "$LANDING_MD" \
    'verifies that `$LAND` is still on `$BRANCH`'
assert_contains "…and that \$BRANCH holds the update commit before it reports or removes" "$LANDING_MD" \
    'verifies that `$BRANCH` holds the update commit before it'

# A. $APPLY staged, $LAND switched to another branch: nothing committed, nothing
#    landed, the staging worktree kept with its staged update.
git -C "$wt" switch -q "$OTHER_BRANCH"
run_off_branch
assert_eq "off-branch, staged: the block stops — non-zero status" "non-zero" "$(rc_class)"
assert_not_contains "off-branch, staged: no 'Landed on'" "$RUN_OUT" "Landed on"
assert_contains "off-branch, staged: the stop names the checkout, the branch it is on and the branch it wanted" "$RUN_OUT" \
    "ERROR: '$wt' is on '$OTHER_BRANCH', not '$MANAGED_BRANCH' — the branch step 4 selected. Nothing was committed or landed;"
assert_contains "off-branch, staged: …and that the update is intact in the staging worktree, nothing removed" "$RUN_OUT" \
    "the update is intact in the staging worktree at $stage (working tree and index), and nothing was removed."
assert_eq "off-branch, staged: nothing was committed in \$APPLY — it still sits on the tooling branch's tip" "$original_tip" "$(git -C "$stage" rev-parse HEAD)"
assert_eq "off-branch, staged: its index still holds the staged update" ".loom/scripts/new.sh
.loom/scripts/payload.sh" "$(git -C "$stage" diff --cached --name-only)"
assert_eq "off-branch, staged: the staging worktree is kept, not removed" "present" "$([[ -d "$stage" ]] && echo present || echo gone)"
assert_eq "off-branch, staged: neither branch moved" "$original_tip $original_tip" "$(tip "$OTHER_BRANCH") $(tip "$MANAGED_BRANCH")"
assert_eq "off-branch, staged: the tooling worktree carries no commit and no dirt" "" "$(git -C "$wt" status --porcelain)"

# B. The direct shape ($APPLY = $LAND), $LAND switched away: no commit lands on
#    the branch it finds either.
git -C "$wt" switch -q "$MANAGED_BRANCH"
git -C "$wt" switch -q "$OTHER_BRANCH"
printf 'payload v1\npayload v2 addition\n' > "$wt/.loom/scripts/payload.sh"
printf 'new in v2\n' > "$wt/.loom/scripts/new.sh"
git -C "$wt" add .loom/scripts/payload.sh .loom/scripts/new.sh
{
    printf 'LAND=%q\nAPPLY=%q\nLAND_SHAPE=tooling\nBRANCH=%q\nCUR=feature/topic\nPROTECTION_SOURCE=fixture\nMSG=%s\n' \
        "$wt" "$wt" "$MANAGED_BRANCH" "'$MSG'"
    subst "$LIFT_TOOLING"
} > "$CASE_DIR/off-branch-direct.sh"
run_off_branch "$CASE_DIR/off-branch-direct.sh"
assert_eq "off-branch, direct: the block stops — non-zero status" "non-zero" "$(rc_class)"
assert_not_contains "off-branch, direct: no 'Landed on'" "$RUN_OUT" "Landed on"
assert_contains "off-branch, direct: the stop names the branch it found" "$RUN_OUT" "is on '$OTHER_BRANCH', not '$MANAGED_BRANCH'"
assert_contains "off-branch, direct: …and that the update is intact in \$LAND's working tree and index" "$RUN_OUT" \
    "Nothing was committed or landed; the update is intact in $wt's working tree and index."
assert_eq "off-branch, direct: no commit landed on the branch it found" "$original_tip" "$(tip "$OTHER_BRANCH")"
assert_eq "off-branch, direct: the update is still staged, nothing committed" "$original_tip" "$(git -C "$wt" rev-parse HEAD)"
assert_eq "off-branch, direct: the tooling branch is untouched" "$original_tip" "$(tip "$MANAGED_BRANCH")"
git -C "$wt" reset -q --hard
rm -f "$wt/.loom/scripts/new.sh"

# C. A switch between the on-branch check and the fast-forward: the merge lands
#    on the other branch, and the block must not claim the landing or remove
#    $APPLY.
git -C "$wt" switch -q "$MANAGED_BRANCH"
git -C "$wt" branch -f "$OTHER_BRANCH" "$original_tip"
run_switching() { RUN_OUT="$(cd "$wt" && hermetic_env PATH="$CASE_DIR/switch-bin:$CASE_DIR/bin:$PATH" bash "$CASE_DIR/off-branch.sh" 2>&1)"; RUN_RC=$?; }
run_switching
assert_eq "switched mid-block: the block stops — non-zero status" "non-zero" "$(rc_class)"
assert_not_contains "switched mid-block: no 'Landed on'" "$RUN_OUT" "Landed on"
assert_contains "switched mid-block: the stop says \$BRANCH does not hold the update commit" "$RUN_OUT" \
    "ERROR: '$MANAGED_BRANCH' does not hold the update commit"
assert_contains "switched mid-block: …names the branch the commit went to" "$RUN_OUT" "$wt is on '$OTHER_BRANCH'"
assert_contains "switched mid-block: …names the commit to cherry-pick" "$RUN_OUT" "cherry-pick $(git -C "$stage" rev-parse HEAD) onto it"
assert_contains "switched mid-block: …and that the staging worktree is kept" "$RUN_OUT" "The staging worktree at $stage is kept."
assert_eq "switched mid-block: the tooling branch keeps its original tip" "$original_tip" "$(tip "$MANAGED_BRANCH")"
assert_eq "switched mid-block: the commit exists, on the branch \$LAND had switched to" "$(git -C "$stage" rev-parse HEAD)" "$(tip "$OTHER_BRANCH")"
assert_eq "switched mid-block: the staging worktree is kept, not removed" "present" "$([[ -d "$stage" ]] && echo present || echo gone)"
assert_eq "switched mid-block: three worktrees remain — this checkout, the tooling worktree and the staging one" "3" "$(n_worktrees)"

# D. Control: $LAND on $BRANCH, no interference — the same block lands the
#    update, verifies it, and drops the staging worktree. The staging worktree
#    is put back as step 5 leaves it: at the tooling branch's tip, the update
#    staged (the previous run committed it there before its merge).
git -C "$stage" reset -q --soft "$original_tip"
git -C "$wt" switch -q "$MANAGED_BRANCH"
git -C "$wt" branch -f "$OTHER_BRANCH" "$original_tip"
run_off_branch
assert_eq "control: the block succeeds" "zero" "$(rc_class)"
assert_contains "control: …and reports the landing on \$BRANCH" "$RUN_OUT" "Landed on '$MANAGED_BRANCH' in $wt instead of"
assert_eq "control: the tooling branch now holds the update commit" "new in v2" "$(git -C "$wt" show HEAD:.loom/scripts/new.sh)"
assert_eq "control: by exactly one commit" "1" "$(past_origin_main "$MANAGED_BRANCH")"
assert_eq "control: the staging worktree is gone" "gone" "$([[ -e "$stage" ]] && echo present || echo gone)"
assert_eq "control: the tooling worktree is checked out at the update" "$(tip "$MANAGED_BRANCH")" "$(git -C "$wt" rev-parse HEAD)"

# E. The no-op path: an empty changed list and $LAND off the branch still stops
#    before the idle staging worktree is dropped.
git -C "$wt" switch -q "$OTHER_BRANCH"
if [ -e "$stage" ]; then git -C "$REPO" worktree remove --force "$stage"; fi
mkdir -p "$(dirname "$stage")"
git -C "$REPO" worktree add -q --detach "$stage" "$original_tip"
: > "$CASE_DIR/update-tools-changed.txt"
run_off_branch
assert_eq "off-branch, no-op: the block stops — non-zero status" "non-zero" "$(rc_class)"
assert_not_contains "off-branch, no-op: no 'already current'" "$RUN_OUT" "already current"
assert_contains "off-branch, no-op: the stop is the on-branch check" "$RUN_OUT" "is on '$OTHER_BRANCH', not '$MANAGED_BRANCH'"
assert_eq "off-branch, no-op: the staging worktree is kept" "present" "$([[ -d "$stage" ]] && echo present || echo gone)"
git -C "$REPO" worktree remove --force "$stage"
git -C "$wt" switch -q "$MANAGED_BRANCH"

# ---------------------------------------------------------------------------
echo ""
echo "-- the no-op path's own cleanup under status.showUntrackedFiles=no (repo#1616): an untracked file in the staging worktree keeps it, and the stop names it --"
# ---------------------------------------------------------------------------
# The other cleanup path: nothing to commit, so the block drops the idle
# staging worktree — under the same setting that let a plain remove delete the
# hook's file above. Nothing in the full recipe can put an untracked file
# there between the footprint and that removal (whatever the updater left is
# in the footprint, so it is committed rather than dropped), so the block runs
# alone: the lifted tooling block, an empty changed list, and a detached
# checkout holding an untracked file in place of $APPLY.
TOOL_CASE=loom
OCCUPIED="feature/tooling/update-$TOOL_CASE-$NEW"
build_fixture noop-cleanup feature/topic real open
wt="$REPO/.loom/worktrees/issue-$ISSUE_N"
original_tip="$(git -C "$wt" rev-parse HEAD)"
git -C "$REPO" config status.showUntrackedFiles no
kept_stage="$CASE_DIR/update-tools-loom-noop/worktree"
git -C "$REPO" worktree add -q --detach "$kept_stage" "$original_tip"
printf 'left in staging\n' > "$kept_stage/left-in-staging.txt"
{
    printf 'LAND=%q\nAPPLY=%q\nLAND_SHAPE=tooling\nBRANCH=%q\nCUR=feature/topic\nPROTECTION_SOURCE=fixture\nMSG=%s\n' \
        "$wt" "$kept_stage" "$MANAGED_BRANCH" "'$MSG'"
    printf ': > %q\n' "$CASE_DIR/update-tools-changed.txt"
    subst "$LIFT_TOOLING"
} > "$CASE_DIR/cleanup.sh"
RUN_OUT="$(cd "$wt" && hermetic_env bash "$CASE_DIR/cleanup.sh" 2>&1)"; RUN_RC=$?
assert_eq "noop-cleanup: the removal is refused and the run stops — non-zero status" "non-zero" "$(rc_class)"
assert_not_contains "noop-cleanup: no 'Landed on'" "$RUN_OUT" "Landed on"
assert_not_contains "noop-cleanup: …and no 'already current' while a staging worktree is still held" "$RUN_OUT" "already current"
assert_contains "noop-cleanup: the stop says there was nothing to commit and names the staging worktree it kept" "$RUN_OUT" \
    "ERROR: nothing to commit, but the staging worktree at $kept_stage is not clean and was kept"
assert_contains "noop-cleanup: …and how to inspect it — listing untracked files whatever the config hides" "$RUN_OUT" \
    "git -C $kept_stage status --untracked-files=all"
assert_contains "noop-cleanup: git's own reason is in the transcript" "$RUN_OUT" "use --force to delete it"
assert_eq "noop-cleanup: the staging worktree is kept" "present" "$([[ -d "$kept_stage" ]] && echo present || echo gone)"
assert_eq "noop-cleanup: …with the untracked file intact inside it" "left in staging" "$(cat "$kept_stage/left-in-staging.txt")"
assert_eq "noop-cleanup: the tooling branch keeps its original tip" "$original_tip" "$(tip "$MANAGED_BRANCH")"
assert_eq "noop-cleanup: the tooling worktree is untouched" "" "$(git -C "$wt" status --porcelain)"
assert_eq "noop-cleanup: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 13 (repo#1611, AC3 — feature shape in a linked worktree): the bare dry-run's refusal is reported and stops the run, never read as 'no local modifications' --"
# ---------------------------------------------------------------------------
# <this-repo> is itself a linked worktree on feature/topic, no --branch: the
# feature shape, $LAND = <this-repo>. Loom's real resync refuses there, and
# the staged form is the tooling shape's — so the local-modification check
# must surface the exit instead of filtering an empty flagged set.
TOOL_CASE=loom
UPDATER=real; THIS_REPO_LINKED=1
build_fixture c13 feature/topic none open
run_landing 0 "" 0
assert_eq "case 13: the recipe stops with a non-zero status" "non-zero" "$(rc_class)"
assert_eq "case 13: nothing after the local-modification check ran" "0" "$REACHED_END"
assert_contains "case 13: the real resync refused the preview from the linked <this-repo>" "$RUN_OUT" "Refusing to run: invoked from a linked git worktree."
assert_contains "case 13: the local-modification check reports the exit — the set is unknown, not empty" "$RUN_OUT" \
    "ERROR: the resync --dry-run exited 1 — the local-modification set is unknown, not empty — stopping before the apply"
assert_contains "case 13: …and shows what the dry-run said" "$RUN_OUT" "  would write to:"
assert_eq "case 13: no flagged-set file was written that could read as 'no local modifications'" \
    "absent" "$([[ -e "$CASE_DIR/update-tools-would-update.txt" ]] && echo present || echo absent)"
assert_eq "case 13: the dry-run ran twice — preview, then the capture — and the apply never" "2" "$(updater_runs)"
assert_eq "case 13: both were the bare dry-run — no --output, no --allow-worktree" "--dry-run" "$(updater_arg 2)"
assert_eq "case 13: <this-repo>'s working tree is untouched" "payload v1" "$(cat "$REPO/.loom/scripts/payload.sh")"
assert_eq "case 13: nothing is staged in <this-repo>" "" "$(git -C "$REPO" diff --cached --name-only)"
assert_eq "case 13: feature/topic keeps its original tip" "$FEATURE_TIP" "$(tip feature/topic)"
assert_eq "case 13: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_eq "case 13: no staging worktree, no tooling branch, no commit" "feature/topic idle main" "$(heads)"
assert_eq "case 13: <this-repo> is still the only linked worktree" "2" "$(n_worktrees)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 14 (control, Repo Skills' row): on the tooling shape its bare resync writes into the linked landing worktree — no staging, \$APPLY = \$LAND --"
# ---------------------------------------------------------------------------
TOOL_CASE=repo-skills
TOOL_ROOT=.claude/skills/repo; UPDATER_MODE=repo-skills
build_fixture c14 feature/topic none open
run_landing 1 "" 0
assert_eq "case 14: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 14: the landing blocks were all reached" "1" "$REACHED_END"
assert_eq "case 14: the landing shape is tooling" "tooling" "$OUT_SHAPE"
assert_eq "case 14: the landing checkout is the fallback worktree" "$REPO/$FALLBACK_WT_REL" "$OUT_LAND"
assert_eq "case 14: Repo Skills' row takes the bare form — no --output on any run" "0" "$(grep -c -- '--output' "$CASE_DIR/updater.log")"
assert_eq "case 14: preview, flagged-set capture and apply ran in the landing checkout" "$OUT_LAND" "$(updater_cwds)"
assert_eq "case 14: \$APPLY stayed \$LAND — the writes landed in the worktree itself" "$OUT_LAND" "$OUT_APPLY"
assert_eq "case 14: exactly one commit landed on the tooling branch" "1" "$(past_origin_main "$TOOL_BRANCH")"
assert_eq "case 14: it touches only the installer's footprint" "$REL" "$(files_in_head_commit "$TOOL_BRANCH")"
assert_eq "case 14: the flagged set was captured from the repo-skills stub's \`would sync\` record (repo#1619)" "$REL" "$(would_update)"
assert_eq "case 14: the update was not applied to <this-repo>" "1.0.0" "$(cat "$REPO/$REL")"
assert_eq "case 14: nothing is staged in <this-repo>" "" "$(git -C "$REPO" diff --cached --name-only)"
assert_eq "case 14: exactly one worktree was created — and kept" "2" "$(n_worktrees)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 15 (repo#1616, direct update): under status.showUntrackedFiles=no the post − pre footprint still includes new installer output and still excludes a pre-existing untracked path --"
# ---------------------------------------------------------------------------
# The direct update's two snapshots on the feature shape ($APPLY = $LAND =
# <this-repo>): the stub installer updates a tracked file and creates a new
# one, and the working tree also carries a pre-existing untracked path the
# commit must leave alone. A bare `status --porcelain` lists neither untracked
# path under this setting, so the old recipe landed the update without its new
# file while reporting a landing.
created=".loom/new-output.sh"
TOOL_CASE=demo; UPDATER_CREATES="$created"
build_fixture c15 feature/topic none open
git -C "$REPO" config status.showUntrackedFiles no
printf 'scratch\n' > "$REPO/notes.txt"
run_landing 0 "" 0
assert_eq "case 15: the recipe ran to its end" "zero" "$(rc_class)"
assert_eq "case 15: the landing shape is feature" "feature" "$OUT_SHAPE"
assert_eq "case 15: one commit landed on feature/topic" "1" "$(past_origin_main feature/topic)"
assert_eq "case 15: that commit is the update commit" "$MSG" "$(subject_of feature/topic)"
assert_eq "case 15: it carries the installer's whole footprint — the updated file AND the new one" \
    "$REL $created" "$(files_in_head_commit feature/topic)"
assert_eq "case 15: what stays uncommitted is exactly the pre-existing dirt — the README edit and the untracked notes file" " M README.md
?? notes.txt" "$(git -C "$REPO" status --porcelain --untracked-files=all)"
assert_eq "case 15: main keeps its original tip" "$MAIN_TIP" "$(tip main)"
assert_eq "case 15: no worktree was created" "1" "$(n_worktrees)"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 16 (repo#1619, real Repo Skills resync-installed.sh): the published filter captures a locally edited installed file from a real \`would sync\` dry run --"
# ---------------------------------------------------------------------------
# The real script, not a stub: this repo's own surfaces freshly installed into
# a scratch consumer, one line appended to an installed command and committed
# (a consumer's local patch), the source clone moved on by a version bump
# (whose only pointer-block effect is the CLAUDE.md token restamp), and three
# more record shapes in the same dry run that are not content overwrites: a
# mode-only drift (the record carries a parenthesised detail), a create, and a
# retirement (a managed per-command Codex skill whose verb is not one of this
# install's commands).
TOOL_CASE=repo-skills
TOOL_ROOT=.claude/skills/repo
build_fixture c16 feature/topic none open
RS_SRC="$CASE_DIR/rs-source"; RS_TGT="$CASE_DIR/rs-target"
repo_skills_install "$RS_SRC" "$RS_TGT"
RS_SCRIPT="$RS_TGT/.claude/skills/repo/scripts/resync-installed.sh"
if [[ -x "$RS_SCRIPT" ]]; then ok "case 16: install.sh installed the real resync-installed.sh into the scratch consumer"; else no "case 16: install.sh installed the real resync-installed.sh into the scratch consumer" "missing: $RS_SCRIPT"; fi
printf '\nlocal patch\n' >>"$RS_TGT/.claude/commands/repo/audit.md"
git -C "$RS_TGT" add -A
git -C "$RS_TGT" commit -qm "local: patch audit.md"
echo "9.9.9" >"$RS_SRC/VERSION"
git -C "$RS_SRC" add -A
git -C "$RS_SRC" commit -qm "upstream: 9.9.9"
chmod -x "$RS_TGT/.claude/skills/repo/hooks/guard-destructive.sh"
rm -f "$RS_TGT/.claude/commands/repo/help.md"
cp -R "$RS_TGT/.agents/skills/repo-audit" "$RS_TGT/.agents/skills/repo-zzznotacmd"
git -C "$RS_TGT" add -A
git -C "$RS_TGT" commit -qm "drift: create, mode, retirement"

run_localmod "$RS_TGT" "$RS_SCRIPT"
RS_DRY="$(cat "$CASE_DIR/update-tools-dryrun.txt")"
RS_SET="$(cat "$CASE_DIR/update-tools-would-update.txt" 2>/dev/null)"
assert_eq "case 16: the lifted check ran to its end — the real dry-run answered with drift (exit 2), not a refusal" "0" "$RUN_RC"
assert_contains "case 16: …reaching its last line" "$RUN_OUT" "LOCALMOD_END"
assert_contains "case 16: the real dry-run reports the locally patched command as \`would sync\`" \
    "$RS_DRY" "would sync .claude/commands/repo/audit.md"
assert_not_contains "case 16: …and prints no \`would update\` record at all — the only shape the old filter selected" "$RS_DRY" "would update"
assert_contains "case 16: the real dry-run offers the pointer-block restamp" "$RS_DRY" "would sync CLAUDE.md"
assert_contains "case 16: …the mode-only drift, with its parenthesised detail" \
    "$RS_DRY" "would sync .claude/skills/repo/hooks/guard-destructive.sh  (execute bit missing)"
assert_contains "case 16: …a create" "$RS_DRY" "would add .claude/commands/repo/help.md"
assert_contains "case 16: …and a retirement" "$RS_DRY" "would drop .agents/skills/repo-zzznotacmd/"
assert_eq "case 16: the committed local patch is in the flagged-candidate set — the regression (repo#1619)" \
    ".claude/commands/repo/audit.md" "$(grep -Fx .claude/commands/repo/audit.md "$CASE_DIR/update-tools-would-update.txt")"
assert_eq "case 16: the set is exactly the real overwrites, as bare paths" \
    ".claude/commands/repo/audit.md .claude/skills/repo/hooks/guard-destructive.sh" \
    "$(LC_ALL=C sort "$CASE_DIR/update-tools-would-update.txt" | tr '\n' ' ' | sed 's/ $//')"
assert_not_contains "case 16: a parenthesised detail never enters the set — the captured value is a usable path" "$RS_SET" "(execute bit missing)"
assert_not_contains "case 16: the version-token restamp is not a flagged candidate — an ordinary version bump is no local modification" "$RS_SET" "CLAUDE.md"
assert_not_contains "case 16: a create is not an overwrite" "$RS_SET" "help.md"
assert_not_contains "case 16: …nor a retirement" "$RS_SET" "repo-zzznotacmd"
assert_eq "case 16: the dry-run wrote nothing — the local patch is still in the working tree" \
    "local patch" "$(tail -n1 "$RS_TGT/.claude/commands/repo/audit.md")"

# ---------------------------------------------------------------------------
echo ""
echo "-- case 17 (repo#1619): Loom-shaped records through the published filter — \`would update <rel>\` still selected, a detail dropped, creates, removals and blocked files left out --"
# ---------------------------------------------------------------------------
# Case 12 runs Loom's real resync through this block, but its fixture yields
# only the plain `would update <rel>` shape. The shapes it cannot easily
# produce — a parenthesised detail, a create, a removal, a blocked file, the
# summary line that says "would be updated" mid-line — go through the same
# lifted block here, printed by a transcript stub in Loom's own formats.
build_fixture c17 feature/topic none open
{
    printf '%s\n' '#!/usr/bin/env bash'
    cat <<'TRANSCRIPT'
cat <<'EOF'
[resync] DRY RUN preview (nothing written):
  would update roles/guide.md
  would update .loom/labels.yml (Loom-managed label block)
  would update package.json (remove decoy "version" field, #4285)
  would create scripts/new.sh
  would remove roles/old.md (retired from defaults/, #5981)
  blocked   scripts/blocked.sh (uncommitted edit would be lost — rerun with --force to override)
  unchanged roles/minimal.md
EOF
exit 2
TRANSCRIPT
} > "$CASE_DIR/bin/loom-transcript.sh"
chmod +x "$CASE_DIR/bin/loom-transcript.sh"
run_localmod "$REPO" "$CASE_DIR/bin/loom-transcript.sh"
TR_SET="$(cat "$CASE_DIR/update-tools-would-update.txt" 2>/dev/null)"
assert_eq "case 17: the lifted check ran to its end — exit 2 is an answer" "0" "$RUN_RC"
assert_contains "case 17: …reaching its last line" "$RUN_OUT" "LOCALMOD_END"
assert_eq "case 17: Loom's \`would update <rel>\` records are still selected, as bare paths — the detail dropped" \
    ".loom/labels.yml package.json roles/guide.md" \
    "$(LC_ALL=C sort "$CASE_DIR/update-tools-would-update.txt" | tr '\n' ' ' | sed 's/ $//')"
assert_not_contains "case 17: a create is not an overwrite" "$TR_SET" "scripts/new.sh"
assert_not_contains "case 17: …nor a removal" "$TR_SET" "roles/old.md"
assert_not_contains "case 17: …nor a blocked file, which Loom's own guard reports" "$TR_SET" "scripts/blocked.sh"
assert_not_contains "case 17: …nor an unchanged file, nor the summary's mid-line \"would be updated\"" "$TR_SET" "roles/minimal.md"
assert_not_contains "case 17: no detail survives into the set" "$TR_SET" "("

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
assert_contains "item 2's cross-check runs where the updater wrote" "$MD" 'git -C "$APPLY" diff --stat --cached'
assert_contains "the update block enters the landing checkout before the cwd-based resync rows" \
    "$LIFT_PREVIEW" 'cd "$LAND"'
assert_contains "the installer rows take the landing checkout as their target" "$LIFT_APPLY" 'install-anvil.sh "$LAND"'
assert_contains "the squad row takes the landing checkout as their target" \
    "$LIFT_APPLY" 'bash <SQUAD_HOME>/current/install.sh [--no-codex] [--no-link] "$LAND"'
assert_not_contains "no resync row invokes the script directly any more — every run goes through \$RESYNC (repo#1611)" \
    "$MD" '&& "$LAND/.loom/scripts/resync-installed.sh" --dry-run )'
assert_eq "no published block pipes the dry-run into sed, hiding its exit status behind sed's 0" "" \
    "$(grep -nE 'resync-installed\.sh" --dry-run \) \\' "$UPDATE_MD" || true)"
# repo#1614: a staging worktree may hold the only copy of an update, so no
# recovery step may discard one, and no two invocations may share a path.
assert_eq "no guide tells the operator to force-remove a staging worktree" "" \
    "$(grep -nE 'worktree remove[[:space:]]+(-f|--force)([[:space:]]|$)' "$UPDATE_MD" || true)"
assert_eq "the fixed staging path every invocation used to share is gone" "" \
    "$(grep -nF '/tmp/update-tools-loom-staging' "$UPDATE_MD" || true)"
assert_contains "the Loom row leaves an occupied --output path to the run that owns it, and starts fresh" "$MD" 'leave it intact, report it, and'
assert_contains "the Loom row says what the operator does when the apply held files back (exit 3)" "$MD" 'land the partial'
assert_contains "the landing guide names the overlap the fast-forward refuses" "$MD" 'uncommitted edit — or an'
# repo#1616: a git setting an operator carries must not change what lands.
assert_eq "every footprint status call lists untracked files explicitly — status.showUntrackedFiles=no hides a new file from a bare one" "" \
    "$(grep -nE 'status --porcelain([[:space:]]|$)' "$UPDATE_MD" | grep -v -- '--untracked-files=all' || true)"
assert_eq "both staging removals restore git's own untracked-file check, which status.showUntrackedFiles=no turns off" "2" \
    "$(grep -c -- '-c status.showUntrackedFiles=normal worktree remove "\$APPLY"' "$UPDATE_MD" || true)"
assert_contains "the fast-forward carries no autostash: merge.autoStash would stash a local overlap and exit 0 on a conflicted re-apply" "$MD" \
    'merge --ff-only --no-autostash --no-overwrite-ignore "$(git -C "$APPLY" rev-parse HEAD)"'
assert_contains "the recovery guidance says to inspect retained staging with untracked files listed" "$MD" \
    'git -C "$APPLY" status --untracked-files=all'
assert_contains "the recovery guidance says to move an ignored local overlap aside before retrying" "$MD" 'move the ignored file aside'
assert_contains "…and to retry with the same protections against autostash and ignored-file overwrite" "$MD" \
    'retry the merge (keep --no-autostash --no-overwrite-ignore)'
# repo#1619: Repo Skills' dry run spells an overwrite `would sync`, so a
# `would update`-only filter flagged nothing for it — a committed local patch
# was erased under "no local modifications".
assert_not_contains "the published filter no longer selects \`would update\` alone — Repo Skills never prints it" \
    "$MD" "sed -n 's/^[[:space:]]*would update[[:space:]]*//p'"
assert_contains "the prose names both tools' overwrite record" "$MD" '`would update <rel>` | `would sync <path>`'
assert_contains "the prose names how each tool reports a new file" "$MD" '`would create <rel>` | `would add <path>`'
assert_contains "…and a retirement, so \`would remove\` is no longer the only deletion the guide names" "$MD" \
    '`would remove <rel>` | `would drop <path>`'
assert_contains "the prose says why the pointer-block restamp is dropped rather than flagged" "$MD" 'version-token restamp'
assert_not_contains "step 4 no longer calls the update list a \`would update\` list" "$MD" 'normal `would update` list'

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
