#!/usr/bin/env bash
# The Codex-side skill surface, shared by install.sh, uninstall.sh and
# scripts/repo/resync-installed.sh.
#
# WHY THIS FILE EXISTS: install.sh writes the Codex surface, uninstall.sh removes
# it, and resync-installed.sh (contract C7) re-derives it to detect drift. Three
# writers of the same on-disk shape would drift, and the drift is invisible: a
# resync that renders the file even slightly differently from the installer
# reports permanent phantom drift on every run, forever. Same rationale as
# lib/render.sh and lib/metadata.sh — one emitter, three callers.
#
# ---------------------------------------------------------------------------
# THE TARGET FORMAT, AND HOW IT WAS CONFIRMED (repo#285)
# ---------------------------------------------------------------------------
# OpenAI Codex CLI discovers skills from a REPO-SCOPED directory, using the open
# Agent Skills format (https://agentskills.io) that Anthropic released and Codex
# adopted. Verified 2026-08-13 against the upstream docs, not inferred:
#
#   - https://developers.openai.com/codex/skills  ("Where Codex loads local
#     skills"): Codex scans `.agents/skills` in every directory from the current
#     working directory up to the repository root, plus `$HOME/.agents/skills`
#     (user), `/etc/codex/skills` (admin), and skills bundled with Codex.
#     Symlinked skill folders are supported and followed.
#   - A skill is a DIRECTORY containing `SKILL.md`, optionally alongside
#     `scripts/`, `references/`, and `assets/`.
#   - https://agentskills.io/specification: `SKILL.md` is YAML frontmatter plus a
#     Markdown body. `name` and `description` are the only REQUIRED keys, and
#     `name` is constrained: 1-64 chars, lowercase `a-z0-9` and hyphens only, no
#     leading/trailing/consecutive hyphens, and it MUST match the parent
#     directory name.
#
# So there is no need to invent an interim format: the repo-scoped target is
# `$REPO_ROOT/.agents/skills/<name>/SKILL.md`, and Codex picks it up with no
# config file, no manifest, and no write outside the consumer repo.
#
# THE ONE ADAPTATION THIS FORCES. `skills/repo/SKILL.md`'s own frontmatter is
# `name: "Repo Skills"`, which the spec above rejects (uppercase and a space).
# skills/README.md classifies `name` as runtime-neutral in MEANING, and it is —
# but this repo's literal VALUE is not portable, so the Codex copy is rendered
# with `name: repo`, matching its parent directory. The Claude-Code-specific
# `type` / `user-invocable` keys (see skills/README.md § "Frontmatter field
# reference") are dropped rather than passed through: they name Claude Code's own
# two install-target surfaces and mean nothing to Codex's discovery. `domain` is
# carried forward under the spec's `metadata` map, where arbitrary string keys
# are explicitly allowed, instead of as a bare unknown top-level key.
#
# WHAT IS *NOT* DUPLICATED. The body of the Codex `SKILL.md` is the canonical
# `skills/repo/SKILL.md` body, byte-for-byte after rendering — not a second copy
# of the workflow written for Codex. The per-verb procedures are the same
# `commands/repo/<verb>.md` files Claude Code registers as `/repo:<verb>`,
# each installed as its own `repo-<verb>` skill (repo#676; the umbrella no longer
# carries a `references/` copy). The only generated content in the umbrella is the
# frontmatter and a short router section naming those skills — thin
# runtime registration around one canonical procedure body, which is exactly the
# shape skills/README.md § "What a Codex adapter should replicate" fixes.
#
# Sourcing contract: define nothing else, assume nothing about the caller's shell
# options, touch no global except the CODEX_* names below. `codex_skill_render`
# additionally requires lib/render.sh to have been sourced (it pipes the body
# through `render`); the path/marker helpers do not.

# Repo-scoped Codex skill discovery root, relative to the consumer repo root.
CODEX_SKILLS_ROOT_REL=".agents/skills"

# This package's skill name. Doubles as the directory name because the Agent
# Skills spec requires `name` to match the parent directory.
CODEX_SKILL_SLUG="repo"

