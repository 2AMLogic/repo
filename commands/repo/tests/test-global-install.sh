#!/usr/bin/env bash
# Global install mode — `install.sh --global` / `uninstall.sh --global` (repo#1554).
#
# Usage: ./commands/repo/tests/test-global-install.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# WHY THIS FILE EXISTS: `--global` links the current user's home directory to a
# channel of the link root, so the /repo commands are on offer in every
# workspace, configured or not. It is the one mode that writes under $HOME, so
# this suite holds it to the properties a write into a home directory needs,
# each in an isolated $HOME with a scratch --root:
#
#   - a refusal (a missing channel, a foreign file, directory or symlink at a
#     link path, a manifest it cannot merge into) happens BEFORE any write;
#   - `--dry-run` writes nothing under $HOME, and nothing into the repository
#     the installer is run from;
#   - a second run changes nothing;
#   - skills and manifest entries the user already had are left alone, on
#     install and on uninstall, and the home comes back as it was seeded;
#   - the receipt path is held to the same rule: what is there is rewritten or
#     removed only while it is a Repo Skills global receipt, and a run stops
#     if it changes at the prompt or while the plan is being applied;
#   - moving the channel surfaces new commands with no re-run;
#   - the docs state the two things an operator must know (Claude Code's
#     precedence, and the commands whose repo-relative paths do not resolve in
#     an unconfigured workspace) — the command list is re-derived here, so it
#     cannot go stale.
#
# Structured like the sibling suites: pure bash (3.2-compatible — CI runs this
# under macOS's stock bash and BSD userland), no framework, PASS/FAIL/SKIP/TOTAL
# counters and a summary block. `pnpm test` delegates to this file via
# hooks/repo/tests/run.sh.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"
UNINSTALL_SH="$REPO_ROOT/uninstall.sh"
README="$REPO_ROOT/README.md"
CONTRACT="$REPO_ROOT/INSTALLER-CONTRACT.md"
RUN_SH="$REPO_ROOT/hooks/repo/tests/run.sh"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains)
# plus the PASS/FAIL/SKIP/TOTAL counters and color vars are shared across the
# repo test suites — see lib/assert.sh (repo#307).
source "$SCRIPT_DIR/lib/assert.sh"
# Fixture hermeticity (repo#518): a Loom-dispatched session overrides git
# config through GIT_CONFIG_* env pairs, which fixture repos inherit unless the
# override is scrubbed — see lib/git-fixture.sh.
source "$SCRIPT_DIR/lib/git-fixture.sh"
git_fixture_scrub_env

for f in "$INSTALL_SH" "$UNINSTALL_SH" "$README" "$CONTRACT" "$RUN_SH"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: $f not found" >&2
        exit 1
    fi
done
for tool in jq python3; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "FATAL: $tool is required to run these tests" >&2
        exit 1
    fi
done

SCRATCH="$(alloc_scratch)" || exit 1
trap 'find "$SCRATCH" -type d ! -perm -0200 -exec chmod u+w {} +; rm -rf "$SCRATCH"' EXIT
umask 0002
VER="$(tr -d '[:space:]' <"$REPO_ROOT/VERSION")"
N_COMMANDS="$(ls "$REPO_ROOT/commands/repo"/*.md | wc -l | tr -d ' ')"

# ---------------------------------------------------------------------------
# Fixtures and runners
# ---------------------------------------------------------------------------
ROOT="$SCRATCH/link root"            # scratch link root (a space in the name, as operators use)
mkdir -p "$ROOT"
EMPTY_HOME="$SCRATCH/empty-home"     # the home the --host runs themselves run under
mkdir -p "$EMPTY_HOME"
WORKSPACE="$SCRATCH/workspace"       # an unrelated git repo every install runs from
git_fixture_init "$WORKSPACE"
git -C "$WORKSPACE" -c user.name=fixture -c user.email=fixture@example.invalid \
    commit -q --allow-empty -m initial

mode_of() {  # <path> — access mode, GNU or BSD stat
    stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}
mtime_of() {  # <path> — modification time in seconds since the epoch, GNU or BSD stat
    stat -c '%Y' "$1" 2>/dev/null || stat -f '%m' "$1"
}
state_of() {  # <path> — absent | file | directory | symlink <target>
    if [[ -L "$1" ]]; then printf 'symlink %s\n' "$(readlink "$1")"
    elif [[ -d "$1" ]]; then echo directory
    elif [[ -e "$1" ]]; then echo file
    else echo absent; fi
}
fingerprint() {  # <dir> — every file, link and directory below <dir>, with mode and target
    # A hosted tree is read-only, so this never follows a link out of <dir>.
    [[ -d "$1" ]] || { echo "ABSENT"; return; }
    (cd "$1" && find . \( -type f -o -type l \) | LC_ALL=C sort | while IFS= read -r f; do
        if [[ -L "$f" ]]; then printf '%s SYMLINK %s\n' "$f" "$(readlink "$f")"
        else printf '%s %s %s\n' "$f" "$(cksum <"$f")" "$(mode_of "$f")"; fi
      done; find . -type d | LC_ALL=C sort)
}

SKILL_FRONTMATTER='---
name: %s
description: %s
---'
seed_home() {  # <home> — a user's home before any Repo Skills global install
    mkdir -p "$1/.claude" "$1/.gemini/config/skills/personal" "$1/.codex/skills/other-skill"
    printf '%s\n' '{"model": "opus"}' >"$1/.claude/settings.json"
    printf -- "$SKILL_FRONTMATTER\n" personal "A dotfile-managed skill" >"$1/.gemini/config/skills/personal/SKILL.md"
    printf -- "$SKILL_FRONTMATTER\n" other-skill "A user skill" >"$1/.codex/skills/other-skill/SKILL.md"
    # Written the way the installer writes (jq's layout), so a round trip through
    # install and uninstall can be held to "byte-identical".
    jq -n '{comment: "mine", entries: [{path: "~/personal-skills"}, {path: "/opt/vendor/skills", exclude: ["retired"]}]}' \
        >"$1/.gemini/config/skills.json"
    chmod 0640 "$1/.gemini/config/skills.json"
}
RECEIPT_REL=".config/repo-skills/global-install.json"
# What a user may keep at the receipt path that is not a Repo Skills global
# receipt. "two-objects" and the target of "symlink" each hold what a receipt
# must hold, so only the one-object and regular-file rules turn them away.
RECEIPT_SHAPES="personal-json plain-text two-objects symlink dangling-link directory empty-file copy-mode-json"
seed_receipt() {  # <home> <shape> — put one of $RECEIPT_SHAPES at the receipt path
    local f="$1/$RECEIPT_REL"
    mkdir -p "${f%/*}" "$1/dotfiles"
    case "$2" in
        personal-json)  printf '%s\n' '{"owner":"personal"}' >"$f"; chmod 0600 "$f" ;;
        plain-text)     printf '%s\n' 'notes to self' >"$f" ;;
        two-objects)    printf '%s\n' '{"mode":"global"}' '{"mode":"global"}' >"$f" ;;
        symlink)        printf '%s\n' '{"mode":"global"}' >"$1/dotfiles/global-install.json"
                        ln -s "$1/dotfiles/global-install.json" "$f" ;;
        dangling-link)  ln -s "$1/dotfiles/missing.json" "$f" ;;
        directory)      mkdir "$f"; printf 'mine\n' >"$f/notes" ;;
        empty-file)     : >"$f" ;;
        copy-mode-json) printf '%s\n' '{"mode":"copy","version":"1.2.3"}' >"$f" ;;
    esac
}

