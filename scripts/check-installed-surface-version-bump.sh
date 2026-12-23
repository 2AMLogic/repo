#!/usr/bin/env bash
# check-installed-surface-version-bump.sh - Two verdicts about this repo's
# consumer-visible installed surface and VERSION, one for each place they are
# read: a pull request, and main.
#
# Why they exist: install.sh copies commands/, skills/, hooks/, lib/,
# install.sh, uninstall.sh, and scripts/repo/ (into
# .claude/skills/repo/scripts/) into every consumer repo, and every "am I
# current?" check downstream (install-metadata.json, /repo:update-tools,
# 2AMLogic/2am's compute-drift tool-version axis) compares against VERSION.
# If the installed surface moves and VERSION does not, that signal silently
# lies -- every consumer reports "current" for changes it does not have.
#
# Releases are cut on main (#1427), so the two places ask opposite questions:
#
#   pull request (--forbid-bump)
#       "does this diff change a version VALUE?" Any change is refused.
#       Until #1427 each surface PR carried its own bump (#387), so every
#       merge took the next version number and left every other open surface
#       PR conflicting with main in VERSION, package.json and CHANGELOG.md:
#       most bump commits were a PR re-bumping a version another PR had taken
#       first, each at the cost of a new head, a CI run and a review.
#   main (default mode)
#       "did the installed surface move without a marker saying the move need
#       not be released?" That is a release due. scripts/cut-release.sh asks
#       it, merge by merge, and .github/workflows/tag-version.yml cuts the
#       release; `./scripts/version.sh bump` makes the heading.
#
# This mirrors loom's own `defaults/` VERSION-bump CI gate (loom#5874,
# vendored here as .loom/scripts/check-defaults-version-bump.sh, whose
# --forbid-bump mode loom#7743 added) but scoped to the surface THIS repo
# actually ships: this repo has no defaults/ tree, so that script's hardcoded
# `defaults/` watch path never fires here.
#
# This is deliberately NOT trying to force semantic-version inflation on
# every doc typo or test-only edit under the watched paths -- an explicit
# marker lets an author declare "this change does not alter installed
# behavior" without a release.
#
# Usage:
#   check-installed-surface-version-bump.sh --base <ref> [--head <ref>]
#     --base <ref>   Git ref/sha to diff FROM. Required.
#     --head <ref>   Git ref/sha to diff TO. Defaults to HEAD.
#   check-installed-surface-version-bump.sh --forbid-bump --base <ref> [--head <ref>]
#     --forbid-bump  The pull-request verdict: FAIL (exit 1) when the extracted
#                     version VALUE of VERSION or package.json differs between
#                     merge-base(--base, --head) and --head -- when this pull
#                     request's own commits change a version -- and PASS
#                     otherwise, whatever the watched paths did. The
#                     merge-base, not --base itself: a CI --base is the live
#                     tip of main, which moves up under every release, and a
#                     raw comparison would report a downgrade for a pull
#                     request that never touched a version file (loom#7823).
#   check-installed-surface-version-bump.sh --help
#
# No-surface-change marker: a change to the watched surface that VERSION did
# not move with is exempt only where the line
#     <!-- loom:no-surface-change -->
# stands alone (blanks around it aside). Text that only mentions the marker --
# a sentence, a table row, a quoted or fenced example -- declares nothing: a
# feature PR that described the marker in its body used to exempt itself. Its
# reach depends on where it stands (#1091):
#   - In the PR body: a declaration for the whole PR. Pass the body via the
#     PR_BODY environment variable (GitHub Actions:
#     `env: PR_BODY: ${{ github.event.pull_request.body }}`). A merge_group
#     event carries no PR body, so this form is pull_request-only (#843);
#     scripts/cut-release.sh supplies the body of the merged PR on main.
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
#     the change as one still waiting for a release.
#
# Exit codes (default mode):
#   0 - nothing under the watched surface changed in the diff, OR VERSION was
#       changed to a strictly greater value, OR the PR body carries the
#       marker, OR every watched change in the diff is covered by a marker on
#       a commit that made it.
#   1 - the watched surface changed without a value-increasing VERSION bump
#       (VERSION untouched, rewritten to an equal value, or moved DOWN) and at
#       least one watched change is not covered: an unmarked commit made it,
#       or no commit in the range could be identified as its author.
#   2 - bad usage (missing/invalid --base or --head).
#
# Exit codes (--forbid-bump):
#   0 - no version value differs between merge-base(--base, --head) and --head.
#   1 - VERSION's or package.json's version value differs (raised, lowered or
#       removed).
#   2 - bad usage (same as above), or a package.json whose version cannot be
#       read (it is not valid JSON, or jq is not installed).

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
FORBID_BUMP=false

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
    --forbid-bump)
      FORBID_BUMP=true
      shift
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