# The installed skill directory, relative to the consumer repo root.
CODEX_SKILL_REL="$CODEX_SKILLS_ROOT_REL/$CODEX_SKILL_SLUG"

# Legacy location of per-verb copies (pre-#676). No longer written; kept so
# install and resync can migrate it away.
# shellcheck disable=SC2034
CODEX_REFERENCES_REL="$CODEX_SKILL_REL/references"

# _codex_is_legacy_reference_name <basename>
# True for a name the pre-#676 installer could have written into references/:
# one flat copy per command. These 24 names are every top-level
# commands/repo/*.md that existed from the commit that first packaged the Codex
# surface (a5fe4341) through v0.25.11, the last release to write the copies:
#
#   git ls-tree --name-only v0.25.11:commands/repo | grep '[.]md$'
#
# The list is history, so it is closed. Never add a command or a guide to it:
# the migration deletes only these names, and any other file in references/
# belongs to the current guides or to the consumer (contract C7, repo#1657).
# `[ = ]` compares bytes, so the match stays case-sensitive under nocasematch,
# which changes `[[ == ]]` and `case`. Spelling the names in the loop keeps the
# match independent of the caller's IFS.
_codex_is_legacy_reference_name() {
  local name
  for name in all.md audit.md branches.md browser.md decide.md deps.md docs.md \
              followups.md gitignore.md handoff.md help.md host-optimize.md links.md \
              optimize-ci.md org-policy.md orphans.md readme.md release.md remote.md \
              reset.md scrub.md sudo.md tidy.md update-tools.md; do
    [ "$1" = "$name" ] && return 0
  done
  return 1
}

# Ownership token. `.agents/skills/` is a SHARED, standardized namespace — other
# tools, and the consumer themselves, legitimately keep skills there — so both
# the installer and the uninstaller prove a directory is ours before writing over
# or deleting it. A hand-authored `.agents/skills/repo/` (no marker) is left
# strictly alone rather than clobbered.
CODEX_MANAGED_MARKER='<!-- repo-skills:codex-managed -->'

# codex_skill_frontmatter_value <file> <key>
# Echo a scalar value from <file>'s leading YAML frontmatter block, with
# surrounding double quotes stripped; echo nothing when the file has no
# frontmatter or the key is absent. Deliberately minimal: this repo's SKILL.md
# frontmatter is a flat five-key block of plain/double-quoted scalars (pinned by
# skills/README.md), and a real YAML parser is not a dependency an installer that
# must run anywhere can take.
codex_skill_frontmatter_value() {
  [[ -f "$1" ]] || return 0
  awk -v key="$2" '
    NR == 1 && $0 != "---" { exit }
    NR == 1 { next }
    $0 == "---" { exit }
    {
      idx = index($0, ":")
      if (idx > 0) {
        k = substr($0, 1, idx - 1)
        v = substr($0, idx + 1)
        gsub(/^[ \t]+|[ \t]+$/, "", k)
        gsub(/^[ \t]+|[ \t]+$/, "", v)
        if (k == key) {
          if (length(v) > 1 && substr(v, 1, 1) == "\"" && substr(v, length(v), 1) == "\"")
            v = substr(v, 2, length(v) - 2)
          print v
          exit
        }
      }
    }
  ' "$1"
}

# codex_skill_body <file>
# Echo everything after the leading frontmatter block. A file with no frontmatter
# is echoed whole rather than swallowed.
codex_skill_body() {
  [[ -f "$1" ]] || return 0
  awk '
    NR == 1 && $0 != "---" { print; nofm = 1; next }
    nofm { print; next }
    NR == 1 { infm = 1; next }
    infm && $0 == "---" { infm = 0; started = 1; next }
    infm { next }
    started { print }
  ' "$1"
}

# _codex_rewrite_refs  (stdin -> stdout)
# Rewrite Claude's `/repo:<verb>` slash-command syntax to the runtime-neutral
# `/repo-<verb>` skill invocation used in `.agents/skills/` (Antigravity CLI
# `/repo-<verb>`; Codex CLI `$repo-<verb>`).
_codex_rewrite_refs() {
  sed -E 's#/repo:([a-z][a-z0-9]*(-[a-z0-9]+)*)#/repo-\1#g'
}