new_source_copy() {  # <dir> <version> — this repo's installer payload at another VERSION
    local dir="$1" ver="$2"
    mkdir -p "$dir"
    cp "$INSTALL_SH" "$UNINSTALL_SH" "$dir/"
    cp -R "$REPO_ROOT/lib" "$REPO_ROOT/commands" "$REPO_ROOT/skills" "$REPO_ROOT/hooks" "$REPO_ROOT/scripts" "$dir/"
    printf '%s\n' "$ver" >"$dir/VERSION"
}

HOST_OUT=""; HOST_RC=0
host_install() {  # <installer> [install.sh args...] — output in HOST_OUT, status in HOST_RC
    local installer="$1"; shift
    HOST_OUT="$(HOME="$EMPTY_HOME" bash "$installer" --host --root "$ROOT" "$@" 2>&1 </dev/null)"
    HOST_RC=$?
}

G_OUT=""; G_RC=0
G_ROOT=""   # a scratch root other than $ROOT, for the cases that need one
ginstall() {  # <home> [install.sh args...] — runs from $WORKSPACE; output in G_OUT, status in G_RC
    local home="$1"; shift
    G_OUT="$(cd "$WORKSPACE" && HOME="$home" bash "$INSTALL_SH" --global --root "${G_ROOT:-$ROOT}" "$@" 2>&1 </dev/null)"
    G_RC=$?
}
guninstall() {  # <home> [uninstall.sh args...] — output in G_OUT, status in G_RC
    local home="$1"; shift
    G_OUT="$(cd "$WORKSPACE" && HOME="$home" bash "$UNINSTALL_SH" --global "$@" 2>&1 </dev/null)"
    G_RC=$?
}
n_repo_skills() {  # <codex-skills-dir> — how many of its entries are the umbrella or a per-command skill
    local n=0 d
    for d in "$1"/repo*; do
        if [[ -d "$d" ]]; then n=$((n + 1)); fi
    done
    echo "$n"
}
# Kept in a file, not in a here-document inside $(...): bash 3.2 reads a
# command substitution by matching quotes and parentheses through its body.
AT_PROMPT_PY="$SCRATCH/at-prompt.py"
cat >"$AT_PROMPT_PY" <<'PY'
import os, pty, select, subprocess, sys
hook, home, cmd = sys.argv[1], sys.argv[2], sys.argv[3:]
master, slave = pty.openpty()
proc = subprocess.Popen(cmd, stdin=slave, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
os.close(slave)
fd, out, answered = proc.stdout.fileno(), b"", False
while True:
    if not select.select([fd], [], [], 120)[0]:
        out += b"\nat_prompt: no output for 120s\n"
        proc.kill()
        break
    chunk = os.read(fd, 65536)
    if not chunk:
        break
    out += chunk
    if b"Proceed? [" in out and not answered:
        answered = True
        subprocess.check_call(["bash", "-c", hook, "at-prompt", home])
        os.write(master, b"y\n")
sys.stdout.buffer.write(out)
sys.exit(proc.wait())
PY
at_prompt() {  # <home> <hook> <script> [args...] — <script> --global without -y, its
    # stdin a pseudo-terminal (install.sh's prompt refuses anything else). When
    # it asks to proceed, <hook> runs (bash; $1 is <home>) and only then is the
    # prompt answered "y": the one point where a user can change the home
    # between the plan and the writes. Output in G_OUT, status in G_RC.
    local home="$1" hook="$2" script="$3"; shift 3
    G_OUT="$(cd "$WORKSPACE" && python3 "$AT_PROMPT_PY" "$hook" "$home" env "HOME=$home" \
        bash "$script" --global "$@" 2>&1 </dev/null)"
    G_RC=$?
}
manifest_entries() {  # <home> — the skills.json "entries", compact, one per line
    jq -c '.entries // [] | .[]' "$1/.gemini/config/skills.json" 2>/dev/null
}
receipt_field() {  # <home> <jq filter> — a field of the home's ownership receipt
    jq -r "$2" "$1/.config/repo-skills/global-install.json" 2>/dev/null
}

echo "global install mode suite (install.sh --global / uninstall.sh --global)"
echo "========================================================================"

# ---------------------------------------------------------------------------
echo ""
echo "-- help: the flags are documented --"
HELP_OUT="$(bash "$INSTALL_SH" --help 2>&1 </dev/null)"
assert_contains "install.sh --help documents --global" "$HELP_OUT" "--global"
assert_contains "install.sh --help documents --no-claude" "$HELP_OUT" "--no-claude"
assert_contains "install.sh --help documents --codex" "$HELP_OUT" "--codex"
assert_contains "install.sh --help states the Claude Code precedence" "$HELP_OUT" "a user-level skill overrides a project"
HELP_OUT="$(bash "$UNINSTALL_SH" --help 2>&1 </dev/null)"
assert_contains "uninstall.sh --help documents --global" "$HELP_OUT" "--global"

# ---------------------------------------------------------------------------
echo ""
echo "-- a missing channel fails before any write and names the --host command --"
H="$SCRATCH/h-missing"; mkdir -p "$H"
EMPTY_ROOT="$SCRATCH/empty-root"; mkdir -p "$EMPTY_ROOT"
BEFORE="$(fingerprint "$H")"
WORK_BEFORE="$(fingerprint "$WORKSPACE")"
G_ROOT="$EMPTY_ROOT"
ginstall "$H" -y
assert_eq "install.sh --global against a link root with no channel exits 1" "1" "$G_RC"
assert_contains "the refusal prints the install.sh --host command" "$G_OUT" \
    "install.sh --host --root $EMPTY_ROOT --channel stable"
assert_eq "the refusal writes nothing under \$HOME" "$BEFORE" "$(fingerprint "$H")"
ginstall "$H" -y --link=release
assert_eq "install.sh --global --link=<unhosted channel> exits 1" "1" "$G_RC"
assert_contains "the refusal names the channel that was asked for" "$G_OUT" "channel 'release' is not installed"
assert_eq "that refusal writes nothing under \$HOME either" "$BEFORE" "$(fingerprint "$H")"
G_ROOT=""
host_install "$INSTALL_SH" --channel stable
if [[ "$HOST_RC" -ne 0 ]]; then
    echo "FATAL: could not host a channel in the scratch link root:" >&2
    echo "$HOST_OUT" >&2
    exit 1
fi
CHANNEL="$ROOT/repo/stable"
ginstall "$H" -y
assert_eq "the same command succeeds once the channel is hosted" "0" "$G_RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- --dry-run writes nothing under \$HOME or the repository it runs from --"
H="$SCRATCH/h-dry"; mkdir -p "$H"
HOME_BEFORE="$(fingerprint "$H")"
ginstall "$H" --dry-run
assert_eq "install.sh --global --dry-run exits 0" "0" "$G_RC"
assert_eq "the dry run leaves \$HOME exactly as it was" "$HOME_BEFORE" "$(fingerprint "$H")"
assert_eq "the dry run leaves the repository it ran from exactly as it was" "$WORK_BEFORE" "$(fingerprint "$WORKSPACE")"
assert_eq "the dry run leaves git status clean in the repository it ran from" "" "$(git -C "$WORKSPACE" status --porcelain)"
assert_contains "the dry run says it would write" "$G_OUT" "Would write:"
assert_not_contains "the dry run does not ask to proceed" "$G_OUT" "Proceed?"
for sub in commands/repo skills/repo codex-skills; do
    assert_contains "the dry run names the link to $sub" "$G_OUT" " -> $CHANNEL/$sub"
done
assert_contains "the dry run names the skills.json registration" "$G_OUT" "$H/.gemini/config/skills.json"
assert_contains "the dry run names the ownership receipt" "$G_OUT" "$H/.config/repo-skills/global-install.json"
assert_contains "the dry run names the directories it would create" "$G_OUT" "new directories:"

# ---------------------------------------------------------------------------
echo ""
echo "-- install: links, manifest entry, receipt — and nothing anywhere else --"
H="$SCRATCH/h-install"; mkdir -p "$H"
ginstall "$H" -y
assert_eq "install.sh --global -y exits 0" "0" "$G_RC"
assert_eq "links ~/.claude/commands/repo through the channel" "symlink $CHANNEL/commands/repo" "$(state_of "$H/.claude/commands/repo")"
assert_eq "links ~/.claude/skills/repo through the channel" "symlink $CHANNEL/skills/repo" "$(state_of "$H/.claude/skills/repo")"
assert_eq "links ~/.gemini/config/skills/repo to the channel's codex-skills" "symlink $CHANNEL/codex-skills" "$(state_of "$H/.gemini/config/skills/repo")"
assert_eq "registers codex-skills in skills.json, excluding the reference guides" \
    "{\"path\":\"$CHANNEL/codex-skills\",\"exclude\":[\"references\"]}" "$(manifest_entries "$H")"
assert_eq "the command link carries every command" "$N_COMMANDS" "$(ls "$H/.claude/commands/repo" | wc -l | tr -d ' ')"
assert_eq "the Antigravity link carries the umbrella and every per-command skill" "$((N_COMMANDS + 1))" \
    "$(n_repo_skills "$H/.gemini/config/skills/repo")"
assert_eq "the receipt names every link it wrote" ".claude/commands/repo .claude/skills/repo .gemini/config/skills/repo" \
    "$(receipt_field "$H" '.links[].path' | tr '\n' ' ' | sed 's/ $//')"
assert_eq "the receipt claims the manifest entry it added" "$CHANNEL/codex-skills" "$(receipt_field "$H" '.manifest_entry_path')"
assert_eq "the receipt records that it created skills.json" "true" "$(receipt_field "$H" '.manifest_created')"
assert_eq "the receipt records the link root and the channel" "$ROOT stable" "$(receipt_field "$H" '"\(.link_root) \(.channel)"')"
assert_eq "the receipt records every directory the installer created" \
    ".claude .claude/commands .claude/skills .config .config/repo-skills .gemini .gemini/config .gemini/config/skills" \
    "$(receipt_field "$H" '.created_dirs[]' | tr '\n' ' ' | sed 's/ $//')"
for absent in .codex .agents .claude/settings.json .claude/CLAUDE.md; do
    assert_eq "writes nothing at ~/$absent" "absent" "$(state_of "$H/$absent")"
done
assert_eq "the repository it ran from is untouched" "$WORK_BEFORE" "$(fingerprint "$WORKSPACE")"
assert_eq "the repository it ran from has a clean git status" "" "$(git -C "$WORKSPACE" status --porcelain)"
assert_contains "the installer states the Claude Code precedence" "$G_OUT" "overrides a repository's own .claude/skills/repo"
assert_contains "the installer states the repo-relative path limitation" "$G_OUT" ".claude/skills/repo/scripts"
assert_not_contains "the installer never says the global install yields to a repository's install" "$G_OUT" "yielding to"

# ---------------------------------------------------------------------------
echo ""
echo "-- a second run changes nothing --"
RECEIPT="$H/.config/repo-skills/global-install.json"
touch -t 202001010000 "$H/.gemini/config/skills.json" "$RECEIPT"
BEFORE="$(fingerprint "$H")"
MTIMES="$(mtime_of "$H/.gemini/config/skills.json") $(mtime_of "$RECEIPT")"
ginstall "$H" -y
assert_eq "the second install.sh --global exits 0" "0" "$G_RC"
assert_eq "the second run leaves \$HOME byte-identical" "$BEFORE" "$(fingerprint "$H")"
assert_eq "the second run rewrites neither skills.json nor the receipt" "$MTIMES" \
    "$(mtime_of "$H/.gemini/config/skills.json") $(mtime_of "$RECEIPT")"
assert_contains "the second run reports the links as unchanged" "$G_OUT" "Unchanged $H/.claude/commands/repo"

# ---------------------------------------------------------------------------
echo ""
echo "-- the flags describe the wanted state --"
ginstall "$H" -y --no-claude
assert_eq "install.sh --global --no-claude exits 0" "0" "$G_RC"
assert_eq "a later --no-claude run removes the Claude command link" "absent" "$(state_of "$H/.claude/commands/repo")"
assert_eq "a later --no-claude run removes the Claude skill link" "absent" "$(state_of "$H/.claude/skills/repo")"
assert_eq "and leaves the Antigravity link alone" "symlink $CHANNEL/codex-skills" "$(state_of "$H/.gemini/config/skills/repo")"
assert_eq "the receipt no longer names the Claude links" ".gemini/config/skills/repo" \
    "$(receipt_field "$H" '.links[].path' | tr '\n' ' ' | sed 's/ $//')"
assert_contains "the --no-claude run says the Claude links are skipped" "$G_OUT" "skipped (--no-claude)"
assert_not_contains "the --no-claude run warns about no precedence it did not install" "$G_OUT" "Precedence in Claude Code"
H="$SCRATCH/h-only-claude-off"; mkdir -p "$H"
ginstall "$H" -y --no-claude
assert_eq "a first run with --no-claude never creates ~/.claude" "absent" "$(state_of "$H/.claude")"

# ---------------------------------------------------------------------------
echo ""
echo "-- Codex CLI links: only where the directories exist, unless asked for --"
H="$SCRATCH/h-codex-exists"; mkdir -p "$H/.codex/skills"
ginstall "$H" -y
assert_eq "install.sh --global with an existing ~/.codex/skills exits 0" "0" "$G_RC"
assert_eq "wires ~/.codex/skills/repo where ~/.codex/skills exists" "symlink $CHANNEL/codex-skills" "$(state_of "$H/.codex/skills/repo")"
assert_eq "and does not create ~/.agents/skills for it" "absent" "$(state_of "$H/.agents")"
H="$SCRATCH/h-agents-exists"; mkdir -p "$H/.agents/skills"
ginstall "$H" -y
assert_eq "wires ~/.agents/skills/repo where ~/.agents/skills exists" "symlink $CHANNEL/codex-skills" "$(state_of "$H/.agents/skills/repo")"
assert_eq "and does not create ~/.codex/skills for it" "absent" "$(state_of "$H/.codex")"
H="$SCRATCH/h-codex-optin"; mkdir -p "$H"
ginstall "$H" -y --codex
assert_eq "install.sh --global --codex exits 0" "0" "$G_RC"
assert_eq "--codex creates ~/.codex/skills and links it" "symlink $CHANNEL/codex-skills" "$(state_of "$H/.codex/skills/repo")"
assert_eq "--codex still does not create ~/.agents/skills" "absent" "$(state_of "$H/.agents")"
assert_contains "the receipt names the opted-in Codex link" "$(receipt_field "$H" '.links[].path')" ".codex/skills/repo"
assert_contains "and the created ~/.codex/skills is recorded as the installer's" "$(receipt_field "$H" '.created_dirs[]')" ".codex/skills"
H="$SCRATCH/h-codex-neither"; mkdir -p "$H"
ginstall "$H" -y
assert_eq "without either directory and without --codex, ~/.codex is not created" "absent" "$(state_of "$H/.codex")"
assert_eq "and neither is ~/.agents" "absent" "$(state_of "$H/.agents")"
assert_contains "the run says why, naming --codex" "$G_OUT" "skipped ~/.codex/skills/repo: ~/.codex/skills does not exist (pass --codex to create it)"
assert_contains "and says it skipped ~/.agents/skills/repo too" "$G_OUT" "skipped ~/.agents/skills/repo: ~/.agents/skills does not exist"
H="$SCRATCH/h-codex-off"; mkdir -p "$H/.codex/skills" "$H/.agents/skills"
ginstall "$H" -y --no-codex
assert_eq "install.sh --global --no-codex exits 0" "0" "$G_RC"
assert_eq "--no-codex writes no ~/.codex/skills/repo" "absent" "$(state_of "$H/.codex/skills/repo")"
assert_eq "--no-codex writes no ~/.agents/skills/repo" "absent" "$(state_of "$H/.agents/skills/repo")"
assert_eq "--no-codex leaves the Antigravity surface in place" "symlink $CHANNEL/codex-skills" "$(state_of "$H/.gemini/config/skills/repo")"
assert_contains "the --no-codex run says the Codex links are skipped" "$G_OUT" "skipped (--no-codex)"
H="$SCRATCH/h-codex-optin"; ginstall "$H" -y --no-codex
assert_eq "a later --no-codex run removes the Codex link" "absent" "$(state_of "$H/.codex/skills/repo")"

# ---------------------------------------------------------------------------
echo ""
echo "-- another channel: --link=<channel> and --channel re-point every link --"
host_install "$INSTALL_SH" --channel canary
if [[ "$HOST_RC" -ne 0 ]]; then
    echo "FATAL: could not host a second channel in the scratch link root:" >&2
    echo "$HOST_OUT" >&2
    exit 1
fi
H="$SCRATCH/h-install"
ginstall "$H" -y
assert_eq "the default channel is stable" "symlink $CHANNEL/commands/repo" "$(state_of "$H/.claude/commands/repo")"
ginstall "$H" -y --link=canary
assert_eq "install.sh --global --link=canary exits 0" "0" "$G_RC"
assert_eq "the command link now points at canary" "symlink $ROOT/repo/canary/commands/repo" "$(state_of "$H/.claude/commands/repo")"
assert_eq "the skill link now points at canary" "symlink $ROOT/repo/canary/skills/repo" "$(state_of "$H/.claude/skills/repo")"
assert_eq "the manifest holds one entry, for canary" "{\"path\":\"$ROOT/repo/canary/codex-skills\",\"exclude\":[\"references\"]}" \
    "$(manifest_entries "$H")"
assert_eq "the receipt names the canary entry" "$ROOT/repo/canary/codex-skills" "$(receipt_field "$H" '.manifest_entry_path')"
ginstall "$H" -y --channel stable
assert_eq "--channel <name> is accepted under --global as well" "symlink $CHANNEL/skills/repo" "$(state_of "$H/.claude/skills/repo")"
assert_eq "and switching back leaves a single manifest entry" "1" "$(manifest_entries "$H" | wc -l | tr -d ' ')"

# ---------------------------------------------------------------------------
echo ""
echo "-- a channel upgrade surfaces new commands with no re-run --"
H_UP="$SCRATCH/h-upgrade"; mkdir -p "$H_UP/.codex/skills"
ginstall "$H_UP" -y
UPGRADE_BEFORE="$(fingerprint "$H_UP")"
SRC2="$SCRATCH/src-9.9.9"
new_source_copy "$SRC2" "9.9.9"
printf -- "$SKILL_FRONTMATTER\n" zzglobalprobe "A command added by a later release" >"$SRC2/commands/repo/zzglobalprobe.md"
printf '\n%s\n' 'UPGRADE-MARKER: this line exists only in the later release' >>"$SRC2/commands/repo/help.md"
host_install "$SRC2/install.sh" --channel stable
if [[ "$HOST_RC" -ne 0 ]]; then
    no "a later release is hosted onto the same channel" "$HOST_OUT"
else
    ok "a later release is hosted onto the same channel"
fi
assert_eq "the upgrade writes nothing under \$HOME" "$UPGRADE_BEFORE" "$(fingerprint "$H_UP")"
for rel in .claude/commands/repo/zzglobalprobe.md .gemini/config/skills/repo/repo-zzglobalprobe/SKILL.md \
           .codex/skills/repo/repo-zzglobalprobe/SKILL.md; do
    assert_eq "the new command is reachable at ~/$rel" "file" "$(state_of "$H_UP/$rel")"
done
assert_contains "an updated command is served from the new tree" "$(cat "$H_UP/.claude/commands/repo/help.md")" "UPGRADE-MARKER"
assert_eq "the channel's VERSION is the new release, read through a link" "9.9.9" \
    "$(cat "$H_UP/.gemini/config/skills/repo/../VERSION")"
host_install "$INSTALL_SH" --activate "$VER" --channel stable
if [[ "$HOST_RC" -ne 0 ]]; then
    no "the channel is pointed back at the release under test" "$HOST_OUT"
else
    ok "the channel is pointed back at the release under test"
fi
assert_eq "and rolling the channel back is just as visible through the links" "$VER" \
    "$(cat "$H_UP/.gemini/config/skills/repo/../VERSION")"
assert_not_contains "the rolled-back command no longer carries the later release's text" \
    "$(cat "$H_UP/.claude/commands/repo/help.md")" "UPGRADE-MARKER"
assert_eq "a command the later release added is gone again with it" "absent" "$(state_of "$H_UP/.claude/commands/repo/zzglobalprobe.md")"

# ---------------------------------------------------------------------------
echo ""
echo "-- a link whose channel is gone is still the installer's --"
H_D="$SCRATCH/h-dangling"; mkdir -p "$H_D"
ginstall "$H_D" -y --link=canary
rm "$ROOT/repo/canary"
assert_eq "removing the channel leaves a dangling link" "dangling" \
    "$([[ -L "$H_D/.claude/commands/repo" && ! -e "$H_D/.claude/commands/repo" ]] && echo dangling || echo "$(state_of "$H_D/.claude/commands/repo")")"
ginstall "$H_D" -y --link=canary
assert_eq "install.sh --global against a removed channel fails before any write" "1" "$G_RC"
guninstall "$H_D" -y
assert_eq "uninstall.sh --global still removes a dangling link" "absent" "$(state_of "$H_D/.claude/commands/repo")"
host_install "$INSTALL_SH" --channel canary

# ---------------------------------------------------------------------------
echo ""
echo "-- foreign content at a link path is left in place, named, and stops the run --"
n=0
for rel in .claude/commands/repo .claude/skills/repo .gemini/config/skills/repo .codex/skills/repo; do
    for kind in directory file symlink; do
        n=$((n + 1))
        H_F="$SCRATCH/h-foreign-$n"
        mkdir -p "$H_F/.codex/skills" "${H_F}/${rel%/*}"
        case "$kind" in
            directory) mkdir -p "$H_F/$rel/mine" ;;
            file)      printf 'mine\n' >"$H_F/$rel" ;;
            symlink)   mkdir -p "$H_F/elsewhere"; ln -s "$H_F/elsewhere" "$H_F/$rel" ;;
        esac
        BEFORE="$(fingerprint "$H_F")"
        ginstall "$H_F" -y
        label="a foreign $kind at ~/$rel"
        assert_eq "$label: the run is refused (exit 1)" "1" "$G_RC"
        assert_contains "$label: it is named" "$G_OUT" "$H_F/$rel — a $kind"
        assert_eq "$label: nothing is written" "$BEFORE" "$(fingerprint "$H_F")"
    done
