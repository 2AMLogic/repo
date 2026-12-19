#!/usr/bin/env bash
# check-installed-surface-version-bump.sh - Fail a PR that changes this repo's
# consumer-visible installed surface without either bumping VERSION or
# declaring an explicit no-surface-change marker (#387).
#
# Why this exists: install.sh copies commands/, skills/, hooks/, lib/,
# install.sh, uninstall.sh, and scripts/repo/ (into
# .claude/skills/repo/scripts/) into every consumer repo, and every "am I
# current?" check downstream (install-metadata.json, /repo:update-tools,
# 2AMLogic/2am's compute-drift tool-version axis) compares against VERSION.
# If a PR changes the installed surface without bumping VERSION, that signal
# silently lies — every consumer reports "current" for changes it does not
# have. This mirrors loom's own already-proven `defaults/` VERSION-bump CI
# gate (loom#5874, vendored here as
# .loom/scripts/check-defaults-version-bump.sh) but scoped to the surface
# THIS repo actually ships: this repo has no defaults/ tree, so that script's
# hardcoded `defaults/` watch path never fires here.
#
# This is a thin wrapper, not a fork of the logic: once
# .loom/scripts/check-defaults-version-bump.sh accepts configurable watched
# paths (rjwalters/loom#6480), retire this file and call that script directly
# with `--watch commands/ --watch skills/ ...` (or equivalent).
#
# This is deliberately NOT trying to force semantic-version inflation on
# every doc typo or test-only edit under the watched paths -- an explicit
# marker lets an author declare "this change does not alter installed
# behavior" without a version bump.
#
# Usage:
#   check-installed-surface-version-bump.sh --base <ref> [--head <ref>]
#     --base <ref>   Git ref/sha to diff FROM (the PR's base commit, e.g. a
#                     fetched base sha, or origin/main for a local check).
#                     Required.
#     --head <ref>   Git ref/sha to diff TO. Defaults to HEAD.
#   check-installed-surface-version-bump.sh --help
#
# No-surface-change marker: a change to the watched surface that did not bump
# VERSION is exempt only where the literal string
#     <!-- loom:no-surface-change -->
# appears, and its reach depends on where that is (#1091):
#   - In the PR body: a declaration for the whole PR. Pass the body via the
#     PR_BODY environment variable (GitHub Actions:
#     `env: PR_BODY: ${{ github.event.pull_request.body }}`). A merge_group
#     event carries no PR body, so this form is pull_request-only (#843).
#   - In a commit message: exempts only the watched paths changed by the
#     commit that carries it. Every commit between --base and --head that
#     changes a watched path still changed in the final diff needs its own
#     marker -- one marked commit does not exempt a neighbour's unmarked
#     installed change, and a later marked edit does not excuse an earlier
#     unmarked edit to the same file. A merge commit needs one only when its
#     resolution itself introduces a watched change; a clean merge carries
#     already-marked changes without one.
#   - A watched change in the diff that no commit in that range made (the
#     base branch moved ahead of the head, or the checkout is shallow) has no
#     commit to cover it: coverage cannot be attributed, and the gate reports
#     the need for a bump.
#
# Exit codes:
#   0 - nothing under the watched surface changed in the diff, OR VERSION was
#       changed to a strictly greater value, OR the PR body carries the
#       marker, OR every watched change in the diff is covered by a marker on
#       a commit that made it.
#   1 - the watched surface changed without a value-increasing VERSION bump
#       (VERSION untouched, rewritten to an equal value, or moved DOWN) and at
#       least one watched change is not covered: an unmarked commit made it,
#       or no commit in the range could be identified as its author.
#   2 - bad usage (missing/invalid --base or --head).

set -euo pipefail

MARKER='<!-- loom:no-surface-change -->'

# Consumer-visible surface this repo installs into other repos (see README.md
# "Write footprint" / INSTALLER-CONTRACT.md). Keep in sync with what
# install.sh actually copies. scripts/repo/ is watched (not all of scripts/)
# because install.sh only copies the client helpers (including repo-org-policy.py) into
# .claude/skills/repo/scripts/ — scripts/version.sh and this script itself
# are dev-only tooling that never leaves this repo (#416).
# policies/ is fetched from the canonical source by the organization installer;
# changes there alter consumer behavior even though it isn't copied locally.
WATCHED_PATHS=(commands/ skills/ hooks/ lib/ install.sh uninstall.sh scripts/repo/ policies/)

