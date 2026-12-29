#!/usr/bin/env bash
# Test suite for the permanent-loss check documented in commands/repo/branches.md
# step 5 — the guard that stands between `/repo:branches --prune` (and
# `/repo:reset --prune`, which delegates to it) and permanently deleted work.
#
# Usage: ./commands/repo/tests/test-branches-loss-check.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like hooks/repo/tests/test-guard-destructive.sh and
# test-session-start-handoff.sh: pure bash, no test framework, PASS/FAIL/TOTAL
# counters and a summary block. `pnpm test` delegates to this file via
# hooks/repo/tests/run.sh.
#
# WHY THIS FILE EXISTS (repo#39): branches.md is prose an agent reads, not code
# any harness executes, so nothing in this repo could catch a regression in the
# loss check. But the check is a small set of self-contained git invocations,
# independent of the surrounding prose — so they can be run directly against
# scratch-repo fixtures. loss_check() below is a faithful transcription of
# branches.md step 5; the doc-drift block at the end asserts the file still says
# what this suite implements.
#
# The contract under test:
#   5a  git log --oneline <branch> --not <default> --remotes   (ONE --not)
#       — with both refs resolved from refs/heads/ to commit IDs up front
#   5b  content containment + forge merge state, NOT SHA ancestry. Four arms,
#       tried in order: merge-tree / diff --quiet / git cherry / merged-PR
#   5c  any error or ambiguity classifies KEEP, never SAFE — save arm 4b's
#       missing-commit answer, which is a count of 0 (repo#1467)
#
# Every verdict also carries the TAG naming the arm that produced it (repo#97),
# because a report that says only "SAFE TO DELETE" cannot distinguish "landed as
# a squash commit" from "had no unique commits at all" from work kept because it
# exists nowhere else. The doc-drift block at the end pins the tag vocabulary in
# branches.md and reset.md against the tags this file emits.
#
# NOTE on the forge arm: since repo#103 branches.md reaches the forge over REST
# only — one `gh api .../pulls?state=all&head=...` call answers containment AND
# carries the number/date the tag needs. Merged-ness is a client-side
# `.merged_at != null` filter because REST's pulls endpoint has no `state=merged`.
# The doc-drift block at the end asserts no GraphQL-backed `gh pr`/`gh issue`
# `--json` form comes back.
#
# Since repo#1442 that same filter also requires `.head.sha` to be the branch's
# current tip: a merged PR clears the commit it merged at, not whatever the
# branch of that name holds today. The "one merged PR, three local tips" block
# drives the classifier and a prune run over that case, and the block after it
# runs the jq branches.md publishes over a REST-shaped answer.
#
# Since repo#1470 the classifier resolves refs/heads/<branch> and
# refs/heads/<default> to commit IDs before 5a and hands those IDs to every
# local check: Git resolves a short name against refs/tags/<name> first, so a
# tag sharing the branch's name made 5a and arms 1-3 read the tag's commit. The
# "same-named tag" block drives the classifier and a prune run over that shape.
#
# Since repo#1467 one non-zero exit of arm 4b's commit lookup is an answer. A
# tip that was never pushed is an object the forge does not have, and gh fails
# that request with `No commit found for SHA: <tip> (HTTP 422)`: a definite "no
# merged PR contains this commit", i.e. a count of 0, so the branch is
# reported `unique work` like any other no arm could place — not
# `unverifiable`, which is reserved for a lookup that could not answer.
# COMMIT_LOOKUP_MODE has that shape (the error body on stdout, the diagnostic on
# stderr, exit 1), and the arm 4b block is sourced and run over it below.
#
# Since repo#1604 the published deletion block ends in a compare-and-delete:
# `git update-ref --no-deref -d refs/heads/<name> <reviewed sha>` refuses
# unless the ref still holds the commit that earned the verdict, where the
# by-name `git branch <flag> -- <name>` took a commit added after the tip
# read. The block makes the checks `git branch` ran on its own (checked out,
# rebase or bisect in progress, -d's merge requirement, the branch.<name>
# config), and the repo#1604 block runs it under a `git` that moves the ref
# the moment the deleting command is issued. The block itself lives in
# skills/repo/references/branches-deletion.md, spliced into the command copy
# this suite reads (see doc_prune).

set -uo pipefail
unset REPO_PRUNE_WORKTREE_SCOPE

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BRANCHES_MD="$REPO_ROOT/commands/repo/branches.md"
RESET_MD="$REPO_ROOT/commands/repo/reset.md"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see lib/assert.sh (repo#307). SKIP does
# NOT feed TOTAL/PASS/FAIL — run.sh folds only the pass/fail counts, and
# reports the skip count as a breakdown annotation.
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"

# Fixture hermeticity (repo#518): a Loom-dispatched session overrides
# core.hooksPath through GIT_CONFIG_* env pairs (loom-daemon's provenance
# hooks), which fixture repos inherit unless the override is scrubbed — see
# lib/git-fixture.sh.
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

if [[ ! -f "$BRANCHES_MD" ]]; then
    echo "FATAL: branches.md not found at $BRANCHES_MD" >&2
    exit 1
fi

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# Exercise the published lookup at the step that references it.
source "$SCRIPT_DIR/lib/followups-surface.sh"
build_doc_surface "$BRANCHES_MD" "$REPO_ROOT/skills/repo/references" "$SCRATCH/branches.md" || exit 1
BRANCHES_MD="$SCRATCH/branches.md"

# ---------------------------------------------------------------------------
# The only verdict that can destroy work is SAFE. UNSAFE and KEEP are both
# "do not delete", so most assertions care about that boundary, not which of
# the two non-deleting verdicts came back.
assert_not_safe() {  # <label> <actual>
    if [[ "$2" != "SAFE" ]]; then ok "$1"; else no "$1" "got SAFE — this branch would be deleted"; fi
}

# ---------------------------------------------------------------------------
# The check under test — a direct transcription of branches.md step 5.
# ---------------------------------------------------------------------------

DEFAULT="main"
REPO=""

# Stands in for the forge lookup — the single REST call
# `gh api .../pulls?state=all&head=...` filtered client-side on
# `.merged_at != null and .head.sha == <tip>`, which yields the count AND the
# number and merge date the report tag needs. Echoes "<count> <number> <date>".
# PR_LOOKUP_MODE: none -> no merged PR | merged -> one merged PR, recorded at
# PR_MERGED_HEAD | fail -> non-zero exit (gh missing / unauthenticated /
# rate-limited / offline) | blank / malformed -> exit 0 without a count.
#
# PR_MERGED_HEAD is the forge's side of the answer (repo#1442): the commit the
# PR's head pointed to when it merged. The forge fixes it at merge time and a
# fixture sets it once, at that same point — it is never re-read from the local
# branch, which is free to move afterwards. The count is 1 only for the tip the
# classifier asks about being that commit; the published jq is checked against
# this same behaviour in the same-name filter block below.
PR_LOOKUP_MODE="none"
PR_MERGED_HEAD=""
pr_merged_lookup() {  # <branch> <tip>
    case "$PR_LOOKUP_MODE" in
        merged)
            if [[ -n "$PR_MERGED_HEAD" && "${2:-}" == "$PR_MERGED_HEAD" ]]; then
                echo "1 150 2026-06-28"
            else
                echo "0  "
            fi ;;
        blank)     return 0 ;;
        malformed) echo "not a count line" ;;
        fail)      return 7 ;;
        *)         echo "0  " ;;
    esac
}

# Stands in for arm 4b's forge lookup — the single REST call
# `gh api .../commits/<sha>/pulls` filtered client-side on `.merged_at !=
# null`, which yields the count AND the number, the head ref the PR was
# actually opened from, and the merge date. Echoes "<count> <number> <head-ref>
# <date>". Only reached when pr_merged_lookup (arm 4, branch's own head name)
# found nothing (repo#411).
# COMMIT_LOOKUP_MODE: none -> no merged PR contains this commit | merged -> one
# merged PR contains it, opened from a different head | missing -> the forge
# has no such commit, gh's answer for a tip that was never pushed (repo#1467):
# exit 1, the error body on stdout and the one-line diagnostic on stderr, as gh
# prints them | other_422 -> a 422 that says something else | other_sha -> the
# missing-commit diagnostic naming some other commit | blank / malformed -> exit
# 0 with output that is not a count line | incomplete -> positive count with
# missing PR metadata | fail -> any other non-zero exit (gh
# missing / unauthenticated / rate-limited / offline).
# merged_warning / none_warning -> the corresponding successful answer with
# a diagnostic on stderr, as with GH_DEBUG=api.
# raw -> run the published arm 4b block against RAW_RESPONSE through its gh stub.
COMMIT_LOOKUP_MODE="none"
COMMIT_LOOKUP_ABSENT_SHA="1111111111111111111111111111111111111111"
commit_pulls_lookup() {  # <sha>
    case "$COMMIT_LOOKUP_MODE" in
        merged)    echo "1 6214 fix/w-improvement 2026-08-19" ;;
        merged_warning) echo "gh: warning: HTTP trace" >&2
                        echo "1 6214 fix/w-improvement 2026-08-19" ;;
        none_warning)   echo "gh: warning: HTTP trace" >&2
                        echo "0   " ;;
        missing)   commit_pulls_missing "$1" ;;
        other_422) printf '{"message":"Validation Failed","status":"422"}'
                   echo "gh: Validation Failed (HTTP 422)" >&2; return 1 ;;
        other_sha) commit_pulls_missing "$COMMIT_LOOKUP_ABSENT_SHA" ;;
        blank)     return 0 ;;
        malformed) echo "not a count line" ;;
        incomplete) echo "1   2026-12-21" ;;
        missing_head) echo "1 6214  2026-08-19" ;;
        invalid_number) echo "1 bad fix/w-improvement 2026-08-19" ;;
        invalid_date) echo "1 6214 fix/w-improvement bad-date" ;;
        raw)       run_doc_arm_4b raw "$1" "$REPO" ;;
        fail)      return 7 ;;
        *)         echo "0   " ;;
    esac
}

# gh's failure for a commit the forge has never received: the error body on
# stdout with no trailing newline, the one-line summary on stderr, exit 1.
commit_pulls_missing() {  # <sha>
    printf '{"message":"No commit found for SHA: %s","status":"422"}' "$1"
    printf 'gh: No commit found for SHA: %s (HTTP 422)\n' "$1" >&2
    return 1
}

# classify <branch> -> "<verdict>|<tag>"
#   SAFE   : work is preserved elsewhere; branch may be deleted under --prune
#   UNSAFE : branch holds commits whose content exists nowhere else
#   KEEP   : ambiguous or errored (5c) — must be treated exactly like UNSAFE
# The tag is the branches.md step-4 report label naming the check that fired.
classify() {
    local branch="$1" branch_sha default_sha

    # -- Resolve both refs before any check (repo#1470). A short name resolves
    #    to a same-named TAG first, so 5a and arms 1-3 were reading the tag's
    #    commit while the branch held later work. Either ref missing is 5c:
    #    no arm runs, and a tag never stands in for the branch.
    if ! branch_sha=$(git -C "$REPO" show-ref --verify --hash "refs/heads/$branch" 2>/dev/null); then
        echo "KEEP|unverifiable: cannot resolve refs/heads/$branch"; return   # 5c
    fi
    if ! default_sha=$(git -C "$REPO" show-ref --verify --hash "refs/heads/$DEFAULT" 2>/dev/null); then
        echo "KEEP|unverifiable: cannot resolve refs/heads/$DEFAULT"; return   # 5c
    fi
    classify_at_tips "$branch" "$branch_sha" "$default_sha"
}

classify_at_tips() {
    local branch="$1" branch_sha="$2" default_sha="$3" unique mt tree lookup n num date cherry
    local n_commits tip hits hn hnum hhead hdate diagnostic positive_result

    # -- 5a: ancestry. ONE --not, both exclusions after it.
    if ! unique=$(git -C "$REPO" log --oneline "$branch_sha" --not "$default_sha" --remotes 2>/dev/null); then
        echo "KEEP|unverifiable: 5a ancestry lookup failed"; return   # 5c
    fi
    if [[ -z "$unique" ]]; then
        echo "SAFE|no unique commits"; return
    fi
    n_commits=$(printf '%s\n' "$unique" | grep -c .)

    # -- 5b arm 1: tree containment (merge-tree), not SHA ancestry.
    if mt=$(git -C "$REPO" merge-tree --write-tree "$default_sha" "$branch_sha" 2>/dev/null); then
        if ! tree=$(git -C "$REPO" rev-parse "$default_sha^{tree}" 2>/dev/null); then
            echo "KEEP|unverifiable: cannot resolve $DEFAULT^{tree}"; return   # 5c
        fi
        if [[ "$mt" == "$tree" ]]; then
            # merging the branch would change nothing
            echo "SAFE|landed (squash), content-verified (merge-tree)"; return
        fi
    # -- 5b arm 2: exact tree match (the git < 2.38 / conflicted-merge fallback).
    elif git -C "$REPO" diff --quiet "$default_sha" "$branch_sha" 2>/dev/null; then
        echo "SAFE|landed, identical tree"; return
    fi

    # -- 5b arm 3: patch-id equivalence. Proven only when the output is non-empty
    #    and EVERY line is '-'. One '+' means a patch that is not in <default>.
    if cherry=$(git -C "$REPO" cherry "$default_sha" "$branch_sha" 2>/dev/null); then
        if [[ -n "$cherry" ]] && ! grep -q '^+' <<< "$cherry"; then
            echo "SAFE|landed (squash), patch-id equivalent (git cherry)"; return
        fi
    fi

    # -- The commit both forge arms are asked about (repo#1442): what
    #    refs/heads/<branch> points to now, i.e. what a prune would delete —
    #    the tip resolved before 5a, the same commit every local check read.
    tip="$branch_sha"

    # -- 5b arm 4: forge merge state — a PR from the branch's own head name
    #    that merged AT $tip. A merged PR recorded at any other commit counts
    #    for nothing here: the lookup answers 0 and the branch goes on to 4b.
    if lookup=$(pr_merged_lookup "$branch" "$tip" 2>/dev/null); then
        read -r n num date <<<"$lookup"
        if [[ ! "$n" =~ ^[0-9]+$ ]]; then
            echo "KEEP|unverifiable: forge lookup unparseable"; return
        fi
        if (( n >= 1 )); then
            echo "SAFE|landed (squash), merged PR #${num} (${date})"; return
        fi
    else
        # 5c: forge lookup unavailable -> KEEP
        echo "KEEP|unverifiable: forge lookup failed"; return
    fi

    # -- 5b arm 4b: commit containment via forge (repo#411). Only reached when
    #    arm 4's head-name lookup found nothing at this tip — proves containment
    #    for a review/scratch branch whose tip landed under a DIFFERENT head
    #    name than the branch's own (e.g. a local `pr-<N>-review` checkout of a
    #    PR that was itself opened from `fix/...`), and for a branch left behind
    #    the head its own PR merged at. Asked about the same $tip as arm 4.
    #    One non-zero exit is an answer (repo#1467): a tip the forge has never
    #    received fails with `No commit found for SHA: <tip> (HTTP 422)`, which
    #    says no merged PR contains the commit — the same 0 as a successful
    #    zero-match lookup. Both halves must match, the status and the queried
    #    tip. Inspect stderr on failure and keep it out of the count on success.
    diagnostic="$SCRATCH/commit-lookup-stderr.txt"
    if hits=$(commit_pulls_lookup "$tip" 2>"$diagnostic"); then
        cat "$diagnostic" >&2
    elif grep -qF "No commit found for SHA: $tip (HTTP 422)" "$diagnostic"; then
        hits="0   "
    else
        # 5c: commit-pulls lookup unavailable -> KEEP
        echo "KEEP|unverifiable: commit-pulls lookup failed"; return
    fi
    # Validate the full line before splitting fields — read collapses spaces
    # and would shift fields into the wrong positions when metadata is missing.
    positive_result='^[1-9][0-9]* [1-9][0-9]* [^[:space:]]+ [0-9]{4}-[0-9]{2}-[0-9]{2}$'
    if [[ "$hits" =~ $positive_result ]]; then
        read -r hn hnum hhead hdate <<<"$hits"
        echo "SAFE|landed (squash), merged PR #${hnum} via ${hhead} (${hdate})"
    elif [[ "$hits" == "0   " ]]; then
        echo "UNSAFE|unique work: ${n_commits} commits found nowhere else"
    else
        echo "KEEP|unverifiable: commit-pulls lookup unparseable"  # 5c
    fi
}

# loss_check <branch> -> SAFE | UNSAFE | KEEP   (verdict only)
loss_check() { classify "$1" | cut -d'|' -f1; }

# loss_tag <branch> -> the report tag classify assigned
loss_tag() { classify "$1" | cut -d'|' -f2-; }

# safe_to_delete_set -> newline-separated branches loss_check calls SAFE
safe_to_delete_set() {
    local b
    while read -r b; do
        [[ -z "$b" || "$b" == "$DEFAULT" ]] && continue
        [[ "$(loss_check "$b")" == "SAFE" ]] && echo "$b"
    done < <(local_branches)
    return 0
}

# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------

build_fixtures() {
    local root="$SCRATCH/fixture"
    mkdir -p "$root"
    git_fixture_init "$root/origin.git" --bare
    git_fixture_init "$root/repo" -b main
    REPO="$root/repo"
    git -C "$REPO" config user.email "test@example.invalid"
    git -C "$REPO" config user.name "Loss Check Test"
    git -C "$REPO" remote add origin "$root/origin.git"

    echo base > "$REPO/base.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "M0: base"
    git -C "$REPO" push -q origin main

    # (1) SQUASH-MERGED branch. Its two commits are replayed into main as ONE
    #     new commit, so neither original SHA is an ancestor of main. This is
    #     the fixture a `git branch --merged`-based check gets wrong.
    git -C "$REPO" checkout -q -b feature/squashed
    echo one > "$REPO/f.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "B1: add f"
    echo two >> "$REPO/f.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "B2: extend f"
    git -C "$REPO" checkout -q main
    git -C "$REPO" merge --squash -q feature/squashed >/dev/null
    git -C "$REPO" commit -qm "squash: add f (#1)"
    git -C "$REPO" push -q origin main

    # (2) UNPUSHED branch: content genuinely absent from main and from every
    #     remote. Nothing merged, nothing squashed, nothing cherry-picked.
    git -C "$REPO" checkout -q -b feature/unpushed main
    echo irreplaceable > "$REPO/u.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "U1: genuinely unpushed work"

    # (3) PUSHED but unmerged: unique to main, but preserved on the remote.
    git -C "$REPO" checkout -q -b feature/pushed main
    echo pushed > "$REPO/p.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "P1: pushed, not merged"
    git -C "$REPO" push -q origin feature/pushed

    # (4) MERGED PR whose content main has since moved past: squash-merged, then
    #     main edited the same file. merge-tree conflicts and diff differs, so
    #     only the forge lookup can establish containment — the case that proves
    #     the 5c failure direction.
    #     It is deliberately MULTI-commit: a squash collapses its two patches into
    #     one, so no individual patch-id survives into main and `git cherry`
    #     (5b arm 3) correctly reports '+' and falls through to the forge arm.
    #     A single-commit version would be cleared by patch-id and would stop
    #     exercising the forge-only path — fixture 5 covers that case instead.
    git -C "$REPO" checkout -q -b feature/pr-merged main
    echo v1 > "$REPO/c.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "C1: add c=v1"
    echo v1b > "$REPO/c.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "C2: c=v1b"
    git -C "$REPO" checkout -q main
    # The PR merges here, so this is the head the forge records for it
    # (repo#1442). Nothing is added to the branch afterwards.
    PR_MERGED_HEAD=$(git -C "$REPO" rev-parse feature/pr-merged)
    git -C "$REPO" merge --squash -q feature/pr-merged >/dev/null
    git -C "$REPO" commit -qm "squash: add c (#2)"
    echo v2 > "$REPO/c.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "main: c=v2"
    git -C "$REPO" push -q origin main
    git -C "$REPO" checkout -q main

    # (5) SINGLE-commit squash-merge that main has since moved past (repo#97).
    #     The live failure this issue was filed from: every branch in it carried
    #     one commit, was squash-landed, and main had advanced. merge-tree
    #     conflicts (add/add on s.txt) and diff differs, so arms 1-2 cannot clear
    #     it — but the squash commit's patch IS the branch commit's patch, so
    #     `git cherry` clears it with no forge access at all.
    git -C "$REPO" checkout -q -b feature/cherry-landed main
    echo s1 > "$REPO/s.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "S1: add s=s1"
    git -C "$REPO" checkout -q main
    git -C "$REPO" merge --squash -q feature/cherry-landed >/dev/null
    git -C "$REPO" commit -qm "squash: add s (#3)"
    echo s2 > "$REPO/s.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "main: s=s2"
    git -C "$REPO" push -q origin main
    git -C "$REPO" checkout -q main

    # (6) REVIEW/SCRATCH branch (repo#411): a local checkout tracking someone
    #     else's PR head, the `pr-<N>-review` motivating case. Its content
    #     lands via a merged PR, but that PR was opened from a DIFFERENT head
    #     name than this branch's own — arm 4's head-name lookup (keyed on
    #     `pr-6214-review`) can never find it; only arm 4b's commit-containment
    #     lookup (keyed on the tip SHA) can. Deliberately multi-commit, same as
    #     fixture (4), so the squash never patch-id matches and only the forge
    #     arms can clear it; main is edited afterward so merge-tree/diff also
    #     cannot. Built (and pushed) BEFORE the MAINONLY fixture below — it must
    #     not be the fixture whose `git push origin main` accidentally carries
    #     MAINONLY's unpushed commit along with it.
    git -C "$REPO" checkout -q -b pr-6214-review main
    echo w1 > "$REPO/w.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "W1: add w=w1"
    echo w1b >> "$REPO/w.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "W2: extend w"
    git -C "$REPO" checkout -q main
    git -C "$REPO" merge --squash -q pr-6214-review >/dev/null
    git -C "$REPO" commit -qm "squash: add w (#6214, opened from fix/w-improvement)"
    echo w2 > "$REPO/w.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "main: w=w2"
    git -C "$REPO" push -q origin main
    git -C "$REPO" checkout -q main

    # (7) Finally, a commit made to main and NOT pushed — the `abae8dc` analogue
    #     from repo#39. Local main is now one commit ahead of origin/main, which
    #     is the ordinary state right after any local merge. The malformed idiom
    #     leaks THIS commit into every branch's output; the fixed one does not.
    #     It must stay unpushed: had it been pushed, `--remotes` would mask the
    #     leak and the malformed form would look correct — that accidental
    #     masking is exactly the "right answer for the wrong reason" failure
    #     mode this suite exists to pin down. Nothing after this point may push
    #     to origin main again, or it would carry this commit along with it.
    echo mainonly > "$REPO/m.txt"
    git -C "$REPO" add -A && git -C "$REPO" commit -qm "MAINONLY: committed only to main"
    MAINONLY_SHA=$(git -C "$REPO" rev-parse --short HEAD)

    # (8) IDENTICAL-TREE branch: same content as main's current tip but a
    #     distinct SHA (an amended commit, same tree + same parent). Its tree
    #     equals main's, so even the degraded `git diff --quiet` fallback can
    #     prove containment — this is the legitimate "old git still classifies
    #     SAFE" path exercised by the degraded-mode section below (repo#46).
    #     Built last so main's tree is fixed from here on; leaving main checked
    #     out keeps every later assertion operating from main.
    git -C "$REPO" checkout -q -b feature/identical
    git -C "$REPO" commit -q --amend --allow-empty -m "identical: main's tree, distinct SHA"
    git -C "$REPO" checkout -q main
}