# codex_skill_render <src-skill-md> <commands-newline-list>
# Write the installed Codex `SKILL.md` to stdout. Returns 1 (writing nothing)
# when the source carries no `description`, since that key is REQUIRED by the
# spec and a skill without one is silently useless rather than loudly broken.
#
# Requires lib/render.sh: the canonical body is piped through `render` so the
# Codex copy substitutes the same template variables as the Claude copy.
codex_skill_render() {
  local src="$1" commands="${2:-}" desc domain cmd cmd_skill
  desc="$(codex_skill_frontmatter_value "$src" description)"
  [[ -n "$desc" ]] || return 1
  domain="$(codex_skill_frontmatter_value "$src" domain)"

  # Escape for a YAML double-quoted scalar (backslash first, then the quote).
  desc="${desc//\\/\\\\}"
  desc="${desc//\"/\\\"}"

  printf -- '---\n'
  printf 'name: %s\n' "$CODEX_SKILL_SLUG"
  printf 'description: "%s"\n' "$desc"
  printf 'disable-slash-command: true\n'
  if [[ -n "$domain" ]]; then
    printf 'metadata:\n'
    printf '  domain: "%s"\n' "$domain"
  fi
  printf -- '---\n'
  printf '\n%s\n' "$CODEX_MANAGED_MARKER"
  printf '%s\n' '<!-- Generated by Repo Skills install.sh from skills/repo/SKILL.md. Edit the source, not this file. -->'

  codex_skill_body "$src" | render | _codex_rewrite_refs

  if [[ -n "$commands" ]]; then
    printf '\n## Command skills\n'
    printf '\n%s\n' 'This skill is a router. Every `[[verb]]` in the Commands table above is its own'
    printf '%s\n' 'Agent Skill sitting beside this one under `.agents/skills/` — invoked as'
    printf '%s\n' '`/repo-<verb>` in Antigravity CLI (`agy`) or `$repo-<verb>` in Codex CLI.'
    printf '%s\n' 'Invoke the one the task needs; it carries the full procedure, the same one Claude'
    printf '%s\n' 'Code registers as the `/repo:<verb>` slash command.'
    printf '\n'
    while IFS= read -r cmd; do
      [[ -n "$cmd" ]] || continue
      cmd_skill="$(codex_command_skill_name "$cmd")"
      printf -- '- `/%s` (`$%s` in Codex)\n' "$cmd_skill" "$cmd_skill"
    done <<<"$commands"
  fi
}

# _codex_remove_owned <root> <path> <command...>
# Run <command> on <path> from inside the directory that holds it, once that
# directory is known to be part of <root>'s own managed Codex surface. The
# command gets a relative name, so if a link replaces the directory, or one above
# it, after the check, the command still acts on the directory checked (repo#1692).
# Status 1, with nothing run, when the directory is not <root>'s.
_codex_remove_owned() (
  local root="$1" dir="${2%/*}" name="${2##*/}"
  shift 2
  cd -P -- "$dir" 2>/dev/null || return 1
  codex_skill_is_managed "$root/$CODEX_SKILL_REL/SKILL.md" && [[ ! -L "$dir" && . -ef "$dir" ]] || return 1
  "$@" "./$name"
)

