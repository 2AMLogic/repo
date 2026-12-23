#!/usr/bin/env bash
# cut-release.sh - Decide whether main holds an installed-surface change that
# no release has covered yet, and cut one release for it (#1427).
#
# Why this exists: releases are cut on main. A pull request never edits
# VERSION, package.json's version or CHANGELOG.md — CI refuses that
# (scripts/check-installed-surface-version-bump.sh --forbid-bump) — and leaves
# its changelog entry in changelog.d/<name>.md. Something on main then has to
# notice that a merge moved the installed surface and bump once for it. Until
# #1427 every surface PR carried its own bump: each merge took the next
# version number, so every other open surface PR then conflicted with main in
# VERSION, package.json and CHANGELOG.md and had to merge main, re-bump and be
# reviewed again.
#
# What it judges: every first-parent commit between the last release and HEAD.
# The last release is the newest first-parent commit that changed VERSION — a
# release this script cut, or a merge that carried its own bump — so a re-run,
# or a run that starts after a newer merge has landed, judges exactly what is
# still unreleased and nothing twice. Each first-parent commit is judged as
# the merge of one pull request: the gate
# (scripts/check-installed-surface-version-bump.sh, default mode) runs with
# the commit's first parent as --base and the commit as --head, which holds
# the pull request's own commits to their markers. When that is not enough,
# the body of the pull request that merged it is read from the forge and
# passed as PR_BODY: a push to main carries no PR body, but a marker that
# lives only there still declares the whole pull request. A commit no pull
# request merged (a direct push, or a merge queue's combined commit) has no
# body to read and is judged on its commit markers alone.
#
# What it cuts: one release for everything due. `scripts/version.sh bump auto`
# takes the highest level a pending changelog file asks for (patch otherwise),
# folds every pending changelog.d/*.md under the new heading and commits. The
# result is verified — version.sh check, the changelog heading check, a clean
# tree, a new commit. It stays on HEAD of the current checkout; the caller
# pushes and tags it (.github/workflows/tag-version.yml).
#
# Usage:
#   scripts/cut-release.sh [--dry-run]
#     --dry-run   Report the decision and stop. Nothing is written.
#
# Needs a full, clean checkout: the first-parent walk and the gate's marker
# attribution read the history, and the release commit must hold nothing but
# the release. With `gh` on PATH and GITHUB_REPOSITORY set, pull request
# bodies are read from the forge; without them the commit markers decide alone
# and the output says so. A forge lookup that fails stops the run: a release
# is never cut on a guess about a body.
#
# Exit codes:
#   0 - decided. Either a release was cut — HEAD is now the release commit,
#       "chore: bump version to X.Y.Z" — or nothing was due. --dry-run exits 0
#       once it has decided.
#   1 - a release was due but could not be cut or verified. Nothing on HEAD is
#       fit to push.
#   2 - no decision was made (bad usage, a dirty or shallow checkout, a gate
#       error, a failed forge lookup). Nothing is written.

set -euo pipefail

# An exported CDPATH redirects each relative `cd` below to a same-named directory on that path and echoes it into the capture (repo#926).
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$ROOT/scripts/check-installed-surface-version-bump.sh"
VERSION_SH="$ROOT/scripts/version.sh"
HEADING_CHECK="$ROOT/scripts/check-changelog-version.sh"

DRY_RUN=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --help|-h)
      # Everything from the title line down to the code: the header above is
      # the only help text, so it cannot drift from a hard-coded line range.
      sed -n '2,/^set -euo pipefail$/{/^set -euo pipefail$/d;p;}' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "cut-release: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

# Every line this script prints itself goes to stderr: a caller capturing a
# value from stdout (the pull request body below) must not capture commentary.
say()  { echo "cut-release: $*" >&2; }
die()  { say "$*"; exit 2; }
refuse() { say "$*"; exit 1; }
git_at() { git -C "$ROOT" "$@"; }
short() { git_at rev-parse --short "$1"; }

for f in "$GATE" "$VERSION_SH" "$HEADING_CHECK" "$ROOT/VERSION"; do
  [[ -e "$f" ]] || die "missing $f"
done

[[ "$(git_at rev-parse --is-shallow-repository 2>/dev/null)" == false ]] \
  || die "this checkout is shallow; the first-parent walk and the gate's marker attribution need the full history"
[[ -z "$(git_at status --porcelain)" ]] \
  || die "the working tree is dirty; commit or stash first — the release commit must hold nothing but the release"

head="$(git_at rev-parse HEAD)"