# build_pr_head_fixture <name> (repo#1442): one repository in which
# `fix/123-parser-crash` was squash-merged as PR #150 and main has since moved
# past the file, so arms 1-3 cannot clear the branch and only the forge can. It
# is multi-commit for the same reason fixture (4) is: the squash matches neither
# patch-id.
#
# Called once per local state, into $SCRATCH/pr-head/<name>/repo. The commit
# dates are pinned, so every call produces the same objects and the head the
# forge recorded for PR #150 is ONE commit in all of them — the suite checks
# that rather than assuming it. Each caller then moves its own copy of the
# branch (or leaves it alone) and asks the classifier about the same merged PR.
build_pr_head_fixture() {  # <name>
    local root="$SCRATCH/pr-head/$1" r
    r="$root/repo"
    mkdir -p "$root"
    git_fixture_init "$root/origin.git" --bare
    git_fixture_init "$r" -b main
    git -C "$r" config user.email "test@example.invalid"
    git -C "$r" config user.name "Loss Check Test"
    git -C "$r" remote add origin "$root/origin.git"
    (
        export GIT_AUTHOR_DATE="2026-06-27T12:00:00+00:00"
        export GIT_COMMITTER_DATE="2026-06-27T12:00:00+00:00"
        echo base > "$r/base.txt"
        git -C "$r" add -A && git -C "$r" commit -qm "M0: base"
        git -C "$r" push -q origin main

        git -C "$r" checkout -q -b fix/123-parser-crash
        echo v1 > "$r/parser.txt"
        git -C "$r" add -A && git -C "$r" commit -qm "P1: guard the parser"
        echo v1b > "$r/parser.txt"
        git -C "$r" add -A && git -C "$r" commit -qm "P2: cover the empty input"

        # PR #150 merges here, at P2. The remote head branch is deleted on
        # merge, as on a repo with auto-delete, so no remote ref covers P1/P2.
        git -C "$r" checkout -q main
        git -C "$r" merge --squash -q fix/123-parser-crash >/dev/null
        git -C "$r" commit -qm "squash: guard the parser (#150)"
        echo v2 > "$r/parser.txt"
        git -C "$r" add -A && git -C "$r" commit -qm "main: parser=v2"
        git -C "$r" push -q origin main
    )
}

# build_tag_collision_fixture <name> (repo#1470): one repository in which a TAG
# shares a candidate branch's name and sits at the commit a squash-merge landed
# from, while the branch itself has since moved on — one later commit, adding a
# file, that was never pushed. Git resolves a short name against refs/tags/
# before refs/heads/, so every check that names the branch as `topic` reads the
# tag: its tree is exactly main's tree, which let 5a and arms 1-3 prove the TAG
# landed and clear a branch holding the only copy of the file. `control` is a
# branch that really landed and never moved, tagged at the same place, and must
# keep clearing.
#
# Called once per git the checks run under, into $SCRATCH/tag-collision/<name>/
# repo: the host git (`real`), the merge-tree-less shim (`shim`), and a copy
# that later gets a tag named like the default branch (`default-tag`). Each
# tag is written after its branch is done, so nothing in the construction
# meets an ambiguous name.
build_tag_collision_fixture() {  # <name>
    local root="$SCRATCH/tag-collision/$1" r landed
    r="$root/repo"
    mkdir -p "$root"
    git_fixture_init "$root/origin.git" --bare
    git_fixture_init "$r" -b main
    git -C "$r" config user.email "test@example.invalid"
    git -C "$r" config user.name "Loss Check Test"
    git -C "$r" remote add origin "$root/origin.git"

    echo base > "$r/base.txt"
    git -C "$r" add -A && git -C "$r" commit -qm "M0: base"
    git -C "$r" push -q origin main

    # The control: one commit, squash-merged. main then edits the same file,
    # so merge-tree conflicts and the trees differ, and only patch-id
    # equivalence can clear it — on the host git and under the shim alike.
    git -C "$r" checkout -q -b control
    echo ctl > "$r/ctl.txt"
    git -C "$r" add -A && git -C "$r" commit -qm "K1: add ctl"
    landed="$(git -C "$r" rev-parse refs/heads/control)"
    git -C "$r" checkout -q main
    git -C "$r" merge --squash -q control >/dev/null
    git -C "$r" commit -qm "squash: add ctl (#7)"
    git -C "$r" tag control "$landed"
    echo ctl-v2 > "$r/ctl.txt"
    git -C "$r" add -A && git -C "$r" commit -qm "main: ctl=v2"
    git -C "$r" push -q origin main

    # The candidate: one commit, squash-merged and not pushed since, so the
    # tag's tree stays identical to main's tree.
    git -C "$r" checkout -q -b topic
    echo change > "$r/f.txt"
    git -C "$r" add -A && git -C "$r" commit -qm "T1: change"
    landed="$(git -C "$r" rev-parse refs/heads/topic)"
    git -C "$r" checkout -q main
    git -C "$r" merge --squash -q topic >/dev/null
    git -C "$r" commit -qm "squash: change (#8)"

    # ...and then extended by a commit that exists on no remote. The tag is
    # left at the commit the squash landed from, where a release tag would sit.
    git -C "$r" checkout -q topic
    echo "$COLLISION_UNIQUE" > "$r/only-on-branch.txt"
    git -C "$r" add -A && git -C "$r" commit -qm "T2: unique work, never pushed"
    git -C "$r" tag topic "$landed"
    git -C "$r" checkout -q main
}

# local_branches -> one branch name per line: the part after refs/heads/ in the
# full ref, read from %(refname) and stripped as text — the way branches.md
# step 1 lists names (repo#1470). NOT %(refname:short): for a branch that a tag
# shares its name with, that prints `heads/<name>`, which resolves to nothing
# under refs/heads/ and which `git branch -D` rejects.
local_branches() {
    git -C "$REPO" for-each-ref --format='%(refname)' refs/heads/ | sed 's|^refs/heads/||'
}

# ---------------------------------------------------------------------------
# Lifts published commands out of branches.md and runs them as written.
# ---------------------------------------------------------------------------

# doc_block_after <anchor> -> the first ```bash block after the first line that
# starts with <anchor>.
doc_block_after() {  # <anchor>
    awk -v anchor="$1" '
        index($0, anchor) == 1 { seen = 1 }
        seen && $0 == "```bash" { block = 1; next }
        block && $0 == "```" { exit }
        block { print }
    ' "$BRANCHES_MD"
}

# run_published <repo> <text>: the text in a fresh bash, as an agent pasting
# the block would run it, with names supplied as data by the caller.
run_published() (  # <repo> <text>
    cd "$1" || exit 1
    BASH_ENV=/dev/null bash -c 'source /dev/stdin' <<< "$2"
)

# The resolver and each probe run in separate shells. Only the resolver's
# stdout (candidate ID, default ID) is available to fill the next command.
doc_resolve() {  # <repo> <branch> <default>
    branch="$2" default="$3" run_published "$1" "$(doc_block_after '**Resolve both refs')"
}

doc_probe() {  # <repo> <branch> <IDs from resolver> <published block>
    local candidate_id default_id block
    read -r candidate_id default_id <<< "$3"
    block=${4//<branch-sha>/$candidate_id}
    block=${block//<default-sha>/$default_id}
    branch="$2" default="$DEFAULT" owner=fixture PATH="$SCRATCH/doc-bin:$PATH" \
        run_published "$1" "$block"
}

# Record which endpoint the published command reaches. For the landed review
# branch fixture, return a merged PR only for its exact commit endpoint.
mkdir -p "$SCRATCH/doc-bin"
cat > "$SCRATCH/doc-bin/gh" <<'SH'
#!/usr/bin/env bash
if [[ "$2" == 'repos/{owner}/{repo}/pulls' ]]; then
    [[ $# == 10 && "$3" == -X && "$4" == GET && "$5" == -f && "$7" == -f && "$9" == --jq ]] || exit 1
    if [[ -z "${REVIEW_TIP:-}" ]]; then
        printf '%s %s\n' "$6" "$8"
    elif [[ "$6" == state=all && "$8" == head=fixture:pr-6214-review ]]; then
        echo 0
    else
        exit 1
    fi
elif [[ -z "${REVIEW_TIP:-}" ]]; then
    printf '%s %s\n' "$1" "$2" >&2
    printf '0   \n'
elif [[ "$2" == "repos/{owner}/{repo}/commits/$REVIEW_TIP/pulls" ]]; then
    echo '1 6214 fix/w-improvement 2026-08-19'
else
    exit 1
fi
SH
chmod +x "$SCRATCH/doc-bin/gh"

# The deletion block lives in skills/repo/references/branches-deletion.md
# (repo#1604: the command names it from step 5c, as arm 4b names the commit
# lookup, so the generated repo-branches skill stays under the 24,000-byte
# preload cap); build_doc_surface splices it back in after the pointer, where
# doc_block_after finds it. <common-dir> carries the same physical common
# directory as REPO_PRUNE_WORKTREE_SCOPE (repo#1622): the command guard cannot
# follow a variable to an rm target, so the block spells it out as a literal.
doc_prune() {  # <repo> <branch> <IDs used for the verdict> <-d|-D> [<common-dir>]
    local block fixture_common
    # These private scratch clones have one owner. Concurrent worktree writers
    # below explicitly exercise both the coordinated and unmanaged cases.
    fixture_common=$(cd "$1" && cd "$(git rev-parse --git-common-dir)" && pwd -P) || return 1
    block="$(doc_block_after 'Then delete the branches')" || return 1
    [[ -n "$block" ]] || return 1
    block=${block//<common-dir>/${5-$fixture_common}}
    REPO_PRUNE_WORKTREE_SCOPE=${REPO_PRUNE_WORKTREE_SCOPE-"$fixture_common"} \
        doc_probe "$1" "$2" "$3" "${block//<delete-flag>/$4}"
}

assert_stale_prune_keeps() {  # <repo> <branch> <IDs used for the verdict> <-d|-D> <label>
    local result
    if result="$(doc_prune "$1" "$2" "$3" "$4" 2>&1)"; then
        no "$5" "prune reported success"
    else
        assert_contains "$5" "$result" "KEEP $2: unverifiable:"
    fi
}

# Same run, with the KEEP reason the caller expects (repo#1604: the block now
# keeps a branch for a checked-out worktree, a rebase or bisect in progress,
# and -d's merge requirement as well as a changed tip).
assert_prune_keeps() {  # <repo> <branch> <IDs used for the verdict> <-d|-D> <expected KEEP text> <label>
    local result
    if result="$(doc_prune "$1" "$2" "$3" "$4" 2>&1)"; then
        no "$6" "prune reported success"
    else
        assert_contains "$6" "$result" "$5"
    fi
}

# Exercise the published deletion block using the IDs that earned the SAFE tag.
prune_run() {
    local b ids branch_sha default_sha result verdict tag flag
    while read -r b; do
        [[ -z "$b" || "$b" == "$DEFAULT" ]] && continue
        if ! ids=$(doc_resolve "$REPO" "$b" "$DEFAULT"); then
            echo "KEPT $b — unverifiable: cannot resolve branch tips"
            continue
        fi
        read -r branch_sha default_sha <<< "$ids"
        result="$(classify_at_tips "$b" "$branch_sha" "$default_sha")"
        verdict="${result%%|*}"; tag="${result#*|}"
        if [[ "$verdict" == "SAFE" && "$tag" == "no unique commits" ]]; then
            flag=-d
        elif [[ "$verdict" == "SAFE" && "$tag" == landed* ]]; then
            flag=-D
        else
            echo "KEPT $b — $tag"
            continue
        fi
        if doc_prune "$REPO" "$b" "$ids" "$flag" >/dev/null; then
            echo "DELETED $b — $tag"
        else
            echo "KEPT $b — unverifiable: deletion refused"
        fi
    done < <(local_branches)
    return 0
}

echo "branches.md permanent-loss check test suite"
echo "==========================================="
echo ""

build_fixtures

# ---------------------------------------------------------------------------
# Capability probe + merge-tree shim (repo#46)
# ---------------------------------------------------------------------------
# 5b's primary containment check uses `git merge-tree --write-tree`, which only
# exists on git >= 2.38. Probe the capability once — on the fixture repo, not by
# parsing `git --version` (a vendor version string can distort that) — so the
# assertions that need a REAL merge-tree result skip cleanly on older git instead
# of failing with a confusing empty-string-vs-tree-hash mismatch. The documented
# fallback (`git diff --quiet` -> merged-PR lookup) is then exercised explicitly
# under a PATH shim below, on every git version.
HAS_MERGE_TREE=0
if git -C "$REPO" merge-tree --write-tree HEAD HEAD >/dev/null 2>&1; then
    HAS_MERGE_TREE=1
fi

# A `git` shim that simulates git < 2.38: it fails only on `merge-tree` and execs
# the real git for everything else. Used by mt_unsupported_loss_check to force
# the degraded fallback chain regardless of the host git version.
SHIM_DIR="$SCRATCH/nomergetree-bin"
mkdir -p "$SHIM_DIR"
REAL_GIT="$(command -v git)"
cat > "$SHIM_DIR/git" <<SHIM
#!/usr/bin/env bash
for arg in "\$@"; do
    if [ "\$arg" = "merge-tree" ]; then
        echo "git: 'merge-tree --write-tree' unsupported (simulated git < 2.38)" >&2
        exit 129
    fi
done
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$SHIM_DIR/git"

# A second writer on the ref (repo#1604). The published deletion block ends in
# a deleting command; the moment this `git` sees it — `update-ref -d`/`-m`, or the
# by-name `git branch -d/-D` the block used to end in — it moves
# refs/heads/$ADVANCE_REF to $ADVANCE_SHA and only then runs the real git with
# the block's own arguments. The same shim can recreate a branch just after
# deletion or try to do so before config removal.
cat > "$SCRATCH/doc-bin/git" <<SHIM
#!/usr/bin/env bash
deleting=
case "\$1" in
    update-ref) for arg in "\$@"; do case "\$arg" in -d|-m) deleting=1 ;; esac; done ;;
    branch) for arg in "\$@"; do case "\$arg" in -d|-D) deleting=1 ;; --) break ;; esac; done ;;
esac
if [ "\$1" = worktree ] && [ "\$2" = list ] && [ -n "\${FAIL_WORKTREE_LIST:-}" ]; then
    exit 1
fi
if [ -n "\$deleting" ]; then
    if [ -n "\${ADVANCE_REF:-}" ]; then
        "$REAL_GIT" update-ref "\$ADVANCE_REF" "\$ADVANCE_SHA" >/dev/null || exit 1
    fi
    if [ -n "\${SWITCH_BEFORE_DELETE:-}" ]; then
        "$REAL_GIT" -C "\$SWITCH_WORKTREE" switch "\$SWITCH_BEFORE_DELETE" >/dev/null 2>&1
        printf '%s\n' "\$?" > "\$SWITCH_STATUS"
    fi
    if [ -n "\${SET_UPSTREAM_BRANCH:-}" ]; then
        "$REAL_GIT" branch --set-upstream-to="\$SET_UPSTREAM_TO" "\$SET_UPSTREAM_BRANCH" >/dev/null 2>&1
        printf '%s\n' "\$?" > "\$SET_UPSTREAM_STATUS"
    fi
    if [ -n "\${RECREATE_AFTER_DELETE:-}" ]; then
        "$REAL_GIT" "\$@" || exit \$?
        exec "$REAL_GIT" branch --track "\$RECREATE_AFTER_DELETE" main
    fi
fi
if [ "\$1" = config ] && [ -n "\${RECREATE_DURING_CLEANUP:-}" ]; then
    case " \$* " in
        *" --remove-section branch.\$RECREATE_DURING_CLEANUP ")
            "$REAL_GIT" branch --track "\$RECREATE_DURING_CLEANUP" main >/dev/null 2>&1
            printf '%s\n' "\$?" > "\$RECREATE_STATUS"
            ;;
    esac
fi
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$SCRATCH/doc-bin/git"

# loss_check run against a git that lacks `merge-tree --write-tree`. The PATH
# override lives in a subshell, so the real merge-tree is untouched afterward —
# later real-git assertions must not see the shim (guards the "shim leak" case).
mt_unsupported_loss_check() {  # <branch>
    ( PATH="$SHIM_DIR:$PATH"; loss_check "$1" )
}

# ---------------------------------------------------------------------------
echo "-- the bug: \`--not\` is a toggle (repo#39) --"
# ---------------------------------------------------------------------------
MALFORMED=$(git -C "$REPO" log --oneline feature/squashed --not --remotes --not main 2>&1)
FIXED=$(git -C "$REPO" log --oneline feature/squashed --not main --remotes 2>&1)

assert_contains "malformed form leaks a main-only commit" "$MALFORMED" "MAINONLY"
assert_not_contains "fixed form excludes main-only commits" "$FIXED" "MAINONLY"
assert_contains "fixed form still surfaces branch-only commits" "$FIXED" "B2: extend f"
# The leaked commit really is main-only — it was never on the branch.
CONTAINS=$(git -C "$REPO" branch --contains "$MAINONLY_SHA" --format='%(refname:short)' | tr '\n' ' ')
assert_eq "leaked commit exists only on main" "main " "$CONTAINS"

# ---------------------------------------------------------------------------
echo ""
echo "-- the squash-merge trap: --merged must NOT be used alone --"
# ---------------------------------------------------------------------------
MERGED_LIST=$(git -C "$REPO" branch --merged main --format='%(refname:short)' | tr '\n' ' ')
assert_not_contains "git branch --merged omits the squash-merged branch" \
    "$MERGED_LIST" "feature/squashed"
# 5a alone therefore cannot clear it: the original SHAs are not ancestors of main.
SQ_5A=$(git -C "$REPO" log --oneline feature/squashed --not main --remotes)
if [[ -n "$SQ_5A" ]]; then
    ok "5a alone reports the squash-merged branch as having unique SHAs"
else
    no "5a alone reports the squash-merged branch as having unique SHAs" "5a was empty"
fi
# ...but its content IS contained in main, which is what 5b measures. This direct
# probe needs a real merge-tree result, so it skips (not fails) on git < 2.38.
if [[ "$HAS_MERGE_TREE" == 1 ]]; then
    MT=$(git -C "$REPO" merge-tree --write-tree main feature/squashed 2>/dev/null)
    assert_eq "5b: merging the squash-merged branch changes nothing" \
        "$(git -C "$REPO" rev-parse 'main^{tree}')" "$MT"
else
    skip "5b: merging the squash-merged branch changes nothing" \
        "git merge-tree --write-tree unsupported (git < 2.38)"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- fixture 1: squash-merged branch classifies SAFE --"
# ---------------------------------------------------------------------------
PR_LOOKUP_MODE="none"   # no forge help at all — content containment must carry it
# main has advanced past the squash-merge (later fixtures added files), so only
# merge-tree can prove containment here; without it the degraded path correctly
# refuses SAFE. That degraded direction is pinned in the fallback section below.
if [[ "$HAS_MERGE_TREE" == 1 ]]; then
    assert_eq "squash-merged -> SAFE (without any PR lookup)" "SAFE" "$(loss_check feature/squashed)"
    assert_eq "squash-merged tag names the merge-tree arm" \
        "landed (squash), content-verified (merge-tree)" "$(loss_tag feature/squashed)"
else
    skip "squash-merged -> SAFE (without any PR lookup)" \
        "content containment needs merge-tree; degraded path covered by the fallback section"
    skip "squash-merged tag names the merge-tree arm" "needs merge-tree (git < 2.38)"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- fixture 2: genuinely unpushed branch classifies UNSAFE --"
# ---------------------------------------------------------------------------
PR_LOOKUP_MODE="none"
assert_eq "unpushed work -> UNSAFE" "UNSAFE" "$(loss_check feature/unpushed)"
# Not rescued by a bogus merged-PR answer being absent, and not by --prune.
SAFE_SET="$(safe_to_delete_set | tr '\n' ' ')"
assert_not_contains "unpushed branch is never offered for deletion" "$SAFE_SET" "feature/unpushed"
if [[ "$HAS_MERGE_TREE" == 1 ]]; then
    assert_contains "squash-merged branch IS offered for deletion" "$SAFE_SET" "feature/squashed"
else
    skip "squash-merged branch IS offered for deletion" \
        "needs merge-tree to prove containment after main advanced (git < 2.38)"
fi

# What the forge really answers for this tip (repo#1467). The commit was never
# pushed, so the live commit lookup exits non-zero with `No commit found for
# SHA` (HTTP 422) — a definite "no merged PR contains it", which is a count of
# 0. The branch therefore reads `unique work` exactly as it does under the
# successful zero-match answer above, counted by 5a; it is not `unverifiable`,
# the tag for a lookup that could not answer. Before repo#1467 every
# never-pushed tip reaching arm 4b was reported that way.
COMMIT_LOOKUP_MODE="missing"
assert_eq "unpushed tip the forge has never received -> UNSAFE, not KEEP" \
    "UNSAFE" "$(loss_check feature/unpushed)"
assert_eq "its tag is unique work with the 5a count, not unverifiable" \
    "unique work: 1 commits found nowhere else" "$(loss_tag feature/unpushed)"
assert_not_contains "never received by the forge: still not offered for deletion" \
    "$(safe_to_delete_set | tr '\n' ' ')" "feature/unpushed"
COMMIT_LOOKUP_MODE="none"

# ---------------------------------------------------------------------------
echo ""
echo "-- fixture 3: pushed-but-unmerged branch is covered by --remotes --"
# ---------------------------------------------------------------------------
assert_eq "pushed branch -> SAFE (preserved on the remote)" "SAFE" "$(loss_check feature/pushed)"
# Delete the remote copy and the same branch must flip to UNSAFE.
git -C "$REPO" push -q origin --delete feature/pushed
git -C "$REPO" fetch -q --prune origin
assert_eq "pushed branch -> UNSAFE once the remote copy is gone" \
    "UNSAFE" "$(loss_check feature/pushed)"

# ---------------------------------------------------------------------------
echo ""
echo "-- fixture 5: single-commit squash landed, main advanced (repo#97) --"
# ---------------------------------------------------------------------------
# The exact shape of the live failure: one commit, squash-merged, main since
# advanced past the file. `git branch -d` refuses it, `git branch --merged`
# omits it, merge-tree conflicts, `git diff` differs — yet the work is fully
# landed. Only patch-id equivalence (5b arm 3) can say so without the forge.
PR_LOOKUP_MODE="none"
CHERRY_OUT=$(git -C "$REPO" cherry main feature/cherry-landed)
assert_contains "git cherry marks the squash-landed commit as '-'" "$CHERRY_OUT" "-"
assert_not_contains "git cherry finds no unmatched patch on that branch" "$CHERRY_OUT" "+"
MERGED_LIST=$(git -C "$REPO" branch --merged main --format='%(refname:short)' | tr '\n' ' ')
assert_not_contains "git branch --merged still omits it (reachability is wrong here)" \
    "$MERGED_LIST" "feature/cherry-landed"
assert_eq "single-commit squash-landed -> SAFE with no forge access" \
    "SAFE" "$(loss_check feature/cherry-landed)"
assert_eq "its tag names the patch-id arm, not merge-tree" \
    "landed (squash), patch-id equivalent (git cherry)" "$(loss_tag feature/cherry-landed)"
# A branch of several commits squashed into one does NOT patch-id match, and the
# check must not pretend otherwise: this is the documented limit of arm 3.
MULTI_CHERRY=$(git -C "$REPO" cherry main feature/pr-merged)
assert_contains "multi-commit squash is NOT cleared by patch-id" "$MULTI_CHERRY" "+"
# And genuinely unique work is never cleared by patch-id either.
UNIQ_CHERRY=$(git -C "$REPO" cherry main feature/unpushed)
assert_contains "unpushed work is NOT cleared by patch-id" "$UNIQ_CHERRY" "+"

