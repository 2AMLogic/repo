#!/usr/bin/env bash
# resync-ignore.sh — the repo-owned pin list: requirement C10 of
# INSTALLER-CONTRACT.md.
#
# A consumer repo declares "this installed path is MINE, not the tool's" by
# listing it in `.claude/skills/repo/resync-ignore`. Both writers of the
# installed surface — install.sh and scripts/repo/resync-installed.sh — consult
# this one implementation before overwriting a payload file, so a pin taken at
# install time can never be silently undone by the next resync (and vice
# versa).
#
# WHY THIS FILE EXISTS (repo#511). Every `.claude/commands/repo/*.md`,
# `.claude/skills/repo/**` and `.agents/skills/repo/**` file is a rendered copy
# of a source file in this repo. Before this list existed, the only edit to one
# of those files that survived a reinstall was no edit at all: install.sh
# rendered over the destination unconditionally and resync-installed.sh did the
# same on every refresh, with no ignore list and no local-divergence gate.
#
# One consumer (2AMLogic/2am, private) lost the same customization FOUR times
# across a few months — a subsection of `.claude/commands/repo/scrub.md` wiring
# in a repo-local allowlist-drift check. Re-added in 2am#463, found gone in
# 2am#593, re-added in 2am#594, gone again across the v0.10.0 -> v0.11.12
# upgrade, re-added with a regression test in 2am#775/#776, gone again across
# v0.12.2 / v0.14.0, and finally (2am#1596) moved out of the vendored file
# entirely because the vendored file could not hold it. The tell is a fix being
# re-applied because a reinstall reverted it; the fix is a pin, and there was
# none to reach for.
#
# This mirrors rjwalters/loom's `.loom/resync-ignore` (loom#5971) deliberately:
# one list, one meaning — "this path is the repo's, not the tool's" — so an
# operator who already knows Loom's convention knows this one.
#
# FORMAT. One target-relative path per line. Blank lines and `#` comments are
# ignored; a trailing `#` comment on a path line is stripped; leading/trailing
# whitespace is trimmed. A leading `./` is tolerated. An entry ending in `/`
# pins that whole subtree.
#
#   # keep our allowlist-drift wiring in /repo:scrub
#   .claude/commands/repo/scrub.md
#   # our own fork of the fork sweeper, whole directory of local helpers
#   .claude/skills/repo/scripts/repo-scrub-forks.sh
#   .agents/skills/repo-scrub/SKILL.md
#
# WHAT IT COVERS: the rendered payload copies, i.e. every destination
# install.sh writes through install_file() and every destination
# resync-installed.sh writes through sync_one(). That is the complete set of
# files whose content comes from this repo and would otherwise be clobbered.
#
# WHAT IT DELIBERATELY DOES NOT COVER, and why each would be a worse idea than
# it sounds:
#   - `install-metadata.json` / `.install-local.json` / `config.json` — install
#     bookkeeping, not payload. Pinning the metadata would freeze the version
#     stamp every "am I current?" check reads, which is the opposite of
#     ownership: it makes the repo lie about what it has installed.
#   - `.claude/settings.json`, `.gitignore` — already consumer-owned files the
#     installer only ever merges INTO, never overwrites. There is nothing here
#     to protect.
#   - `CLAUDE.md`'s REPO-SKILLS block — marker-bounded by construction, and the
#     block itself says "edit outside the markers only". Everything outside the
#     markers is already the consumer's.
#
# A pin is a fork, and a fork carries a maintenance cost: pinned files stop
# receiving upstream fixes. Prefer the extension points a command offers (e.g.
# `/repo:scrub` reads `.repo/scrub-local-checks.md`) and reach for a pin only
# when there is no hook to use. Both writers report every pin they honor, and
# both warn about a pin that matched nothing this run, so a dead pin (a typo, or
# a path upstream has since retired) cannot sit there looking installed while
# doing nothing.

# The pin list's location inside the installed tree, target-relative. Kept here
# so neither writer spells it out for itself.
RESYNC_IGNORE_REL=".claude/skills/repo/resync-ignore"