done
H_F="$SCRATCH/h-foreign-two"; mkdir -p "$H_F/.claude/skills/repo/mine" "$H_F/.gemini/config/skills/repo/mine"
ginstall "$H_F" -y
assert_eq "two foreign paths stop one run" "1" "$G_RC"
assert_contains "the refusal names the first" "$G_OUT" "$H_F/.claude/skills/repo"
assert_contains "the refusal names the second" "$G_OUT" "$H_F/.gemini/config/skills/repo"
H_F="$SCRATCH/h-foreign-off"; mkdir -p "$H_F/.claude/skills/repo/mine"
ginstall "$H_F" -y --no-claude
assert_eq "a foreign path behind a surface that is switched off is not in the way" "0" "$G_RC"
assert_eq "and is left exactly as it was" "mine" "$(ls "$H_F/.claude/skills/repo")"
H_F="$SCRATCH/h-foreign-parent"; mkdir -p "$H_F/.gemini"
printf 'not a directory\n' >"$H_F/.gemini/config"
ginstall "$H_F" -y
assert_eq "an ancestor that is a file stops the run before any write" "1" "$G_RC"
assert_eq "and nothing is created beside it" "config" "$(ls -A "$H_F/.gemini")"

# ---------------------------------------------------------------------------
echo ""
echo "-- skills.json: merged, never replaced; a file it cannot merge into stops the run --"
H_M="$SCRATCH/h-manifest"; seed_home "$H_M"
SEED_MANIFEST="$(cat "$H_M/.gemini/config/skills.json")"
ginstall "$H_M" -y
assert_eq "install.sh --global over a seeded home exits 0" "0" "$G_RC"
assert_eq "the user's entries stay, in order, and the channel's is appended" \
    "{\"path\":\"~/personal-skills\"}
{\"path\":\"/opt/vendor/skills\",\"exclude\":[\"retired\"]}
{\"path\":\"$CHANNEL/codex-skills\",\"exclude\":[\"references\"]}" "$(manifest_entries "$H_M")"
assert_eq "the user's other fields stay" "mine" "$(jq -r '.comment' "$H_M/.gemini/config/skills.json")"
assert_eq "the manifest keeps its mode" "640" "$(mode_of "$H_M/.gemini/config/skills.json")"
assert_eq "the dotfile-managed skill directory is untouched" "0" \
    "$(cmp -s <(printf -- "$SKILL_FRONTMATTER\n" personal "A dotfile-managed skill") "$H_M/.gemini/config/skills/personal/SKILL.md" && echo 0 || echo 1)"
assert_eq "the user's Codex skill beside the link is untouched" "0" \
    "$(cmp -s <(printf -- "$SKILL_FRONTMATTER\n" other-skill "A user skill") "$H_M/.codex/skills/other-skill/SKILL.md" && echo 0 || echo 1)"
assert_eq "the user's ~/.claude/settings.json is untouched" "{\"model\": \"opus\"}" "$(cat "$H_M/.claude/settings.json")"
assert_eq "the receipt claims only the directories it created" ".claude/commands .claude/skills .config .config/repo-skills" \
    "$(receipt_field "$H_M" '.created_dirs[]' | tr '\n' ' ' | sed 's/ $//')"
assert_eq "the receipt records that skills.json was the user's" "false" "$(receipt_field "$H_M" '.manifest_created')"
ginstall "$H_M" -y --link=canary
assert_eq "switching channel replaces the installer's entry, never the user's" \
    "{\"path\":\"~/personal-skills\"}
{\"path\":\"/opt/vendor/skills\",\"exclude\":[\"retired\"]}
{\"path\":\"$ROOT/repo/canary/codex-skills\",\"exclude\":[\"references\"]}" "$(manifest_entries "$H_M")"

for shape in symlink two-objects entries-not-array empty not-json; do
    H_S="$SCRATCH/h-manifest-$shape"
    mkdir -p "$H_S/.gemini/config" "$H_S/target"
    case "$shape" in
        symlink)           ln -s "$H_S/target/skills.json" "$H_S/.gemini/config/skills.json" ;;
        two-objects)       printf '%s\n' '{} {}' >"$H_S/.gemini/config/skills.json" ;;
        entries-not-array) printf '%s\n' '{"entries": "nope"}' >"$H_S/.gemini/config/skills.json" ;;
        empty)             : >"$H_S/.gemini/config/skills.json" ;;
        not-json)          printf '%s\n' 'not json at all' >"$H_S/.gemini/config/skills.json" ;;
    esac
    BEFORE="$(fingerprint "$H_S")"
    ginstall "$H_S" -y
    assert_eq "a skills.json that is $shape stops the run" "1" "$G_RC"
    assert_eq "a skills.json that is $shape is left exactly as it was" "$BEFORE" "$(fingerprint "$H_S")"
    assert_contains "a skills.json that is $shape is named" "$G_OUT" "$H_S/.gemini/config/skills.json"
