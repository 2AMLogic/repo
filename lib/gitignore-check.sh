#!/usr/bin/env bash
# warn_gitignored_payload — requirement C9 of INSTALLER-CONTRACT.md: after an
# installer (or resync) writes its payload, sweep every file it wrote through
# `git check-ignore` in the consumer repo and WARN (never fail) about any hit,
# naming both the path and the matching .gitignore rule.
#
# WHY THIS FILE EXISTS: repo#385 — six Anvil-installed CSS assets sat silently
# untracked for months in a consumer repo because an unrelated legacy `*.css`
# .gitignore rule happened to also match paths inside the installed surface.
# The installer succeeded, the files existed on disk, and nothing ever
# reported the gap. `dest_is_gitignored()` in install.sh already checked
# whether the whole tool root was hidden using ONE representative path; this
# generalizes that idea to every path the installer/resync actually wrote,
# which also catches the "otherwise-tracked tree, one file hidden by an
# unrelated rule" case that a single-file probe cannot see.
#
# Shared by install.sh and scripts/repo/resync-installed.sh (C7 SHOULD run the
# same sweep after a refresh) so the check has exactly one implementation.

# warn_gitignored_payload <target-abs> <path>...
#
# The given regular files and files under the given directories are checked in ONE
# `git check-ignore --stdin -z -v` invocation (not one call per file), fed by
# ONE `find` over every root. A match is reported via whichever of `warning`
# (install.sh) or `warn` (resync-installed.sh) the caller has defined — never
# via a hard failure, and this function always returns 0 regardless of what it
# finds.
#
# Verbose mode names the rule that DECIDED each path, and that rule can be a
# `!` exception which puts the file back under Git's control: `*.md` followed
# by `!.claude/**/*.md` leaves every installed guide trackable. Such a record
# is not a hit (repo#1718). Git reports the excluding rule instead when a
# parent directory is ignored, since a `!` rule cannot restore a file there, so
# the leading `!` is the whole test. A rule for a name that really starts with
# `!` is written `\!name` and is reported like any other exclusion.
#
# Files the installer itself deliberately gitignores (the C6 machine-local
# sidecar, `.install-local.json`) are excluded from the sweep: warning about a
# file we intentionally hid is noise, not a bug report.
#
# Runtime output written by the *installed hooks themselves* after install —
# any file under a top-level `logs/` directory beneath one of the swept
# roots (e.g. `.claude/skills/repo/logs/guard-decisions.log`,
# `.claude/skills/repo/logs/hook-errors.log`) — is excluded the same way.
# These paths did not exist when the installer ran; they are hook execution
# artifacts that routinely carry the operator's absolute filesystem paths, so
# "ignored" is the correct, intended state for them, not a defect to repair
# (repo#425). `logs/` is never a source path this installer ships from, so the
# exclusion cannot shadow real payload.
#
# Since repo#482 that "ignored" state no longer depends on the consumer having
# thought to write a rule for it: the hooks drop a `*`-only `.gitignore` into
# the logs directory as they create it, so the directory ignores its own
# contents (that file included) in every consumer repo. Nothing here changes as
# a result — the exclusion below already skips the whole `logs/` subtree
# regardless of what is inside it or which .gitignore rule would match, so C9
# behaves identically whether the ignore comes from the hooks' own file or from
# a consumer rule written before repo#482. Both arrangements are covered by
# commands/repo/tests/test-installer-contract.sh's C9 section.
warn_gitignored_payload() {
  local target="$1"
  shift
  # With no starting point GNU find walks the current directory.
  [[ $# -gt 0 ]] || return 0

  local emit
  if declare -f warning >/dev/null 2>&1; then
    emit="warning"
  elif declare -f warn >/dev/null 2>&1; then
    emit="warn"
  else
    emit="echo"
  fi

  # Nothing to check against outside a git repo — and check-ignore would just
  # error, so skip rather than print a confusing warning about git internals.
  git -C "$target" rev-parse --git-dir >/dev/null 2>&1 || return 0

  # The paths stream from find to git and the records stream back, NUL
  # separated, so a name is never split or quoted on the way. Nothing here
  # reads an exit status: find fails on a root that is absent, and git exits 1
  # when it matched nothing.
  local source line pattern path record hidden=false
  while IFS= read -r -d '' source && IFS= read -r -d '' line &&
    IFS= read -r -d '' pattern && IFS= read -r -d '' path; do
    [[ "$pattern" != '!'* ]] || continue
    if [[ "$hidden" == false ]]; then
      hidden=true
      "$emit" "Installed file(s) are hidden by this repo's .gitignore (INSTALLER-CONTRACT.md C9)"
      "$emit" "— they exist on disk but git will never track them:"
    fi
    # One line per file, even for a name that holds a line break.
    record="  $path  <- $source:$line:$pattern"
    "$emit" "${record//[[:cntrl:]]/?}"
  done < <(gitignore_sweep_paths "$target" "$@" 2>/dev/null |
    git -C "$target" check-ignore --stdin -z -v 2>/dev/null)
  [[ "$hidden" == true ]] || return 0

  "$emit" "If the path(s) above are meant to be tracked, fix the matching .gitignore rule"
  "$emit" "(or relocate the file) so they get tracked. Everything under this sweep is"
  "$emit" "installed payload, not runtime output — but double-check before un-ignoring:"
  "$emit" "un-ignoring a path that legitimately belongs machine-local (e.g. one carrying"
  "$emit" "absolute filesystem paths) would commit it instead of fixing anything."
  return 0
}

# gitignore_sweep_paths <target-abs> <path>...
#
# The regular files among and under the given paths, relative to the target and
# NUL separated, without the three kinds warn_gitignored_payload leaves out. A
# function of its own so that the process substitution above holds no `case`:
# bash 3.2 only counts parentheses there, and a pattern's `)` would close it.
gitignore_sweep_paths() {
  local target="$1" f rel
  shift
  find "$@" -type f -print0 |
    while IFS= read -r -d '' f; do
      rel="${f#"$target"/}"
      case "$rel" in
        */.install-local.json | .install-local.json) continue ;;
        */logs/* | logs/*) continue ;;
        # The --guard-engine=rust binary (lib/guard-engine.sh): a download the
        # installer gitignores on purpose, like the sidecar above.
        */bin/loom-guard) continue ;;
      esac
      printf '%s\0' "$rel"
    done
}