# A second location, repo-owned and OUTSIDE every installed directory:
# `.repo/resync-ignore` (repo#880). It exists for the linked install mode
# (INSTALLER-CONTRACT.md L3/L8), where `.claude/skills/repo/` is a committed
# symlink into a read-only link root and cannot hold a pin list — and for a
# consumer that wants its pins somewhere no installer ever writes, in either
# mode. Both files are read as ONE list by the one implementation below, so a
# pin means the same thing whichever file names it; `--link` refuses a consumer
# with a pin in either. The same entry in both files is loaded once.
RESYNC_IGNORE_REPO_REL=".repo/resync-ignore"

# Loaded state. Indexed arrays, NOT `declare -A`: bash 3.2 (the stock macOS
# /bin/bash that `#!/usr/bin/env bash` resolves to) has no associative arrays,
# and both callers must run there. A pin list is a handful of lines, so a linear
# scan does the same job.
# RESYNC_IGNORE_FILE is kept as part of the loader contract: callers such as
# lib/codex-skill.sh test it to check whether resync_ignore_load() ran and strip
# `/$RESYNC_IGNORE_REL` to recover the target root regardless of which pin-list
# file(s) held the entries.
# shellcheck disable=SC2034
RESYNC_IGNORE_FILE=""
RESYNC_IGNORE_ENTRIES=()
# One flag per declaration, parallel to RESYNC_IGNORE_ENTRIES (repo#1659): slot
# i is set once entry i has matched a destination and stays UNSET until then.
RESYNC_IGNORE_HIT=()

# Both arrays are walked by index, never expanded whole: under `set -u`, bash
# 3.2 treats an EMPTY indexed array's `"${arr[@]}"` as an unbound variable and
# aborts — and install.sh runs `set -euo pipefail`, so that abort would kill an
# install outright on the overwhelmingly common no-pin-list path. An unset flag
# slot is the same hazard in every bash, hence `${RESYNC_IGNORE_HIT[$i]:-}`.