done
H_S="$SCRATCH/h-manifest-symlink-target"; mkdir -p "$H_S/.gemini/config" "$H_S/target"
printf '%s\n' '{"entries": []}' >"$H_S/target/skills.json"
ln -s "$H_S/target/skills.json" "$H_S/.gemini/config/skills.json"
ginstall "$H_S" -y
assert_eq "the file a symlinked skills.json points at is not written through" '{"entries": []}' "$(cat "$H_S/target/skills.json")"

H_P="$SCRATCH/h-manifest-mine"; mkdir -p "$H_P/.gemini/config"
jq -n --arg path "$CHANNEL/codex-skills" '{mine: true, entries: [{path: $path, exclude: ["references", "mine"]}]}' \
    >"$H_P/.gemini/config/skills.json"
cp "$H_P/.gemini/config/skills.json" "$SCRATCH/manifest-mine.before"
ginstall "$H_P" -y
assert_eq "an entry the user already wrote for the channel's path is kept as written" "0" "$G_RC"
assert_eq "the manifest is byte-identical after the install" "0" \
    "$(cmp -s "$SCRATCH/manifest-mine.before" "$H_P/.gemini/config/skills.json" && echo 0 || echo 1)"
assert_eq "and the receipt does not claim that entry" "false" "$(receipt_field "$H_P" 'has("manifest_entry_path")')"

