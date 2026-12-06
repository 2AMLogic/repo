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
CHANGED_FILES="$(git diff --name-only "$BASE" "$HEAD" -- "${WATCHED_PATHS[@]}" 2>/dev/null || true)"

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

# merge_own_paths <merge-sha> <parent> <parent>
#
# Prints the watched paths a two-parent merge changed itself: its version of
# the path differs from both parents AND from what mechanically re-merging the
# parents gives. A clean merge -- even one that interleaves both sides' edits
# in the same file, which is what a merge queue does to neighbouring PRs --
# reproduces itself and prints nothing; so does a resolution that takes one
# parent's whole file. Anything else (new lines, a dropped region, an edit on
# a path the parents agreed on) is a change the merge commit authored, and it
# is held to the marker like any other commit. Comparing the trees is what
# makes this exact: the combined diff (`--cc`) reports a hunk for a clean
# merge of two nearby edits too, so it cannot tell the two apart.
merge_own_paths() {
  local sha="$1" p1="$2" p2="$3"
  local candidates base f
  candidates="$(git diff-tree --cc -r --no-commit-id --name-only "$sha" -- "${WATCHED_PATHS[@]}" 2>/dev/null || true)"
  if [[ -z "$candidates" ]]; then
    return 0
  fi
  base="$(git merge-base "$p1" "$p2" 2>/dev/null)" || base=""
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    if [[ -z "$base" ]] || ! merge_reproduces "$sha" "$f" "$base" "$p1" "$p2"; then
      printf '%s\n' "$f"
    fi
  done <<<"$candidates"
}

# merge_reproduces <merge> <path> <merge-base> <parent> <parent>: succeeds when
# `git merge-file` over the three versions yields exactly the merge's own.
# A file missing at a revision is taken as empty; a merge git cannot do at all
# (binary data) fails, and the path is reported as the merge's own change.
#
# This merges text, not trees. A clean merge git only performs through rename
# detection -- the file renamed on one side and edited on the other -- is not
# reproduced, so the renamed path is reported as the merge's own change: it
# asks for a marker or a bump rather than waving the change through.
merge_reproduces() {
  local sha="$1" f="$2" base="$3" p1="$4" p2="$5" d same=1
  d="$(mktemp -d "${TMPDIR:-/tmp}/installed-surface-merge.XXXXXX")" || return 1
  git show "$p1:$f" >"$d/ours" 2>/dev/null || : >"$d/ours"
  git show "$base:$f" >"$d/base" 2>/dev/null || : >"$d/base"
  git show "$p2:$f" >"$d/theirs" 2>/dev/null || : >"$d/theirs"
  git show "$sha:$f" >"$d/actual" 2>/dev/null || : >"$d/actual"
  # The exit status only counts conflicts; what matters is the merged text.
  git merge-file -p -q "$d/ours" "$d/base" "$d/theirs" >"$d/merged" 2>/dev/null || true
  cmp -s "$d/merged" "$d/actual" && same=0
  rm -rf "$d"
  return "$same"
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

if ! RANGE="$(git rev-list --parents --reverse "${BASE}..${HEAD}" 2>/dev/null)"; then
  # Nothing can be attributed: every changed file is reported below.
  RANGE=""
fi

while read -r sha parents; do
  [[ -z "$sha" ]] && continue

  if [[ "$parents" == *' '* ]]; then
    p1="${parents%% *}"
    p2="${parents#* }"
    if [[ "$p2" != *" "* ]]; then
      touched="$(merge_own_paths "$sha" "$p1" "$p2")"
    else
      # An octopus merge has no single mechanical merge to compare against:
      # hold it to every watched path it changed relative to all parents.
      touched="$(git diff-tree --cc -r --no-commit-id --name-only "$sha" -- "${WATCHED_PATHS[@]}" 2>/dev/null || true)"
    fi
  else
    # Ordinary commit: what it changed relative to its parent. A parentless
    # commit (a shallow boundary, or a root) can vouch for nothing -- diff-tree
    # lists no changes for it without --root -- so its files stay unattributed.
    touched="$(git diff-tree --no-commit-id --name-only -r "$sha" -- "${WATCHED_PATHS[@]}" 2>/dev/null || true)"
  fi

  # Only what is still changed between base and head counts: a watched edit
  # that a later commit reverted is not part of the diff this gate is about.
  touched_final=""
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    if list_has "$CHANGED_FILES" "$f"; then
      touched_final+="$f"$'\n'
      ATTRIBUTED+="$f"$'\n'
    fi
  done <<<"$touched"
  [[ -z "$touched_final" ]] && continue

  if list_has "$MARKED_COMMITS" "$sha"; then
    COVERED_COMMITS=$((COVERED_COMMITS + 1))
  else
    short="$(git rev-parse --short "$sha")"
    while IFS= read -r f; do
      [[ -z "$f" ]] && continue
      UNCOVERED+="$short  $f"$'\n'
    done <<<"$touched_final"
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
