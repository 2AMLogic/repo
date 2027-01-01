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
# options, touch no global except the CODEX_* names below. The two renderers
# (`codex_skill_render`, `codex_command_skill_render`) additionally require
# lib/render.sh to have been sourced (they pipe the body through `render`); the
# path/marker helpers do not.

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

# Shared reference guides the umbrella SKILL.md and command skills point at
# (skills/repo/references/). Unlike the pre-#676 per-verb copies, these are
# current payload: the legacy-references migration must never treat them as
# stale. Keep in sync with skills/repo/references/*.md.
# shellcheck disable=SC2034
SHIPPED_REFERENCE_NAMES="all-reference.md branches-commit-lookup.md branches-deletion.md deps-ecosystems.md deps-reference.md followups-confirmation.md followups-dedup.md followups-filing.md followups-routing.md followups-scrub.md followups-source-confidentiality.md guard-config.md handoff-runtimes.md links-install-templates.md links-sibling-repos.md optimize-ci-fixes.md optimize-ci-survey.md release-reference.md sudo-reference.md tidy-reference.md update-tools-discovery.md update-tools-landing.md update-tools-report.md update-tools-update.md update-tools-versions.md"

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

# THE RENDER STATUS, shared by both renderers below. 0 means the whole skill
# reached stdout. 1 means the source cannot become a skill (no `description`,
# or for a command an invalid name) and nothing was written. 2 means the source
# could not be read or its body rendered: what reached stdout by then is
# INCOMPLETE, so the caller must discard it and keep the file it already has.
# Both write to stdout in one pass, so a caller stages the output and publishes
# it only on 0.

# _codex_skill_head <src-md> <name> <source-rel> [<frontmatter-line>]
# Write the part both skill formats open with: the frontmatter, the ownership
# marker and the provenance line. `description` is REQUIRED by the spec and a
# skill without one is silently useless rather than loudly broken, hence the 1.
_codex_skill_head() {
  local src="$1" name="$2" origin="$3" extra="${4:-}" desc domain
  desc="$(codex_skill_frontmatter_value "$src" description)" || return 2
  [[ -n "$desc" ]] || return 1
  domain="$(codex_skill_frontmatter_value "$src" domain)" || return 2

  # Escape for a YAML double-quoted scalar (backslash first, then the quote).
  desc="${desc//\\/\\\\}"
  desc="${desc//\"/\\\"}"

  printf -- '---\n'
  printf 'name: %s\n' "$name"
  printf 'description: "%s"\n' "$desc"
  if [[ -n "$extra" ]]; then printf '%s\n' "$extra"; fi
  if [[ -n "$domain" ]]; then
    printf 'metadata:\n'
    printf '  domain: "%s"\n' "$domain"
  fi
  printf -- '---\n'
  printf '\n%s\n' "$CODEX_MANAGED_MARKER"
  printf '%s\n' "<!-- Generated by Repo Skills install.sh from $origin. Edit the source, not this file. -->"
}

# _codex_skill_rendered_body <src-md>
# Write the source's body: piped through `render`, so the Codex copy substitutes
# the same template variables as the Claude copy, then with Claude's
# `/repo:<verb>` slash-command syntax rewritten to the runtime-neutral
# `/repo-<verb>` skill invocation used in `.agents/skills/` (Antigravity CLI
# `/repo-<verb>`; Codex CLI `$repo-<verb>`).
#
# `pipefail` is set inside the subshell: a failed read or substitution is then
# reported whatever the caller's shell options are, and none of them change.
# Without it the pipeline reports only its last stage, which succeeds on the
# little a failed earlier stage handed it.
_codex_skill_rendered_body() {
  ( set -o pipefail
    codex_skill_body "$1" | render | sed -E 's#/repo:([a-z][a-z0-9]*(-[a-z0-9]+)*)#/repo-\1#g'
  ) || return 2
}

# codex_skill_render <src-skill-md> <commands-newline-list>
# Write the installed Codex `SKILL.md` (the router) to stdout, with the render
# status above. A failed body returns before the command list: the list was the
# last thing written, so its status used to stand for the whole render and a
# router that had lost its body counted as rendered (repo#1684).
codex_skill_render() {
  local src="$1" commands="${2:-}" cmd cmd_skill
  _codex_skill_head "$src" "$CODEX_SKILL_SLUG" skills/repo/SKILL.md 'disable-slash-command: true' || return
  _codex_skill_rendered_body "$src" || return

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

# Migrate flat command procedures from the old umbrella. Run the reporter
# (<pinned|removed> <target-relative-path>) in the caller's shell so pin hits
# and counts survive. Only remove the parent if all its children can go.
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
    if [[ "${entry##*/}" == "$keep" || "$entry" != *.md || ( ! -f "$entry" && ! -L "$entry" ) ]] ||
       [[ -n "${SOURCE_ROOT:-}" && -f "$SOURCE_ROOT/skills/repo/references/${entry##*/}" ]] ||
       [[ " $SHIPPED_REFERENCE_NAMES " == *" ${entry##*/} "* ]]; then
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
    if [[ "$dry" == true ]] || rm -f -- "$entry"; then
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
    elif [[ "$dry" == true ]] || rmdir -- "$references"; then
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
# Write the per-command Codex `SKILL.md` to stdout, with the render status
# above. The verb is the source's basename. The 1 also covers a verb that is not
# a valid Agent Skills slug (the whole `repo-<verb>` name must be 1-64 chars of
# lowercase a-z0-9 and single hyphens).
codex_command_skill_render() {
  local src="$1" verb name
  verb="$(basename "$src" .md)"
  name="$(codex_command_skill_name "$verb")"
  [[ ${#name} -le 64 && "$name" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || return 1
  _codex_skill_head "$src" "$name" "commands/repo/$verb.md" || return

  printf '\n%s\n' '> `/repo:'"$verb"'` as `/repo-'"$verb"'` (agy) or `$repo-'"$verb"'` (Codex); others are `repo-<verb>` skills.'
  printf '%s\n' '> Shared safety and confirmation rules live in the sibling umbrella skill, `../repo/SKILL.md`'
  printf '%s\n' '> (path relative to this skill directory).'
  printf '%s\n' '> Helper scripts and `.claude/` paths below are relative to the repository root and exist'
  printf '%s\n' '> when the Claude Code surface is installed alongside this one.'

  _codex_skill_rendered_body "$src"
}

# codex_command_skill_is_managed <verb-skill-dir>
# True when <dir>/SKILL.md carries the ownership marker.
codex_command_skill_is_managed() { codex_skill_is_managed "$1/SKILL.md" --include-pinned; }

# codex_skill_is_managed <skill-md-path> [--include-pinned]
# Older installed updaters use this predicate as their sole permission to
# delete a stale command skill. A pin takes precedence over its managed marker.
# Callers that handle pins separately can request the marker check alone.
codex_skill_is_managed() {
  [[ -f "$1" ]] && grep -qF "$CODEX_MANAGED_MARKER" "$1" || return 1
  [[ "${2:-}" != --include-pinned && -n "${RESYNC_IGNORE_FILE:-}" ]] || return 0
  local root="${RESYNC_IGNORE_FILE%/"$RESYNC_IGNORE_REL"}"
  case "$1" in
    "$root/$CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX"*/SKILL.md)
      ! resync_ignore_is_pinned "${1#"$root"/}" ;;
  esac
}
