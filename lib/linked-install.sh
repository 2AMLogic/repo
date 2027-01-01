#!/usr/bin/env bash
# Consumer paths and hook ownership shared by the installer and uninstaller:
# the per-repository links of `install.sh --link`, and the user-level links and
# ownership receipt of `install.sh --global` (the GLOBAL INSTALL section below).
linked_link_specs() {
  printf '.claude/commands/repo\tcommands/repo\n'
  printf '.claude/skills/repo\tskills/repo\n'
  printf '%s\tcodex-skills\n' "$CODEX_SKILL_REL"
}

# Antigravity's default scan stops at the linked parent. Its manifest scans the
# children of that parent, so new skills become discoverable on channel updates.
LINKED_AGENTS_MANIFEST_REL=.agents/skills.json

# A matching path may predate installation. Only the tracked receipt and the
# link it registered together authorize removing that entry.
linked_agents_manifest_owned() {
  local metadata="$1/.repo/install-metadata.json"
  [[ -f "$metadata" && ! -L "$metadata" ]] &&
    linked_surface_channel "$1" "$CODEX_SKILL_REL" >/dev/null &&
    jq -se 'length == 1 and (.[0] | .mode == "linked" and .ownsSkillRegistration == true)' \
      "$metadata" >/dev/null 2>&1
}