BASE=""
HEAD="HEAD"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base)
      BASE="${2:-}"
      shift 2
      ;;
    --head)
      HEAD="${2:-}"
      shift 2
      ;;
    --help|-h)
      # Everything from the title line down to the code: the header above is
      # the only help text, so it cannot drift from a hard-coded line range.
      sed -n '2,/^set -euo pipefail$/{/^set -euo pipefail$/d;p;}' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "check-installed-surface-version-bump: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [[ -z "$BASE" ]]; then
  echo "check-installed-surface-version-bump: --base <ref> is required." >&2
  exit 2
fi

if ! git rev-parse --verify --quiet "${BASE}^{commit}" >/dev/null; then
  echo "check-installed-surface-version-bump: base ref '$BASE' not found (not fetched?)." >&2
  exit 2
fi

if ! git rev-parse --verify --quiet "${HEAD}^{commit}" >/dev/null; then
  echo "check-installed-surface-version-bump: head ref '$HEAD' not found." >&2
  exit 2
fi

# Deliberately a direct two-ref diff, not a merge-base-narrowed one -- this
# script may be invoked from a shallow CI checkout where the base and head
# shallow histories may not share enough depth to resolve a merge-base. A
# direct diff answers the question this check actually cares about ("does
# applying head's changes touch the installed surface without touching
# VERSION") without requiring ancestry.
# --no-renames: a rename is a delete plus an add, so the old name stays a path
# of its own and the commit that edited it is still held to it (#1091).
# Pathnames are read NUL-delimited (-z) so Git never quotes them: a name with
# non-ASCII bytes would otherwise arrive as a quoted display string that no
# later tree lookup can find.
CHANGED_FILES="$({ git diff --no-renames --name-only -z "$BASE" "$HEAD" -- "${WATCHED_PATHS[@]}" 2>/dev/null || true; } | tr '\0' '\n')"

if [[ -z "$CHANGED_FILES" ]]; then
  echo "check-installed-surface-version-bump: OK — no installed-surface changes in this diff."
  exit 0
fi

VERSION_CHANGED="$(git diff --name-only "$BASE" "$HEAD" -- VERSION 2>/dev/null || true)"

# A VERSION change only satisfies the gate if the value actually moved UP: a
# downgrade must not pass (#835). This is the normal end state of the
# stale-bump race — main auto-bumps on every merge, so a long-lived feature
# branch can trail below the base it is diffed against, and a name-only
# presence test on the VERSION path accepted that as a "bump".
DOWNGRADE=""
if [[ -n "$VERSION_CHANGED" ]]; then
  BASE_VERSION="$(git show "$BASE:VERSION" 2>/dev/null | tr -d '[:space:]' || true)"
  HEAD_VERSION="$(git show "$HEAD:VERSION" 2>/dev/null | tr -d '[:space:]' || true)"

  if [[ -z "$BASE_VERSION" ]]; then
    # VERSION is newly added at HEAD (absent at the base): no pre-existing
    # value to regress.
    echo "check-installed-surface-version-bump: OK — installed surface changed and VERSION was added."
    exit 0
  fi

  if [[ -z "$HEAD_VERSION" ]]; then
    DOWNGRADE="VERSION removed"
  elif [[ "$BASE_VERSION" != "$HEAD_VERSION" ]] && \
       [[ "$(printf '%s\n%s\n' "$BASE_VERSION" "$HEAD_VERSION" | sort -V | tail -n1)" == "$HEAD_VERSION" ]]; then
    echo "check-installed-surface-version-bump: OK — installed surface changed and VERSION was bumped ($BASE_VERSION -> $HEAD_VERSION)."
    exit 0
  elif [[ "$HEAD_VERSION" != "$BASE_VERSION" ]]; then
    DOWNGRADE="$BASE_VERSION -> $HEAD_VERSION"
  fi
  # Equal-value rewrite (VERSION touched but not increased): falls through to
  # the marker checks, then the plain no-bump failure below.