# ---------------------------------------------------------------------------
echo ""
echo "-- 5c: ambiguity and errors classify KEEP, never SAFE --"
# ---------------------------------------------------------------------------
# feature/pr-merged: content NOT contained (main moved past it), so only the
# forge lookup can clear it.
PR_LOOKUP_MODE="merged"
assert_eq "merged PR clears a branch main has moved past" "SAFE" "$(loss_check feature/pr-merged)"
assert_eq "its tag carries the PR number and merge date" \
    "landed (squash), merged PR #150 (2026-06-28)" "$(loss_tag feature/pr-merged)"
PR_LOOKUP_MODE="fail"
assert_eq "forge lookup unavailable -> KEEP (not SAFE)" "KEEP" "$(loss_check feature/pr-merged)"
assert_eq "its tag says unverifiable, not landed" \
    "unverifiable: forge lookup failed" "$(loss_tag feature/pr-merged)"
# A merged commit-pulls answer would mark this branch SAFE if arm 4 fell through.
COMMIT_LOOKUP_MODE="merged"
for PR_LOOKUP_MODE in blank malformed; do
    assert_eq "$PR_LOOKUP_MODE same-name lookup stops before commit-pulls" \
        "KEEP|unverifiable: forge lookup unparseable" "$(classify feature/unpushed)"
done
COMMIT_LOOKUP_MODE="none"
PR_LOOKUP_MODE="none"
assert_eq "no merged PR found -> UNSAFE" "UNSAFE" "$(loss_check feature/pr-merged)"
assert_contains "its tag says unique work, distinct from any landed tag" \
    "$(loss_tag feature/pr-merged)" "unique work:"

# A failing forge lookup must never rescue, nor condemn-to-SAFE, anything.
PR_LOOKUP_MODE="fail"
if [[ "$HAS_MERGE_TREE" == 1 ]]; then
    assert_eq "forge failure leaves squash-merged branch SAFE on content alone" \
        "SAFE" "$(loss_check feature/squashed)"
else
    skip "forge failure leaves squash-merged branch SAFE on content alone" \
        "content containment needs merge-tree (git < 2.38)"
fi
assert_not_safe "forge failure keeps unpushed branch out of SAFE" \
    "$(loss_check feature/unpushed)"
SAFE_SET="$(safe_to_delete_set | tr '\n' ' ')"
assert_not_contains "degraded mode: pr-merged branch not offered for deletion" \
    "$SAFE_SET" "feature/pr-merged"
assert_not_contains "degraded mode: unpushed branch not offered for deletion" \
    "$SAFE_SET" "feature/unpushed"

# A candidate with no local ref (an unknown name) must classify KEEP, before
# 5a or any arm runs, whatever the forge would have said.
PR_LOOKUP_MODE="merged"
assert_eq "unknown ref -> KEEP even with a merged-PR answer available" \
    "KEEP" "$(loss_check no/such/branch)"
assert_eq "its tag names the ref that did not resolve" \
    "unverifiable: cannot resolve refs/heads/no/such/branch" "$(loss_tag no/such/branch)"
PR_LOOKUP_MODE="none"

# ---------------------------------------------------------------------------
echo ""
echo "-- fixture 6: review branch, arm 4b commit-containment (repo#411) --"
# ---------------------------------------------------------------------------
# pr-6214-review's own head name never had a PR opened from it — arm 4 (keyed
# on the branch's own name) can never find it, exactly the gap repo#411 was
# filed for. Content also isn't contained (main edited the file afterward, and
# the branch is multi-commit so patch-id doesn't match either) — only arm 4b's
# commit-containment lookup, keyed on the tip SHA rather than the branch name,
# can prove this landed.
PR_LOOKUP_MODE="none"
COMMIT_LOOKUP_MODE="none"
assert_eq "review branch, no PR found anywhere -> UNSAFE (arm 4b invents nothing)" \
    "UNSAFE" "$(loss_check pr-6214-review)"
assert_contains "its tag says unique work, same as any other unrescued branch" \
    "$(loss_tag pr-6214-review)" "unique work:"

COMMIT_LOOKUP_MODE="merged"
assert_eq "review branch's tip landed under a different head -> SAFE (arm 4b)" \
    "SAFE" "$(loss_check pr-6214-review)"
assert_eq "arm 4b's tag names the PR and the differently-named head it merged from" \
    "landed (squash), merged PR #6214 via fix/w-improvement (2026-08-19)" \
    "$(loss_tag pr-6214-review)"
assert_not_contains "arm 4b's tag is visibly distinct from arm 4's own tag format" \
    "$(loss_tag pr-6214-review)" "merged PR #6214 (2026-08-19)"

# Successful lookups retain their classification when gh writes diagnostics.
COMMIT_LOOKUP_MODE="merged_warning"
assert_eq "merged reply with stderr warning -> SAFE (arm 4b)" \
    "SAFE" "$(loss_check pr-6214-review)"
assert_eq "merged reply with stderr warning retains the merged PR tag" \
    "landed (squash), merged PR #6214 via fix/w-improvement (2026-08-19)" \
    "$(loss_tag pr-6214-review)"
COMMIT_LOOKUP_MODE="none_warning"
assert_eq "zero reply with stderr warning -> UNSAFE (arm 4b)" \
    "UNSAFE" "$(loss_check pr-6214-review)"
assert_eq "zero reply with stderr warning retains the unique-work count" \
    "unique work: 2 commits found nowhere else" "$(loss_tag pr-6214-review)"

# Arm 4 succeeding must short-circuit before arm 4b ever runs — flip
# COMMIT_LOOKUP_MODE to a value that would change the verdict if it ran, and
# confirm arm 4's own tag (no "via <head-ref>") still wins.
PR_LOOKUP_MODE="merged"
COMMIT_LOOKUP_MODE="fail"
assert_eq "arm 4 success short-circuits before arm 4b runs" \
    "SAFE" "$(loss_check feature/pr-merged)"
assert_eq "arm 4's own tag fires, not arm 4b's" \
    "landed (squash), merged PR #150 (2026-06-28)" "$(loss_tag feature/pr-merged)"

# Arm 4b's own failure direction: a non-zero exit is 5c (KEEP), never SAFE —
# same rule as every other arm, with its own distinct unverifiable reason.
PR_LOOKUP_MODE="none"
COMMIT_LOOKUP_MODE="fail"
assert_eq "commit-pulls lookup failure -> KEEP, never SAFE" \
    "KEEP" "$(loss_check pr-6214-review)"
assert_eq "its tag names the commit-pulls failure, distinct from arm 4's" \
    "unverifiable: commit-pulls lookup failed" "$(loss_tag pr-6214-review)"
SAFE_SET="$(safe_to_delete_set | tr '\n' ' ')"
assert_not_contains "commit-pulls failure keeps the review branch out of SAFE" \
    "$SAFE_SET" "pr-6214-review"
PR_LOOKUP_MODE="none"
COMMIT_LOOKUP_MODE="none"

# The one non-zero exit of that lookup which is an answer (repo#1467): a tip
# the forge has never received. Same outcome as the zero-match answer above —
# nothing established containment, so `unique work` with the 5a count — and
# kept apart from the failure direction on either side of it.
COMMIT_LOOKUP_MODE="missing"
assert_eq "commit the forge has never received -> UNSAFE, not KEEP" \
    "UNSAFE" "$(loss_check pr-6214-review)"
assert_eq "its tag is unique work, the same as under a zero-match answer" \
    "unique work: 2 commits found nowhere else" "$(loss_tag pr-6214-review)"
assert_not_contains "never received by the forge: the review branch stays out of SAFE" \
    "$(safe_to_delete_set | tr '\n' ' ')" "pr-6214-review"

# The match is on both halves of the diagnostic — the 422 status and the SHA
# it names, which must be the tip that was asked about — so a 422 that says
# something else, or the missing-commit text naming another commit, is still a
# failed lookup.
COMMIT_LOOKUP_MODE="other_422"
assert_eq "an unrelated 422 -> KEEP" "KEEP" "$(loss_check pr-6214-review)"
assert_eq "an unrelated 422 is tagged unverifiable" \
    "unverifiable: commit-pulls lookup failed" "$(loss_tag pr-6214-review)"
COMMIT_LOOKUP_MODE="other_sha"
assert_eq "the missing-commit diagnostic naming another SHA -> KEEP" \
    "KEEP" "$(loss_check pr-6214-review)"
assert_eq "a diagnostic for another SHA is tagged unverifiable" \
    "unverifiable: commit-pulls lookup failed" "$(loss_tag pr-6214-review)"

# An answer that exits 0 without being a count line is unparseable output, 5c
# as well: it is not a zero count, and must not fall through to `unique work`.
COMMIT_LOOKUP_MODE="blank"
assert_eq "blank lookup output -> KEEP, not unique work" "KEEP" "$(loss_check pr-6214-review)"
assert_eq "blank lookup output is tagged unverifiable" \
    "unverifiable: commit-pulls lookup unparseable" "$(loss_tag pr-6214-review)"
COMMIT_LOOKUP_MODE="malformed"
assert_eq "malformed lookup output -> KEEP, not unique work" "KEEP" "$(loss_check pr-6214-review)"
assert_eq "malformed lookup output is tagged unverifiable" \
    "unverifiable: commit-pulls lookup unparseable" "$(loss_tag pr-6214-review)"
assert_not_contains "unparseable answers keep the review branch out of SAFE" \
    "$(safe_to_delete_set | tr '\n' ' ')" "pr-6214-review"
for COMMIT_LOOKUP_MODE in incomplete missing_head invalid_number invalid_date; do
    assert_eq "$COMMIT_LOOKUP_MODE positive lookup -> KEEP" \
        "KEEP" "$(loss_check pr-6214-review)"
    assert_eq "$COMMIT_LOOKUP_MODE positive lookup is tagged unverifiable" \
        "unverifiable: commit-pulls lookup unparseable" "$(loss_tag pr-6214-review)"
    assert_not_contains "$COMMIT_LOOKUP_MODE positive lookup stays out of SAFE" \
        "$(safe_to_delete_set | tr '\n' ' ')" "pr-6214-review"
done
COMMIT_LOOKUP_MODE="none"

# ---------------------------------------------------------------------------
echo ""
echo "-- one merged PR, three local tips: arm 4 clears only its recorded head (repo#1442) --"
# ---------------------------------------------------------------------------
# A merged PR vouches for the commit it merged at, not for the branch's name.
# The same PR #150 is looked at from three copies of one repository:
#   unchanged — the branch still sits at the head the PR recorded
#   extended  — one commit, with a new file, was added after the merge and
#               never pushed: the only copy of that file is on the branch
#   behind    — the branch stops one commit short of the recorded head
# Before repo#1442 the forge arm matched on name and merge date alone, so all
# three read `landed (squash), merged PR #150` and the extended branch was
# deleted with `git branch -D`, taking the file with it.
MAIN_REPO="$REPO"
MAIN_PR_MERGED_HEAD="${PR_MERGED_HEAD:-}"
PR_BRANCH="fix/123-parser-crash"
for state in unchanged extended behind; do build_pr_head_fixture "$state"; done
UNCHANGED_REPO="$SCRATCH/pr-head/unchanged/repo"
EXTENDED_REPO="$SCRATCH/pr-head/extended/repo"
BEHIND_REPO="$SCRATCH/pr-head/behind/repo"

# The head the forge recorded for PR #150 — read BEFORE any copy is moved, and
# never updated afterwards: a merged PR's head does not follow the branch.
PR_HEAD_1442="$(git -C "$UNCHANGED_REPO" rev-parse "$PR_BRANCH")"
assert_eq "fixture: the PR's recorded head is the same commit in every copy" \
    "$PR_HEAD_1442 $PR_HEAD_1442" \
    "$(git -C "$EXTENDED_REPO" rev-parse "$PR_BRANCH") $(git -C "$BEHIND_REPO" rev-parse "$PR_BRANCH")"

LATE_CONTENT="written after PR #150 merged, never pushed"
git -C "$EXTENDED_REPO" checkout -q "$PR_BRANCH"
echo "$LATE_CONTENT" > "$EXTENDED_REPO/late.txt"
git -C "$EXTENDED_REPO" add -A
git -C "$EXTENDED_REPO" commit -qm "L1: follow-up written after PR #150 merged"
git -C "$EXTENDED_REPO" checkout -q main
EXTENDED_TIP="$(git -C "$EXTENDED_REPO" rev-parse "$PR_BRANCH")"

git -C "$BEHIND_REPO" branch -q -f "$PR_BRANCH" "$PR_BRANCH~1"
BEHIND_TIP="$(git -C "$BEHIND_REPO" rev-parse "$PR_BRANCH")"

assert_eq "fixture: the extended tip is one commit past the recorded head" \
    "$PR_HEAD_1442" "$(git -C "$EXTENDED_REPO" rev-parse "$PR_BRANCH~1")"
assert_eq "fixture: the behind tip is the recorded head's parent" \
    "$BEHIND_TIP" "$(git -C "$UNCHANGED_REPO" rev-parse "$PR_BRANCH~1")"
# The late file exists on the branch and nowhere else — not on main, not on a
# remote. Losing the branch loses the file.
LATE_HOLDERS="$(git -C "$EXTENDED_REPO" for-each-ref --contains "$EXTENDED_TIP" --format='%(refname)' | tr '\n' ' ')"
assert_eq "fixture: the late commit is reachable from the branch only" \
    "refs/heads/$PR_BRANCH " "$LATE_HOLDERS"
if git -C "$EXTENDED_REPO" cat-file -e "main:late.txt" 2>/dev/null; then
    no "fixture: main does not hold the late file" "main:late.txt exists"
else
    ok "fixture: main does not hold the late file"
fi

# The forge's answer is the same for all three: PR #150, merged 2026-06-28,
# recorded at PR_HEAD_1442.
PR_LOOKUP_MODE="merged"
PR_MERGED_HEAD="$PR_HEAD_1442"

# (a) unchanged: the recorded head IS the tip, so the PR still clears it.
REPO="$UNCHANGED_REPO"
COMMIT_LOOKUP_MODE="fail"   # arm 4b must not be needed here
assert_eq "unchanged head: the merged PR still clears the branch" "SAFE" "$(loss_check "$PR_BRANCH")"
assert_eq "unchanged head: tagged by arm 4, with the PR number and date" \
    "landed (squash), merged PR #150 (2026-06-28)" "$(loss_tag "$PR_BRANCH")"
PRUNE_OUT="$(prune_run)"
assert_contains "unchanged head: a prune run deletes the branch" \
    "$PRUNE_OUT" "DELETED $PR_BRANCH — landed (squash), merged PR #150 (2026-06-28)"
if git -C "$REPO" show-ref --verify --quiet "refs/heads/$PR_BRANCH"; then
    no "unchanged head: the branch is gone after the prune run" "refs/heads/$PR_BRANCH still exists"
else
    ok "unchanged head: the branch is gone after the prune run"
fi

# (b) extended: the same PR must NOT clear a tip it never saw. The forge has no
#     object for an unpushed commit, so the live commit lookup fails with
#     `No commit found for SHA` (HTTP 422) — COMMIT_LOOKUP_MODE=missing is that
#     answer. It is a count of 0 (repo#1467), so the branch is kept as unique
#     work, counting all three of its commits: the two that landed and the one
#     that did not.
REPO="$EXTENDED_REPO"
COMMIT_LOOKUP_MODE="missing"
assert_not_safe "extended tip: the merged PR does not clear a later commit" \
    "$(loss_check "$PR_BRANCH")"
assert_eq "extended tip: the forge has never received the tip -> UNSAFE, not KEEP" \
    "UNSAFE" "$(loss_check "$PR_BRANCH")"
assert_eq "extended tip: tagged unique work, neither unverifiable nor landed" \
    "unique work: 3 commits found nowhere else" "$(loss_tag "$PR_BRANCH")"
assert_not_contains "extended tip: the tag never cites PR #150" \
    "$(loss_tag "$PR_BRANCH")" "merged PR #150"
assert_not_contains "extended tip: never offered for deletion" \
    "$(safe_to_delete_set | tr '\n' ' ')" "$PR_BRANCH"
# A commit lookup that answers "in no merged PR" reports exactly the same.
COMMIT_LOOKUP_MODE="none"
assert_eq "extended tip: no merged PR holds the tip -> UNSAFE" "UNSAFE" "$(loss_check "$PR_BRANCH")"
assert_eq "extended tip: tagged unique work under a zero-match answer too" \
    "unique work: 3 commits found nowhere else" "$(loss_tag "$PR_BRANCH")"
# A lookup that really failed is still 5c: the forge has said nothing.
COMMIT_LOOKUP_MODE="fail"
assert_eq "extended tip: a failed commit lookup -> KEEP" "KEEP" "$(loss_check "$PR_BRANCH")"
assert_eq "extended tip: tagged unverifiable by the commit lookup, not landed" \
    "unverifiable: commit-pulls lookup failed" "$(loss_tag "$PR_BRANCH")"

# The prune run itself, under the answer the forge gives for this tip: the
# branch, its tip and the file all survive, reported as unique work.
COMMIT_LOOKUP_MODE="missing"
PRUNE_OUT="$(prune_run)"
assert_contains "extended tip: a prune run reports the branch kept" "$PRUNE_OUT" "KEPT $PR_BRANCH"
assert_contains "extended tip: the prune report names the unique work" \
    "$PRUNE_OUT" "KEPT $PR_BRANCH — unique work: 3 commits found nowhere else"
assert_not_contains "extended tip: a prune run deletes nothing here" "$PRUNE_OUT" "DELETED"
assert_eq "extended tip: the branch still points at the late commit after the prune run" \
    "$EXTENDED_TIP" "$(git -C "$REPO" rev-parse --verify --quiet "refs/heads/$PR_BRANCH")"
assert_eq "extended tip: the late file is intact after the prune run" \
    "$LATE_CONTENT" "$(git -C "$REPO" show "$PR_BRANCH:late.txt" 2>/dev/null)"

# (c) behind: head equality is exact, not ancestry — arm 4 does not clear a tip
#     short of the recorded head either. It is handed to arm 4b, which is asked
#     about the tip itself: a tip inside the merged PR clears there, under arm
#     4b's own tag, and one arm 4b cannot place is kept.
REPO="$BEHIND_REPO"
COMMIT_LOOKUP_MODE="none"
assert_eq "behind tip: arm 4 does not clear it, and arm 4b invents nothing" \
    "UNSAFE" "$(loss_check "$PR_BRANCH")"
COMMIT_LOOKUP_MODE="merged"
assert_eq "behind tip: a head mismatch goes on to arm 4b, which can clear it" \
    "SAFE" "$(loss_check "$PR_BRANCH")"
assert_contains "behind tip: cleared under arm 4b's tag" "$(loss_tag "$PR_BRANCH")" " via "
assert_not_contains "behind tip: never under arm 4's tag" \
    "$(loss_tag "$PR_BRANCH")" "merged PR #150 (2026-06-28)"

# Run the published arm 4b in the documented order: step 5's resolution first,
# then the arm's call. A tag at the recorded head shares the branch name, so the
# request must carry the commit refs/heads/<branch> points to.
ARM_4B="$(doc_block_after '**Arm 4b ')"
git -C "$BEHIND_REPO" tag "$PR_BRANCH" "$PR_HEAD_1442" || exit 1
BEHIND_IDS="$(doc_resolve "$BEHIND_REPO" "$PR_BRANCH" main)"
assert_eq "documented arm 4b asks about the branch tip, not the same-named tag, in a fresh shell" \
    "api repos/{owner}/{repo}/commits/$BEHIND_TIP/pulls" \
    "$(doc_probe "$BEHIND_REPO" "$PR_BRANCH" "$BEHIND_IDS" "$ARM_4B" 2>&1 >/dev/null)"

# Exercise the landed branch that only the commit lookup can clear. Supply the
# two printed IDs to the independent forge calls just as the command requires.
REVIEW_IDS="$(doc_resolve "$MAIN_REPO" pr-6214-review main)"
LANDED_TIP="$(git -C "$MAIN_REPO" rev-parse refs/heads/pr-6214-review)"
ARM_4="$(doc_block_after '**Arm 4 ')"
assert_eq "documented arm 4 finds no merged PR under the review branch name" "0" \
    "$(REVIEW_TIP="$LANDED_TIP" doc_probe "$MAIN_REPO" pr-6214-review "$REVIEW_IDS" "$ARM_4")"
assert_eq "documented arm 4b finds the landed review tip in a fresh shell" \
    "1 6214 fix/w-improvement 2026-08-19" \
    "$(REVIEW_TIP="$LANDED_TIP" doc_probe "$MAIN_REPO" pr-6214-review "$REVIEW_IDS" "$ARM_4B")"

# The ref moves between calls. The forge still clears the originally checked
# tip; the prune block must discard that SAFE verdict and preserve the new file.
MOVED_REPO="$SCRATCH/moved-review"
cp -R "$MAIN_REPO" "$MOVED_REPO" || exit 1
git -C "$MOVED_REPO" checkout -q pr-6214-review || exit 1
echo 'written during the loss check' > "$MOVED_REPO/during-check.txt"
git -C "$MOVED_REPO" add during-check.txt && git -C "$MOVED_REPO" commit -qm "advance review branch" || exit 1
MOVED_TIP="$(git -C "$MOVED_REPO" rev-parse HEAD)"
git -C "$MOVED_REPO" checkout -q main || exit 1
git -C "$MOVED_REPO" tag pr-6214-review "$LANDED_TIP" || exit 1
assert_eq "arm 4b can still clear the old tip after the branch moves" \
    "1 6214 fix/w-improvement 2026-08-19" \
    "$(REVIEW_TIP="$LANDED_TIP" doc_probe "$MOVED_REPO" pr-6214-review "$REVIEW_IDS" "$ARM_4B")"
assert_stale_prune_keeps "$MOVED_REPO" pr-6214-review "$REVIEW_IDS" -D \
    "the forge verdict for the old tip refuses forced deletion"
assert_eq "pruning the old tip leaves the advanced branch at its new commit" \
    "$MOVED_TIP" "$(git -C "$MOVED_REPO" show-ref --verify --hash refs/heads/pr-6214-review)"
assert_eq "the file added during the loss check survives pruning" 'written during the loss check' \
    "$(git -C "$MOVED_REPO" show refs/heads/pr-6214-review:during-check.txt)"
git -C "$MOVED_REPO" branch -m pr-6214-review moved-away || exit 1
assert_stale_prune_keeps "$MOVED_REPO" pr-6214-review "$REVIEW_IDS" -D \
    "a disappeared branch invalidates its verdict despite the matching tag"

# Both tips would pass git branch -d; only the shared guard can refuse the
# old ancestry verdict. Reclassifying the actual tip still permits pruning.
git -C "$MOVED_REPO" branch merged main || exit 1
MERGED_IDS="$(doc_resolve "$MOVED_REPO" merged main)"
assert_eq "ancestry clears the original merged tip" "SAFE|no unique commits" \
    "$(REPO="$MOVED_REPO" classify merged)"
git -C "$MOVED_REPO" branch -f merged main~1 || exit 1
assert_stale_prune_keeps "$MOVED_REPO" merged "$MERGED_IDS" -d \
    "the ancestry verdict for the old tip refuses ordinary deletion"
assert_eq "prune deletes the merged branch after a fresh ancestry check" \
    "DELETED merged — no unique commits" \
    "$(REPO="$MOVED_REPO" prune_run | grep '^DELETED merged ')"

