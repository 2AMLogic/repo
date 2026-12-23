#!/usr/bin/env bash
# Single source of truth for this repo's version: the root VERSION file.
#
# Why this exists: /repo:release auto-detects a version tool and honors an
# executable scripts/version.sh FIRST, ahead of npm. Without it, the mere
# presence of package.json makes release detect "npm" and run `npm version`,
# which bumps package.json (and, on a version-less package, starts from 0.0.1)
# while leaving VERSION — the file the tag history actually tracks — stale.
# This script makes VERSION authoritative and keeps package.json's version
# field mirrored to it so the two can never drift.
#
# Usage:
#   scripts/version.sh                 # print current version
#   scripts/version.sh check           # verify VERSION and package.json agree (exit 1 if not)
#   scripts/version.sh bump <level> [--tag] [--no-commit]  # level = major|minor|patch|auto
#   scripts/version.sh set <version> [--tag] [--no-commit] # set VERSION (and package.json) to an exact value
#
# Releases are cut on main (#1427): a pull request never edits VERSION,
# package.json's version or CHANGELOG.md, and CI refuses a diff that changes a
# version value (scripts/check-installed-surface-version-bump.sh
# --forbid-bump). After a merge changes the installed surface,
# .github/workflows/tag-version.yml runs scripts/cut-release.sh, which calls
# `bump auto` here.
#
# CHANGELOG: `bump` and `set` also turn `## Unreleased` into `## <new> (date)`
# (leaving a fresh empty `## Unreleased` above it) when CHANGELOG.md exists and
# has no heading for <new> yet (#769).
#
# Pending changelog files (#1427): a pull request leaves its changelog entry
# in its own file instead of editing CHANGELOG.md — changelog.d/<name>.md holds
# the bullet(s) exactly as they should read in CHANGELOG.md. Whenever a heading
# is cut, every changelog.d/*.md file is folded in under it, in file-name
# order, and deleted, so the entries ship in the bump commit. A file named
# <name>.minor.md or <name>.major.md asks for that release level: `bump auto`
# cuts at the highest level any pending file asks for (patch when none does),
# and an explicit level is never raised. Pending files that could not be
# folded (no `## Unreleased` heading to cut) stay in changelog.d/ for the next
# cut and are named on stderr. Anything else under changelog.d/ — another file
# name, a hidden file, a directory, a symbolic link, an unreadable file — stops
# the bump before anything is written: nothing there may go unread.
#
# Committing: `bump` and `set` then stage VERSION, package.json, the folded
# changelog files' deletions and (when present) CHANGELOG.md, and commit only
# those paths. They leave the files staged for the caller to fold into a
# commit of their own in either of these cases (#536):
#
#   * `--no-commit` was passed — for a caller assembling one commit out of
#     several steps (a release script, a scripted edit sequence).
#   * A merge, rebase or cherry-pick is in progress. Committing there turns the
#     caller's own pending commit into a "chore: bump/set version to X" commit
#     carrying none of the caller's message or trailers — the incident this
#     detection exists to prevent: someone resolving a VERSION conflict mid-merge
#     runs `set`, and the merge commit they were about to write is gone.
#
# Whenever the commit is skipped a one-line notice goes to stderr, so the
# difference is visible rather than silent.
#
# `--tag` is REJECTED (exit 2) whenever the commit is skipped: the annotated tag
# would land on the *previous* commit, naming a version that commit does not
# contain. Re-run without `--tag` and tag your own commit once you have made it.
set -euo pipefail

# An exported CDPATH redirects each relative `cd` below to a same-named directory on that path and echoes it into the capture (repo#926).
unset CDPATH

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION_FILE="$ROOT/VERSION"
PKG_FILE="$ROOT/package.json"
CHANGELOG_DIR="$ROOT/changelog.d"

read_version() { tr -d '[:space:]' < "$VERSION_FILE"; printf '\n'; }

pkg_version() {
  [ -f "$PKG_FILE" ] || { echo ""; return; }
  node -p "require('$PKG_FILE').version || ''" 2>/dev/null \
    || grep -m1 '"version"' "$PKG_FILE" | sed -E 's/.*"version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/'
}

# Mirror package.json's version field to $1 (only if the file has one to set).
sync_pkg() {
  [ -f "$PKG_FILE" ] || return 0
  if node -e '' 2>/dev/null; then
    node -e '
      const fs = require("fs"), f = process.argv[1], v = process.argv[2];
      const j = JSON.parse(fs.readFileSync(f, "utf8"));
      j.version = v;
      fs.writeFileSync(f, JSON.stringify(j, null, 2) + "\n");
    ' "$PKG_FILE" "$1"
  else
    # Fallback: in-place edit of an existing version line.
    sed -i.bak -E 's/("version"[[:space:]]*:[[:space:]]*")[^"]+(")/\1'"$1"'\2/' "$PKG_FILE"
    rm -f "$PKG_FILE.bak"
  fi
}

