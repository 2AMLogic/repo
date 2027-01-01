#!/usr/bin/env bash
# Repo Skills uninstaller — remove installed skills from a target repository.
#
# Usage: ./uninstall.sh [-y] [--global] [/path/to/target-repo]
#
# --global removes the user-level install that `install.sh --global` made
# under $HOME (the ~/.claude, ~/.gemini/config, ~/.codex and ~/.agents links,
# its skills.json entry and its receipt) and takes no target. It removes only
# what that installer wrote — see lib/linked-install.sh, GLOBAL INSTALL.

set -euo pipefail

# An exported CDPATH redirects each relative `cd` below to a same-named directory on that path and echoes it into the capture (repo#926).
unset CDPATH

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m'

error()   { echo -e "${RED}✗ Error: $*${NC}" >&2; exit 1; }
info()    { echo -e "${BLUE}ℹ $*${NC}"; }
success() { echo -e "${GREEN}✓ $*${NC}"; }
warning() { echo -e "${YELLOW}⚠ $*${NC}"; }

SOURCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

MARKER_BEGIN='<!-- BEGIN REPO-SKILLS -->'
MARKER_END='<!-- END REPO-SKILLS -->'

# Marker-string-anchored CLAUDE.md surgery, shared with install.sh. Never
# rewrite the block by hand here — see lib/claude-md-block.sh (repo#38).
# shellcheck source=lib/claude-md-block.sh
source "$SOURCE_ROOT/lib/claude-md-block.sh"

# Shell `claude` wrapper removal (repo#35) — shared with install.sh's
# --shell-wrapper opt-in.
# shellcheck source=lib/shell-wrapper.sh
source "$SOURCE_ROOT/lib/shell-wrapper.sh"

# The Codex-side skill surface's paths and ownership marker, shared with
# install.sh (repo#285). Removal is symmetric with the Claude side, with one
# extra precaution: `.agents/skills/` is a shared namespace, so a `repo` skill
# that carries no Repo Skills marker is someone else's and is never deleted here.
# shellcheck source=lib/codex-skill.sh
source "$SOURCE_ROOT/lib/codex-skill.sh"
source "$SOURCE_ROOT/lib/gitignore-check.sh"
source "$SOURCE_ROOT/lib/linked-install.sh"

# The C10 repo-owned pin list (repo#511). Uninstall DOES remove a pinned path —
# unlike install.sh and the resync, it is a deliberate "take this tool out"
# instruction, and a pinned file is still a fork of a tool file. But a pin is the
# consumer saying "this content is mine", so removing it silently inside a
# directory-wide `rm -rf` would destroy exactly the customization the pin list
# exists to protect. It is named in the pre-removal preview instead, above the
# confirmation, so the operator can copy it out first.
# shellcheck source=lib/resync-ignore.sh
source "$SOURCE_ROOT/lib/resync-ignore.sh"

# The .gitignore rules install.sh adds, each under its own `# Repo Skills …`
# comment (repo#1438). That comment is what marks a rule as the installer's: the
# same rule without it is the consumer's own and is left in place.
# shellcheck source=lib/gitignore-rules.sh
source "$SOURCE_ROOT/lib/gitignore-rules.sh"

# Candidate shell rc files that might carry our claude wrapper block, checked
# regardless of the CURRENT $SHELL: the shell active at uninstall time may
# differ from whichever was active when --shell-wrapper was installed, and
# unlike install (which targets exactly one detected shell) uninstall's job is
# to leave no orphaned block anywhere it could plausibly have landed.
SW_CANDIDATES=()
SW_ZSH_RC="$(shell_wrapper_rc_path zsh 2>/dev/null || true)"
[[ -n "$SW_ZSH_RC" ]] && SW_CANDIDATES+=("$SW_ZSH_RC")
SW_BASH_RC="$(shell_wrapper_rc_path bash 2>/dev/null || true)"
[[ -n "$SW_BASH_RC" ]] && SW_CANDIDATES+=("$SW_BASH_RC")

sw_any_present() {
  local f
  for f in "${SW_CANDIDATES[@]}"; do
    shell_wrapper_block_present "$f" && return 0
    shell_wrapper_codex_block_present "$f" && return 0
  done
  return 1
}