# Migrate flat command procedures from the old umbrella. Run the reporter
# (<pinned|removed> <target-relative-path>) in the caller's shell so pin hits
# and counts survive. Only remove the parent if all its children can go. Each
# removal asks again whose directory it is in; a refusal fails the migration.
codex_migrate_unpinned_references() {
  local root="$1" dry="$2" report_path="$3" keep="${4:-}"
  local references="${root:?}/$CODEX_REFERENCES_REL" entry rel retained=false failed=0
  [[ -d "$references" && ! -L "$references" ]] || return 0
  codex_skill_is_managed "$root/$CODEX_SKILL_REL/SKILL.md" || return 0

  for entry in "$references"/* "$references"/.[!.]* "$references"/..?*; do
    [[ -e "$entry" || -L "$entry" ]] || continue
    rel="${entry#"$root"/}"
    if [[ -n "${RESYNC_IGNORE_FILE:-}" ]] && resync_ignore_is_pinned "$rel"; then
      "$report_path" pinned "$rel"
      retained=true
      continue
    fi
    # Anything but a legacy command name stays, and so does a current guide
    # that takes one of those names.
    if [[ "${entry##*/}" == "$keep" || ( ! -f "$entry" && ! -L "$entry" ) ]] ||
       ! _codex_is_legacy_reference_name "${entry##*/}" ||
       [[ -n "${SOURCE_ROOT:-}" && -f "$SOURCE_ROOT/skills/repo/references/${entry##*/}" ]]; then
      retained=true
      continue
    fi
    if [[ "${entry##*/}" == remote.md ]]; then
      # Older installed updaters may lack retirement support. Leave the file
      # for their refreshed updater to check. Preview accounts for a verified
      # remote.md in the retirement pass, so do not list it twice.
      if ! declare -F retired_codex_reference_should_keep >/dev/null || retired_codex_reference_should_keep "$root"; then
        retained=true
        continue
      fi
      [[ "$dry" == true ]] && continue
    fi
    if [[ "$dry" == true ]] || _codex_remove_owned "$root" "$entry" rm -f --; then
      "$report_path" removed "$rel"
    else
      retained=true
      failed=1
    fi
  done
  if [[ "$retained" == false ]]; then
    rel="$CODEX_REFERENCES_REL/"
    if [[ -n "${RESYNC_IGNORE_FILE:-}" ]] && resync_ignore_is_pinned "$rel"; then
      "$report_path" pinned "$rel"
    elif [[ "$dry" == true ]] || _codex_remove_owned "$root" "$references" rmdir --; then
      "$report_path" removed "$rel"
    else
      failed=1
    fi
  fi
  return "$failed"
}

# Older installed writers consume only a list of removed paths on stdout.
_codex_print_removed_reference() {
  [[ "$1" != removed ]] || printf '%s\n' "$2"
}
codex_migrate_references_preserving_local() {
  codex_migrate_unpinned_references "$1" "${3:-false}" _codex_print_removed_reference "${2:-}"
}
codex_migrate_references() { codex_migrate_references_preserving_local "$@"; }

# ---------------------------------------------------------------------------
# PER-COMMAND SKILLS (repo#676)
# ---------------------------------------------------------------------------
# Each `commands/repo/<verb>.md` is also emitted as its own `repo-<verb>` skill
# (`/repo-<verb>` in Antigravity CLI, `$repo-<verb>` in Codex CLI). The body
# is that command file's own body — still one canonical procedure per workflow —
# with `/repo:<verb>` cross-references rewritten to `/repo-<verb>` at render time.

# Prefix shared by every per-command skill name and directory.
CODEX_COMMAND_SLUG_PREFIX="repo-"

# codex_command_skill_name <verb>      -> repo-<verb>
codex_command_skill_name() { printf '%s%s' "$CODEX_COMMAND_SLUG_PREFIX" "$1"; }

# codex_command_skill_rel <verb>       -> .agents/skills/repo-<verb> (repo-root relative)
codex_command_skill_rel() { printf '%s/%s' "$CODEX_SKILLS_ROOT_REL" "$(codex_command_skill_name "$1")"; }