# resync_ignore_load <target-abs>
# Read the pin lists, if any: `$RESYNC_IGNORE_REL`, then
# `$RESYNC_IGNORE_REPO_REL`, in that order, keeping each distinct parsed entry
# once in first-seen order. Always returns 0 — an absent list is the normal
# case, not an error.
resync_ignore_load() {
  local target="${1%/}" file rel line i n
  [[ -n "$target" ]] || target="/"
  # shellcheck disable=SC2034
  RESYNC_IGNORE_FILE="$target/$RESYNC_IGNORE_REL"
  RESYNC_IGNORE_ENTRIES=()
  RESYNC_IGNORE_HIT=()
  for rel in "$RESYNC_IGNORE_REL" "$RESYNC_IGNORE_REPO_REL"; do
    file="$target/$rel"
    [[ -f "$file" ]] || continue
    while IFS= read -r line || [[ -n "$line" ]]; do
      line="${line%%#*}"                       # strip trailing comment
      line="${line#"${line%%[![:space:]]*}"}"  # ltrim
      line="${line%"${line##*[![:space:]]}"}"  # rtrim
      [[ -z "$line" ]] && continue
      n="${#RESYNC_IGNORE_ENTRIES[@]}"
      for (( i = 0; i < n; i++ )); do
        [[ "${RESYNC_IGNORE_ENTRIES[$i]}" == "$line" ]] && continue 2
      done
      RESYNC_IGNORE_ENTRIES+=("$line")
    done <"$file"
  done
  return 0
}

# resync_ignore_pin_lists <target-abs> — print, one per line, the
# target-relative path of each pin-list file that exists there, so a refusal or
# a preview can name the file(s) to edit rather than a generic "resync-ignore".
resync_ignore_pin_lists() {
  local target="$1" rel
  for rel in "$RESYNC_IGNORE_REL" "$RESYNC_IGNORE_REPO_REL"; do
    [[ -f "$target/$rel" ]] && printf '%s\n' "$rel"
  done
  return 0
}

# resync_ignore_pin_lists_txt <target-abs> — the same list as ONE line, the
# names joined with ", ": the single spelling of the pin-list names that every
# operator-facing diagnostic uses (install.sh's linked-mode refusal, --dry-run
# heading and pinned-but-absent hint, uninstall.sh's warning, and
# resync-installed.sh's `pinned` report lines). Prints nothing when no
# pin-list file exists there; a caller that needs a fallback names it itself.
resync_ignore_pin_lists_txt() {
  local target="$1" rel txt=""
  while IFS= read -r rel; do
    [[ -n "$rel" ]] || continue
    txt+="${txt:+, }$rel"
  done < <(resync_ignore_pin_lists "$target")
  [[ -n "$txt" ]] && printf '%s\n' "$txt"
  return 0
}

# resync_ignore_active — true when at least one pin was loaded. Lets a caller
# say something different when the list exists but this source clone is too old
# to honor it.
resync_ignore_active() { [[ "${#RESYNC_IGNORE_ENTRIES[@]}" -gt 0 ]]; }

# resync_ignore_is_pinned <target-relative-path>
# True (0) when the given payload destination is declared repo-owned: one
# answer per destination, however many entries cover it.
#
# Flags EVERY entry that matches, so resync_ignore_dead_pins() can tell a live
# pin from a dead one afterwards. One path can be covered by several
# declarations — a directory and a file inside it, or `x` and `./x` — and
# stopping at the first one left the rest reported as dead pins although the
# file they name was protected (repo#1659).
resync_ignore_is_pinned() {
  local rel="$1" norm i n pinned=1
  n="${#RESYNC_IGNORE_ENTRIES[@]}"
  for (( i = 0; i < n; i++ )); do
    norm="${RESYNC_IGNORE_ENTRIES[$i]#./}"
    # Exact path, or the directory form: a trailing slash pins the whole
    # subtree beneath it. The `*/` guard keeps a bare `foo` from ever being
    # read as a prefix — a pin must be an exact path or an explicit directory,
    # never an accidental substring.
    if [[ "$norm" == "$rel" || ( "$norm" == */ && "$rel" == "$norm"* ) ]]; then
      RESYNC_IGNORE_HIT[i]=1
      pinned=0
    fi
  done
  return "$pinned"
}

# resync_ignore_dead_pins — print every loaded entry that matched nothing since
# the last load, one per line, in list order. MUST be called after the full
# write pass, when every payload destination has been offered to
# resync_ignore_is_pinned().
#
# A dead pin was previously the silent failure mode of Loom's own list
# (loom#6515): the pin LOOKS installed and does nothing, so the customization
# it was supposed to protect gets clobbered anyway and nobody learns why until
# the next time someone re-applies the same lost edit.
resync_ignore_dead_pins() {
  local i n
  n="${#RESYNC_IGNORE_ENTRIES[@]}"
  for (( i = 0; i < n; i++ )); do
    [[ -n "${RESYNC_IGNORE_HIT[$i]:-}" ]] || printf '%s\n' "${RESYNC_IGNORE_ENTRIES[$i]}"
  done
  return 0
}

# resync_ignore_warn_dead_pins — emit resync_ignore_dead_pins() through
# whichever warning function the caller defines (`warning` in install.sh, `warn`
# in resync-installed.sh), same detection lib/gitignore-check.sh uses. Always
# returns 0: a dead pin is a loud warning, never a failure — refusing to install
# over a typo in a pin list would be a far worse outcome than naming it.
resync_ignore_warn_dead_pins() {
  local emit entry
  if declare -f warning >/dev/null 2>&1; then
    emit="warning"
  elif declare -f warn >/dev/null 2>&1; then
    emit="warn"
  else
    emit="echo"
  fi
  while IFS= read -r entry; do
    [[ -n "$entry" ]] || continue
    "$emit" "resync-ignore pin had no effect: '$entry' (no installed payload path matches it — a typo, or a file this tool no longer ships)"
  done < <(resync_ignore_dead_pins)
  return 0
}