# The PreToolUse guard command install.sh wires into .claude/settings.json. The
# hook *script* lives under .claude/skills/repo/hooks/ and is removed with the
# skills dir below; only this settings.json entry needs explicit removal.
HOOK_CMD="\${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/guard-destructive.sh"

# Likewise for the SessionStart handoff hook install.sh wires under one entry
# per session source ("startup", "resume"). Its script also lives under
# .claude/skills/repo/hooks/ and goes with the skills dir.
SESSIONSTART_HOOK_CMD="\${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/session-start-handoff.sh"

# jq predicate (repo#798): our entry is the bare command OR the same command
# wrapped in one pair of double quotes. Exact match, never a substring.
#
# The two-argument form (repo#880) ALSO recognizes a LINKED consumer's entry:
# `install.sh --link` wires a fail-closed dispatcher command that names the
# channel's hooks/dispatch.sh (INSTALLER-CONTRACT.md L6), and that absolute path
# is what identifies the entry as ours. With an empty second argument the
# predicate is exactly the historical one, so copy mode is unchanged.
IS_OURS_JQ="$LINKED_HOOK_JQ"

# The linked dispatcher path of THIS target (set once $TARGET is known), or
# empty for a copy install.
LINKED_DISPATCH_PATH=""

# remove_settings_hook_entry <settings-path> <hook-key> <command> <label>
# Remove only the Repo-Skills-owned hook entry for a given hook key (e.g.
# PreToolUse's guard command, or SessionStart's handoff command) from
# .claude/settings.json, leaving any other entries (a hand-authored hook, or
# Loom's own guard) untouched, and pruning containers that become empty so no
# `"hooks": {}` litter is left behind. Called once per hook key at each call
# site below (PreToolUse guard entry, SessionStart handoff entry), which
# differ only in hook key, command, and success-message label. A linked
# consumer's dispatcher entry (repo#880) matches through $LINKED_DISPATCH_PATH.
remove_settings_hook_entry() {  # <settings-path> <hook-key> <command> <label>
  local settings="$1" key="$2" cmd="$3" label="$4" tmp
  [[ -f "$settings" ]] || return 0
  jq -e . "$settings" >/dev/null 2>&1 || return 0
  # Only act if our command is actually present.
  jq -e --arg key "$key" --arg c "$cmd" --arg l "$LINKED_DISPATCH_PATH" "$IS_OURS_JQ"'(.hooks[$key] // []) | any(.[]?; (.hooks // []) | any(.[]?; is_ours($c; $l)))' \
    "$settings" >/dev/null 2>&1 || return 0
  tmp="$(mktemp)"
  if jq --arg key "$key" --arg c "$cmd" --arg l "$LINKED_DISPATCH_PATH" "$IS_OURS_JQ"'
        if (.hooks[$key] | type) == "array" then
          .hooks[$key] |= map(.hooks |= ((. // []) | map(select(is_ours($c; $l) | not))))
          | .hooks[$key] |= map(select(((.hooks // []) | length) > 0))
          | (if (.hooks[$key] | length) == 0 then .hooks |= del(.[$key]) else . end)
          | (if (.hooks | length) == 0 then del(.hooks) else . end)
        else . end
      ' "$settings" >"$tmp"; then
    mv "$tmp" "$settings"
    success "Removed $label from .claude/settings.json"
  else
    rm -f "$tmp"
  fi
}

TARGET=""
YES=false
GLOBAL=false
for arg in "$@"; do
  case "$arg" in
    -y|--yes) YES=true ;;
    --global) GLOBAL=true ;;
    -h|--help) sed -n '2,4p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) error "Unknown option: $arg" ;;
    *)  TARGET="$arg" ;;
  esac
done

# --global (repo#1554): the user-level install under $HOME, no target. Ahead
# of the target handling below, which defaults one to `.`.
if [[ "$GLOBAL" == true ]]; then
  if [[ -n "$TARGET" ]]; then
    error "--global takes no target directory (got '$TARGET'): it removes the user-level install from \$HOME. To uninstall one repository, run: uninstall.sh '$TARGET'"
  fi
  global_uninstall
fi

[[ -n "$TARGET" ]] || TARGET="."
TARGET="$(cd "$TARGET" 2>/dev/null && pwd)" || error "Target directory does not exist"

CODEX_SKILL_DIR="$TARGET/$CODEX_SKILL_REL"
CODEX_SKILL_MD="$CODEX_SKILL_DIR/SKILL.md"

# Linked install (INSTALLER-CONTRACT.md L7, repo#880): the consumer holds three
# committed directory SYMLINKS into a channel of a machine-wide link root
# (.claude/commands/repo, .claude/skills/repo, .agents/skills/repo) plus a
# repo-owned .repo/install-metadata.json — no copied payload at all. The
# uninstaller removes exactly those links and its own merged-file entries, and
# NEVER touches the link root: the tree there is shared by every consumer on
# the machine and is removed by `install.sh --host --prune`, not from a repo.
#
# `-L` is the test for the links, not `-d`: a link whose target is absent (the
# root is not mounted, a CI runner) dangles, and `-d` is false for it — a
# dangling linked install is still an install to remove.
LINKED_METADATA="$TARGET/.repo/install-metadata.json"
LINKED=false
LINKED_ROOT=""
LINKED_CHANNEL=""
_linked_field() {  # <json-field> -> value from $LINKED_METADATA, or empty
  [[ -f "$LINKED_METADATA" ]] || return 0
  if command -v jq >/dev/null 2>&1; then
    jq -r --arg k "$1" 'if (.[$k]? | type) == "string" then .[$k] else empty end' "$LINKED_METADATA" 2>/dev/null || true
  else
    sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$LINKED_METADATA" | head -n1
  fi
}
if [[ "$(_linked_field mode)" == linked ]]; then
  LINKED=true
  LINKED_ROOT="$(_linked_field link_root)"
  LINKED_CHANNEL="$(_linked_field channel)"
  if [[ -n "$LINKED_ROOT" && -n "$LINKED_CHANNEL" ]]; then
    LINKED_DISPATCH_PATH="$LINKED_ROOT/repo/$LINKED_CHANNEL/hooks/dispatch.sh"
  fi
fi
# A symlink at `.agents` or `.agents/skills` leads out of this repository, so
# nothing behind it is this install's to remove, whatever marker or link shape
# it carries: another checkout that shares its skills this way would lose them
# (repo#1692). Printed target-relative, or empty. The preview names the link;
# removal asks again, since the confirmation prompt sits in between. A link at
# `.agents/skills/repo` itself is not one of these: it is either this install's
# channel link or someone's own skill, and is handled as such below.
agents_link() {
  local link
  link="$(codex_skill_linked_parent "$CODEX_SKILL_MD")" || return 0
  [[ "$link" == "$CODEX_SKILL_DIR" ]] || printf '%s\n' "${link#"$TARGET"/}"
}
AGENTS_LINK="$(agents_link)"

# The link that keeps this uninstall away from the router skill, or empty: the
# one above, or a link at the router that is not this install's channel link.
codex_unfollowed_link() {
  if [[ -n "$AGENTS_LINK" ]]; then
    printf '%s\n' "$AGENTS_LINK"
  elif [[ -L "$CODEX_SKILL_DIR" ]] && ! linked_surface_channel "$TARGET" "$CODEX_SKILL_REL" >/dev/null; then
    printf '%s\n' "$CODEX_SKILL_REL"
  fi
}

# The three links of the layout (lib/metadata.sh REPO_SKILLS_LINKED_LAYOUT_VERSION).
linked_links_present() {
  local rel sub
  while IFS=$'\t' read -r rel sub; do
    [[ "$rel" == "$CODEX_SKILL_REL" && -n "$AGENTS_LINK" ]] && continue
    if linked_surface_channel "$TARGET" "$rel" >/dev/null 2>&1; then
      printf '%s\n' "$rel"
    fi
  done < <(linked_link_specs)
}
while IFS= read -r _rel; do
  LINKED=true
  if [[ -z "$LINKED_DISPATCH_PATH" ]]; then
    _chan_dir="$(linked_surface_channel "$TARGET" "$_rel")"
    LINKED_DISPATCH_PATH="$_chan_dir/hooks/dispatch.sh"
  fi
done < <(linked_links_present)

if linked_uninstall_receipt_present "$TARGET"; then
  LINKED=true
fi

# Ours to remove only when the marker proves this package wrote it, by the one
# check the installer and the resync also use (lib/codex-skill.sh). A `repo`
# skill someone else hand-authored under the shared .agents/skills/ namespace is
# reported and left alone rather than deleted on a name collision, and so is one
# reached through a link. Asked here for the preview, and again once confirmed.
codex_dir_ours() { if codex_skill_is_managed "$CODEX_SKILL_MD"; then echo true; else echo false; fi; }
CODEX_DIR_OURS="$(codex_dir_ours)"

# Per-command skills (repo#676): every `.agents/skills/repo-*/` whose SKILL.md
# carries the marker. Unmarked ones (hand-made, or another tool's) are foreign.
# The marker alone is asked for: uninstall removes a pinned skill too.
codex_command_dir_is_ours() {  # <absolute-dir>
  [[ ! -L "$1" ]] && codex_skill_is_managed "$1/SKILL.md" --include-pinned
}
codex_command_dirs() {  # <managed|foreign>
  local d
  [[ -z "$AGENTS_LINK" ]] || return 0
  for d in "$TARGET/$CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX"*/; do
    [[ -d "$d" ]] || continue
    d="${d%/}"
    if codex_command_dir_is_ours "$d"; then
      [[ "$1" == managed ]] && echo "$d"
    else
      [[ "$1" == foreign ]] && echo "$d"
    fi
  done
  return 0
}
CODEX_CMD_OURS="$(codex_command_dirs managed)"
CODEX_CMD_FOREIGN="$(codex_command_dirs foreign)"

# hooks.json sits in `.agents` itself, so it is this install's unless `.agents`
# is the link. lib/gitignore-check.sh applies the same rule to the ignore file.
agents_dir_is_linked() { [[ -L "$TARGET/${CODEX_SKILLS_ROOT_REL%/*}" ]]; }

agents_hooks_has_ours() {
  agents_dir_is_linked && return 1
  agents_json_read_object "$TARGET/.agents/hooks.json" | agents_hooks_has_owned_entries 2>/dev/null
}

remove_agents_hooks_json() {
  local hooks_json="$TARGET/.agents/hooks.json" hooks tmp
  agents_dir_is_linked && return 0
  [[ -e "$hooks_json" && ! -L "$hooks_json" ]] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  hooks="$(agents_json_read_object "$hooks_json")" || {
    warning "Skipping .agents/hooks.json cleanup: $hooks_json must contain one JSON object"
    return 0
  }
  agents_hooks_has_owned_entries <<<"$hooks" || return 0
  if ! tmp="$(mktemp "$TARGET/.agents/.hooks.XXXXXX")"; then
    warning "Could not stage cleanup of $hooks_json"
    return 0
  fi
  if jq 'del(.["repo-skills-guard"], .["repo-skills-handoff"])' <<<"$hooks" >"$tmp"; then
    if jq -e 'length == 0' "$tmp" >/dev/null 2>&1; then
      rm -f "$tmp" "$hooks_json"
      success "Removed .agents/hooks.json (no remaining hooks)"
    elif agents_json_replace "$tmp" "$hooks_json"; then
      success "Removed Repo Skills hooks from .agents/hooks.json"
    else
      rm -f "$tmp"
      warning "Failed to replace $hooks_json — left unchanged"
    fi
  else
    rm -f "$tmp"
  fi
}

agents_md_has_separate_block() {
  [[ -f "$TARGET/AGENTS.md" && ! -L "$TARGET/AGENTS.md" && ! "$TARGET/CLAUDE.md" -ef "$TARGET/AGENTS.md" ]] \
    && grep -qF "$MARKER_BEGIN" "$TARGET/AGENTS.md" 2>/dev/null
}

agents_dir_is_linked || agents_hooks_skip_symlink "$TARGET/.agents/hooks.json" || true
[[ ( -d "$TARGET/.claude/skills/repo" && ! -L "$TARGET/.claude/skills/repo" ) || ( -d "$TARGET/.claude/commands/repo" && ! -L "$TARGET/.claude/commands/repo" ) ]] || [[ "$CODEX_DIR_OURS" == true ]] || [[ -n "$CODEX_CMD_OURS" ]] || agents_hooks_has_ours || agents_md_has_separate_block \
  || [[ "$LINKED" == true ]] \
  || { info "No Repo Skills install found in $TARGET"; exit 0; }

echo "Will remove from $TARGET:"
if [[ "$LINKED" == true ]]; then
  _ll=""
  while IFS= read -r _ll; do
    [[ -n "$_ll" ]] || continue
    echo "  $_ll (symlink -> $(readlink "$TARGET/$_ll" 2>/dev/null || echo '?'))"
  done < <(linked_links_present)
  [[ -n "$AGENTS_LINK" ]] || linked_agents_manifest "$TARGET" false true || true
  [[ -f "$LINKED_METADATA" ]] && echo "  .repo/install-metadata.json (linked-mode metadata; other .repo/ files stay)"
fi
[[ "$LINKED" != true && -d "$TARGET/.claude/skills/repo" && ! -L "$TARGET/.claude/skills/repo" ]]   && echo "  .claude/skills/repo/ (incl. hooks/guard-destructive.sh, hooks/session-start-handoff.sh, hooks/guard-agy-bridge.sh, scripts/repo-optimize-ci.py, scripts/resync-installed.sh)"
[[ "$LINKED" != true && -d "$TARGET/.claude/commands/repo" && ! -L "$TARGET/.claude/commands/repo" ]] && echo "  .claude/commands/repo/"
agents_hooks_has_ours && echo "  .agents/hooks.json (repo-skills-handoff / repo-skills-guard entries)"
grep -qF "$MARKER_BEGIN" "$TARGET/CLAUDE.md" 2>/dev/null && echo "  CLAUDE.md REPO-SKILLS block"
agents_md_has_separate_block && echo "  AGENTS.md REPO-SKILLS block"
if [[ -f "$TARGET/.claude/settings.json" ]] && \
   jq -e --arg c "$HOOK_CMD" --arg l "$LINKED_DISPATCH_PATH" "$IS_OURS_JQ"'(.hooks.PreToolUse // []) | any(.[]?; (.hooks // []) | any(.[]?; is_ours($c; $l)))' \
     "$TARGET/.claude/settings.json" >/dev/null 2>&1; then
  if [[ "$LINKED" == true ]]; then
    echo "  .claude/settings.json PreToolUse dispatcher entry (linked mode)"
  else
    echo "  .claude/settings.json PreToolUse guard entry"
  fi
fi
if [[ -f "$TARGET/.claude/settings.json" ]] && \
   jq -e --arg c "$SESSIONSTART_HOOK_CMD" --arg l "$LINKED_DISPATCH_PATH" "$IS_OURS_JQ"'(.hooks.SessionStart // []) | any(.[]?; (.hooks // []) | any(.[]?; is_ours($c; $l)))' \
     "$TARGET/.claude/settings.json" >/dev/null 2>&1; then
  echo "  .claude/settings.json SessionStart handoff entry"
fi
while IFS= read -r _rule; do
  [[ -n "$_rule" ]] || continue
  echo "  .gitignore $_rule entry (and its \"# Repo Skills\" comment line)"
done < <(gitignore_rules_installed "$TARGET/.gitignore")
if [[ "$LINKED" != true && -n "$CODEX_CMD_OURS" ]]; then
  echo "  $CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX*/ ($(printf '%s\n' "$CODEX_CMD_OURS" | wc -l | tr -d ' ') per-command Codex skills)"
fi
if [[ "$CODEX_DIR_OURS" == true && "$LINKED" == true ]]; then
  echo "Will NOT remove (a real directory in a linked install; reported for manual cleanup):"
  echo "  $CODEX_SKILL_REL/"
elif [[ "$CODEX_DIR_OURS" == true ]]; then
  echo "  $CODEX_SKILL_REL/ (the Codex skill: SKILL.md, install-metadata.json)"
elif _link="$(codex_unfollowed_link)" && [[ -n "$_link" ]]; then
  echo "Will NOT follow $_link (a symlink -> $(readlink "$TARGET/$_link" 2>/dev/null || echo '?')): what is behind it belongs to wherever it points"
elif [[ -L "$CODEX_SKILL_DIR" ]]; then
  : # a linked Codex surface — already listed among the symlinks above
elif [[ -d "$CODEX_SKILL_DIR" ]]; then
  echo "Will NOT remove (present but not marked as installed by Repo Skills):"
  echo "  $CODEX_SKILL_REL/"
fi
if [[ -n "$CODEX_CMD_OURS" && "$LINKED" == true ]]; then
  echo "Will NOT remove (real directories in a linked install; reported for manual cleanup):"
  while IFS= read -r _d; do echo "  ${_d#"$TARGET"/}/"; done <<<"$CODEX_CMD_OURS"
fi
if [[ -n "$CODEX_CMD_FOREIGN" ]]; then
  echo "Will NOT remove (not marked as installed by Repo Skills):"
  while IFS= read -r _d; do echo "  ${_d#"$TARGET"/}/"; done <<<"$CODEX_CMD_FOREIGN"
fi
if [[ "$LINKED" == true && -n "$LINKED_ROOT" ]]; then
  echo "Will NOT touch the link root $LINKED_ROOT (shared by every consumer; prune it with: install.sh --host --root $(printf %q "$LINKED_ROOT") --prune)"
fi
if sw_any_present; then
  echo "Will also remove (outside $TARGET — your shell rc, from an earlier --shell-wrapper opt-in):"
  for f in "${SW_CANDIDATES[@]}"; do
    shell_wrapper_block_present "$f" && echo "  $f REPO-SKILLS CLAUDE WRAPPER block"
    shell_wrapper_codex_block_present "$f" && echo "  $f REPO-SKILLS CODEX WRAPPER block"
  done
fi

resync_ignore_load "$TARGET"
if resync_ignore_active; then
  echo ""
  warning "This repo declares paths repo-owned in $(resync_ignore_pin_lists_txt "$TARGET"). Uninstall removes"
  warning "them along with everything else — a pin protects a file from a REFRESH, not from a"
  warning "deliberate uninstall. Copy anything you still want out first:"
  while IFS= read -r _pin; do
    [[ -n "$_pin" ]] && warning "  $_pin"
  done < <(printf '%s\n' ${RESYNC_IGNORE_ENTRIES[@]+"${RESYNC_IGNORE_ENTRIES[@]}"})
fi

if [[ "$YES" != true ]]; then
  read -r -p "Proceed? [y/N] " reply
  [[ "$reply" =~ ^[Yy] ]] || { info "Uninstall cancelled"; exit 0; }
fi

# The prompt can sit open while the tree changes, so ask again before anything is
# recorded or removed. A linked install deletes no real directory, so every
# command directory present now counts towards the record below. A copy install
# keeps to the list the preview showed, and re-checks each one as it removes it.
AGENTS_LINK="$(agents_link)"
CODEX_DIR_OURS="$(codex_dir_ours)"
if [[ "$LINKED" == true ]]; then CODEX_CMD_OURS="$(codex_command_dirs managed)"; fi

# A link is removed AS A LINK (`rm -f` — never `rm -rf <dir>/`, which would
# follow it into the link root and delete the shared version tree), a copied
# directory as a tree, exactly as before (repo#880, L7).
# In a linked install a real directory where a link belongs is the consumer's
# own (a team replaced the link, or copied files in): this uninstaller removes
# recognised links and the wiring it owns, and reports a real directory with
# its contents for manual cleanup rather than deleting it (repo#880, L7).
# Establish the receipt before removing the last link, including on a
# metadata-less install. A failure or interruption is then safe to retry.
preserving_dirs=false
if [[ "$LINKED" == true ]]; then
  for rel in .claude/skills/repo .claude/commands/repo; do
    if [[ -d "$TARGET/$rel" && ! -L "$TARGET/$rel" ]]; then preserving_dirs=true; fi
  done
  if [[ "$CODEX_DIR_OURS" == true || -n "$CODEX_CMD_OURS" ]]; then preserving_dirs=true; fi
  if [[ "$preserving_dirs" == true ]] && ! linked_uninstall_receipt_present "$TARGET"; then
    mkdir -p "$TARGET/.repo"
    receipt="$TARGET/$LINKED_UNINSTALL_RECEIPT"
    [[ ! -e "$receipt" && ! -L "$receipt" ]] || error "consumer-owned path at $receipt; move it aside and retry"
    # Create exclusively. A consumer-owned file at this path stays intact.
    (set -C; printf '%s\n' "$LINKED_UNINSTALL_MESSAGE" >"$receipt") ||
      error "could not record preserved directories at $receipt; move the conflicting entry aside and retry"
    info "Recorded the preserved directories policy in $LINKED_UNINSTALL_RECEIPT for future uninstall runs"
  fi
fi
leave_real_dir() {  # <target-relative-path> — reports; never deletes
  local rel="$1" extra
  warning "Left $rel/ in place: this is a linked install, so only links are removed, and this is a real directory. Contents:"
  while IFS= read -r extra; do warning "    ${extra#"$TARGET"/}"; done < <(find "$TARGET/$rel" -mindepth 1 2>/dev/null | LC_ALL=C sort)
  warning "  Remove it by hand if you do want it gone."
}
remove_installed_path() {  # <target-relative-dir>
  if [[ -L "$TARGET/$1" ]]; then
    if linked_surface_channel "$TARGET" "$1" >/dev/null; then rm -f -- "$TARGET/$1"; fi
  elif [[ "$LINKED" == true ]]; then
    if [[ -d "$TARGET/$1" ]]; then leave_real_dir "$1"; fi
  else
    rm -rf -- "${TARGET:?}/${1:?}"
  fi
}
remove_installed_path ".claude/skills/repo"
remove_installed_path ".claude/commands/repo"
if [[ "$LINKED" == true ]]; then
  success "Removed skill and command symlinks (real directories, if any, were left in place)"
else
  success "Removed skill and command directories"
fi

# The Codex surface. Only ever this package's own directory — never
# `.agents/skills/` itself, which other tools' skills share — and only when the
# marker proves it is ours, by the answers taken after the prompt. The parents
# are pruned with rmdir, not rm -rf, so a sibling skill keeps its home. A linked
# surface is a symlink and goes as one; in a linked install a copied (real)
# directory is left and reported. Nothing behind a linked `.agents` or
# `.agents/skills`, or behind a router link that is not our channel link, is
# touched.
if [[ -n "$CODEX_CMD_OURS" ]]; then
  _removed_cmd=false
  while IFS= read -r _d; do
    codex_command_dir_is_ours "$_d" || continue
    if [[ "$LINKED" == true ]]; then leave_real_dir "${_d#"$TARGET"/}"; else rm -rf -- "$_d"; _removed_cmd=true; fi
  done <<<"$CODEX_CMD_OURS"
  if [[ "$_removed_cmd" == true ]]; then
    success "Removed per-command Codex skills ($CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX*/)"
  fi
fi
if _link="$(codex_unfollowed_link)" && [[ -n "$_link" ]]; then
  warning "Left $_link in place: it is a symlink, and what is behind it belongs to wherever"
  warning "it points. Remove the link by hand if you do want it gone."
elif linked_surface_channel "$TARGET" "$CODEX_SKILL_REL" >/dev/null 2>&1; then
  linked_agents_manifest "$TARGET" false || true
  rm -f -- "$CODEX_SKILL_DIR"
  success "Removed $CODEX_SKILL_REL symlink"
elif [[ "$CODEX_DIR_OURS" == true ]]; then
  remove_installed_path "$CODEX_SKILL_REL"
  [[ "$LINKED" == true ]] || success "Removed $CODEX_SKILL_REL/"
elif [[ -d "$CODEX_SKILL_DIR" ]]; then
  warning "Left $CODEX_SKILL_REL/ in place: its SKILL.md carries no Repo Skills marker,"
  warning "so it was authored elsewhere. Remove it by hand if you do want it gone."
fi
remove_agents_hooks_json
remove_agents_local_ignore "$TARGET"
[[ -n "$AGENTS_LINK" ]] || rmdir "$TARGET/$CODEX_SKILLS_ROOT_REL" "$TARGET/$(dirname "$CODEX_SKILLS_ROOT_REL")" 2>/dev/null || true

# Remove the settings.json hook entry BEFORE pruning empty .claude dirs, so the
# rmdir below can clean up an empty .claude if settings.json was the only file.
if command -v jq >/dev/null 2>&1; then
  if [[ "$LINKED" == true ]]; then _pt_label="PreToolUse dispatcher entry (linked mode)"; else _pt_label="PreToolUse guard entry"; fi
  remove_settings_hook_entry "$TARGET/.claude/settings.json" "PreToolUse" "$HOOK_CMD" "$_pt_label"
  remove_settings_hook_entry "$TARGET/.claude/settings.json" "SessionStart" "$SESSIONSTART_HOOK_CMD" "SessionStart handoff entry"
fi

# The linked-mode metadata file, and nothing else under .repo/ — the directory
# is the consumer's own config home (config.json, logs/, release policy, scrub
# settings all live there). Removed only when it records a linked install.
if [[ "$(_linked_field mode)" == linked ]]; then
  rm -f -- "$LINKED_METADATA"
  success "Removed .repo/install-metadata.json"
  rmdir "$TARGET/.repo" 2>/dev/null || true
fi

if [[ "$preserving_dirs" == false ]] && linked_uninstall_receipt_present "$TARGET"; then
  rm -f -- "$TARGET/$LINKED_UNINSTALL_RECEIPT"
  rmdir "$TARGET/.repo" 2>/dev/null || true
fi

rmdir "$TARGET/.claude/skills" "$TARGET/.claude/commands" "$TARGET/.claude" 2>/dev/null || true

# The .gitignore rules install.sh added (repo#1438). Left behind, a --dev
# install's `.claude/` rule goes on hiding the consumer's own files under that
# directory from `git status`. Only a rule under the installer's own comment is
# removed, so a rule the consumer wrote survives even when it is identical. A
# file this leaves empty stays in place.
if gitignore_rules_remove "$TARGET/.gitignore"; then
  _gi=0
  while [[ $_gi -lt $GITIGNORE_RULES_FOUND_COUNT ]]; do
    success "Removed ${GITIGNORE_RULES_FOUND[_gi]} from .gitignore"
    _gi=$((_gi + 1))
  done
else
  warning "Could not remove the Repo Skills rules from $TARGET/.gitignore: $GITIGNORE_RULES_ERROR"
  warning ".gitignore is untouched — remove each rule under a \"# Repo Skills\" comment by hand."
fi

# claude + codex shell wrapper blocks, if a previous install opted in via
# --shell-wrapper. Backed up before every edit, same as the CLAUDE.md surgery
# above; no-op per candidate rc when a given block isn't present there.
for f in "${SW_CANDIDATES[@]}"; do
  if shell_wrapper_block_present "$f"; then
    if shell_wrapper_uninstall "$f"; then
      success "Removed claude shell wrapper from $f (backed up to $SHELL_WRAPPER_BACKUP)"
    else
      warning "Could not remove the claude shell wrapper from $f: $SHELL_WRAPPER_ERROR"
    fi
  fi
  if shell_wrapper_codex_block_present "$f"; then
    if shell_wrapper_uninstall_codex "$f"; then
      success "Removed codex shell wrapper from $f (backed up to $SHELL_WRAPPER_BACKUP)"
    else
      warning "Could not remove the codex shell wrapper from $f: $SHELL_WRAPPER_ERROR"
    fi
  fi
done

remove_md_block() {  # <md-file> <label>
  local md_file="$1" label="$2"
  if claude_md_block_rewrite "$md_file" "$MARKER_BEGIN" "$MARKER_END"; then
    info "Backed up $label to $CLAUDE_MD_BLOCK_BACKUP before rewriting"
    success "Removed REPO-SKILLS block from $label"
  else
    warning "Refusing to rewrite $md_file: $CLAUDE_MD_BLOCK_ERROR"
    warning "The marker layout cannot be resolved unambiguously, and guessing risks"
    warning "deleting content this uninstaller does not own. $label is untouched —"
    warning "remove the REPO-SKILLS block by hand."
  fi
}

if [[ -f "$TARGET/CLAUDE.md" ]] && grep -qF "$MARKER_BEGIN" "$TARGET/CLAUDE.md"; then
  remove_md_block "$TARGET/CLAUDE.md" "CLAUDE.md"
fi

if agents_md_has_separate_block; then
  remove_md_block "$TARGET/AGENTS.md" "AGENTS.md"
fi

success "Repo Skills uninstalled"
