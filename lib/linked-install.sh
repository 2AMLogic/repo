#!/usr/bin/env bash
# Consumer paths and hook ownership shared by the installer and uninstaller.
linked_link_specs() {
  printf '.claude/commands/repo\tcommands/repo\n'
  printf '.claude/skills/repo\tskills/repo\n'
  printf '%s\tcodex-skills\n' "$CODEX_SKILL_REL"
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
