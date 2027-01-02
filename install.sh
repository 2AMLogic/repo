#!/usr/bin/env bash
# Repo Skills installer — copy skills into a target repository's .claude/
# (Claude Code) and .agents/skills/ (OpenAI Codex CLI) directories.
#
# Usage: ./install.sh [OPTIONS] [/path/to/target-repo]
#
# Options:
#   --skills=a,b,c    Install only these commands (default: all)
#   --no-codex        Skip the Codex-side skill surface (.agents/skills/repo/ + repo-<verb>/)
#                     and install only the Claude Code surface. Default: both.
#                     With --global: skip the Codex CLI user-level links
#                     (~/.codex/skills/repo, ~/.agents/skills/repo).
#   --no-claude       With --global: skip the Claude Code user-level links
#                     (~/.claude/commands/repo, ~/.claude/skills/repo).
#   --codex           With --global: also link ~/.codex/skills/repo where
#                     ~/.codex/skills does not exist yet (it is created).
#                     Default: the Codex CLI links are written only where
#                     ~/.codex/skills or ~/.agents/skills already exists.
#   --no-guard        Do not copy or wire the Repo Skills destructive-command
#                     guard (hooks/guard-destructive.sh + its PreToolUse entry
#                     in .claude/settings.json). The opt-out is PERSISTED as
#                     "guardHook": "disabled" in .claude/skills/repo/
#                     install-metadata.json, so later plain reinstalls and
#                     resyncs keep it. Already-wired entries are not removed.
#                     Re-enable: delete that "guardHook" line, then re-run
#                     install.sh without --no-guard.
#   --guard-engine=rust
#                     Also install the loom-guard binary (the Rust guard engine,
#                     2AMLogic/loom#17177) at .claude/skills/repo/bin/loom-guard:
#                     download the pinned release for this host, verify it
#                     against the release's SHA256SUMS, and gitignore it. The
#                     guard uses it only when guards.engine (or
#                     REPO_GUARD_ENGINE) is "rust" or "shadow"; otherwise the
#                     bash guard runs as before. A failed fetch or verification
#                     leaves Bash installed and returns a nonzero exit status.
#                     Pin: lib/guard-engine.sh.
#   --dev             Symlink source files instead of copying (for dogfooding);
#                     allows installing into the source repo itself. A later
#                     install without --dev replaces each link with a rendered
#                     copy; the source clone is only read
#   --list            List available commands and exit
#   --dry-run         Show what would be written without writing
#   -y, --yes         Non-interactive mode (skip confirmation prompts)
#   --shell-wrapper   Opt into shell `claude` + `codex`/`codex-safe` wrappers
#                     (edits ~/.zshrc or ~/.bashrc — the only thing this
#                     installer writes outside the target repo). The claude
#                     wrapper surfaces a pending /repo:handoff note before Claude
#                     starts; the codex wrapper gives an interactive operator a
#                     bypass-approvals default plus a read-only codex-safe entry
#                     point. Default: off. Even without this flag, an
#                     interactive install still offers it via a confirm (default
#                     N, diff shown first); under --yes it is always a strict
#                     no-op unless this flag is also passed. In copy mode this
#                     is the one write outside the target repo; --host and
#                     --global are the other modes, and have their own.
#   -h, --help        Show this help
#
# Linked install mode (INSTALLER-CONTRACT.md L1-L8) — a second way to install,
# opt-in per invocation; everything above is copy mode and stays the default:
#   --host            Install the payload ONCE PER MACHINE into the link root
#                     as an immutable version tree <root>/repo/versions/<v>/.
#                     Takes no consumer. Never calls sudo; reports the exact
#                     admin command when the root is missing or unwritable.
#       --root <dir>      Link root. Default /opt/2amlogic
#       --channel <name>  Also point <name> at the version just installed
#       --activate <v>    With --channel <name>: re-point a channel at an
#                         already-installed version (atomic; this is rollback)
#       --list            List installed versions and which channels point at them
#       --prune           Remove version trees no channel points at
#   --link[=<name>]   Link a CONSUMER to a channel (default name: stable) with
#                     three committed directory symlinks: .claude/commands/repo,
#                     .claude/skills/repo and .agents/skills/repo. Refuses a
#                     consumer with pins (C10) or foreign files in those
#                     directories. Accepts --root, --no-codex, --no-guard,
#                     --dry-run, -y. Switches a copy install to linked (and a
#                     plain copy install switches back), leaving no mix.
#   --global          Link the CURRENT USER's home directory to a channel, so
#                     the /repo commands are on offer in EVERY workspace,
#                     configured or not:
#                       ~/.claude/commands/repo, ~/.claude/skills/repo
#                           (Claude Code; skipped with --no-claude)
#                       ~/.gemini/config/skills/repo, plus one entry in
#                       ~/.gemini/config/skills.json   (Antigravity CLI)
#                       ~/.codex/skills/repo, ~/.agents/skills/repo
#                           (Codex CLI; see --no-codex and --codex)
#                     Each is a symlink into <link-root>/repo/<channel>, so
#                     moving the channel upgrades every workspace at once.
#                     Takes no consumer and writes nothing into any repository;
#                     wires no hooks and no settings.json. A file, directory
#                     or symlink it did not write is never replaced: the run
#                     names it and stops before writing anything. What it wrote
#                     is recorded in ~/.config/repo-skills/global-install.json
#                     and removed by: uninstall.sh --global
#       --link[=<channel>]  The channel to link to (default: stable)
#       --root <dir>      Link root. Default /opt/2amlogic
#       --no-claude, --no-codex, --codex, --dry-run, -y
#                     As above. The channel must already be hosted
#                     (--host); a missing one fails before any write.
#                     In Claude Code a user-level skill overrides a project
#                     skill of the same name, so ~/.claude/skills/repo outranks
#                     a repository's own repo-pinned or --dev install.
#
# Examples:
#   ./install.sh ~/projects/my-app
#   ./install.sh --skills=reset,tidy .
#   ./install.sh --dry-run ~/projects/my-app
#   ./install.sh --dev .            # dogfood: live /repo:* here via symlinks
#   ./install.sh -y --no-guard ~/projects/my-app   # install without the destructive guard (persisted)
#   ./install.sh -y --shell-wrapper ~/projects/my-app   # opt into the shell wrapper non-interactively
#   ./install.sh --host --root /opt/2amlogic --channel stable   # once per machine
#   ./install.sh --link ~/projects/my-app   # once per repo: three committed symlinks
#   ./install.sh --global                  # once per user: every workspace gets /repo:*
#   ./install.sh --global --link=canary --root /opt/2amlogic --dry-run   # preview

set -euo pipefail

# An exported CDPATH redirects each relative `cd` below to a same-named directory on that path and echoes it into the capture (repo#926).
unset CDPATH

trap 'echo ""; echo -e "\033[0;34mℹ Installation cancelled\033[0m"; exit 130' SIGINT
trap 'exit 143' SIGTERM

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m'

error()   { echo -e "${RED}✗ Error: $*${NC}" >&2; exit 1; }
info()    { echo -e "${BLUE}ℹ $*${NC}"; }
success() { echo -e "${GREEN}✓ $*${NC}"; }
warning() { echo -e "${YELLOW}⚠ $*${NC}"; }

# require_exact_target <given> — stop unless TARGET, just resolved from <given>, is
# still that directory. $(...) drops a newline that ends the name, and what is left
# can be another checkout.
require_exact_target() {
  [[ "$TARGET" -ef "$1" ]] || error "the target directory's name ends in a newline, which this installer cannot handle. Nothing was changed. Rename the directory and re-run."
}

confirm() {  # <prompt> <default: Y|N> — returns 0 to proceed; honors --yes, never fails silently
  local prompt="$1" default="$2" reply
  [[ "$YES" == true ]] && return 0
  [[ -t 0 ]] || error "Interactive confirmation unavailable (no TTY). Re-run with --yes (-y) to proceed non-interactively."
  read -r -p "$prompt" reply \
    || error "Confirmation prompt failed (stdin closed). Re-run with --yes (-y) to proceed non-interactively."
  if [[ "$default" == Y ]]; then
    [[ -z "$reply" || "$reply" =~ ^[Yy] ]]
  else
    [[ "$reply" =~ ^[Yy] ]]
  fi
}

SOURCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION="$(cat "$SOURCE_ROOT/VERSION" 2>/dev/null || echo unknown)"
COMMIT="$(git -C "$SOURCE_ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
# The release tag HEAD sits exactly on, if any (repo#669); empty otherwise.
TAG="$(git -C "$SOURCE_ROOT" describe --tags --exact-match --match 'v[0-9]*' HEAD 2>/dev/null || true)"

MARKER_BEGIN='<!-- BEGIN REPO-SKILLS -->'
MARKER_END='<!-- END REPO-SKILLS -->'

# Marker-string-anchored CLAUDE.md surgery, shared with uninstall.sh. Never
# rewrite the block by hand here — see lib/claude-md-block.sh (repo#38).
# shellcheck source=lib/claude-md-block.sh
source "$SOURCE_ROOT/lib/claude-md-block.sh"

# Shell `claude` + `codex` wrappers (opt-in via --shell-wrapper) — the one thing
# this installer can write outside the target repo. See lib/shell-wrapper.sh
# (repo#35 claude, repo#80 codex) for the detection/parsing/rewrite logic and
# its safety contract.
# shellcheck source=lib/shell-wrapper.sh
source "$SOURCE_ROOT/lib/shell-wrapper.sh"

claude_md_has_block() { [[ -f "$TARGET/CLAUDE.md" ]] && grep -qF "$MARKER_BEGIN" "$TARGET/CLAUDE.md"; }

# The CLAUDE.md pointer advertises commands, even when skills/ is ignored.
# Probe a command file so Git resolves directory negations and file-only rules
# the same way during copy preview and apply.
dest_is_gitignored() {
  git -C "$TARGET" check-ignore -q .claude/commands/repo/help.md 2>/dev/null
}

# A pointer block committed by an earlier install goes permanently stale once
# the destination becomes gitignored (or dev-symlinked): every later install
# skips CLAUDE.md, yet the committed block still names a version and claims to
# be managed. That stale version reads as authoritative — worse than no block —
# so on the skip paths we offer to remove the orphan rather than leave it.
reconcile_orphaned_block() {
  claude_md_has_block || return 0
  warning "CLAUDE.md contains a REPO-SKILLS block from an earlier install. In this"
  warning "configuration it will never be updated again, so its version claim is stale"
  warning "(or will silently go stale) while still reading as authoritative."
  if [[ "$YES" != true && ! -t 0 ]]; then
    warning "No TTY to confirm removal — leaving the stale block in place. Re-run with"
    warning "--yes to remove it, or delete the marker-bounded block from CLAUDE.md manually."
    return 0
  fi
  if confirm "Remove the orphaned REPO-SKILLS block from CLAUDE.md? [Y/n] " Y; then
    if claude_md_block_rewrite "$TARGET/CLAUDE.md" "$MARKER_BEGIN" "$MARKER_END"; then
      info "Backed up CLAUDE.md to $CLAUDE_MD_BLOCK_BACKUP before rewriting"
      success "Removed orphaned REPO-SKILLS block from CLAUDE.md"
    else
      warning "Refusing to rewrite $TARGET/CLAUDE.md: $CLAUDE_MD_BLOCK_ERROR"
      warning "The marker layout cannot be resolved unambiguously, and guessing risks"
      warning "deleting content this installer does not own. CLAUDE.md is untouched."
      error "Could not safely remove the orphaned REPO-SKILLS block; fix the markers in $TARGET/CLAUDE.md by hand (skills and commands were installed)."
    fi
  else
    warning "Keeping the stale block. install.sh no longer manages it; update or remove it by hand."
  fi
}

# Template variables substituted into installed files at install time (the Loom
# pattern). Command/SKILL authors may use these; the installer renders them on
# copy and fails fast if a known placeholder survives into an installed file.
# The consumer-repo identity (owner/name) is derived from its git remote below;
# repo-specific behavior is otherwise read at runtime, not baked in here.
#
# The substitution table and the leak check live in lib/render.sh because
# scripts/repo/resync-installed.sh (requirement C7) writes the same files into
# the same destinations and must render them identically — see that file's
# header for why a second copy of this logic would drift silently.
# shellcheck source=lib/render.sh
source "$SOURCE_ROOT/lib/render.sh"

# The C5/C6 tracked-vs-machine-local metadata split, shared with the resync for
# the same reason. See lib/metadata.sh.
# shellcheck source=lib/metadata.sh
source "$SOURCE_ROOT/lib/metadata.sh"

# The Codex-side skill surface (.agents/skills/repo/) — paths, the ownership
# marker, and the one SKILL.md emitter, shared with uninstall.sh and the resync
# for the same one-writer reason. lib/codex-skill.sh's header records how the
# target format was confirmed against Codex's and the Agent Skills spec's own
# documentation (repo#285).
# shellcheck source=lib/codex-skill.sh
source "$SOURCE_ROOT/lib/codex-skill.sh"
source "$SOURCE_ROOT/lib/linked-install.sh"

# The post-install gitignore sweep — requirement C9 of INSTALLER-CONTRACT.md,
# shared with the resync (C7) for the same one-implementation reason. See
# lib/gitignore-check.sh.
# shellcheck source=lib/gitignore-check.sh
source "$SOURCE_ROOT/lib/gitignore-check.sh"

# The repo-owned pin list — requirement C10 of INSTALLER-CONTRACT.md. Shared
# with the resync for the strongest version of the same reason: a pin honored by
# only ONE of the two writers is not a pin at all, since the other one silently
# undoes it on its next run. See lib/resync-ignore.sh (repo#511).
# shellcheck source=lib/resync-ignore.sh
source "$SOURCE_ROOT/lib/resync-ignore.sh"
# shellcheck source=lib/retired-files.sh
source "$SOURCE_ROOT/lib/retired-files.sh"
# The opt-in Rust guard engine binary (--guard-engine=rust) and its pin.
# shellcheck source=lib/guard-engine.sh
source "$SOURCE_ROOT/lib/guard-engine.sh"

INSTALL_DATE="$(date -u +%Y-%m-%d)"
REPO_OWNER="OWNER"
REPO_NAME="REPO"

assert_no_placeholders() {  # <file> <label> — fail if a known placeholder leaked through
  render_assert_no_placeholders "$1" \
    || error "Unsubstituted template placeholder(s) in $2: ${RENDER_LEAKED[*]}"
}

# ============================================================================
# LINKED INSTALL MODE — INSTALLER-CONTRACT.md L1-L8 (repo#880).
#
# Copy mode (the main flow below) renders a payload into every consumer repo.
# Linked mode splits that in two: `--host` writes the payload ONCE PER MACHINE
# as an immutable version tree under a link root (L1), with channels as atomic
# pointers into it (L2); `--link` points ONE consumer at a channel through
# three committed directory symlinks (L3). A release then moves one pointer
# per machine and changes nothing in any repo.
#
# One enumeration of the payload (linked_payload_specs) drives the tree a host
# writes and the "is this copied directory ours to replace" check, so they
# cannot describe different trees.
# ============================================================================
DEFAULT_LINK_ROOT="/opt/2amlogic"
LINKED_TOOL="repo"          # <link-root>/repo/versions/<v>, <link-root>/repo/<channel>
LINKED_CHANNEL_HOME=""      # the channel directory a --link targets
LINKED_MIN_VERSION=""       # its VERSION: the consumer's recorded floor (L5/L6)
TARGET_IS_LINKED=false      # copy flow: the consumer is currently linked

linked_version_dir() { printf '%s/%s/versions/%s' "$1" "$LINKED_TOOL" "$2"; }
linked_channel_dir()  { printf '%s/%s/%s' "$1" "$LINKED_TOOL" "$2"; }

# linked_payload_specs — the fixed payload of a version tree, one line per
# file: <source-rel>TAB<tree-rel>TAB<exec:0|1>. Exactly what copy mode installs
# under .claude/skills/repo/ and .claude/commands/repo/, plus the dispatcher,
# and nothing that is not payload (commands/repo/tests/ never ships). The
# caller enumerates the commands and reference guides and builds the Codex
# surface.
linked_payload_specs() {
  printf 'skills/repo/SKILL.md\tskills/repo/SKILL.md\t0\n'
  printf 'hooks/repo/guard-destructive.sh\tskills/repo/hooks/guard-destructive.sh\t1\n'
  printf 'hooks/repo/session-start-handoff.sh\tskills/repo/hooks/session-start-handoff.sh\t1\n'
  printf 'hooks/repo/agy-handoff.sh\tskills/repo/hooks/agy-handoff.sh\t1\n'
  printf 'hooks/repo/guard-agy-bridge.sh\tskills/repo/hooks/guard-agy-bridge.sh\t1\n'
  printf 'hooks/repo/dispatch.sh\thooks/dispatch.sh\t1\n'
  printf 'scripts/repo/repo-scrub-forks.sh\tskills/repo/scripts/repo-scrub-forks.sh\t1\n'
  printf 'scripts/repo/repo-org-policy.py\tskills/repo/scripts/repo-org-policy.py\t1\n'
  printf 'scripts/repo/repo-optimize-ci.py\tskills/repo/scripts/repo-optimize-ci.py\t1\n'
  printf 'scripts/repo/resync-installed.sh\tskills/repo/scripts/resync-installed.sh\t1\n'
}

# --- host side (--host) ------------------------------------------------------

# host_render_into <src-abs> <dest-abs> <exec:0|1> — render one payload file
# into the tree with the same `render` copy mode uses (so the bytes agree), and
# refuse a template placeholder outright (L4): a version tree is read by every
# consumer on the machine, so nothing in it may be rendered for one of them.
host_render_into() {
  local src="$1" dest="$2" is_exec="$3" ph
  for ph in "${RENDER_TEMPLATE_PLACEHOLDERS[@]}"; do
    if grep -qF "$ph" "$src"; then
      error "$src carries $ph: a version tree is shared by every consumer and cannot be rendered for one (INSTALLER-CONTRACT.md L4). Resolve the value at runtime instead."
    fi
  done
  render <"$src" >"$dest" || error "could not render $src"
  render_assert_no_placeholders "$dest" \
    || error "Unsubstituted template placeholder(s) in $dest: ${RENDER_LEAKED[*]}"
  if [[ "$is_exec" == 1 ]]; then chmod +x "$dest"; fi
  return 0
}

# host_stage_tree <dest-dir> — lay out the whole version tree under <dest-dir>:
# VERSION and layout_version at the top (L1), the payload, and the Codex
# surface pre-rendered once per version because it is the same for every
# consumer (L1/L4).
host_stage_tree() {
  local dest="$1" src_rel tree_rel is_exec guide cmd verb commands name
  mkdir -p "$dest/commands/repo" "$dest/skills/repo/hooks" "$dest/skills/repo/scripts" \
           "$dest/skills/repo/references" "$dest/hooks" "$dest/codex-skills/$CODEX_SKILL_SLUG"
  printf '%s\n' "$VERSION" >"$dest/VERSION"
  printf '%s\n' "$REPO_SKILLS_LINKED_LAYOUT_VERSION" >"$dest/layout_version"
  while IFS=$'\t' read -r src_rel tree_rel is_exec; do
    [[ -n "$src_rel" ]] || continue
    mkdir -p "$(dirname "$dest/$tree_rel")"
    host_render_into "$SOURCE_ROOT/$src_rel" "$dest/$tree_rel" "$is_exec"
  done < <(linked_payload_specs)
  for guide in "$SOURCE_ROOT"/skills/repo/references/*.md; do
    host_render_into "$guide" "$dest/skills/repo/references/${guide##*/}" 0
  done
  # The consumer's .agents/skills/repo link points to codex-skills itself.
  cp -R "$dest/skills/repo/references" "$dest/codex-skills/" || error "could not stage the Codex reference guides"
  commands="$(list_commands | sort -u)"
  while IFS= read -r cmd; do
    [[ -n "$cmd" ]] || continue
    host_render_into "$SOURCE_ROOT/commands/repo/$cmd.md" "$dest/commands/repo/$cmd.md" 0
  done <<<"$commands"
  if ! codex_skill_render "$SOURCE_ROOT/skills/repo/SKILL.md" "$commands" >"$dest/codex-skills/$CODEX_SKILL_SLUG/SKILL.md"; then
    error "Could not render codex-skills/$CODEX_SKILL_SLUG/SKILL.md: skills/repo/SKILL.md has no 'description' in its frontmatter, which the Agent Skills format requires."
  fi
  render_assert_no_placeholders "$dest/codex-skills/$CODEX_SKILL_SLUG/SKILL.md" \
    || error "Unsubstituted template placeholder(s) in codex-skills/$CODEX_SKILL_SLUG/SKILL.md: ${RENDER_LEAKED[*]}"
  while IFS= read -r verb; do
    [[ -n "$verb" ]] || continue
    name="$(codex_command_skill_name "$verb")"
    mkdir -p "$dest/codex-skills/$name"
    if ! codex_command_skill_render "$SOURCE_ROOT/commands/repo/$verb.md" >"$dest/codex-skills/$name/SKILL.md"; then
      error "Could not render codex-skills/$name/SKILL.md: commands/repo/$verb.md needs a 'description' in its frontmatter and a valid skill name."
    fi
    render_assert_no_placeholders "$dest/codex-skills/$name/SKILL.md" \
      || error "Unsubstituted template placeholder(s) in codex-skills/$name/SKILL.md: ${RENDER_LEAKED[*]}"
  done <<<"$commands"
  return 0
}

# host_stage_or_die <dest-dir> — stage the tree, or remove the staging directory
# and exit 1. host_stage_tree reports through `error`, which exits; run in a
# subshell so that exit is caught here and a failed render never leaves a
# half-written staging directory behind (under the link root or in $TMPDIR).
host_stage_or_die() {
  if ! ( host_stage_tree "$1" ); then
    rm -rf -- "$1"
    exit 1
  fi
}