# A fresh machine-local Antigravity install can keep both files out of Git
# without adding a repository-wide ignore rule for teammates.
agents_local_ignore_contents() {
  printf '%s\n' '# Repo Skills machine-local Antigravity hooks' '/hooks.json' '/.gitignore'
}

# The file is left alone when it is a symlink, and when `.agents` is: it then
# sits wherever that link points, which may be another checkout (repo#1692).
agents_hooks_skip_symlink() {
  local link="${1%/*}"
  [[ -L "$link" ]] || link="$1"
  [[ -L "$link" ]] || return 1
  warning "Skipping .agents/hooks.json: $link is a symlink"
}

# Slurp before selecting the object. A stream of JSON values could otherwise
# pass a check whose exit status reflects only the last value.
agents_json_read_object() {
  [[ -f "$1" && ! -L "$1" ]] || return 1
  jq -cse 'select(length == 1 and (.[0] | type == "object")) | .[0]' "$1" 2>/dev/null
}

# Whether <file> still holds <object>, as agents_json_read_object printed it. An
# empty <object> stands for a file that was absent.
agents_json_unchanged() {
  if [[ -z "$2" ]]; then
    [[ ! -e "$1" && ! -L "$1" ]]
  else
    [[ "$(agents_json_read_object "$1")" == "$2" ]]
  fi
}