fi

# --- no-surface-change marker check -----------------------------------------

# list_has <newline-separated-list> <item>. No subprocess, and no associative
# array, so the gate still runs under bash 3.2.
list_has() {
  local nl=$'\n'
  [[ "$nl$1$nl" == *"$nl$2$nl"* ]]
}

# path_entry <rev> <path>: the Git tree entry (mode, type, object id) the path
# has at <rev>, empty when absent. Comparing entries rather than file bytes is
# what lets a mode-only change (an added executable bit) register as a change.
path_entry() {
  git ls-tree "$1" -- "$2" 2>/dev/null | cut -f1 || true
}

# merge_own_paths <merge-sha> <parent> <parent>
#
# Prints the watched paths a two-parent merge changed itself: its tree entry
# differs from the tree Git's own merge of the two parents produces
# (`git merge-tree --write-tree`). A clean merge -- including one that
# interleaves both sides' edits in one file, which is what a merge queue does
# to neighbouring PRs, or one that follows a rename through rename detection --
# reproduces itself and prints nothing. Anything else (new lines, a dropped
# region, a changed mode, a resolved conflict, an edit on a path the parents
# agreed on) is a change the merge commit authored, and it is held to the
# marker like any other commit. A Git too old to write the merge tree cannot
# say what a clean merge would be, so every watched path the merge differs
# from its first parent on is reported: a marker or a bump is asked for rather
# than the change waved through.
merge_own_paths() {
  local sha="$1" p1="$2" p2="$3" out mtree
  # Exit 1 means conflicts; the tree id on the first line is still the
  # conflicted merge, which the resolution then differs from. Capture the output
  # before taking its first line: inside a pipeline, pipefail would turn the
  # conflict status into a failure and discard a usable tree.
  out="$(git merge-tree --write-tree "$p1" "$p2" 2>/dev/null)" || true
  mtree="${out%%$'\n'*}"
  if [[ ! "$mtree" =~ ^[0-9a-f]{40,64}$ ]]; then
    { git diff-tree --no-renames -r --no-commit-id --name-only -z "$p1" "$sha" -- "${WATCHED_PATHS[@]}" 2>/dev/null || true; } | tr '\0' '\n'
    return 0
  fi
  { git diff-tree --no-renames -r --no-commit-id --name-only -z "$mtree" "$sha" -- "${WATCHED_PATHS[@]}" 2>/dev/null || true; } | tr '\0' '\n'
}

if [[ -n "${PR_BODY:-}" ]] && grep -qF "$MARKER" <<<"$PR_BODY"; then
  echo "check-installed-surface-version-bump: OK — no-surface-change marker found in the PR body."
  exit 0
fi

# A commit-message marker exempts only the watched paths changed by the
# commit that carries it (#1091): scanning the range for any marker at all
# let one marked test-only commit exempt an unmarked installed change in the
# same PR. Walk every commit in base..head instead and hold each one to the
# watched changes it made that survive in the final diff. A watched change
# that no commit there made has no marker to cover it, so it is reported
# rather than waved through.
#
# The lookup is `git log --grep`, not `git log | grep -q`: under pipefail that
# pipeline lost a present marker whenever grep -q closed the pipe first and
# git log took SIGPIPE (about one run in five on the host where it was
# measured), failing a covered PR at random.
MARKED_COMMITS="$(git log --format=%H -F --grep="$MARKER" "${BASE}..${HEAD}" 2>/dev/null || true)"

UNCOVERED=""        # one "<short sha>  <path>" line per unmarked watched change
ATTRIBUTED=$'\n'    # changed watched files that some commit in base..head made
COVERED_COMMITS=0

if ! RANGE="$(git rev-list --parents "${BASE}..${HEAD}" 2>/dev/null)"; then
  # Nothing can be attributed: every changed file is reported below.
  RANGE=""
fi