# The last release: the newest commit on the first-parent line that changed
# VERSION. With --first-parent, history simplification compares each merge
# with its first parent only, so this is the merge that brought a bump to main
# (or a release commit pushed straight to it), never a bump commit on a pull
# request branch. Before the first one, everything since the root is judged.
since="$(git_at log --first-parent -n1 --format=%H -- VERSION)"
[[ -n "$since" ]] || since="$(git_at rev-list --max-parents=0 HEAD | tail -n 1)"

# pr_body_for <commit>: the body of the pull request that merged <commit>, or
# nothing when there is none. A push to main carries no pull request, so the
# forge is asked which pull request has <commit> as its merge commit; a
# commit pushed straight to main answers with an empty list. Without a forge
# to ask (no `gh`, or no GITHUB_REPOSITORY — a local run), the commit markers
# decide alone.
pr_body_for() {
  local c="$1"
  if [[ -z "${GITHUB_REPOSITORY:-}" ]] || ! command -v gh >/dev/null 2>&1; then
    say "no forge to ask about the pull request for $(short "$c"); its commit markers decide alone"
    return 0
  fi
  gh api "repos/$GITHUB_REPOSITORY/commits/$c/pulls" \
    --jq '[.[] | select(.merge_commit_sha == "'"$c"'") | .body // ""] | join("\n\n")'
}

# run_gate <commit> <pr-body>: the gate's verdict on one first-parent commit,
# judged as the merge of one pull request (its first parent against it).
# Sets GATE_RC and GATE_OUT.
run_gate() {
  GATE_RC=0
  GATE_OUT="$(PR_BODY="$2" "$GATE" --base "$1^" --head "$1" 2>&1)" || GATE_RC=$?
}

# judge <commit>: set VERDICT to due or covered for one first-parent commit.
# The forge is asked only when the commit's own markers do not already cover
# it, so a marked or surface-free merge costs no API call.
judge() {
  local c="$1" body=""
  VERDICT=""
  run_gate "$c" ""
  case "$GATE_RC" in
    0) VERDICT=covered; return 0 ;;
    1) ;;
    *) printf '%s\n' "$GATE_OUT" >&2; die "the gate could not judge $(short "$c") (exit $GATE_RC)" ;;
  esac
  body="$(pr_body_for "$c")" \
    || die "could not read the pull request for $(short "$c") — its body may hold the marker that decides this merge"
  if [[ -n "$body" ]]; then
    run_gate "$c" "$body"
    case "$GATE_RC" in
      0) VERDICT=covered; return 0 ;;
      1) ;;
      *) printf '%s\n' "$GATE_OUT" >&2; die "the gate could not judge $(short "$c") (exit $GATE_RC)" ;;
    esac
  fi
  VERDICT=due
}

range="$(git_at rev-list --first-parent --reverse "${since}..${head}")"
judged=0
due=""
while IFS= read -r c; do
  [[ -n "$c" ]] || continue
  judged=$((judged + 1))
  judge "$c"
  if [[ "$VERDICT" == due ]]; then
    say "release due — $(git_at log -1 --format='%h %s' "$c")"
    # The gate's verdict and the lines naming what is uncovered; its guidance
    # for a human reader starts after the second blank line.
    printf '%s\n' "$GATE_OUT" | awk 'BEGIN { b = 0 } /^$/ { b++; if (b == 2) exit } { print }' | sed 's/^/    /' >&2
    due+="$c"$'\n'
  fi
done <<<"$range"

if [[ -z "$due" ]]; then
  if [[ "$judged" -eq 0 ]]; then
    say "nothing to release — main has no commit since the last release ($(short "$since"))"
  else
    say "nothing to release — none of the $judged commit(s) since the last release ($(short "$since")) needs one"
  fi
  exit 0
fi

if [[ "$DRY_RUN" == true ]]; then
  say "dry run — a release is due and was not cut"
  exit 0
fi

# verify <command...>: a check the release commit must pass. Its own output is
# shown either way; a failure means the commit is not fit to push.
verify() {
  if "$@"; then return 0; fi
  refuse "the release commit does not pass $1 — it was not pushed and main is unchanged"
}

say "cutting the release with scripts/version.sh bump auto"
new="$("$VERSION_SH" bump auto)" || refuse "scripts/version.sh bump auto failed — there is no release commit to push"
verify "$VERSION_SH" check
verify "$HEADING_CHECK"
[[ -z "$(git_at status --porcelain)" ]] \
  || refuse "the release left changes in the working tree — it is not fit to push"
release="$(git_at rev-parse HEAD)"
[[ "$release" != "$head" ]] || refuse "scripts/version.sh bump made no commit — there is nothing to push"
say "release $new is commit $(short "$release") — push it, then tag it"