# ---------------------------------------------------------------------------
echo ""
echo "-- deletion: compare-and-delete, with the checks git branch made (repo#1604) --"
# ---------------------------------------------------------------------------
# The block used to end in `git branch <delete-flag> -- <name>`, which deletes
# by NAME: a commit added between its tip read and that command went with the
# branch, under the verdict the earlier commit earned. It now ends in a
# `git update-ref --stdin` delete of refs/heads/<name> at <reviewed sha>, which
# refuses unless the ref still holds that commit, and makes the checks
# `git branch` ran on its own. The block and its prose live in
# branches-deletion.md, named from the step and spliced into $BRANCHES_MD.
# doc-bin/git (above) is the second writer: it moves the ref the moment the
# block issues its deleting command, in either form, so the race cases fail
# against the by-name block as well.
RACE="$MOVED_REPO"
RACE_MAIN_IDS="$(doc_resolve "$RACE" main main)" || exit 1
read -r RACE_MAIN_SHA _ <<< "$RACE_MAIN_IDS"
assert_eq "race fixture: the main worktree has main checked out" "main" \
    "$(git -C "$RACE" symbolic-ref --short HEAD)"

# (a) -D: the review branch at the tip arm 4b cleared, moved forward right
#     before the deleting command.
git -C "$RACE" checkout -q -b race-src "$LANDED_TIP" || exit 1
echo 'written during the deletion' > "$RACE/during-delete.txt"
git -C "$RACE" add during-delete.txt && git -C "$RACE" commit -qm "advance during deletion" || exit 1
LATE_TIP="$(git -C "$RACE" rev-parse HEAD)"
git -C "$RACE" checkout -q main || exit 1
git -C "$RACE" tag race-src-tip "$LATE_TIP" && git -C "$RACE" branch -D race-src >/dev/null || exit 1
git -C "$RACE" branch race-D "$LANDED_TIP" || exit 1
git -C "$RACE" config branch.race-D.foo bar || exit 1
ADVANCE_REF=refs/heads/race-D ADVANCE_SHA="$LATE_TIP" \
    assert_stale_prune_keeps "$RACE" race-D "$REVIEW_IDS" -D \
    "-D: a commit added just before the deleting command is kept"
assert_eq "-D race: the branch stays at the commit added during the deletion" \
    "$LATE_TIP" "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-D)"
assert_eq "-D race: the late file is intact" 'written during the deletion' \
    "$(git -C "$RACE" show refs/heads/race-D:during-delete.txt)"
assert_eq "-D race: the refused deletion leaves its config in place" "bar" \
    "$(git -C "$RACE" config branch.race-D.foo)"
# Control: the same interleaving under the by-name deletion loses the commit,
# which is what makes the assertions above a regression test.
git -C "$RACE" branch -f race-D "$LANDED_TIP" || exit 1
(
    cd "$RACE" || exit 1
    ADVANCE_REF=refs/heads/race-D ADVANCE_SHA="$LATE_TIP" PATH="$SCRATCH/doc-bin:$PATH" \
        git branch -D -- race-D >/dev/null 2>&1
)
assert_eq "control: the by-name -D lost the branch at its new commit" "" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-D 2>/dev/null)"

# (b) -d: a branch with no unique commits, tracking one that already holds the
#     commit the writer adds. `git branch -d` judges against the upstream, so
#     the by-name deletion took the branch; the compare-and-delete keeps it.
git -C "$RACE" checkout -q -b race-d-up main || exit 1
echo 'later work' > "$RACE/later.txt"
git -C "$RACE" add later.txt && git -C "$RACE" commit -qm "later commit, already on the upstream" || exit 1
UPSTREAM_TIP="$(git -C "$RACE" rev-parse HEAD)"
git -C "$RACE" checkout -q main || exit 1
git -C "$RACE" branch race-d main || exit 1
git -C "$RACE" config branch.race-d.remote . && git -C "$RACE" config branch.race-d.merge refs/heads/race-d-up || exit 1
assert_eq "control: race-d has no unique commits at main" "SAFE|no unique commits" \
    "$(REPO="$RACE" classify race-d)"
ADVANCE_REF=refs/heads/race-d ADVANCE_SHA="$UPSTREAM_TIP" \
    assert_stale_prune_keeps "$RACE" race-d "$RACE_MAIN_IDS" -d \
    "-d: a commit added just before the deleting command is kept"
assert_eq "-d race: the branch stays at the commit added during the deletion" \
    "$UPSTREAM_TIP" "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-d)"
git -C "$RACE" branch -f race-d main || exit 1
(
    cd "$RACE" || exit 1
    ADVANCE_REF=refs/heads/race-d ADVANCE_SHA="$UPSTREAM_TIP" PATH="$SCRATCH/doc-bin:$PATH" \
        git branch -d -- race-d >/dev/null 2>&1
)
assert_eq "control: the by-name -d lost the branch at its new commit" "" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-d 2>/dev/null)"

# (c) -d with no writer: judged exactly as `git branch -d` judges it. race-d
#     sits at its upstream's tip, not at HEAD's — merged, by the upstream's
#     evidence — and its branch.<name> config goes with it. (The control's
#     by-name deletion took the branch.<name> section with it, so set the
#     upstream again on the recreated branch.)
git -C "$RACE" branch race-d "$UPSTREAM_TIP" || exit 1
git -C "$RACE" config branch.race-d.remote . && git -C "$RACE" config branch.race-d.merge refs/heads/race-d-up || exit 1
if result="$(doc_prune "$RACE" race-d "$(doc_resolve "$RACE" race-d main)" -d 2>&1)"; then
    assert_contains "-d deletes a branch merged into its upstream" "$result" "DELETED race-d"
else
    no "-d deletes a branch merged into its upstream" "$result"
fi
assert_not_contains "a deleted branch leaves no branch.<name> config behind" \
    "$(git -C "$RACE" config --get-regexp '^branch\.race-d\.' 2>/dev/null)" "race-d"

# (c2) -d: the merge target moves after the merge check, right before the
#      delete (a fetch rewinding the upstream, or HEAD moving under the
#      fallback). The candidate is unchanged but must be kept.
git -C "$RACE" branch race-rewound "$UPSTREAM_TIP" || exit 1
git -C "$RACE" update-ref refs/remotes/origin/race-rewound "$UPSTREAM_TIP" || exit 1
git -C "$RACE" config branch.race-rewound.remote origin &&
    git -C "$RACE" config branch.race-rewound.merge refs/heads/race-rewound || exit 1
rewound_ids=$(doc_resolve "$RACE" race-rewound main) || exit 1
ADVANCE_REF=refs/remotes/origin/race-rewound ADVANCE_SHA="$RACE_MAIN_SHA" \
    assert_stale_prune_keeps "$RACE" race-rewound "$rewound_ids" -d \
    '-d: an upstream rewound just before the delete keeps the branch'
assert_eq 'rewound upstream: the branch survives' "$UPSTREAM_TIP" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-rewound)"
assert_eq 'rewound upstream: the branch config survives' origin \
    "$(git -C "$RACE" config branch.race-rewound.remote)"
git -C "$RACE" config --remove-section branch.race-rewound || exit 1
git -C "$RACE" checkout -q --detach "$UPSTREAM_TIP" || exit 1
ADVANCE_REF=HEAD ADVANCE_SHA="$RACE_MAIN_SHA" \
    assert_stale_prune_keeps "$RACE" race-rewound "$rewound_ids" -d \
    '-d: HEAD moved just before the delete keeps the branch'
assert_eq 'moved HEAD: the branch survives' "$UPSTREAM_TIP" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-rewound)"
git -C "$RACE" checkout -q main || exit 1

# (c3) an unfilled or unknown delete mode is not force.
for mode in '<delete-flag>' -f; do
    assert_prune_keeps "$RACE" race-rewound "$rewound_ids" "$mode" \
        'KEEP race-rewound: unverifiable: the delete mode' "delete mode $mode keeps the branch"
done
assert_eq 'bad delete mode: the branch survives' "$UPSTREAM_TIP" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-rewound)"
git -C "$RACE" update-ref -d refs/remotes/origin/race-rewound || exit 1

# (c4) each value is filled in once, so a partly filled command cannot
#      validate one mode and act on another.
block=$(doc_block_after 'Then delete the branches') || exit 1
for placeholder in '<delete-flag>' '<branch-sha>' '<common-dir>'; do
    assert_eq "the deletion block has one $placeholder to fill" 1 \
        "$(grep -cF -- "$placeholder" <<< "$block")"
done

# (c5) -d: a fetch creates the missing upstream, behind the candidate, after
#      the HEAD fallback was chosen.
git -C "$RACE" branch race-new-up main || exit 1
git -C "$RACE" config branch.race-new-up.remote origin &&
    git -C "$RACE" config branch.race-new-up.merge refs/heads/race-new-up || exit 1
ADVANCE_REF=refs/remotes/origin/race-new-up ADVANCE_SHA="$(git -C "$RACE" rev-parse main^)" \
    assert_stale_prune_keeps "$RACE" race-new-up "$RACE_MAIN_IDS" -d \
    '-d: an upstream created just before the delete keeps the branch'
assert_eq 'created upstream: the branch survives' "$RACE_MAIN_SHA" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-new-up)"
assert_eq 'created upstream: the branch config survives' origin \
    "$(git -C "$RACE" config branch.race-new-up.remote)"

# (c6) -d: the upstream setting cannot be changed between its read and the
#      delete, and an already locked config keeps the branch.
git -C "$RACE" branch race-behind main^ || exit 1
git -C "$RACE" branch race-set-up main || exit 1
git -C "$RACE" branch --set-upstream-to=main race-set-up >/dev/null || exit 1
result=$(SET_UPSTREAM_BRANCH=race-set-up SET_UPSTREAM_TO=race-behind \
    SET_UPSTREAM_STATUS="$SCRATCH/set-upstream-status" \
    doc_prune "$RACE" race-set-up "$RACE_MAIN_IDS" -d 2>&1)
assert_contains '-d: deletion proceeds under the upstream it judged' "$result" 'DELETED race-set-up'
if [ -s "$SCRATCH/set-upstream-status" ] && [ "$(cat "$SCRATCH/set-upstream-status")" != 0 ]; then
    ok '-d: the upstream setting cannot change before the delete'
else
    no '-d: the upstream setting cannot change before the delete' 'the change succeeded or was not attempted'
fi
git -C "$RACE" branch --track race-locked-config main >/dev/null || exit 1
: > "$RACE/.git/config.lock" || exit 1
assert_prune_keeps "$RACE" race-locked-config "$RACE_MAIN_IDS" -d \
    'KEEP race-locked-config: unverifiable: the repository config is locked' \
    '-d keeps a branch when the config is already locked'
assert_eq "another writer's config lock is left in place" yes \
    "$([ -f "$RACE/.git/config.lock" ] && echo yes)"
rm -f "$RACE/.git/config.lock"

# (c7) -d: a lookup that succeeds with nothing to say is not evidence that
#      there is no upstream. Both candidates are merged into HEAD.
if [ "$(id -u)" -eq 0 ]; then
    skip '-d: unreadable ref directories keep the branch' 'root ignores permissions'
else
    git -C "$RACE" update-ref refs/remotes/hidden/up "$(git -C "$RACE" rev-parse main^)" || exit 1
    git -C "$RACE" config remote.hidden.url ./unused.git &&
        git -C "$RACE" config remote.hidden.fetch '+refs/heads/*:refs/remotes/hidden/*' || exit 1
    git -C "$RACE" branch race-hidden-up main || exit 1
    git -C "$RACE" config branch.race-hidden-up.remote hidden &&
        git -C "$RACE" config branch.race-hidden-up.merge refs/heads/up || exit 1
    chmod 100 "$RACE/.git/refs/remotes/hidden" || exit 1
    assert_prune_keeps "$RACE" race-hidden-up "$RACE_MAIN_IDS" -d \
        'KEEP race-hidden-up: not merged into refs/remotes/hidden/up' '-d: an unlistable upstream directory keeps the branch'
    chmod 755 "$RACE/.git/refs/remotes/hidden" || exit 1
    git -C "$RACE" branch unlisted/race main || exit 1
    chmod 300 "$RACE/.git/refs/heads/unlisted" || exit 1
    assert_prune_keeps "$RACE" unlisted/race "$RACE_MAIN_IDS" -d \
        'KEEP unlisted/race: unverifiable: upstream lookup did not list' \
        '-d: an unlisted candidate keeps the branch'
    chmod 755 "$RACE/.git/refs/heads/unlisted" || exit 1
    for b in race-hidden-up unlisted/race; do
        assert_eq "$b survives an incomplete lookup" "$RACE_MAIN_SHA" \
            "$(git -C "$RACE" show-ref --verify --hash "refs/heads/$b")"
    done
    git -C "$RACE" config --remove-section remote.hidden || exit 1
fi

# (d) -d keeps what git branch -d refuses: not merged into HEAD, no upstream.
git -C "$RACE" branch race-unmerged "$UPSTREAM_TIP" || exit 1
git -C "$RACE" config branch.race-unmerged.foo bar || exit 1
assert_prune_keeps "$RACE" race-unmerged "$(doc_resolve "$RACE" race-unmerged main)" -d \
    "KEEP race-unmerged: not merged into HEAD" "-d keeps a branch not merged into HEAD"
assert_eq "a refused -d leaves the branch in place" "$UPSTREAM_TIP" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-unmerged)"
assert_eq "a refused -d leaves its config in place" "bar" "$(git -C "$RACE" config branch.race-unmerged.foo)"
if git -C "$RACE" branch -d race-unmerged >/dev/null 2>&1; then
    no "parity: git branch -d refuses the same unmerged branch" "git branch -d deleted it"
    git -C "$RACE" branch race-unmerged "$UPSTREAM_TIP" >/dev/null 2>&1 || true
else
    ok "parity: git branch -d refuses the same unmerged branch"
fi

# (e) -d: an upstream that does not resolve is no evidence, exactly as in
#     git branch -d — the tip is judged against HEAD.
git -C "$RACE" branch race-gone-up main || exit 1
git -C "$RACE" config branch.race-gone-up.remote . &&
    git -C "$RACE" config branch.race-gone-up.merge refs/heads/no-such-up || exit 1
if result="$(doc_prune "$RACE" race-gone-up "$RACE_MAIN_IDS" -d 2>&1)"; then
    assert_contains "-d falls back to HEAD when the configured upstream is gone" \
        "$result" "DELETED race-gone-up"
else
    no "-d falls back to HEAD when the configured upstream is gone" "$result"
fi

# A tag can have the full spelling of a missing upstream. Only the actual
# upstream ref can supply the merge target. Here HEAD is behind the candidate.
git -C "$RACE" branch race-up-tag main || exit 1
git -C "$RACE" config branch.race-up-tag.remote origin &&
    git -C "$RACE" config branch.race-up-tag.merge refs/heads/vanished || exit 1
git -C "$RACE" tag refs/remotes/origin/vanished main || exit 1
git -C "$RACE" checkout -q --detach main^ || exit 1
assert_eq 'fixture: the upstream is configured but its exact ref is absent' \
    'refs/remotes/origin/vanished' "$(git -C "$RACE" for-each-ref --format='%(upstream)' refs/heads/race-up-tag)"
if git -C "$RACE" branch -d race-up-tag >/dev/null 2>&1; then
    no 'native deletion refuses the colliding upstream tag' 'deleted the test branch'
else
    ok 'native deletion refuses the colliding upstream tag'
fi
assert_prune_keeps "$RACE" race-up-tag "$RACE_MAIN_IDS" -d 'KEEP race-up-tag: not merged into HEAD' \
    'a tag with the full name of the missing upstream cannot authorize deletion'
assert_eq 'the upstream collision leaves the candidate at the reviewed tip' "$RACE_MAIN_SHA" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-up-tag)"
git -C "$RACE" checkout -q main || exit 1

# (f) -d with neither an upstream nor a HEAD commit: nothing to merge into.
git -C "$RACE" branch race-orphan "$UPSTREAM_TIP" || exit 1
git -C "$RACE" checkout -q --orphan race-unborn || exit 1
assert_prune_keeps "$RACE" race-orphan "$(doc_resolve "$RACE" race-orphan main)" -d \
    "KEEP race-orphan: unverifiable:" "-d keeps a branch when HEAD is unborn and there is no upstream"
if git -C "$RACE" branch -d race-orphan >/dev/null 2>&1; then
    no "parity: git branch -d refuses the same branch under an unborn HEAD" "git branch -d deleted it"
    git -C "$RACE" branch race-orphan "$UPSTREAM_TIP" >/dev/null 2>&1 || true
else
    ok "parity: git branch -d refuses the same branch under an unborn HEAD"
fi
git -C "$RACE" update-ref refs/tags/HEAD "$UPSTREAM_TIP" || exit 1
assert_prune_keeps "$RACE" race-orphan "$(doc_resolve "$RACE" race-orphan main)" -d \
    "KEEP race-orphan: unverifiable:" "a tag named HEAD cannot stand in for an unborn HEAD"
git -C "$RACE" update-ref -d refs/tags/HEAD "$UPSTREAM_TIP" || exit 1
git -C "$RACE" checkout -q -f main || exit 1

# (g) checked out in any worktree: kept, whichever worktree the block runs in.
git -C "$RACE" checkout -q -b race-here main || exit 1
RACE_HERE_IDS="$(doc_resolve "$RACE" race-here main)" || exit 1
git -C "$RACE" worktree add -q "$SCRATCH/race-wt" -b race-wt main >/dev/null 2>&1 || exit 1
RACE_WT_IDS="$(doc_resolve "$RACE" race-wt main)" || exit 1
assert_prune_keeps "$RACE" race-here "$RACE_HERE_IDS" -D "KEEP race-here: checked out in a worktree" \
    "a branch checked out in the main worktree is kept (block run there)"
assert_prune_keeps "$SCRATCH/race-wt" race-here "$RACE_HERE_IDS" -D "KEEP race-here: checked out in a worktree" \
    "a branch checked out in the main worktree is kept (block run in a linked worktree)"
assert_prune_keeps "$RACE" race-wt "$RACE_WT_IDS" -D "KEEP race-wt: checked out in a worktree" \
    "a branch checked out in a linked worktree is kept"
assert_prune_keeps "$SCRATCH/race-wt" race-wt "$RACE_WT_IDS" -D "KEEP race-wt: checked out in a worktree" \
    "the block keeps the branch of the worktree it runs in"
assert_eq "a checked-out branch survives the prune block" "$RACE_MAIN_SHA" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-here)"
if git -C "$RACE" branch -D race-wt >/dev/null 2>&1; then
    no "parity: git branch -D refuses the branch of a linked worktree" "git branch -D deleted it"
else
    ok "parity: git branch -D refuses the branch of a linked worktree"
fi
git -C "$RACE" checkout -q main || exit 1

FAIL_WORKTREE_LIST=1 assert_prune_keeps "$RACE" race-wt "$RACE_WT_IDS" -D \
    'unverifiable: git worktree list failed' 'an unreadable worktree inventory keeps the branch'

# An inspection error must never be mistaken for "no matching branch".
# Fail just the occupancy grep so other parts of the suite can still use it.
mkdir "$SCRATCH/fail-inspection" || exit 1
cat > "$SCRATCH/fail-inspection/grep" <<'SH'
#!/bin/sh
exit 2
SH
chmod +x "$SCRATCH/fail-inspection/grep"
PATH="$SCRATCH/fail-inspection:$PATH" assert_prune_keeps "$RACE" race-wt "$RACE_WT_IDS" -D \
    'KEEP race-wt:' 'a failed matcher cannot delete a checked-out branch'
assert_eq 'the linked worktree still has its checked-out commit' "${RACE_WT_IDS%% *}" \
    "$(git -C "$SCRATCH/race-wt" rev-parse --verify HEAD 2>/dev/null)"
# Repair the fixture on a regression so later tests exercise independent cases.
git -C "$RACE" show-ref --verify --quiet refs/heads/race-wt ||
    git -C "$RACE" update-ref refs/heads/race-wt "${RACE_WT_IDS%% *}" '' || exit 1

# (h) a rebase in progress on the branch. One in the main worktree reads the
#     common git dir; one in a linked worktree reads worktrees/<id>/ under it.
git -C "$RACE" worktree add -q "$SCRATCH/race-rb" -b race-rb main >/dev/null 2>&1 || exit 1
echo 'from the rebase branch' > "$SCRATCH/race-rb/conflict.txt"
git -C "$SCRATCH/race-rb" add conflict.txt &&
    git -C "$SCRATCH/race-rb" commit -qm "race-rb: add conflict.txt" || exit 1
echo 'from the other worktree' > "$SCRATCH/race-wt/conflict.txt"
git -C "$SCRATCH/race-wt" add conflict.txt &&
    git -C "$SCRATCH/race-wt" commit -qm "race-wt: add conflict.txt" || exit 1
# A second commit past main: a bisect over main..race-wt then has two commits
# to weigh, so it checks one out and detaches HEAD (one commit would let it
# name the bad commit at once and leave HEAD on the branch).
echo 'one more' > "$SCRATCH/race-wt/more.txt"
git -C "$SCRATCH/race-wt" add more.txt && git -C "$SCRATCH/race-wt" commit -qm "race-wt: add more.txt" || exit 1
git -C "$SCRATCH/race-rb" rebase race-wt >/dev/null 2>&1
RB_GITDIR="$(git -C "$SCRATCH/race-rb" rev-parse --absolute-git-dir)"
assert_eq "fixture: a rebase on race-rb is in progress in the linked worktree" \
    "refs/heads/race-rb" "$(cat "$RB_GITDIR/rebase-merge/head-name" 2>/dev/null)"
RACE_RB_IDS="$(doc_resolve "$RACE" race-rb main)" || exit 1
assert_prune_keeps "$RACE" race-rb "$RACE_RB_IDS" -D "KEEP race-rb: a rebase on it is in progress" \
    "a branch under an in-progress rebase in a linked worktree is kept"
if git -C "$RACE" branch -D race-rb >/dev/null 2>&1; then
    no "parity: git branch -D refuses the branch of a rebasing worktree" "git branch -D deleted it"
else
    ok "parity: git branch -D refuses the branch of a rebasing worktree"
fi
git -C "$SCRATCH/race-rb" rebase --abort >/dev/null 2>&1 || exit 1
git -C "$SCRATCH/race-rb" checkout -q --detach || exit 1
if result="$(doc_prune "$RACE" race-rb "$RACE_RB_IDS" -D 2>&1)"; then
    assert_contains "the finished rebase no longer holds the branch" "$result" "DELETED race-rb"
else
    no "the finished rebase no longer holds the branch" "$result"
fi
git -C "$RACE" checkout -q -b race-rb-main main || exit 1
echo 'from the main worktree' > "$RACE/conflict.txt"
git -C "$RACE" add conflict.txt && git -C "$RACE" commit -qm "race-rb-main: add conflict.txt" || exit 1
git -C "$RACE" rebase race-wt >/dev/null 2>&1
assert_eq "fixture: a rebase on race-rb-main is in progress in the main worktree" \
    "refs/heads/race-rb-main" "$(cat "$RACE/.git/rebase-merge/head-name" 2>/dev/null)"
RACE_RBM_IDS="$(doc_resolve "$RACE" race-rb-main main)" || exit 1
assert_prune_keeps "$RACE" race-rb-main "$RACE_RBM_IDS" -D "KEEP race-rb-main: a rebase on it is in progress" \
    "a branch under an in-progress rebase in the main worktree is kept"
git -C "$RACE" rebase --abort >/dev/null 2>&1 || exit 1
git -C "$RACE" checkout -q main || exit 1
git -C "$RACE" branch -D race-rb-main >/dev/null 2>&1 || true

# (i) a bisect in progress on the branch, in either kind of worktree.
git -C "$SCRATCH/race-rb" checkout -q -b race-bisect main || exit 1
git -C "$SCRATCH/race-rb" bisect start race-wt main >/dev/null 2>&1
assert_contains "fixture: a bisect on race-bisect is in progress in the linked worktree" \
    "$(cat "$RB_GITDIR/BISECT_START" 2>/dev/null)" "race-bisect"
RACE_BS_IDS="$(doc_resolve "$RACE" race-bisect main)" || exit 1
assert_prune_keeps "$RACE" race-bisect "$RACE_BS_IDS" -D "KEEP race-bisect: a bisect on it is in progress" \
    "a branch under an in-progress bisect in a linked worktree is kept"