# _git_state_blocks_commit: print a short reason when an in-progress merge,
# rebase or cherry-pick means this invocation must NOT create its own commit;
# print nothing (and return 1) otherwise.
#
# The three states mirror what `git status` itself reports ("You have unmerged
# paths" / "interactive rebase in progress" / "You are currently cherry-picking"):
#   * MERGE_HEAD          — `git merge` stopped, conflicted or --no-commit
#   * rebase-merge/apply  — `git rebase` (interactive/merge backend, or am backend)
#   * CHERRY_PICK_HEAD    — `git cherry-pick` stopped or --no-commit
#
# The rebase directories are resolved through `rev-parse --absolute-git-dir`
# rather than hardcoding "$ROOT/.git/…", because in a linked worktree `.git` is a
# file and that state lives under `<common-dir>/worktrees/<name>/`.
_git_state_blocks_commit() {
  local gitdir
  if git -C "$ROOT" rev-parse --quiet --verify MERGE_HEAD >/dev/null 2>&1; then
    echo "merge in progress"
    return 0
  fi
  gitdir="$(git -C "$ROOT" rev-parse --absolute-git-dir 2>/dev/null || true)"
  if [ -n "$gitdir" ] && { [ -d "$gitdir/rebase-merge" ] || [ -d "$gitdir/rebase-apply" ]; }; then
    echo "rebase in progress"
    return 0
  fi
  if git -C "$ROOT" rev-parse --quiet --verify CHERRY_PICK_HEAD >/dev/null 2>&1; then
    echo "cherry-pick in progress"
    return 0
  fi
  return 1
}

# resolve_commit_mode <no_commit> <want_tag>: decide whether this invocation may
# commit, publishing the answer in COMMIT_SKIP_REASON ("" = commit normally),
# and reject a --tag that would point at the wrong commit.
#
# Called BEFORE anything is written, so a rejected --tag leaves VERSION and
# package.json untouched — same contract as a malformed `set <version>`.
COMMIT_SKIP_REASON=""
resolve_commit_mode() {
  local no_commit="$1" want_tag="$2"
  if [ "$no_commit" = true ]; then
    COMMIT_SKIP_REASON="--no-commit requested"
  else
    # `|| true` because the helper returns 1 for the ordinary "nothing blocks a
    # commit" case, which `set -e` would otherwise treat as fatal.
    COMMIT_SKIP_REASON="$(_git_state_blocks_commit || true)"
  fi
  if [ -n "$COMMIT_SKIP_REASON" ] && [ "$want_tag" = true ]; then
    echo "version.sh: refusing --tag ($COMMIT_SKIP_REASON) — there is no new commit to tag, so the tag would land on the previous commit and name a version that commit does not contain. Re-run without --tag and tag your own commit once you have made it." >&2
    exit 2
  fi
}

# pending_changelog_files: print the pending changelog files, one path per
# line, in file-name order under the C locale — the order does not follow the
# caller's locale, so two machines fold the same release the same way. Prints
# nothing when changelog.d/ is absent or empty. Fails, naming the entry, when
# something under changelog.d/ is not a changelog file the fold can read and
# then remove: by then VERSION and package.json have been written, so an entry
# that fails there leaves a half-made release behind.
pending_changelog_files() (
  [ -e "$CHANGELOG_DIR" ] || [ -L "$CHANGELOG_DIR" ] || return 0
  if [ -L "$CHANGELOG_DIR" ] || ! [ -d "$CHANGELOG_DIR" ] \
     || ! [ -r "$CHANGELOG_DIR" ] || ! [ -w "$CHANGELOG_DIR" ] || ! [ -x "$CHANGELOG_DIR" ]; then
    echo "version.sh: changelog.d is not a directory this script can read and write" >&2
    return 1
  fi
  LC_ALL=C
  export LC_ALL
  # dotglob: a hidden entry is an entry like any other. nullglob rather than an
  # existence test, which a dangling symbolic link would fail unnoticed.
  shopt -s dotglob nullglob
  local f name why
  for f in "$CHANGELOG_DIR"/*; do
    name="${f##*/}"
    why=""
    case "$name" in
      .*) why="a hidden file" ;;
      *$'\n'*) why="its name holds a line break" ;;
      *.md)
        if [ -L "$f" ]; then why="a symbolic link"
        elif ! [ -f "$f" ]; then why="not a regular file"
        elif ! [ -r "$f" ]; then why="not readable"
        fi
        ;;
      *) why="its name does not end in .md" ;;
    esac
    if [ -n "$why" ]; then
      echo "version.sh: not a changelog file: changelog.d/$name ($why) — changelog.d/ holds a pull request's entries only (<name>.md, or <name>.minor.md / <name>.major.md to ask for a higher release level)" >&2
      return 1
    fi
    printf '%s\n' "$f"
  done
)