# codex_command_skill_render <src-command-md>
# Write the per-command Codex `SKILL.md` to stdout. The verb is the source's
# basename. Returns 1 (writing nothing) when the command has no `description`
# or its verb is not a valid Agent Skills slug (the whole `repo-<verb>` name must
# be 1-64 chars of lowercase a-z0-9 and single hyphens).
codex_command_skill_render() {
  local src="$1" verb name desc domain
  verb="$(basename "$src" .md)"
  name="$(codex_command_skill_name "$verb")"
  [[ ${#name} -le 64 && "$name" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || return 1
  desc="$(codex_skill_frontmatter_value "$src" description)"
  [[ -n "$desc" ]] || return 1
  domain="$(codex_skill_frontmatter_value "$src" domain)"

  desc="${desc//\\/\\\\}"
  desc="${desc//\"/\\\"}"

  printf -- '---\n'
  printf 'name: %s\n' "$name"
  printf 'description: "%s"\n' "$desc"
  if [[ -n "$domain" ]]; then
    printf 'metadata:\n'
    printf '  domain: "%s"\n' "$domain"
  fi
  printf -- '---\n'
  printf '\n%s\n' "$CODEX_MANAGED_MARKER"
  printf '%s\n' "<!-- Generated by Repo Skills install.sh from commands/repo/$verb.md. Edit the source, not this file. -->"
  printf '\n%s\n' '> `/repo:'"$verb"'` as `/repo-'"$verb"'` (agy) or `$repo-'"$verb"'` (Codex); others are `repo-<verb>` skills.'
  printf '%s\n' '> Shared safety and confirmation rules live in the sibling umbrella skill, `../repo/SKILL.md`'
  printf '%s\n' '> (path relative to this skill directory).'
  printf '%s\n' '> Helper scripts and `.claude/` paths below are relative to the repository root and exist'
  printf '%s\n' '> when the Claude Code surface is installed alongside this one.'

  codex_skill_body "$src" | render | _codex_rewrite_refs
}

# codex_command_skill_is_managed <verb-skill-dir>
# True when <dir>/SKILL.md carries the ownership marker.
codex_command_skill_is_managed() { codex_skill_is_managed "$1/SKILL.md" --include-pinned; }

# codex_skill_linked_parent <skill-md-path>
# An installed skill is `<root>/.agents/skills/<name>/SKILL.md`. Print the first
# of `<root>/.agents`, `<root>/.agents/skills` and, for the router skill only,
# the skill directory that is a symlink, and return 0. Return 1 when none is,
# and for a path of any other shape. Such a link leads out of the repository:
# what sits behind it belongs to wherever it points, and a second checkout that
# links its `.agents/skills` at this one's must not be able to delete from it
# (repo#1692).
#
# A `repo-<verb>` directory that is itself a link is not reported. Its callers
# each decide: retirement removes such a link as a link, the uninstaller and the
# stale-skill sweep leave it.
codex_skill_linked_parent() {
  local path="$1" dir skills
  # A doubled slash would hide the shape, and with it the link.
  while [[ "$path" == *//* ]]; do path="${path//\/\///}"; done
  dir="${path%/SKILL.md}"
  skills="${dir%/*}"
  [[ "$dir" != "$path" && "$skills" != "$dir" && "/$skills" == */"$CODEX_SKILLS_ROOT_REL" ]] || return 1
  if [[ -L "${skills%/*}" ]]; then
    printf '%s\n' "${skills%/*}"
  elif [[ -L "$skills" ]]; then
    printf '%s\n' "$skills"
  elif [[ "${dir##*/}" == "$CODEX_SKILL_SLUG" && -L "$dir" ]]; then
    printf '%s\n' "$dir"
  else
    return 1
  fi
}

# codex_skill_is_managed <skill-md-path> [--include-pinned]
# True when <skill-md-path> is a regular file that carries the ownership marker
# and is not reached through one of the links above. Nothing else is opened:
# reading a FIFO would block until something wrote to it. Every writer and
# remover asks this one question: the installer, the uninstaller, the resync and
# retirement. The link rule is here, not in those callers, so that an installed
# updater from an older release applies it too. That updater sources this file
# from the clone, and uses this predicate as its sole permission to delete a
# stale command skill and to stamp the Codex metadata.
#
# A path of another shape is judged on its marker alone, such as the
# `./SKILL.md` a remover reads after `cd -P` into the directory it verified.
#
# A pin takes precedence over its managed marker. Callers that handle pins
# separately can request the marker check alone.
codex_skill_is_managed() {
  [[ -f "$1" ]] && grep -qF "$CODEX_MANAGED_MARKER" "$1" || return 1
  ! codex_skill_linked_parent "$1" >/dev/null || return 1
  [[ "${2:-}" != --include-pinned && -n "${RESYNC_IGNORE_FILE:-}" ]] || return 0
  local root="${RESYNC_IGNORE_FILE%/"$RESYNC_IGNORE_REL"}"
  case "$1" in
    "$root/$CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX"*/SKILL.md)
      ! resync_ignore_is_pinned "${1#"$root"/}" ;;
  esac
}