# ---------------------------------------------------------------------------
echo ""
echo "-- uninstall removes what the installer wrote and leaves the home as it was seeded --"
H_R="$SCRATCH/h-restore"; seed_home "$H_R"
SEED_FINGERPRINT="$(fingerprint "$H_R")"
ginstall "$H_R" -y
guninstall "$H_R" </dev/null
assert_eq "uninstall.sh --global with stdin closed and no -y cancels (exit 0)" "0" "$G_RC"
assert_contains "and says so" "$G_OUT" "Uninstall cancelled"
assert_eq "a cancelled uninstall removes nothing" "symlink $CHANNEL/commands/repo" "$(state_of "$H_R/.claude/commands/repo")"
guninstall "$H_R" -y
assert_eq "uninstall.sh --global -y exits 0" "0" "$G_RC"
assert_eq "the home is exactly as it was seeded (files, modes, links, directories)" "$SEED_FINGERPRINT" "$(fingerprint "$H_R")"
assert_eq "skills.json is byte-identical to the seed" "$SEED_MANIFEST" "$(cat "$H_R/.gemini/config/skills.json")"
assert_eq "and keeps its mode" "640" "$(mode_of "$H_R/.gemini/config/skills.json")"
assert_contains "the uninstaller says it did not touch the link root" "$G_OUT" "Will NOT touch the link root $ROOT"
assert_eq "and the link root is indeed intact" "$VER" "$(cat "$CHANNEL/VERSION")"
guninstall "$H_R" -y
assert_eq "a second uninstall.sh --global finds nothing and exits 0" "0" "$G_RC"
assert_contains "and says so" "$G_OUT" "No global Repo Skills install found"
assert_eq "without changing anything" "$SEED_FINGERPRINT" "$(fingerprint "$H_R")"