# resolve_pending: read changelog.d/ once, before anything is written, so a
# file the fold cannot read refuses the whole bump with the tree untouched.
PENDING=""
resolve_pending() {
  PENDING="$(pending_changelog_files)" || {
    echo "version.sh: nothing was written" >&2
    exit 2
  }
}

# pending_level: the release level the pending changelog files ask for. The
# highest request wins; a file with no level in its name asks for a patch.
pending_level() {
  local f name level=patch
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    name="${f##*/}"
    name="${name%.md}"
    case "$name" in
      *.major) level=major ;;
      *.minor) [ "$level" = major ] || level=minor ;;
    esac
  done <<<"$PENDING"
  printf '%s\n' "$level"
}

# report_unfolded <why>: say on stderr that the pending changelog files stay in
# changelog.d/ because no heading was cut. Says nothing when there are none.
report_unfolded() {
  local f
  [ -n "$PENDING" ] || return 0
  echo "version.sh: $1 — these pending changelog files were not folded and stay for the next cut:" >&2
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    echo "  changelog.d/${f##*/}" >&2
  done <<<"$PENDING"
}

# fold_pending: print the text the pending changelog files add under the new
# heading — each file's lines without the blank ones at either end — in
# file-name order. A file that is blank throughout adds nothing.
fold_pending() {
  local f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    awk '
      !started && /^[[:space:]]*$/ { next }
      { started = 1; buf[n++] = $0 }
      END {
        while (n > 0 && buf[n - 1] ~ /^[[:space:]]*$/) n--
        for (i = 0; i < n; i++) print buf[i]
      }
    ' "$f"
  done <<<"$PENDING"
}

# cut_changelog_heading <new>: when CHANGELOG.md has a `## Unreleased` heading
# and no heading for <new> yet, emit `## Unreleased` (now empty) followed by
# `## <new> (YYYY-MM-DD)`, so the entries that shipped under this bump land under
# their release and scripts/check-changelog-version.sh stays green (#769). The
# pending changelog files are folded in under that heading and deleted.
# No-op without CHANGELOG.md, without an Unreleased heading, or when <new>
# already has a heading (a re-run, or a heading cut by hand); pending files
# then stay in changelog.d/ and are named on stderr.
cut_changelog_heading() (
  local new="$1" f="$ROOT/CHANGELOG.md" re tmp fold mode
  [ -f "$f" ] || { report_unfolded "there is no CHANGELOG.md"; return 0; }
  re="$(printf '%s' "$new" | sed 's/\./\\./g')"
  if grep -Eq "^##[[:space:]]+v?\[?${re}\]?([[:space:]]|\$)" "$f"; then
    report_unfolded "CHANGELOG.md already has a heading for $new"
    return 0
  fi
  if ! grep -Eq '^##[[:space:]]+Unreleased[[:space:]]*$' "$f"; then
    report_unfolded "CHANGELOG.md has no '## Unreleased' heading to cut"
    return 0
  fi
  # Read the original mode with GNU or BSD stat before replacing the file.
  mode="$(stat -L -c '%a' "$f" 2>/dev/null || stat -L -f '%Lp' "$f")"
  tmp="$(mktemp "$ROOT/.CHANGELOG.md.XXXXXX")"
  fold="$(mktemp "$ROOT/.CHANGELOG.fold.XXXXXX")"
  trap 'rm -f "$tmp" "$fold"' EXIT
  # The folded text goes through a file rather than an awk -v assignment: -v
  # interprets backslash escapes, and changelog text may contain any character.
  fold_pending > "$fold"
  awk -v hdr="## $new ($(date +%F))" -v fold="$fold" '
    !done && /^##[[:space:]]+Unreleased[[:space:]]*$/ {
      print; print ""; print hdr; done = 1
      if ((getline line < fold) > 0) { print ""; print line }
      while ((getline line < fold) > 0) print line
      close(fold)
      next
    }
    { print }' "$f" > "$tmp"
  chmod "$mode" "$tmp"
  mv "$tmp" "$f"
  # The entries now live in CHANGELOG.md; their files leave the tree here and
  # are staged as deletions by apply_version.
  local entry
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    rm -f "$entry"
  done <<<"$PENDING"
)