# Compare entry types, stored execute bits, link targets and regular file
# contents without following links or consulting mount execution policy.
host_trees_equal() {
  python3 - "$1" "$2" <<'PY'
import filecmp
import os
import stat
import sys

def equal(left, right):
    a, b = os.lstat(left), os.lstat(right)
    if stat.S_IFMT(a.st_mode) != stat.S_IFMT(b.st_mode) or (a.st_mode ^ b.st_mode) & 0o111:
        return False
    if stat.S_ISLNK(a.st_mode):
        return os.readlink(left) == os.readlink(right)
    if stat.S_ISDIR(a.st_mode):
        return children_equal(left, right)
    return stat.S_ISREG(a.st_mode) and filecmp.cmp(left, right, shallow=False)

def children_equal(left, right):
    names = set(os.listdir(left))
    return names == set(os.listdir(right)) and all(
        equal(os.path.join(left, name), os.path.join(right, name)) for name in names)

sys.exit(0 if children_equal(sys.argv[1], sys.argv[2]) else 1)
PY
}

host_validate_channel_name() {  # <name>
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$1" != versions ]] \
    || error "'$1' is not a usable channel name (letters, digits, '.', '_' and '-' only; 'versions' is reserved)"
}

# Resolve the physical root. Only the host writer needs write access. The installer
# never calls sudo (L1): creating the root with the right owner is whoever
# administers the machine's step, and silently escalating would hide it.
linked_resolve_root() {
  if [[ -z "$LINK_ROOT" ]]; then
    LINK_ROOT="$DEFAULT_LINK_ROOT"
  fi
  # --link and --global only read the root; --host writes it.
  if [[ ( "$LINK" == true || "$GLOBAL" == true ) && ( ! -d "$LINK_ROOT" || ! -x "$LINK_ROOT" ) ]]; then
    error "cannot access link root $LINK_ROOT; mount the hosted payload and grant traversal access"
  fi
  if [[ ! -d "$LINK_ROOT" ]]; then
    error "link root $LINK_ROOT does not exist. Creating it is a one-time step for whoever administers this machine (this installer never calls sudo):
    sudo mkdir -p $(printf %q "$LINK_ROOT") && sudo chown -R \"$(id -u):$(id -g)\" $(printf %q "$LINK_ROOT")
  then re-run this command."
  fi
  LINK_ROOT="$(cd "$LINK_ROOT" && pwd -P)" || error "cannot enter link root $LINK_ROOT"
  if [[ "$LINK" != true && "$GLOBAL" != true && ! -w "$LINK_ROOT" ]]; then
    error "link root $LINK_ROOT is not writable by $(id -un) (this installer never calls sudo). Hand it to the installing user — a one-time step for whoever administers the machine:
    sudo chown -R \"$(id -u):$(id -g)\" $(printf %q "$LINK_ROOT")
  then re-run this command."
  fi
}

# host_channels_pointing_at <version-dir-name> — the channel symlinks under
# <root>/repo whose target is versions/<version>.
host_channels_pointing_at() {
  local v="$1" entry
  for entry in "$LINK_ROOT/$LINKED_TOOL"/* "$LINK_ROOT/$LINKED_TOOL"/.[!.]*; do
    [[ -L "$entry" ]] || continue
    [[ "$entry" -ef "$LINK_ROOT/$LINKED_TOOL/versions/$v" ]] && printf '%s\n' "${entry##*/}"
  done
  return 0
}

# Lock the existing root directory itself. The Python child and this shell
# share the open file description on fd 9, so the kernel keeps its flock
# through the entire host operation and releases it when the holder exits.
# No PID file to reclaim, and taking the lock leaves even an empty root intact.
host_lock_acquire() {
  exec 9<"$LINK_ROOT"
  python3 - "$LINK_ROOT" <<'PY'
import fcntl
import signal
import sys

def timed_out(signum, frame):
    sys.exit(f"Timed out waiting for another host operation on {sys.argv[1]}")

signal.signal(signal.SIGALRM, timed_out)
signal.alarm(60)
fcntl.flock(9, fcntl.LOCK_EX)
PY
}

# host_activate <version> <channel> — repoint a channel ATOMICALLY (L2): the
# new symlink is created beside the old one and rename(2)d over it, so a
# session always resolves a channel to a whole version tree. `ln -sfn` is not
# atomic and `mv -T` is GNU-only, so the rename is python3's os.replace.
# Activating a version with no tree fails and changes nothing; this same
# command is the rollback.
host_activate() {
  local v="$1" channel="$2" vdir chan tmp
  host_validate_channel_name "$channel"
  [[ "$v" =~ ^[0-9A-Za-z][0-9A-Za-z._-]*$ ]] || error "not a version: '$v'"
  vdir="$(linked_version_dir "$LINK_ROOT" "$v")"
  chan="$(linked_channel_dir "$LINK_ROOT" "$channel")"
  if [[ ! -f "$vdir/VERSION" ]]; then
    error "cannot activate $v: no version tree at $vdir (nothing changed). Install it first: install.sh --host --root $(printf %q "$LINK_ROOT") --channel $channel"
  fi
  if [[ -e "$chan" && ! -L "$chan" ]]; then
    error "$chan exists and is not a symlink — refusing to replace it (a channel is a symlink this installer creates; move that path aside first)"
  fi
  if [[ "$DRY_RUN" == true ]]; then
    info "Would point $channel -> versions/$v"
    return 0
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    error "moving a channel pointer needs python3 (one atomic rename(2); ln -sfn is not atomic and mv -T is GNU-only). Install python3 and re-run."
  fi
  mkdir -p "$LINK_ROOT/$LINKED_TOOL"
  tmp="$LINK_ROOT/$LINKED_TOOL/.channel-$channel.$$"
  rm -f -- "$tmp"
  ln -s "versions/$v" "$tmp" || error "could not stage the $channel pointer"
  if ! python3 -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$tmp" "$chan"; then
    rm -f -- "$tmp"
    error "could not move the $channel pointer into place (left unchanged)"
  fi
  success "Channel $channel -> versions/$v"
}

# host_list — each installed version and which channels point at it (L2).
host_list() {
  local entry v channels link any=false
  echo "Repo Skills host install: $LINK_ROOT/$LINKED_TOOL"
  echo "  versions:"
  if [[ -d "$LINK_ROOT/$LINKED_TOOL/versions" ]]; then
    for entry in "$LINK_ROOT/$LINKED_TOOL/versions"/*/; do
      entry="${entry%/}"
      [[ -d "$entry" ]] || continue
      if [[ ! -f "$entry/VERSION" ]]; then
        printf '    %-14s (not a version tree — left alone)\n' "${entry##*/}"
        continue
      fi
      v="$(tr -d '[:space:]' <"$entry/VERSION")"
      channels="$(host_channels_pointing_at "${entry##*/}" | tr '\n' ' ' | sed 's/ $//')"
      if [[ -n "$channels" ]]; then
        printf '    %-14s %s\n' "$v" "$channels"
      else
        printf '    %-14s (no channel)\n' "$v"
      fi
    done
    if [[ -z "$(ls "$LINK_ROOT/$LINKED_TOOL/versions" 2>/dev/null)" ]]; then
      echo "    (none)"
    fi
  else
    echo "    (none)"
  fi
  echo "  channels:"
  for entry in "$LINK_ROOT/$LINKED_TOOL"/*; do
    [[ -L "$entry" ]] || continue
    any=true
    link="$(readlink "$entry")"
    if [[ -f "$entry/VERSION" ]]; then
      printf '    %-14s -> %s (%s)\n' "${entry##*/}" "$link" "$(tr -d '[:space:]' <"$entry/VERSION")"
    else
      printf '    %-14s -> %s (dangling)\n' "${entry##*/}" "$link"
    fi
  done
  if [[ "$any" != true ]]; then echo "    (none)"; fi
  return 0
}

# Removing entries needs write access to their parent directories. Leave files
# alone and use find's default physical traversal to avoid following symlinks.
host_remove_tree() {
  if [[ -d "$1" ]]; then
    find "$1" -type d ! -perm -0200 -exec chmod u+w {} + || return 1
  fi
  rm -rf -- "$1"
}

# host_prune — remove version trees no channel points at (L2). A tree a channel
# points at is never removed; anything under versions/ that is not a tree this
# installer wrote (no VERSION) is reported and left alone. --dry-run lists.
host_prune() {
  local entry v channels removed=0 kept=0
  if [[ ! -d "$LINK_ROOT/$LINKED_TOOL/versions" ]]; then
    info "Nothing to prune: no versions under $LINK_ROOT/$LINKED_TOOL"
    return 0
  fi
  for entry in "$LINK_ROOT/$LINKED_TOOL/versions"/*/; do
    entry="${entry%/}"
    [[ -d "$entry" ]] || continue
    v="${entry##*/}"
    if [[ ! -f "$entry/VERSION" ]]; then
      warning "left alone (not a version tree this installer wrote): $entry"
      continue
    fi
    channels="$(host_channels_pointing_at "$v" | tr '\n' ' ' | sed 's/ $//')"
    if [[ -n "$channels" ]]; then
      info "kept $v (pointed at by: $channels)"
      kept=$((kept + 1))
      continue
    fi
    if [[ "$DRY_RUN" == true ]]; then
      echo "Would remove version tree $v ($entry)"
      removed=$((removed + 1))
    else
      host_remove_tree "$entry" || { warning "could not remove $entry"; continue; }
      success "Removed version tree $v"
      removed=$((removed + 1))
    fi
  done
  if [[ "$DRY_RUN" == true ]]; then
    info "Prune: would remove $removed, keep $kept (a tree a channel points at is never removed)"
  else
    success "Prune: removed $removed, kept $kept (a tree a channel points at is never removed)"
  fi
  return 0
}

# host_install — place this source's version tree (L1). Immutable: an existing
# tree is compared byte-for-byte against a tree staged OUTSIDE the root (so a
# no-op re-run does not touch so much as a directory mtime under it) and either
# reported unchanged or refused — never rewritten, because a session may be
# executing it. A new tree is staged as a sibling and rename(2)d into place, so
# a reader sees no tree or the whole tree, never a partial one.
host_install() {
  local tree stage
  tree="$(linked_version_dir "$LINK_ROOT" "$VERSION")"
  if [[ -d "$tree" ]]; then
    stage="$(mktemp -d "${TMPDIR:-/tmp}/repo-skills-host.XXXXXX")"
    host_stage_or_die "$stage"
    if host_trees_equal "$stage" "$tree"; then
      rm -rf -- "$stage"
      success "Version tree $tree is unchanged (byte-identical; immutable — nothing written)"
    else
      rm -rf -- "$stage"
      error "version tree $tree already exists and differs from this source, and a version tree is immutable: a session may be executing it, so it is never rewritten in place. Host the new release under its own VERSION, or remove the old tree once no channel points at it: install.sh --host --root $(printf %q "$LINK_ROOT") --prune"
    fi
  elif [[ "$DRY_RUN" == true ]]; then
    stage="$(mktemp -d "${TMPDIR:-/tmp}/repo-skills-host.XXXXXX")"
    host_stage_or_die "$stage"
    echo "Would write version tree: $tree/"
    ( cd "$stage" && find . -type f | LC_ALL=C sort | sed 's|^\./|  |' )
    rm -rf -- "$stage"
    if [[ -n "$LINK_CHANNEL" ]]; then
      # Printed here rather than via host_activate: the tree this dry run
      # describes does not exist yet, which host_activate is right to refuse.
      echo "Would point $LINK_CHANNEL -> versions/$VERSION"
    fi
    return 0
  else
    mkdir -p "$LINK_ROOT/$LINKED_TOOL/versions"
    stage="$LINK_ROOT/$LINKED_TOOL/versions/.staging-$VERSION.$$"
    host_remove_tree "$stage"
    host_stage_or_die "$stage"
    if ! chmod -R a-w "$stage"; then
      host_remove_tree "$stage"
      error "could not make the staged version tree read-only at $stage"
    fi
    if [[ -e "$tree" ]] || ! mv -- "$stage" "$tree" 2>/dev/null || [[ -d "$stage" ]]; then
      host_remove_tree "$stage"
      error "could not move the staged tree into place at $tree (a concurrent install may have created it; re-run to verify it)"
    fi
    success "Wrote version tree $tree ($(cd "$tree" && find . -type f | wc -l | tr -d ' ') files; immutable)"
  fi
  if [[ -n "$LINK_CHANNEL" ]]; then
    host_activate "$VERSION" "$LINK_CHANNEL"
  fi
  return 0
}

# host_mode — `install.sh --host ...`: never touches a consumer repo.
host_mode() {
  if [[ -n "$TARGET" ]]; then
    error "--host takes no consumer argument (got '$TARGET'): it installs the payload into the link root for the whole machine. To link a consumer, run: install.sh --link '$TARGET'"
  fi
  if [[ "$DEV" == true ]]; then
    error "--host cannot be combined with --dev (--dev symlinks one machine's source clone for live editing; the version tree is a rendered, immutable install)"
  fi
  if [[ -n "$SKILLS_FILTER" ]]; then
    error "--host cannot be combined with --skills= (a version tree is always the whole payload)"
  fi
  if [[ "$LINK" == true ]]; then
    error "--host and --link are separate invocations: --host once per machine, --link once per consumer repo"
  fi
  if [[ "$SHELL_WRAPPER" == true ]]; then
    error "--host cannot be combined with --shell-wrapper (the shell wrapper is a per-user, copy-mode opt-in)"
  fi
  if [[ "$CODEX" != true ]]; then
    error "--host cannot be combined with --no-codex (the version tree always carries every surface; --no-codex is a --link option)"
  fi
  if [[ "$NO_GUARD" == true ]]; then
    error "--host cannot be combined with --no-guard (the guard opt-out is a per-consumer choice: install.sh --link --no-guard)"
  fi
  if [[ -n "$ACTIVATE" ]]; then
    if [[ -z "$LINK_CHANNEL" ]]; then
      error "--activate requires --channel: it moves ONE channel's pointer (example: --activate $VERSION --channel stable)"
    fi
    if [[ "$HOST_PRUNE" == true ]]; then
      error "--activate and --prune are separate actions; run them separately"
    fi
  fi
  if [[ -n "$LINK_CHANNEL" ]]; then host_validate_channel_name "$LINK_CHANNEL"; fi
  linked_resolve_root
  if [[ "$DRY_RUN" != true && "$LIST_REQUESTED" != true ]]; then
    host_lock_acquire
  fi
  if [[ "$HOST_PRUNE" == true ]]; then host_prune; exit 0; fi
  if [[ "$LIST_REQUESTED" == true && -z "$ACTIVATE" ]]; then host_list; exit 0; fi
  if [[ -n "$ACTIVATE" ]]; then host_activate "$ACTIVATE" "$LINK_CHANNEL"; exit 0; fi
  host_install
  exit 0
}

# --- consumer side (--link) --------------------------------------------------

# linked_metadata_field <file> <field> — a string field of a metadata file.
linked_metadata_field() {
  local f="$1" k="$2"
  if [[ -f "$f" ]]; then
    if command -v jq >/dev/null 2>&1; then
      jq -r --arg k "$k" 'if (.[$k]? | type) == "string" then .[$k] else empty end' "$f" 2>/dev/null || true
    else
      sed -n "s/.*\"$k\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$f" | head -n1
    fi
  fi
  return 0
}

# linked_metadata_is_linked <file> — true when it records `"mode": "linked"`.
linked_metadata_is_linked() {
  [[ -f "$1" ]] && grep -q '"mode"[[:space:]]*:[[:space:]]*"linked"' "$1"
}

# linked_cmd <event> <what> — the version-independent, FAIL-CLOSED command wired
# into settings.json (L6): it names the channel's dispatcher and an event, never
# a shipped hook file, and when the dispatcher is missing or unexecutable it
# prints a message naming the link root and the --host command and exits 2 —
# Claude Code uses that status for a blocking hook error. Antigravity
# PreToolUse needs a JSON deny response from a successful command.
linked_cmd() {
  local quoted_path repair message denial
  quoted_path="$(jq -nr --arg path "$LINKED_DISPATCH_PATH" '$path | @sh')"
  printf -v repair 'install.sh --host --root %q --channel %q' "$LINK_ROOT" "$LINK_CHANNEL"
  if [[ "$1" == agy:* ]]; then
    message="Repo Skills: $2 is unavailable from the '$LINK_CHANNEL' channel at link root $LINK_ROOT. Check the dispatcher at $LINKED_DISPATCH_PATH. Install the host payload on this machine: $repair"
    if [[ "$1" == agy:PreToolUse ]]; then
      denial="$(jq -nc --arg reason "$message" '{decision:"deny",reason:$reason}')"
      printf 'd=%s; if [ -x "$d" ] && out=$("$d" agy:PreToolUse); then printf "%%s\\n" "$out"; else printf "%%s\\n" %s; fi' \
        "$quoted_path" "$(jq -nr --arg json "$denial" '$json | @sh')"
    else
      printf 'd=%s; if [ -x "$d" ]; then "$d" agy:HandoffPointer && exit 0; fi; printf "%%s\\n" %s >&2; exit 2' \
        "$quoted_path" "$(jq -nr --arg msg "$message" '$msg | @sh')"
    fi
    return
  fi
  message="Repo Skills: $2 fails closed — the '$LINK_CHANNEL' channel is missing from link root $LINK_ROOT (no $LINKED_DISPATCH_PATH). Install the host payload on this machine: $repair"
  printf 'd=%s; if [ -x "$d" ]; then exec "$d" %s; else printf "%%s\\n" %s >&2; exit 2; fi' \
    "$quoted_path" "$1" "$(jq -nr --arg msg "$message" '$msg | @sh')"
}