H_R="$SCRATCH/h-restore-created"; mkdir -p "$H_R"
ginstall "$H_R" -y
guninstall "$H_R" -y
assert_eq "a home that was empty before the install is empty after the uninstall" "" "$(ls -A "$H_R")"

H_R="$SCRATCH/h-restore-receipt-gone"; mkdir -p "$H_R"
ginstall "$H_R" -y
rm "$H_R/.config/repo-skills/global-install.json"
guninstall "$H_R" -y
assert_eq "links are still removed when the receipt is gone" "absent" "$(state_of "$H_R/.claude/commands/repo")"
assert_eq "the skills.json entry the missing receipt cannot vouch for is left" "1" \
    "$(manifest_entries "$H_R" | grep -c 'codex-skills')"
assert_contains "and is named as left in place" "$G_OUT" "not recorded as added by install.sh --global"
assert_eq "and no receipt is written back" "absent" "$(state_of "$H_R/$RECEIPT_REL")"

# The same home with something else where the receipt was (repo#1712): it
# vouches for nothing, and it is not the installer's to remove either.
for shape in personal-json symlink directory; do
    H_R="$SCRATCH/h-restore-receipt-$shape"; mkdir -p "$H_R"
    ginstall "$H_R" -y
    rm "$H_R/$RECEIPT_REL"
    seed_receipt "$H_R" "$shape"
    BEFORE="$(fingerprint "$H_R")"
    label="a receipt replaced by $shape"
    assert_eq "$label: the install left three links of the installer's shape" "3" \
        "$(grep -cF " SYMLINK $CHANNEL/" <<<"$BEFORE")"
    guninstall "$H_R" -y
    assert_eq "$label: uninstall.sh --global -y exits 0" "0" "$G_RC"
    assert_contains "$label: the uninstall warns, naming it" "$G_OUT" "Ignoring $H_R/$RECEIPT_REL"
    assert_contains "$label: it is listed as left in place" "$G_OUT" \
        "  $H_R/$RECEIPT_REL (not a regular file holding one Repo Skills global receipt)"
    assert_not_contains "$label: it is not listed for removal as the receipt" "$G_OUT" "(the ownership receipt)"
    assert_not_contains "$label: and is not reported as removed" "$G_OUT" "Removed $H_R/$RECEIPT_REL"
    assert_eq "$label: the links are removed and nothing else in the home changes" \
        "$(grep -vF " SYMLINK $CHANNEL/" <<<"$BEFORE")" "$(fingerprint "$H_R")"
    assert_eq "$label: the skills.json entry it cannot vouch for is left" "1" \
        "$(manifest_entries "$H_R" | grep -c 'codex-skills')"
    assert_contains "$label: and that entry is named as left in place" "$G_OUT" "not recorded as added by install.sh --global"
done

H_R="$SCRATCH/h-restore-foreign"; mkdir -p "$H_R"
ginstall "$H_R" -y
rm "$H_R/.claude/skills/repo" "$H_R/.claude/commands/repo"
mkdir -p "$H_R/.claude/skills/repo/mine"
ln -s "$H_R/elsewhere-missing" "$H_R/.claude/commands/repo"
guninstall "$H_R" -y
assert_eq "uninstall.sh --global -y over a home with foreign content exits 0" "0" "$G_RC"
assert_eq "a directory the user put where a link was is left" "mine" "$(ls "$H_R/.claude/skills/repo")"
assert_eq "a symlink the user pointed elsewhere is left" "symlink $H_R/elsewhere-missing" "$(state_of "$H_R/.claude/commands/repo")"
assert_contains "the directory is named as left in place" "$G_OUT" "Will NOT remove"
assert_contains "the directory's path is listed under it" "$G_OUT" "
  $H_R/.claude/skills/repo"
assert_contains "the symlink's path is listed under it" "$G_OUT" "
  $H_R/.claude/commands/repo"
assert_eq "the installer's own link beside them is still removed" "absent" "$(state_of "$H_R/.gemini/config/skills/repo")"

# ---------------------------------------------------------------------------
echo ""
echo "-- the receipt path: what is not a Repo Skills receipt is never replaced or removed --"
# The receipt is the one file --global replaces whole and uninstall removes
# outright. Whatever else sits at its path is the user's (repo#1712): the
# install and its dry run name it and stop before any write, and the uninstall
# leaves it where it is.
for shape in $RECEIPT_SHAPES; do
    H_X="$SCRATCH/h-receipt-$shape"; mkdir -p "$H_X"
    seed_receipt "$H_X" "$shape"
    BEFORE="$(fingerprint "$H_X")"
    label="a receipt path holding $shape"
    for flag in --dry-run -y; do
        ginstall "$H_X" "$flag"
        assert_eq "$label: install.sh --global $flag is refused (exit 1)" "1" "$G_RC"
        assert_contains "$label: install.sh --global $flag names it" "$G_OUT" \
            "$H_X/$RECEIPT_REL is not a regular file holding one Repo Skills global receipt"
        assert_eq "$label: install.sh --global $flag writes nothing" "$BEFORE" "$(fingerprint "$H_X")"
    done
    guninstall "$H_X" -y
    assert_eq "$label: uninstall.sh --global -y exits 0" "0" "$G_RC"
    assert_contains "$label: the uninstall warns, naming it" "$G_OUT" "Ignoring $H_X/$RECEIPT_REL"
    assert_contains "$label: the uninstall finds no install to remove" "$G_OUT" "No global Repo Skills install found"
    assert_eq "$label: the uninstall removes nothing" "$BEFORE" "$(fingerprint "$H_X")"
