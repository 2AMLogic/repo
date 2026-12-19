#!/usr/bin/env bash
# Consumer paths and hook ownership shared by the installer and uninstaller.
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
# stays owned by its author.
LINKED_HOOK_JQ='def linked_dispatch($l):
  (.command // "") as $cmd | "; if [ -x \"$d\" ]; then exec \"$d\" " as $invoke |
  ($l != "" and ($cmd | (startswith("d=" + ($l | @sh) + $invoke) or
                          startswith("d=\"" + $l + "\"" + $invoke))));
  def is_ours($c; $l): ((.command // "") == $c or (.command // "") == ("\"" + $c + "\"") or linked_dispatch($l));
  def is_ours($c): is_ours($c; ""); '