# apply_version <new> <commit-message>: write + stage the version files, then
# commit them unless resolve_commit_mode said not to. Shared by bump and set,
# whose commit plumbing was otherwise identical.
apply_version() {
  local new="$1" msg="$2"
  local version_files=(VERSION package.json)
  printf '%s\n' "$new" > "$VERSION_FILE"
  sync_pkg "$new"
  cut_changelog_heading "$new"
  git -C "$ROOT" add -- "${version_files[@]}"
  if [ -f "$ROOT/CHANGELOG.md" ] && git -C "$ROOT" add -- CHANGELOG.md; then
    version_files+=(CHANGELOG.md)
  fi
  # Only deletions of tracked changelog files are staged (-u): an entry that
  # was not folded is not this commit's to add.
  if git -C "$ROOT" add -u -- changelog.d 2>/dev/null \
     && [ -n "$(git -C "$ROOT" diff --cached --name-only -- changelog.d)" ]; then
    version_files+=(changelog.d)
  fi
  if [ -n "$COMMIT_SKIP_REASON" ]; then
    echo "version.sh: $COMMIT_SKIP_REASON — version files staged, not committed (fold them into your own commit)" >&2
    return 0
  fi
  git -C "$ROOT" commit -q -m "$msg" --only -- "${version_files[@]}"
}

cmd="${1:-print}"
case "$cmd" in
  print|"")
    read_version
    ;;

  check)
    v="$(read_version)"
    p="$(pkg_version)"
    # An ABSENT version field is drift, not agreement. Guarding the comparison
    # with `[ -n "$p" ]` alone made the mirror unenforceable: a tool that strips
    # the field (Loom's resync did exactly this while package.json still carried
    # the installer stub's name — see #138) left `check` reporting ok, so the
    # invariant this script exists to hold would lapse unnoticed until the next
    # bump silently restored it. Report the state actually found.
    if [ -f "$PKG_FILE" ]; then
      if [ -z "$p" ]; then
        echo "version drift: VERSION=$v but package.json has no version field (run: scripts/version.sh bump ... to restore the mirror)" >&2
        exit 1
      fi
      if [ "$p" != "$v" ]; then
        echo "version drift: VERSION=$v package.json=$p (run: scripts/version.sh bump ... or align package.json)" >&2
        exit 1
      fi
    fi
    echo "ok: $v"
    ;;

  bump)
    level="${2:-}"
    tag=false
    no_commit=false
    # Flags follow the level and may appear in any order. Shift past the
    # subcommand and level (however few of them were actually supplied) so the
    # loop below sees only flags.
    if [ "$#" -gt 2 ]; then shift 2; else shift "$#"; fi
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --tag) tag=true ;;
        --no-commit) no_commit=true ;;
        *) echo "usage: version.sh bump <major|minor|patch|auto> [--tag] [--no-commit]" >&2; exit 2 ;;
      esac
      shift
    done
    case "$level" in major|minor|patch|auto) ;; *)
      echo "usage: version.sh bump <major|minor|patch|auto> [--tag] [--no-commit]" >&2; exit 2 ;;
    esac
    resolve_commit_mode "$no_commit" "$tag"
    resolve_pending
    if [ "$level" = auto ]; then level="$(pending_level)"; fi
    cur="$(read_version)"
    IFS=. read -r MA MI PA <<EOF
$cur
EOF
    case "$level" in
      major) MA=$((MA+1)); MI=0; PA=0 ;;
      minor) MI=$((MI+1)); PA=0 ;;
      patch) PA=$((PA+1)) ;;
    esac
    new="$MA.$MI.$PA"
    apply_version "$new" "chore: bump version to $new"
    if [ "$tag" = true ]; then
      git -C "$ROOT" tag -a "v$new" -m "v$new"
    fi
    echo "$new"
    ;;

  set)
    new="${2:-}"
    tag=false
    no_commit=false
    # Same any-order flag parsing as bump above.
    if [ "$#" -gt 2 ]; then shift 2; else shift "$#"; fi
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --tag) tag=true ;;
        --no-commit) no_commit=true ;;
        *) echo "usage: version.sh set <major.minor.patch> [--tag] [--no-commit]" >&2; exit 2 ;;
      esac
      shift
    done
    if ! printf '%s' "$new" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
      echo "usage: version.sh set <major.minor.patch> [--tag] [--no-commit]" >&2
      exit 2
    fi
    resolve_commit_mode "$no_commit" "$tag"
    resolve_pending
    apply_version "$new" "chore: set version to $new"
    if [ "$tag" = true ]; then
      git -C "$ROOT" tag -a "v$new" -m "v$new"
    fi
    echo "$new"
    ;;

  *)
    echo "usage: version.sh [print|check|bump <major|minor|patch|auto> [--tag] [--no-commit]|set <version> [--tag] [--no-commit]]" >&2
    exit 2
    ;;
esac