done

echo ""
echo "-- the receipt path: a change while the prompt is up stops the run before any write --"
# The plan is listed against the receipt the run read. The hook below puts a
# personal file at the receipt path once the prompt is up and copies the home
# as it then is, so "nothing was written" is checked against that copy.
# shellcheck disable=SC2016 # $1 is the hook's own argument, expanded when it runs.
PERSONAL_AT_PROMPT='mkdir -p "$1/.config/repo-skills" && rm -f "$1/.config/repo-skills/global-install.json" \
    && printf "%s\n" "{\"owner\":\"personal\"}" >"$1/.config/repo-skills/global-install.json" && cp -Rp "$1" "$1.at-prompt"'
CHANGED="was created, changed or removed after this run read it"
H_T="$SCRATCH/h-prompt-control"; mkdir -p "$H_T"
at_prompt "$H_T" true "$INSTALL_SH" --root "$ROOT"
assert_eq "install.sh --global answered at the prompt exits 0 when nothing changed" "0" "$G_RC"
assert_contains "and the prompt was put" "$G_OUT" "Proceed? [Y/n]"
assert_eq "and the links went in" "symlink $CHANNEL/commands/repo" "$(state_of "$H_T/.claude/commands/repo")"
assert_eq "and the receipt was written" "global" "$(receipt_field "$H_T" '.mode')"

H_T="$SCRATCH/h-prompt-first"; mkdir -p "$H_T"
at_prompt "$H_T" "$PERSONAL_AT_PROMPT" "$INSTALL_SH" --root "$ROOT"
assert_eq "a file put at the receipt path during a first install's prompt stops the run (exit 1)" "1" "$G_RC"
assert_contains "the plan had been listed and the prompt put" "$G_OUT" "Proceed? [Y/n]"
assert_contains "the refusal names the receipt path and says nothing was written" "$G_OUT" \
    "$H_T/$RECEIPT_REL $CHANGED; nothing was written"
assert_eq "and the home is as it was at the prompt: the file, and no link" "$(fingerprint "$H_T.at-prompt")" "$(fingerprint "$H_T")"
assert_eq "the file is the user's, byte for byte" '{"owner":"personal"}' "$(cat "$H_T/$RECEIPT_REL")"

H_T="$SCRATCH/h-prompt-switch"; mkdir -p "$H_T"
ginstall "$H_T" -y
at_prompt "$H_T" "$PERSONAL_AT_PROMPT" "$INSTALL_SH" --root "$ROOT" --link=canary
assert_eq "a receipt replaced during a channel switch's prompt stops the run (exit 1)" "1" "$G_RC"
assert_contains "the switch had been listed and the prompt put" "$G_OUT" "now points at $CHANNEL/commands/repo"
assert_contains "the refusal names the receipt path and says nothing was written" "$G_OUT" \
    "$H_T/$RECEIPT_REL $CHANGED; nothing was written"
assert_eq "and the home is as it was at the prompt" "$(fingerprint "$H_T.at-prompt")" "$(fingerprint "$H_T")"
assert_eq "the links still point at the channel they were on" "symlink $CHANNEL/commands/repo" "$(state_of "$H_T/.claude/commands/repo")"
assert_eq "and skills.json still registers that channel" "{\"path\":\"$CHANNEL/codex-skills\",\"exclude\":[\"references\"]}" \
    "$(manifest_entries "$H_T")"

H_T="$SCRATCH/h-prompt-uninstall"; mkdir -p "$H_T"
ginstall "$H_T" -y
at_prompt "$H_T" "$PERSONAL_AT_PROMPT" "$UNINSTALL_SH"
assert_eq "a receipt replaced during the uninstall's prompt stops the run (exit 1)" "1" "$G_RC"
assert_contains "the receipt had been listed for removal" "$G_OUT" "$H_T/$RECEIPT_REL (the ownership receipt)"
assert_contains "the refusal names the receipt path and says nothing was removed" "$G_OUT" \
    "$H_T/$RECEIPT_REL $CHANGED; nothing was removed"
assert_eq "and the home is as it was at the prompt: links, entry and file" "$(fingerprint "$H_T.at-prompt")" "$(fingerprint "$H_T")"
assert_eq "the links are still there" "symlink $CHANNEL/commands/repo" "$(state_of "$H_T/.claude/commands/repo")"

echo ""
echo "-- the receipt path: a change after the first link action stops the run --"
# Intercept the status line in the real -y run. Doing the edit synchronously
# after printing it keeps even a fast uninstall from outrunning the test.
AFTER_LINK="$SCRATCH/after-link.sh"
cat >"$AFTER_LINK" <<'SH'
echo() {
    builtin echo "$@"
    [[ "$*" == *"$LINK_ACTION $HOME/.claude/commands/repo"* ]] || return 0
    unset -f echo
    local receipt="$HOME/.config/repo-skills/global-install.json"
    if [[ -z "$REPLACEMENT" ]]; then
        rm "$receipt"
    else
        mkdir -p "${receipt%/*}"
        printf '%s\n' "$REPLACEMENT" >"$receipt.new"
        mv "$receipt.new" "$receipt"
    fi
}
SH
check_receipt_change() {  # <first link action> <new contents, empty for deletion> [install flags]
    local action="$1" replacement="$2" home label runner=ginstall
    shift 2
    home="$(mktemp -d "$SCRATCH/h-apply-XXXXXX")" || exit 1
    label="$action with receipt changed to ${replacement:-absent}"
    if [[ "$action" != Linked ]]; then
        ginstall "$home" -y
        assert_eq "$label: setup succeeds" "0" "$G_RC"
    fi
    if [[ "$action" == Removed ]]; then runner=guninstall; fi
    BASH_ENV="$AFTER_LINK" LINK_ACTION="$action" REPLACEMENT="$replacement" "$runner" "$home" -y "$@"
    assert_contains "$label: the first link action ran" "$G_OUT" "$action $home/.claude/commands/repo"
    assert_eq "$label: the command fails" "1" "$G_RC"
    assert_contains "$label: the error names the receipt and warns of partial changes" "$G_OUT" \
        "$home/$RECEIPT_REL $CHANGED; links or skills.json may already have changed"
    if [[ -z "$replacement" ]]; then
        assert_eq "$label: the receipt stays absent" "absent" "$(state_of "$home/$RECEIPT_REL")"
        assert_not_contains "$label: no false report of an unchanged receipt" "$G_OUT" "$home/$RECEIPT_REL unchanged"
    elif cmp -s "$home/$RECEIPT_REL" <(printf '%s\n' "$replacement"); then
        ok "$label: the replacement survives byte for byte"
    else
        no "$label: the replacement survives byte for byte" "$G_OUT"
    fi
    assert_eq "$label: no staged receipt remains" "" "$(find "$home" -name '.global-install.json.*')"
}
check_receipt_change Linked '{"owner":"personal"}'
check_receipt_change Relinked '{"owner":"personal"}' --link=canary
check_receipt_change Unchanged ""
check_receipt_change Removed '{"owner":"personal"}'
# Even another valid receipt is not the one that authorized this plan.
check_receipt_change Removed '{"mode":"global","channel":"other"}'