# Coverage is only established over a complete history. A parentless commit in
# the range is a shallow boundary (or an unrelated root): the commits before it
# are unknown, so a later marked commit must not be taken as vouching for the
# file when an unseen one edited it. No merge base between the two refs says
# the same. Either way nothing is attributed, and every change is reported.
MERGE_BASE="$(git merge-base "$BASE" "$HEAD" 2>/dev/null || true)"
if [[ -z "$MERGE_BASE" ]]; then
  RANGE=""
elif [[ -n "$RANGE" ]]; then
  while read -r sha parents; do
    if [[ -z "$parents" ]]; then
      RANGE=""
      break
    fi
  done <<<"$RANGE"
fi

# A path the base branch moved on since the head forked is not attributable:
# base..head shows that movement in reverse, which no commit of the head made,
# and a topic that edited the path and undid it leaves the movement as the
# whole difference. Merge the base into the head to settle it. Movement the
# topic already carries -- some commit of the head has the very entry the base
# has -- is not base-only: the head made that change too.
BASE_MOVED=$'\n'
if [[ -n "$MERGE_BASE" ]]; then
  TOPIC_COMMITS="$(git rev-list "${BASE}..${HEAD}" 2>/dev/null || true)"
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    base_entry="$(path_entry "$BASE" "$f")"
    if [[ "$base_entry" != "$(path_entry "$MERGE_BASE" "$f")" ]]; then
      incorporated=""
      if [[ -n "$base_entry" ]]; then
        while IFS= read -r c; do
          [[ -z "$c" ]] && continue
          if [[ "$(path_entry "$c" "$f")" == "$base_entry" ]]; then
            incorporated=1
            break
          fi
        done <<<"$TOPIC_COMMITS"
      fi
      [[ -z "$incorporated" ]] && BASE_MOVED+="$f"$'\n'
    fi
  done <<<"$CHANGED_FILES"
fi

# Commits are walked newest first so that a rename can be followed back to the
# names the file had earlier: RENAMES holds "<old name><TAB><later name>" lines,
# and an earlier commit's edit of <old name> is also an edit of the file under
# every later name (#1091). The final diff lists only the name the file ends
# with, so without this an unmarked commit that added the file under its old
# name would drop out of the attribution.
RENAMES=""
targets_of() {
  local o t
  printf '%s\n' "$1"
  while IFS=$'\t' read -r o t; do
    [[ -n "$o" && "$o" == "$1" ]] && printf '%s\n' "$t"
  done <<<"$RENAMES"
  return 0
}

while read -r sha parents; do
  [[ -z "$sha" ]] && continue

  renames_here=""
  if [[ "$parents" == *' '* ]]; then
    p1="${parents%% *}"
    p2="${parents#* }"
    if [[ "$p2" != *" "* ]]; then
      touched="$(merge_own_paths "$sha" "$p1" "$p2")"
    else
      # An octopus merge has no single mechanical merge to compare against:
      # hold it to every watched path it changed relative to all parents.
      touched="$({ git diff-tree --cc --no-renames -r --no-commit-id --name-only -z "$sha" -- "${WATCHED_PATHS[@]}" 2>/dev/null || true; } | tr '\0' '\n')"
    fi
  else
    # Ordinary commit: what it changed relative to its parent, with renames
    # detected so the file can be followed across them. A parentless commit (a
    # shallow boundary, or a root) can vouch for nothing -- diff-tree lists no
    # changes for it without --root -- so its files stay unattributed.
    touched=""
    while IFS= read -r -d '' status && IFS= read -r -d '' fa; do
      case "$status" in
        R*)
          IFS= read -r -d '' fb || true
          touched+="$fa"$'\n'"$fb"$'\n'
          renames_here+="$fa"$'\t'"$fb"$'\n'
          ;;
        *) touched+="$fa"$'\n' ;;
      esac
    done < <(git diff-tree -M -r --no-commit-id --name-status -z "$sha" -- "${WATCHED_PATHS[@]}" 2>/dev/null || true)
  fi

  # Only what is still changed between base and head counts: a watched edit
  # that a later commit reverted is not part of the diff this gate is about.
  touched_final=""
  while IFS= read -r t; do
    [[ -z "$t" ]] && continue
    while IFS= read -r f; do
      [[ -z "$f" ]] && continue
      if list_has "$CHANGED_FILES" "$f" && ! list_has "$BASE_MOVED" "$f" \
         && ! list_has "$touched_final" "$f"; then
        touched_final+="$f"$'\n'
        ATTRIBUTED+="$f"$'\n'
      fi
    done < <(targets_of "$t")
  done <<<"$touched"

  # Earlier commits see this commit's renames.
  while IFS=$'\t' read -r o n; do
    [[ -z "$o" ]] && continue
    while IFS= read -r t; do
      RENAMES+="$o"$'\t'"$t"$'\n'
    done < <(targets_of "$n")
  done <<<"$renames_here"

  [[ -z "$touched_final" ]] && continue

  if list_has "$MARKED_COMMITS" "$sha"; then
    COVERED_COMMITS=$((COVERED_COMMITS + 1))
  else
    short="$(git rev-parse --short "$sha")"
    lines=""
    while IFS= read -r f; do
      [[ -z "$f" ]] && continue
      lines+="$short  $f"$'\n'
    done <<<"$touched_final"
    UNCOVERED="$lines$UNCOVERED"   # newest walked first; keep oldest-first order
  fi