# --- --forbid-bump: the pull-request verdict ---------------------------------
#
# A separate code path, not a modifier on the default logic below: it asks a
# different question ("does this diff change a version value at all", whatever
# the watched paths did) than the default mode's ("did a watched path move
# without a release or a marker").
if [[ "$FORBID_BUMP" == true ]]; then
  # Compare against merge-base($BASE, $HEAD), not $BASE itself (loom#7823).
  # CI wires --base to the base branch's live tip, which differs from the point
  # this branch diverged at as soon as any other PR merges -- and on main every
  # surface merge is followed by a release, so a raw $BASE..$HEAD comparison
  # reports a DOWNGRADE (base's new value -> head's older, untouched one) for a
  # pull request whose own commits never touched a version file. The merge-base
  # is the last commit the two agree on, so merge-base..$HEAD is exactly this
  # pull request's own commits: base drift is invisible, a hand edit still
  # fails. Falls back to the raw $BASE only when no merge-base resolves (a
  # shallow checkout whose two histories do not share enough depth).
  BASE_REF="$BASE"
  if MB="$(git merge-base "$BASE" "$HEAD" 2>/dev/null)" && [[ -n "$MB" ]]; then
    BASE_REF="$MB"
  fi

  # version_value <ref> <file>: the version value the file carries at <ref>, or
  # nothing when it is absent there or carries none. VERSION is stripped of
  # whitespace; package.json is parsed, because only its root field is the
  # release and a nested one (an "overrides" entry named version) may come
  # before it. A file edited without its value changing (a dependency bump
  # elsewhere in package.json) compares equal, which is the point: only the
  # value is a release. Fails when package.json cannot be parsed.
  version_value() {
    local ref="$1" file="$2" content
    content="$(git show "${ref}:${file}" 2>/dev/null || true)"
    [[ -z "$content" ]] && return 0
    case "$file" in
      VERSION) tr -d '[:space:]' <<<"$content" ;;
      package.json) jq -rs 'if length == 1 and (.[0] | type) == "object" then .[0].version // "" | tostring else error("not one JSON object") end' <<<"$content" ;;
    esac
  }

  # A missing value prints as a word, so a removed file is not shown as a
  # blank that reads like an error in the report.
  show_value() { if [[ -n "$1" ]]; then printf '%s' "$1"; else printf '(none)'; fi; }

  CHANGED_VALUES=""
  for vf in VERSION package.json; do
    if ! base_val="$(version_value "$BASE_REF" "$vf")" || ! head_val="$(version_value "$HEAD" "$vf")"; then
      echo "check-installed-surface-version-bump: could not read the version in $vf (jq missing, or the file is not one JSON object)." >&2
      exit 2
    fi
    if [[ "$base_val" != "$head_val" ]]; then
      CHANGED_VALUES+="  $vf: $(show_value "$base_val") -> $(show_value "$head_val")"$'\n'
    fi
  done

  if [[ -z "$CHANGED_VALUES" ]]; then
    echo "check-installed-surface-version-bump: OK — no version value changed in this pull request's own commits (merge-base $BASE_REF against $HEAD)."
    exit 0
  fi

  echo "check-installed-surface-version-bump: FAIL — this pull request changes a version value:" >&2
  echo "(comparing the merge-base of --base and --head against --head, i.e. this pull request's own commits):" >&2
  echo "" >&2
  printf '%s' "$CHANGED_VALUES" | sed 's/^/  /' >&2
  echo "" >&2
  echo "Releases are cut on main (#1427): .github/workflows/tag-version.yml runs" >&2
  echo "scripts/cut-release.sh after every merge and bumps VERSION there, once," >&2
  echo "so a version value on a pull request is either a duplicate of the cut to" >&2
  echo "come or stale the moment another pull request merges first." >&2
  echo "" >&2
  echo "First move this branch's own entry out of CHANGELOG.md, if it has one," >&2
  echo "into changelog.d/<issue-or-pr-number>-<slug>.md (.minor.md or .major.md" >&2
  echo "asks for a higher release level). Then give the release files back the" >&2
  echo "values this branch started from, which are the ones it is compared with:" >&2
  # The merge-base's values, not origin/main's: main may have released since
  # the branch forked, and its newer value would be one more changed value
  # here. version.sh writes only the version field of package.json, so the
  # branch's other edits there stay.
  echo "    git checkout $(git rev-parse --short "$BASE_REF") -- VERSION CHANGELOG.md" >&2
  echo "    ./scripts/version.sh set $(show_value "$(version_value "$BASE_REF" VERSION)") --no-commit" >&2
  echo "and commit that together with the changelog.d/ file. Other edits to" >&2
  echo "package.json stay as they are; main's newer values arrive with the merge." >&2
  exit 1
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
# downgrade must not pass (#835). On main a downgrade is a hand edit that moved
# VERSION backwards, and a name-only presence test on the VERSION path used to
# accept that as a "bump".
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