# agents_json_replace <staged> <dest> [object]
#
# Publish the staged file with a same-directory rename. Keep the access
# mode of an existing configuration, including its group permissions. Given the
# object the staged file was computed from, return 2 without publishing when
# <dest> no longer holds it. That check comes last, right before the rename.
agents_json_replace() {
  local tmp="$1" dest="$2" mode
  [[ ! -L "$dest" ]] || return 1
  if [[ -e "$dest" ]]; then
    [[ -f "$dest" ]] || return 1
    mode="$(stat -c '%a' "$dest" 2>/dev/null || stat -f '%Lp' "$dest")" || return 1
    chmod "$mode" "$tmp" || return 1
  fi
  [[ $# -lt 3 ]] || agents_json_unchanged "$dest" "$3" || return 2
  mv -f "$tmp" "$dest" || return 1
}

agents_hooks_has_owned_entries() {
  jq -e 'has("repo-skills-handoff") or has("repo-skills-guard")' >/dev/null
}

agents_hooks_only_owned() {
  agents_json_read_object "$1" |
    jq -e 'length > 0 and (del(.["repo-skills-handoff", "repo-skills-guard"]) == {})' >/dev/null
}

# merge_agents_hooks_json <want-handoff:true|false> <want-guard:true|false> [sharing] [guard-cmd] [handoff-cmd]
#
# The one editor of the two Repo Skills keys in $TARGET/.agents/hooks.json
# (Antigravity CLI, repo#1143): repo-skills-handoff (SessionStart) and
# repo-skills-guard (PreToolUse). A true flag writes that key, a false one
# deletes it; every other key — the consumer's own hooks, another tool's
# bundle such as loom-guards — is kept as written. Hook commands run with cwd
# `.agents/`, so both paths are relative to it. The sharing mode says whether
# Git ignoring the hook file is expected (shareable) or the point (local).
#
# Every refusal comes before anything is created or staged, and the preview
# comes after them, so the plan never promises a write the real run would
# decline: a symlink is skipped, and a file that does not hold exactly one JSON
# object is diagnosed and left alone. $DRY_RUN, like $TARGET, is the caller's
# own global: both scripts set it, so an exported DRY_RUN from the environment
# cannot turn a real run into a preview.
#
# A removal has nothing to do, or to diagnose, when the file is absent.
# Otherwise it rechecks ownership against the object it read, after the
# uninstaller's confirmation, and deletes the file only when removing our keys
# leaves an empty object.
#
# Another process may save the file while the edit is computed. Both the rename
# and the deletion therefore first check that the file still holds the object the
# edit came from, and start over from the new contents, refusals included, when
# it does not. A file that changes on every attempt is left alone.
merge_agents_hooks_json() {
  local want_handoff="$1" want_guard="$2" sharing="${3:-local}"
  local guard_cmd="${4:-}" handoff_cmd="${5:-}"
  # shellcheck disable=SC2153 # $TARGET is the installer's / uninstaller's global.
  local hooks_json="$TARGET/.agents/hooks.json" hooks before tmp status action=wiring
  if [[ "$want_handoff" == false ]]; then action=cleanup; fi
  for _ in 1 2 3; do
    hooks='{}' before=''
    if agents_hooks_skip_symlink "$hooks_json"; then return 0; fi
    if [[ "$want_handoff" == false && ! -e "$hooks_json" ]]; then return 0; fi
    if ! command -v jq >/dev/null 2>&1; then
      warning "Skipping .agents/hooks.json $action: jq not found"
      return 0
    fi
    if [[ -e "$hooks_json" ]]; then
      if ! hooks="$(agents_json_read_object "$hooks_json")"; then
        warning "Skipping .agents/hooks.json $action: $hooks_json must contain one JSON object"
        return 0
      fi
      before="$hooks"
    fi
    if [[ "$want_handoff" == false ]] && ! agents_hooks_has_owned_entries <<<"$hooks" 2>/dev/null; then
      return 0
    fi
    if [[ "$DRY_RUN" == true ]]; then
      if [[ "$want_handoff" == false ]]; then
        echo "  $hooks_json (drop repo-skills-guard and repo-skills-handoff)"
      else
        echo "  $hooks_json (merge repo-skills-handoff$([[ "$want_guard" == true ]] && echo " + repo-skills-guard" || echo "; drop repo-skills-guard"); idempotent)"
      fi
      return 0
    fi
    mkdir -p "$TARGET/.agents"
    if ! tmp="$(mktemp "$TARGET/.agents/.hooks.XXXXXX")"; then
      warning "Could not stage an update to $hooks_json"
      return 0
    fi
    if ! jq --arg guard "$guard_cmd" --arg handoff "$handoff_cmd" \
          --argjson want_handoff "$want_handoff" --argjson want_guard "$want_guard" '
        if $want_handoff then
          .["repo-skills-handoff"] = {
            "SessionStart": [{"type": "command", "command": $handoff}]
          }
        else
          del(.["repo-skills-handoff"])
        end |
        if $want_guard then
          .["repo-skills-guard"] = {
            "PreToolUse": [{"matcher": "run_command", "hooks": [{"type": "command", "command": $guard}]}]
          }
        else
          del(.["repo-skills-guard"])
        end
      ' <<<"$hooks" >"$tmp"; then
      rm -f "$tmp"
      warning "Failed to update $hooks_json — left unchanged"
      return 0
    fi
    if [[ -f "$hooks_json" ]] && cmp -s "$tmp" "$hooks_json"; then
      rm -f "$tmp"
      info ".agents/hooks.json already up to date (no change)"
    elif [[ "$want_handoff" == false ]] && jq -e 'length == 0' "$tmp" >/dev/null; then
      rm -f "$tmp"
      agents_json_unchanged "$hooks_json" "$before" || continue
      rm -f "$hooks_json"
      success "Removed .agents/hooks.json (no remaining hooks)"
    else
      status=0
      agents_json_replace "$tmp" "$hooks_json" "$before" || status=$?
      if [[ "$status" -ne 0 ]]; then
        rm -f "$tmp"
        if [[ "$status" -eq 2 ]]; then continue; fi
        warning "Failed to replace $hooks_json — left unchanged"
        return 0
      fi
      if [[ "$want_handoff" == false ]]; then
        success "Removed Repo Skills hooks from .agents/hooks.json"
      else
        success "Updated Repo Skills hooks in .agents/hooks.json"
      fi
    fi
    if [[ "$sharing" == shareable ]]; then
      warn_gitignored_payload "$TARGET" "$hooks_json"
    fi
    return 0
  done
  warning "Skipping .agents/hooks.json $action: $hooks_json kept changing during the edit — left unchanged"
  return 0
}

remove_agents_local_ignore() {
  local target="$1" hooks="$1/.agents/hooks.json" ignore="$1/.agents/.gitignore"
  [[ ! -L "$1/.agents" ]] || return 0
  [[ -f "$ignore" && ! -L "$ignore" ]] && cmp -s "$ignore" <(agents_local_ignore_contents) || return 0
  [[ ! -L "$hooks" ]] || return 0
  # A consumer may have added private hooks since installation. Keep them private.
  if [[ -e "$hooks" ]] && ! agents_hooks_only_owned "$hooks"; then
    return 0
  fi
  git -C "$target" ls-files --error-unmatch -- .agents/.gitignore >/dev/null 2>&1 && return 0
  if [[ "${2:-false}" == true ]]; then
    echo "  $ignore (remove Repo Skills' local hook ignore rules)"
  else
    rm -f -- "$ignore"
  fi
}