done <<<"$RANGE"

UNATTRIBUTED=""
while IFS= read -r f; do
  [[ -z "$f" ]] && continue
  if ! list_has "$ATTRIBUTED" "$f"; then
    UNATTRIBUTED+="$f"$'\n'
  fi
done <<<"$CHANGED_FILES"

if [[ -z "$UNCOVERED" && -z "$UNATTRIBUTED" ]]; then
  if [[ "$COVERED_COMMITS" -eq 1 ]]; then noun="commit"; else noun="commits"; fi
  echo "check-installed-surface-version-bump: OK — installed surface changed and every watched change is covered by the no-surface-change marker on the commit that made it ($COVERED_COMMITS $noun)."
  exit 0
fi

if [[ -n "$DOWNGRADE" ]]; then
  echo "check-installed-surface-version-bump: FAIL — installed surface changed and VERSION was a downgrade ($DOWNGRADE); a bump must increase it:" >&2
else
  echo "check-installed-surface-version-bump: FAIL — installed surface changed without a VERSION bump:" >&2
fi
echo "" >&2
if [[ -n "$UNCOVERED" ]]; then
  echo "Watched changes made by commits that carry no marker (a marker exempts" >&2
  echo "only the paths changed by the commit that carries it):" >&2
  printf '%s' "$UNCOVERED" | sed 's/^/  /' >&2
  echo "" >&2
fi
if [[ -n "$UNATTRIBUTED" ]]; then
  echo "Watched changes that no commit in" >&2
  echo "  ${BASE}..${HEAD}" >&2
  echo "made. Coverage could not be attributed to a marker: the base branch moved" >&2
  echo "ahead of this head (merge it into this head), or the checkout is shallow" >&2
  echo "(fetch full history):" >&2
  printf '%s' "$UNATTRIBUTED" | sed 's/^/  /' >&2
  echo "" >&2
fi
echo "commands/, skills/, hooks/, lib/, install.sh, uninstall.sh, and" >&2
echo "scripts/repo/ are copied into every consumer repo at install time --" >&2
echo "NOT refreshed by a git pull." >&2
echo "Canonical policies/ also changes organization deployments and is versioned." >&2
echo "VERSION is the only mechanical signal consumers have that those copies" >&2
echo "are stale (install-metadata.json, /repo:update-tools, and downstream" >&2
echo "compute-drift checks all key off it), so a change to this surface must" >&2
echo "bump it (at minimum the patch component):" >&2
echo "    ./scripts/version.sh bump patch" >&2
echo "" >&2
echo "If this change genuinely does not alter installed behavior (e.g. a" >&2
echo "comment, a test-only edit, a typo fix), declare that explicitly instead" >&2
echo "of bumping VERSION. A marker in a commit message covers only the watched" >&2
echo "paths that commit changes, so every commit with a watched change needs" >&2
echo "its own (a merge commit only when its resolution itself changes a" >&2
echo "watched path):" >&2
echo "    $MARKER" >&2
echo "On a pull request, the same marker in the PR body declares it for the" >&2
echo "whole PR." >&2
exit 1