# body_declares_marker: succeed when the Markdown on stdin declares the marker:
# on a line of its own, outside a fenced code block and not indented as code.
# A body that explains the marker, or shows it as an example, must not exempt
# the feature it describes (#1427). A form this does not recognize costs one
# release that was not needed; a mention taken for a declaration would leave
# an installed change without a VERSION, and nothing would report it.
body_declares_marker() {
  awk -v marker="$MARKER" '
    {
      line = $0
      sub(/[[:space:]]+$/, "", line)          # trailing blanks, and the CR of a CRLF body
      if (line !~ /^ ? ? ?[^ \t]/) next       # blank, or indented code
      sub(/^ +/, "", line)
      c = substr(line, 1, 1)
      if (c == "`" || c == "~") {
        n = 1
        while (substr(line, n + 1, 1) == c) n++
        if (fence == "") {
          if (n >= 3 && (c == "~" || index(substr(line, n + 1), "`") == 0)) { fence = c; width = n }
        } else if (c == fence && n >= width && length(line) == n) fence = ""
        next
      }
      if (fence == "" && line == marker) { found = 1; exit }
    }
    END { exit !found }
  '
}

if [[ -n "${PR_BODY:-}" ]] && body_declares_marker <<<"$PR_BODY"; then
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
# measured), failing a covered PR at random. The pattern is anchored to a whole
# line, so a message that only mentions the marker does not carry it.
MARKED_COMMITS="$(git log --format=%H -E --grep="^[[:space:]]*${MARKER}[[:space:]]*\$" "${BASE}..${HEAD}" 2>/dev/null || true)"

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
echo "compute-drift checks all key off it), so a change to this surface needs" >&2
echo "a VERSION bump to reach them." >&2
echo "" >&2
echo "On main this verdict means a release is due: scripts/cut-release.sh cuts" >&2
echo "it, and .github/workflows/tag-version.yml runs that after every merge." >&2
echo "A pull request does not bump VERSION -- releases are cut on main (#1427)" >&2
echo "and CI refuses a version value on a pull request (--forbid-bump)." >&2
echo "" >&2
echo "If this change genuinely does not alter installed behavior (e.g. a" >&2
echo "comment, a test-only edit, a typo fix), declare that explicitly instead" >&2
echo "of leaving it to be released, on a line of its own (a sentence that only" >&2
echo "mentions the marker declares nothing). One in a commit message covers only" >&2
echo "the watched paths that commit changes, so every commit with a watched" >&2
echo "change needs its own (a merge commit only when its resolution itself" >&2
echo "changes a watched path):" >&2
echo "    $MARKER" >&2
echo "On a pull request, the same marker in the PR body declares it for the" >&2
echo "whole PR." >&2
exit 1