linked_agents_manifest() {  # <consumer-root> <enable:true|false> [dry-run]
  local target="$1" enable="$2" dry_run="${3:-false}"
  local manifest="$target/$LINKED_AGENTS_MANIFEST_REL" current='{}' updated tmp
  if [[ "$enable" == false ]] && ! linked_agents_manifest_owned "$target"; then
    return 0
  fi
  if [[ -e "$manifest" || -L "$manifest" ]]; then
    if ! current="$(agents_json_read_object "$manifest")"; then
      warning "Skipping $LINKED_AGENTS_MANIFEST_REL: expected a regular file containing one JSON object"
      return 1
    fi
  elif [[ "$enable" == false ]]; then
    return 0
  fi
  if ! updated="$(jq -ce --arg path "$CODEX_SKILL_REL" --argjson enable "$enable" '
    select((has("entries") | not) or (.entries | type == "array")) |
    {path: $path} as $entry | ((.entries // []) | index($entry)) as $i |
    if $enable then
      if $i == null then .entries += [$entry] else . end
    elif $i != null then
      del(.entries[$i]) | if .entries == [] then del(.entries) else . end
    else . end
  ' <<<"$current")"; then
    warning "Skipping $LINKED_AGENTS_MANIFEST_REL: entries must be an array"
    return 1
  fi
  [[ "$updated" != "$current" ]] || return 0
  if [[ "$dry_run" == true ]]; then
    if [[ "$enable" == true ]]; then
      echo "  $manifest (register linked Repo Skills for Antigravity discovery)"
    else
      echo "  $manifest (remove linked Repo Skills discovery entry)"
    fi
    return 0
  fi
  if [[ "$updated" == '{}' ]]; then
    rm -f -- "$manifest" || return 1
  elif ! tmp="$(mktemp "$target/.agents/.skills.XXXXXX")"; then
    warning "Could not stage an update to $manifest"
    return 1
  elif ! jq . <<<"$updated" >"$tmp" || ! agents_json_replace "$tmp" "$manifest"; then
    rm -f -- "$tmp"
    warning "Failed to update $manifest — left unchanged"
    return 1
  fi
  # linked_apply persists this only after a successful insertion. Finding an
  # existing entry (or previewing an insertion) returns before this point.
  # shellcheck disable=SC2034 # Read by linked_apply in install.sh.
  if [[ "$enable" == true ]]; then LINKED_MANIFEST_OWNED=true; fi
}

# When a linked uninstall leaves real directories at copy-install paths, keep
# its removal policy after the links and install metadata are gone. Otherwise
# the next invocation cannot distinguish those directories from a copy install.
LINKED_UNINSTALL_RECEIPT=.repo/linked-uninstall-preserved
LINKED_UNINSTALL_MESSAGE='Repo Skills linked uninstall preserved real directories here. Move them aside and rerun uninstall to clear this record.'

linked_uninstall_receipt_present() {
  local file="$1/$LINKED_UNINSTALL_RECEIPT"
  [[ -f "$file" && ! -L "$file" ]] && [[ "$(cat "$file")" == "$LINKED_UNINSTALL_MESSAGE" ]]
}

# Recover the channel from the exact link shape written for this surface.
# This is lexical on purpose: an unmounted channel still belongs to us.
linked_surface_channel() {  # <consumer-root> <consumer-relative-path>
  local sub dest channel_dir channel tool_dir
  case "$2" in
    .claude/commands/repo) sub=commands/repo ;;
    .claude/skills/repo) sub=skills/repo ;;
    "$CODEX_SKILL_REL") sub=codex-skills ;;
    *) return 1 ;;
  esac
  dest="$(readlink "$1/$2")" || return 1
  channel_dir="${dest%/"$sub"}"
  channel="${channel_dir##*/}"
  tool_dir="${channel_dir%/*}"
  [[ "$dest" == /* && "$dest" != "$channel_dir" && "$tool_dir" == */repo &&
     "$channel" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$channel" != versions ]] || return 1
  printf '%s\n' "$channel_dir"
}

# Match the dispatcher assignment and invocation emitted by linked_cmd. Older
# installations used double quotes. An ordinary command mentioning the path
# stays owned by its author. A hook without a string command is never ours.
LINKED_HOOK_JQ='def linked_dispatch($l):
  ((.command? | strings) // "") as $cmd | "; if [ -x \"$d\" ]; then exec \"$d\" " as $invoke |
  ($l != "" and ($cmd | (startswith("d=" + ($l | @sh) + $invoke) or
                          startswith("d=\"" + $l + "\"" + $invoke))));
  def is_ours($c; $l): ((.command? | strings) // "") as $cmd |
    ($cmd == $c or $cmd == ("\"" + $c + "\"") or linked_dispatch($l));
  def is_ours($c): is_ours($c; ""); '

# Resolve the parent too. A regular file can move outside the checkout when
# .claude is replaced by a link between the uninstall preview and confirmation.
hook_settings_path() {
  local path root parent="${1%/*}"
  root="$(cd "$TARGET" && pwd -P)" || return 1
  if [[ -L "$1" ]]; then
    path="$(realpath "$1" 2>/dev/null)" || path=""
  elif [[ -e "$parent" || -L "$parent" ]]; then
    path="$(cd "$parent" 2>/dev/null && pwd -P)/${1##*/}" || path=""
  else
    # A new consumer may have no .claude directory yet.
    path="${root%/}/${1#"$TARGET"/}"
  fi
  if [[ "$path" != "${root%/}/"* ||
        ( ( -e "$1" || -L "$1" ) && ( ! -f "$path" || ! "$path" -ef "$1" ) ) ]]; then
    warning "Skipping hook settings update: cannot resolve $1 to a regular file inside $TARGET. Update the hook commands by hand." >&2
    return 1
  fi
  printf '%s\n' "$path"
}

hook_settings_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

# An identical file at a different destination is still a different choice.
# A missing file is distinct from an existing file containing just {}.
hook_settings_unchanged() {  # <resolved-settings> <snapshot, empty if the file was absent>
  local settings="$1" snapshot="$2" current mode
  current="$(hook_settings_path "$TARGET/.claude/settings.json")" || return 1
  [[ "$current" == "$settings" ]] || return 1
  if [[ -z "$snapshot" ]]; then
    [[ ! -e "$settings" && ! -L "$settings" ]]
  else
    mode="$(hook_settings_mode "$snapshot")" || return 1
    [[ -f "$settings" && "$(hook_settings_mode "$settings")" == "$mode" ]] &&
      cmp -s "$snapshot" "$settings"
  fi
}

# edit_hook_settings <resolved-settings> <editor>
# Run <editor> on a private copy, then publish every change at once. Fail without
# publishing if the live settings no longer match the copy the editor started
# from. Hold the editor's output until then, so it reports only what happened.
edit_hook_settings() (
  local settings="$1" editor="$2" work staged snapshot="" publish="" report
  work="$(mktemp -d)" || return 1
  trap 'rm -rf -- "$work" ${publish:+"$publish"}' EXIT
  staged="$work/settings.json"
  if [[ -e "$settings" || -L "$settings" ]]; then
    snapshot="$work/snapshot.json"
    cp -p -- "$settings" "$snapshot" || return 1
    cp -p -- "$snapshot" "$staged" || return 1
  else
    (umask 077; echo '{}' >"$staged") || return 1
  fi
  if ! report="$("$editor" "$staged")"; then
    [[ -z "$report" ]] || printf '%s\n' "$report" >&2
    return 1
  fi
  # Stage beside the destination so publication is one rename. An edit that
  # changes nothing needs no write access there.
  if [[ -z "$snapshot" ]] || ! cmp -s "$snapshot" "$staged"; then
    mkdir -p "${settings%/*}" || return 1
    publish="$(mktemp "${settings%/*}/.settings.XXXXXX")" || return 1
    cp -p -- "$staged" "$publish" || return 1
  fi
  if ! hook_settings_unchanged "$settings" "$snapshot"; then
    warning "$TARGET/.claude/settings.json changed while preparing its hooks, so it was not edited. Run the command again." >&2
    return 1
  fi
  if [[ -n "$publish" && -n "$snapshot" ]]; then
    mv -f -- "$publish" "$settings" || return 1
  elif [[ -n "$publish" ]]; then
    # Publish a new file only if the name is still free. Some filesystems have
    # no hard links; an exclusive create is the next best thing there.
    ln "$publish" "$settings" 2>/dev/null ||
      (umask 077; set -C; cat "$publish" >"$settings") || return 1
  fi
  [[ -z "$report" ]] || printf '%s\n' "$report"
)

# Apply one jq edit to the private copy that edit_hook_settings publishes. Keep
# the temporary file writable, even if the original settings are read-only.
write_hook_settings() (
  local settings="$1" tmp mode
  shift
  tmp="$(mktemp "${settings%/*}/.settings.XXXXXX")" || return 1
  trap 'rm -f -- "$tmp"' EXIT
  cp -p "$settings" "$tmp" || return 1
  mode="$(hook_settings_mode "$tmp")" || return 1
  chmod u+w "$tmp" || return 1
  jq -e "$@" "$settings" >"$tmp" || return 1
  chmod "$mode" "$tmp" || return 1
  mv -f "$tmp" "$settings"
)

# remove_hook_entries <staged-settings> <space-separated events> <jq predicate> <label> [jq args...]
# Only the caller's fixed predicate is jq source. Pass commands and paths via
# --arg. Keep untouched groups (even empty ones) and skip the write on a no-op.
remove_hook_entries() {
  local settings="$1" events="$2" predicate="$3" label="$4" defs
  shift 4
  [[ -f "$settings" ]] || return 0
  defs="$LINKED_HOOK_JQ def ours: $predicate;"'
    def affected_group: type == "object" and (.hooks | type == "array" and any(.[]; ours));
    def affected_events:
      ($events | split(" ")[]) as $key
      | select(.hooks | type == "object" and
          (.[$key] | type == "array" and any(.[]; affected_group)))
      | $key;'
  # With -e only status 1 means the predicate was false. A failed read or
  # evaluation must stop the caller before it removes the corresponding files.
  jq -e --arg events "$events" "$@" "$defs"'any(affected_events; true)' "$settings" >/dev/null || {
    [[ $? == 1 ]] && return 0
    warning "Failed to inspect .claude/settings.json — left unchanged"
    return 1
  }

  if write_hook_settings "$settings" --arg events "$events" "$@" "$defs"'
    reduce affected_events as $key (.;
      .hooks[$key] |= map(
        if affected_group then
          .hooks |= map(select(ours | not)) | select(.hooks != [])
        else . end)
      | if .hooks[$key] == [] then del(.hooks[$key]) else . end)
    | if .hooks == {} then del(.hooks) else . end
  '; then
    success "Removed $label from .claude/settings.json"
  else
    warning "Failed to update .claude/settings.json — left unchanged"
    return 1
  fi
}

# ============================================================================
# GLOBAL INSTALL (repo#1554) — `install.sh --global` / `uninstall.sh --global`.
#
# Linked mode's user-level half. `--link` points ONE consumer repo at a channel
# through committed symlinks; `--global` points the current user's home
# directory at a channel, so the /repo commands are on offer in every workspace
# on the machine, configured or not. It links the same channel directory, so a
# channel upgrade (`install.sh --host --channel <name>`) reaches the user with
# nothing to re-run. It wires nothing else: no hooks, no settings.json, no
# CLAUDE.md block — those are per-repo surfaces and are never written into a
# home directory.
#
# Ownership. The installer records what it wrote in a machine-local receipt
# ($GLOBAL_RECEIPT_REL; paths under the home directory are stored relative to
# it). `uninstall.sh --global` removes a link only when it has the exact shape
# this installer writes — a symlink to <root>/repo/<channel>/<subdir> — removes
# the skills.json entry only when the receipt says the installer added it,
# prunes only directories the receipt says the installer created and only
# where they are empty, and never touches the link root.
# ============================================================================

GLOBAL_RECEIPT_REL=".config/repo-skills/global-install.json"
GLOBAL_MANIFEST_REL=".gemini/config/skills.json"
GLOBAL_RECEIPT_LAYOUT=1
GLOBAL_HOME=""                         # $HOME, physical
GLOBAL_RECEIPT=""                      # $GLOBAL_HOME/$GLOBAL_RECEIPT_REL
GLOBAL_RECEIPT_ROOT=""                 # receipt: the link root the links name
GLOBAL_RECEIPT_LINKS=""                # receipt: "<home-relative-link>TAB<target>" per line
GLOBAL_RECEIPT_CREATED=""              # receipt: home-relative directories the installer created
GLOBAL_RECEIPT_MANIFEST_CREATED=false  # receipt: the installer created skills.json
GLOBAL_RECEIPT_ENTRY_PATH=""           # receipt: the skills.json entry the installer added
GLOBAL_CREATED=""                      # this run: absolute directories the installer created

# Every user-level link of the global layout, flags aside:
# <home-relative-path>TAB<channel-subdirectory>TAB<surface>. What --global
# writes and what uninstall.sh --global looks for are both this list.
global_link_specs() {
  printf '.claude/commands/repo\tcommands/repo\tclaude\n'
  printf '.claude/skills/repo\tskills/repo\tclaude\n'
  printf '.gemini/config/skills/repo\tcodex-skills\tantigravity\n'
  printf '.codex/skills/repo\tcodex-skills\tcodex\n'
  printf '.agents/skills/repo\tcodex-skills\tcodex\n'
}

# global_spec_sub <home-relative-path> — the channel subdirectory that path
# links to in the layout, or nothing for a path the layout does not know.
global_spec_sub() {
  local rel sub surface
  while IFS=$'\t' read -r rel sub surface; do
    if [[ "$rel" == "$1" ]]; then printf '%s\n' "$sub"; return 0; fi
  done < <(global_link_specs)
  return 1
}

# global_link_channel_home <absolute-link> <channel-subdirectory> — the
# <root>/repo/<channel> directory a user-level link points at, when it has the
# shape this installer writes. Lexical on purpose, like
# linked_surface_channel: an unmounted channel still belongs to us, and a link
# to anywhere else belongs to whoever made it.
global_link_channel_home() {
  local dest dir channel tool_dir
  [[ -L "$1" ]] || return 1
  dest="$(readlink "$1")" || return 1
  [[ "$dest" == /* && "$dest" == */"$2" ]] || return 1
  dir="${dest%/"$2"}"
  channel="${dir##*/}"
  tool_dir="${dir%/*}"
  [[ "$dir" != "$dest" && "$tool_dir" == */repo && "$channel" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$channel" != versions ]] || return 1
  printf '%s\n' "$dir"
}

# global_json_read_object <file> — the one JSON object a config file holds.
# Fails for anything else, an empty file included.
global_json_read_object() {
  [[ -f "$1" && ! -L "$1" ]] || return 1
  jq -e -cs 'select(length == 1 and (.[0] | type == "object")) | .[0]' "$1" 2>/dev/null
}

# global_home_rel_ok <home-relative-path> — names something inside the home
# directory: not absolute, and no ".." to walk out of it.
global_home_rel_ok() {
  [[ -n "$1" && "$1" != /* && "$1" != *..* ]]
}

# global_missing_dirs <absolute-dir> — the ancestors of <dir> that do not exist
# yet, outermost first, up to (not including) $GLOBAL_HOME.
global_missing_dirs() {
  local p="$1" missing="" d
  while [[ ! -d "$p" && "$p" == "$GLOBAL_HOME"/* ]]; do
    missing="$p"$'\n'"$missing"
    p="${p%/*}"
  done
  printf '%s' "$missing"
}

# global_mkdir_p <absolute-dir> — mkdir -p, recording in GLOBAL_CREATED every
# component this call creates: the receipt's "created_dirs", which
# uninstall.sh --global prunes only where they are empty. A dry run records
# the same directories and creates none.
global_mkdir_p() {
  local missing d
  missing="$(global_missing_dirs "$1")"
  if [[ -z "$missing" ]]; then return 0; fi
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    GLOBAL_CREATED+="$d"$'\n'
  done <<<"$missing"
  if [[ "$GLOBAL_DRY_RUN" == true ]]; then return 0; fi
  mkdir -p -- "$1" || error "could not create $1"
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    info "Created directory $d"
  done <<<"$missing"
  return 0
}

# global_receipt_load — read the receipt into the GLOBAL_RECEIPT_* variables. A
# missing receipt is the normal first-run state; one that is present but is
# not a regular file holding a Repo Skills receipt is reported and then read
# as absent.
global_receipt_load() {
  local raw line path target
  GLOBAL_RECEIPT_ROOT=""
  GLOBAL_RECEIPT_LINKS=""
  GLOBAL_RECEIPT_CREATED=""
  GLOBAL_RECEIPT_MANIFEST_CREATED=false
  GLOBAL_RECEIPT_ENTRY_PATH=""
  if [[ ! -e "$GLOBAL_RECEIPT" && ! -L "$GLOBAL_RECEIPT" ]]; then return 0; fi
  if ! raw="$(global_json_read_object "$GLOBAL_RECEIPT")" \
     || ! jq -e '.mode == "global"' >/dev/null 2>&1 <<<"$raw"; then
    warning "Ignoring $GLOBAL_RECEIPT: expected a regular file holding one Repo Skills global receipt"
    return 0
  fi
  GLOBAL_RECEIPT_ROOT="$(jq -r 'if (.link_root? | type) == "string" then .link_root else "" end' <<<"$raw")"
  while IFS=$'\t' read -r path target; do
    if global_home_rel_ok "$path" && [[ -n "$target" && "$target" == /* ]]; then
      GLOBAL_RECEIPT_LINKS+="$path"$'\t'"$target"$'\n'
    fi
  done < <(jq -r '.links[]? | select(type == "object" and ((.path? | type) == "string") and ((.target? | type) == "string")) | [.path, .target] | @tsv' <<<"$raw")
  while IFS= read -r line; do
    if global_home_rel_ok "$line"; then GLOBAL_RECEIPT_CREATED+="$line"$'\n'; fi
  done < <(jq -r '.created_dirs[]? | select(type == "string")' <<<"$raw")
  if [[ "$(jq -r '.manifest_created // false' <<<"$raw")" == true ]]; then
    GLOBAL_RECEIPT_MANIFEST_CREATED=true
  fi
  GLOBAL_RECEIPT_ENTRY_PATH="$(jq -r 'if (.manifest_entry_path? | type) == "string" then .manifest_entry_path else "" end' <<<"$raw")"
  return 0
}

# global_receipt_created_now — the receipt's "created_dirs": what an earlier
# run recorded and still exists as a real directory, plus what this run created.
global_receipt_created_now() {
  local d
  {
    while IFS= read -r d; do
      [[ -n "$d" ]] || continue
      if [[ -d "$GLOBAL_HOME/$d" && ! -L "$GLOBAL_HOME/$d" ]]; then printf '%s\n' "$d"; fi
    done <<<"$GLOBAL_RECEIPT_CREATED"
    while IFS= read -r d; do
      [[ -n "$d" ]] || continue
      if [[ "$d" == "$GLOBAL_HOME"/* ]]; then printf '%s\n' "${d#"$GLOBAL_HOME"/}"; fi
    done <<<"$GLOBAL_CREATED"
  } | LC_ALL=C sort -u
  return 0
}

# global_links_now — the user-level links on disk that are this installer's,
# as the receipt lists them: "<home-relative-link>TAB<target>" per line.
global_links_now() {
  local rel sub surface p
  while IFS=$'\t' read -r rel sub surface; do
    p="$GLOBAL_HOME/$rel"
    if global_link_channel_home "$p" "$sub" >/dev/null; then
      printf '%s\t%s\n' "$rel" "$(readlink "$p")"
    fi
  done < <(global_link_specs)
  return 0
}

# global_receipt_json — the receipt describing the state on disk right now.
global_receipt_json() {
  local links dirs
  links="$(global_links_now | jq -Rn '[inputs | select(length > 0) | split("\t") | {path: .[0], target: .[1]}]')" \
    || error "could not list the user-level links for the install receipt"
  dirs="$(global_receipt_created_now | jq -Rn '[inputs | select(length > 0)]')" \
    || error "could not list the directories for the install receipt"
  jq -cn --arg root "$GLOBAL_LINK_ROOT" --arg channel "$GLOBAL_CHANNEL" --arg ver "$VERSION" \
    --argjson layout "$GLOBAL_RECEIPT_LAYOUT" --argjson links "$links" --argjson dirs "$dirs" \
    --arg manifest "$GLOBAL_MANIFEST_REL" --argjson created "$GLOBAL_RECEIPT_MANIFEST_CREATED" \
    --arg entry "$GLOBAL_ENTRY_PATH" '
      {mode: "global", layout_version: $layout, installer_version: $ver,
       link_root: $root, channel: $channel, links: $links, created_dirs: $dirs,
       manifest: $manifest, manifest_created: $created}
      + (if $entry == "" then {} else {manifest_entry_path: $entry} end)'
}

# global_receipt_save — write the receipt from the state on disk; a no-op when
# it would not change.
global_receipt_save() {
  local new old dir tmp
  new="$(global_receipt_json)"
  old="$(jq -c . "$GLOBAL_RECEIPT" 2>/dev/null || true)"
  if [[ -n "$old" && "$old" == "$new" ]]; then
    info "$GLOBAL_RECEIPT unchanged"
    return 0
  fi
  dir="$(dirname "$GLOBAL_RECEIPT")"
  global_mkdir_p "$dir"
  new="$(global_receipt_json)"
  tmp="$dir/.global-install.json.$$"
  if ! (set -C; : >"$tmp"); then
    error "could not stage the install receipt at $tmp"
  fi
  if ! jq . <<<"$new" >"$tmp"; then
    rm -f -- "$tmp"
    error "could not write the install receipt $GLOBAL_RECEIPT"
  fi
  if ! mv -f -- "$tmp" "$GLOBAL_RECEIPT"; then
    rm -f -- "$tmp"
    error "could not publish the install receipt $GLOBAL_RECEIPT"
  fi
  success "Wrote $GLOBAL_RECEIPT (the ownership receipt uninstall.sh --global reads)"
  return 0
}

# global_manifest_updated <current-object> <owned-entry-path> <wanted-entry-path>
# The object the Antigravity skills manifest should hold (compact). The entry
# the installer owns at <owned-entry-path> is dropped unless it is the wanted
# one, and <wanted-entry-path> is registered — excluding the channel's
# reference guides, which are documents, not skills — when no entry with that
# path is there already. An "entries" list that ends up empty goes with its key.
global_manifest_updated() {
  # Not "${1:-{\}}": bash 3.2 keeps the backslash, which is not JSON.
  local current="${1:-}"
  [[ -n "$current" ]] || current='{}'
  jq -c --arg owned "$2" --arg wanted "$3" '
    . as $obj
    | (if has("entries") then .entries else [] end) as $e
    | (if $owned != "" and $owned != $wanted
       then $e | map(select((type == "object" and .path == $owned) | not))
       else $e end)
    | (if $wanted != "" and (($e | any(.[]?; type == "object" and .path == $wanted)) | not)
       then . + [{path: $wanted, exclude: ["references"]}]
       else . end)
    as $out
    | $obj
    | if ($out | length) > 0 then .entries = $out else del(.entries) end
  ' <<<"$current"
}

# global_manifest_entry_owned — true when the manifest's wanted entry is one
# the installer added: a new entry, or the one the receipt already names.
global_manifest_entry_owned() {  # <current-object> <owned-entry-path> <wanted-entry-path>
  local have current="${1:-}"
  [[ -n "$current" ]] || current='{}'
  have="$(jq -r --arg p "$3" 'if $p == "" then "false"
    else any((.entries // [])[]?; type == "object" and .path == $p) end' <<<"$current")"
  if [[ -n "$3" && ( "$have" != true || "$2" == "$3" ) ]]; then return 0; fi
  return 1
}

# global_write_manifest <file> <compact-object> <existed:true|false> — publish
# an updated manifest beside its destination and rename it into place, keeping
# the mode of a file that was already there.
global_write_manifest() {
  local f="$1" object="$2" existed="$3" dir tmp mode
  dir="${f%/*}"
  global_mkdir_p "$dir"
  tmp="$dir/.skills.json.$$"
  if ! (set -C; : >"$tmp"); then
    error "could not stage an update to $f"
  fi
  if ! jq . <<<"$object" >"$tmp"; then
    rm -f -- "$tmp"
    error "could not write $f — left unchanged"
  fi
  if [[ "$existed" == true ]]; then
    mode="$(stat -c '%a' "$f" 2>/dev/null || stat -f '%Lp' "$f")" \
      || { rm -f -- "$tmp"; error "could not read the mode of $f — left unchanged"; }
  else
    mode="$(printf '%o' "$(( 0666 & ~0$(umask) ))")"
  fi
  if ! chmod "$mode" "$tmp" || ! mv -f -- "$tmp" "$f"; then
    rm -f -- "$tmp"
    error "could not update $f — left unchanged"
  fi
  return 0
}

# --- install side (`install.sh --global`) -------------------------------------

GLOBAL_DRY_RUN=false
GLOBAL_LINK_ROOT=""            # resolved link root
GLOBAL_CHANNEL=""              # channel name
GLOBAL_CHANNEL_HOME=""         # <link-root>/repo/<channel>
GLOBAL_PLAN=""                 # "<action>TAB<absolute-path>TAB<target>TAB<note>" per line
GLOBAL_FOREIGN=""              # "<absolute-path>TAB<description>" per line
GLOBAL_NOTES=""                # one line per skipped surface
GLOBAL_MANIFEST_CURRENT=""     # the manifest as it is (compact), "" when absent
GLOBAL_MANIFEST_EXISTS=false   # the manifest file is there
GLOBAL_MANIFEST_UPDATED=""     # what it should be (compact)
GLOBAL_ENTRY_PATH=""           # the skills.json entry this run leaves owned

# global_manifest_current <file> — the Antigravity skills manifest as it is
# (compact), "" when absent. A manifest that exists but cannot be merged into
# safely stops the run before anything is written: it is the user's file.
global_manifest_current() {
  local f="$1"
  GLOBAL_MANIFEST_CURRENT=""
  GLOBAL_MANIFEST_EXISTS=false
  if [[ ! -e "$f" && ! -L "$f" ]]; then return 0; fi
  GLOBAL_MANIFEST_EXISTS=true
  if [[ -L "$f" ]]; then
    error "$f is a symlink (to '$(readlink "$f")'); edit it by hand to register the channel, or replace it with a regular file. Nothing was written"
  fi
  if [[ ! -f "$f" ]]; then
    error "$f is not a regular file. Nothing was written"
  fi
  if ! GLOBAL_MANIFEST_CURRENT="$(global_json_read_object "$f")"; then
    error "$f does not hold one JSON object. Fix it or move it aside, then re-run; nothing was written"
  fi
  if ! jq -e 'select((has("entries") | not) or (.entries | type == "array"))' >/dev/null 2>&1 <<<"$GLOBAL_MANIFEST_CURRENT"; then
    error "$f: \"entries\" must be an array. Fix it or move it aside, then re-run; nothing was written"
  fi
  return 0
}

# global_check_parent <absolute-path> — every existing ancestor of a link this
# run would create must be a directory.
global_check_parent() {
  local p="${1%/*}"
  while [[ "$p" == "$GLOBAL_HOME"/* ]]; do
    if [[ -e "$p" && ! -d "$p" ]]; then
      error "cannot create $1: $p exists and is not a directory. Move it aside and re-run; nothing was written"
    fi
    p="${p%/*}"
  done
  return 0
}

# global_scan — classify every user-level link before anything is written:
# create, unchanged, relink, remove (a surface switched off on this run) or
# skipped. Anything else at a path this run would link is foreign: the run
# stops, naming each, before anything is written.
global_scan() {
  local rel sub surface p wanted chan_home kind foreign=""
  while IFS=$'\t' read -r rel sub surface; do
    p="$GLOBAL_HOME/$rel"
    wanted=true
    case "$surface" in
      claude)
        if [[ "$CLAUDE" != true ]]; then wanted=false; fi ;;
      codex)
        if [[ "$CODEX" != true ]]; then
          wanted=false
        elif [[ "$rel" == .codex/* ]]; then
          if [[ ! -e "$GLOBAL_HOME/.codex/skills" ]]; then
            if [[ "$CODEX_OPT_IN" != true ]]; then
              wanted=skip
              GLOBAL_NOTES+="  skipped ~/$rel: ~/.codex/skills does not exist (pass --codex to create it)"$'\n'
            fi
          elif [[ ! -d "$GLOBAL_HOME/.codex/skills" ]]; then
            wanted=skip
            GLOBAL_NOTES+="  skipped ~/$rel: ~/.codex/skills is not a directory"$'\n'
          fi
        elif [[ ! -d "$GLOBAL_HOME/.agents/skills" ]]; then
          wanted=skip
          if [[ -e "$GLOBAL_HOME/.agents/skills" ]]; then
            GLOBAL_NOTES+="  skipped ~/$rel: ~/.agents/skills is not a directory"$'\n'
          else
            GLOBAL_NOTES+="  skipped ~/$rel: ~/.agents/skills does not exist"$'\n'
          fi
        fi ;;
    esac
    if [[ "$wanted" == skip ]]; then continue; fi
    if [[ -L "$p" ]]; then
      if ! chan_home="$(global_link_channel_home "$p" "$sub")"; then
        if [[ "$wanted" == true ]]; then
          GLOBAL_FOREIGN+="$p"$'\t'"a symlink to '$(readlink "$p")'"$'\n'
        fi
        continue
      fi
      if [[ "$wanted" == false ]]; then
        GLOBAL_PLAN+="remove"$'\t'"$p"$'\t'"$chan_home/$sub"$'\t'"$surface"$'\n'
      elif [[ "$chan_home" == "$GLOBAL_CHANNEL_HOME" ]]; then
        GLOBAL_PLAN+="unchanged"$'\t'"$p"$'\t'"$chan_home/$sub"$'\t'""$'\n'
      else
        GLOBAL_PLAN+="relink"$'\t'"$p"$'\t'"$GLOBAL_CHANNEL_HOME/$sub"$'\t'"$chan_home/$sub"$'\n'
      fi
      continue
    fi
    if [[ -e "$p" ]]; then
      if [[ "$wanted" == true ]]; then
        if [[ -d "$p" ]]; then kind="a directory"; else kind="a file"; fi
        GLOBAL_FOREIGN+="$p"$'\t'"$kind"$'\n'
      fi
      continue
    fi
    if [[ "$wanted" == true ]]; then
      global_check_parent "$p"
      GLOBAL_PLAN+="create"$'\t'"$p"$'\t'"$GLOBAL_CHANNEL_HOME/$sub"$'\t'""$'\n'
    fi
  done < <(global_link_specs)
  if [[ -n "$GLOBAL_FOREIGN" ]]; then
    while IFS=$'\t' read -r p kind; do
      [[ -n "$p" ]] || continue
      foreign+="${foreign:+$'\n'}  $p — $kind"
    done <<<"$GLOBAL_FOREIGN"
    error "Refusing to replace what install.sh --global did not write. Nothing was written. Move these aside (or switch that surface off with --no-claude / --no-codex) and re-run:
$foreign"
  fi
  return 0
}

# global_plan_text — what a run writes, one line per action. The dry run prints
# it and exits; the real run applies the same plan.
global_plan_text() {
  local action p target note manifest entry dirs="" d
  manifest="$GLOBAL_HOME/$GLOBAL_MANIFEST_REL"
  entry="$GLOBAL_CHANNEL_HOME/codex-skills"
  while IFS=$'\t' read -r action p target note; do
    [[ -n "$action" ]] || continue
    case "$action" in
      create)    echo "  $p -> $target  (new)" ;;
      unchanged) echo "  $p -> $target  (unchanged)" ;;
      relink)    echo "  $p -> $target  (now points at $note)" ;;
      remove)    echo "  $p  (remove: $note off on this run)" ;;
    esac
    if [[ "$action" == create ]]; then global_mkdir_p "${p%/*}"; fi
  done <<<"$GLOBAL_PLAN"
  if [[ "$GLOBAL_MANIFEST_UPDATED" == "$GLOBAL_MANIFEST_CURRENT" ]]; then
    echo "  $manifest  (unchanged)"
  elif [[ -n "$GLOBAL_RECEIPT_ENTRY_PATH" && "$GLOBAL_RECEIPT_ENTRY_PATH" != "$entry" ]]; then
    echo "  $manifest  (replace the entry for $GLOBAL_RECEIPT_ENTRY_PATH with $entry)"
  else
    echo "  $manifest  (register $entry under \"entries\" for Antigravity discovery)"
    global_mkdir_p "${manifest%/*}"
  fi
  echo "  $GLOBAL_RECEIPT  (ownership receipt)"
  global_mkdir_p "${GLOBAL_RECEIPT%/*}"
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    dirs="${dirs:+$dirs, }${d#"$GLOBAL_HOME"/}"
  done < <(global_receipt_created_now)
  if [[ -n "$dirs" ]]; then echo "  new directories: $dirs"; fi
  printf '%s' "$GLOBAL_NOTES"
  return 0
}

# global_apply — write the plan: the links, then the manifest entry, then the
# receipt that names everything the installer owns.
global_apply() {
  local action p target note manifest
  while IFS=$'\t' read -r action p target note; do
    [[ -n "$action" ]] || continue
    case "$action" in
      create|relink)
        global_mkdir_p "${p%/*}"
        if [[ -L "$p" ]]; then rm -f -- "$p" || error "could not replace the link $p"; fi
        ln -s "$target" "$p" || error "could not create the symlink $p"
        if [[ "$action" == create ]]; then
          success "Linked $p -> $target"
        else
          success "Relinked $p -> $target (was $note)"
        fi ;;
      unchanged) info "Unchanged $p -> $target" ;;
      remove)    rm -f -- "$p" || error "could not remove $p"
                 info "Removed $p ($note off on this run)" ;;
    esac
  done <<<"$GLOBAL_PLAN"
  manifest="$GLOBAL_HOME/$GLOBAL_MANIFEST_REL"
  if [[ "$GLOBAL_MANIFEST_UPDATED" != "$GLOBAL_MANIFEST_CURRENT" ]]; then
    global_write_manifest "$manifest" "$GLOBAL_MANIFEST_UPDATED" "$GLOBAL_MANIFEST_EXISTS"
    success "Registered $GLOBAL_CHANNEL_HOME/codex-skills in $manifest (Antigravity discovers repo and every repo-<command> skill there)"
  else
    info "Unchanged $manifest"
  fi
  global_receipt_save
  return 0
}

# global_mode — `install.sh --global [--link[=<channel>]] [--root <dir>]
# [--no-claude] [--no-codex] [--codex] [--dry-run] [-y]`. Validates everything
# and classifies every path before the first write, so a refusal leaves $HOME
# exactly as it was.
global_mode() {
  local manifest channel_layout layout_marker sub ch_version
  if [[ -n "$TARGET" ]]; then
    error "--global takes no consumer argument (got '$TARGET'): it links the current user's home directory to a channel and writes nothing into any repository. To link one consumer repo, run: install.sh --link '$TARGET'"
  fi
  if [[ "$HOST" == true ]]; then
    error "--host and --global are separate invocations: --host once per machine, --global once per user"
  fi
  if [[ "$DEV" == true ]]; then
    error "--global cannot be combined with --dev: a global install links a channel of the link root, and a source clone has no codex-skills/ tree to link (it is rendered only into a hosted version tree). Host this checkout first, then link to it: install.sh --host --root <dir> --channel <name> && install.sh --global --root <dir> --link=<name>"
  fi
  if [[ -n "$SKILLS_FILTER" ]]; then
    error "--global cannot be combined with --skills= (a linked channel carries the whole payload; a per-consumer command subset is a copy-mode option)"
  fi
  if [[ "$SHELL_WRAPPER" == true ]]; then
    error "--global cannot be combined with --shell-wrapper (the shell wrapper is a copy-mode opt-in)"
  fi
  if [[ "$NO_GUARD" == true || "$GUARD_ENGINE_BIN" == true ]]; then
    error "--global wires no hooks, so it takes neither --no-guard nor --guard-engine=rust (the guard stays a per-repository choice: install.sh [--no-guard] <repo>)"
  fi
  if [[ -z "${HOME:-}" || ! -d "$HOME" ]]; then
    error "--global installs into the current user's home directory and \$HOME is unset or not a directory"
  fi
  command -v jq >/dev/null 2>&1 || error "--global needs jq (it merges skills.json and writes the ownership receipt)"
  if [[ -z "$LINK_CHANNEL" ]]; then LINK_CHANNEL="stable"; fi
  host_validate_channel_name "$LINK_CHANNEL"
  linked_resolve_root
  GLOBAL_LINK_ROOT="$LINK_ROOT"
  GLOBAL_CHANNEL="$LINK_CHANNEL"
  GLOBAL_CHANNEL_HOME="$(linked_channel_dir "$LINK_ROOT" "$LINK_CHANNEL")"
  if [[ ! -f "$GLOBAL_CHANNEL_HOME/VERSION" ]]; then
    error "channel '$LINK_CHANNEL' is not installed in link root $LINK_ROOT (expected $GLOBAL_CHANNEL_HOME/VERSION). Nothing was written.
  Host-install it on this machine first: install.sh --host --root $(printf %q "$LINK_ROOT") --channel $LINK_CHANNEL"
  fi
  ch_version="$(tr -d '[:space:]' <"$GLOBAL_CHANNEL_HOME/VERSION")"
  layout_marker="$GLOBAL_CHANNEL_HOME/layout_version"
  if [[ ! -r "$layout_marker" ]] || ! channel_layout="$(cat "$layout_marker")" || [[ -z "$channel_layout" ]]; then
    error "channel '$LINK_CHANNEL' needs a readable, nonempty $layout_marker (expected layout $REPO_SKILLS_LINKED_LAYOUT_VERSION). Nothing was written. Re-host the channel from a complete release: install.sh --host --root $(printf %q "$LINK_ROOT") --channel $LINK_CHANNEL"
  fi
  if [[ "$channel_layout" != "$REPO_SKILLS_LINKED_LAYOUT_VERSION" ]]; then
    error "channel '$LINK_CHANNEL' at $layout_marker is linked-layout $channel_layout, but this installer (v$VERSION) writes layout $REPO_SKILLS_LINKED_LAYOUT_VERSION; nothing was changed. Link with an installer release that writes layout $channel_layout, or re-host the channel from this source: install.sh --host --root $(printf %q "$LINK_ROOT") --channel $LINK_CHANNEL"
  fi
  for sub in commands/repo skills/repo codex-skills; do
    if [[ ! -d "$GLOBAL_CHANNEL_HOME/$sub" ]]; then
      error "channel '$LINK_CHANNEL' at $GLOBAL_CHANNEL_HOME has no $sub/ directory; nothing was written. Re-host it from a complete release: install.sh --host --root $(printf %q "$LINK_ROOT") --channel $LINK_CHANNEL"
    fi
  done
  GLOBAL_HOME="$(cd "$HOME" && pwd -P)" || error "cannot enter $HOME"
  GLOBAL_RECEIPT="$GLOBAL_HOME/$GLOBAL_RECEIPT_REL"
  global_receipt_load
  global_scan
  manifest="$GLOBAL_HOME/$GLOBAL_MANIFEST_REL"
  global_manifest_current "$manifest"
  # A manifest this run creates is the installer's to remove again; one that
  # was there is the user's, whatever it ends up holding.
  if [[ "$GLOBAL_MANIFEST_EXISTS" != true ]]; then GLOBAL_RECEIPT_MANIFEST_CREATED=true; fi
  GLOBAL_MANIFEST_UPDATED="$(global_manifest_updated "$GLOBAL_MANIFEST_CURRENT" "$GLOBAL_RECEIPT_ENTRY_PATH" "$GLOBAL_CHANNEL_HOME/codex-skills")" \
    || error "could not compute the updated $manifest; nothing was written"
  if global_manifest_entry_owned "$GLOBAL_MANIFEST_CURRENT" "$GLOBAL_RECEIPT_ENTRY_PATH" "$GLOBAL_CHANNEL_HOME/codex-skills"; then
    GLOBAL_ENTRY_PATH="$GLOBAL_CHANNEL_HOME/codex-skills"
  fi

  echo ""
  if [[ "$DRY_RUN" == true ]]; then
    info "Repo Skills v$VERSION global mode → $GLOBAL_HOME (dry run; nothing is written)"
  else
    info "Repo Skills v$VERSION global mode → $GLOBAL_HOME"
  fi
  info "Link root: $GLOBAL_LINK_ROOT   channel: $GLOBAL_CHANNEL (VERSION $ch_version)"
  if [[ "$CLAUDE" != true ]]; then info "Claude Code links: skipped (--no-claude)"; fi
  if [[ "$CODEX" != true ]]; then info "Codex CLI links: skipped (--no-codex)"; fi
  echo ""
  # The plan is listed from the same walk the apply step makes, with directory
  # creation held back, so a dry run and the preview before the confirm write
  # nothing (C4) and cannot drift from what is then applied.
  GLOBAL_DRY_RUN=true
  if [[ "$DRY_RUN" == true ]]; then echo "Would write:"; else echo "Will write:"; fi
  global_plan_text
  if [[ "$DRY_RUN" == true ]]; then exit 0; fi
  GLOBAL_DRY_RUN=false
  echo ""
  confirm "Proceed? [Y/n] " Y || { info "Installation cancelled"; exit 0; }
  global_apply
  echo ""
  success "Repo Skills global: $GLOBAL_HOME -> $GLOBAL_LINK_ROOT/repo/$GLOBAL_CHANNEL (v$ch_version). Remove with: uninstall.sh --global"
  echo ""
  if [[ "$CLAUDE" == true ]]; then
    info "Precedence in Claude Code: the user-level skill $GLOBAL_HOME/.claude/skills/repo overrides a repository's own .claude/skills/repo, and a skill overrides a .claude/commands/ file of the same name — so this install outranks a repo-pinned or --dev install in every workspace. Pass --no-claude where the repository must win."
  fi
  info "Repo-relative paths: commands that read .claude/skills/repo/scripts, .claude/skills/repo/references or .agents/skills/repo/references of the current repository do not find them in a workspace without a Repo Skills install (README, \"Global install\")."
  info "No hooks are wired: the destructive-command guard and the session-start handoff hook stay per-repository."
  exit 0
}

# --- uninstall side (`uninstall.sh --global`) ---------------------------------

# global_uninstall — remove the user-level install from $HOME. Prints the plan,
# asks unless -y, then removes exactly what it listed and never touches the
# link root.
global_uninstall() {
  local rel sub surface p target recorded chan_home manifest current updated path
  local reply dir removed=0 remove_links="" leave="" remove_dirs=""
  local do_manifest=false remove_manifest=false slashes max=0
  command -v jq >/dev/null 2>&1 || error "uninstall.sh --global needs jq (it reads the install receipt and skills.json)"
  if [[ -z "${HOME:-}" || ! -d "$HOME" ]]; then
    error "uninstall.sh --global removes the install from the current user's home directory and \$HOME is unset or not a directory"
  fi
  GLOBAL_HOME="$(cd "$HOME" && pwd -P)" || error "cannot enter $HOME"
  GLOBAL_RECEIPT="$GLOBAL_HOME/$GLOBAL_RECEIPT_REL"
  manifest="$GLOBAL_HOME/$GLOBAL_MANIFEST_REL"
  global_receipt_load

  # Links: every path of the layout that is ours, whatever the receipt says
  # (a receipt removed by hand must not strand a link), plus any other path the
  # receipt records that still points where the installer put it.
  while IFS=$'\t' read -r rel sub surface; do
    p="$GLOBAL_HOME/$rel"
    if chan_home="$(global_link_channel_home "$p" "$sub")"; then
      remove_links+="$p"$'\t'"$(readlink "$p")"$'\n'
    elif [[ -e "$p" || -L "$p" ]]; then
      leave+="  $p"$'\n'
    fi
  done < <(global_link_specs)
  while IFS=$'\t' read -r rel recorded; do
    [[ -n "$rel" ]] || continue
    if global_spec_sub "$rel" >/dev/null; then continue; fi
    p="$GLOBAL_HOME/$rel"
    if [[ -L "$p" && "$(readlink "$p" 2>/dev/null)" == "$recorded" ]]; then
      remove_links+="$p"$'\t'"$recorded"$'\n'
    elif [[ -e "$p" || -L "$p" ]]; then
      leave+="  $p"$'\n'
    fi
  done <<<"$GLOBAL_RECEIPT_LINKS"

  # The skills.json entry: removed only when the receipt says the installer
  # added it. An entry that merely looks like ours is named and left alone.
  if [[ -n "$GLOBAL_RECEIPT_ENTRY_PATH" ]]; then
    if [[ ! -e "$manifest" && ! -L "$manifest" ]]; then
      :
    elif [[ -L "$manifest" || ! -f "$manifest" ]]; then
      leave+="  $manifest (a symlink or not a regular file; remove the entry for $GLOBAL_RECEIPT_ENTRY_PATH by hand)"$'\n'
    elif ! current="$(global_json_read_object "$manifest")" \
         || ! jq -e 'select((has("entries") | not) or (.entries | type == "array"))' >/dev/null 2>&1 <<<"$current"; then
      leave+="  $manifest (not one JSON object with an \"entries\" array; remove the entry for $GLOBAL_RECEIPT_ENTRY_PATH by hand)"$'\n'
    else
      updated="$(global_manifest_updated "$current" "$GLOBAL_RECEIPT_ENTRY_PATH" "")" \
        || error "could not compute $manifest without the Repo Skills entry; nothing was removed"
      if [[ "$updated" != "$current" ]]; then
        do_manifest=true
        if [[ "$updated" == "{}" && "$GLOBAL_RECEIPT_MANIFEST_CREATED" == true ]]; then
          remove_manifest=true
        fi
      fi
    fi
  elif [[ -f "$manifest" && ! -L "$manifest" ]] && current="$(global_json_read_object "$manifest")"; then
    while IFS= read -r path; do
      [[ -n "$path" ]] || continue
      leave+="  $manifest entry {\"path\": \"$path\"} (not recorded as added by install.sh --global)"$'\n'
    done < <(jq -r '(.entries // [])[]? | select(type == "object" and ((.path? | type) == "string")) | .path
                | select(test("^/.*/repo/[^/]+/(commands/repo|skills/repo|codex-skills)$"))' <<<"$current")
  fi

  # Directories the installer created, pruned only where they are empty.
  while IFS= read -r dir; do
    [[ -n "$dir" ]] || continue
    if [[ -d "$GLOBAL_HOME/$dir" && ! -L "$GLOBAL_HOME/$dir" ]]; then remove_dirs+="$dir"$'\n'; fi
  done <<<"$GLOBAL_RECEIPT_CREATED"

  if [[ -z "$remove_links" && "$do_manifest" != true \
        && ! ( -e "$GLOBAL_RECEIPT" || -L "$GLOBAL_RECEIPT" ) ]]; then
    info "No global Repo Skills install found under $GLOBAL_HOME"
    exit 0
  fi

  echo "Will remove from $GLOBAL_HOME:"
  while IFS=$'\t' read -r p target; do
    [[ -n "$p" ]] || continue
    echo "  $p (symlink -> $target)"
  done <<<"$remove_links"
  if [[ "$remove_manifest" == true ]]; then
    echo "  $manifest (created by install.sh --global and empty without the Repo Skills entry)"
  elif [[ "$do_manifest" == true ]]; then
    echo "  $manifest: the entry for $GLOBAL_RECEIPT_ENTRY_PATH (other entries and fields stay)"
  fi
  if [[ -n "$remove_dirs" ]]; then
    echo "  the directories install.sh --global created, where they are empty:"
    while IFS= read -r dir; do
      [[ -n "$dir" ]] || continue
      echo "    $GLOBAL_HOME/$dir"
    done <<<"$remove_dirs"
  fi
  if [[ -e "$GLOBAL_RECEIPT" || -L "$GLOBAL_RECEIPT" ]]; then
    echo "  $GLOBAL_RECEIPT (the ownership receipt)"
  fi
  if [[ -n "$leave" ]]; then
    echo "Will NOT remove (not written by install.sh --global):"
    printf '%s' "$leave"
  fi
  echo "Will NOT touch the link root${GLOBAL_RECEIPT_ROOT:+ $GLOBAL_RECEIPT_ROOT} (shared by every consumer; prune it with: install.sh --host --root <root> --prune)"

  if [[ "$YES" != true ]]; then
    read -r -p "Proceed? [y/N] " reply || reply=""
    if [[ ! "$reply" =~ ^[Yy] ]]; then info "Uninstall cancelled"; exit 0; fi
  fi

  while IFS=$'\t' read -r p target; do
    [[ -n "$p" ]] || continue
    rm -f -- "$p" || error "could not remove $p"
    success "Removed $p"
    removed=$((removed + 1))
  done <<<"$remove_links"
  if [[ "$remove_manifest" == true ]]; then
    rm -f -- "$manifest" || error "could not remove $manifest"
    success "Removed $manifest"
  elif [[ "$do_manifest" == true ]]; then
    global_write_manifest "$manifest" "$updated" true
    success "Removed the Repo Skills entry from $manifest"
  fi
  if [[ -e "$GLOBAL_RECEIPT" || -L "$GLOBAL_RECEIPT" ]]; then
    rm -f -- "$GLOBAL_RECEIPT" || error "could not remove $GLOBAL_RECEIPT"
    info "Removed $GLOBAL_RECEIPT"
  fi
  while IFS= read -r dir; do
    [[ -n "$dir" ]] || continue
    slashes="${dir//[^\/]/}"
    if (( ${#slashes} > max )); then max=${#slashes}; fi
  done <<<"$remove_dirs"
  while (( max >= 0 )); do
    while IFS= read -r dir; do
      [[ -n "$dir" ]] || continue
      slashes="${dir//[^\/]/}"
      if (( ${#slashes} == max )); then
        if rmdir "$GLOBAL_HOME/$dir" 2>/dev/null; then info "Removed the empty directory $GLOBAL_HOME/$dir"; fi
      fi
    done <<<"$remove_dirs"
    max=$((max - 1))
  done

  echo ""
  if [[ "$removed" -gt 0 || "$do_manifest" == true ]]; then
    success "Repo Skills global install removed from $GLOBAL_HOME"
  else
    success "Nothing of the Repo Skills global install was left under $GLOBAL_HOME; removed its record"
  fi
  if [[ -n "$leave" ]]; then
    warning "Left in place (yours, or not recognisable as installer-owned):"
    printf '%s' "$leave" | while IFS= read -r path; do warning "$path"; done
  fi
  exit 0
}