# ---------------------------------------------------------------------------
echo ""
echo "-- refusals: flag combinations that would silently do something else --"
H_X="$SCRATCH/h-refuse"; mkdir -p "$H_X"
refuse() {  # <label> [install.sh args...] — must exit 1 and write nothing under $H_X or $WORKSPACE
    local label="$1"; shift
    local before work_before
    before="$(fingerprint "$H_X")"
    work_before="$(fingerprint "$WORKSPACE")"
    ginstall "$H_X" "$@"
    assert_eq "$label: refused (exit 1)" "1" "$G_RC"
    if [[ "$before" == "$(fingerprint "$H_X")" && "$work_before" == "$(fingerprint "$WORKSPACE")" \
          && -z "$(git -C "$WORKSPACE" status --porcelain)" ]]; then
        ok "$label: nothing written anywhere"
    else
        no "$label: nothing written anywhere"
    fi
}
refuse "--global with a consumer argument" -y "$WORKSPACE"
refuse "--global --dev" -y --dev
refuse "--global --skills=help" -y --skills=help
refuse "--global --host" -y --host
refuse "--global --no-guard" -y --no-guard
refuse "--global --guard-engine=rust" -y --guard-engine=rust
refuse "--global --shell-wrapper" -y --shell-wrapper
ginstall "$H_X" -y --dev
assert_contains "the --dev refusal says a source clone has no codex-skills tree to link" "$G_OUT" "codex-skills"
# The two surface switches belong to --global alone; elsewhere they would be ignored.
G_OUT="$(HOME="$H_X" bash "$INSTALL_SH" --no-claude --dry-run "$WORKSPACE" 2>&1 </dev/null)"
assert_eq "--no-claude without --global is refused" "1" "$?"
assert_contains "and says it is a --global option" "$G_OUT" "--no-claude is a --global option"
G_OUT="$(HOME="$H_X" bash "$INSTALL_SH" --codex --dry-run "$WORKSPACE" 2>&1 </dev/null)"
assert_eq "--codex without --global is refused" "1" "$?"
guninstall "$H_X" -y "$WORKSPACE"
assert_eq "uninstall.sh --global with a target is refused" "1" "$G_RC"
assert_contains "and points at the per-repository uninstall" "$G_OUT" "To uninstall one repository, run: uninstall.sh '$WORKSPACE'"

# ---------------------------------------------------------------------------
echo ""
echo "-- it runs from anywhere, and writes nothing into a repository --"
PLAIN="$SCRATCH/not-a-repo"; mkdir -p "$PLAIN"
H_P="$SCRATCH/h-plain"; mkdir -p "$H_P"
G_OUT="$(cd "$PLAIN" && HOME="$H_P" bash "$INSTALL_SH" --global --root "$ROOT" -y 2>&1 </dev/null)"
assert_eq "install.sh --global from a directory that is no repository exits 0" "0" "$?"
assert_not_contains "and does not ask whether to install into it" "$G_OUT" "not a git repository"
assert_eq "the directory it ran from is still empty" "" "$(ls -A "$PLAIN")"
assert_eq "the repository beside it is still clean" "" "$(git -C "$WORKSPACE" status --porcelain)"
assert_eq "the repository beside it is still byte-identical" "$WORK_BEFORE" "$(fingerprint "$WORKSPACE")"

# ---------------------------------------------------------------------------
echo ""
echo "-- the docs say what an operator must know --"
SECTION="$(awk '/^### Global install/{f=1} f && /^## /{exit} f' "$README")"
if [[ -n "$SECTION" ]]; then ok "README has a Global install section"; else no "README has a Global install section"; fi
FLAT="$(tr '\n' ' ' <<<"$SECTION" | tr -s ' ')"
assert_contains "README states the Claude Code precedence (user-level skill over project skill)" "$FLAT" \
    "A user-level skill overrides a project skill of the same name"
assert_contains "README says the global Claude link shadows a repo-pinned or --dev install" "$FLAT" "shadows a repository's own"
assert_contains "README names --no-claude as the switch where the repository must win" "$FLAT" "--no-claude"
assert_contains "README states the repo-relative path limitation" "$FLAT" ".claude/skills/repo/scripts"
assert_not_contains "README never says the global install yields to a repository's install" "$FLAT" "yielding to"
assert_contains "README marks the Antigravity precedence as unverified" "$FLAT" "has not been verified"
assert_contains "README says the install wires no hooks" "$FLAT" "No hooks are wired"
assert_contains "README names uninstall.sh --global" "$FLAT" "uninstall.sh --global"
# Every command that cites a payload path relative to the repository fails that
# step in an unconfigured workspace. The list is re-derived here from the
# command files, so a new command cannot ship with the README silently missing it.
DERIVED="$(grep -lE '\.claude/skills/repo/(scripts|references)|\.agents/skills/repo/references' \
    "$REPO_ROOT"/commands/repo/*.md | while IFS= read -r f; do basename "$f" .md; done \
    | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//')"
LISTED="$(grep -oE 'Affected commands:[^.]*' <<<"$FLAT" | grep -oE '/repo:[a-z-]+' | sed 's|^/repo:||' \
    | LC_ALL=C sort -u | tr '\n' ' ' | sed 's/ $//')"
if [[ -n "$DERIVED" ]]; then ok "commands that cite a repo-relative payload path were found ($DERIVED)"
else no "commands that cite a repo-relative payload path were found"; fi
assert_eq "README lists exactly the commands whose repo-relative paths do not resolve in an unconfigured workspace" \
    "$DERIVED" "$LISTED"
GS="$(awk '/^### User-level install/{f=1} f' "$CONTRACT")"
if [[ -n "$GS" ]]; then ok "INSTALLER-CONTRACT.md has a section for install.sh --global"; else no "INSTALLER-CONTRACT.md has a section for install.sh --global"; fi
GFLAT="$(tr '\n' ' ' <<<"$GS" | tr -s ' ')"
NEVER_IMPLIED='`-y` alone never implies it'
assert_contains "it says -y alone never implies a global install" "$GFLAT" "$NEVER_IMPLIED"
assert_contains "it says a global install wires no hook" "$GFLAT" "wires no hook"
assert_contains "it states the Claude Code precedence for --global" "$GFLAT" "A user-level skill overrides a project skill"
assert_contains "and names the ownership receipt" "$GFLAT" ".config/repo-skills/global-install.json"
assert_contains "hooks/repo/tests/run.sh registers this suite" "$(cat "$RUN_SH")" 'add_suite "test-global-install.sh"'

# ---------------------------------------------------------------------------
echo ""
echo "========================================="
echo "  Total:  $TOTAL"
printf "  ${GREEN}Passed${NC}: %s\n" "$PASS"
printf "  ${RED}Failed${NC}: %s\n" "$FAIL"
printf "  ${YELLOW}Skipped${NC}: %s\n" "$SKIP"
echo "========================================="

if [[ $FAIL -gt 0 ]]; then
    printf "\n${RED}TESTS FAILED${NC}\n"
    exit 1
fi
printf "\n${GREEN}ALL TESTS PASSED${NC}\n"
exit 0