# linked_hook_additions <settings> <previous-dispatch> — print the dispatchers a
# link adds to <settings>, in wiring order, as one JSON array of {key, matcher,
# command}. <settings> is the staged file, after the entries the link replaces
# were removed from it: what is still wired there is what decides.
#
# Coexistence: a matcher is left to a DIFFERENT hook already wired for it
# (another tool's guard, a hand-wired handoff hook). Fails when an entry the
# link replaces is still there (the previous channel's dispatcher or, when a
# copy install is being converted, the copied hook in any of its spellings): a
# malformed neighbour can defeat the removal, and adding a dispatcher beside
# the entry it replaces would run the hook twice.
linked_hook_additions() {
  local settings="$1" previous="$2" guard=false copy='{}'
  if [[ "$GUARD_POLICY" != disabled ]]; then guard=true; fi
  if [[ "$LINKED_SWITCH_FROM_COPY" == true ]]; then
    copy="$(jq -nc '{PreToolUse: $ARGS.positional[0:2], SessionStart: $ARGS.positional[2:4]}' --args \
      "$HOOK_CMD" "$TARGET/$HOOK_INSTALL_REL" "$SESSIONSTART_HOOK_CMD" "$TARGET/$SESSIONSTART_HOOK_INSTALL_REL")"
  fi
  jq -c --arg previous "$previous" --argjson guard "$guard" --argjson copy "$copy" \
     --arg guard_cmd "$(linked_cmd PreToolUse "the destructive-command guard")" \
     --arg handoff_cmd "$(linked_cmd SessionStart "the session-start handoff hook")" \
     "$LINKED_HOOK_JQ"'
        def covers($m): (.matcher // "") as $pattern |
          ($pattern == "" or $pattern == "*" or ($m | try test("^(" + $pattern + ")$") catch false));
        def foreign($re): (.hooks // []) | any(.[]?; ((.command // "") | test($re)));
        def replaced($key): . as $hook | try (linked_dispatch($previous) or
          any(($copy[$key] // [])[]; . as $c | $hook | is_ours($c))) catch false;
        def left($key): any((.hooks[$key]? // [])[]? | (.hooks? // [])[]?; replaced($key));
        . as $settings
        | if left("PreToolUse") or left("SessionStart")
          then error("an entry this link replaces could not be removed") else . end
        | [ (if $guard then {key: "PreToolUse", matcher: "Bash", re: "guard-destructive\\.sh", command: $guard_cmd} else empty end),
            ($ARGS.positional[] | {key: "SessionStart", matcher: ., re: "session-start-handoff\\.sh", command: $handoff_cmd}) ]
        | map(. as $want
            | select((try (($settings.hooks[$want.key] // [])
                           | any(.[]?; covers($want.matcher) and foreign($want.re)))
                      catch false) | not)
            | del(.re))
      ' "$settings" --args "${SESSIONSTART_SOURCES[@]}"
}

# linked_additions_matchers <additions> <hook-key> — the matchers the list wires
# under that key, space-separated; empty when it wires none.
linked_additions_matchers() {
  jq -r --arg key "$2" '[.[] | select(.key == $key) | .matcher] | join(" ")' <<<"$1"
}

# linked_merge_hooks <additions> — settings on stdin, the same settings with the
# whole list merged on stdout: each command is appended to its existing matcher
# block, else the block is created; nothing else in the file is touched. Fails
# on settings whose hooks are not matcher lists.
linked_merge_hooks() {
  jq --argjson additions "$1" '
        reduce $additions[] as $add (.;
          .hooks //= {} | .hooks[$add.key] //= [] |
          if (.hooks[$add.key] | any(.[]?; .matcher == $add.matcher))
          then .hooks[$add.key] |= map(
            if .matcher == $add.matcher
            then .hooks = ((.hooks // []) + [{type: "command", command: $add.command}])
            else . end)
          else .hooks[$add.key] += [{matcher: $add.matcher, hooks: [{type: "command", command: $add.command}]}]
          end)
      '
}

# linked_stage_settings points TMPDIR at the directory its caller cleans up.
# Give mktemp the full template because bare mktemp can ignore TMPDIR on macOS.
linked_settings_tmp() {
  mktemp "${TMPDIR:-/tmp}/repo-settings.XXXXXX"
}

# linked_unwire_settings <settings> <dispatch-path> — remove every entry that
# names the dispatcher (PreToolUse and SessionStart), pruning containers that
# become empty. Also the linked -> copy switch's cleanup.
linked_unwire_settings() {
  local settings="$1" l="$2" tmp
  [[ -n "$l" && -f "$settings" ]] || return 0
  jq -se 'length == 1 and (.[0] | type == "object")' "$settings" >/dev/null || error "invalid settings in $settings"
  if ! jq -e --arg l "$l" "$LINKED_HOOK_JQ"'
        any( (.hooks.PreToolUse // [])[], (.hooks.SessionStart // [])[];
             any((.hooks // [])[]?; linked_dispatch($l)))
      ' "$settings" >/dev/null 2>&1; then
    return 0
  fi
  tmp="$(linked_settings_tmp)" || return 1
  if jq --arg l "$l" "$LINKED_HOOK_JQ"'
        def ours: linked_dispatch($l);
        def strip: [ .[] | if ((.hooks // []) | any(.[]?; ours))
            then (.hooks |= map(select(ours | not)))
                 | if (.hooks | length) == 0 then empty else . end
            else . end ];
        if (.hooks.PreToolUse | type) == "array" then .hooks.PreToolUse |= strip else . end
        | if (.hooks.SessionStart | type) == "array" then .hooks.SessionStart |= strip else . end
        | if ((.hooks.PreToolUse // []) | length) == 0 then .hooks |= del(.PreToolUse) else . end
        | if ((.hooks.SessionStart // []) | length) == 0 then .hooks |= del(.SessionStart) else . end
        | if (.hooks | length) == 0 then del(.hooks) else . end
      ' "$settings" >"$tmp"; then
    mv "$tmp" "$settings" || return 1
    success "Removed the linked Repo Skills dispatcher entries from .claude/settings.json"
  else
    rm -f "$tmp"
    warning "Failed to update $settings — left unchanged"
    return 1
  fi
  return 0
}

# settings_strip_copy_hook <settings> <hook-key> <cmd> <abs-spelling> <label> —
# remove the COPY-MODE entry (bare, double-quoted, or absolute spelling) and
# prune containers that become empty. The copy -> linked switch uses it so the
# consumer never carries both wirings.
settings_strip_copy_hook() {
  local settings="$1" key="$2" c="$3" abs="$4" label="$5" tmp
  if [[ ! -f "$settings" ]]; then return 0; fi
  if ! jq -e --arg key "$key" --arg c "$c" --arg abs "$abs" "$GUARD_IS_OURS_JQ"'
        (.hooks[$key] // []) | any(.[]?; (.hooks // []) | any(.[]?; is_ours($c) or is_ours($abs)))
      ' "$settings" >/dev/null 2>&1; then
    return 0
  fi
  tmp="$(linked_settings_tmp)" || return 1
  if jq --arg key "$key" --arg c "$c" --arg abs "$abs" "$GUARD_IS_OURS_JQ"'
        .hooks[$key] |= [ .[]
          | if ((.hooks // []) | any(.[]?; is_ours($c) or is_ours($abs)))
            then (.hooks |= map(select((is_ours($c) or is_ours($abs)) | not)))
                 | if (.hooks | length) == 0 then empty else . end
            else . end ]
        | if ((.hooks[$key] // []) | length) == 0 then .hooks |= del(.[$key]) else . end
        | if (.hooks | length) == 0 then del(.hooks) else . end
      ' "$settings" >"$tmp"; then
    mv "$tmp" "$settings" || return 1
    info "Removed the copy-mode $label from .claude/settings.json"
  else
    rm -f "$tmp"
    warning "Failed to update $settings — left unchanged"
    return 1
  fi
  return 0
}

# linked_stage_settings <staged> <previous-dispatch> <settings> <original> —
# build in <staged> the settings.json this link publishes: the consumer's file
# at <settings> (see linked_settings_path), without the entries the link
# replaces, with the dispatchers it adds. linked_apply publishes the result and
# --dry-run reports it, so the preview cannot disagree with the run. <original>
# gets the exact bytes this was built from, and stays absent when there is no
# file yet, so that linked_apply can tell whether the file changed since.
# Sets LINKED_ADDITIONS (see linked_hook_additions) and LINKED_UNWIRED (true
# when entries were removed). Exits through error() on settings a link cannot
# edit; the consumer's own file is only ever read here.
LINKED_ADDITIONS='[]'
LINKED_UNWIRED=false
linked_stage_settings() {
  local staged="$1" previous="$2" settings="$3" original="$4" merged
  # Keep the removal helpers' mktemp files and the merge in the same private
  # directory as the staged settings. link_mode owns cleanup even on a signal.
  local -x TMPDIR="${staged%/*}"
  local unusable="could not prepare the hooks in $SETTINGS_JSON. It must hold one JSON object whose hooks are lists of matcher blocks, each with a list of hook objects. Fix the file and re-run"
  # Opening a FIFO or a device can block forever, so look before reading.
  if [[ -f "$settings" ]]; then
    # Keep mktemp's private, writable mode. A read-only copy makes mv prompt
    # on a terminal, and the preview hides that prompt.
    { cat <"$settings" >"$original" && cat <"$original" >"$staged"; } || error "could not read $SETTINGS_JSON"
  elif [[ -e "$settings" || -L "$settings" ]]; then
    error "$SETTINGS_JSON is not a regular file or a link to one"
  else
    echo '{}' >"$staged" || error "could not stage $SETTINGS_JSON"
  fi
  jq -se 'length == 1 and (.[0] | type == "object")' "$staged" >/dev/null || error "invalid settings in $SETTINGS_JSON"
  linked_unwire_settings "$staged" "$previous" || error "$unusable"
  if [[ "$LINKED_SWITCH_FROM_COPY" == true ]]; then
    settings_strip_copy_hook "$staged" PreToolUse "$HOOK_CMD" "$TARGET/$HOOK_INSTALL_REL" "PreToolUse guard entry" || error "$unusable"
    settings_strip_copy_hook "$staged" SessionStart "$SESSIONSTART_HOOK_CMD" "$TARGET/$SESSIONSTART_HOOK_INSTALL_REL" "SessionStart handoff entry" || error "$unusable"
  fi
  LINKED_UNWIRED=false
  if [[ -f "$original" ]] && ! cmp -s "$staged" "$original"; then LINKED_UNWIRED=true; fi
  LINKED_ADDITIONS="$(linked_hook_additions "$staged" "$previous")" || error "$unusable"
  [[ "$LINKED_ADDITIONS" != '[]' ]] || return 0
  merged="$(linked_settings_tmp)" || error "could not stage $SETTINGS_JSON"
  linked_merge_hooks "$LINKED_ADDITIONS" <"$staged" >"$merged" || error "$unusable"
  mv "$merged" "$staged" || error "$unusable"
}

# linked_foreign_files <abs-dir> <consumer-rel> — print every file under a
# copied directory that Repo Skills did not ship (L3). Payload names come from
# the same enumeration the host install stages, plus this tool's own
# bookkeeping and runtime output; a consumer-local command, a hook, or any
# other file is foreign: a link would hide it, so it must be moved out first.
linked_foreign_files() {
  local dir="$1" rel="$2" f tree_rel
  local -a payload_paths=()
  if [[ "$rel" == .claude/skills/repo ]]; then
    while IFS=$'\t' read -r _ tree_rel _; do
      payload_paths+=("$tree_rel")
    done < <(linked_payload_specs)
  fi
  (cd "$dir" && find . -mindepth 1 -print0) | while IFS= read -r -d '' f; do
    f="${f#./}"
    if [[ -d "$dir/$f" && ! -L "$dir/$f" ]]; then
      case "$rel/$f" in
        .claude/skills/repo/hooks|.claude/skills/repo/scripts|.claude/skills/repo/logs|.claude/skills/repo/logs/*|"$CODEX_SKILL_REL/references") continue ;;
        .claude/skills/repo/references) [[ -d "$SOURCE_ROOT/skills/repo/references" ]] && continue ;;
      esac
    elif [[ -f "$dir/$f" || -L "$dir/$f" ]]; then
      if retired_historical_source_rel "$rel/$f" >/dev/null; then
        if ! retired_file_is_owned "$TARGET" "$rel/$f" "$SOURCE_ROOT"; then printf '%s/%s\n' "$rel" "$f"; fi
        continue
      fi
      case "$rel" in
        .claude/commands/repo)
          [[ "$f" != */* && "$f" == *.md && -f "$SOURCE_ROOT/commands/repo/$f" ]] && continue ;;
        .claude/skills/repo)
          # Match the full destination. The host's hooks/dispatch.sh is outside the skill.
          for tree_rel in "${payload_paths[@]}"; do
            [[ "$tree_rel" == "skills/repo/$f" ]] && continue 2
          done
          case "$f" in
            install-metadata.json|.install-local.json|config.json|resync-ignore|logs/*) continue ;;
            references/*.md)
              [[ "${f#references/}" != */* && -f "$SOURCE_ROOT/skills/repo/references/${f#references/}" ]] && continue ;;
          esac ;;
        "$CODEX_SKILL_REL")
          case "$f" in
            SKILL.md|install-metadata.json) continue ;;
            references/*.md)
              [[ "${f#references/}" != */* && ( -f "$SOURCE_ROOT/commands/repo/${f#references/}" || -f "$SOURCE_ROOT/skills/repo/references/${f#references/}" ) ]] && continue ;;
          esac ;;
        "$CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX"*)
          [[ "$f" == SKILL.md ]] && continue ;;
      esac
    fi
    printf '%s/%s\n' "$rel" "$f"
  done
}

# linked_scan_targets — classify each link destination before anything is
# written: already a link of ours (re-link), a copied directory of ours (mode
# switch), or a refusal — a symlink to somewhere that is not a channel, or a
# directory holding files this tool did not ship (named, per L3).
# LINKED_MOVED_LINKS gets the links of ours that this run removes or points
# elsewhere. Unlike a copied directory, one of those does not make it a switch.
LINKED_SWITCH_FROM_COPY=false
LINKED_COPY_DIRS=()
LINKED_MOVED_LINKS=()
linked_scan_targets() {
  local rel sub p foreign dir unknown=""
  while IFS=$'\t' read -r rel sub; do
    p="$TARGET/$rel"
    if [[ -L "$p" ]]; then
      if linked_surface_channel "$TARGET" "$rel" >/dev/null; then
        if [[ "$CODEX" != true && "$rel" == "$CODEX_SKILL_REL" ]] ||
           [[ "$(readlink "$p")" != "$LINKED_CHANNEL_HOME/$sub" ]]; then
          LINKED_MOVED_LINKS+=("$p")
        fi
        continue
      fi
      if [[ "$CODEX" != true && "$rel" == "$CODEX_SKILL_REL" ]]; then continue; fi
      error "$rel is a symlink to '$(readlink "$p")', which is not a Repo Skills channel directory — refusing to replace it."
    fi
    if [[ "$CODEX" != true && "$rel" == "$CODEX_SKILL_REL" ]] && ! codex_skill_is_managed "$p/SKILL.md"; then continue; fi
    if [[ -d "$p" ]]; then
      if [[ "$rel" == "$CODEX_SKILL_REL" && -f "$p/SKILL.md" ]] && ! codex_skill_is_managed "$p/SKILL.md"; then
        if foreign="$(codex_skill_linked_parent "$p/SKILL.md")"; then
          error "$rel is reached through the symlink ${foreign#"$TARGET"/}, so it belongs to wherever that points. Remove that link before linking the Codex surface, or pass --no-codex."
        fi
        error "$rel/SKILL.md carries no Repo Skills marker. Move or rename that skill before linking the Codex surface, or pass --no-codex."
      fi
      LINKED_COPY_DIRS+=("$p")
    elif [[ -e "$p" ]]; then
      error "$rel exists and is not a directory; refusing to replace it"
    fi
  done < <(linked_link_specs)
  for dir in "$TARGET/$CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX"*/; do
    dir="${dir%/}"
    [[ -d "$dir" && ! -L "$dir" ]] || continue
    if codex_skill_is_managed "$dir/SKILL.md"; then LINKED_COPY_DIRS+=("$dir"); fi
  done
  for dir in ${LINKED_COPY_DIRS[@]+"${LINKED_COPY_DIRS[@]}"}; do
    LINKED_SWITCH_FROM_COPY=true
    foreign="$(linked_foreign_files "$dir" "${dir#"$TARGET"/}")" || error "could not inventory $dir"
    if [[ -n "$foreign" ]]; then
      unknown+="${unknown:+$'\n'}$foreign"
    fi
  done
  [[ -z "$unknown" ]] || error "The copied directories hold files Repo Skills did not ship. Move them before linking:
$unknown"
}

# Logs are consumer data. The no-clobber merge below is lossless only if
# duplicate paths are identical. Inspect both trees before moving any state.
linked_check_log_merge() {
  local source="$TARGET/.claude/skills/repo/logs" dest="$TARGET/.repo/logs" rel
  [[ ! -L "$TARGET/.claude/skills/repo" && -d "$source" && ( -e "$dest" || -L "$dest" ) ]] || return 0
  (cd "$source" && find . -print0) | while IFS= read -r -d '' rel; do
    local a="$source/$rel" b="$dest/$rel"
    [[ "$rel" != . ]] || b="$dest"
    [[ -e "$b" || -L "$b" ]] || continue
    if [[ -L "$a" || -L "$b" ]]; then
      [[ -L "$a" && -L "$b" && "$(readlink "$a")" == "$(readlink "$b")" ]] && continue
    elif [[ -d "$a" && -d "$b" ]] || { [[ -f "$a" && -f "$b" ]] && cmp -s "$a" "$b"; }; then
      continue
    fi
    error "different consumer log entries at $a and $b; merge them before linking"
  done
}

# linked_migrate_copy_state — the per-consumer files that lived inside
# .claude/skills/repo/ move to the repo-owned .repo/ before that directory
# becomes a link (L5/L8): the guard's config.json and the hooks' logs/. The
# guard reads .repo/config.json first in every mode, so nothing is lost.
linked_migrate_copy_state() {
  local copy_cfg="$TARGET/.claude/skills/repo/config.json" repo_cfg="$TARGET/.repo/config.json"
  local copy_logs="$TARGET/.claude/skills/repo/logs" repo_logs="$TARGET/.repo/logs"
  [[ ! -L "$TARGET/.claude/skills/repo" ]] || return 0
  if [[ -f "$copy_cfg" ]]; then
    mkdir -p "$TARGET/.repo"
    mv -- "$copy_cfg" "$repo_cfg" || error "could not move config.json to .repo/config.json"
    info "Moved .claude/skills/repo/config.json -> .repo/config.json (consumer-owned; the guard reads it first in every mode)"
  fi
  if [[ -d "$copy_logs" ]]; then
    mkdir -p "$TARGET/.repo"
    if [[ ! -e "$repo_logs" ]]; then
      mv -- "$copy_logs" "$repo_logs" || error "could not migrate $copy_logs"
      info "Moved the hook logs to .repo/logs/"
    else
      cp -Rp -n -- "$copy_logs/." "$repo_logs/" || error "could not merge $copy_logs"
      info "Merged the hook logs into .repo/logs/"
    fi
  fi
  return 0
}

# linked_write_claude_md_block — the REPO-SKILLS pointer, stating NO version
# (L8): the version in force is whatever the channel points at, so a version
# here would go stale on the next --activate. Same marker surgery as copy mode.
linked_write_claude_md_block() {
  local claude_md="$TARGET/CLAUDE.md" block_file
  block_file="$(mktemp)"
  {
    echo "$MARKER_BEGIN"
    echo "This repository has [Repo Skills](https://github.com/2AMLogic/repo) installed in **linked"
    echo "mode** — general repository hygiene and environment commands invoked as \`/repo:<command>\`."
    echo "The \`.claude/commands/repo\` symlink points into the \`$LINK_CHANNEL\` channel of this"
    echo "machine's link root. The active channel determines the installed version."
    echo "Run \`/repo:help\` for the command list. Managed by \`install.sh --link\` — edit outside the markers only."
    echo "$MARKER_END"
  } >"$block_file"
  if [[ -f "$claude_md" ]] && grep -qF "$MARKER_BEGIN" "$claude_md"; then
    if claude_md_block_rewrite "$claude_md" "$MARKER_BEGIN" "$MARKER_END" "$block_file"; then
      info "Backed up CLAUDE.md to $CLAUDE_MD_BLOCK_BACKUP before rewriting"
      success "Updated REPO-SKILLS block in CLAUDE.md (linked mode, no version)"
    else
      rm -f "$block_file"
      warning "Refusing to update the REPO-SKILLS block in $claude_md: $CLAUDE_MD_BLOCK_ERROR"
      error "Could not safely update the REPO-SKILLS block; fix the markers in $claude_md by hand (the links are in place)."
    fi
  else
    if [[ -s "$claude_md" ]]; then echo "" >>"$claude_md"; fi
    cat "$block_file" >>"$claude_md"
    success "Appended REPO-SKILLS block to CLAUDE.md (linked mode, no version)"
  fi
  rm -f "$block_file"
  return 0
}

agents_pointer_visible() {
  [[ -f "$TARGET/AGENTS.md" && ! -L "$TARGET/AGENTS.md" && ! "$TARGET/CLAUDE.md" -ef "$TARGET/AGENTS.md" ]] &&
    ! git -C "$TARGET" check-ignore -q "$1" 2>/dev/null
}

linked_write_agents_md_block() {
  local agy_discovery="$1" agents_md="$TARGET/AGENTS.md" block_file
  # Check the link itself. Git cannot resolve a pathspec inside a symlink.
  if ! agents_pointer_visible "$CODEX_SKILL_REL"; then
    clear_agents_md_block
    return 0
  fi
  block_file="$(mktemp)"
  {
    echo "$MARKER_BEGIN"
    echo "This repository has [Repo Skills](https://github.com/2AMLogic/repo) installed in **linked"
    echo "mode** for repository hygiene and environment workflows."
    echo "In Codex CLI, use \`\$repo-<command>\`. Run \`\$repo-help\` for the command list."
    if [[ "$agy_discovery" == true ]]; then
      echo "In Antigravity CLI (\`agy\`), use \`/repo-<command>\`. Run \`/repo-help\` for the command list."
    fi
    echo "\`.agents/skills/repo\` is a committed symlink into the \`$LINK_CHANNEL\` channel of this machine's link root."
    echo "The active channel determines the installed version. Managed by \`install.sh --link\` — edit outside the markers only."
    echo "$MARKER_END"
  } >"$block_file"
  write_markdown_marker_block "$agents_md" "AGENTS.md" "$block_file"
  rm -f "$block_file"
}

# linked_warn_gitignored_links — C9 for a linked consumer: the links ARE the
# payload and are meant to be committed; one hidden by .gitignore exists on
# disk here and nowhere else. A warning, never a failure.
linked_warn_gitignored_links() {
  local rel sub rule
  if ! git -C "$TARGET" rev-parse --git-dir >/dev/null 2>&1; then return 0; fi
  while IFS=$'\t' read -r rel sub; do
    if [[ "$CODEX" != true && "$rel" == "$CODEX_SKILL_REL" ]]; then continue; fi
    if git -C "$TARGET" check-ignore -q "$rel" 2>/dev/null; then
      rule="$(git -C "$TARGET" check-ignore -v "$rel" 2>/dev/null | cut -f1)"
      warning "$rel is hidden by this repo's .gitignore${rule:+ (rule: $rule)} — a linked install is meant to be COMMITTED."
      warning "The link exists on disk but git will never track it, so no other checkout will have it."
    fi
  done < <(linked_link_specs)
  return 0
}

# linked_walk <absolute-path> — set LINKED_WALKED to the physical path that a path
# leads to, following links one entry at a time as the kernel does; entries at the
# end may be missing. LINKED_WALKED_CHANGED describes the first entry on the way
# that this run removes or points elsewhere, a copied directory or a link of ours:
# a path can pass through one (a second link in it, or a `..` after it) to a file
# that survives, and lead nowhere, or to another file, once the run is done. Fails
# when a link cannot be read. The results are variables because $(...) drops a
# newline that ends a name, and the shorter name can be another entry.
LINKED_WALKED=""
LINKED_WALKED_CHANGED=""
linked_walk() {
  local rest="$1" part link d hops=0
  LINKED_WALKED=""
  LINKED_WALKED_CHANGED=""
  while [[ -n "$rest" ]]; do
    part="${rest%%/*}"
    if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
    case "$part" in
      ''|.) continue ;;
      ..) LINKED_WALKED="${LINKED_WALKED%/*}"; continue ;;
    esac
    part="$LINKED_WALKED/$part"
    for d in ${LINKED_COPY_DIRS[@]+"${LINKED_COPY_DIRS[@]}"}; do
      if [[ -z "$LINKED_WALKED_CHANGED" && "$part" -ef "$d" ]]; then
        LINKED_WALKED_CHANGED="the copied ${d#"$TARGET"/} that linking removes"
      fi
    done
    for d in ${LINKED_MOVED_LINKS[@]+"${LINKED_MOVED_LINKS[@]}"}; do
      # -ef follows a link, and the channel behind it stays, so look for the link
      # itself: its directory and its name, in any case as macOS ignores that.
      if [[ -z "$LINKED_WALKED_CHANGED" && "${part%/*}/" -ef "${d%/*}/" && "${part##*/}" == [Rr][Ee][Pp][Oo] ]]; then
        LINKED_WALKED_CHANGED="the link ${d#"$TARGET"/} that linking removes or points elsewhere"
      fi
    done
    if [[ ! -L "$part" ]]; then LINKED_WALKED="$part"; continue; fi
    hops=$((hops + 1))
    [[ "$hops" -le 40 ]] || return 1
    # The dot protects a newline that ends the target. -n, as without it readlink
    # adds one of its own, but on macOS only if the target has none.
    link="$(readlink -n "$part" && echo .)" || return 1
    link="${link%.}"
    if [[ "$link" == /* ]]; then LINKED_WALKED=""; fi
    rest="$link/$rest"
  done
}

# linked_inside_target <physical-path> — whether it is $TARGET or below it.
linked_inside_target() {
  local path="$1"
  until [[ "${path:-/}" -ef "$TARGET" ]]; do
    [[ -n "$path" ]] || return 1
    path="${path%/*}"
  done
}

# linked_settings_path — set LINKED_SETTINGS to the physical path of the file a
# link merges its hooks into: settings.json, or the regular file in this checkout
# that a settings.json symlink resolves to. The consumer owns that link (L8), so
# the merge goes through it and never replaces it. Fails, with the reason in
# LINKED_SETTINGS_PROBLEM, where the merge could not last or is not ours to make:
# .claude is outside the checkout, wherever settings.json leads from there; the
# file is outside it, or not a regular file; the way there cannot be read, or
# depends on a directory or link that this run removes or points elsewhere; or the
# file is, or could become, one this link writes for itself, even if neither exists
# yet.
LINKED_SETTINGS=""
LINKED_SETTINGS_PROBLEM=""
linked_settings_path() {
  local parent="${SETTINGS_JSON%/*}" path rel
  LINKED_SETTINGS=""
  LINKED_SETTINGS_PROBLEM="a link on the way to $SETTINGS_JSON cannot be read, so its hooks cannot be merged. Repair that link, or replace it with a regular file or directory."
  linked_walk "$parent" || return 1
  if ! linked_inside_target "$LINKED_WALKED" ||
     { [[ -e "$parent" || -L "$parent" ]] && [[ ! -d "$parent" || ! "$LINKED_WALKED" -ef "$parent" ]]; }; then
    LINKED_SETTINGS_PROBLEM="$SETTINGS_JSON is not in a directory inside $TARGET, so its hooks cannot be merged. Make $parent a directory in this checkout, or a link to one."
    return 1
  fi
  linked_walk "$SETTINGS_JSON" || return 1
  path="$LINKED_WALKED"
  if [[ -e "$SETTINGS_JSON" || -L "$SETTINGS_JSON" ]] &&
     { [[ ! -f "$path" || ! "$path" -ef "$SETTINGS_JSON" ]] || ! linked_inside_target "$path"; }; then
    LINKED_SETTINGS_PROBLEM="$SETTINGS_JSON is not a regular file or a link to one inside $TARGET, so its hooks cannot be merged. Point it at a file in this checkout, or replace it with a regular file."
    return 1
  fi
  if [[ -n "$LINKED_WALKED_CHANGED" ]]; then
    LINKED_SETTINGS_PROBLEM="$SETTINGS_JSON is reached through $LINKED_WALKED_CHANGED. Point it at a file by a path that does not pass through there, and move the file out first if it is inside."
    return 1
  fi
  for rel in .repo/install-metadata.json "$LINKED_AGENTS_MANIFEST_REL" .agents/hooks.json CLAUDE.md AGENTS.md; do
    if ! linked_walk "$TARGET/$rel"; then
      LINKED_SETTINGS_PROBLEM="$rel is, or is reached through, a link that cannot be read, so it might share a file with $SETTINGS_JSON. Repair that link."
      return 1
    fi
    if [[ -n "$LINKED_WALKED_CHANGED" ]]; then
      LINKED_SETTINGS_PROBLEM="$rel is reached through $LINKED_WALKED_CHANGED, so it might share a file with $SETTINGS_JSON after that. Point it at a file by a path that does not pass through there."
      return 1
    fi
    if [[ "$LINKED_WALKED" == "$path" || "$path" -ef "$TARGET/$rel" ]]; then
      LINKED_SETTINGS_PROBLEM="$SETTINGS_JSON shares its file with $rel, which linking writes for its own use. Keep the settings in a file of their own."
      return 1
    fi
  done
  LINKED_SETTINGS="$path"
}

# linked_publish_settings <staged> <settings> <original> — publish the prepared
# settings once the links exist, but only over the file they were built from.
# The checks run even when there is nothing to write: settings.json may name
# another file by now, one without the hooks. Resolve it before opening it, as
# opening a FIFO blocks, then compare it with <original>, so that a save made
# during the run is kept. That comparison comes last before the write, to leave a
# save as little time as possible to slip in between. agents_json_replace keeps
# the file's mode and refuses a symlink or a non-file in its place.
linked_publish_settings() {
  local staged="$1" settings="$2" original="$3" unmerged unchanged=false
  unmerged="its hooks were not merged. The links are in place and the file was left as it is. "
  if [[ "$LINKED_SWITCH_FROM_COPY" == true ]]; then
    # A re-run finds links, not copied directories, so it would keep the
    # copy-mode entries a switch removes: they have to go by hand first.
    unmerged+="Remove its Repo Skills entries by hand, then re-run install.sh --link."
  else
    unmerged+="Re-run install.sh --link."
  fi
  if cmp -s "$staged" "$original"; then unchanged=true; fi
  { linked_settings_path && [[ "$LINKED_SETTINGS" == "$settings" ]]; } ||
    error "$SETTINGS_JSON stopped resolving to $settings while the links were written, so $unmerged"
  if [[ -f "$original" ]]; then
    [[ -f "$settings" ]] && cmp -s "$original" "$settings"
  else
    [[ ! -e "$settings" ]]
  fi || error "$settings changed while the links were written, so $unmerged"
  [[ "$unchanged" == true ]] || agents_json_replace "$staged" "$settings" ||
    error "could not replace $settings, so $unmerged"
}

# linked_apply <staged-settings> <guard-matchers> <settings> <original> — write
# the links, then everything that is published once they exist.
linked_apply() {
  local staged="$1" guard_matchers="$2" settings="$3" original="$4" rel sub p d meta_tmp
  local agy_guard=false agy_discovery=false LINKED_MANIFEST_OWNED=false
  if [[ "$CODEX" == true ]] && linked_agents_manifest_owned "$TARGET"; then
    LINKED_MANIFEST_OWNED=true
  fi
  if [[ -n "$guard_matchers" ]]; then
    agy_guard=true
  elif [[ "$GUARD_POLICY" != disabled ]]; then
    info "A destructive-command guard is already wired — deferring to it"
  fi
  if [[ "$LINKED_SWITCH_FROM_COPY" == true ]]; then linked_migrate_copy_state; fi
  for d in ${LINKED_COPY_DIRS[@]+"${LINKED_COPY_DIRS[@]}"}; do
    rm -rf -- "$d"
    info "Removed copied ${d#"$TARGET"/}"
  done
  while IFS=$'\t' read -r rel sub; do
    p="$TARGET/$rel"
    if [[ "$CODEX" != true && "$rel" == "$CODEX_SKILL_REL" ]]; then
      if linked_surface_channel "$TARGET" "$rel" >/dev/null 2>&1; then
        linked_agents_manifest "$TARGET" false || true
        rm -f -- "$p"
        info "Removed $rel (--no-codex)"
      fi
      continue
    fi
    if [[ -L "$p" ]]; then
      rm -f -- "$p"
    fi
    mkdir -p "$(dirname "$p")"
    ln -s "$LINKED_CHANNEL_HOME/$sub" "$p" || error "could not create the symlink $p"
    success "Linked $rel -> $LINK_ROOT/repo/$LINK_CHANNEL/$sub"
  done < <(linked_link_specs)
  linked_publish_settings "$staged" "$settings" "$original"
  if [[ "$CODEX" == true ]] && linked_agents_manifest "$TARGET" true; then
    warn_gitignored_payload "$TARGET" "$TARGET/$LINKED_AGENTS_MANIFEST_REL"
    if ! git -C "$TARGET" check-ignore -q "$LINKED_AGENTS_MANIFEST_REL" 2>/dev/null; then
      agy_discovery=true
    fi
  fi
  mkdir -p "$TARGET/.repo"
  meta_tmp="$(mktemp "$TARGET/.repo/.install-metadata.XXXXXX")"
  metadata_linked_json "$LINK_ROOT" "$LINK_CHANNEL" "$LINKED_MIN_VERSION" "$GUARD_POLICY" "$LINKED_MANIFEST_OWNED" >"$meta_tmp"
  if [[ -f "$TARGET/.repo/install-metadata.json" ]] && cmp -s "$meta_tmp" "$TARGET/.repo/install-metadata.json"; then
    rm -f "$meta_tmp"
    info ".repo/install-metadata.json unchanged"
  else
    mv -f "$meta_tmp" "$TARGET/.repo/install-metadata.json"
    success "Wrote .repo/install-metadata.json (mode: linked, channel: $LINK_CHANNEL, min_version: $LINKED_MIN_VERSION)"
  fi

  if git -C "$TARGET" check-ignore -q .claude/commands/repo 2>/dev/null; then
    warning "Install destination (.claude/commands) is gitignored in $TARGET; skipping the CLAUDE.md"
    warning "pointer block (a committed pointer to uncommitted links is not what you want). The"
    warning "/repo:* commands still work in-session."
  else
    linked_write_claude_md_block
  fi
  if [[ "$CODEX" == true ]]; then
    # Antigravity: apply the same resolved guard policy to the owned
    # .agents/hooks.json entries (adds, or drops on --no-guard / deferral).
    remove_agents_local_ignore "$TARGET"
    merge_agents_hooks_json true "$agy_guard" shareable \
      "$(linked_cmd agy:PreToolUse "the destructive-command guard")" \
      "$(linked_cmd agy:HandoffPointer "the session-start handoff hook")"
    linked_write_agents_md_block "$agy_discovery"
  else
    clear_agents_wiring
  fi
  linked_warn_gitignored_links
  return 0
}

# link_mode — `install.sh --link[=<channel>] [consumer]` (L3, L5, L7, L8).
link_mode() {
  if [[ "$DEV" == true ]]; then
    error "--link and --dev are different modes and are never combined: --dev symlinks one machine's source clone for live editing and is never committed; --link points at a channel of the link root and IS committed."
  fi
  if [[ -n "$SKILLS_FILTER" ]]; then
    error "--link cannot be combined with --skills= (a linked directory carries the whole channel payload; a per-consumer command subset is a copy-mode option)"
  fi
  if [[ "$SHELL_WRAPPER" == true ]]; then
    error "--link cannot be combined with --shell-wrapper (the shell wrapper is a per-user, copy-mode opt-in)"
  fi
  if [[ -n "$ACTIVATE" || "$HOST_PRUNE" == true ]]; then
    error "--activate and --prune are --host options; --link only links a consumer"
  fi
  if [[ -z "$LINK_CHANNEL" ]]; then LINK_CHANNEL="stable"; fi
  host_validate_channel_name "$LINK_CHANNEL"
  linked_resolve_root
  local given_target="$TARGET"
  TARGET="$(cd "$TARGET" 2>/dev/null && pwd -P)" || error "Target directory does not exist"
  require_exact_target "$given_target" # again, as a link can lead to such a name
  SETTINGS_JSON="$TARGET/.claude/settings.json"
  LINKED_CHANNEL_HOME="$(linked_channel_dir "$LINK_ROOT" "$LINK_CHANNEL")"
  if [[ ! -f "$LINKED_CHANNEL_HOME/VERSION" ]]; then
    error "channel '$LINK_CHANNEL' is not installed in link root $LINK_ROOT (expected $LINKED_CHANNEL_HOME/VERSION).
  Host-install it on this machine first: install.sh --host --root $(printf %q "$LINK_ROOT") --channel $LINK_CHANNEL"
  fi
  LINKED_MIN_VERSION="$(tr -d '[:space:]' <"$LINKED_CHANNEL_HOME/VERSION")"
  # The channel's layout must be one THIS installer writes (L7): linking against
  # another layout would record this installer's layout and leave a consumer
  # that resync then refuses. Checked before anything in the consumer changes.
  local channel_layout layout_marker="$LINKED_CHANNEL_HOME/layout_version"
  if [[ ! -f "$layout_marker" || ! -r "$layout_marker" ]] ||
     ! channel_layout="$(cat "$layout_marker")" || [[ -z "$channel_layout" ]]; then
    error "channel '$LINK_CHANNEL' needs a readable, nonempty $layout_marker (expected layout $REPO_SKILLS_LINKED_LAYOUT_VERSION). Re-host the channel from a complete release."
  fi
  if [[ "$channel_layout" != "$REPO_SKILLS_LINKED_LAYOUT_VERSION" ]]; then
    error "channel '$LINK_CHANNEL' at $layout_marker is linked-layout $channel_layout, but this installer (v$VERSION) writes layout $REPO_SKILLS_LINKED_LAYOUT_VERSION; nothing was changed. Link with an installer release that writes layout $channel_layout (or re-host the channel from this source: install.sh --host --root $(printf %q "$LINK_ROOT") --channel $LINK_CHANNEL)."
  fi
  local previous_dispatch="$LINKED_DISPATCH_PATH"
  LINKED_DISPATCH_PATH="$LINKED_CHANNEL_HOME/hooks/dispatch.sh"
  if [[ ! -x "$LINKED_DISPATCH_PATH" ]] \
     || [[ ! -x "$LINKED_CHANNEL_HOME/skills/repo/hooks/guard-destructive.sh" ]] \
     || [[ ! -x "$LINKED_CHANNEL_HOME/skills/repo/hooks/session-start-handoff.sh" ]]; then
    error "channel '$LINK_CHANNEL' at $LINKED_CHANNEL_HOME predates linked mode (no executable hooks/dispatch.sh and hooks) — re-host it from a source that carries linked mode: install.sh --host --root $(printf %q "$LINK_ROOT") --channel $LINK_CHANNEL"
  fi
  if [[ "$CODEX" == true ]] &&
     ! "$LINKED_DISPATCH_PATH" agy:HandoffPointer --check-channel </dev/null; then
    error "channel '$LINK_CHANNEL' at $LINKED_CHANNEL_HOME cannot run the Antigravity hooks. Re-host it from a release with Antigravity support: install.sh --host --root $(printf %q "$LINK_ROOT") --channel $LINK_CHANNEL"
  fi

  echo ""
  info "Repo Skills v$VERSION linked mode → $TARGET"
  info "Link root: $LINK_ROOT   channel: $LINK_CHANNEL (VERSION $LINKED_MIN_VERSION)"
  if [[ "$CODEX" != true ]]; then info "Codex surface: skipped (--no-codex)"; fi
  if [[ "$GUARD_POLICY" == disabled ]]; then
    info "Destructive-command guard: disabled ($GUARD_POLICY_REASON) — dispatcher not wired for PreToolUse"
  fi
  echo ""

  # Pins (C10 / L3): a pin is a fork of a shipped file, and under a link the
  # file lives in the shared version tree — there is no place to hold one.
  # Refuse, naming every pin and the file it came from.
  if resync_ignore_active; then
    error "this consumer declares repo-owned pins, and a linked directory has no place to hold one: a pin is a fork of a shipped file, and under a link the file lives in the shared version tree. Move the customization to a runtime extension point (.repo/config.json for the guard, .repo/scrub.toml for /repo:scrub, .repo/release-policy.md for /repo:release), delete the pin entries, and re-run — or keep copy mode.
  Pins, from $(resync_ignore_pin_lists_txt "$TARGET"):
$(printf '    %s\n' ${RESYNC_IGNORE_ENTRIES[@]+"${RESYNC_IGNORE_ENTRIES[@]}"})"
  fi

  linked_scan_targets
  linked_check_log_merge
  if [[ ! -L "$TARGET/.claude/skills/repo" && -f "$TARGET/.claude/skills/repo/config.json" &&
        ( -e "$TARGET/.repo/config.json" || -L "$TARGET/.repo/config.json" ) ]]; then
    error "both copy and linked config paths exist. Merge the two by hand at .repo/config.json before linking."
  fi

  local stage_parent="${TMPDIR:-/tmp}" stage_dir staged original guard_matchers
  if [[ "$DRY_RUN" != true ]]; then
    confirm "Proceed? [Y/n] " Y || { info "Installation cancelled"; exit 0; }
  fi
  # The hooks are merged into the file settings.json resolves to. Where that
  # cannot be one, the run stops before it changes anything and a preview says
  # so.
  if ! linked_settings_path; then
    [[ "$DRY_RUN" == true ]] || error "$LINKED_SETTINGS_PROBLEM Nothing was changed."
    warning "$LINKED_SETTINGS_PROBLEM The real run stops there and writes nothing. Fix the file, then preview again."
    exit 0
  fi
  # A preview stages outside the consumer. A real link stages beside the file
  # it replaces, so publishing the settings takes a single rename.
  if [[ "$DRY_RUN" != true ]]; then
    stage_parent="${LINKED_SETTINGS%/*}"
    mkdir -p "$stage_parent"
  fi
  stage_dir="$(mktemp -d "$stage_parent/.settings.XXXXXX")" || error "could not create a scratch directory for linked settings"
  trap "rm -rf -- $(printf '%q' "$stage_dir")" EXIT
  staged="$(mktemp "$stage_dir/settings.XXXXXX")" || error "could not stage $SETTINGS_JSON"
  original="$stage_dir/original.json"

  if [[ "$DRY_RUN" == true ]]; then
    local dry_plan
    if ! dry_plan="$(linked_stage_settings "$staged" "$previous_dispatch" "$LINKED_SETTINGS" "$original" >/dev/null 2>&1 &&
                     printf '%s\n' "$LINKED_UNWIRED" "$LINKED_ADDITIONS")"; then
      warning "The hooks cannot be merged into $SETTINGS_JSON: it must be a regular file holding one JSON object whose hooks are lists of matcher blocks, each with a list of hook objects. The real run stops there and writes nothing. Fix the file, then preview again."
      exit 0
    fi
    { IFS= read -r LINKED_UNWIRED; IFS= read -r LINKED_ADDITIONS; } <<<"$dry_plan"
  else
    linked_stage_settings "$staged" "$previous_dispatch" "$LINKED_SETTINGS" "$original"
  fi
  # Only a successful empty lookup lets us drop the Antigravity guard.
  guard_matchers="$(linked_additions_matchers "$LINKED_ADDITIONS" PreToolUse)" || error "could not determine the linked PreToolUse matchers"

  if [[ "$DRY_RUN" == true ]]; then
    local dry_handoff dry_source
    dry_handoff="$(linked_additions_matchers "$LINKED_ADDITIONS" SessionStart)"
    echo "Would write:"
    while IFS=$'\t' read -r rel sub; do
      if [[ "$CODEX" != true && "$rel" == "$CODEX_SKILL_REL" ]]; then continue; fi
      echo "  $TARGET/$rel -> $LINK_ROOT/repo/$LINK_CHANNEL/$sub"
    done < <(linked_link_specs)
    echo "  $TARGET/.repo/install-metadata.json (mode: linked, channel: $LINK_CHANNEL, min_version: $LINKED_MIN_VERSION)"
    if [[ "$LINKED_UNWIRED" == true ]]; then
      echo "  $TARGET/.claude/settings.json (remove the hook entries of the previous Repo Skills install; only the dispatchers listed below are wired again)"
    fi
    if [[ "$GUARD_POLICY" == disabled ]]; then
      echo "  (guard policy: disabled via $GUARD_POLICY_REASON — no PreToolUse dispatcher; install-metadata.json records \"guardHook\": \"disabled\")"
    elif [[ -z "$guard_matchers" ]]; then
      echo "  (guard policy: auto — another destructive-command guard is already wired; no linked dispatcher added)"
    else
      echo "  $TARGET/.claude/settings.json (merge PreToolUse→$guard_matchers fail-closed dispatcher; idempotent, coexistence-aware)"
    fi
    if [[ -n "$dry_handoff" ]]; then
      echo "  $TARGET/.claude/settings.json (merge SessionStart→$dry_handoff fail-closed dispatcher; idempotent, coexistence-aware)"
    fi
    for dry_source in "${SESSIONSTART_SOURCES[@]}"; do
      if [[ " $dry_handoff " != *" $dry_source "* ]]; then
        echo "  (SessionStart→$dry_source: another session-start handoff hook is already wired; no linked dispatcher added)"
      fi
    done
    if [[ "$LINKED_SWITCH_FROM_COPY" == true ]]; then
      echo "  (switching copy → linked: removes the copied .claude/commands/repo/, .claude/skills/repo/, $CODEX_SKILL_REL/ and the managed $CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX*/ directories and their copy-mode settings.json entries; moves config.json and logs/ to .repo/)"
    fi
    if git -C "$TARGET" check-ignore -q .claude/commands/repo 2>/dev/null; then
      echo "  $TARGET/CLAUDE.md (pointer skipped — install destination is gitignored)"
    else
      echo "  $TARGET/CLAUDE.md (marker-bounded REPO-SKILLS block; states no version)"
    fi
    if [[ "$CODEX" == true ]]; then
      linked_agents_manifest "$TARGET" true true || true
      remove_agents_local_ignore "$TARGET" true
      if ! agents_hooks_skip_symlink "$TARGET/.agents/hooks.json"; then
        echo "  $TARGET/.agents/hooks.json (merge repo-skills-handoff$([[ -n "$guard_matchers" ]] && echo " + repo-skills-guard" || echo "; drop repo-skills-guard"); idempotent)"
      fi
      if agents_pointer_visible "$CODEX_SKILL_REL"; then
        echo "  $TARGET/AGENTS.md (marker-bounded REPO-SKILLS block; states no version)"
      else
        clear_agents_md_block
      fi
    else
      if linked_surface_channel "$TARGET" "$CODEX_SKILL_REL" >/dev/null 2>&1; then
        linked_agents_manifest "$TARGET" false true || true
      fi
      clear_agents_wiring
    fi
    exit 0
  fi

  linked_apply "$staged" "$guard_matchers" "$LINKED_SETTINGS" "$original"
  echo ""
  success "Repo Skills linked: $TARGET -> $LINK_ROOT/repo/$LINK_CHANNEL (v$LINKED_MIN_VERSION). Commit the symlinks and .repo/install-metadata.json. Try /repo:help in Claude Code."
  exit 0
}

# linked_to_copy_switch — a plain copy install over a LINKED consumer (L7): the
# links, the linked metadata and the linked wiring go first, so the copy flow
# that follows leaves no mix of copied and linked payload. The link root is
# never touched — the links are removed as links.
linked_to_copy_switch() {
  local rel sub
  linked_agents_manifest "$TARGET" false || true
  linked_unwire_settings "$SETTINGS_JSON" "$LINKED_DISPATCH_PATH"
  while IFS=$'\t' read -r rel sub; do
    if linked_surface_channel "$TARGET" "$rel" >/dev/null 2>&1; then
      rm -f -- "$TARGET/$rel"
      info "Removed the linked $rel (switching to copy mode)"
    fi
  done < <(linked_link_specs)
  if linked_metadata_is_linked "$TARGET/.repo/install-metadata.json"; then
    rm -f -- "$TARGET/.repo/install-metadata.json"
    info "Removed .repo/install-metadata.json (linked-mode metadata)"
  fi
  return 0
}

TARGET=""
SKILLS_FILTER=""
DRY_RUN=false
YES=false
DEV=false
SHELL_WRAPPER=false
CODEX=true
# --global's surface switches (ignored, and refused, in every other mode).
CLAUDE=true
CODEX_OPT_IN=false
# --no-guard given on THIS invocation (repo#557). The effective policy, which
# also honors a saved opt-out, is resolved into GUARD_POLICY further down.
NO_GUARD=false
# --guard-engine=rust: also install the loom-guard binary (lib/guard-engine.sh).
GUARD_ENGINE_BIN=false
# Appended to the closing success line once the Codex surface is actually written.
CODEX_HINT=""
# Set true once the Codex surface is actually written this run, so the C9
# gitignore sweep below knows whether to include it.
CODEX_INSTALLED=false
# Linked install mode (INSTALLER-CONTRACT.md L1-L8, repo#880). --host and --link
# are two separate invocations — one per machine, one per consumer repo — and
# neither is implied by any other flag; copy mode stays the default.
HOST=false            # --host: write the payload into the link root
LINK=false            # --link[=<channel>]: link a consumer to a channel
GLOBAL=false          # --global: link the current user's home to a channel
LINK_ROOT=""          # --root <dir>; default DEFAULT_LINK_ROOT once parsed
LINK_CHANNEL=""       # --channel <name> / --link=<name>
ACTIVATE=""           # --activate <version>: move a channel pointer, nothing else
HOST_PRUNE=false      # --prune: remove version trees no channel points at
LIST_REQUESTED=false  # --list seen; acted on AFTER parsing so --host --list works
LINKED_DISPATCH_PATH=""  # the channel's hooks/dispatch.sh a linked consumer wires

usage() { sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed '/^$/d; s/^# \{0,1\}//'; }

list_commands() {
  for f in "$SOURCE_ROOT"/commands/repo/*.md; do
    basename "$f" .md
  done
}

# Takes-value options accept both spellings (`--root <dir>` and `--root=<dir>`)
# so a flag reads the same however an operator or a driver spells it.
need_value() {  # <flag> <next-arg> <value-placeholder>
  [[ $# -ge 2 && -n "$2" && "$2" != -* ]] || error "$1 requires a value (example: $1 <$3>)"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skills=*)      SKILLS_FILTER="${1#--skills=}" ;;
    --no-codex)      CODEX=false ;;
    --no-claude)     CLAUDE=false ;;
    --codex)         CODEX_OPT_IN=true ;;
    --no-guard)      NO_GUARD=true ;;
    --guard-engine=rust) GUARD_ENGINE_BIN=true ;;
    --guard-engine=*) error "Unknown --guard-engine value '${1#--guard-engine=}' (only 'rust' installs a binary)" ;;
    --dev)           DEV=true ;;
    --list)          LIST_REQUESTED=true ;;
    --dry-run)       DRY_RUN=true ;;
    -y|--yes)        YES=true ;;
    --shell-wrapper) SHELL_WRAPPER=true ;;
    --host)          HOST=true ;;
    --global)        GLOBAL=true ;;
    --link)          LINK=true ;;
    --link=*)        LINK=true; LINK_CHANNEL="${1#--link=}" ;;
    --root)          need_value "$1" "${2:-}" dir; shift; LINK_ROOT="$1" ;;
    --root=*)        LINK_ROOT="${1#--root=}" ;;
    --channel)       need_value "$1" "${2:-}" name; shift; LINK_CHANNEL="$1" ;;
    --channel=*)     LINK_CHANNEL="${1#--channel=}" ;;
    --activate)      need_value "$1" "${2:-}" version; shift; ACTIVATE="$1" ;;
    --activate=*)    ACTIVATE="${1#--activate=}" ;;
    --prune)         HOST_PRUNE=true ;;
    -h|--help)       usage; exit 0 ;;
    -*)         error "Unknown option: $1 (see --help)" ;;
    *)          [[ -n "$TARGET" ]] && error "Multiple targets given: $TARGET and $1"
                TARGET="$1" ;;
  esac
  shift
done

# `--list` on its own keeps its copy-mode meaning — print the commands and
# exit — but only now that parsing is complete, so it no longer short-circuits
# inside the loop and `--host --list` can mean "list installed versions"
# (repo#880). Everything after this line is unreachable for a plain --list,
# exactly as before.
if [[ "$LIST_REQUESTED" == true && "$HOST" != true ]]; then
  list_commands; exit 0
fi

# Validate flag combinations BEFORE any dispatch writes anything (repo#880): the
# host-only flags must never fall through to a copy-mode install, and two
# host actions in one command must be refused rather than one silently winning.
if [[ "$HOST" != true ]]; then
  [[ "$HOST_PRUNE" != true ]] || error "--prune is a --host action (install.sh --host --prune); without --host it would fall through to a copy-mode install, so nothing was done"
  [[ -z "$ACTIVATE" ]] || error "--activate is a --host action (install.sh --host --activate <version> --channel <name>); without --host it would fall through to a copy-mode install, so nothing was done"
  if [[ "$LINK" != true && "$GLOBAL" != true ]]; then
    [[ -z "$LINK_CHANNEL" ]] || error "--channel needs --host, --link or --global; without any of them it would fall through to a copy-mode install, so nothing was done"
    [[ -z "$LINK_ROOT" ]] || error "--root needs --host, --link or --global; without any of them it would fall through to a copy-mode install, so nothing was done"
  fi
  if [[ "$GLOBAL" != true ]]; then
    [[ "$CLAUDE" == true ]] || error "--no-claude is a --global option; without --global it would be ignored, so nothing was done"
    [[ "$CODEX_OPT_IN" != true ]] || error "--codex is a --global option; without --global it would be ignored, so nothing was done"
  fi
else
  _host_actions=0
  [[ "$HOST_PRUNE" == true ]] && _host_actions=$((_host_actions + 1))
  [[ "$LIST_REQUESTED" == true ]] && _host_actions=$((_host_actions + 1))
  [[ -n "$ACTIVATE" ]] && _host_actions=$((_host_actions + 1))
  [[ "$_host_actions" -le 1 ]] || error "--list, --prune and --activate are separate --host actions; give one per command (nothing was changed)"
fi

# --global (repo#1554) is dispatched ahead of every consumer-facing step below:
# it takes no target, so nothing may default one to `.` or read a repository.
if [[ "$GLOBAL" == true ]]; then
  global_mode
fi

if [[ "$HOST" == true ]]; then
  host_mode
fi

[[ -n "$TARGET" ]] || TARGET="."
_given_target="$TARGET"
TARGET="$(cd "$TARGET" 2>/dev/null && pwd)" || error "Target directory does not exist"
require_exact_target "$_given_target"

if [[ "$TARGET" == "$SOURCE_ROOT" && "$DEV" != true ]]; then
  error "Refusing to install into the repo-skills source repo itself (use --dev to dogfood via symlinks)"
fi

if [[ ! -d "$TARGET/.git" ]] && ! git -C "$TARGET" rev-parse --git-dir >/dev/null 2>&1; then
  warning "$TARGET is not a git repository"
  confirm "Install anyway? [y/N] " N || { info "Installation cancelled"; exit 0; }
fi

# Derive the consumer repo's identity for template substitution (best-effort:
# parse owner/name from the origin remote, else fall back to the directory name).
render_repo_identity "$TARGET"

# Read the target's repo-owned pin list (C10) before anything is enumerated or
# written, so --dry-run and the real run report the same set of skips.
resync_ignore_load "$TARGET"

# Resolve command selection
ALL_COMMANDS="$(list_commands)"
if [[ -n "$SKILLS_FILTER" ]]; then
  # help is the entry point and only describes what is installed — always include it
  SELECTED="help"$'\n'
  IFS=',' read -ra wanted <<<"$SKILLS_FILTER"
  for w in "${wanted[@]}"; do
    w="$(echo "$w" | tr -d '[:space:]')"
    [[ -f "$SOURCE_ROOT/commands/repo/$w.md" ]] || error "Unknown skill '$w' (run --list to see available skills)"
    SELECTED+="$w"$'\n'
  done
  COMMANDS="$(echo "$SELECTED" | sed '/^$/d' | sort -u)"
else
  COMMANDS="$ALL_COMMANDS"
fi

# Hook install paths and the commands Claude Code resolves them to
# (${CLAUDE_PROJECT_DIR} expands to the consumer repo root at hook time).
# Declared before the --dry-run enumeration below so that listing and doing
# read from the same constants and cannot drift.
HOOK_INSTALL_REL=".claude/skills/repo/hooks/guard-destructive.sh"
HOOK_CMD="\${CLAUDE_PROJECT_DIR}/${HOOK_INSTALL_REL}"

# The SessionStart handoff hook, same resolution. Claude Code's SessionStart
# matchers key on the session SOURCE ("startup" | "resume" | "clear" |
# "compact" | "fork"), not on a tool name. We wire the two literal sources the
# hook acts on rather than an alternation like "startup|resume". Alternation
# would work — SessionStart matchers are split on "|" the same way tool matchers
# are — but two literal entries state the intent without depending on that
# shared behavior, and each entry reads unambiguously in a consumer's
# settings.json. The hook re-checks .source itself, so this is belt-and-braces
# rather than a load-bearing filter.
SESSIONSTART_HOOK_INSTALL_REL=".claude/skills/repo/hooks/session-start-handoff.sh"
SESSIONSTART_HOOK_CMD="\${CLAUDE_PROJECT_DIR}/${SESSIONSTART_HOOK_INSTALL_REL}"
SESSIONSTART_SOURCES=(startup resume)

# Antigravity CLI (agy) protocol adapter for guard-destructive.sh and
# session-start-handoff.sh. Wired into .agents/hooks.json, whose commands run
# with working directory `.agents/`, so the command path is relative to `.agents/`.
AGY_BRIDGE_INSTALL_REL=".claude/skills/repo/hooks/guard-agy-bridge.sh"
AGY_HOOK_CMD="../${AGY_BRIDGE_INSTALL_REL}"
AGY_HANDOFF_INSTALL_REL=".claude/skills/repo/hooks/agy-handoff.sh"

# Idempotently wire repo-skills-handoff (SessionStart) and, when our guard is
# installed, repo-skills-guard (PreToolUse) into <target>/.agents/hooks.json
# for Antigravity CLI (agy). Preserves all unrelated keys; removes both
# entries if the surface is skipped, or just the guard if disabled or deferred.
# Commands execute with cwd
# `.agents/`, so paths resolve relative to `.agents/`. <want-guard> is the caller's
# resolved policy: copy mode passes GUARD_HOOK_INSTALLED, linked mode the same
# decision made for its settings.json (policy not disabled, no other guard wired)
# along with the two channel dispatcher commands. The sharing mode determines
# whether Git ignoring the hook file is expected.
# Defined before link_mode runs, which also calls it.
merge_agents_hooks_json() {
  local want_handoff="$1" want_guard="$2" sharing="${3:-local}"
  local guard_cmd="${4:-$AGY_HOOK_CMD}" handoff_cmd="${5:-../$AGY_HANDOFF_INSTALL_REL}"
  local hooks_json="$TARGET/.agents/hooks.json" hooks='{}' tmp
  if agents_hooks_skip_symlink "$hooks_json"; then return 0; fi
  if ! command -v jq >/dev/null 2>&1; then
    warning "Skipping .agents/hooks.json wiring: jq not found"
    return
  fi
  if [[ -e "$hooks_json" ]] && ! hooks="$(agents_json_read_object "$hooks_json")"; then
    warning "Skipping .agents/hooks.json wiring: $hooks_json must contain one JSON object"
    return
  fi
  mkdir -p "$TARGET/.agents"
  if ! tmp="$(mktemp "$TARGET/.agents/.hooks.XXXXXX")"; then
    warning "Could not stage an update to $hooks_json"
    return 0
  fi
  if jq --arg guard "$guard_cmd" --arg handoff "$handoff_cmd" \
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
    if [[ -f "$hooks_json" ]] && cmp -s "$tmp" "$hooks_json"; then
      rm -f "$tmp"
      info ".agents/hooks.json already up to date (no change)"
    elif [[ "$want_handoff" == false ]] && jq -e 'length == 0' "$tmp" >/dev/null; then
      rm -f "$tmp" "$hooks_json"
      success "Removed .agents/hooks.json (no remaining hooks)"
    elif agents_json_replace "$tmp" "$hooks_json"; then
      success "Updated Repo Skills hooks in .agents/hooks.json"
    else
      rm -f "$tmp"
      warning "Failed to replace $hooks_json — left unchanged"
      return 0
    fi
    if [[ "$sharing" == shareable ]] && git -C "$TARGET" check-ignore -q .agents/hooks.json 2>/dev/null; then
      warn_gitignored_payload "$TARGET" "$hooks_json"
    fi
  else
    rm -f "$tmp"
    warning "Failed to update $hooks_json — left unchanged"
  fi
}

clear_agents_hooks() {
  local hooks_json="$TARGET/.agents/hooks.json"
  if agents_hooks_skip_symlink "$hooks_json"; then return 0; fi
  if agents_json_read_object "$hooks_json" | agents_hooks_has_owned_entries 2>/dev/null; then
    if [[ "$DRY_RUN" == true ]]; then
      echo "  $hooks_json (drop repo-skills-guard and repo-skills-handoff)"
    else
      merge_agents_hooks_json false false
    fi
  fi
}

# Antigravity has one workspace hooks file. Only add machine-local commands
# to an ignored file, or protect a new file before writing any commands to it.
prepare_local_agents_hooks() {
  local hooks="$TARGET/.agents/hooks.json" ignore="$TARGET/.agents/.gitignore"
  git -C "$TARGET" check-ignore -q .agents/hooks.json 2>/dev/null && return 0

  # Preserve a shared config (including untracked consumer entries) and any
  # existing .agents/.gitignore. Only create our private pair on unused paths.
  [[ ! -L "$TARGET/.agents" && ! -L "$ignore" && ! -L "$hooks" ]] || return 1
  [[ -z "$(git -C "$TARGET" ls-files -- .agents/hooks.json .agents/.gitignore 2>/dev/null)" ]] || return 1
  if [[ -e "$ignore" ]]; then
    # Outside a Git worktree, check-ignore cannot recognize a previous install.
    [[ -f "$ignore" ]] && cmp -s "$ignore" <(agents_local_ignore_contents)
    return
  fi
  if [[ -e "$hooks" ]]; then
    agents_hooks_only_owned "$hooks" || return 1
  fi
  if [[ "$DRY_RUN" == true ]]; then
    echo "  $ignore (keep Repo Skills hooks local)"
  else
    mkdir -p "$TARGET/.agents" || return 1
    (set -o noclobber; agents_local_ignore_contents > "$ignore")
  fi
}

configure_copy_agents_hooks() {
  local guard="$1" hooks="$TARGET/.agents/hooks.json" sharing=shareable
  if agents_hooks_skip_symlink "$hooks"; then return 0; fi
  local -a scripts=("$AGY_HANDOFF_INSTALL_REL" "$AGY_BRIDGE_INSTALL_REL" "$SESSIONSTART_HOOK_INSTALL_REL")
  if [[ "$guard" == true ]]; then scripts+=("$HOOK_INSTALL_REL"); fi
  if [[ "$DEV" == true ]] || git -C "$TARGET" check-ignore -- "${scripts[@]}" >/dev/null 2>&1; then
    sharing=local
    if ! prepare_local_agents_hooks; then
      warning "Skipping local Antigravity hooks in shareable .agents/hooks.json. To share the hooks, use a copy install with trackable hook scripts. For private hooks, Git must ignore .agents/hooks.json."
      clear_agents_hooks
      return 0
    fi
  else
    remove_agents_local_ignore "$TARGET" "$DRY_RUN"
  fi
  if [[ "$DRY_RUN" == true ]]; then
    echo "  $hooks (merge repo-skills-handoff$([[ "$guard" == true ]] && echo " + repo-skills-guard" || echo "; drop repo-skills-guard"); idempotent)"
  else
    merge_agents_hooks_json true "$guard" "$sharing"
  fi
}

clear_agents_md_block() {
  local agents_md="$TARGET/AGENTS.md"
  if [[ -f "$agents_md" && ! -L "$agents_md" && ! "$TARGET/CLAUDE.md" -ef "$agents_md" ]] &&
     grep -qF "$MARKER_BEGIN" "$agents_md"; then
    if [[ "$DRY_RUN" == true ]]; then
      echo "  $agents_md (remove marker-bounded REPO-SKILLS block)"
    elif claude_md_block_rewrite "$agents_md" "$MARKER_BEGIN" "$MARKER_END"; then
      info "Backed up AGENTS.md to $CLAUDE_MD_BLOCK_BACKUP before rewriting"
      success "Removed REPO-SKILLS block from AGENTS.md"
    else
      warning "Could not safely remove the REPO-SKILLS block from $agents_md: $CLAUDE_MD_BLOCK_ERROR"
    fi
  fi
}

clear_agents_wiring() {
  clear_agents_hooks
  remove_agents_local_ignore "$TARGET" "$DRY_RUN"
  clear_agents_md_block
}

write_markdown_marker_block() {  # <md-file> <label> <block-file>
  local md_file="$1" label="$2" block_file="$3"
  if [[ -f "$md_file" ]] && grep -qF "$MARKER_BEGIN" "$md_file"; then
    if claude_md_block_rewrite "$md_file" "$MARKER_BEGIN" "$MARKER_END" "$block_file"; then
      info "Backed up $label to $CLAUDE_MD_BLOCK_BACKUP before rewriting"
      success "Updated REPO-SKILLS block in $label"
    else
      rm -f "$block_file"
      warning "Refusing to update the REPO-SKILLS block in $md_file: $CLAUDE_MD_BLOCK_ERROR"
      warning "The marker layout cannot be resolved unambiguously, and guessing risks"
      warning "deleting content this installer does not own. $label is untouched."
      error "Could not safely update the REPO-SKILLS block; fix the markers in $md_file by hand (skills and commands were installed)."
    fi
  else
    { [[ -s "$md_file" ]] && echo ""; cat "$block_file"; } >>"$md_file"
    success "Appended REPO-SKILLS block to $label"
  fi
}


SETTINGS_JSON="$TARGET/.claude/settings.json"

# Resolve the destructive-guard POLICY (repo#557) before the --dry-run
# enumeration below and before GUARD_HOOK_INSTALLED is computed, so both the
# preview and the real run gate on the same answer. Precedence:
#   1. --no-guard on this invocation              -> disabled
#   2. "guardHook": "disabled" in the target's tracked install-metadata.json
#                                                 -> disabled (persisted opt-out)
#   3. otherwise                                  -> auto (the automatic,
#      coexistence-aware behavior every install had before this policy existed)
# Deliberately NOT inferred from `guardHookInstalled: false` (that also records
# a deferral to another tool's guard, re-evaluated every run), from a missing
# settings.json entry, or from another tool's guard being wired. Only the
# Claude-side metadata is consulted: it is the file the docs tell an operator
# to edit to re-enable, and both metadata copies are rewritten from the
# resolved policy on every install.
INSTALLED_METADATA="$TARGET/.claude/skills/repo/install-metadata.json"
# A linked consumer keeps its metadata at the repo-owned
# .repo/install-metadata.json (L5) — every copy-mode location is a symlink
# there. Known here, ahead of the policy resolution, so a plain copy install
# over a linked consumer can carry the saved opt-out over (repo#880).
LINKED_METADATA="$TARGET/.repo/install-metadata.json"
_l_root=""
_l_channel=""
if linked_metadata_is_linked "$LINKED_METADATA"; then
  TARGET_IS_LINKED=true
  _l_root="$(linked_metadata_field "$LINKED_METADATA" link_root)"
  _l_channel="$(linked_metadata_field "$LINKED_METADATA" channel)"
fi
# A linked consumer is one whose LINKS are present, metadata or not (the same
# rule uninstall.sh applies): a consumer that commits the links but not .repo/
# is in exactly this state on every fresh clone, and a copy install that did not
# know it was linked would write through the symlinks into the shared,
# immutable version tree. `-L`, not `-d`: a dangling link is still a link.
# Recover the root and channel from the link target
# (<root>/repo/<channel>/<sub>) when the metadata that named them is gone.
while IFS=$'\t' read -r _rel _sub; do
  _chan_dir="$(linked_surface_channel "$TARGET" "$_rel" 2>/dev/null)" || continue
  TARGET_IS_LINKED=true
  if [[ -z "$_l_root" || -z "$_l_channel" ]]; then
    _l_channel="${_chan_dir##*/}"
    _l_root="$(dirname "$(dirname "$_chan_dir")")"
  fi
done < <(linked_link_specs)
if [[ -n "$_l_root" && -n "$_l_channel" ]]; then
  LINKED_DISPATCH_PATH="$(linked_channel_dir "$_l_root" "$_l_channel")/hooks/dispatch.sh"
fi
# saved_guard_policy — sets SAVED_GUARD_POLICY (the saved guardHook string, or
# empty) and SAVED_GUARD_POLICY_FILE (the file it came from). Called directly,
# never through $(...): a command substitution would drop both assignments.
saved_guard_policy() {
  local f
  SAVED_GUARD_POLICY=""
  SAVED_GUARD_POLICY_FILE=""
  # The linked file first (it is the only one a linked consumer has), then the
  # copy-mode file.
  for f in "$LINKED_METADATA" "$INSTALLED_METADATA"; do
    if [[ "$f" == "$LINKED_METADATA" ]] && ! linked_metadata_is_linked "$f"; then continue; fi
    [[ -f "$f" ]] || continue
    if command -v jq >/dev/null 2>&1; then
      _s="$(jq -r 'if (.guardHook? | type) == "string" then .guardHook else empty end' "$f" 2>/dev/null || true)"
    else
      _s="$(sed -n 's/.*"guardHook"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$f" | head -n1)"
    fi
    if [[ -n "$_s" ]]; then SAVED_GUARD_POLICY_FILE="$f"; SAVED_GUARD_POLICY="$_s"; return 0; fi
  done
  return 0
}

# jq predicate (repo#798): true when a hook command IS our guard entry — the
# bare command, or the same command wrapped in ONE pair of double quotes (the
# quoted form some consumers' settings.json carries). Exact match only, never a
# substring, so a foreign guard that merely mentions our path is not ours.
# Prepended to every jq program that needs it; used by existing_guard_wired,
# merge_settings_hook and unwire_own_guard so they cannot drift apart.
#
# The two-argument form (repo#880) ALSO recognizes a LINKED consumer's entry —
# the fail-closed dispatcher command install.sh --link wires names the channel's
# hooks/dispatch.sh — so a consumer being switched linked -> copy never mistakes
# its own dispatcher for another tool's guard. Called with ONE argument it is
# exactly the historical predicate.
GUARD_IS_OURS_JQ="$LINKED_HOOK_JQ"

# Copy-mode hooks share one consumer settings file. When it is a symlink,
# update its backing file only if we can resolve it inside this checkout.
copy_hook_settings_path() {
  local path="$SETTINGS_JSON" root
  if [[ -L "$path" ]]; then
    if ! path="$(realpath "$SETTINGS_JSON" 2>/dev/null)" ||
       ! root="$(cd "$TARGET" && pwd -P)" ||
       [[ "$path" != "${root%/}/"* || ! -f "$path" || ! "$path" -ef "$SETTINGS_JSON" ]]; then
      warning "Skipping hook settings migration: cannot resolve $SETTINGS_JSON to a regular file inside $TARGET. Update the hook commands by hand." >&2
      return 1
    fi
  elif [[ -e "$path" && ! -f "$path" ]]; then
    warning "Skipping hook settings migration: $path is not a regular file." >&2
    return 1
  fi
  printf '%s\n' "$path"
}

# Stage jq output beside the resolved destination so publication is one rename.
# Keep the copy writable during staging, even if the original is read-only.
write_hook_settings() (
  local settings="$1" tmp mode
  shift
  tmp="$(mktemp "${settings%/*}/.settings.XXXXXX")" || return 1
  trap 'rm -f -- "$tmp"' EXIT
  cp -p "$settings" "$tmp" || return 1
  mode="$(stat -c '%a' "$tmp" 2>/dev/null || stat -f '%Lp' "$tmp")" || return 1
  chmod u+w "$tmp" || return 1
  jq "$@" "$settings" >"$tmp" || return 1
  chmod "$mode" "$tmp" || return 1
  mv -f "$tmp" "$settings"
)

# quote_own_hook_entries <settings-file> <event> <our-cmd>
# Rewrite each bare <our-cmd> under hooks.<event> to its double-quoted form.
# The command is run by a shell, so a bare ${CLAUDE_PROJECT_DIR}/... is split
# at the first space of a checkout path that has one and the hook never runs:
# no handoff note, and for the guard no guard. New entries are written quoted
# (below); this heals the ones an earlier installer wrote. Only an entry that
# equals one of our own commands exactly is touched, and a file with nothing to
# heal is not rewritten.
quote_own_hook_entries() {
  local settings="$1" event="$2" cmd="$3"
  jq -e --arg e "$event" --arg c "$cmd" '
      any(.hooks[$e][]?.hooks[]?; .command == $c)
    ' "$settings" >/dev/null 2>&1 || return 0
  if write_hook_settings "$settings" --arg e "$event" --arg c "$cmd" '
      (.hooks[$e][]?.hooks[]? | select(.command == $c) | .command) = ("\"" + $c + "\"")
    '; then
    success "Quoted our $event hook command in .claude/settings.json"
  else
    warning "Failed to update $settings — left unchanged"
  fi
}

# existing_guard_wired <settings-file> <our-cmd>
# True (0) when a destructive-command guard matching guard-destructive.sh is
# ALREADY wired under a PreToolUse/Bash hook in <settings-file>, under some
# command OTHER than our own <our-cmd>. Two call sites need this exact test
# kept in lock-step (repo#490), or the decisions they make can silently
# disagree with each other:
#   1. further down, ahead of copying hooks/repo/guard-destructive.sh into the target
#      — skip the copy entirely when nothing will ever run it;
#   2. merge_settings_hook's own coexistence branch — skip adding a second
#      PreToolUse entry.
# A single implementation is what makes that guarantee possible. (Defined here,
# ahead of the --dry-run enumeration, so the preview can use it too.)
#
# The `is_ours($c) | not` filter matters on a REPEAT install: by the second run
# our own hook IS already wired, and without excluding it here every reinstall
# would misdetect its own prior wiring as "another" guard and quietly stop
# copying/maintaining its own file.
existing_guard_wired() {
  local settings="$1" cmd="$2"
  [[ -f "$settings" ]] || return 1
  jq -e --arg c "$cmd" --arg l "$LINKED_DISPATCH_PATH" "$GUARD_IS_OURS_JQ"'
        (.hooks.PreToolUse // []) | any(.[]?;
          (.matcher == "Bash") and ((.hooks // []) | any(.[]?;
            ((.command // "") | test("guard-destructive\\.sh")) and (is_ours($c; $l) | not))))
      ' "$settings" >/dev/null 2>&1
}

# Resolve once per copy-mode preview or install. GUARD_POLICY distinguishes
# a persistent opt-out (repo#557) from deferral to another tool's guard.
resolve_copy_guard() {
  if [[ "$GUARD_POLICY" == disabled ]] || existing_guard_wired "$SETTINGS_JSON" "$HOOK_CMD"; then
    GUARD_HOOK_INSTALLED=false
  else
    GUARD_HOOK_INSTALLED=true
  fi
}

GUARD_POLICY=auto
GUARD_POLICY_REASON=""
if [[ "$NO_GUARD" == true ]]; then
  GUARD_POLICY=disabled
  GUARD_POLICY_REASON="--no-guard"
elif saved_guard_policy; [[ "$SAVED_GUARD_POLICY" == disabled ]]; then
  GUARD_POLICY=disabled
  _spf="${SAVED_GUARD_POLICY_FILE:-$TARGET/.claude/skills/repo/install-metadata.json}"
  GUARD_POLICY_REASON="saved in ${_spf#"$TARGET"/}"
fi

# --link: the consumer-side half of linked mode (L3, L5, L7, L8). Dispatched
# here, after the shared preamble (target resolved, pins loaded, guard policy
# resolved from either metadata home) and before any copy-mode enumeration, so
# nothing below can write a copied payload into a consumer being linked.
if [[ "$LINK" == true ]]; then
  link_mode
fi

# Codex-side destinations. Declared here, next to the Claude-side constants and
# ahead of the --dry-run enumeration, so listing and doing read from the same
# values and cannot drift.
CODEX_SKILL_DIR="$TARGET/$CODEX_SKILL_REL"
CODEX_SKILL_MD="$CODEX_SKILL_DIR/SKILL.md"

# `.agents/skills/` is a shared, standardized namespace (Codex scans it for
# EVERY skill in the repo, whoever wrote them), so — unlike `.claude/skills/repo`
# and `.claude/commands/repo`, which this installer alone populates — a
# same-named directory here may legitimately be someone else's hand-authored
# skill. Prove ownership via the marker before writing over it.
codex_target_is_foreign() {
  if [[ -L "$CODEX_SKILL_DIR" ]]; then
    ! linked_surface_channel "$TARGET" "$CODEX_SKILL_REL" >/dev/null
  else
    [[ -f "$CODEX_SKILL_MD" ]] && ! codex_skill_is_managed "$CODEX_SKILL_MD"
  fi
}

report_legacy_reference() {
  if [[ "$1" == pinned ]]; then
    # Dry run lists the pin declarations together below.
    [[ "$DRY_RUN" == true ]] || info "Pinned (repo-owned, left alone): $2"
  elif [[ "$DRY_RUN" == true ]]; then
    echo "  (migration: removes $TARGET/$2 — now redundant with the repo-<verb> skills)"
  else
    success "Removed legacy $2 (the command procedures are now the repo-<verb> skills)"
  fi
}

CODEX_MANAGED=false
if [[ "$CODEX" == true ]] && ! codex_target_is_foreign; then
  CODEX_MANAGED=true
fi

echo ""
info "Repo Skills v$VERSION ($COMMIT) → $TARGET"
[[ "$DEV" == true ]] && info "Dev mode: symlinking source files (edits are live)"
info "Commands: $(echo "$COMMANDS" | tr '\n' ' ')"
if [[ "$GUARD_POLICY" == disabled ]]; then
  info "Destructive-command guard: disabled ($GUARD_POLICY_REASON) — not copied, not wired"
fi
echo ""

if [[ "$DRY_RUN" == true ]]; then
  resolve_copy_guard
  [[ "$DEV" == true ]] && echo "Dev mode: files below are symlinks into $SOURCE_ROOT"
  echo "Template identity: {{REPO_OWNER}}=$REPO_OWNER {{REPO_NAME}}=$REPO_NAME"
  echo "Would write:"
  if [[ "$TARGET_IS_LINKED" == true ]]; then
    echo "  (switching linked → copy: removes the symlinks .claude/commands/repo, .claude/skills/repo, $CODEX_SKILL_REL, the .repo/install-metadata.json linked metadata and the linked settings.json entries)"
    linked_agents_manifest "$TARGET" false true || true
  fi
  echo "  $TARGET/.claude/skills/repo/SKILL.md"
  echo "  $TARGET/.claude/skills/repo/install-metadata.json"
  echo "  $TARGET/.claude/skills/repo/.install-local.json (machine-local, gitignored)"
  if [[ "$GUARD_HOOK_INSTALLED" == true ]]; then
    echo "  $TARGET/.claude/skills/repo/hooks/guard-destructive.sh"
    [[ "$GUARD_ENGINE_BIN" == true ]] \
      && echo "  $TARGET/$GUARD_ENGINE_BIN_REL (loom-guard $LOOM_GUARD_VERSION, verified against SHA256SUMS; gitignored)"
  elif [[ "$GUARD_POLICY" == disabled ]]; then
    echo "  (guard policy: disabled via $GUARD_POLICY_REASON — guard-destructive.sh NOT copied or wired;"
    echo "   install-metadata.json would record \"guardHook\": \"disabled\")"
  else
    echo "  (guard policy: auto — another destructive-command guard is already wired; guard-destructive.sh skipped)"
  fi
  echo "  $TARGET/.claude/skills/repo/hooks/session-start-handoff.sh"
  echo "  $TARGET/.claude/skills/repo/hooks/guard-agy-bridge.sh"
  echo "  $TARGET/$AGY_HANDOFF_INSTALL_REL"
  if [[ -d "$SOURCE_ROOT/skills/repo/references" ]]; then
    for _ref in "$SOURCE_ROOT"/skills/repo/references/*.md; do
      [[ -f "$_ref" ]] || continue
      echo "  $TARGET/.claude/skills/repo/references/$(basename "$_ref")"
    done
  fi
  echo "  $TARGET/.claude/skills/repo/scripts/repo-scrub-forks.sh"
  echo "  $TARGET/.claude/skills/repo/scripts/repo-org-policy.py"
  echo "  $TARGET/.claude/skills/repo/scripts/repo-optimize-ci.py"
  echo "  $TARGET/.claude/skills/repo/scripts/resync-installed.sh"
  [[ "$GUARD_HOOK_INSTALLED" == true ]] \
    && echo "  $TARGET/.claude/settings.json (merge PreToolUse→Bash guard hook; idempotent, coexistence-aware)"
  echo "  $TARGET/.claude/settings.json (merge SessionStart→${SESSIONSTART_SOURCES[*]} handoff-note hook; idempotent, coexistence-aware)"
  while IFS= read -r cmd; do
    echo "  $TARGET/.claude/commands/repo/$cmd.md"
  done <<<"$COMMANDS"
  if [[ "$CODEX" != true ]]; then
    echo "  (--no-codex given — the $CODEX_SKILL_REL/ Codex surface is skipped)"
  elif codex_target_is_foreign; then
    echo "  (skipped — $CODEX_SKILL_REL/SKILL.md exists and is not managed by Repo Skills)"
  else
    echo "  $TARGET/$CODEX_SKILL_REL/SKILL.md (Codex skill: canonical body, Codex-native frontmatter)"
    for _ref in "$SOURCE_ROOT"/skills/repo/references/*.md; do
      [[ -f "$_ref" ]] || continue
      echo "  $TARGET/$CODEX_REFERENCES_REL/${_ref##*/}"
    done
    echo "  $TARGET/$CODEX_SKILL_REL/install-metadata.json"
    # One concrete path per selected command (repo#1305): the `<verb>` placeholder
    # this line used to carry could not be checked against what the real run
    # creates. A repo-<verb> dir someone else authored is named as skipped, the
    # same way the umbrella above is; a pinned SKILL.md is listed here like any
    # other payload path and reported as NOT written with the pins further down.
    while IFS= read -r _cmd; do
      [[ -n "$_cmd" ]] || continue
      _cmd_rel="$(codex_command_skill_rel "$_cmd")"
      if [[ -f "$TARGET/$_cmd_rel/SKILL.md" ]] && ! codex_skill_is_managed "$TARGET/$_cmd_rel/SKILL.md" --include-pinned; then
        echo "  (skipped — $_cmd_rel/SKILL.md exists and is not managed by Repo Skills)"
      else
        echo "  $TARGET/$_cmd_rel/SKILL.md"
      fi
    done <<<"$COMMANDS"
    configure_copy_agents_hooks "$GUARD_HOOK_INSTALLED"
    codex_migrate_unpinned_references "$TARGET" true report_legacy_reference
  fi
  if [[ "$CODEX_MANAGED" != true ]]; then
    clear_agents_wiring
  fi
  if [[ "$DEV" == true ]]; then
    echo "  $TARGET/.gitignore (.claude/ entry$([[ "$CODEX" == true ]] && ! codex_target_is_foreign && echo " + $CODEX_SKILL_REL/ entry"); CLAUDE.md skipped in dev mode)"
    if claude_md_has_block; then
      echo "  $TARGET/CLAUDE.md (existing REPO-SKILLS block is orphaned/stale — would offer removal)"
    fi
  elif dest_is_gitignored; then
    if claude_md_has_block; then
      echo "  $TARGET/CLAUDE.md (pointer skipped — destination gitignored; existing REPO-SKILLS block is orphaned/stale — would offer removal)"
    else
      echo "  $TARGET/CLAUDE.md (skipped — install destination is gitignored)"
    fi
  else
    echo "  $TARGET/.gitignore (.claude/skills/repo/.install-local.json entry$([[ "$CODEX" == true ]] && ! codex_target_is_foreign && echo " + $CODEX_SKILL_REL/.install-local.json entry"))"
    echo "  $TARGET/CLAUDE.md (marker-bounded REPO-SKILLS block)"
  fi
  if [[ "$CODEX_MANAGED" == true ]]; then
    if [[ "$DEV" != true ]] && agents_pointer_visible "$CODEX_SKILL_REL/SKILL.md"; then
      echo "  $TARGET/AGENTS.md (marker-bounded REPO-SKILLS block)"
    else
      clear_agents_md_block
    fi
  fi
  _dry_run_retired="$(retire_installed_files "$TARGET" true "$CODEX_MANAGED" "$SOURCE_ROOT")"
  if [[ -n "$_dry_run_retired" ]]; then
    echo "Would remove (retired by this tool):"
    while IFS=$'\t' read -r _v _p; do echo "  $TARGET/$_p"; done <<<"$_dry_run_retired"
  fi
  if resync_ignore_active; then
    echo "Pinned as repo-owned in $(resync_ignore_pin_lists_txt "$TARGET") — NOT written (C10):"
    while IFS= read -r _dry_run_pin; do
      [[ -n "$_dry_run_pin" ]] && echo "  $_dry_run_pin"
    done < <(printf '%s\n' ${RESYNC_IGNORE_ENTRIES[@]+"${RESYNC_IGNORE_ENTRIES[@]}"})
  fi
  if [[ "$SHELL_WRAPPER" == true ]]; then
    _dry_run_sw_shell="$(shell_wrapper_detect_shell)" || _dry_run_sw_shell="unsupported"
    if [[ "$_dry_run_sw_shell" == zsh || "$_dry_run_sw_shell" == bash ]]; then
      echo "  $(shell_wrapper_rc_path "$_dry_run_sw_shell") (outside $TARGET — marker-bounded claude + codex shell wrappers; --shell-wrapper)"
    else
      echo "  (--shell-wrapper given, but no supported shell detected — would skip: $_dry_run_sw_shell)"
    fi
  else
    echo "  (pass --shell-wrapper to also preview the optional claude + codex shell wrappers, outside $TARGET)"
  fi
  exit 0
fi

confirm "Proceed? [Y/n] " Y || { info "Installation cancelled"; exit 0; }

# Linked -> copy switch (L7, repo#880): before anything is written, take out
# the links (as links — the link root is never touched), the linked metadata
# and the linked wiring, so the copy flow below leaves no mix of copied and
# linked payload behind.
if [[ "$TARGET_IS_LINKED" == true ]]; then
  linked_to_copy_switch
fi

# Clear retired paths before replacing payload files or stamping the new version.
for _retired_rel in "${RETIRED_INSTALLED_FILES[@]}"; do
  retired_path_is_codex "$_retired_rel" && continue
  if [[ -e "$TARGET/$_retired_rel" || -L "$TARGET/$_retired_rel" ]] && resync_ignore_is_pinned "$_retired_rel"; then
    info "Pinned (repo-owned, left alone): $_retired_rel"
  fi
done
if [[ "$CODEX_MANAGED" == true ]]; then
  _retired_skill="$RETIRED_CODEX_SKILL_DIR/SKILL.md"
  if codex_skill_is_managed "$TARGET/$_retired_skill" --include-pinned && resync_ignore_is_pinned "$_retired_skill"; then
    info "Pinned (repo-owned, left alone): $_retired_skill"
  fi
fi
_retired_status=0
_retired_output="$(retire_installed_files "$TARGET" false "$CODEX_MANAGED" "$SOURCE_ROOT")" || _retired_status=$?
while IFS=$'\t' read -r _v _p; do
  case "$_v" in
    removed) success "Removed retired $_p" ;;
    failed) warning "Could not remove retired $_p" ;;
  esac
done <<<"$_retired_output"
[[ "$_retired_status" -eq 0 ]] || error "Retirement incomplete. Fix the reported paths and re-run the installer."

# In dev mode we symlink source files (edits are live, no re-install needed);
# otherwise we render template variables and copy. We symlink per-file rather
# than whole directories so install-metadata.json and any target-only files
# stay real and never leak back into the source tree.
#
# The CONTENT of a destination listed in the target's pin list (C10,
# lib/resync-ignore.sh) is never written — including left ABSENT if it was never
# installed here. The consumer has declared that path theirs; writing "just this
# once, because it is the first install" would make the pin mean something
# different on install than it means on resync, and a pin whose meaning depends
# on which writer ran is the bug this list exists to fix (repo#511).
#
# The MODE of a pinned destination is the consumer's too (repo#1646): a payload
# that must be executable passes `=rwx`, and install_file() sets the execute bit
# itself, below the pin check, so no caller can chmod a path it just reported as
# left alone. render+copy drops that bit, hence the re-set; on a dev symlink the
# chmod follows the link to a source that already carries it.
INSTALL_FILE_SKIPPED=false
INSTALL_FILE_LINK_NOTED=false
# Keep the old link usable until its replacement has been fully prepared.
replace_payload_link() (  # <source-abs> <dest-abs> <label> [mode]
  local staged
  staged="$(mktemp "${2%/*}/.repo-payload.XXXXXX")" || error "could not stage a rendered copy of $3"
  trap 'rm -f -- "$staged"' EXIT
  render <"$1" >"$staged" || error "could not render $3"
  assert_no_placeholders "$staged" "$3"
  # With no 'who' in the symbolic mode, chmod honors the install umask.
  chmod "${4:-=rw}" "$staged" || error "could not set permissions on the rendered copy of $3"
  # Replace the destination itself even when its link points to a directory.
  case "$OSTYPE" in
    darwin*|*bsd*) /bin/mv -fh -- "$staged" "$2" ;;
    *) mv -fT -- "$staged" "$2" ;;
  esac || error "could not replace the symlink $3 with a rendered copy"
)

install_file() {  # <source-abs> <dest-abs> <label> [=rwx for an executable payload]
  local rel="${2#"$TARGET"/}" _d
  INSTALL_FILE_SKIPPED=false
  # Copy mode must never write THROUGH a link: a symlinked parent between the
  # target and the destination leads into a shared version tree (L1, L4).
  _d="$(dirname "$2")"
  while [[ "$_d" != "$TARGET" && "$_d" == "$TARGET"/* ]]; do
    if [[ -L "$_d" ]]; then
      error "refusing to write $rel: ${_d#"$TARGET"/} is a symlink (a linked install?). Writing through it would modify the shared link-root tree. Remove the link or re-run so the linked-to-copy switch can."
    fi
    _d="$(dirname "$_d")"
  done
  if resync_ignore_is_pinned "$rel"; then
    INSTALL_FILE_SKIPPED=true
    if [[ -e "$2" || -L "$2" ]]; then
      info "Pinned (repo-owned, left alone): $rel"
    else
      warning "Pinned (repo-owned) but absent: $rel — nothing provides this file now;"
      warning "remove the entry from $(resync_ignore_pin_lists_txt "$TARGET") if you want the shipped copy back."
    fi
    return 0
  fi
  if [[ "$DEV" == true ]]; then
    ln -sf "$1" "$2"
  elif [[ -L "$2" ]]; then
    # Redirecting to a dev symlink would truncate its source (repo#1436).
    if [[ "$INSTALL_FILE_LINK_NOTED" != true ]]; then
      INSTALL_FILE_LINK_NOTED=true
      info "Replacing symlinked payload files (a --dev install?) with rendered copies — what they point at is only read"
    fi
    replace_payload_link "$@"
  else
    render <"$1" >"$2"
    assert_no_placeholders "$2" "$3"
  fi
  if [[ "${4:-}" == "=rwx" ]]; then
    chmod +x "$2" 2>/dev/null || true
  fi
}

# Report one payload file as installed — UNLESS the install_file() call
# immediately above it skipped the write as repo-owned. A pinned path reported
# as "Installed" is exactly the kind of overclaim that makes the rest of the
# output untrustworthy, so the success line is gated on what actually happened.
success_installed() {  # <dest-rel>
  [[ "$INSTALL_FILE_SKIPPED" == true ]] || success "Installed $1"
}

# Idempotently wire the guard-destructive.sh PreToolUse/Bash hook into the
# target's .claude/settings.json WITHOUT clobbering anything else in the file.
# Unlike Loom (which owns and wholesale-copies its settings.json), Repo Skills
# must assume the consumer may already have their own hooks/permissions — so we
# JSON-merge with jq via a temp-file-and-mv write (never redirect jq straight
# onto the file: a mid-read jq failure would truncate it).
merge_settings_hook() {
  local settings cmd="$HOOK_CMD"
  settings="$(copy_hook_settings_path)" || return 0
  [[ -f "$settings" ]] || (umask 077; echo '{}' >"$settings")

  # Refuse to touch a malformed file rather than risk corrupting it.
  if ! jq -e . "$settings" >/dev/null 2>&1; then
    warning "Skipping hook wiring: $settings is not valid JSON (wire it by hand)"
    return
  fi

  quote_own_hook_entries "$settings" PreToolUse "$cmd"

  # Idempotent re-install: our exact command is already present.
  if jq -e --arg c "$cmd" "$GUARD_IS_OURS_JQ"'
        (.hooks.PreToolUse // []) | any(.[]?;
          (.matcher == "Bash") and ((.hooks // []) | any(.[]?; is_ours($c))))
      ' "$settings" >/dev/null 2>&1; then
    info "PreToolUse guard already wired in .claude/settings.json (no change)"
    return
  fi

  # Coexistence: another guard-destructive.sh (e.g. Loom's .loom/hooks copy) is
  # already wired under a Bash matcher. Defer to it rather than double-guard —
  # two guards would both fire on every command and risk a double-prompt. Same
  # predicate the pre-copy gate above used to decide whether to even ship our
  # own hooks/repo/guard-destructive.sh (repo#490) — one implementation, so the
  # two decisions can never drift apart.
  if existing_guard_wired "$settings" "$cmd"; then
    info "A destructive-command guard is already wired in .claude/settings.json — deferring to it (not adding a duplicate)"
    return
  fi

  if write_hook_settings "$settings" --arg c "$cmd" '
        .hooks //= {} |
        .hooks.PreToolUse //= [] |
        if (.hooks.PreToolUse | any(.[]?; .matcher == "Bash"))
        then .hooks.PreToolUse |= map(
          if .matcher == "Bash"
          then .hooks = ((.hooks // []) + [{type: "command", command: ("\"" + $c + "\"")}])
          else . end)
        else .hooks.PreToolUse += [{matcher: "Bash", hooks: [{type: "command", command: ("\"" + $c + "\"")}]}]
        end
      '; then
    success "Wired PreToolUse guard into .claude/settings.json"
  else
    warning "Failed to update $settings — left unchanged"
  fi
}

# Deferral heal (repo#733). When another guard-destructive.sh is wired and we
# defer to it (GUARD_HOOK_INSTALLED=false), our OWN entry from an earlier
# install must not stay behind: it would keep running a copy this run no longer
# refreshes, and doubles the guard. Remove only our $HOOK_CMD entry, bare or double-quoted (repo#798) (other
# hooks sharing the Bash matcher are kept; a matcher block is dropped only if
# our removal emptied it) and delete the script/symlink, so the recorded
# guardHookInstalled:false matches the tree. No-op when neither is present, so
# a second run changes nothing. (The --no-guard branch deliberately does NOT
# call this: opt-out leftovers stay an explicit operator action, repo#557.)
unwire_own_guard() {
  local settings cmd="$HOOK_CMD" script="$TARGET/$HOOK_INSTALL_REL"
  settings="$(copy_hook_settings_path)" || return 0
  if [[ -f "$settings" ]]; then
    if ! jq -e . "$settings" >/dev/null 2>&1; then
      warning "Skipping guard unwiring: $settings is not valid JSON (remove the Repo Skills guard entry by hand)"
    elif jq -e --arg c "$cmd" "$GUARD_IS_OURS_JQ"'
          (.hooks.PreToolUse // []) | any(.[]?;
            (.matcher == "Bash") and ((.hooks // []) | any(.[]?; is_ours($c))))
        ' "$settings" >/dev/null 2>&1; then
      if write_hook_settings "$settings" --arg c "$cmd" "$GUARD_IS_OURS_JQ"'
            .hooks.PreToolUse |= [.[]
              | if (.matcher == "Bash") and ((.hooks // []) | any(.[]?; is_ours($c)))
                then (.hooks |= map(select(is_ours($c) | not)))
                     | if (.hooks | length) == 0 then empty else . end
                else . end]
          '; then
        success "Removed duplicate Repo Skills guard entry from .claude/settings.json (another guard is wired)"
      else
        warning "Failed to update $settings — left unchanged"
        return
      fi
    fi
  fi
  if [[ -e "$script" || -L "$script" ]]; then
    rm -f "$script"
    info "Removed stale .claude/skills/repo/hooks/guard-destructive.sh (another guard is wired)"
  fi
}

# Idempotently wire session-start-handoff.sh into the target's
# .claude/settings.json under hooks.SessionStart, once per managed source
# matcher. Same discipline as merge_settings_hook above: refuse to touch
# malformed JSON, no-op when already wired, defer to an equivalent hook someone
# else wired, and write via temp-file-and-mv so a mid-read jq failure can never
# truncate the consumer's settings. Existing SessionStart entries — hand-authored
# or another tool's — are appended to, never replaced.
merge_settings_sessionstart_hook() {
  local settings cmd="$SESSIONSTART_HOOK_CMD" sources_json flags rewrote complete
  settings="$(copy_hook_settings_path)" || return 0
  # Absolute spelling of the same script (a harness or agent may have expanded
  # ${CLAUDE_PROJECT_DIR}): ours, so never "foreign" and never wired twice — but
  # not "already wired" either. It is rewritten to $canon below, because a hook
  # command is run by a shell and the absolute text is shell text the moment it
  # is saved: a checkout named `Budget $5` loses the `$5` to parameter expansion
  # even inside double quotes, and an unquoted ${CLAUDE_PROJECT_DIR} is split at
  # a space in the checkout path. Only $canon — $cmd in double quotes —
  # survives both (repo#971).
  local abs="$TARGET/$SESSIONSTART_HOOK_INSTALL_REL" canon="\"$cmd\""
  sources_json="$(jq -nc '$ARGS.positional' --args "${SESSIONSTART_SOURCES[@]}")"
  [[ -f "$settings" ]] || (umask 077; echo '{}' >"$settings")

  if ! jq -e . "$settings" >/dev/null 2>&1; then
    warning "Skipping SessionStart hook wiring: $settings is not valid JSON (wire it by hand)"
    return
  fi

  # Each managed matcher needs a variable command across its groups, and
  # every owned absolute command still needs migration, even beside a variable one.
  if jq -e --arg c "$cmd" --arg abs "$abs" --argjson sources "$sources_json" "$GUARD_IS_OURS_JQ"'
        (.hooks.SessionStart // []) as $ss |
        ($sources | all(. as $m |
          [$ss[]? | select(.matcher == $m) | .hooks[]?] |
          any(.[]; is_ours($c)) and all(.[]; is_ours($abs) | not)))
      ' "$settings" >/dev/null 2>&1; then
    quote_own_hook_entries "$settings" SessionStart "$cmd"
    info "SessionStart handoff hook already wired in .claude/settings.json (no change)"
    return
  fi

  # Coexistence: a DIFFERENT session-start-handoff.sh is already wired (e.g. a
  # copy living at another path). Defer rather than surfacing the note twice.
  if jq -e --arg c "$cmd" --arg abs "$abs" "$GUARD_IS_OURS_JQ"'
        (.hooks.SessionStart // []) | any(.[]?;
          (.hooks // []) | any(.[]?;
            ((.command // "") | test("session-start-handoff\\.sh")) and ((is_ours($c) or is_ours($abs)) | not)))
      ' "$settings" >/dev/null 2>&1; then
    info "A handoff SessionStart hook is already wired in .claude/settings.json — deferring to it (not adding a duplicate)"
    return
  fi

  quote_own_hook_entries "$settings" SessionStart "$cmd"

  # What this run changes, for the report below — [rewrote complete]: whether
  # an absolute entry (bare or double-quoted) under a matcher we manage is
  # rewritten, and whether every matcher we manage already carries our command
  # in some spelling (so nothing is being added).
  flags="$(jq -r --arg c "$cmd" --arg abs "$abs" --argjson sources "$sources_json" "$GUARD_IS_OURS_JQ"'
        (.hooks.SessionStart // []) as $ss |
        [ ($ss | any(.[]?;
             . as $e | (($sources | index($e.matcher)) != null)
                      and ((.hooks // []) | any(.[]?; is_ours($abs))))),
          ($sources | all(. as $m | $ss | any(.[]?;
             (.matcher == $m) and ((.hooks // []) | any(.[]?; is_ours($c) or is_ours($abs)))))) ]
        | @tsv
      ' "$settings" 2>/dev/null || printf 'false\tfalse')"
  IFS=$'\t' read -r rewrote complete <<<"$flags"

  if write_hook_settings "$settings" --arg c "$cmd" --arg abs "$abs" --arg canon "$canon" --argjson sources "$sources_json" "$GUARD_IS_OURS_JQ"'
        def groups($m): .[] | select(.matcher == $m);
        {type: "command", command: $canon} as $hook |
        .hooks //= {} |
        .hooks.SessionStart //= [] |
        .hooks.SessionStart |= reduce $sources[] as $m (.;
          (groups($m) | .hooks[]? | select(is_ours($abs)) | .command) = $canon |
          if any(groups($m) | .hooks[]?; is_ours($c)) then .
          elif any(groups($m); true) then
            (first(groups($m)) | .hooks) |= ((. // []) + [$hook])
          else . + [{matcher: $m, hooks: [$hook]}]
          end)
      '; then
    if [[ "$complete" != true ]]; then
      success "Wired SessionStart handoff hook into .claude/settings.json"
    fi
    if [[ "$rewrote" == true ]]; then
      success "Replaced the absolute SessionStart handoff hook command with $canon in .claude/settings.json"
    fi
  else
    warning "Failed to update $settings — left unchanged"
  fi
}

# Decide after any linked-to-copy switch and before recording the copy
# decision in install-metadata.json for resync-installed.sh (repo#490).
resolve_copy_guard

# Report an unsatisfied explicit binary request after completing the Bash install.
GUARD_ENGINE_STATUS=0
if [[ "$GUARD_ENGINE_BIN" == true && "$GUARD_HOOK_INSTALLED" != true ]]; then
  warning "--guard-engine=rust ignored: the Repo Skills guard is not installed here, so nothing would run loom-guard"
  GUARD_ENGINE_BIN=false
fi

# 1. Skill file
mkdir -p "$TARGET/.claude/skills/repo"
install_file "$SOURCE_ROOT/skills/repo/SKILL.md" "$TARGET/.claude/skills/repo/SKILL.md" ".claude/skills/repo/SKILL.md"
success_installed ".claude/skills/repo/SKILL.md"

# 1b. Shared reference guides (skills/repo/references/*.md). Command and skill
# bodies point at these paths, so they must ship with the skill, on both
# runtimes' surfaces (the Codex copy is written in step 3f).
for _ref in "$SOURCE_ROOT"/skills/repo/references/*.md; do
  [[ -f "$_ref" ]] || continue
  mkdir -p "$TARGET/.claude/skills/repo/references"
  _ref_name="$(basename "$_ref")"
  install_file "$_ref" "$TARGET/.claude/skills/repo/references/$_ref_name" "skills/repo/references/$_ref_name"
  success_installed ".claude/skills/repo/references/$_ref_name"
done

# 2. Command files
# The count reported below is what was actually WRITTEN, not what was selected:
# a command pinned as repo-owned (C10) is deliberately left alone, and rolling
# it into the total would report a file as installed that this run never touched.
mkdir -p "$TARGET/.claude/commands/repo"
CMD_WRITTEN=0
CMD_PINNED=0
while IFS= read -r cmd; do
  install_file "$SOURCE_ROOT/commands/repo/$cmd.md" "$TARGET/.claude/commands/repo/$cmd.md" "commands/repo/$cmd.md"
  if [[ "$INSTALL_FILE_SKIPPED" == true ]]; then
    CMD_PINNED=$((CMD_PINNED + 1))
  else
    CMD_WRITTEN=$((CMD_WRITTEN + 1))
  fi
done <<<"$COMMANDS"
success "Installed $CMD_WRITTEN commands into .claude/commands/repo/$([[ "$CMD_PINNED" -gt 0 ]] && echo " ($CMD_PINNED pinned as repo-owned, left alone)")"

# 3. Install metadata
# Tracked file: only fields that are identical for any machine installing the
# same version/commit/skill-set, so repeat installs of a release are byte-
# reproducible and no machine-local path/timestamp leaks into consumer history.
#
# `filtered` records whether `commands` is a deliberate SUBSET (--skills=…) or
# simply "everything the source had at install time". Without it a later
# resync-installed.sh run cannot tell a curated three-command install from a
# full one, and would either never deliver newly-added commands or silently
# widen a filtered install (INSTALLER-CONTRACT.md C7).
#
# `guardHookInstalled` records the SAME kind of deliberate decision, computed
# above (before this section) via existing_guard_wired(): whether hooks/repo/
# guard-destructive.sh was actually copied in, or the install deferred to a
# guard another tool already wired. Without it, resync-installed.sh has no way
# to tell "never installed here" from "deliberately deferred" and would keep
# re-adding a file nothing runs (repo#490).
#
# `guardHook` (repo#557) is the operator's explicit policy, kept separate from
# that outcome: it is written only as "disabled" (from --no-guard or a saved
# opt-out), and is what makes a later plain reinstall keep the guard out.
#
# The field list itself lives in lib/metadata.sh so the resync writes the same
# shape — see that file for why one emitter matters here.
metadata_tracked_json "$VERSION" "$COMMIT" "$DEV" \
  "$([[ -n "$SKILLS_FILTER" ]] && echo true || echo false)" "$COMMANDS" "$GUARD_HOOK_INSTALLED" \
  "$GUARD_POLICY" "$TAG" \
  >"$TARGET/.claude/skills/repo/install-metadata.json"
success "Wrote install-metadata.json"

# Machine-local sidecar (gitignored): the absolute source-clone path and the
# run-specific install timestamp. These are meaningless in any other clone and
# must never be committed. /repo:update-tools reads `source` from here to prefer
# the local source clone; this mirrors the existing .loom/loom-source-path
# precedent for the identical Loom-self-install problem.
metadata_sidecar_json "$SOURCE_ROOT" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  >"$TARGET/.claude/skills/repo/.install-local.json"
success "Wrote .install-local.json (machine-local, gitignored)"

# A previously-tracked sidecar (pre-split installs, or a repo that accidentally
# committed it) is a trap: gitignoring it below does not untrack it, and whoever
# later `git rm --cached`s it produces a commit that DELETES the working-tree
# copy in every other checkout on pull (that is how git represents "no longer
# tracked" — see repo#96). Stage the untracking ourselves, in this same install
# run, with an explicit warning, instead of leaving it to be discovered
# downstream as an unexplained deletion. Not gated on $DEV: a tracked sidecar is
# a problem to fix regardless of install mode, and the sidecar write above is
# itself unconditional. `git rm --cached` only touches the index, so the
# freshly-written working-tree file here is preserved. Uses `ls-files
# --error-unmatch` rather than `check-ignore` because tracked-ness and
# ignored-ness are orthogonal — a tracked file can also match a .gitignore
# pattern, and check-ignore says nothing about the index.
SIDECAR_PATH=".claude/skills/repo/.install-local.json"
if git -C "$TARGET" ls-files --error-unmatch "$SIDECAR_PATH" >/dev/null 2>&1; then
  # --force only overrides git's staged-content safety check; with --cached the
  # working-tree file is never removed either way. Report a failed untracking
  # instead of claiming one that did not happen.
  if git -C "$TARGET" rm --cached --quiet --force "$SIDECAR_PATH" 2>/dev/null; then
    warning "$SIDECAR_PATH was already tracked in git — staged for untracking"
    warning "(git rm --cached). Once you commit and push this, git will DELETE the"
    warning "working-tree copy of this file in every OTHER checkout that pulls the"
    warning "commit (standard git behavior for untracking a file, not a bug here)."
    warning "Fix on those checkouts: just re-run this installer — it regenerates"
    warning "the sidecar in seconds and is fully idempotent."
  else
    warning "$SIDECAR_PATH is tracked in git but could not be staged for untracking."
    warning "Run 'git rm --cached $SIDECAR_PATH' by hand, and note that committing it"
    warning "will DELETE the working-tree copy in every OTHER checkout that pulls the"
    warning "commit — re-run this installer there to regenerate the sidecar."
  fi
fi

# Ensure the sidecar is gitignored on every install. Dev mode ignores the whole
# .claude/ tree in step 4 below (which already covers the sidecar), so only the
# copy install needs an explicit entry here. Guard with check-ignore so we skip
# when the path is already ignored (e.g. destination-gitignored installs), and
# grep so a re-install never appends a duplicate line.
if [[ "$DEV" != true ]] \
  && ! git -C "$TARGET" check-ignore -q .claude/skills/repo/.install-local.json 2>/dev/null; then
  GITIGNORE="$TARGET/.gitignore"
  SIDECAR_IGNORE=".claude/skills/repo/.install-local.json"
  if [[ ! -f "$GITIGNORE" ]] || ! grep -qxF "$SIDECAR_IGNORE" "$GITIGNORE"; then
    { [[ -f "$GITIGNORE" && -s "$GITIGNORE" ]] && echo ""
      echo "# Repo Skills machine-local install metadata (absolute source path + timestamp)"
      echo "$SIDECAR_IGNORE"; } >>"$GITIGNORE"
    success "Added $SIDECAR_IGNORE to .gitignore"
  fi
fi

# The Codex surface never gets a sidecar from this installer (INSTALLER-CONTRACT
# C6), but a legacy `.agents/` mirror from an older/other writer may hold one. Keep
# a leftover from being committable. Dev mode ignores .agents/skills/repo/
# wholesale in step 4, and a foreign skill is not ours to add ignore lines for.
CODEX_SIDECAR_IGNORE="$CODEX_SKILL_REL/.install-local.json"
if [[ "$DEV" != true && "$CODEX" == true ]] && ! codex_target_is_foreign \
  && ! git -C "$TARGET" check-ignore -q "$CODEX_SIDECAR_IGNORE" 2>/dev/null; then
  GITIGNORE="$TARGET/.gitignore"
  if [[ ! -f "$GITIGNORE" ]] || ! grep -qxF "$CODEX_SIDECAR_IGNORE" "$GITIGNORE"; then
    { [[ -f "$GITIGNORE" && -s "$GITIGNORE" ]] && echo ""
      echo "# Repo Skills Codex-side machine-local install metadata (never committed)"
      echo "$CODEX_SIDECAR_IGNORE"; } >>"$GITIGNORE"
    success "Added $CODEX_SIDECAR_IGNORE to .gitignore"
  fi
fi

# 3b. Destructive-command guard hook + settings.json wiring.
# Colocated under the skill's own directory so uninstall's `rm -rf
# .claude/skills/repo` removes the script for free; only the settings.json entry
# needs explicit removal. `=rwx` has install_file() leave the copy executable
# (the hook has no template placeholders, so assert_no_placeholders passes).
#
# Copying is gated on GUARD_HOOK_INSTALLED (computed above, before the metadata
# write): when another guard is already wired, nothing in the target would ever
# run our copy, so shipping it is dead weight (repo#490). `mkdir -p` still runs
# unconditionally — session-start-handoff.sh (3c, right below) lands in the same
# directory regardless of this decision.
mkdir -p "$TARGET/.claude/skills/repo/hooks"
if [[ "$GUARD_HOOK_INSTALLED" == true ]]; then
  install_file "$SOURCE_ROOT/hooks/repo/guard-destructive.sh" \
    "$TARGET/.claude/skills/repo/hooks/guard-destructive.sh" "hooks/repo/guard-destructive.sh" =rwx
  success_installed ".claude/skills/repo/hooks/guard-destructive.sh"
  merge_settings_hook
  if [[ "$GUARD_ENGINE_BIN" == true ]]; then
    if ! guard_engine_install "$TARGET"; then
      GUARD_ENGINE_STATUS=1
      warning "Could not install the requested Rust engine. The Bash guard is installed."
    fi
    # A machine-local binary, never committed. Dev mode already ignores .claude/.
    if [[ "$GUARD_ENGINE_STATUS" == 0 && "$DEV" != true ]] && ! git -C "$TARGET" check-ignore -q "$GUARD_ENGINE_BIN_REL" 2>/dev/null; then
      GITIGNORE="$TARGET/.gitignore"
      BIN_IGNORE="${GUARD_ENGINE_BIN_REL%/*}/"
      if [[ ! -f "$GITIGNORE" ]] || ! grep -qxF "$BIN_IGNORE" "$GITIGNORE"; then
        { [[ -f "$GITIGNORE" && -s "$GITIGNORE" ]] && echo ""
          echo "# Repo Skills loom-guard binary (--guard-engine=rust; downloaded, never committed)"
          echo "$BIN_IGNORE"; } >>"$GITIGNORE"
        success "Added $BIN_IGNORE to .gitignore"
      fi
    fi
  fi
elif [[ "$GUARD_POLICY" == disabled ]]; then
  # Explicit opt-out (repo#557): neither the payload (copy OR --dev symlink)
  # nor the settings.json entry. An entry or script left over from an earlier
  # install is NOT removed — that stays an explicit operator action.
  info "Destructive-command guard disabled ($GUARD_POLICY_REASON) — not copying or wiring guard-destructive.sh"
  if [[ -e "$TARGET/$HOOK_INSTALL_REL" || -L "$TARGET/$HOOK_INSTALL_REL" ]] \
    || { [[ -f "$SETTINGS_JSON" ]] && grep -qF "$HOOK_INSTALL_REL" "$SETTINGS_JSON" 2>/dev/null; }; then
    warning "A Repo Skills guard from an earlier install is still present (script and/or settings.json"
    warning "entry). The opt-out does not remove it; delete it by hand (or run uninstall.sh) if wanted."
  fi
else
  info "Another destructive-command guard is already wired in .claude/settings.json — skipping the guard-destructive.sh copy (nothing would run it) — deferring to it"
  unwire_own_guard
fi

# 3c. SessionStart handoff hook + settings.json wiring. Same colocation and
# `=rwx` rationale as the guard above. Wired unconditionally, like the guard:
# both the script and its settings entry live entirely inside the target repo,
# so there is nothing to gate behind a confirm and behaviour is identical with
# and without --yes.
for hook_rel in "$SESSIONSTART_HOOK_INSTALL_REL" "$AGY_BRIDGE_INSTALL_REL" "$AGY_HANDOFF_INSTALL_REL"; do
  hook_src="hooks/repo/${hook_rel##*/}"
  install_file "$SOURCE_ROOT/$hook_src" "$TARGET/$hook_rel" "$hook_src" =rwx
  success_installed "$hook_rel"
done
merge_settings_sessionstart_hook

mkdir -p "$TARGET/.claude/skills/repo/scripts"

# 3d-2. Fork-network sweep script for /repo:scrub --forks. Same colocation +
# `=rwx` rationale as the hooks above: SKILL.md, README.md, and
# commands/repo/scrub.md all document it as installed to
# .claude/skills/repo/scripts/, so it must actually ship there (repo#298).
install_file "$SOURCE_ROOT/scripts/repo/repo-scrub-forks.sh" \
  "$TARGET/.claude/skills/repo/scripts/repo-scrub-forks.sh" "scripts/repo/repo-scrub-forks.sh" =rwx
success_installed ".claude/skills/repo/scripts/repo-scrub-forks.sh"

# Organization-policy deployment runs from a client without a source checkout.
install_file "$SOURCE_ROOT/scripts/repo/repo-org-policy.py" \
  "$TARGET/.claude/skills/repo/scripts/repo-org-policy.py" "scripts/repo/repo-org-policy.py" =rwx
success_installed ".claude/skills/repo/scripts/repo-org-policy.py"

# /repo:optimize-ci's deterministic half (workflow parsing, required-check
# lookup, run-history evidence). Same colocation + `=rwx` rationale as the
# helpers above: the command file invokes it from .claude/skills/repo/scripts/.
install_file "$SOURCE_ROOT/scripts/repo/repo-optimize-ci.py" \
  "$TARGET/.claude/skills/repo/scripts/repo-optimize-ci.py" "scripts/repo/repo-optimize-ci.py" =rwx
success_installed ".claude/skills/repo/scripts/repo-optimize-ci.py"

# 3e. Consumer-side resync script — requirement C7 of INSTALLER-CONTRACT.md.
# Same colocation + `=rwx` rationale as the scripts above. This is what lets a
# consumer repo (or a fleet-wide driver such as 2am/scripts/fleet-resync.sh)
# refresh the copied surfaces non-destructively without a full installer
# invocation driven from outside. Installing it is what makes the consumer
# self-sufficient, so it ships on every install, dev mode included.
install_file "$SOURCE_ROOT/scripts/repo/resync-installed.sh" \
  "$TARGET/.claude/skills/repo/scripts/resync-installed.sh" "scripts/repo/resync-installed.sh" =rwx
success_installed ".claude/skills/repo/scripts/resync-installed.sh"

# 3f. Codex-side skill surface (.agents/skills/repo/). Codex CLI discovers
# skills by scanning `.agents/skills` from the cwd up to the repo root, in the
# open Agent Skills format — a directory holding SKILL.md — so this is a repo-scoped install that needs no config file and
# no write outside the target. lib/codex-skill.sh's header records how that
# format was confirmed and which single adaptation it forces (the `name` must be
# a lowercase slug matching its directory, which "Repo Skills" is not).
#
# The BODY is the canonical skills/repo/SKILL.md (a thin router), and each
# repo-<verb> skill is rendered from the same commands/repo/*.md Claude Code
# registers as /repo:<verb> — one procedure body per workflow, packaged for a
# second runtime rather than rewritten for it.
#
# SKILL.md is generated (never symlinked) even under --dev, because the whole
# point of the Codex copy is frontmatter a symlink to the source would not have.
# A legacy `.agents/` mirror of the .claude/ tree (an older/other writer) is warned
# about, never migrated or deleted — the layout is unverifiable, so it is the
# operator's call.
if [[ "$CODEX" == true ]]; then
  LEGACY_AGENTS_PATHS=()
  for _legacy in ".agents/commands/repo" "$CODEX_SKILL_REL/hooks"; do
    [[ -e "$TARGET/$_legacy" ]] && LEGACY_AGENTS_PATHS+=("$_legacy/")
  done
  if [[ ${#LEGACY_AGENTS_PATHS[@]} -gt 0 ]]; then
    warning "Found a legacy .agents/ mirror layout: ${LEGACY_AGENTS_PATHS[*]}"
    warning "The installer does not migrate or delete it. If $CODEX_SKILL_REL/SKILL.md has no"
    warning "Repo Skills marker the Codex surface is left untouched. To get the canonical"
    warning "layout, move the legacy .agents/ mirror aside and re-run this installer."
  fi
fi
if [[ "$CODEX" != true ]]; then
  info "Skipping the Codex skill surface at $CODEX_SKILL_REL/ (--no-codex)"
elif _codex_link="$(codex_skill_linked_parent "$CODEX_SKILL_MD")" && codex_target_is_foreign; then
  # Its marker, if it has one, is another checkout's (lib/codex-skill.sh, repo#1692).
  warning "$CODEX_SKILL_REL is reached through the symlink ${_codex_link#"$TARGET"/}, so it belongs to"
  warning "wherever that points. Leaving it and everything beside it untouched — the Claude Code"
  warning "surface installed normally. Replace the link with a real directory and re-run to"
  warning "install the Codex surface here too, or pass --no-codex to silence this."
elif codex_target_is_foreign; then
  warning "$CODEX_SKILL_REL/SKILL.md exists but carries no Repo Skills marker, so it is"
  warning "someone else's skill sharing the name 'repo'. Leaving it and everything beside"
  warning "it untouched — the Claude Code surface installed normally. Move or rename that"
  warning "skill and re-run to install the Codex surface too, or pass --no-codex to silence this."
else
  # Check the existing umbrella's marker before installation can create one.
  codex_migrate_unpinned_references "$TARGET" false report_legacy_reference ||
    error "Could not finish migrating $CODEX_REFERENCES_REL. Fix the reported paths and re-run the installer."
  mkdir -p "$TARGET/$CODEX_SKILL_REL"
  # Not an install_file() call (it is generated, never symlinked), so the C10 pin
  # has to be consulted explicitly here — a pin honored on the Claude surface but
  # not the Codex one would be a pin only half the time.
  if resync_ignore_is_pinned "$CODEX_SKILL_REL/SKILL.md"; then
    info "Pinned (repo-owned, left alone): $CODEX_SKILL_REL/SKILL.md"
  else
    CODEX_SKILL_TMP="$(mktemp)"
    if codex_skill_render "$SOURCE_ROOT/skills/repo/SKILL.md" "$COMMANDS" >"$CODEX_SKILL_TMP"; then
      assert_no_placeholders "$CODEX_SKILL_TMP" "$CODEX_SKILL_REL/SKILL.md"
      mv "$CODEX_SKILL_TMP" "$CODEX_SKILL_MD"
      success "Installed $CODEX_SKILL_REL/SKILL.md"
    else
      rm -f "$CODEX_SKILL_TMP"
      error "Could not render $CODEX_SKILL_REL/SKILL.md: skills/repo/SKILL.md has no 'description' in its frontmatter, which the Agent Skills format requires."
    fi
  fi

  CODEX_INSTALLED=true

  # Shared reference guides, same payload as the Claude surface (rendered, never
  # symlinked: the Codex copy is generated like SKILL.md).
  _ref_count=0
  for _ref in "$SOURCE_ROOT"/skills/repo/references/*.md; do
    [[ -f "$_ref" ]] || continue
    mkdir -p "$TARGET/$CODEX_REFERENCES_REL"
    _ref_name="$(basename "$_ref")"
    if resync_ignore_is_pinned "$CODEX_REFERENCES_REL/$_ref_name"; then
      info "Pinned (repo-owned, left alone): $CODEX_REFERENCES_REL/$_ref_name"
    else
      render <"$_ref" >"$TARGET/$CODEX_REFERENCES_REL/$_ref_name"
      assert_no_placeholders "$TARGET/$CODEX_REFERENCES_REL/$_ref_name" "$CODEX_REFERENCES_REL/$_ref_name"
      _ref_count=$((_ref_count + 1))
    fi
  done
  success "Installed $_ref_count reference guides into $CODEX_REFERENCES_REL/"

  # Per-command skills (repo#676): each selected command is also its own
  # `repo-<verb>` skill so Codex lists the verbs individually. Generated (never
  # symlinked) like SKILL.md. Ownership is per directory: a `repo-<verb>` dir
  # whose SKILL.md carries no marker is someone else's and is left alone.
  CODEX_CMD_WRITTEN=0
  CODEX_CMD_LEFT=0
  while IFS= read -r cmd; do
    [[ -n "$cmd" ]] || continue
    cmd_rel="$(codex_command_skill_rel "$cmd")"
    cmd_md="$TARGET/$cmd_rel/SKILL.md"
    if [[ -f "$cmd_md" ]] && ! codex_skill_is_managed "$cmd_md" --include-pinned; then
      warning "$cmd_rel/SKILL.md exists but carries no Repo Skills marker; leaving it untouched"
      CODEX_CMD_LEFT=$((CODEX_CMD_LEFT + 1))
    elif resync_ignore_is_pinned "$cmd_rel/SKILL.md"; then
      CODEX_CMD_LEFT=$((CODEX_CMD_LEFT + 1))
    else
      CODEX_CMD_TMP="$(mktemp)"
      if codex_command_skill_render "$SOURCE_ROOT/commands/repo/$cmd.md" >"$CODEX_CMD_TMP"; then
        assert_no_placeholders "$CODEX_CMD_TMP" "$cmd_rel/SKILL.md"
        mkdir -p "$TARGET/$cmd_rel"
        mv "$CODEX_CMD_TMP" "$cmd_md"
        CODEX_CMD_WRITTEN=$((CODEX_CMD_WRITTEN + 1))
      else
        rm -f "$CODEX_CMD_TMP"
        error "Could not render $cmd_rel/SKILL.md: commands/repo/$cmd.md needs a 'description' in its frontmatter and a valid skill name."
      fi
    fi
  done <<<"$COMMANDS"
  success "Installed $CODEX_CMD_WRITTEN per-command Codex skills ($CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX*/)$([[ "$CODEX_CMD_LEFT" -gt 0 ]] && echo " ($CODEX_CMD_LEFT left alone: pinned or not ours)")"

  # Same tracked-metadata emitter and same C5 guarantees as the Claude surface,
  # so the Codex surface is self-describing and the resync can tell an install
  # that predates it from one the operator declined with --no-codex. There is
  # deliberately no SECOND machine-local sidecar: the sidecar's only job is to
  # point at the source clone, one pointer per install is enough, and a second
  # gitignored-and-untracked file would double the C6 bookkeeping for no extra
  # information.
  metadata_tracked_json "$VERSION" "$COMMIT" "$DEV" \
    "$([[ -n "$SKILLS_FILTER" ]] && echo true || echo false)" "$COMMANDS" "$GUARD_HOOK_INSTALLED" \
    "$GUARD_POLICY" "$TAG" \
    >"$CODEX_SKILL_DIR/install-metadata.json"
  success "Wrote $CODEX_SKILL_REL/install-metadata.json"

  configure_copy_agents_hooks "$GUARD_HOOK_INSTALLED"
  CODEX_HINT=" In Antigravity CLI (\`agy\`) invoke \`/repo-help\`; in Codex CLI use \`\$repo-help\` (or \`/skills\`)."
fi
if [[ "$CODEX_INSTALLED" != true ]]; then
  clear_agents_wiring
fi

# Every payload destination has now been offered to the C10 pin list, so any
# entry that still matched nothing is dead: a typo, or a path this tool no
# longer ships. Named loudly here rather than left silent — a pin that LOOKS
# installed and does nothing is exactly how the customization behind repo#511
# got clobbered four times. Placed before all three exit paths below (dev mode,
# gitignored destination, normal end) so the warning fires on every one.
resync_ignore_warn_dead_pins

# Keep the working copy and both helpers' backups together. The subshell
# cleans them up and restores TMPDIR before confirmation or any real edit.
preview_shell_wrappers() (  # <rcfile> <shell> <flags>
  local rc="$1" shell="$2" flags="$3" dir before after
  preview_error() { warning "shell wrapper: could not prepare a preview: $*"; exit 1; }

  dir="$(mktemp -d "${TMPDIR:-/tmp}/repo-skills-preview.XXXXXX")" \
    || preview_error "could not create a temporary directory"
  trap 'rm -rf -- "$dir" || exit 1' EXIT
  export TMPDIR="$dir"
  after="$dir/rc"
  if [[ -f "$rc" ]]; then
    cp "$rc" "$after" || preview_error "could not copy $rc"
    # A read-only copy would make the helper's mv prompt before the diff.
    chmod u+rw "$after" || preview_error "could not make the preview copy writable"
  fi

  # Claude creates a missing rc and backs up the original (possibly empty)
  # contents. Save that path before Codex replaces SHELL_WRAPPER_BACKUP.
  shell_wrapper_install "$after" "$flags" || preview_error "$SHELL_WRAPPER_ERROR"
  before="$SHELL_WRAPPER_BACKUP"
  shell_wrapper_install_codex "$after" || preview_error "$SHELL_WRAPPER_ERROR"

  echo ""
  info "claude + codex shell wrappers ($shell) would change $rc:"
  # diff returns 1 for pending changes. Any other failure must stop the edit.
  { diff -u "$before" "$after" || [[ $? == 1 ]]; } | tail -n +3 \
    || preview_error "could not show the diff for $rc"
)

# 3g. Optional shell `claude` wrapper — surfaces a pending /repo:handoff note
# to the HUMAN before Claude starts (the SessionStart hook above is the half
# Claude itself sees). This is the one thing install.sh writes outside the
# target repo, so unlike every step above it is opt-in and defensive: a
# strict no-op under --yes without --shell-wrapper, the pending diff is always
# shown before anything is written, an interactive install without the flag
# still offers it via confirm (default N), and the rc file is backed up before
# every edit. Runs unconditionally (before the dev-mode / gitignored-target
# early exits below) since it is independent of $TARGET entirely.
if [[ "$YES" == true && "$SHELL_WRAPPER" != true ]]; then
  : # strict no-op — the rc file is neither read nor written
else
  SW_SHELL="$(shell_wrapper_detect_shell)" || true
  if [[ -z "$SW_SHELL" || "$SW_SHELL" == "unknown" ]]; then
    warning "claude shell wrapper: could not detect a supported shell (checked \$SHELL, \$ZSH_VERSION, \$BASH_VERSION) — skipping"
  elif [[ "$SW_SHELL" == "fish" ]]; then
    warning "claude shell wrapper: detected fish, which isn't supported yet (zsh/bash only) — skipping rather than half-supporting it"
  else
    SW_RC="$(shell_wrapper_rc_path "$SW_SHELL")"
    if ! shell_wrapper_plan "$SW_RC"; then
      warning "claude shell wrapper: $SHELL_WRAPPER_ERROR"
    else
      if preview_shell_wrappers "$SW_RC" "$SW_SHELL" "$SHELL_WRAPPER_FLAGS"; then
        SW_PROCEED=false
        if [[ "$SHELL_WRAPPER" == true ]]; then
          SW_PROCEED=true
        elif confirm "Install the claude shell wrapper into $SW_RC? [y/N] " N; then
          SW_PROCEED=true
        fi

        if [[ "$SW_PROCEED" == true ]]; then
          if shell_wrapper_install "$SW_RC" "$SHELL_WRAPPER_FLAGS"; then
            success "Installed claude shell wrapper into $SW_RC (backed up to $SHELL_WRAPPER_BACKUP)"
          else
            warning "claude shell wrapper: could not install it: $SHELL_WRAPPER_ERROR"
          fi
          if shell_wrapper_install_codex "$SW_RC"; then
            success "Installed codex shell wrapper into $SW_RC (backed up to $SHELL_WRAPPER_BACKUP)"
          else
            warning "codex shell wrapper: could not install it: $SHELL_WRAPPER_ERROR"
          fi
        else
          info "Skipped the claude + codex shell wrappers"
        fi
      fi
    fi
  fi
fi

# The copy payload is installed again. Its ordinary uninstall policy applies.
if linked_uninstall_receipt_present "$TARGET"; then
  rm -f -- "$TARGET/$LINKED_UNINSTALL_RECEIPT"
  rmdir "$TARGET/.repo" 2>/dev/null || true
fi

# 4. CLAUDE.md block (replace existing block in place, else append).
# Skipped in dev mode: the symlinked install is machine-local (absolute symlinks
# must not be committed), so instead of advertising it in a committed CLAUDE.md
# we ensure .claude/ is gitignored and leave CLAUDE.md untouched.
if [[ "$DEV" == true ]]; then
  GITIGNORE="$TARGET/.gitignore"
  if [[ ! -f "$GITIGNORE" ]] || ! grep -qxF '.claude/' "$GITIGNORE"; then
    { [[ -f "$GITIGNORE" && -s "$GITIGNORE" ]] && echo ""; echo "# Repo Skills dev-mode symlinks (machine-local, do not commit)"; echo ".claude/"; } >>"$GITIGNORE"
    success "Added .claude/ to .gitignore"
  fi
  # The Codex surface is machine-local in dev mode too (it records the source
  # clone), so it gets the same treatment. Scoped to this
  # package's own directory rather than all of .agents/skills/, which other tools
  # and the consumer share.
  #
  # Gated on the same ownership check every other Codex write site uses: when
  # .agents/skills/repo/ is someone else's hand-authored skill we installed
  # nothing there, so ignoring it would hide THEIR files from git under a
  # comment claiming a surface we do not own.
  if [[ "$CODEX" == true ]] && ! codex_target_is_foreign \
    && { [[ ! -f "$GITIGNORE" ]] || ! grep -qxF "$CODEX_SKILL_REL/" "$GITIGNORE"; }; then
    { [[ -f "$GITIGNORE" && -s "$GITIGNORE" ]] && echo ""
      echo "# Repo Skills dev-mode Codex surface (machine-local, do not commit)"
      echo "$CODEX_SKILL_REL/"; } >>"$GITIGNORE"
    success "Added $CODEX_SKILL_REL/ to .gitignore"
  fi
  if [[ "$CODEX" == true ]] && ! codex_target_is_foreign \
    && { [[ ! -f "$GITIGNORE" ]] || ! grep -qxF "$CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX*/" "$GITIGNORE"; }; then
    { [[ -f "$GITIGNORE" && -s "$GITIGNORE" ]] && echo ""
      echo "# Repo Skills dev-mode per-command Codex skills (machine-local, do not commit)"
      echo "$CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX*/"; } >>"$GITIGNORE"
    success "Added $CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX*/ to .gitignore"
  fi
  reconcile_orphaned_block
  if [[ "$CODEX_INSTALLED" == true ]]; then clear_agents_md_block; fi
  echo ""
  success "Repo Skills v$VERSION dev-installed (symlinked). Edits to source are live. Try /repo:help in Claude Code.$CODEX_HINT"
  exit "$GUARD_ENGINE_STATUS"
fi

CLAUDE_MD="$TARGET/CLAUDE.md"

# Requirement C9 of INSTALLER-CONTRACT.md: sweep the installed payload roots
# through git check-ignore and WARN (never fail) about any file hidden by the
# consumer repo's .gitignore — see lib/gitignore-check.sh. Run at every
# non-dev exit point so the warning fires regardless of which branch below
# returns first.
#
# Payload roots, not "every file this run wrote": a root can pre-date this run
# (e.g. an existing .claude/skills/repo/) and can hold runtime output the
# installer never writes (guard-hook logs under logs/) — lib/gitignore-check.sh
# excludes that runtime output by construction so the sweep only ever flags
# installed content (repo#425).
run_gitignore_sweep() {
  local -a payload_dirs=("$TARGET/.claude/skills/repo" "$TARGET/.claude/commands/repo")
  [[ "$CODEX_INSTALLED" == true ]] && payload_dirs+=("$CODEX_SKILL_DIR")
  if [[ "$CODEX_INSTALLED" == true ]]; then
    local d
    for d in "$TARGET/$CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX"*/; do
      [[ -f "${d}SKILL.md" ]] && codex_skill_is_managed "${d}SKILL.md" --include-pinned && payload_dirs+=("${d%/}")
    done
  fi
  warn_gitignored_payload "$TARGET" "${payload_dirs[@]}"
}

manage_agents_md_block() {
  local agents_md="$TARGET/AGENTS.md" block_file
  [[ "$CODEX_INSTALLED" == true ]] || return 0
  if ! agents_pointer_visible "$CODEX_SKILL_REL/SKILL.md"; then
    clear_agents_md_block
    return 0
  fi
  block_file="$(mktemp)"
  {
    echo "$MARKER_BEGIN"
    echo "This repository has [Repo Skills](https://github.com/2AMLogic/repo) v$VERSION installed —"
    echo "general repository hygiene and environment workflows invoked as \`/repo-<command>\` in"
    echo "Antigravity CLI (\`agy\`) or \`\$repo-<command>\` in Codex CLI. Run \`/repo-help\` (\`\$repo-help\`"
    echo "in Codex) for the command list, or see \`.agents/skills/repo/SKILL.md\` for the full guide."
    echo "Hygiene commands apply safe, reversible fixes by default and report each change; run with"
    echo "\`--ask\` to review first, and \`--prune\` to allow irreversible removals. Managed by"
    echo "\`install.sh\` — edit outside the markers only."
    echo "$MARKER_END"
  } >"$block_file"
  write_markdown_marker_block "$agents_md" "AGENTS.md" "$block_file"
  rm -f "$block_file"
}

if dest_is_gitignored; then
  warning "Install destination (.claude/commands) is gitignored in $TARGET;"
  warning "skipping the CLAUDE.md pointer block (a committed pointer to uncommitted command"
  warning "files is not what you want). The /repo:* commands still work in-session."
  reconcile_orphaned_block
  manage_agents_md_block
  run_gitignore_sweep
  echo ""
  success "Repo Skills v$VERSION installed. Try /repo:help in Claude Code.$CODEX_HINT"
  exit "$GUARD_ENGINE_STATUS"
fi

# The block is intentionally lightweight: a pointer to the real docs, not an
# inlined command dump. `/repo:help` and SKILL.md carry the authoritative,
# always-current command list; duplicating it here just goes stale.
BLOCK_FILE="$(mktemp)"
{
  echo "$MARKER_BEGIN"
  echo "This repository has [Repo Skills](https://github.com/2AMLogic/repo) v$VERSION installed —"
  echo "general repository hygiene and environment commands invoked as \`/repo:<command>\`. Run"
  echo "\`/repo:help\` for the command list, or see \`.claude/skills/repo/SKILL.md\` for the full"
  echo "guide. Hygiene commands apply safe, reversible fixes by default and report each"
  echo "change; run with \`--ask\` to review first, and \`--prune\` to allow irreversible"
  echo "removals. Managed by \`install.sh\` — edit outside the markers only."
  echo "$MARKER_END"
} >"$BLOCK_FILE"

write_markdown_marker_block "$CLAUDE_MD" "CLAUDE.md" "$BLOCK_FILE"
rm -f "$BLOCK_FILE"

manage_agents_md_block

run_gitignore_sweep

echo ""
success "Repo Skills v$VERSION installed. Try /repo:help in Claude Code.$CODEX_HINT"
exit "$GUARD_ENGINE_STATUS"