if git -C "$RACE" branch -D race-bisect >/dev/null 2>&1; then
    no "parity: git branch -D refuses the branch of a bisecting worktree" "git branch -D deleted it"
else
    ok "parity: git branch -D refuses the branch of a bisecting worktree"
fi
git -C "$SCRATCH/race-rb" bisect reset >/dev/null 2>&1 || exit 1
git -C "$SCRATCH/race-rb" checkout -q --detach || exit 1
if result="$(doc_prune "$RACE" race-bisect "$RACE_BS_IDS" -D 2>&1)"; then
    assert_contains "the finished bisect no longer holds the branch" "$result" "DELETED race-bisect"
else
    no "the finished bisect no longer holds the branch" "$result"
fi
git -C "$RACE" checkout -q -b race-bs-main main || exit 1
git -C "$RACE" bisect start race-wt main >/dev/null 2>&1
assert_contains "fixture: a bisect on race-bs-main is in progress in the main worktree" \
    "$(cat "$RACE/.git/BISECT_START" 2>/dev/null)" "race-bs-main"
assert_prune_keeps "$RACE" race-bs-main "$(doc_resolve "$RACE" race-bs-main main)" -D \
    "KEEP race-bs-main: a bisect on it is in progress" \
    "a branch under an in-progress bisect in the main worktree is kept"
git -C "$RACE" bisect reset >/dev/null 2>&1 || exit 1
git -C "$RACE" checkout -q main || exit 1
# (j) an inventory that cannot be completed. git worktree list exits 0 while
#     leaving out, or not describing, what it cannot read.
git -C "$RACE" worktree add -q -b race-hidden "$SCRATCH/race-hidden" main >/dev/null 2>&1 || exit 1
git -C "$RACE" branch race-spare main || exit 1
hidden_ids=$(doc_resolve "$RACE" race-hidden main) || exit 1
spare_ids=$(doc_resolve "$RACE" race-spare main) || exit 1
hidden_gitdir=$(git -C "$SCRATCH/race-hidden" rev-parse --absolute-git-dir) || exit 1
if [ "$(id -u)" -ne 0 ]; then
    for case_ in "${hidden_gitdir%/*}|111|cannot read the linked worktree directory" \
        "$hidden_gitdir|000|cannot inspect a worktree git dir" \
        "$hidden_gitdir/HEAD|000|cannot read a worktree HEAD" \
        "$hidden_gitdir/gitdir|000|incomplete worktree inventory"; do
        IFS='|' read -r path mode reason <<< "$case_"
        chmod "$mode" "$path" || exit 1
        assert_prune_keeps "$RACE" race-hidden "$hidden_ids" -d "KEEP race-hidden: unverifiable: $reason" \
            "keeps a checked-out branch: $reason"
        chmod u+rwx "$path" || exit 1
    done
    assert_eq 'the hidden worktree still resolves HEAD' "${hidden_ids%% *}" \
        "$(git -C "$SCRATCH/race-hidden" rev-parse --verify HEAD 2>/dev/null)"

    git -C "$SCRATCH/race-hidden" switch -q --detach || exit 1
    mkdir "$hidden_gitdir/rebase-merge" &&
        echo refs/heads/race-spare > "$hidden_gitdir/rebase-merge/head-name" &&
        chmod 600 "$hidden_gitdir/rebase-merge" || exit 1
    assert_prune_keeps "$RACE" race-spare "$spare_ids" -d \
        'KEEP race-spare: unverifiable: cannot inspect worktree state (rebase-merge)' \
        'an inaccessible rebase state directory keeps the branch'
    chmod 700 "$hidden_gitdir/rebase-merge" && rm -r "$hidden_gitdir/rebase-merge" || exit 1
fi

# A listing that succeeds but omits a worktree, independent of permissions.
mkdir "$SCRATCH/short-list" || exit 1
cat > "$SCRATCH/short-list/git" <<SHIM
#!/bin/sh
if [ "\$1 \$2" = 'worktree list' ]; then
    printf 'worktree /elsewhere\nHEAD 0\ndetached\n\n'
    exit 0
fi
exec "$SCRATCH/doc-bin/git" "\$@"
SHIM
chmod +x "$SCRATCH/short-list/git"
block=$(doc_block_after 'Then delete the branches') || exit 1
common=$(cd "$RACE/.git" && pwd -P) || exit 1
block=${block//<common-dir>/$common}
short_block="PATH=\"$SCRATCH/short-list:\$PATH\"
${block//<delete-flag>/-d}"
if result=$(REPO_PRUNE_WORKTREE_SCOPE="$common" doc_probe "$RACE" race-spare "$spare_ids" "$short_block" 2>&1); then
    no 'a successful but incomplete listing keeps the branch' "$result"
else
    assert_contains 'a successful but incomplete listing keeps the branch' "$result" \
        'KEEP race-spare: unverifiable: incomplete worktree inventory'
fi

# (k) a checkout through a symbolic branch is listed under its target.
git -C "$RACE" symbolic-ref refs/heads/race-alias refs/heads/race-spare || exit 1
git -C "$SCRATCH/race-hidden" switch -q race-alias || exit 1
alias_ids=$(doc_resolve "$RACE" race-alias main) || exit 1
assert_prune_keeps "$RACE" race-alias "$alias_ids" -d 'KEEP race-alias: unverifiable: a symbolic ref' \
    'a checked-out symbolic branch is kept'
assert_eq 'the worktree on the symbolic branch still resolves HEAD' "${alias_ids%% *}" \
    "$(git -C "$SCRATCH/race-hidden" rev-parse --verify HEAD 2>/dev/null)"
git -C "$RACE" worktree remove --force "$SCRATCH/race-hidden" || exit 1
git -C "$RACE" symbolic-ref -d refs/heads/race-alias || exit 1

git -C "$RACE" worktree remove --force "$SCRATCH/race-rb" >/dev/null 2>&1 || true
git -C "$RACE" worktree remove --force "$SCRATCH/race-wt" >/dev/null 2>&1 || true

# A paused rebase can reserve branches other than the one it started on.
if [[ $(git rebase -h 2>&1) == *update-refs* ]]; then
    stack="$SCRATCH/race-stack"
    git -C "$RACE" worktree add -q -b race-stack "$stack" main || exit 1
    git -C "$stack" commit --allow-empty -qm 'first stack commit' || exit 1
    git -C "$stack" branch race-pending-update || exit 1
    git -C "$stack" commit --allow-empty -qm 'second stack commit' || exit 1
    cat > "$SCRATCH/pause-rebase" <<'SH'
#!/bin/sh
{ printf 'break\n'; cat "$1"; } > "$1.pause" && mv "$1.pause" "$1"
SH
    chmod +x "$SCRATCH/pause-rebase"
    GIT_SEQUENCE_EDITOR="$SCRATCH/pause-rebase" \
        git -C "$stack" rebase -i --update-refs main >/dev/null 2>&1 || exit 1
    stack_gitdir=$(git -C "$stack" rev-parse --absolute-git-dir) || exit 1
    assert_contains 'fixture: the rebase registered a different branch for updating' \
        "$(cat "$stack_gitdir/rebase-merge/update-refs")" 'refs/heads/race-pending-update'
    pending_ids=$(doc_resolve "$RACE" race-pending-update main) || exit 1
    assert_prune_keeps "$RACE" race-pending-update "$pending_ids" -D \
        'KEEP race-pending-update: a rebase will update it' 'keeps a pending --update-refs target'
    assert_eq 'the pending ref still points at its original commit' "${pending_ids%% *}" \
        "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-pending-update)"
    cat > "$SCRATCH/fail-inspection/cat" <<'SH'
#!/bin/sh
case "$1" in */rebase-merge/update-refs) exit 1 ;; esac
exec /bin/cat "$@"
SH
    chmod +x "$SCRATCH/fail-inspection/cat"
    PATH="$SCRATCH/fail-inspection:$PATH" assert_prune_keeps "$RACE" race-pending-update "$pending_ids" -D \
        'cannot read worktree state (rebase-merge/update-refs)' 'an unreadable pending-ref list keeps the branch'
    rm "$SCRATCH/fail-inspection/cat"
    PATH="$SCRATCH/fail-inspection:$PATH" assert_prune_keeps "$RACE" race-pending-update "$pending_ids" -D \
        'KEEP race-pending-update:' 'a failed matcher cannot delete a pending --update-refs target'
    assert_eq 'the pending ref survives the matcher error' "${pending_ids%% *}" \
        "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-pending-update 2>/dev/null)"
    git -C "$RACE" show-ref --verify --quiet refs/heads/race-pending-update ||
        git -C "$RACE" update-ref refs/heads/race-pending-update "${pending_ids%% *}" '' || exit 1
    git -C "$stack" rebase --abort || exit 1
    git -C "$RACE" worktree remove "$stack" || exit 1
fi

# The filter pauses a real switch while HEAD is still detached and the index
# lock is held. The switch must be able to finish with a resolvable HEAD.
git -C "$RACE" worktree add -q --detach "$SCRATCH/race-switch" main || exit 1
printf '%s\n' 'switch-only.txt filter=pause-switch' > "$RACE/.gitattributes"
printf '%s\n' 'file to check out' > "$RACE/switch-only.txt"
git -C "$RACE" add .gitattributes switch-only.txt && git -C "$RACE" commit -qm 'checkout filter fixture' || exit 1
git -C "$RACE" branch race-switch main || exit 1
switch_ids=$(doc_resolve "$RACE" race-switch main) || exit 1
cat > "$SCRATCH/pause-switch" <<'SH'
#!/bin/sh
touch "$SWITCH_GATE.ready" || exit 1
attempts=0
until [ -e "$SWITCH_GATE.release" ]; do
    [ "$attempts" -lt 400 ] || exit 1
    sleep 0.1
    attempts=$((attempts + 1))
done
exec cat
SH
chmod +x "$SCRATCH/pause-switch"
git -C "$RACE" config filter.pause-switch.smudge "\"$SCRATCH/pause-switch\"" &&
    git -C "$RACE" config filter.pause-switch.required true || exit 1
SWITCH_GATE="$SCRATCH/race-switch-gate" git -C "$SCRATCH/race-switch" switch race-switch > "$SCRATCH/switch.log" 2>&1 &
switch_pid=$!
for ((attempts = 0; attempts < 200; attempts++)); do
    [ ! -e "$SCRATCH/race-switch-gate.ready" ] || break
    sleep 0.05
done
if [ -e "$SCRATCH/race-switch-gate.ready" ]; then
    assert_eq 'fixture: the switching worktree has not published HEAD yet' '' \
        "$(git -C "$SCRATCH/race-switch" symbolic-ref -q HEAD)"
    assert_prune_keeps "$RACE" race-switch "$switch_ids" -d \
        'KEEP race-switch: unverifiable: a worktree index is locked' 'keeps a branch during an ongoing switch'
else
    no 'fixture: switch reached its checkout filter' "$(cat "$SCRATCH/switch.log")"
fi
touch "$SCRATCH/race-switch-gate.release" || exit 1
if wait "$switch_pid"; then
    ok 'the overlapping switch completed'
else
    no 'the overlapping switch completed' "$(cat "$SCRATCH/switch.log")"
fi
assert_eq 'the overlapping switch still resolves HEAD to the branch tip' "${switch_ids%% *}" \
    "$(git -C "$SCRATCH/race-switch" rev-parse --verify HEAD 2>/dev/null)"
git -C "$RACE" worktree remove --force "$SCRATCH/race-switch" || exit 1
git -C "$RACE" config --remove-section filter.pause-switch || exit 1

# After committing the index Git runs the hook before it publishes HEAD.
# Switch between different trees so Git must write the new index.
git -C "$RACE" worktree add -q --detach "$SCRATCH/hook-switch" main^ || exit 1
git -C "$RACE" branch race-hook main || exit 1
hook_ids=$(doc_resolve "$RACE" race-hook main) || exit 1
mkdir "$SCRATCH/switch-hooks" || exit 1
cp "$SCRATCH/pause-switch" "$SCRATCH/switch-hooks/post-index-change" || exit 1
common=$(cd "$RACE" && cd "$(git rev-parse --git-common-dir)" && pwd -P) || exit 1
writer_lock="$common/repo-worktree-write.lock"
for access in unmanaged coordinated; do
    gate="$SCRATCH/hook-gate-$access"
    (
        if [ "$access" = coordinated ]; then
            mkdir "$writer_lock" || exit 1
            trap 'rmdir "$writer_lock"' EXIT
        fi
        SWITCH_GATE="$gate" git -C "$SCRATCH/hook-switch" -c core.hooksPath="$SCRATCH/switch-hooks" \
            switch race-hook </dev/null
    ) >"$gate.log" 2>&1 &
    switch_pid=$!
    for ((attempts = 0; attempts < 200; attempts++)); do
        [ ! -e "$gate.ready" ] || break
        sleep 0.05
    done
    if [ -e "$gate.ready" ]; then
        switch_dir=$(git -C "$SCRATCH/hook-switch" rev-parse --absolute-git-dir) || exit 1
        [ ! -e "$switch_dir/index.lock" ] || no 'fixture: the switch released index.lock' 'index is locked'
        assert_eq "$access: post-index-change runs before HEAD publication" '' \
            "$(git -C "$SCRATCH/hook-switch" symbolic-ref -q HEAD)"
        if [ "$access" = unmanaged ]; then
            REPO_PRUNE_WORKTREE_SCOPE= assert_prune_keeps "$RACE" race-hook "$hook_ids" -d \
                'exclusive access to all worktrees is not established' 'unmanaged switch retains its target'
        else
            assert_prune_keeps "$RACE" race-hook "$hook_ids" -d 'worktree writer active' \
                'coordinated switch retains its target through HEAD publication'
            [ -d "$writer_lock" ] || no 'prune leaves the active writer lock in place' 'lock removed'
        fi
    else
        no "$access: switch reached post-index-change" "$(cat "$gate.log")"
    fi
    touch "$gate.release" || exit 1
    wait "$switch_pid" || no "$access: switch exits successfully" "$(cat "$gate.log")"
    assert_eq "$access: the delayed switch publishes the requested branch" 'refs/heads/race-hook' \
        "$(git -C "$SCRATCH/hook-switch" symbolic-ref HEAD)"
    assert_eq "$access: HEAD resolves after the post-index-change hook returns" "${hook_ids%% *}" \
        "$(git -C "$SCRATCH/hook-switch" rev-parse --verify HEAD 2>/dev/null)"
    git -C "$SCRATCH/hook-switch" switch -q --detach main^ || exit 1
done
git -C "$RACE" worktree remove "$SCRATCH/hook-switch" || exit 1
REPO_PRUNE_WORKTREE_SCOPE="$SCRATCH/other-clone/.git" assert_prune_keeps "$RACE" race-hook "$hook_ids" -d \
    'exclusive access to all worktrees is not established' 'a different clone cannot authorize pruning here'
if result=$(doc_prune "$RACE" race-hook "$hook_ids" -d 2>&1); then
    assert_contains 'the same candidate can be pruned after the writer finishes' "$result" 'DELETED race-hook '
else
    no 'the same candidate can be pruned after the writer finishes' "$result"
fi

# Try the reverse ordering. A switch entering after the occupancy check
# must contend with the locks already held by prune.
git -C "$RACE" worktree add -q --detach "$SCRATCH/race-switch-after" main || exit 1
git -C "$RACE" branch race-switch-after main || exit 1
switch_ids=$(doc_resolve "$RACE" race-switch-after main) || exit 1
if result=$(SWITCH_BEFORE_DELETE=race-switch-after SWITCH_WORKTREE="$SCRATCH/race-switch-after" \
    SWITCH_STATUS="$SCRATCH/switch-status" doc_prune "$RACE" race-switch-after "$switch_ids" -d 2>&1); then
    assert_contains 'prune can delete the unused branch while holding the index locks' \
        "$result" 'DELETED race-switch-after '
else
    no 'prune can delete the unused branch while holding the index locks' "$result"
fi
if [ -s "$SCRATCH/switch-status" ] && [ "$(cat "$SCRATCH/switch-status")" != 0 ]; then
    ok 'a switch cannot acquire the index between the occupancy check and deletion'
else
    no 'a switch cannot acquire the index between the occupancy check and deletion' 'switch succeeded or was not attempted'
fi
assert_eq 'the refused switch leaves its original HEAD resolvable' "${switch_ids%% *}" \
    "$(git -C "$SCRATCH/race-switch-after" rev-parse --verify HEAD 2>/dev/null)"
git -C "$RACE" worktree remove --force "$SCRATCH/race-switch-after" || exit 1

git -C "$RACE" branch race-bad-upstream main || exit 1
bad_upstream_ids=$(doc_resolve "$RACE" race-bad-upstream main) || exit 1
git -C "$RACE" config remote.invalid-fetch.url ./unused.git &&
    git -C "$RACE" config remote.invalid-fetch.fetch '+refs/heads/*:refs/remotes/invalid-fetch/main' || exit 1
assert_prune_keeps "$RACE" race-bad-upstream "$bad_upstream_ids" -d \
    'KEEP race-bad-upstream: unverifiable: upstream lookup failed' 'keeps on a failed upstream lookup'
assert_eq 'an upstream lookup error preserves the ref' "${bad_upstream_ids%% *}" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-bad-upstream)"
git -C "$RACE" config --remove-section remote.invalid-fetch || exit 1

main_ids=$(doc_resolve "$RACE" main main) || exit 1
git -C "$RACE" branch race-replaced main || exit 1
result=$(RECREATE_AFTER_DELETE=race-replaced doc_prune "$RACE" race-replaced "$main_ids" -D 2>&1)
assert_eq 'a recreated branch returns the partial exit status' 2 "$?"
assert_contains 'a recreated branch is reported as a partial result' "$result" 'PARTIAL race-replaced:'
assert_eq 'the replacement ref still resolves' "${main_ids%% *}" \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-replaced)"
assert_eq 'the recreated branch keeps the new upstream, even at the same tip' 'refs/heads/main' \
    "$(git -C "$RACE" config branch.race-replaced.merge)"

git -C "$RACE" branch --track race-cleanup main >/dev/null || exit 1
config_lock="$(git -C "$RACE" rev-parse --absolute-git-dir)/config.lock"
: > "$config_lock" || exit 1
result=$(doc_prune "$RACE" race-cleanup "$main_ids" -D 2>&1)
assert_eq 'config lock failure returns the partial exit status' 2 "$?"
assert_contains 'config lock failure is reported as a partial result' "$result" 'PARTIAL race-cleanup:'
assert_not_contains 'partial cleanup has no DELETED success line' "$result" 'DELETED race-cleanup '
assert_eq 'the ref was removed despite failed cleanup' '' \
    "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-cleanup 2>/dev/null)"
assert_eq 'failed cleanup leaves the config intact' 'refs/heads/main' \
    "$(git -C "$RACE" config branch.race-cleanup.merge)"
rm -f "$config_lock"

git -C "$RACE" branch --track race-cleanup-guard main >/dev/null || exit 1
if result=$(RECREATE_DURING_CLEANUP=race-cleanup-guard RECREATE_STATUS="$SCRATCH/recreate-status" \
    doc_prune "$RACE" race-cleanup-guard "$main_ids" -D 2>&1); then
    assert_contains 'uncontended config cleanup succeeds' "$result" 'DELETED race-cleanup-guard '
else
    no 'uncontended config cleanup succeeds' "$result"
fi
if [ -s "$SCRATCH/recreate-status" ] && [ "$(cat "$SCRATCH/recreate-status")" != 0 ]; then
    ok 'a creator cannot reuse the branch name during config cleanup'
else
    no 'a creator cannot reuse the branch name during config cleanup' 'creation succeeded or was not attempted'
fi
if git -C "$RACE" branch --track race-cleanup-guard main >/dev/null; then
    ok 'the ref lock is released after config cleanup'
else
    no 'the ref lock is released after config cleanup' 'the branch name could not be reused'
fi

# Worktree config may live in the main gitdir or in a different linked
# worktree. Recreating the name makes these settings effective again.
git -C "$RACE" config extensions.worktreeConfig true || exit 1
git -C "$RACE" worktree add -q --detach "$SCRATCH/config-wt" main || exit 1
for config_tree in "$RACE" "$SCRATCH/config-wt"; do
    git -C "$RACE" branch --track race-wt-config main >/dev/null || exit 1
    git -C "$config_tree" config --worktree branch.race-wt-config.remote upstream || exit 1
    result=$(doc_prune "$RACE" race-wt-config "$main_ids" -d 2>&1)
    assert_eq 'surviving worktree config returns the partial exit status' 2 "$?"
    assert_contains 'prune identifies surviving worktree config' "$result" 'PARTIAL race-wt-config:'
    assert_not_contains 'worktree config precludes a DELETED success line' "$result" 'DELETED race-wt-config '
    assert_eq 'the ref was removed before checking for surviving config' '' \
        "$(git -C "$RACE" show-ref --verify --hash refs/heads/race-wt-config 2>/dev/null)"
    assert_eq 'worktree-specific settings remain available for inspection' upstream \
        "$(git -C "$config_tree" config --worktree branch.race-wt-config.remote)"
    git -C "$config_tree" config --worktree --remove-section branch.race-wt-config || exit 1
done
git -C "$RACE" worktree remove "$SCRATCH/config-wt" || exit 1

# run_doc_arm_4b <gh-answer> <resolved tip>: source the block in a fresh shell with
# `gh` standing in for the real one. The answers model stdout, stderr and
# exit status together, as observed
# for repo#1467:
#   echo        -> records its endpoint on stderr and returns a zero count
#   merged      -> one merged PR contains the commit
#   none        -> the commit is in no merged PR
#   merged_warning / none_warning -> successful count with a warning on stderr
#   incomplete  -> actual published jq over a merged PR missing its number and head
#   missing_tip -> the forge has no such commit
#   other_422   -> a 422 that says something else
#   other_sha   -> the missing-commit diagnostic, naming another commit
#   not_found   -> 404
#   offline     -> no network
#   raw         -> run the published jq on RAW_RESPONSE
run_doc_arm_4b() (  # <gh-answer> <resolved tip> [repo]
    cd "${3:-$BEHIND_REPO}" || exit 1
    unset tip
    GH_ANSWER="$1" GH_STUB_HEAD="$PR_BRANCH" GH_RAW_RESPONSE="${RAW_RESPONSE:-}" \
        BASH_ENV=/dev/null bash -c '
        gh() {
            local sha="${2#*/commits/}"
            sha="${sha%/pulls}"
            case "$GH_ANSWER" in
                echo)        printf "%s %s\n" "$1" "$2" >&2
                             printf "0   \n" ;;
                merged)      printf "1 150 %s 2026-06-28\n" "$GH_STUB_HEAD" ;;
                none)        printf "0   \n" ;;
                incomplete)  printf "%s\n" "[{\"merged_at\":\"2026-12-21T00:00:00Z\"}]" | jq -r "$4" ;;
                merged_warning) echo "gh: warning: HTTP trace" >&2
                                printf "1 150 %s 2026-06-28\n" "$GH_STUB_HEAD" ;;
                none_warning)   echo "gh: warning: HTTP trace" >&2
                                printf "0   \n" ;;
                missing_tip) gh_missing_commit "$sha" ;;
                other_422)   printf "{\"message\":\"Validation Failed\",\"status\":\"422\"}"
                             echo "gh: Validation Failed (HTTP 422)" >&2; return 1 ;;
                other_sha)   gh_missing_commit 1111111111111111111111111111111111111111 ;;
                not_found)   printf "{\"message\":\"Not Found\",\"status\":\"404\"}"
                             echo "gh: Not Found (HTTP 404)" >&2; return 1 ;;
                offline)     echo "gh: error connecting to api.github.com" >&2; return 1 ;;
                raw)         printf "%s\n" "$GH_RAW_RESPONSE" | jq -r "$4" ;;
            esac
        }
        gh_missing_commit() {
            printf "{\"message\":\"No commit found for SHA: %s\",\"status\":\"422\"}" "$1"
            printf "gh: No commit found for SHA: %s (HTTP 422)\n" "$1" >&2
            return 1
        }
        source /dev/stdin
    ' <<< "${ARM_4B//<branch-sha>/$2}"
)

ARM_4B_STDERR="$SCRATCH/arm-4b-stderr.txt"
if (ids=$(doc_resolve "$BEHIND_REPO" missing-branch main) &&
    run_doc_arm_4b echo "${ids%% *}") >/dev/null 2>"$ARM_4B_STDERR"; then
    no "documented arm 4b stops before calling gh when the branch is missing" "command succeeded"
else
    assert_not_contains "documented arm 4b stops before calling gh when the branch is missing" \
        "$(cat "$ARM_4B_STDERR")" "api repos/{owner}/{repo}/commits/"
fi

# The same block over the answers the forge gives (repo#1467). The two
# successful ones pass through as the count line the report reads. The
# missing-commit answer carries the SHA from the request, so it matches only
# when the diagnostic names the tip supplied by the resolver.
rc=0; ARM_4B_OUT="$(run_doc_arm_4b merged "${BEHIND_IDS%% *}" 2>"$ARM_4B_STDERR")" || rc=$?
assert_eq "documented arm 4b: a merged PR prints its number, head and date" \
    "1 150 $PR_BRANCH 2026-06-28" "$ARM_4B_OUT"
assert_eq "documented arm 4b: a merged PR exits 0" "0" "$rc"
rc=0; ARM_4B_OUT="$(run_doc_arm_4b none "${BEHIND_IDS%% *}" 2>"$ARM_4B_STDERR")" || rc=$?
assert_eq "documented arm 4b: no merged PR prints a zero count" "0   " "$ARM_4B_OUT"
assert_eq "documented arm 4b: no merged PR exits 0" "0" "$rc"
rc=0; ARM_4B_OUT="$(run_doc_arm_4b merged_warning "${BEHIND_IDS%% *}" 2>"$ARM_4B_STDERR")" || rc=$?
assert_eq "documented arm 4b: merged reply with stderr warning prints only its count" \
    "1 150 $PR_BRANCH 2026-06-28" "$ARM_4B_OUT"
assert_eq "documented arm 4b: merged reply with stderr warning exits 0" "0" "$rc"
assert_eq "documented arm 4b: merged reply preserves its warning on stderr" \
    "gh: warning: HTTP trace" "$(cat "$ARM_4B_STDERR")"
rc=0; ARM_4B_OUT="$(run_doc_arm_4b none_warning "${BEHIND_IDS%% *}" 2>"$ARM_4B_STDERR")" || rc=$?
assert_eq "documented arm 4b: zero reply with stderr warning prints only its count" \
    "0   " "$ARM_4B_OUT"
assert_eq "documented arm 4b: zero reply with stderr warning exits 0" "0" "$rc"
assert_eq "documented arm 4b: zero reply preserves its warning on stderr" \
    "gh: warning: HTTP trace" "$(cat "$ARM_4B_STDERR")"
rc=0; ARM_4B_OUT="$(run_doc_arm_4b missing_tip "${BEHIND_IDS%% *}" 2>"$ARM_4B_STDERR")" || rc=$?
assert_eq "documented arm 4b: a tip the forge never received prints the same zero count" \
    "0   " "$ARM_4B_OUT"
assert_eq "documented arm 4b: the missing-commit answer exits 0, it is not a failure" "0" "$rc"
assert_eq "documented arm 4b: the missing-commit answer leaves nothing on stderr" \
    "" "$(cat "$ARM_4B_STDERR")"
if command -v jq >/dev/null 2>&1; then
    rc=0; ARM_4B_OUT="$(run_doc_arm_4b incomplete "${BEHIND_IDS%% *}" 2>"$ARM_4B_STDERR")" || rc=$?
    assert_eq "documented arm 4b: incomplete merged PR prints no count line" "" "$ARM_4B_OUT"
    if [[ "$rc" -ne 0 ]]; then
        ok "documented arm 4b: incomplete merged PR exits non-zero"
    else
        no "documented arm 4b: incomplete merged PR exits non-zero" "exit 0"
    fi
else
    skip "documented arm 4b: incomplete merged PR fixture" "jq not installed"
fi
for answer in other_422 other_sha not_found offline; do
    rc=0; ARM_4B_OUT="$(run_doc_arm_4b "$answer" "${BEHIND_IDS%% *}" 2>"$ARM_4B_STDERR")" || rc=$?
    assert_eq "documented arm 4b: $answer prints no count line" "" "$ARM_4B_OUT"
    if [[ "$rc" -ne 0 ]]; then
        ok "documented arm 4b: $answer exits non-zero"
    else
        no "documented arm 4b: $answer exits non-zero" "exit 0"
    fi
    if [[ -s "$ARM_4B_STDERR" ]]; then
        ok "documented arm 4b: $answer leaves the failure on stderr"
    else
        no "documented arm 4b: $answer leaves the failure on stderr" "stderr is empty"
    fi
done

# Malformed raw responses must be rejected before filtering or formatting.
# Run the actual published block through classify() and the deletion set, using
# the genuinely unpushed branch whose work none of the earlier arms can clear.
if command -v jq >/dev/null 2>&1; then
    REPO="$MAIN_REPO"
    PR_LOOKUP_MODE="none"
    COMMIT_LOOKUP_MODE="raw"
    unpushed_ids=$(doc_resolve "$REPO" feature/unpushed "$DEFAULT") || exit 1
    while IFS='|' read -r label RAW_RESPONSE; do
        rc=0; ARM_4B_OUT="$(run_doc_arm_4b raw "${unpushed_ids%% *}" "$REPO" 2>"$ARM_4B_STDERR")" || rc=$?
        assert_eq "$label: raw lookup prints no count" "" "$ARM_4B_OUT"
        if [[ "$rc" -ne 0 ]]; then
            ok "$label: raw lookup exits non-zero"
        else
            no "$label: raw lookup exits non-zero" "exit 0"
        fi
        assert_eq "$label: unpushed branch is KEEP with an unverifiable tag" \
            "KEEP|unverifiable: commit-pulls lookup failed" "$(classify feature/unpushed)"
        assert_not_contains "$label: unpushed branch stays out of SAFE" \
            "$(safe_to_delete_set | tr '\n' ' ')" "feature/unpushed"
    done <<'RAW_FIXTURES'
invalid timestamp suffix|[{"number":27,"head":{"ref":"topic"},"merged_at":"2026-12-21 invalid"}]
invalid calendar date|[{"number":27,"head":{"ref":"topic"},"merged_at":"2026-02-30T01:02:03Z"}]
invalid time|[{"number":27,"head":{"ref":"topic"},"merged_at":"2026-12-21T25:02:03Z"}]
timestamp wrong type|[{"number":27,"head":{"ref":"topic"},"merged_at":true}]
object head ref|[{"number":27,"head":{"ref":{}},"merged_at":"2026-12-21T01:02:03Z"}]
number head ref|[{"number":27,"head":{"ref":42},"merged_at":"2026-12-21T01:02:03Z"}]
blank head ref|[{"number":27,"head":{"ref":""},"merged_at":"2026-12-21T01:02:03Z"}]
whitespace head ref|[{"number":27,"head":{"ref":"two words"},"merged_at":"2026-12-21T01:02:03Z"}]
newline head ref|[{"number":27,"head":{"ref":"topic\n"},"merged_at":"2026-12-21T01:02:03Z"}]
missing head|[{"number":27,"merged_at":"2026-12-21T01:02:03Z"}]
missing number|[{"head":{"ref":"topic"},"merged_at":"2026-12-21T01:02:03Z"}]
string number|[{"number":"27","head":{"ref":"topic"},"merged_at":"2026-12-21T01:02:03Z"}]
zero number|[{"number":0,"head":{"ref":"topic"},"merged_at":"2026-12-21T01:02:03Z"}]
negative number|[{"number":-27,"head":{"ref":"topic"},"merged_at":"2026-12-21T01:02:03Z"}]
fractional number|[{"number":27.5,"head":{"ref":"topic"},"merged_at":"2026-12-21T01:02:03Z"}]
missing merged_at|[{"number":27,"head":{"ref":"topic"}}]
object response|{}
scalar response|false
blank raw response|
malformed JSON|[
null array entry|[null]
valid match with malformed later entry|[{"number":27,"head":{"ref":"topic"},"merged_at":"2026-12-21T01:02:03Z"},{}]
RAW_FIXTURES

    # Controls use the same raw-response path. An empty array and an explicit
    # null merge time are both definite zero matches; a real match still clears.
    for RAW_RESPONSE in '[]' '[{"number":27,"head":{"ref":"topic"},"merged_at":null}]'; do
        assert_eq "raw zero match $RAW_RESPONSE: tag counts unique work" \
            "UNSAFE|unique work: 1 commits found nowhere else" "$(classify feature/unpushed)"
        assert_not_contains "raw zero match $RAW_RESPONSE: unpushed branch stays out of SAFE" \
            "$(safe_to_delete_set | tr '\n' ' ')" "feature/unpushed"
    done
    RAW_RESPONSE='[{"merged_at":null},{"number":6214,"head":{"ref":"fix/w-improvement"},"merged_at":"2026-08-19T01:02:03Z"}]'
    assert_eq "raw merged match: preserves the report tag" \
        "SAFE|landed (squash), merged PR #6214 via fix/w-improvement (2026-08-19)" "$(classify pr-6214-review)"
    assert_contains "raw merged match: review branch is in SAFE" \
        "$(safe_to_delete_set | tr '\n' ' ')" "pr-6214-review"
else
    skip "raw arm 4b validation fixtures" "jq not installed"
fi

# A failed same-name lookup is still 5c for every tip: nothing reaches arm 4b.
PR_LOOKUP_MODE="fail"
COMMIT_LOOKUP_MODE="merged"
REPO="$EXTENDED_REPO"
assert_eq "extended tip: forge lookup unavailable -> KEEP" "KEEP" "$(loss_check "$PR_BRANCH")"

REPO="$MAIN_REPO"
PR_MERGED_HEAD="$MAIN_PR_MERGED_HEAD"
PR_LOOKUP_MODE="none"
COMMIT_LOOKUP_MODE="none"

# ---------------------------------------------------------------------------
echo ""
echo "-- the documented same-name filter, run over a REST-shaped answer (repo#1442) --"
# ---------------------------------------------------------------------------
# The stubs above stand in for the forge AND for the jq that filters its answer,
# so they cannot show that the jq branches.md publishes does what they do. This
# block takes the `--jq` programs straight out of branches.md — every one that
# follows a same-name `state=all` pulls query: step 2's inventory count,
# then arm 4's verdict line — and runs them over the list the REST endpoint
# returns for the fixture above.
SAME_NAME_JQS=()
while IFS= read -r line; do
    SAME_NAME_JQS+=("$line")
done < <(awk -v q="'" '
    # index(), not a regex: the read is matched as a fixed string, so no awk
    # dialect has to agree on how the endpoint placeholders are escaped.
    index($0, "repos/{owner}/{repo}/pulls") && index($0, "-f state=all") && /\\$/ { want = 1; next }
    want && /^[ \t]*--jq / {
        sub("^[ \t]*--jq[ \t]*" q, ""); sub(q "[ \t]*$", "")
        print; want = 0; next
    }
    { want = 0 }' "$BRANCHES_MD")
assert_eq "branches.md makes two same-name PR reads (step 2 inventory, arm 4 verdict)" \
    "2" "${#SAME_NAME_JQS[@]}"

# What the shell hands jq: the doc closes the single-quoted program, splices the
# resolved SHA in, and reopens it — '"$tip"' in step 2's inventory, which reads
# the tip from the full ref itself. Arm 4 substitutes the printed ID for
# <branch-sha> directly in the jq string. tip_spliced does the same for
# either, and leaves a program carrying neither exactly as written.
TIP_SPLICE=\'\"\$tip\"\'
SHA_SPLICE='<branch-sha>'
tip_spliced() {  # <program-as-written> <tip>
    local program=$1 before after splice
    for splice in "$TIP_SPLICE" "$SHA_SPLICE"; do
        case "$program" in
            *"$splice"*)
                before=${program%%"$splice"*}
                after=${program#*"$splice"}
                printf '%s%s%s' "$before" "$2" "$after"
                return ;;
        esac
    done
    printf '%s' "$program"
}
UNSPLICED=""
for prog in ${SAME_NAME_JQS[@]+"${SAME_NAME_JQS[@]}"}; do
    case "$prog" in
        *'.merged_at != null and .head.sha == "'"$TIP_SPLICE"'"'* | \
        *'.merged_at != null and .head.sha == "'"$SHA_SPLICE"'"'*) ;;
        *)  UNSPLICED+="[$prog] " ;;
    esac
done
if [[ -z "$UNSPLICED" && "${#SAME_NAME_JQS[@]}" -gt 0 ]]; then
    ok "every same-name read requires merged AND recorded at the branch's tip, on one PR"
else
    no "every same-name read requires merged AND recorded at the branch's tip, on one PR" \
        "no tip condition in: ${UNSPLICED:-<no program extracted>}"
fi

# Arm 4 is handed the tip step 5 resolved before 5a — not a second lookup,
# which would be one more place for a name to be read the wrong way.
if [[ "${#SAME_NAME_JQS[@]}" -eq 2 ]]; then
    assert_contains "arm 4's filter is handed the tip resolved at the start of step 5" \
        "${SAME_NAME_JQS[1]}" "$SHA_SPLICE"
    assert_contains "the inventory count keeps its own full-ref tip lookup" \
        "${SAME_NAME_JQS[0]}" "$TIP_SPLICE"
fi

# The REST list for head=<owner>:fix/123-parser-crash, newest first. #151 is the
# trap for a filter that tests the two conditions on different PRs: it is
# recorded AT the late commit but was closed without merging.
PULLS_JSON="$SCRATCH/pulls-1442.json"
cat > "$PULLS_JSON" <<JSON
[
  {"number": 151, "state": "closed", "merged_at": null,
   "head": {"ref": "$PR_BRANCH", "sha": "$EXTENDED_TIP"}},
  {"number": 150, "state": "closed", "merged_at": "2026-06-28T09:14:03Z",
   "head": {"ref": "$PR_BRANCH", "sha": "$PR_HEAD_1442"}}
]
JSON

if ! command -v jq >/dev/null 2>&1; then
    skip "fixture run of the documented same-name filters" "jq not installed"
elif [[ "${#SAME_NAME_JQS[@]}" -ne 2 ]]; then
    no "fixture run of the documented same-name filters" "expected 2 programs in $BRANCHES_MD"
else
    run_same_name_jq() {  # <index> <tip>
        jq -r "$(tip_spliced "${SAME_NAME_JQS[$1]}" "$2")" "$PULLS_JSON" 2>&1
    }
    # Control: the payload really reproduces the report. The pre-#1442 filter
    # (name and merge date only) says the PR landed whatever the tip is.
    assert_eq "control: the name-only filter clears the branch at any tip" \
        "1 150 2026-06-28" \
        "$(jq -r '[.[] | select(.merged_at != null)] | "\(length) \(.[0].number // "") \((.[0].merged_at // "")[0:10])"' "$PULLS_JSON" 2>&1)"

    assert_eq "inventory count: 1 at the recorded head" "1" "$(run_same_name_jq 0 "$PR_HEAD_1442")"
    assert_eq "inventory count: 0 at the later commit" "0" "$(run_same_name_jq 0 "$EXTENDED_TIP")"
    assert_eq "inventory count: 0 behind the recorded head" "0" "$(run_same_name_jq 0 "$BEHIND_TIP")"
    assert_eq "arm 4 verdict: the PR number and date at the recorded head" \
        "1 150 2026-06-28" "$(run_same_name_jq 1 "$PR_HEAD_1442")"
    # "0  " — a zero count and two empty fields, exactly as with no merged PR.
    assert_eq "arm 4 verdict: nothing at the later commit, though PR #151 is recorded there" \
        "0  " "$(run_same_name_jq 1 "$EXTENDED_TIP")"
    assert_eq "arm 4 verdict: nothing behind the recorded head" \
        "0  " "$(run_same_name_jq 1 "$BEHIND_TIP")"
    # An unresolved tip splices in as the empty string and must match no PR.
    assert_eq "arm 4 verdict: an empty tip matches nothing" "0  " "$(run_same_name_jq 1 "")"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- same-named tag: the local checks must read the branch, not the tag (repo#1470) --"
# ---------------------------------------------------------------------------
# Git resolves a short name against refs/tags/<name> before refs/heads/<name>,
# so once a tag shares a branch's name, the short name IS the tag. Step 5 used
# to pass the short name to 5a and to arms 1-3. With the tag left at the commit
# a squash-merge landed from, those checks read the tag — whose content is
# exactly what main holds — proved the TAG landed, and cleared a branch that
# had since gained a commit nothing else holds. The check now resolves
# refs/heads/<branch> and refs/heads/<default> to commit IDs first and hands
# those IDs to every local check.
#
# Three copies of one repository, one per git the checks run under: the host
# git, the merge-tree-less shim, and a copy that also gets a tag named like the
# default branch. `topic` is the candidate; `control` really landed and never
# moved. Both carry a tag at the commit their squash-merge landed from.
COLLISION_UNIQUE="written on topic after its squash-merge, never pushed"
for variant in real shim default-tag; do build_tag_collision_fixture "$variant"; done
PR_LOOKUP_MODE="none"
COMMIT_LOOKUP_MODE="none"

REPO="$SCRATCH/tag-collision/real/repo"
TOPIC_TIP="$(git -C "$REPO" rev-parse --verify refs/heads/topic)"
TOPIC_LANDED="$(git -C "$REPO" rev-parse --verify refs/tags/topic)"
MAIN_TIP="$(git -C "$REPO" rev-parse --verify refs/heads/main)"
MAIN_TREE="$(git -C "$REPO" rev-parse "$MAIN_TIP^{tree}")"
if [[ -n "$TOPIC_TIP" && "$TOPIC_TIP" != "$TOPIC_LANDED" ]]; then
    ok "fixture: the branch and its same-named tag point at different commits"
else
    no "fixture: the branch and its same-named tag point at different commits" \
       "branch [$TOPIC_TIP], tag [$TOPIC_LANDED]"
fi

# The trap, read-only, through the short name: 5a loses the branch's later
# commit, and each local arm is handed the tag, whose content main holds.
SHORT_5A="$(git -C "$REPO" log --oneline topic --not main --remotes 2>/dev/null)"
assert_contains "the short name reports the tag's commit to 5a" "$SHORT_5A" "T1: change"
assert_not_contains "the short name hides the branch's later commit from 5a" "$SHORT_5A" "T2: unique work"
if [[ "$HAS_MERGE_TREE" == 1 ]]; then
    assert_eq "the short name lets merge-tree prove the tag's content landed" \
        "$MAIN_TREE" "$(git -C "$REPO" merge-tree --write-tree main topic 2>/dev/null)"
    BRANCH_MT="$(git -C "$REPO" merge-tree --write-tree "$MAIN_TIP" "$TOPIC_TIP" 2>/dev/null)"
    if [[ -n "$BRANCH_MT" && "$BRANCH_MT" != "$MAIN_TREE" ]]; then
        ok "handed the two tips, merge-tree sees the branch's content is not in main"
    else
        no "handed the two tips, merge-tree sees the branch's content is not in main" \
           "merge-tree said [$BRANCH_MT]; main's tree is [$MAIN_TREE]"
    fi
else
    skip "the short name lets merge-tree prove the tag's content landed" \
         "git merge-tree --write-tree unsupported (git < 2.38)"
    skip "handed the two tips, merge-tree sees the branch's content is not in main" \
         "git merge-tree --write-tree unsupported (git < 2.38)"
fi
rc=0; git -C "$REPO" diff --quiet main topic 2>/dev/null || rc=$?
assert_eq "the short name makes the exact-tree diff exit 0 for the tag" "0" "$rc"
rc=0; git -C "$REPO" diff --quiet "$MAIN_TIP" "$TOPIC_TIP" 2>/dev/null || rc=$?
assert_eq "handed the two tips, the exact-tree diff differs" "1" "$rc"
assert_not_contains "the short name gives git cherry only the landed patch" \
    "$(git -C "$REPO" cherry main topic 2>/dev/null)" "+ "
assert_contains "handed the two tips, git cherry reports the unmatched later commit" \
    "$(git -C "$REPO" cherry "$MAIN_TIP" "$TOPIC_TIP" 2>/dev/null)" "+ "

# The classifier, with the forge supplying no containment proof: the later
# commit is counted in 5a and no arm clears the branch.
assert_eq "tag collision: no forge proof -> UNSAFE, never SAFE" "UNSAFE" "$(loss_check topic)"
assert_eq "tag collision: 5a counted both branch commits, the later one included" \
    "unique work: 2 commits found nowhere else" "$(loss_tag topic)"
# The forge arms are asked about the branch's tip, the commit a prune would
# delete. A PR recorded at the tag's commit — where the squash-merge landed —
# says nothing about a branch that has moved past it.
PR_LOOKUP_MODE="merged"
PR_MERGED_HEAD="$TOPIC_LANDED"
assert_eq "tag collision: a merged PR recorded at the tag's commit does not clear the later tip" \
    "UNSAFE" "$(loss_check topic)"
PR_MERGED_HEAD="$TOPIC_TIP"
assert_eq "tag collision: a merged PR recorded at the branch's own tip still clears it" \
    "SAFE|landed (squash), merged PR #150 (2026-06-28)" "$(classify topic)"
PR_LOOKUP_MODE="fail"
assert_eq "tag collision: forge unavailable -> KEEP, never SAFE" \
    "KEEP|unverifiable: forge lookup failed" "$(classify topic)"
PR_LOOKUP_MODE="none"

# The control: resolving refs/heads/control gives the commit the tag names,
# so a branch that really landed is cleared exactly as before.
assert_eq "tag collision: the landed control, tagged at its tip, still clears" \
    "SAFE|landed (squash), patch-id equivalent (git cherry)" "$(classify control)"
SAFE_SET="$(safe_to_delete_set | tr '\n' ' ')"
assert_not_contains "tag collision: the extended branch is not offered for deletion" "$SAFE_SET" "topic"
assert_contains "tag collision: the landed control is offered for deletion" "$SAFE_SET" "control"
# The prune run itself: the branch, its tip and the file all survive, and the
# control is deleted exactly as before.
PRUNE_OUT="$(prune_run)"
assert_contains "tag collision: a prune run keeps the extended branch" \
    "$PRUNE_OUT" "KEPT topic — unique work: 2 commits found nowhere else"
assert_not_contains "tag collision: a prune run deletes nothing named topic" "$PRUNE_OUT" "DELETED topic"
assert_contains "tag collision: a prune run still deletes the landed control" \
    "$PRUNE_OUT" "DELETED control — landed (squash), patch-id equivalent (git cherry)"
assert_eq "tag collision: the branch still points at the later commit after the prune run" \
    "$TOPIC_TIP" "$(git -C "$REPO" rev-parse --verify --quiet refs/heads/topic)"
assert_eq "tag collision: the file is still readable through the branch ref" \
    "$COLLISION_UNIQUE" "$(git -C "$REPO" show refs/heads/topic:only-on-branch.txt 2>/dev/null)"

# The same shape under a git without merge-tree --write-tree. The tree diff
# and patch-equivalence fallback must keep the branch too: through the short
# name, `git diff --quiet main topic` exited 0 for the tag — the
# "identical tree" verdict — and the prune run deleted the branch.
REPO="$SCRATCH/tag-collision/shim/repo"
TOPIC_TIP="$(git -C "$REPO" rev-parse --verify refs/heads/topic)"
assert_eq "fallback: tag collision -> UNSAFE, not the identical-tree verdict" \
    "UNSAFE" "$(mt_unsupported_loss_check topic)"
assert_eq "fallback: tag collision counts both branch commits" \
    "unique work: 2 commits found nowhere else" "$( PATH="$SHIM_DIR:$PATH"; loss_tag topic )"
assert_eq "fallback: the landed control still clears under the shim" \
    "SAFE|landed (squash), patch-id equivalent (git cherry)" \
    "$( PATH="$SHIM_DIR:$PATH"; classify control )"
PRUNE_OUT="$( PATH="$SHIM_DIR:$PATH"; prune_run )"
assert_contains "fallback: a prune run keeps the extended branch" "$PRUNE_OUT" "KEPT topic"
assert_not_contains "fallback: a prune run deletes nothing named topic" "$PRUNE_OUT" "DELETED topic"
assert_contains "fallback: a prune run still deletes the landed control" "$PRUNE_OUT" "DELETED control"
assert_eq "fallback: the branch still points at the later commit after the prune run" \
    "$TOPIC_TIP" "$(git -C "$REPO" rev-parse --verify --quiet refs/heads/topic)"
assert_eq "fallback: the file is still readable through the branch ref" \
    "$COLLISION_UNIQUE" "$(git -C "$REPO" show refs/heads/topic:only-on-branch.txt 2>/dev/null)"

# A tag named like the default branch, left at the first commit. Through the
# short name, 5a excluded the tag's history instead of main's, and reported
# main's own unpushed commit as work a branch at main's tip holds "nowhere
# else". The resolved default is the local branch, so that branch carries
# nothing unique, and the other two verdicts do not move.
REPO="$SCRATCH/tag-collision/default-tag/repo"
FIRST_COMMIT="$(git -C "$REPO" rev-list --max-parents=0 refs/heads/main)"
git -C "$REPO" tag main "$FIRST_COMMIT"
git -C "$REPO" branch main-holds-it refs/heads/main
assert_contains "default tag: the short name leaks main's own unpushed commit into 5a" \
    "$(git -C "$REPO" log --oneline refs/heads/main-holds-it --not main --remotes 2>/dev/null)" \
    "squash: change (#8)"
assert_eq "default tag: a branch main already contains is still 'no unique commits'" \
    "SAFE|no unique commits" "$(classify main-holds-it)"
assert_eq "default tag: the candidate's verdict is unchanged by the tag named main" \
    "UNSAFE|unique work: 2 commits found nowhere else" "$(classify topic)"
assert_eq "default tag: the control's verdict is unchanged by the tag named main" \
    "SAFE|landed (squash), patch-id equivalent (git cherry)" "$(classify control)"

# A name that is a tag and not a branch. The prune loop enumerates refs/heads/,
# so it never offers one; the classifier is asked directly, for a candidate the
# inventory handed over that is gone by the time step 5 runs. Its content has
# landed, which the short name was happy to confirm.
git -C "$REPO" tag tags-only "$(git -C "$REPO" rev-parse refs/tags/control)"
TAG_ONLY_KEEP="KEEP|unverifiable: cannot resolve refs/heads/tags-only"
assert_eq "tag-only candidate: KEEP, unverifiable — the tag is not the branch" \
    "$TAG_ONLY_KEEP" "$(classify tags-only)"
assert_eq "tag-only candidate: a merged-PR answer at the tag's commit changes nothing" \
    "$TAG_ONLY_KEEP" \
    "$( PR_LOOKUP_MODE=merged PR_MERGED_HEAD="$(git -C "$REPO" rev-parse refs/tags/tags-only)"; classify tags-only )"
# The default, missing locally, with a tag of that name: the same 5c, whatever
# the forge would have said about the candidate.
git -C "$REPO" tag trunk "$FIRST_COMMIT"
TOPIC_TIP="$(git -C "$REPO" rev-parse --verify refs/heads/topic)"
assert_eq "missing default: KEEP, unverifiable — the tag named trunk is not refs/heads/trunk" \
    "KEEP|unverifiable: cannot resolve refs/heads/trunk" "$( DEFAULT=trunk; classify topic )"
assert_eq "missing default: still KEEP with a merged PR recorded at the candidate's tip" \
    "KEEP|unverifiable: cannot resolve refs/heads/trunk" \
    "$( DEFAULT=trunk PR_LOOKUP_MODE=merged PR_MERGED_HEAD="$TOPIC_TIP"; classify topic )"

# The published commands, lifted out of branches.md and run as written against
# this copy, which carries a tag named like the candidate, one named like the
# default branch, one named like a branch that does not exist, and one for the
# default under a name no local branch has.
MAIN_TIP="$(git -C "$REPO" rev-parse --verify refs/heads/main)"
TOPIC_IDS="$(doc_resolve "$REPO" topic main)"
assert_eq "documented resolver prints both exact branch IDs in order" \
    "$TOPIC_TIP $MAIN_TIP" "$TOPIC_IDS"
for missing in tags-only trunk; do
    if [[ "$missing" == tags-only ]]; then
        candidate=tags-only; base=main
    else
        candidate=topic; base=trunk
    fi
    if output="$(doc_resolve "$REPO" "$candidate" "$base" 2>"$SCRATCH/resolve-error")"; then
        no "documented resolver rejects missing refs/heads/$missing" "command succeeded"
    else
        assert_eq "a missing $missing ref returns no partial IDs" "" "$output"
        assert_contains "a missing $missing ref reports the step 5c reason" \
            "$(cat "$SCRATCH/resolve-error")" "unverifiable: cannot resolve refs/heads/$missing"
    fi
done

FIVE_A="$(doc_block_after '#### 5a.')"
DOC_5A="$(doc_probe "$REPO" topic "$TOPIC_IDS" "$FIVE_A")"
assert_contains "documented 5a finds the later commit" "$DOC_5A" "T2: unique work"
assert_eq "documented 5a counts both branch commits" "2" "$(printf '%s\n' "$DOC_5A" | grep -c .)"
for arm in 1 2; do
    if [[ "$arm" == 1 && "$HAS_MERGE_TREE" != 1 ]]; then
        skip "documented arm 1 tree comparison" "git merge-tree --write-tree unsupported"
        continue
    fi
    rc=0
    doc_probe "$REPO" topic "$TOPIC_IDS" "$(doc_block_after "**Arm $arm ")" || rc=$?
    assert_eq "documented arm $arm detects the different tree in a fresh shell" "1" "$rc"
done
ARM_3="$(doc_block_after '**Arm 3 ')"
assert_contains "documented arm 3 reports the later commit as not in main" \
    "$(doc_probe "$REPO" topic "$TOPIC_IDS" "$ARM_3")" "+ "
CONTROL_IDS="$(doc_resolve "$REPO" control main)"
assert_matches "documented arm 3 still clears the landed control" \
    "$(doc_probe "$REPO" control "$CONTROL_IDS" "$ARM_3")" '^-[[:space:]][[:xdigit:]]+$'
assert_eq "documented arm 4 filters on the branch's own name" \
    "state=all head=fixture:topic" \
    "$(doc_probe "$REPO" topic "$TOPIC_IDS" "$ARM_4")"
assert_eq "documented arm 4b asks about the resolved branch tip, not the same-named tag" \
    "api repos/{owner}/{repo}/commits/$TOPIC_TIP/pulls" \
    "$(doc_probe "$REPO" topic "$TOPIC_IDS" "$ARM_4B" 2>&1 >/dev/null)"

# Run the published name inventory, including its shell quoting.
INVENTORY="$(doc_block_after '### 1. Inventory')"
git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main || exit 1
assert_eq "inventory gives exact assignments even for branches that share a tag name" \
    "$(printf '%s\n' default=main "branch='control'" "branch='main'" "branch='main-holds-it'" "branch='topic'")" \
    "$(run_published "$REPO" "$INVENTORY")"
assert_contains "the shortened inventory would name the shadowed branch heads/<name>" \
    "$(run_published "$REPO" "git for-each-ref --format='%(refname:short)' refs/heads/" | paste -sd ' ' -)" \
    "heads/topic"

# In both collisions, the short name origin/main points at topic's unique
# commit. Only the real remote-tracking ref belongs in the explicit exclusion.
EXPLICIT_5A="$(doc_block_after 'If only the origin default')"
for namespace in heads tags; do
    shadow="refs/$namespace/origin/main"
    git -C "$REPO" update-ref "$shadow" "$TOPIC_TIP" || exit 1
    assert_eq "inventory identifies main with a shadow in $namespace" \
        default=main "$(run_published "$REPO" "$INVENTORY" | sed -n '1p')"
    assert_contains "explicit 5a finds the unique commit with a shadow in $namespace" \
        "$(doc_probe "$REPO" topic "$TOPIC_IDS" "$EXPLICIT_5A")" "T2: unique work"
    git -C "$REPO" update-ref -d "$shadow" "$TOPIC_TIP" || exit 1
done

# Leave a tag where the remote-tracking ref is missing. The lookup must fail
# before git log can return an empty (deletable) result.
git -C "$REPO" tag origin/main "$TOPIC_TIP" || exit 1
git -C "$REPO" update-ref -d refs/remotes/origin/main || exit 1
if doc_probe "$REPO" topic "$TOPIC_IDS" "$EXPLICIT_5A" >/dev/null 2>&1; then
    no "explicit 5a rejects a missing remote-tracking ref" "command succeeded"
else
    ok "explicit 5a rejects a missing remote-tracking ref"
fi

# Step 2 also uses the inventory default to report branches already merged.
MERGED_CMD="$(sed -n 's/.*(`\(git branch --merged [^`]*\)`).*/\1/p' "$BRANCHES_MD")"
assert_contains "the merged-branch inventory uses local main with a same-named tag" \
    "$(default=main run_published "$REPO" "$MERGED_CMD")" "main-holds-it"

# Literal names and their expanded spellings point at opposite commits.
# Copy the actual inventory assignments into a fresh shell as the command directs.
literal_branch='feature/$VERSION&more'
literal_default='release/$VERSION'
git -C "$REPO" branch "$literal_branch" "$TOPIC_TIP" || exit 1
git -C "$REPO" branch 'feature/v1&more' "$MAIN_TIP" || exit 1
git -C "$REPO" branch "$literal_default" "$MAIN_TIP" || exit 1
git -C "$REPO" branch release/v1 "$TOPIC_TIP" || exit 1
git -C "$REPO" update-ref "refs/remotes/origin/$literal_default" "$MAIN_TIP" || exit 1
git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$literal_default" || exit 1
inventory=$(run_published "$REPO" "$INVENTORY")
assignments=$(printf '%s\n' "$inventory" | grep -Fx -e "$(printf 'default=%q' "$literal_default")" \
    -e "branch='$literal_branch'")
literal_ids=$(VERSION=v1 run_published "$REPO" "$assignments
$(doc_block_after '**Resolve both refs')")
assert_eq "the inventoried literal candidate and default resolve to their own commit IDs" \
    "$TOPIC_TIP $MAIN_TIP" "$literal_ids"
assert_contains "5a lists the literal candidate's unique commit" \
    "$(doc_probe "$REPO" "$literal_branch" "$literal_ids" "$FIVE_A")" "T2: unique work"

# The short spelling of the remote default would now hide the unique commit.
git -C "$REPO" update-ref refs/remotes/origin/release/v1 "$TOPIC_TIP" || exit 1
assert_contains "explicit 5a excludes the literal remote default" \
    "$(DEFAULT="$literal_default" VERSION=v1 doc_probe "$REPO" "$literal_branch" "$literal_ids" "$EXPLICIT_5A")" \
    "T2: unique work"
assert_contains "the merged inventory reads the literal local default" \
    "$(VERSION=v1 run_published "$REPO" "$assignments
$MERGED_CMD")" "main-holds-it"

OPEN_QUERY=$(sed -n 's/^  `\(gh api .* -f state=open .*\)`$/\1/p' "$BRANCHES_MD")
assert_eq "the open PR check sends the literal name as one query field" \
    "state=open head=fixture:$literal_branch" \
    "$(VERSION=v1 doc_probe "$REPO" "$literal_branch" "$literal_ids" "$OPEN_QUERY")"
for query in "$(doc_block_after '#### MERGED PR BRANCHES')" "$ARM_4"; do
    assert_eq "the merged PR check sends the literal name as one query field" \
        "state=all head=fixture:$literal_branch" \
        "$(VERSION=v1 doc_probe "$REPO" "$literal_branch" "$literal_ids" "$query")"
done

REPO="$MAIN_REPO"
PR_MERGED_HEAD="$MAIN_PR_MERGED_HEAD"
PR_LOOKUP_MODE="none"
COMMIT_LOOKUP_MODE="none"

# ---------------------------------------------------------------------------
echo ""
echo "-- degraded path: git < 2.38 has no \`merge-tree --write-tree\` (repo#46) --"
# ---------------------------------------------------------------------------
# The documented fallback chain (branches.md:161) is `merge-tree` -> `git diff
# --quiet` -> merged-PR lookup. On a modern git the merge-tree arm always wins, so
# the fallback arms have zero natural coverage. Force them by running loss_check
# under a git that fails on merge-tree, and pin the failure DIRECTION: the
# degraded path must never classify SAFE unless containment is otherwise proven
# (identical trees or a merged PR). "Degrades to SAFE" is precisely the
# silent-data-loss failure repo#39 was filed to prevent — this is the coverage it
# left untested. Runs on every git version; the shim forces the fallback.

# (a) Identical trees: `git diff --quiet` exits 0 — the legitimate degraded
#     success path (exit 0 is documented proof of containment).
PR_LOOKUP_MODE="none"
assert_eq "fallback: identical-tree branch -> SAFE via \`git diff --quiet\`" \
    "SAFE" "$(mt_unsupported_loss_check feature/identical)"
assert_eq "fallback: identical-tree tag names the tree arm, not a squash arm" \
    "landed, identical tree" \
    "$( PATH="$SHIM_DIR:$PATH"; loss_tag feature/identical )"

# (a2) Patch-id equivalence needs no merge-tree at all, so the single-commit
#      squash-landed branch is still cleared — and still labelled as landed —
#      on a git that predates `merge-tree --write-tree` (repo#97).
assert_eq "fallback: single-commit squash-landed -> SAFE via patch-id" \
    "SAFE" "$(mt_unsupported_loss_check feature/cherry-landed)"
assert_eq "fallback: patch-id tag survives the degraded path" \
    "landed (squash), patch-id equivalent (git cherry)" \
    "$( PATH="$SHIM_DIR:$PATH"; loss_tag feature/cherry-landed )"

# (b) main advanced past a squash-merge, no forge help: diff differs, PR lookup
#     finds nothing -> UNSAFE. The primary (merge-tree) path calls this SAFE;
#     degraded correctly will not, because it cannot prove containment.
PR_LOOKUP_MODE="none"
assert_eq "fallback: squash-merged (main advanced), no PR -> UNSAFE" \
    "UNSAFE" "$(mt_unsupported_loss_check feature/squashed)"
assert_not_safe "fallback: squash-merged branch never degrades to SAFE" \
    "$(mt_unsupported_loss_check feature/squashed)"

# (c) Same, but the forge lookup itself fails (5c) -> KEEP, never SAFE.
PR_LOOKUP_MODE="fail"
assert_eq "fallback: squash-merged (main advanced), forge down -> KEEP" \
    "KEEP" "$(mt_unsupported_loss_check feature/squashed)"

# (d) A merged PR still rescues a branch without merge-tree — the forge arm is
#     independent of the containment probe.
PR_LOOKUP_MODE="merged"
assert_eq "fallback: merged-PR lookup clears the branch without merge-tree" \
    "SAFE" "$(mt_unsupported_loss_check feature/pr-merged)"
PR_LOOKUP_MODE="none"

# Shim hygiene: the PATH override was confined to subshells, so a REAL merge-tree
# (when the host has one) must still resolve here — no leak into later cases.
if [[ "$HAS_MERGE_TREE" == 1 ]]; then
    if git -C "$REPO" merge-tree --write-tree main feature/squashed >/dev/null 2>&1; then
        ok "merge-tree shim did not leak into the real environment"
    else
        no "merge-tree shim did not leak into the real environment" \
            "real merge-tree unavailable after the shim subshells"
    fi
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- report tags: every verdict names the check that fired (repo#97) --"
# ---------------------------------------------------------------------------
# The operator-facing half of the fix: a bare "SAFE TO DELETE" cannot be audited
# after the fact. Each verdict must carry a tag, "landed" tags must be visibly
# distinct from "unique work", and every tag this suite emits must appear in the
# vocabulary table branches.md publishes (asserted in the doc-drift block below).
PR_LOOKUP_MODE="merged"
COMMIT_LOOKUP_MODE="merged"
UNTAGGED=""
for b in feature/squashed feature/unpushed feature/pushed feature/pr-merged \
         feature/cherry-landed feature/identical pr-6214-review; do
    t="$(loss_tag "$b")"
    [[ -z "$t" ]] && UNTAGGED+="$b "
done
if [[ -z "$UNTAGGED" ]]; then
    ok "every classified branch carries a report tag"
else
    no "every classified branch carries a report tag" "untagged: $UNTAGGED"
fi
COMMIT_LOOKUP_MODE="none"

# A landed branch and a unique-work branch must not read the same.
LANDED_TAG="$(loss_tag feature/cherry-landed)"
PR_LOOKUP_MODE="none"
UNIQUE_TAG="$(loss_tag feature/unpushed)"
assert_contains "landed branches are tagged 'landed'" "$LANDED_TAG" "landed"
assert_not_contains "a landed tag never reads as unique work" "$LANDED_TAG" "unique work"
assert_contains "unique work is tagged 'unique work'" "$UNIQUE_TAG" "unique work"
assert_not_contains "a unique-work tag never reads as landed" "$UNIQUE_TAG" "landed"

# ---------------------------------------------------------------------------
echo ""
echo "-- worktree removal: a failed git status is KEEP, never clean (repo#684) --"
# ---------------------------------------------------------------------------
# Transcription of the branches.md step 5 worktree gate. Echoes the verdict and
# removes the worktree only on CLEAN.
wt_gate() {  # <path> -> KEEP | SKIP | REMOVED
    local path="$1" rc=0 wt_status
    wt_status=$(git -C "$path" status --porcelain 2>&1) || rc=$?
    if [ "$rc" -ne 0 ]; then echo KEEP
    elif [ -n "$wt_status" ]; then echo SKIP
    else git -C "$REPO" worktree remove "$path" >/dev/null 2>&1 && echo REMOVED; fi
}

WT_CLEAN="$(dirname "$REPO")/wt-clean-684"
WT_BROKEN="$(dirname "$REPO")/wt-broken-684"
git -C "$REPO" worktree add -q -b wt/clean-684 "$WT_CLEAN" main >/dev/null 2>&1
git -C "$REPO" worktree add -q -b wt/broken-684 "$WT_BROKEN" main >/dev/null 2>&1
# Break status: a gitlink whose submodule .git file points at a missing dir.
git -C "$WT_BROKEN" update-index --add --cacheinfo "160000,$(git -C "$REPO" rev-parse main),broken-sub" >/dev/null 2>&1
mkdir -p "$WT_BROKEN/broken-sub"
printf 'gitdir: %s/no-such-gitdir\n' "$(dirname "$REPO")" > "$WT_BROKEN/broken-sub/.git"

git -C "$WT_BROKEN" status --porcelain >/dev/null 2>&1
if [[ $? -ne 0 ]]; then
    ok "fixture really fails: git status exits non-zero in the broken worktree"
    assert_eq "broken-status worktree classifies KEEP" "KEEP" "$(wt_gate "$WT_BROKEN")"
    if [[ -d "$WT_BROKEN" ]]; then ok "broken-status worktree was not removed"
    else no "broken-status worktree was not removed" "directory is gone"; fi
else
    no "fixture really fails: git status exits non-zero in the broken worktree" "git status exited 0"
fi
assert_eq "control: a clean worktree is still removed" "REMOVED" "$(wt_gate "$WT_CLEAN")"

# ---------------------------------------------------------------------------
echo ""
echo "-- the command guard admits the deletion block (repo#1622) --"
# ---------------------------------------------------------------------------
# The guard (default guards.rmScope=repo) denies an rm whose target it cannot
# resolve to a path and fails the WHOLE Bash call closed, so a lock released
# through a variable never ran at all: /repo:branches --prune stopped at every
# record. The block now spells <common-dir> out as a literal in release_lock.
# These drive the REAL guard with a Claude Code PreToolUse payload carrying the
# block exactly as an agent pastes it, placeholders filled, against a scratch
# clone with none of Loom's own worktrees in it; a denial there would have been
# the end of the prune. The variable-rooted form is still denied: the guard's
# fail-closed rule is untouched, and only the block changed.
#
# Loom-managed consumers run Loom's own vendored guard when Repo Skills' is not
# installed, so both are driven: hooks/repo/guard-destructive.sh, and the copy
# Loom ships under .loom/hooks (skipped where that payload is not present, as
# in a consumer's installed test tree).
GUARD_REPO="$SCRATCH/guard-repo"
git_fixture_init "$GUARD_REPO" -b main >/dev/null
git -C "$GUARD_REPO" -c user.email=guard@example.invalid -c user.name='Guard Fixture' \
    commit -q --allow-empty -m "guard: base"
git -C "$GUARD_REPO" branch feature/guard-d main
# Not guard-D: on a case-insensitive filesystem (macOS) the two ref files are
# one, and deleting the first would take the second with it.
git -C "$GUARD_REPO" branch feature/guard-force main
git -C "$GUARD_REPO" worktree add -q "$SCRATCH/guard-wt" -b guard-wt main
GUARD_COMMON="$(cd "$GUARD_REPO/.git" && pwd -P)"
GUARD_MAIN_IDS="$(doc_resolve "$GUARD_REPO" main main)" || exit 1
read -r GUARD_MAIN_SHA _ <<< "$GUARD_MAIN_IDS"

# filled_block <delete-flag> <common-dir> -> the deletion block as an agent
# pastes it for feature/guard-d: every placeholder filled.
filled_block() {  # <-d|-D> <common-dir>
    local block
    block="$(doc_block_after 'Then delete the branches')" || return 1
    block=${block//<common-dir>/$2}
    block=${block//<delete-flag>/$1}
    printf '%s' "${block//<branch-sha>/$GUARD_MAIN_SHA}"
}

# guard_verdict <guard> <cwd> <command> -> GUARD_DECISION (allow|deny|ask) and
# GUARD_TAG (the rule that decided, from the guard's own decision log; "" when
# it logs none). Ambient guard overrides are removed so "default" means default.
GUARD_DECISION=""
GUARD_TAG=""
guard_verdict() {  # <guard> <cwd> <command>
    local log="$SCRATCH/guard-decision.log" out
    rm -f "$log"
    out=$(jq -n --arg cmd "$3" --arg cwd "$2" \
            '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' \
        | env -u REPO_RM_SCOPE -u LOOM_RM_SCOPE -u REPO_GUARD_ENGINE -u LOOM_WORKTREE_ROOT \
              -u REPO_GUARD_WORKTREE_ISOLATION -u LOOM_GUARD_WORKTREE_ISOLATION \
              -u REPO_GUARD_READONLY_FASTPATH -u LOOM_GUARD_READONLY_FASTPATH \
              -u REPO_FORCE_SCOPE -u LOOM_FORCE_SCOPE \
              REPO_GUARD_DECISION_LOG=1 LOOM_GUARD_DECISION_LOG=1 \
              REPO_GUARD_DECISION_LOG_FILE="$log" LOOM_GUARD_DECISION_LOG_FILE="$log" \
              bash "$1" 2>/dev/null) || true
    GUARD_TAG=""
    if [[ -z "$out" ]]; then
        GUARD_DECISION=allow
        return 0
    fi
    GUARD_DECISION=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "allow"') || GUARD_DECISION=allow
    [[ -f "$log" ]] && GUARD_TAG=$(jq -r 'select(.decision == "deny" or .decision == "ask") | .pattern' "$log" 2>/dev/null | tail -1)
    return 0
}

# prune_leftovers -> the lock files and fifos a finished prune must not leave.
prune_leftovers() {
    (cd "$GUARD_COMMON" && ls -A index.lock config.lock repo-worktree-write.lock repo-branch-prune.* 2>/dev/null;
     for gitdir in "$GUARD_COMMON"/worktrees/*; do [[ -d "$gitdir" ]] && ls -A "$gitdir/index.lock" 2>/dev/null; done) | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'
}

if ! command -v jq >/dev/null 2>&1; then
    skip "the guard cases need jq to build the hook payload" "jq not found"
else
    for GUARD in "$REPO_ROOT/hooks/repo/guard-destructive.sh" "$REPO_ROOT/.loom/hooks/guard-destructive-generic.sh"; do
        GUARD_NAME="${GUARD#"$REPO_ROOT"/}"
        if [[ ! -f "$GUARD" ]]; then
            skip "$GUARD_NAME is present to drive" "not in this tree"
            continue
        fi
        guard_verdict "$GUARD" "$GUARD_REPO" "branch=feature/guard-d"$'\n'"$(filled_block -d "$GUARD_COMMON")"
        assert_eq "$GUARD_NAME: the filled block is allowed from the main checkout" "allow" "$GUARD_DECISION"
        guard_verdict "$GUARD" "$SCRATCH/guard-wt" "branch=feature/guard-d"$'\n'"$(filled_block -d "$GUARD_COMMON")"
        assert_eq "$GUARD_NAME: …and from a linked worktree, where the common dir lies outside the worktree" "allow" "$GUARD_DECISION"
        guard_verdict "$GUARD" "$GUARD_REPO" "branch=feature/guard-force"$'\n'"$(filled_block -D "$GUARD_COMMON")"
        assert_eq "$GUARD_NAME: …with either delete flag" "allow" "$GUARD_DECISION"

        # The guard's own rule is what the block now satisfies, not what it
        # bypassed: the same block with the release folded back into a variable
        # is denied, and so is a literal outside the repository.
        variable_block="$(filled_block -d "$GUARD_COMMON" | sed "s#rm -f -- '$GUARD_COMMON'/\"\$1\"#rm -f -- \"\$common/\$1\"#")"
        assert_not_contains "$GUARD_NAME: fixture: the release was rewritten to a variable target" "$variable_block" "rm -f -- '$GUARD_COMMON'"
        guard_verdict "$GUARD" "$GUARD_REPO" "branch=feature/guard-d"$'\n'"$variable_block"
        assert_eq "$GUARD_NAME: a release through a variable is still denied — the fail-closed rule is untouched" "deny" "$GUARD_DECISION"
        assert_eq "$GUARD_NAME: …by the unresolved-variable rule" "rm-scope-unresolved-var" "$GUARD_TAG"
        guard_verdict "$GUARD" "$GUARD_REPO" "branch=feature/guard-d"$'\n'"$(filled_block -d /etc)"
        assert_eq "$GUARD_NAME: a <common-dir> outside the repository is still denied" "deny" "$GUARD_DECISION"
        assert_eq "$GUARD_NAME: …by the out-of-repo rule" "rm-scope-outside-repo" "$GUARD_TAG"

        # The block the guard admitted is the block that runs: the guard's
        # verdict gates each run, so a denial here is a prune that never was.
        guard_verdict "$GUARD" "$GUARD_REPO" "branch=feature/guard-d"$'\n'"$(filled_block -d "$GUARD_COMMON")"
        if [[ "$GUARD_DECISION" = allow ]] &&
           result=$(doc_prune "$GUARD_REPO" feature/guard-d "$GUARD_MAIN_IDS" -d 2>&1); then
            assert_contains "$GUARD_NAME: with the guard satisfied, a branch with no unique commits is pruned (-d)" "$result" 'DELETED feature/guard-d '
        else
            no "$GUARD_NAME: with the guard satisfied, a branch with no unique commits is pruned (-d)" "${result:-denied: $GUARD_DECISION}"
        fi
        guard_verdict "$GUARD" "$GUARD_REPO" "branch=feature/guard-force"$'\n'"$(filled_block -D "$GUARD_COMMON")"
        if [[ "$GUARD_DECISION" = allow ]] &&
           result=$(doc_prune "$GUARD_REPO" feature/guard-force "$GUARD_MAIN_IDS" -D 2>&1); then
            assert_contains "$GUARD_NAME: …and one pruned by -D" "$result" 'DELETED feature/guard-force '
        else
            no "$GUARD_NAME: …and one pruned by -D" "${result:-denied: $GUARD_DECISION}"
        fi
        assert_eq "$GUARD_NAME: a finished prune leaves no lock, fifo or probe behind — in the common dir or any worktree's" "" "$(prune_leftovers)"
        git -C "$GUARD_REPO" branch feature/guard-d "$GUARD_MAIN_SHA"
        git -C "$GUARD_REPO" branch feature/guard-force "$GUARD_MAIN_SHA"

        # The guard note's second claim: a repository holding a Loom-managed
        # worktree is denied by write confinement, whatever <common-dir> says,
        # until guards.worktreeIsolation is off for the session.
        mkdir -p "$GUARD_REPO/.loom/worktrees/issue-1"
        : > "$GUARD_REPO/.loom/worktrees/issue-1/.loom-managed"
        guard_verdict "$GUARD" "$GUARD_REPO" "branch=feature/guard-d"$'\n'"$(filled_block -d "$GUARD_COMMON")"
        assert_eq "$GUARD_NAME: a managed worktree present, the block's lock writes are denied" "deny" "$GUARD_DECISION"
        assert_eq "$GUARD_NAME: …by write confinement" "worktree-write-confinement-unresolved-var" "$GUARD_TAG"
        mkdir -p "$GUARD_REPO/.claude/skills/repo" "$GUARD_REPO/.loom"
        printf '{"guards":{"worktreeIsolation":false}}\n' > "$GUARD_REPO/.claude/skills/repo/config.json"
        printf '{"guards":{"worktreeIsolation":false}}\n' > "$GUARD_REPO/.loom/config.json"
        guard_verdict "$GUARD" "$GUARD_REPO" "branch=feature/guard-d"$'\n'"$(filled_block -d "$GUARD_COMMON")"
        assert_eq "$GUARD_NAME: with guards.worktreeIsolation off, the block is allowed again" "allow" "$GUARD_DECISION"
        rm -f "$GUARD_REPO/.claude/skills/repo/config.json" "$GUARD_REPO/.loom/config.json"
        rm -f "$GUARD_REPO/.loom/worktrees/issue-1/.loom-managed"
    done
fi

# The literal is proved against git's own answer before the first lock is
# taken. A wrong <common-dir> must keep the branch and strand nothing but the
# probe file it names — a stray index.lock or config.lock would outlive the run
# and refuse every later Git write in that worktree.
git -C "$GUARD_REPO" branch feature/guard-wrong "$GUARD_MAIN_SHA"
mkdir -p "$SCRATCH/guard-wrong-dir"
wrong_result=$(doc_prune "$GUARD_REPO" feature/guard-wrong "$GUARD_MAIN_IDS" -D "$SCRATCH/guard-wrong-dir" 2>&1)
assert_contains 'a <common-dir> that is not the common git dir keeps the branch' "$wrong_result" \
    'KEEP feature/guard-wrong: unverifiable: the literal in release_lock does not name the common git dir'
assert_contains '…and names the probe file it left, to remove by its literal path' "$wrong_result" \
    "The probe file $GUARD_COMMON/repo-branch-prune.probe."
assert_eq 'the branch survives it' "$GUARD_MAIN_SHA" "$(git -C "$GUARD_REPO" show-ref --verify --hash refs/heads/feature/guard-wrong)"
assert_eq '…and nothing is stranded but that one probe file' "repo-branch-prune.probe." \
    "$(prune_leftovers | sed 's/repo-branch-prune\.probe\.[0-9]*/repo-branch-prune.probe./')"
assert_eq 'a refused <common-dir> takes no worktree writer lock' no \
    "$([ -e "$GUARD_COMMON/repo-worktree-write.lock" ] && echo yes || echo no)"
rm -f "$GUARD_COMMON"/repo-branch-prune.probe.*
if result=$(doc_prune "$GUARD_REPO" feature/guard-wrong "$GUARD_MAIN_IDS" -D 2>&1); then
    assert_contains 'the same branch is pruned once <common-dir> names the common git dir' "$result" 'DELETED feature/guard-wrong '
else
    no 'the same branch is pruned once <common-dir> names the common git dir' "$result"
fi
assert_eq '…leaving nothing behind' "" "$(prune_leftovers)"

# ---------------------------------------------------------------------------
echo ""
echo "-- doc drift: branches.md still specifies what this suite implements --"
# ---------------------------------------------------------------------------
# Every `git log` invocation in the file must use EXACTLY ONE `--not`. A second
# one silently re-includes the default branch (repo#39).
BAD_LINES=""
while IFS= read -r line; do
    n=$(printf '%s\n' "$line" | grep -o -- '--not' | grep -c . || true)
    [[ "$n" -gt 1 ]] && BAD_LINES+="$line"$'\n'
done < <(grep -E '^git log ' "$BRANCHES_MD" || true)
if [[ -z "$BAD_LINES" ]]; then
    ok "no 'git log' command in branches.md uses a second --not"
else
    no "no 'git log' command in branches.md uses a second --not" "offending: ${BAD_LINES//$'\n'/ | }"
fi

MD="$(cat "$BRANCHES_MD")"
assert_contains "branches.md documents the corrected 5a idiom" \
    "$MD" 'git log --oneline "<branch-sha>" --not "<default-sha>" --remotes'
assert_contains "branches.md documents a content-containment check" \
    "$MD" 'git merge-tree --write-tree "<default-sha>" "<branch-sha>"'
# repo#103: the merged-PR arm is REST-backed. It is pinned by the jq that makes
# it correct, not by a command name — REST's pulls endpoint has no
# `state=merged`, so dropping the client-side filter would silently count
# closed-but-unmerged PRs as landed and clear a branch that never merged.
assert_contains "branches.md documents the merged-PR fallback over REST" \
    "$MD" '-f state=all -f "head=${owner:?}:${branch:?}"'
assert_contains "branches.md filters merged-ness client-side" \
    "$MD" 'select(.merged_at != null)'
assert_contains "branches.md explains why state=merged is unavailable" \
    "$MD" 'endpoint has no `state=merged` value'
assert_contains "branches.md warns against --merged alone" \
    "$MD" 'Do NOT "simplify" 5b to `git branch --merged <default>`'
assert_contains "branches.md explains why --not must not be doubled" \
    "$MD" '`--not` is a **toggle**'
assert_contains "branches.md fixes the failure direction to KEEP" \
    "$MD" 'UNKNOWN / KEEP'
assert_contains "branches.md treats a non-zero git status as unverifiable, not clean" \
    "$(printf '%s' "$MD" | tr '\n' ' ' | tr -s ' ')" 'A `git status` that **exits non-zero**'
assert_contains "branches.md keeps a worktree whose git status failed" \
    "$MD" 'KEEP <path>: unverifiable: git status failed'
assert_contains "branches.md states errors are never SAFE" \
    "$MD" '**Never SAFE.**'

# repo#97: patch-id arm, the REST form for new forge calls, and the -d/-D warning.
assert_contains "branches.md documents the patch-id (git cherry) arm" \
    "$MD" 'git cherry "<default-sha>" "<branch-sha>"'
assert_contains "branches.md documents the patch-id limit for multi-commit squashes" \
    "$MD" 'matches none of them individually'
assert_contains "branches.md gives the REST form for new forge calls" \
    "$MD" 'gh api "repos/{owner}/{repo}/pulls" -X GET -f state=all -f "head=${owner:?}:${branch:?}"'
assert_contains "branches.md warns that -d is not the classifier" \
    "$MD" '`git branch -d` is not the classifier'
assert_contains "branches.md warns that -D is not the fix for a -d refusal" \
    "$MD" '`-D` is not the fix'
assert_contains "branches.md restricts -D to branches step 5 tagged landed" \
    "$MD" 'Escalate to `-D` only for a branch step 5 tagged `landed (...)`'
assert_contains "branches.md refuses the git branch --merged offline fallback" \
    "$MD" 'Do **not** fall back to'

# repo#411: arm 4b, the commit-containment lookup for a review branch tracking
# a differently-named PR head. Pinned by the REST call and its distinguishing
# `.head.ref` field, not just the tag string, so the arm can't silently regress
# to keying on the branch's own name again (which is exactly arm 4, not 4b).
assert_contains "branches.md documents arm 4b (commit-containment via forge)" \
    "$MD" 'gh api "repos/{owner}/{repo}/commits/${tip}/pulls"'
assert_contains "branches.md's arm 4b reads the PR's actual head ref" \
    "$MD" '.head.ref'
assert_contains "branches.md's arm 4b only runs after arm 4 finds nothing" \
    "$MD" 'Only run when arm 4 finds nothing'
assert_contains "branches.md's arm 4b names the pr-<N>-review motivating case" \
    "$MD" 'pr-<N>-review'
assert_contains "branches.md's arm 4b keeps the same never-SAFE failure direction" \
    "$MD" 'Same failure direction as every other arm: a non-zero exit or unparseable'
assert_contains "branches.md's arm 4b failure classifies 5c, not SAFE" \
    "$MD" 'output is 5c (`unverifiable: ...`), never SAFE.'

# repo#1442: the same-name arm is tied to the commit a prune would delete. The
# jq itself is pinned by RUNNING it (the same-name filter block above); these
# pin what surrounds it, including where the tip comes from and why the head
# condition is there.
FLAT_MD="$(flatten "$BRANCHES_MD")"
assert_contains "branches.md's inventory resolves the tip from the branch ref a prune deletes" \
    "$MD" 'tip=$(git rev-parse --verify "refs/heads/$branch")'
assert_not_contains "branches.md no longer resolves the tip from a bare, ambiguous name" \
    "$MD" 'tip=$(git rev-parse <branch>)'
assert_contains "branches.md's inventory counts a merged PR only at the current tip" \
    "$FLAT_MD" 'merged **at the commit the branch points to now**'
assert_contains "branches.md says a merged PR proves only its recorded head" \
    "$MD" '**A merged PR proves only the head it recorded.**'
assert_contains "branches.md keeps both conditions on one PR" \
    "$FLAT_MD" 'Both conditions sit on the same PR, in one `select`'
assert_contains "branches.md sends a head mismatch on to arm 4b" \
    "$FLAT_MD" 'none recorded at the branch'"'"'s tip'
assert_contains "branches.md says a commit added after the merge clears only if the forge holds it" \
    "$FLAT_MD" '*after* the merge clears only if the forge finds that commit in a merged PR'

# repo#1467: one non-zero exit of the commit lookup is an answer — the
# missing-commit 422 for the very tip that was asked about — and the branch is
# reported `unique work`. The block itself is RUN over that answer above; these
# pin the diagnostic it matches on, the match on both of its halves, and where
# the branch ends.
assert_contains "branches.md documents the missing-commit diagnostic with its status" \
    "$MD" '`gh: No commit found for SHA: <tip> (HTTP 422)`'
assert_contains "branches.md matches the diagnostic by status and by the queried tip" \
    "$MD" 'grep -qF "No commit found for SHA: ${tip} (HTTP 422)"'
assert_contains "branches.md counts the missing-commit answer as zero" \
    "$FLAT_MD" 'is a count of 0'
assert_contains "branches.md ends a never-received tip at unique work" \
    "$FLAT_MD" 'ends at the `unique work: N commits found nowhere else`'
assert_not_contains "branches.md no longer calls the missing-commit answer the failure direction" \
    "$MD" 'which is the failure'

# repo#1470: every local check names the candidate and the default by the
# commit IDs resolved from refs/heads/ at the start of step 5, never by short
# name — Git resolves a short name against refs/tags/<name> first, so a tag
# sharing the branch's name made 5a and arms 1-3 read the tag's commit. The
# resolution and the commands are RUN against a fixture that carries the tags
# (the same-named tag block above); these pin the text around them.
assert_contains "branches.md resolves the candidate from its full ref before 5a" \
    "$MD" 'branch_sha=$(git show-ref --verify --hash "refs/heads/$branch")'
assert_contains "branches.md resolves the local default from its full ref before 5a" \
    "$MD" 'default_sha=$(git show-ref --verify --hash "refs/heads/$default")'
assert_contains "branches.md compares merge-tree's result with the resolved default's tree" \
    "$MD" 'git rev-parse "<default-sha>^{tree}"'
assert_contains "branches.md runs the exact-tree diff on the resolved IDs" \
    "$MD" 'git diff --quiet "<default-sha>" "<branch-sha>"'
assert_not_contains "branches.md no longer feeds 5a a short branch name" \
    "$MD" 'git log --oneline <branch>'
assert_not_contains "branches.md's containment check no longer takes short names" \
    "$MD" 'git merge-tree --write-tree <default> <branch>'
assert_not_contains "branches.md's patch-id arm no longer takes short names" \
    "$MD" 'git cherry <default> <branch>'
assert_contains "branches.md says Git resolves a short name to a tag before a branch" \
    "$FLAT_MD" 'against `refs/tags/<name>` **before** `refs/heads/<name>`'
assert_contains "branches.md sends an unresolved ref to 5c with its own reason" \
    "$MD" '`unverifiable: cannot resolve refs/heads/<name>`'
assert_contains "branches.md says a tag is no stand-in for a missing branch" \
    "$MD" 'An identically named tag is not a stand-in'
assert_contains "branches.md lists branch names from the full ref, not the shortened form" \
    "$MD" "git for-each-ref --shell --format='branch=%(refname:lstrip=2)' refs/heads/"
assert_contains "branches.md says why the shortened name is not used" \
    "$MD" '`heads/<name>`'

# The regression cases execute the deletion block. Pin the guide's reporting
# contract and the remaining concurrency limit, which callers read as prose.
assert_not_contains "branches.md no longer deletes by name" "$MD" 'git branch <delete-flag>'
assert_contains "branches.md tells the operator what PARTIAL means" \
    "$FLAT_MD" 'A `PARTIAL` result means the reviewed ref was deleted and config cleanup could not finish safely.'
assert_contains "branches.md documents the writer exclusion boundary" \
    "$FLAT_MD" 'before starting Git'

# repo#1622: the guard denied every lock release through a variable, so the
# block spells <common-dir> out as a literal and proves it against git's own
# answer before the first lock. The shape is driven against the real guard
# above; these pin it, and the note that keeps a later edit from folding the
# literal back into a variable.
DELETION_BLOCK="$(doc_block_after 'Then delete the branches')"
assert_contains "the deletion block releases each lock under <common-dir> as a literal" \
    "$DELETION_BLOCK" "rm -f -- '<common-dir>'/\"\$1\""
assert_eq "no rm in the deletion block takes a variable-rooted target" "" \
    "$(grep -nE 'rm -f -- "\$' <<< "$DELETION_BLOCK" || true)"
assert_contains "the block proves the literal against git's answer before taking a lock" \
    "$DELETION_BLOCK" "release_lock \"\$probe\""
assert_contains "…and keeps the branch when it does not name the common git dir" \
    "$DELETION_BLOCK" "does not name the common git dir"
GUARD_NOTE_RAW="$(awk '/^> \*\*Guard note\.\*\*/ { f = 1 } f { if ($0 !~ /^>/) exit; print }' "$BRANCHES_MD")"
GUARD_NOTE="$(printf '%s\n' "$GUARD_NOTE_RAW" | tr '\n' ' ' | tr -s ' ')"
assert_contains "the guard note names the unresolved rm rule that stopped prune" \
    "$GUARD_NOTE" '`rm-scope-unresolved-var`'
assert_contains "…and that it failed the whole call closed — nothing was deleted" \
    "$GUARD_NOTE" 'fails the whole Bash call closed'
assert_contains "…the out-of-repo rule a literal outside the repository still meets" \
    "$GUARD_NOTE" '`rm-scope-outside-repo`'
assert_contains "…and forbids folding the literal back into a variable" \
    "$GUARD_NOTE" 'Do not fold the literal back into a variable'
assert_contains "the guard note names write confinement as what denies a managed-worktree repository" \
    "$GUARD_NOTE" '`worktree-write-confinement-unresolved-var`'
assert_contains "…with its remedy: the session's worktree isolation off" \
    "$GUARD_NOTE" '`guards.worktreeIsolation` off'

# repo#103: every forge read in this file goes through REST. `gh pr list` and
# `gh issue view --json` are GraphQL-backed, and a rate-limited lookup here costs
# a branch its verdict (5c: KEEP) — so a reintroduced GraphQL form is a
# regression, not a style preference. Pin their absence rather than trusting
# prose. (Prose that must *name* the GraphQL path says "gh pr"/"gh issue" with
# --json, deliberately avoiding these literals.)
assert_not_contains "branches.md has no GraphQL-backed gh pr list call" \
    "$MD" 'gh pr list'
assert_not_contains "branches.md has no GraphQL-backed gh issue view call" \
    "$MD" 'gh issue view'
assert_contains "branches.md reaches issues over REST" \
    "$MD" 'gh api repos/{owner}/{repo}/issues/<number> --jq .state'
assert_contains "branches.md flags REST's lowercase issue state" \
    "$MD" 'lowercase'
assert_contains "branches.md reaches open PRs over REST" \
    "$MD" 'gh api "repos/{owner}/{repo}/pulls" -X GET -f state=open -f "head=${owner:?}:${branch:?}"'

# The tag vocabulary this suite emits must be published in branches.md, or the
# report and the check have drifted apart.
for tag in 'no unique commits' \
           'landed (squash), content-verified (merge-tree)' \
           'landed, identical tree' \
           'landed (squash), patch-id equivalent (git cherry)' \
           'landed (squash), merged PR #N (<date>)' \
           'landed (squash), merged PR #N via <head-ref> (<date>)' \
           'unique work: N commits found nowhere else' \
           'unverifiable: <reason>'; do
    assert_contains "branches.md publishes the tag: $tag" "$MD" "$tag"
done

# reset.md delegates to branches.md rather than duplicating the idiom; if it
# ever grows its own copy, this suite must be extended to cover it too.
if [[ -f "$RESET_MD" ]]; then
    RESET="$(cat "$RESET_MD")"
    assert_contains "reset.md still delegates to the permanent-loss check" \
        "$RESET" "permanent-loss check"
    if grep -qE '^git log .*--not' "$RESET_MD"; then
        no "reset.md does not duplicate the loss-check idiom" "reset.md grew its own copy"
    else
        ok "reset.md does not duplicate the loss-check idiom"
    fi
    # repo#1470: the local checks live in branches.md alone, so reset's prune
    # inherits their resolved-ID form with no second copy to fall behind.
    for cmd in 'merge-tree --write-tree' 'git cherry <' 'show-ref --verify'; do
        assert_not_contains "reset.md owns no copy of the local checks ($cmd)" "$RESET" "$cmd"
    done
    # repo#97: reset.md's final report must carry the tag through, so its branch
    # summary is not a bare "N deleted" that hides which rule applied.
    assert_contains "reset.md carries the per-branch tag into its report" \
        "$RESET" "landed (squash)"
    assert_contains "reset.md's report distinguishes kept unique work" \
        "$RESET" "unique work:"
    assert_contains "reset.md warns against reaching for -D" \
        "$RESET" 'Never reach for `-D`'
fi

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
