#!/usr/bin/env bash
# Linked install mode — INSTALLER-CONTRACT.md L1-L8 (repo#880).
#
# Usage: ./commands/repo/tests/test-linked-install.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# WHY THIS FILE EXISTS: the contract's "Linked installs" section specifies a
# second install mode (`install.sh --host` installs a release once per machine
# under a link root; `install.sh --link` points a consumer at it through three
# committed directory symlinks). Repo Skills is the reference implementation, so
# this suite does for the linked conformance table exactly what
# test-installer-contract.sh does for the C column: it RE-DERIVES every `repo`
# cell from the working tree on every run — scratch link roots, scratch
# consumers, the behaviour behind each requirement — and asserts it matches the
# cell the document prints. Regressing a requirement, or editing the table to
# claim a ✅ this repo has not earned, turns `pnpm test` red.
#
# A cell is derived "yes" only when EVERY assertion in its section passed, so a
# single failing check flips the cross-check at the end rather than being
# outvoted by the passing ones.
#
# Structured like the sibling suites: pure bash (3.2-compatible — CI runs this
# under macOS's stock bash and BSD userland), no framework, PASS/FAIL/TOTAL
# counters and a summary block. `pnpm test` delegates to this file via
# hooks/repo/tests/run.sh.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"
UNINSTALL_SH="$REPO_ROOT/uninstall.sh"
GUARD="$REPO_ROOT/hooks/repo/guard-destructive.sh"
HANDOFF="$REPO_ROOT/hooks/repo/session-start-handoff.sh"
RESYNC="$REPO_ROOT/scripts/repo/resync-installed.sh"
CONTRACT="$REPO_ROOT/INSTALLER-CONTRACT.md"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains)
# plus the PASS/FAIL/SKIP/TOTAL counters and color vars are shared across the
# repo test suites — see lib/assert.sh (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"
# Fixture hermeticity (repo#518): a Loom-dispatched session overrides
# core.hooksPath through GIT_CONFIG_* env pairs, which fixture repos inherit
# unless the override is scrubbed — see lib/git-fixture.sh.
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

for f in "$INSTALL_SH" "$UNINSTALL_SH" "$GUARD" "$HANDOFF" "$RESYNC" "$CONTRACT"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: $f not found" >&2
        exit 1
    fi
done
if ! command -v jq >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
    echo "FATAL: jq and python3 are required to run these tests" >&2
    exit 1
fi

SCRATCH="$(alloc_scratch)" || exit 1
trap 'find "$SCRATCH" -type d ! -perm -0200 -exec chmod u+w {} +; rm -rf "$SCRATCH"' EXIT
# Use the same group-writable umask for every install of the shared fixture.
umask 0002
FAKE_HOME="$SCRATCH/home"
mkdir -p "$FAKE_HOME"
VER="$(tr -d '[:space:]' <"$REPO_ROOT/VERSION")"

# The dispatched session may carry LOOM_ROLE (the handoff hook stands down for
# role sessions), LOOM_FORCE_SCOPE and LOOM_GUARD_DECISION_LOG (see
# lib/git-fixture.sh and builder.md "Your Environment Is Not a Clean Shell");
# none belongs in a hook under test here, so strip them per call.
HOOK_ENV=(env -u LOOM_ROLE -u LOOM_FORCE_SCOPE -u LOOM_GUARD_DECISION_LOG)

# ---------------------------------------------------------------------------
# Fixtures and runners
# ---------------------------------------------------------------------------
new_target() {  # <dir> — an empty git repo to link into
    mkdir -p "$1"
    git_fixture_init "$1"
    git -C "$1" config user.email "test@example.invalid"
    git -C "$1" config user.name "Linked Install Test"
}

new_root() { mkdir -p "$1"; }   # <dir> — an empty, writable link root

new_source_copy() {  # <dir> <version> — this repo's installer payload at another VERSION
    local dir="$1" ver="$2"
    mkdir -p "$dir"
    cp "$INSTALL_SH" "$UNINSTALL_SH" "$dir/"
    cp -R "$REPO_ROOT/lib" "$REPO_ROOT/commands" "$REPO_ROOT/skills" "$REPO_ROOT/hooks" "$REPO_ROOT/scripts" "$dir/"
    printf '%s\n' "$ver" >"$dir/VERSION"
}

HOST_OUT=""; HOST_RC=0
host_install() {  # <root> [install.sh args...] — output in HOST_OUT, status in HOST_RC
    local root="$1"; shift
    HOST_OUT="$(HOME="$FAKE_HOME" bash "$INSTALL_SH" --host --root "$root" "$@" 2>&1 </dev/null)"
    HOST_RC=$?
}

LINK_OUT=""; LINK_RC=0
link_install() {  # <target> [install.sh args...] — output in LINK_OUT, status in LINK_RC
    local tgt="$1"; shift
    LINK_OUT="$(cd "$tgt" && HOME="$FAKE_HOME" bash "$INSTALL_SH" "$@" "$tgt" 2>&1 </dev/null)"
    LINK_RC=$?
}

# Keep a terminal open on stdin without answering any prompts. Bound the
# whole process group so a waiting mv cannot hang the suite.
tty_link_install() {
    local tgt="$1"; shift
    LINK_OUT="$(cd "$tgt" && HOME="$FAKE_HOME" TMPDIR="$SCRATCH" python3 - bash "$INSTALL_SH" "$@" "$tgt" 2>&1 <<'PY'
import os, signal, subprocess, sys
master, slave = os.openpty()
proc = subprocess.Popen(sys.argv[1:], stdin=slave, start_new_session=True)
try:
    sys.exit(proc.wait(timeout=15))
except subprocess.TimeoutExpired:
    os.killpg(proc.pid, signal.SIGKILL)
    proc.wait()
    sys.exit(124)
PY
)"
    LINK_RC=$?
}

copy_install() {  # <target> [install.sh args...] — the default, copy mode
    local tgt="$1"; shift
    (cd "$tgt" && HOME="$FAKE_HOME" bash "$INSTALL_SH" -y "$@" "$tgt" >/dev/null 2>&1 </dev/null)
}

# run_bounded <seconds> <command...> — its status, or 124 once the limit passes.
# macOS ships no timeout(1). The whole process group goes, so that a child left
# blocked on a read cannot hold the caller's pipe open.
run_bounded() {
    python3 -c '
import os, signal, subprocess, sys
p = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    sys.exit(p.wait(timeout=float(sys.argv[1])))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    sys.exit(124)
' "$@"
}

# uninstall_during_prompt <target> <function> — uninstall without -y, and run
# <function> <target> after the preview but before the confirmation is answered.
# Output in UN_OUT, status in UN_RC. The prompt is read from a pipe, which this
# side writes only once the preview is complete: its last line is the link root.
uninstall_during_prompt() {
    local tgt="$1" change="$2" tick out="$SCRATCH/prompt.out" answer="$SCRATCH/prompt.in"
    rm -f "$out" "$answer"; mkfifo "$answer"
    HOME="$FAKE_HOME" bash "$UNINSTALL_SH" "$tgt" >"$out" 2>&1 <"$answer" &
    local pid=$!
    exec 7>"$answer"
    for ((tick=0; tick<600; tick++)); do
        grep -q "Will NOT touch the link root" "$out" && break
        sleep 0.05
    done
    "$change" "$tgt"
    echo y >&7; exec 7>&-
    wait "$pid"; UN_RC=$?
    UN_OUT="$(cat "$out")"
}

# swap_after <tool> <suffix> <path> <replacement> <command...> — run <command>,
# and move <replacement> to <path> as soon as <tool> has handled an argument list
# ending in <suffix>. What was at <path>, if anything, goes to <path>.aside. A shim
# on PATH does it, so the change lands at an exact step rather than after a delay.
swap_after() {
    local bin="$SCRATCH/swap-bin" tool="$1"
    rm -rf "$bin"; mkdir "$bin"
    cat >"$bin/$tool" <<'SHIM'
#!/usr/bin/env bash
"$SWAP_REAL" "$@"; rc=$?
if [[ "${!#}" == *"$SWAP_SUFFIX" && -e "$SWAP_IN" ]]; then
    if [[ -e "$SWAP_PATH" || -L "$SWAP_PATH" ]]; then mv "$SWAP_PATH" "$SWAP_PATH.aside"; fi && mv "$SWAP_IN" "$SWAP_PATH"
fi
exit "$rc"
SHIM
    chmod +x "$bin/$tool"
    SWAP_REAL="$(command -v "$tool")" SWAP_SUFFIX="$2" SWAP_PATH="$3" SWAP_IN="$4" HOME="$FAKE_HOME" PATH="$bin:$PATH" "${@:5}"
}
assert_swapped() {  # <path> — the change above did happen, so the case is not vacuous
    if [[ -e "$1.aside" || -L "$1.aside" ]]; then ok "fixture: ${1##*/} was replaced during the run"; else no "fixture: ${1##*/} was replaced during the run"; fi
}

guard_decision() {  # <cwd> <command> [hook] -> deny|ask|allow, as the harness would see it
    local cwd="$1" cmd="$2" hook="${3:-$GUARD}" out
    out="$(jq -nc --arg c "$cmd" --arg w "$cwd" '{tool_input:{command:$c}, cwd:$w}' \
        | "${HOOK_ENV[@]}" CLAUDE_PROJECT_DIR="$cwd" bash "$hook" 2>/dev/null)"
    if [[ -z "$out" ]]; then echo "allow"; return; fi
    jq -r '.hookSpecificOutput.permissionDecision // "allow"' <<<"$out" 2>/dev/null || echo "allow"
}

tree_fingerprint() {  # <dir> — path, checksum and link target of everything below
    [[ -d "$1" ]] || { echo "ABSENT"; return; }
    ( cd "$1" && find . \( -type f -o -type l \) -print0 | while IFS= read -r -d '' f; do
        if [[ -L "$f" ]]; then printf '%q SYMLINK %q\n' "$f" "$(readlink "$f")"
        else printf '%q %s\n' "$f" "$(cksum <"$f")"; fi
      done | LC_ALL=C sort )
}

committed_payload_modes() { (cd "$1" && git add -A >/dev/null 2>&1 && git ls-files -s); }

first_writable_entry() {
    find "$1" \( -perm -0200 -o -perm -0020 -o -perm -0002 \) -print | sed -n '1p'
}

# wired_cmd <consumer> <hook-key> <matcher> — the dispatcher command --link wired
wired_cmd() {
    jq -r --arg k "$2" --arg m "$3" \
        '.hooks[$k][]? | select(.matcher == $m) | .hooks[]?.command | select(contains("dispatch.sh"))' \
        "$1/.claude/settings.json" 2>/dev/null
}
# wired_count <consumer> <needle> — how many wired hook commands mention <needle>
wired_count() {
    jq -r --arg n "$2" '[.hooks.PreToolUse[]?, .hooks.SessionStart[]?] | .[] | (.hooks // [])[] | .command // ""
        | select(contains($n))' "$1/.claude/settings.json" 2>/dev/null | grep -c .
}

# previewed_dispatchers <--link --dry-run output> — the matchers the preview says
# the run will wire a dispatcher under: PreToolUse first, then SessionStart.
previewed_dispatchers() {
    local line out=""
    while IFS= read -r line; do
        case "$line" in
            *"(merge PreToolUse→"*" fail-closed dispatcher;"*|*"(merge SessionStart→"*" fail-closed dispatcher;"*)
                line="${line#*→}"; out+="${out:+ }${line%% fail-closed dispatcher;*}" ;;
        esac
    done <<<"$1"
    printf '%s\n' "$out"
}
# installed_dispatchers <consumer> <dispatch-path> — the matchers that carry
# that channel's dispatcher once the run is done, in the same order.
installed_dispatchers() {
    jq -r --arg d "$2" '[ ("PreToolUse", "SessionStart") as $k | (.hooks[$k] // [])[]
        | select(any(.hooks[]?; (.command? // "") | startswith("d=" + ($d | @sh) + ";"))) | .matcher ]
        | join(" ")' "$1/.claude/settings.json" 2>/dev/null
}
# preview_link <consumer> [install.sh args...] — `--link --dry-run` with those
# arguments. PREVIEWED holds the dispatchers it names; PREVIEW_WROTE is "no"
# when it exits 0 and leaves the consumer byte-identical (C4).
PREVIEWED=""; PREVIEW_WROTE=""
preview_link() {
    local tgt="$1" before; shift
    before="$(tree_fingerprint "$tgt")"
    link_install "$tgt" --link --root "$ROOT" --dry-run "$@"
    PREVIEWED="$(previewed_dispatchers "$LINK_OUT")"
    if [[ "$LINK_RC" == 0 && "$before" == "$(tree_fingerprint "$tgt")" ]]; then
        PREVIEW_WROTE=no
    else
        PREVIEW_WROTE="yes (exit $LINK_RC)"
    fi
}

# hook_commands <consumer> — every command wired under the two events a link
# manages, one per line in file order. Counting dispatchers alone would miss a
# copied hook left beside one.
hook_commands() {
    jq -r '(.hooks.PreToolUse, .hooks.SessionStart) | .[]? | .hooks? | .[]? | objects | .command // empty' \
        "$1/.claude/settings.json" 2>/dev/null
}
# bounded_link <fifo> <target> [install.sh args...] — link_install for a run that
# could block on <fifo>: one still alive after a minute is released by opening
# the FIFO, and reported as status 124. (macOS has no timeout(1).)
bounded_link() {
    local fifo="$1" tgt="$2" out="$SCRATCH/bounded.out" pid tick=0 late=false; shift 2
    (cd "$tgt" && HOME="$FAKE_HOME" exec bash "$INSTALL_SH" "$@" "$tgt" >"$out" 2>&1 </dev/null) &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if (( tick >= 300 )); then late=true; exec 9<>"$fifo"; exec 9>&-; fi
        sleep 0.2; tick=$((tick + 1))
    done
    wait "$pid"; LINK_RC=$?
    if [[ "$late" == true ]]; then LINK_RC=124; fi
    LINK_OUT="$(cat "$out")"
}

# The deny probe for the guard: assembled at runtime so this file's own text
# never has to carry a bare catastrophic command outside a quoted JSON string.
DENY_CMD='rm -rf /'

echo "linked install mode suite (INSTALLER-CONTRACT.md L1-L8)"
echo "====================================================="

# Derived results, filled in below and cross-checked against the document last
# (read there through ${!id}).
L1=no; L2=no; L3=no; L4=no; L5=no; L6=no; L7=no; L8=no

ROOT="$SCRATCH/linkroot"
new_root "$ROOT"

# ---------------------------------------------------------------------------
echo ""
echo "-- L1: host install — immutable, consumer-independent version tree --"
L1_FAIL="$FAIL"

host_install "$ROOT"
assert_eq "install.sh --host --root <tmp> exits 0" "0" "$HOST_RC"
TREE="$ROOT/repo/versions/$VER"
assert_eq "the version tree lands at <root>/repo/versions/<VERSION>" "$VER" "$(cat "$TREE/VERSION" 2>/dev/null)"
assert_eq "the tree carries layout_version at its top" "1" "$(tr -d '[:space:]' <"$TREE/layout_version" 2>/dev/null)"
assert_eq "no entry in the new version tree has a write bit under umask 0002" "" \
    "$(first_writable_entry "$TREE")"
assert_eq "directories retain all traversal bits under umask 0002" "" "$(find "$TREE" -type d ! -perm -0111)"
if [[ "$(id -u)" -eq 0 ]]; then
    skip "opening a hosted file for writing and creating a new file are refused" "running as root"
else
    if (: >>"$TREE/hooks/dispatch.sh") 2>/dev/null; then no "opening the dispatcher for writing is refused"
    else ok "opening the dispatcher for writing is refused"; fi
    if touch "$TREE/extra" 2>/dev/null; then
        no "creating a file in the version tree is refused"
        rm "$TREE/extra"
    else ok "creating a file in the version tree is refused"; fi
fi
assert_contains "install.sh --host enumerates no consumer (no 'Would write' per-file listing)" "$HOST_OUT" "Wrote version tree"
for f in commands/repo/help.md skills/repo/SKILL.md skills/repo/hooks/guard-destructive.sh \
         skills/repo/hooks/session-start-handoff.sh skills/repo/scripts/resync-installed.sh \
         skills/repo/scripts/repo-scrub-forks.sh skills/repo/scripts/repo-org-policy.py \
         skills/repo/scripts/repo-optimize-ci.py hooks/dispatch.sh codex-skills/repo/SKILL.md \
         codex-skills/repo-help/SKILL.md; do
    if [[ -f "$TREE/$f" ]]; then ok "version tree ships $f"; else no "version tree ships $f" "missing"; fi
done
for f in commands/repo/tests skills/repo/hooks/dispatch.sh install-metadata.json .install-local.json lib; do
    if [[ ! -e "$TREE/$f" && ! -L "$TREE/$f" ]]; then ok "version tree does not ship $f"; else no "version tree does not ship $f" "present"; fi
done
if grep -qF '<!-- repo-skills:codex-managed -->' "$TREE/codex-skills/repo/SKILL.md" 2>/dev/null; then
    ok "the pre-rendered Codex umbrella carries the ownership marker"
else
    no "the pre-rendered Codex umbrella carries the ownership marker"
fi
if grep -qF '../repo/SKILL.md' "$TREE/codex-skills/repo-help/SKILL.md" 2>/dev/null; then
    ok "per-verb Codex skills keep the sibling ../repo/SKILL.md reference (it resolves under one linked parent)"
else
    no "per-verb Codex skills keep the sibling ../repo/SKILL.md reference (it resolves under one linked parent)"
fi
for f in skills/repo/hooks/guard-destructive.sh skills/repo/hooks/session-start-handoff.sh \
         skills/repo/scripts/resync-installed.sh hooks/dispatch.sh; do
    if [[ -x "$TREE/$f" ]]; then ok "$f is executable in the tree"; else no "$f is executable in the tree"; fi
done
leaks=$(find "$TREE" -name '{{*')
if [[ -n "$leaks" ]]; then
    no "no template placeholder leaks into a version tree"
else
    ok "no template placeholder leaks into a version tree"
fi
# The tree's files are byte-identical to what copy mode ships from the same source.
if cmp -s "$TREE/skills/repo/hooks/guard-destructive.sh" "$GUARD" \
   && cmp -s "$TREE/commands/repo/help.md" "$REPO_ROOT/commands/repo/help.md"; then
    ok "the tree's payload is the same bytes copy mode installs (same render)"
else
    no "the tree's payload is the same bytes copy mode installs (same render)"
fi

# Second run: byte-identical, reported unchanged, nothing under the root touched.
MARKER="$SCRATCH/marker-l1"
touch "$MARKER"; sleep 1
host_install "$ROOT"
assert_eq "the second --host run exits 0" "0" "$HOST_RC"
assert_contains "the second run reports the tree unchanged" "$HOST_OUT" "unchanged"
assert_eq "nothing under the link root is newer than the marker after a no-op --host" "" \
    "$(find "$ROOT" -newer "$MARKER" 2>/dev/null)"
assert_eq "exactly one version tree exists after two runs" "1" "$(ls "$ROOT/repo/versions" | wc -l | tr -d ' ')"

# A dangling entry and a change to only one stored execute bit are both drift.
chmod u+w "$TREE/commands/repo"
ln -s missing "$TREE/commands/repo/extra"
host_install "$ROOT"
assert_eq "an extra dangling link makes an immutable tree differ" "1" "$HOST_RC"
rm "$TREE/commands/repo/extra"
chmod u-w "$TREE/commands/repo"
if python3 -c 'import os, sys; sys.exit(not (os.stat(sys.argv[1]).st_mode & 0o010))' "$TREE/hooks/dispatch.sh"; then
    changed_bit=g-x; original_bit=g+x
else
    changed_bit=g+x; original_bit=g-x
fi
chmod "$changed_bit" "$TREE/hooks/dispatch.sh"
host_install "$ROOT"
assert_eq "the tree comparison detects a changed group execute bit" "1" "$HOST_RC"
chmod "$original_bit" "$TREE/hooks/dispatch.sh"

# A tree that no longer matches this source is refused, not rewritten.
BEFORE_MUTATE="$(tree_fingerprint "$TREE")"
chmod u+w "$TREE/VERSION"
printf 'mutated\n' >>"$TREE/VERSION"
AFTER_MUTATE="$(tree_fingerprint "$TREE")"
host_install "$ROOT"
assert_eq "a diverged version tree is refused (exit 1)" "1" "$HOST_RC"
assert_contains "the refusal names the version tree as immutable" "$HOST_OUT" "immutable"
assert_contains "the refusal says the tree differs from this source" "$HOST_OUT" "differs"
assert_eq "the refused tree is left exactly as it was (not rewritten, not reverted)" "$AFTER_MUTATE" "$(tree_fingerprint "$TREE")"
printf '%s\n' "$VER" >"$TREE/VERSION"
host_install "$ROOT"
assert_eq "reinstalling over a matching tree with legacy write permissions succeeds" "0" "$HOST_RC"
assert_eq "reinstall preserves the existing write permission" "$TREE/VERSION" "$(first_writable_entry "$TREE")"
chmod u-w "$TREE/VERSION"
assert_eq "fixture restored: the tree is byte-identical to this source again" "$BEFORE_MUTATE" "$(tree_fingerprint "$TREE")"

# A file at the publish destination forces a failure after staging finishes.
COLLISION_ROOT="$SCRATCH/collision-root"
mkdir -p "$COLLISION_ROOT/repo/versions"
touch "$COLLISION_ROOT/repo/versions/$VER"
host_install "$COLLISION_ROOT"
assert_eq "a conflicting destination refuses publication" "1" "$HOST_RC"
assert_contains "the failure occurs when publishing the staged tree" "$HOST_OUT" "could not move the staged tree into place"
assert_eq "failed publication removes the staging tree" "" "$(find "$COLLISION_ROOT" -name '.staging-*')"

# --dry-run prints the tree and the pointer it would move, changing nothing.
DRY_ROOT="$SCRATCH/dryroot"; new_root "$DRY_ROOT"
DRY_BEFORE="$(tree_fingerprint "$DRY_ROOT")"
host_install "$DRY_ROOT" --dry-run
assert_eq "install.sh --host --dry-run exits 0" "0" "$HOST_RC"
assert_contains "the dry run names the version tree it would install" "$HOST_OUT" "versions/$VER"
assert_not_contains "a plain --host dry run moves no pointer" "$HOST_OUT" "Would point"
assert_eq "the dry run writes nothing under the root" "$DRY_BEFORE" "$(tree_fingerprint "$DRY_ROOT")"
host_install "$DRY_ROOT" --dry-run --channel stable
assert_contains "a dry run with --channel names the pointer move" "$HOST_OUT" "Would point stable -> versions/$VER"
assert_eq "the dry run with --channel still writes nothing" "$DRY_BEFORE" "$(tree_fingerprint "$DRY_ROOT")"

# Missing / unwritable root: exit 1 with the exact admin command, never sudo.
host_install "$SCRATCH/nonexistent-root"
assert_eq "a missing link root fails (exit 1)" "1" "$HOST_RC"
assert_contains "the missing-root failure names the admin mkdir command" "$HOST_OUT" "sudo mkdir -p"
assert_contains "the missing-root failure names the admin chown command" "$HOST_OUT" "sudo chown"
if [[ "$(id -u)" -eq 0 ]]; then
    skip "an unwritable link root fails naming the admin chown command" "running as root"
else
    RO_ROOT="$SCRATCH/readonly-root"; mkdir -p "$RO_ROOT"; chmod 555 "$RO_ROOT"
    host_install "$RO_ROOT"
    chmod 755 "$RO_ROOT"
    assert_eq "an unwritable link root fails (exit 1)" "1" "$HOST_RC"
    assert_contains "the unwritable-root failure names the admin chown command" "$HOST_OUT" "sudo chown"
    assert_eq "the unwritable-root failure writes nothing" "ABSENT" "$(tree_fingerprint "$RO_ROOT/repo")"
fi
# A positional target is not a --host thing, and neither are the copy-mode flags.
HOME="$FAKE_HOME" bash "$INSTALL_SH" --host --root "$ROOT" "$SCRATCH" >/dev/null 2>&1 </dev/null
assert_eq "a positional target is refused under --host" "1" "$?"
HOME="$FAKE_HOME" bash "$INSTALL_SH" --host --root "$ROOT" --dev >/dev/null 2>&1 </dev/null
assert_eq "--host --dev is refused" "1" "$?"
HOME="$FAKE_HOME" bash "$INSTALL_SH" --host --root "$ROOT" --no-codex >/dev/null 2>&1 </dev/null
assert_eq "--host --no-codex is refused (the tree carries every surface)" "1" "$?"
HOME="$FAKE_HOME" bash "$INSTALL_SH" --host --root "$ROOT" --list "$SCRATCH" >/dev/null 2>&1 </dev/null
assert_eq "--host --list takes no consumer either" "1" "$?"
[[ "$FAIL" -eq "$L1_FAIL" ]] && L1=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- L2: channels — atomic activate, list, prune --"
L2_FAIL="$FAIL"

host_install "$ROOT" --activate "$VER" --channel stable
assert_eq "--activate <version> --channel stable exits 0" "0" "$HOST_RC"
assert_eq "the channel symlink points at the version tree (relative, so the root can move)" "versions/$VER" "$(readlink "$ROOT/repo/stable" 2>/dev/null)"
assert_eq "the channel resolves to the tree's VERSION" "$VER" "$(cat "$ROOT/repo/stable/VERSION" 2>/dev/null)"
assert_eq "moving a pointer leaves no staging link behind" "stable versions" "$(ls "$ROOT/repo" | tr '\n' ' ' | sed 's/ $//')"
SRC2="$SCRATCH/src-two"; new_source_copy "$SRC2" "9.9.9"
HOME="$FAKE_HOME" bash "$SRC2/install.sh" --host --root "$ROOT" >/dev/null 2>&1 </dev/null
assert_eq "a second version hosts from a scratch source copy" "0" "$?"
if [[ -d "$ROOT/repo/versions/9.9.9" ]]; then ok "the second version tree exists"; else no "the second version tree exists"; fi
assert_eq "installing a version does not by itself activate it" "stable versions" "$(ls "$ROOT/repo" | tr '\n' ' ' | sed 's/ $//')"
TREES_BEFORE="$(tree_fingerprint "$ROOT/repo/versions")"
host_install "$ROOT" --activate 9.9.9 --channel stable
assert_eq "activating the newer version exits 0" "0" "$HOST_RC"
assert_eq "stable now points at 9.9.9" "versions/9.9.9" "$(readlink "$ROOT/repo/stable")"
host_install "$ROOT" --activate "$VER" --channel stable
assert_eq "rollback: re-activating the previous version exits 0" "0" "$HOST_RC"
assert_eq "rollback: stable points at the previous version again" "versions/$VER" "$(readlink "$ROOT/repo/stable")"
assert_eq "no file under either version tree changed across the pointer moves" "$TREES_BEFORE" "$(tree_fingerprint "$ROOT/repo/versions")"

host_install "$ROOT" --activate 0.0.0 --channel stable
assert_eq "activating a version with no tree fails (exit 1)" "1" "$HOST_RC"
assert_eq "a failed activation leaves the channel untouched" "versions/$VER" "$(readlink "$ROOT/repo/stable")"
EMPTY_ROOT="$SCRATCH/activate-empty"; new_root "$EMPTY_ROOT"
host_install "$EMPTY_ROOT" --activate 9.9.9 --channel stable
assert_eq "activating on an unprovisioned root fails" "1" "$HOST_RC"
assert_eq "failed activation leaves the entire root empty" "" "$(find "$EMPTY_ROOT" -mindepth 1)"
HOME="$FAKE_HOME" bash "$INSTALL_SH" --host --root "$ROOT" --activate "$VER" >/dev/null 2>&1 </dev/null
assert_eq "--activate without --channel is refused" "1" "$?"
host_install "$ROOT" --dry-run --activate 9.9.9 --channel canary
assert_contains "a dry-run activation names the pointer it would move" "$HOST_OUT" "Would point canary -> versions/9.9.9"
assert_eq "a dry-run activation moves nothing" "stable versions" "$(ls "$ROOT/repo" | tr '\n' ' ' | sed 's/ $//')"

host_install "$ROOT" --list
assert_eq "install.sh --host --list exits 0" "0" "$HOST_RC"
assert_contains "the listing names each installed version (current)" "$HOST_OUT" "$VER"
assert_contains "the listing names each installed version (second)" "$HOST_OUT" "9.9.9"
if grep -Eq "^[[:space:]]*$(printf '%s' "$VER" | sed 's/\./\\./g')[[:space:]]+stable[[:space:]]*$" <<<"$HOST_OUT"; then
    ok "the listing shows stable pointing at $VER"
else
    no "the listing shows stable pointing at $VER" "$HOST_OUT"
fi
if grep -Eq "^[[:space:]]*9\.9\.9[[:space:]]+\(no channel\)" <<<"$HOST_OUT"; then
    ok "the listing shows an unactivated version as such"
else
    no "the listing shows an unactivated version as such" "$HOST_OUT"
fi

# Prune: unreferenced trees go, channel-pointed trees stay, --dry-run removes nothing.
for spelling in "$TREE" "./versions/../versions/$VER"; do
    rm "$ROOT/repo/stable"
    ln -s "$spelling" "$ROOT/repo/stable"
    host_install "$ROOT" --prune --dry-run
    assert_contains "pruning keeps the live tree for channel target $spelling" "$HOST_OUT" "kept $VER (pointed at by: stable)"
done
host_install "$ROOT" --activate "$VER" --channel stable
host_install "$ROOT" --prune --dry-run
assert_eq "--host --prune --dry-run exits 0" "0" "$HOST_RC"
assert_contains "the dry run names the unreferenced tree it would remove" "$HOST_OUT" "Would remove version tree 9.9.9"
if [[ -d "$ROOT/repo/versions/9.9.9" ]]; then ok "--prune --dry-run removes nothing"; else no "--prune --dry-run removes nothing"; fi
assert_eq "dry-run pruning leaves the unreferenced tree read-only" "" "$(first_writable_entry "$ROOT/repo/versions/9.9.9")"
host_install "$ROOT" --prune
assert_eq "--host --prune exits 0" "0" "$HOST_RC"
if [[ ! -e "$ROOT/repo/versions/9.9.9" ]]; then ok "--prune removes the unreferenced version tree"; else no "--prune removes the unreferenced version tree"; fi
if [[ -d "$ROOT/repo/versions/$VER" ]]; then ok "--prune keeps the tree a channel points at"; else no "--prune keeps the tree a channel points at"; fi
assert_eq "pruning leaves the active version read-only" "" "$(first_writable_entry "$TREE")"
if [[ -L "$ROOT/repo/stable" ]]; then ok "--prune leaves the channel symlink alone"; else no "--prune leaves the channel symlink alone"; fi
HOME="$FAKE_HOME" bash "$SRC2/install.sh" --host --root "$ROOT" >/dev/null 2>&1 </dev/null
host_install "$ROOT" --activate 9.9.9 --channel canary
assert_eq "a second channel (canary) can be activated" "0" "$HOST_RC"
host_install "$ROOT" --prune
assert_eq "prune with canary active exits 0" "0" "$HOST_RC"
if [[ -d "$ROOT/repo/versions/9.9.9" ]]; then ok "--prune keeps a tree pointed at by any channel"; else no "--prune keeps a tree pointed at by any channel"; fi
mkdir -p "$ROOT/repo/versions/not-a-tree"
host_install "$ROOT" --prune
if [[ -d "$ROOT/repo/versions/not-a-tree" ]]; then ok "--prune leaves alone a directory under versions/ that is not a tree it wrote"; else no "--prune leaves alone a directory under versions/ that is not a tree it wrote"; fi
rmdir "$ROOT/repo/versions/not-a-tree"
[[ "$FAIL" -eq "$L2_FAIL" ]] && L2=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- L3: consumer links — committed directory symlinks; pins and foreign files refused --"
L3_FAIL="$FAIL"

C_LINK="$SCRATCH/consumer-link"; new_target "$C_LINK"
link_install "$C_LINK" --link --root "$ROOT" -y
assert_eq "install.sh --link <consumer> -y exits 0" "0" "$LINK_RC"
if [[ -L "$C_LINK/.claude/commands/repo" && -L "$C_LINK/.claude/skills/repo" && -L "$C_LINK/.agents/skills/repo" ]]; then
    ok "the three documented directory symlinks exist"
else
    no "the three documented directory symlinks exist" "$(find "$C_LINK/.claude" "$C_LINK/.agents" -maxdepth 3 2>/dev/null | sed 's/^/    /')"
fi
assert_eq ".claude/commands/repo targets the channel's commands" "$ROOT/repo/stable/commands/repo" "$(readlink "$C_LINK/.claude/commands/repo")"
assert_eq ".claude/skills/repo targets the channel's skills" "$ROOT/repo/stable/skills/repo" "$(readlink "$C_LINK/.claude/skills/repo")"
assert_eq ".agents/skills/repo targets the channel's codex-skills parent" "$ROOT/repo/stable/codex-skills" "$(readlink "$C_LINK/.agents/skills/repo")"
assert_eq "the Codex umbrella resolves through the link" "0" "$([[ -f "$C_LINK/.agents/skills/repo/repo/SKILL.md" ]] && echo 0 || echo 1)"
assert_eq "a per-verb Codex skill sits one level below the linked parent" "0" "$([[ -f "$C_LINK/.agents/skills/repo/repo-help/SKILL.md" ]] && echo 0 || echo 1)"
assert_eq "the commands directory resolves through the link" "0" "$([[ -f "$C_LINK/.claude/commands/repo/help.md" ]] && echo 0 || echo 1)"
assert_eq "the guard resolves through the link" "0" "$([[ -f "$C_LINK/.claude/skills/repo/hooks/guard-destructive.sh" ]] && echo 0 || echo 1)"
for surface in .claude/skills/repo .agents/skills/repo; do
    if guide_diff="$(diff -qr "$REPO_ROOT/skills/repo/references" "$C_LINK/$surface/references" 2>&1)"; then
        ok "$surface/references exposes every shipped guide with its original contents"
    else
        no "$surface/references exposes every shipped guide with its original contents" "$guide_diff"
    fi
done
assert_contains "the linked install reports the channel it linked" "$LINK_OUT" "channel: stable"

MODES="$(committed_payload_modes "$C_LINK")"
LINK_MODES="$(awk '$1 == "120000"' <<<"$MODES")"
assert_eq "exactly the three documented links are committed as symlinks" "3" "$(printf '%s\n' "$LINK_MODES" | grep -c .)"
assert_eq "the committed symlinks are the documented layout, by name" \
    ".agents/skills/repo
.claude/commands/repo
.claude/skills/repo" "$(awk '$1 == "120000" {print $4}' <<<"$MODES" | LC_ALL=C sort)"
assert_eq "no copied payload file is committed under the linked directories" "" \
    "$(awk '$1 != "120000" && ($4 ~ /^\.claude\/skills\/repo\// || $4 ~ /^\.claude\/commands\/repo\// || $4 ~ /^\.agents\/skills\/repo\//) {print $4}' <<<"$MODES")"
assert_eq "no C6 sidecar is written for a linked consumer" "" "$(find "$C_LINK" -name .install-local.json)"
if (cd "$C_LINK" && git check-ignore -q .claude/skills/repo); then
    no "the links are not gitignored"
else
    ok "the links are not gitignored"
fi
assert_not_contains "no .claude/ or .agents/ entry is added to .gitignore" "$(cat "$C_LINK/.gitignore" 2>/dev/null)" ".claude/"
META="$C_LINK/.repo/install-metadata.json"
if [[ -f "$META" ]]; then ok ".repo/install-metadata.json is written"; else no ".repo/install-metadata.json is written"; fi
if jq -e --arg root "$ROOT" --arg v "$VER" '.mode == "linked" and .link_root == $root and .channel == "stable"
        and .layout_version == 1 and .min_version == $v' "$META" >/dev/null 2>&1; then
    ok "linked metadata records mode, link_root, channel, layout_version and min_version"
else
    no "linked metadata records mode, link_root, channel, layout_version and min_version" "$(cat "$META" 2>&1)"
fi
if [[ "$(wired_count "$C_LINK" "dispatch.sh")" == "3" ]] \
   && [[ -n "$(wired_cmd "$C_LINK" PreToolUse Bash)" ]] \
   && [[ -n "$(wired_cmd "$C_LINK" SessionStart startup)" ]] \
   && [[ -n "$(wired_cmd "$C_LINK" SessionStart resume)" ]]; then
    ok "settings.json wires the channel dispatcher for PreToolUse/Bash and SessionStart/startup+resume"
else
    no "settings.json wires the channel dispatcher for PreToolUse/Bash and SessionStart/startup+resume" "$(cat "$C_LINK/.claude/settings.json" 2>&1)"
fi
assert_eq "no copy-mode hook entry is wired in a linked consumer" "" "$(wired_count "$C_LINK" ".claude/skills/repo/hooks/" | sed 's/^0$//')"
if [[ -f "$C_LINK/CLAUDE.md" ]] && grep -qF '<!-- BEGIN REPO-SKILLS -->' "$C_LINK/CLAUDE.md" \
   && ! grep -Eq 'v[0-9]+\.[0-9]+\.[0-9]+' "$C_LINK/CLAUDE.md"; then
    ok "the linked CLAUDE.md block is marker-bounded and names no version"
else
    no "the linked CLAUDE.md block is marker-bounded and names no version" "$(cat "$C_LINK/CLAUDE.md" 2>&1)"
fi
# A re-run is idempotent: same links, same metadata, same settings, same block.
RELINK_BEFORE="$(tree_fingerprint "$C_LINK/.claude")"$'\n'"$(tree_fingerprint "$C_LINK/.repo")"$'\n'"$(cksum <"$C_LINK/CLAUDE.md")"
link_install "$C_LINK" --link --root "$ROOT" -y
assert_eq "re-linking exits 0" "0" "$LINK_RC"
assert_eq "re-linking changes nothing under .claude, .repo or CLAUDE.md" "$RELINK_BEFORE" \
    "$(tree_fingerprint "$C_LINK/.claude")"$'\n'"$(tree_fingerprint "$C_LINK/.repo")"$'\n'"$(cksum <"$C_LINK/CLAUDE.md")"

# The default channel is stable and the default consumer is the cwd.
C_DEFAULT="$SCRATCH/consumer-default"; new_target "$C_DEFAULT"
LINK_OUT="$(cd "$C_DEFAULT" && HOME="$FAKE_HOME" bash "$INSTALL_SH" --link --root "$ROOT" -y 2>&1 </dev/null)"; LINK_RC=$?
assert_eq "install.sh --link with no positional links the current directory" "0" "$LINK_RC"
assert_eq "the default channel is stable" "$ROOT/repo/stable/skills/repo" "$(readlink "$C_DEFAULT/.claude/skills/repo")"

# --no-codex: two links, no Codex surface.
C_NOCODEX="$SCRATCH/consumer-nocodex"; new_target "$C_NOCODEX"
link_install "$C_NOCODEX" --link --root "$ROOT" -y --no-codex
assert_eq "--link --no-codex exits 0" "0" "$LINK_RC"
assert_eq "two documented links are committed with --no-codex" "2" "$(awk '$1 == "120000"' <<<"$(committed_payload_modes "$C_NOCODEX")" | grep -c .)"
if [[ ! -e "$C_NOCODEX/.agents/skills/repo" && ! -L "$C_NOCODEX/.agents/skills/repo" ]]; then ok "--no-codex writes no Codex link"; else no "--no-codex writes no Codex link"; fi

# --dry-run (C4): names the links, changes nothing anywhere.
C_DRY="$SCRATCH/consumer-dry"; new_target "$C_DRY"
DRY_C_BEFORE="$(tree_fingerprint "$C_DRY")"
link_install "$C_DRY" --link --root "$ROOT" --dry-run -y
assert_eq "install.sh --link --dry-run exits 0" "0" "$LINK_RC"
assert_contains "the dry run names a link it would write" "$LINK_OUT" ".claude/skills/repo -> $ROOT/repo/stable/skills/repo"
assert_eq "the dry run writes nothing in the consumer" "$DRY_C_BEFORE" "$(tree_fingerprint "$C_DRY")"
link_install "$C_DRY" --link --root "$ROOT" --dry-run -y --no-codex
assert_not_contains "the dry run honors --no-codex" "$LINK_OUT" "codex-skills"

# Model macOS: bare mktemp can ignore TMPDIR. Keep its fallback inside the
# test's scratch space but outside the installer's private staging directory.
FAIL_MV="$SCRATCH/fail-mv"; mkdir "$FAIL_MV"
cat >"$FAIL_MV/mktemp" <<'SH'
#!/usr/bin/env bash
if [[ $# == 0 ]]; then set -- "$FALLBACK_TMP/tmp.XXXXXX"; fi
exec "$REAL_MKTEMP" "$@"
SH
# Fail the rename after jq writes, even if the source escaped staging.
cat >"$FAIL_MV/mv" <<'SH'
#!/usr/bin/env bash
if [[ "$2" == */.settings.*/settings.* ]]; then
    if [[ -n "${PREVIEW_GROUP:-}" ]]; then kill -INT -- "-$PREVIEW_GROUP"; fi
    exit 1
fi
exec "$REAL_MV" "$@"
SH
chmod +x "$FAIL_MV/mv" "$FAIL_MV/mktemp"
check_failed_rename() {
    local tgt="$1" before mode scratch
    before="$(tree_fingerprint "$tgt")"
    for mode in --dry-run -y; do
        scratch="$SCRATCH/failed rename ${tgt##*/} $mode"; mkdir "$scratch"
        REAL_MV="$(command -v mv)" REAL_MKTEMP="$(command -v mktemp)" PATH="$FAIL_MV:$PATH" \
            TMPDIR="$scratch" FALLBACK_TMP="$scratch" PREVIEW_GROUP="" \
            link_install "$tgt" --link --root "$ROOT" "$mode"
        if [[ "$mode" == --dry-run ]]; then
            assert_eq "${tgt##*/}: the preview handles a failed settings rename" "0" "$LINK_RC"
            assert_contains "...and warns that the real run stops" "$LINK_OUT" "The real run stops there and writes nothing"
        else
            assert_eq "${tgt##*/}: a failed settings rename stops the link" "1" "$LINK_RC"
        fi
        assert_eq "...without changing the consumer" "$before" "$(tree_fingerprint "$tgt")"
        assert_eq "...or leaving any settings in scratch storage" "" "$(find "$scratch" -mindepth 1)"
    done
}
check_failed_rename "$C_DEFAULT"
mkdir -p "$C_DRY/.claude"; echo '{"model":"kept"}' >"$C_DRY/.claude/settings.json"
check_failed_rename "$C_DRY"

# Send SIGINT to the preview and its children only, as Ctrl-C would.
INT_SCRATCH="$SCRATCH/interrupted preview"; mkdir "$INT_SCRATCH"
DRY_C_BEFORE="$(tree_fingerprint "$C_DRY")"
LINK_OUT="$(cd "$C_DRY" && HOME="$FAKE_HOME" REAL_MV="$(command -v mv)" REAL_MKTEMP="$(command -v mktemp)" \
    PATH="$FAIL_MV:$PATH" TMPDIR="$INT_SCRATCH" FALLBACK_TMP="$INT_SCRATCH" \
    python3 - bash "$INSTALL_SH" --link --root "$ROOT" --dry-run "$C_DRY" 2>&1 <<'PY'
import os, signal, sys
os.setsid()
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.environ["PREVIEW_GROUP"] = str(os.getpid())
os.execvp(sys.argv[1], sys.argv[1:])
PY
)"
assert_eq "interrupting the settings merge cancels the preview" "130" "$?"
assert_eq "...without changing the consumer" "$DRY_C_BEFORE" "$(tree_fingerprint "$C_DRY")"
assert_eq "...or leaving the merged settings in scratch storage" "" "$(find "$INT_SCRATCH" -mindepth 1)"

# Only a successful empty lookup permits dropping the Antigravity guard.
FAIL_JQ="$SCRATCH/fail-jq"; mkdir "$FAIL_JQ"
cat >"$FAIL_JQ/jq" <<'SH'
#!/usr/bin/env bash
if [[ "$1 $2 $3 $4" == "-r --arg key PreToolUse" ]]; then exit 5; fi
exec "$REAL_JQ" "$@"
SH
chmod +x "$FAIL_JQ/jq"
assert_eq "the working link has an Antigravity guard" "true" "$(jq 'has("repo-skills-guard")' "$C_DEFAULT/.agents/hooks.json")"
LINK_BEFORE="$(tree_fingerprint "$C_DEFAULT")"
REAL_JQ="$(command -v jq)" PATH="$FAIL_JQ:$PATH" link_install "$C_DEFAULT" --link --root "$ROOT" -y
assert_eq "a failed PreToolUse lookup stops the re-link" "1" "$LINK_RC"
assert_contains "...and names the failed lookup" "$LINK_OUT" "could not determine the linked PreToolUse matchers"
assert_not_contains "...without reporting a foreign guard" "$LINK_OUT" "deferring to it"
assert_eq "...and preserves the working link including both guards" "$LINK_BEFORE" "$(tree_fingerprint "$C_DEFAULT")"

# Pins: refused from either pin-list location, every pin named, nothing written.
C_PIN1="$SCRATCH/consumer-pin1"; new_target "$C_PIN1"
mkdir -p "$C_PIN1/.claude/skills/repo"
printf '%s\n' ".claude/commands/repo/scrub.md" ".claude/skills/repo/SKILL.md" >"$C_PIN1/.claude/skills/repo/resync-ignore"
link_install "$C_PIN1" --link --root "$ROOT" -y
assert_eq "--link refuses a consumer with pins (exit 1)" "1" "$LINK_RC"
assert_contains "the refusal names the pin list" "$LINK_OUT" ".claude/skills/repo/resync-ignore"
assert_contains "the refusal names every pin (1/2)" "$LINK_OUT" ".claude/commands/repo/scrub.md"
assert_contains "the refusal names every pin (2/2)" "$LINK_OUT" ".claude/skills/repo/SKILL.md"
if [[ -L "$C_PIN1/.claude/skills/repo" ]]; then no "a refused link leaves the consumer unlinked"; else ok "a refused link leaves the consumer unlinked"; fi
C_PIN2="$SCRATCH/consumer-pin2"; new_target "$C_PIN2"
mkdir -p "$C_PIN2/.repo"
printf '%s\n' ".claude/commands/repo/tidy.md" >"$C_PIN2/.repo/resync-ignore"
link_install "$C_PIN2" --link --root "$ROOT" -y
assert_eq "--link refuses a consumer with a .repo/resync-ignore pin (exit 1)" "1" "$LINK_RC"
assert_contains "the refusal names the .repo pin list" "$LINK_OUT" ".repo/resync-ignore"
assert_contains "the refusal names the .repo pin" "$LINK_OUT" ".claude/commands/repo/tidy.md"
if [[ -e "$C_PIN2/.repo/install-metadata.json" ]]; then no "a refused link leaves no .repo/install-metadata.json behind"; else ok "a refused link leaves no .repo/install-metadata.json behind"; fi
# The same pin in both lists: still refused, and named once (#1150).
C_PIN3="$SCRATCH/consumer-pin3"; new_target "$C_PIN3"
mkdir -p "$C_PIN3/.claude/skills/repo" "$C_PIN3/.repo"
printf '%s\n' ".claude/commands/repo/scrub.md" >"$C_PIN3/.claude/skills/repo/resync-ignore"
printf '%s\n' ".claude/commands/repo/scrub.md" ".claude/commands/repo/tidy.md" >"$C_PIN3/.repo/resync-ignore"
link_install "$C_PIN3" --link --root "$ROOT" -y
assert_eq "--link refuses a consumer with pins in both lists (exit 1)" "1" "$LINK_RC"
assert_contains "the refusal names the legacy pin list (both lists)" "$LINK_OUT" ".claude/skills/repo/resync-ignore"
assert_contains "the refusal names the .repo pin list (both lists)" "$LINK_OUT" ".repo/resync-ignore"
assert_contains "the refusal joins both lists with a comma, like every other pin-list diagnostic" "$LINK_OUT" \
    "Pins, from .claude/skills/repo/resync-ignore, .repo/resync-ignore:"
assert_eq "the refusal lists a pin held in both lists once" "1" "$(grep -cF "    .claude/commands/repo/scrub.md" <<<"$LINK_OUT")"
assert_contains "the refusal names the distinct .repo pin" "$LINK_OUT" "    .claude/commands/repo/tidy.md"
if [[ -L "$C_PIN3/.claude/skills/repo" ]]; then no "a refused link leaves the both-lists consumer unlinked"; else ok "a refused link leaves the both-lists consumer unlinked"; fi

# Foreign files: the link must not replace a directory holding anything the
# tool did not ship, and the refusal names the files. The host ships
# hooks/dispatch.sh outside skills/repo, so a dispatcher inside it is local.
for case in "commands-foreign|.claude/commands/repo/foreign.txt" \
            "skills-foreign|.claude/skills/repo/hooks/my-own-hook.sh" \
            "skills-foreign-dispatch|.claude/skills/repo/hooks/dispatch.sh" \
            "skills-foreign-config|.claude/skills/repo/scripts/notes.md" \
            "codex-foreign|.agents/skills/repo/FOREIGN.md"; do
    name="${case%%|*}"; foreign="${case#*|}"
    fx="$SCRATCH/consumer-$name"; new_target "$fx"
    mkdir -p "$fx/$(dirname "$foreign")"
    printf 'not ours\n' >"$fx/$foreign"
    for flag in --dry-run -y; do
        link_install "$fx" --link --root "$ROOT" "$flag"
        assert_eq "--link $flag refuses a foreign file ($name)" "1" "$LINK_RC"
        assert_contains "--link $flag names the foreign file ($name)" "$LINK_OUT" "$foreign"
        assert_eq "--link $flag preserves the foreign file ($name)" "not ours" "$(cat "$fx/$foreign" 2>/dev/null)"
        if [[ -L "$fx/.claude/commands/repo" || -L "$fx/.claude/skills/repo" || -L "$fx/.agents/skills/repo" ]]; then
            no "a refused --link $flag links nothing ($name)"
        else
            ok "a refused --link $flag links nothing ($name)"
        fi
    done
done
# A hand-authored 'repo' skill (no marker) under .agents/skills is someone else's.
fx="$SCRATCH/consumer-codex-unmarked"; new_target "$fx"
mkdir -p "$fx/.agents/skills/repo"; printf -- '---\nname: repo\n---\nnot ours\n' >"$fx/.agents/skills/repo/SKILL.md"
link_install "$fx" --link --root "$ROOT" -y
assert_eq "--link refuses an unmarked .agents/skills/repo (exit 1)" "1" "$LINK_RC"
if [[ -f "$fx/.agents/skills/repo/SKILL.md" && ! -L "$fx/.agents/skills/repo" ]]; then ok "the unmarked skill is left in place"; else no "the unmarked skill is left in place"; fi
# A symlink to somewhere that is not a channel is not ours to replace.
fx="$SCRATCH/consumer-foreign-link"; new_target "$fx"
mkdir -p "$fx/elsewhere" "$fx/.claude/skills"
ln -s "$fx/elsewhere" "$fx/.claude/skills/repo"
link_install "$fx" --link --root "$ROOT" -y
assert_eq "--link refuses a destination that is a symlink to a non-channel (exit 1)" "1" "$LINK_RC"
assert_eq "that symlink is left alone" "$fx/elsewhere" "$(readlink "$fx/.claude/skills/repo")"

# --dev and --link are different modes and never share a flag.
HOME="$FAKE_HOME" bash "$INSTALL_SH" --link --dev -y "$C_DRY" >/dev/null 2>&1 </dev/null
assert_eq "--link --dev is refused" "1" "$?"
HOME="$FAKE_HOME" bash "$INSTALL_SH" --link --skills=tidy -y "$C_DRY" >/dev/null 2>&1 </dev/null
assert_eq "--link --skills=... is refused" "1" "$?"
HOME="$FAKE_HOME" bash "$INSTALL_SH" --host --link --root "$ROOT" >/dev/null 2>&1 </dev/null
assert_eq "--host --link is refused (separate invocations)" "1" "$?"
# A channel the root does not have fails closed at link time, naming the fix.
link_install "$C_DRY" --link=nonexistent --root "$ROOT" -y
assert_eq "--link to a channel that is not installed fails (exit 1)" "1" "$LINK_RC"
assert_contains "that failure names the link root" "$LINK_OUT" "$ROOT"
assert_contains "that failure names the --host command" "$LINK_OUT" "--host"
[[ "$FAIL" -eq "$L3_FAIL" ]] && L3=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- L4: one tree serves every consumer; nothing is rendered or written per consumer --"
L4_FAIL="$FAIL"

CA="$SCRATCH/consumer-a"; new_target "$CA"
git -C "$CA" remote add origin https://github.com/zzq-consumer-alpha/alpha.git
CB="$SCRATCH/consumer-b"; new_target "$CB"
git -C "$CB" remote add origin https://github.com/zzq-consumer-beta/beta.git
link_install "$CA" --link --root "$ROOT" -y; RC_A=$LINK_RC
link_install "$CB" --link --root "$ROOT" -y; RC_B=$LINK_RC
assert_eq "two consumers link against the same channel" "00" "$RC_A$RC_B"
assert_eq "both consumers resolve to one version tree" "$(cd "$CA/.claude/skills/repo" && pwd -P)" "$(cd "$CB/.claude/skills/repo" && pwd -P)"
assert_eq "and that tree is the channel's, not a per-consumer copy" "$(cd "$ROOT/repo/stable/skills/repo" && pwd -P)" "$(cd "$CA/.claude/skills/repo" && pwd -P)"
assert_eq "no consumer identity was rendered into the shared tree" "" "$(grep -rl "zzq-consumer" "$ROOT/repo/versions/$VER" 2>/dev/null)"

MARKER2="$SCRATCH/marker-l4"; touch "$MARKER2"; sleep 1
# The guard through the link, harness naming the consumer: still denies, and the
# decision log lands in the CONSUMER's .repo/logs/, never under the link root.
if [[ "$(guard_decision "$CA" "$DENY_CMD" "$CA/.claude/skills/repo/hooks/guard-destructive.sh")" == "deny" ]]; then
    ok "the guard runs through the link and still denies"
else
    no "the guard runs through the link and still denies"
fi
jq -nc --arg c "$DENY_CMD" --arg w "$CA" '{tool_input:{command:$c}, cwd:$w}' \
    | "${HOOK_ENV[@]}" REPO_GUARD_DECISION_LOG=1 CLAUDE_PROJECT_DIR="$CA" \
      bash "$CA/.claude/skills/repo/hooks/guard-destructive.sh" >/dev/null 2>&1
if [[ -f "$CA/.repo/logs/guard-decisions.log" ]]; then
    ok "the decision log lands in the consumer's .repo/logs/"
else
    no "the decision log lands in the consumer's .repo/logs/" "$(ls -a "$CA/.repo" 2>&1)"
fi
# ...and without CLAUDE_PROJECT_DIR, from a cwd inside the consumer (walk-up).
( cd "$CA" && jq -nc --arg c "$DENY_CMD" --arg w "$CA" '{tool_input:{command:$c}, cwd:$w}' \
    | "${HOOK_ENV[@]}" REPO_GUARD_DECISION_LOG=1 bash "$CA/.claude/skills/repo/hooks/guard-destructive.sh" >/dev/null 2>&1 )
assert_eq "without CLAUDE_PROJECT_DIR the guard still finds the consumer (walk-up from cwd)" "2" "$(wc -l <"$CA/.repo/logs/guard-decisions.log" | tr -d ' ')"
# The handoff hook's error path, through the link.
jq -nc --arg w "$CB" '{cwd:$w, source:"startup"}' \
    | "${HOOK_ENV[@]}" REPO_HANDOFF_SIBLING_ROOT="$SCRATCH/no-such-sibling-root" \
      bash "$CB/.claude/skills/repo/hooks/session-start-handoff.sh" >/dev/null 2>&1
if [[ -f "$CB/.repo/logs/hook-errors.log" ]]; then
    ok "the session-start hook's error log lands in the consumer's .repo/logs/"
else
    no "the session-start hook's error log lands in the consumer's .repo/logs/" "$(ls -a "$CB/.repo" 2>&1)"
fi
if [[ -f "$CB/.repo/logs/.gitignore" && "$(grep -v '^#' "$CB/.repo/logs/.gitignore" | grep -v '^[[:space:]]*$')" == "*" ]]; then
    ok "the consumer-owned logs directory ignores its own contents"
else
    no "the consumer-owned logs directory ignores its own contents" "$(cat "$CB/.repo/logs/.gitignore" 2>&1)"
fi
assert_eq "nothing under the link root is newer than the marker after both hooks ran" "" \
    "$(find "$ROOT" -newer "$MARKER2" 2>/dev/null)"
assert_eq "no logs directory was created anywhere in the version trees" "" "$(find "$ROOT/repo/versions" -name logs)"
# Linked, but no consumer can be resolved (a cwd outside any repo, no harness
# variable): logging is skipped outright — never a write under the root, never a
# stray log in the cwd.
NOREPO="$SCRATCH/not-a-repo"; mkdir -p "$NOREPO"
jq -nc --arg c "$DENY_CMD" --arg w "$NOREPO" '{tool_input:{command:$c}, cwd:$w}' \
    | "${HOOK_ENV[@]}" REPO_GUARD_DECISION_LOG=1 bash "$ROOT/repo/stable/skills/repo/hooks/guard-destructive.sh" >/dev/null 2>&1
jq -nc --arg w "$NOREPO" '{cwd:$w, source:"startup"}' \
    | "${HOOK_ENV[@]}" REPO_HANDOFF_SIBLING_ROOT="$SCRATCH/no-such-sibling-root" \
      bash "$ROOT/repo/stable/skills/repo/hooks/session-start-handoff.sh" >/dev/null 2>&1
assert_eq "with no resolvable consumer nothing is written under the link root" "" "$(find "$ROOT" -newer "$MARKER2" 2>/dev/null)"
assert_eq "with no resolvable consumer nothing is written into the cwd either" "" "$(ls -A "$NOREPO")"
# Copy mode is untouched by any of this: a copied hook still logs under the tool root.
CP_LOG="$SCRATCH/copy-logs"; new_target "$CP_LOG"
copy_install "$CP_LOG" -y
jq -nc --arg w "$CP_LOG" '{cwd:$w, source:"startup"}' \
    | "${HOOK_ENV[@]}" REPO_HANDOFF_SIBLING_ROOT="$SCRATCH/no-such-sibling-root" bash "$CP_LOG/.claude/skills/repo/hooks/session-start-handoff.sh" >/dev/null 2>&1
if [[ -f "$CP_LOG/.claude/skills/repo/logs/hook-errors.log" ]]; then
    ok "copy mode still writes hook logs under .claude/skills/repo/logs/"
else
    no "copy mode still writes hook logs under .claude/skills/repo/logs/" "$(ls -a "$CP_LOG/.claude/skills/repo" 2>&1)"
fi
if [[ ! -e "$CP_LOG/.repo" ]]; then ok "copy mode creates no .repo/"; else no "copy mode creates no .repo/"; fi

# .repo/config.json is read FIRST at every guard config site. Each row sets
# .repo/config.json to one value and .claude/skills/repo/config.json to the
# opposite; the verdict proves which one the site honored. (Plain fixture repos:
# the lookup code is the same in both modes, and this isolates it.)
cfg_repo() {  # <name> <repo-json|-> <claude-json|->  -> prints the fixture path
    local d="$SCRATCH/cfg-$1"; mkdir -p "$d"; git_fixture_init "$d"
    if [[ "$2" != - ]]; then mkdir -p "$d/.repo"; printf '%s' "$2" >"$d/.repo/config.json"; fi
    if [[ "$3" != - ]]; then mkdir -p "$d/.claude/skills/repo"; printf '%s' "$3" >"$d/.claude/skills/repo/config.json"; fi
    echo "$d"
}
DDL_GREP="grep 'DROP TABLE users' schema.sql"
PSQL="psql -c 'DROP TABLE users'"
MYSQL="mysql -e 'DROP TABLE users;'"
RM_CLONES='rm -rf /srv/clones/x'; RM_OTHER='rm -rf /srv/other/x'
assert_eq "positive control: with no .repo/config.json a read-only-looking DDL grep is fast-pathed" "allow" \
    "$(guard_decision "$(cfg_repo none - -)" "$DDL_GREP")"
assert_eq "site 1+2 (fastpath_config_root + scalar): .repo/config.json alone turns the fast path off" "deny" \
    "$(guard_decision "$(cfg_repo fpoff '{"guards":{"readOnlyFastPath":false}}' -)" "$DDL_GREP")"
assert_eq "site 2 (fast-path scalar): .repo true beats .claude false" "allow" \
    "$(guard_decision "$(cfg_repo fpt '{"guards":{"readOnlyFastPath":true}}' '{"guards":{"readOnlyFastPath":false}}')" "$DDL_GREP")"
assert_eq "site 2 (fast-path scalar): .repo false beats .claude true" "deny" \
    "$(guard_decision "$(cfg_repo fpf '{"guards":{"readOnlyFastPath":false}}' '{"guards":{"readOnlyFastPath":true}}')" "$DDL_GREP")"
assert_eq "site 3 (fast-path array): an empty .repo list beats a populated .claude list" "deny" \
    "$(guard_decision "$(cfg_repo fpa '{"guards":{"readOnlyFastPathExtra":[]}}' '{"guards":{"readOnlyFastPathExtra":["psql"]}}')" "$PSQL")"
assert_eq "site 3 (fast-path array): a populated .repo list admits the command word" "allow" \
    "$(guard_decision "$(cfg_repo fpap '{"guards":{"readOnlyFastPathExtra":["psql"]}}' -)" "$PSQL")"
assert_eq "site 4 (guard_cfg): .repo sqlDdl=false beats .claude true" "allow" \
    "$(guard_decision "$(cfg_repo cfg '{"guards":{"sqlDdl":false}}' '{"guards":{"sqlDdl":true}}')" "$MYSQL")"
assert_eq "site 4 (guard_cfg): .repo sqlDdl=true beats .claude false" "deny" \
    "$(guard_decision "$(cfg_repo cfg2 '{"guards":{"sqlDdl":true}}' '{"guards":{"sqlDdl":false}}')" "$MYSQL")"
assert_eq "site 5 (guard_cfg_array): an empty .repo rmAllowDirs beats a populated .claude list" "deny" \
    "$(guard_decision "$(cfg_repo arr '{"guards":{"rmAllowDirs":[]}}' '{"guards":{"rmAllowDirs":["/srv/clones/"]}}')" "$RM_CLONES")"
assert_eq "site 5 (guard_cfg_array): a populated .repo list admits its directory" "allow" \
    "$(guard_decision "$(cfg_repo arrp '{"guards":{"rmAllowDirs":["/srv/clones/"]}}' -)" "$RM_CLONES")"
assert_eq "site 5 (guard_cfg_array): ...and only its directory" "deny" \
    "$(guard_decision "$(cfg_repo arrq '{"guards":{"rmAllowDirs":["/srv/clones/"]}}' -)" "$RM_OTHER")"
WT_RM="rm -rf /srv/wt/cfg-wt/issue-5/foo"
assert_eq "site 6 (resolve_worktree_root): .repo worktree.root is the one honored" "allow" \
    "$(guard_decision "$(cfg_repo wt '{"worktree":{"root":"/srv/wt"}}' '{"worktree":{"root":"/srv/other"}}')" "$WT_RM")"
assert_eq "site 6 (resolve_worktree_root): swapping the two swaps the verdict" "deny" \
    "$(guard_decision "$(cfg_repo wt2 '{"worktree":{"root":"/srv/other"}}' '{"worktree":{"root":"/srv/wt"}}')" "$WT_RM")"
# ...and the same holds through the link, in a real linked consumer.
printf '%s' '{"guards":{"rmAllowDirs":["/srv/clones/"]}}' >"$CA/.repo/config.json"
assert_eq "a .repo/config.json override is honored through the link (rmAllowDirs admits)" "allow" \
    "$(guard_decision "$CA" "$RM_CLONES" "$CA/.claude/skills/repo/hooks/guard-destructive.sh")"
assert_eq "a .repo/config.json override is honored through the link (and does not over-admit)" "deny" \
    "$(guard_decision "$CA" "$RM_OTHER" "$CA/.claude/skills/repo/hooks/guard-destructive.sh")"
rm -f "$CA/.repo/config.json"
# The tree renders nothing per consumer: a source carrying a template placeholder
# cannot be hosted at all, rather than baked with one consumer's identity.
SRC_PH="$SCRATCH/src-placeholder"; new_source_copy "$SRC_PH" "7.7.7"
printf '%s\n' '{{REPO_NAME}}' >>"$SRC_PH/commands/repo/help.md"
PH_ROOT="$SCRATCH/ph-root"; new_root "$PH_ROOT"
HOME="$FAKE_HOME" bash "$SRC_PH/install.sh" --host --root "$PH_ROOT" >/dev/null 2>&1 </dev/null
assert_eq "a source carrying a template placeholder is refused for --host (L4)" "1" "$?"
assert_eq "that refusal leaves no version tree behind" "" "$(ls "$PH_ROOT/repo/versions" 2>/dev/null)"
assert_eq "and no staging directory either" "" "$(find "$PH_ROOT" -name '.staging-*')"
[[ "$FAIL" -eq "$L4_FAIL" ]] && L4=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- L5: tracked metadata in a linked consumer --"
L5_FAIL="$FAIL"
META="$CA/.repo/install-metadata.json"
if jq -e '(.mode == "linked") and (.channel == "stable") and (.layout_version == 1)
          and (.min_version | type) == "string" and (.link_root | type) == "string"' "$META" >/dev/null 2>&1; then
    ok "the L5 file carries mode, link_root, channel, layout_version and min_version"
else
    no "the L5 file carries mode, link_root, channel, layout_version and min_version" "$(cat "$META" 2>&1)"
fi
assert_eq "the L5 file records neither version nor commit" "" "$(jq -r 'to_entries[] | select(.key == "version" or .key == "commit") | .key' "$META")"
assert_eq "the L5 file records no machine-local field (source, installed_at)" "" "$(jq -r 'to_entries[] | select(.key == "source" or .key == "installed_at" or .key == "last_resync") | .key' "$META")"
assert_eq "the only keys are the ones the contract lists" "channel layout_version link_root min_version mode ownsSkillRegistration" "$(jq -r 'keys[]' "$META" | sort | tr '\n' ' ' | sed 's/ $//')"
assert_eq "min_version is the channel's VERSION at link time" "$VER" "$(jq -r .min_version "$META")"
assert_eq "a linked consumer needs no C6 sidecar" "" "$(find "$CA" -name .install-local.json)"
if (cd "$CA" && git check-ignore -q .repo/install-metadata.json) 2>/dev/null; then
    no ".repo/install-metadata.json is committable (not gitignored)"
else
    ok ".repo/install-metadata.json is committable (not gitignored)"
fi
# The C5 file does not exist anywhere in a linked consumer — every copy-mode
# location is a link — so no tool can read a stale version from one.
assert_eq "no copy-mode install-metadata.json is reachable in the consumer" "" "$(find "$CA/.claude" "$CA/.agents" -maxdepth 4 -name install-metadata.json 2>/dev/null)"
[[ "$FAIL" -eq "$L5_FAIL" ]] && L5=yes

# Exercise the installed /repo:update-tools recipe with the same receipt across
# a host activation and an outage. Save the recipe while the channel is readable.
echo ""
echo "-- /repo:update-tools reports the active linked channel (repo#1424) --"
host_install "$ROOT" --activate "$VER" --channel canary
UPDATE_CONSUMER="$SCRATCH/consumer-update-tools"; new_target "$UPDATE_CONSUMER"
link_install "$UPDATE_CONSUMER" --link=canary --root "$ROOT" -y
UPDATE_RECEIPT="$UPDATE_CONSUMER/.repo/install-metadata.json"
cp "$UPDATE_RECEIPT" "$SCRATCH/original-receipt.json"
UPDATE_PROBE="$SCRATCH/linked-report.sh"
# shellcheck disable=SC2016 # The backticks match literal Markdown fences.
awk '/^\*\*Linked Repo Skills\./ {linked=1}
     linked && /^```bash$/ {code=1; next}
     code && /^```$/ {exit}
     code {print}' \
    "$UPDATE_CONSUMER/.claude/commands/repo/update-tools.md" >"$UPDATE_PROBE"
linked_report() { (cd "$1" && bash -euo pipefail "$UPDATE_PROBE") || echo 'report failed'; }
status_cell="linked (channel canary, consumer minimum $VER) — update on the channel host"
assert_eq "the linked row reports the channel, its active version and the consumer minimum" \
    "| repo-skills | $VER | — | $status_cell |" "$(linked_report "$UPDATE_CONSUMER")"
host_install "$ROOT" --activate 9.9.9 --channel canary
assert_eq "the active version follows a host activation with the original minimum" \
    "| repo-skills | 9.9.9 | — | $status_cell |" "$(linked_report "$UPDATE_CONSUMER")"
mv "$ROOT/repo/canary" "$ROOT/repo/canary.off"
assert_eq "an unavailable channel still produces one linked row naming the unreadable path" \
    "| repo-skills | unavailable ($ROOT/repo/canary/VERSION) | — | $status_cell |" "$(linked_report "$UPDATE_CONSUMER")"
mv "$ROOT/repo/canary.off" "$ROOT/repo/canary"
assert_eq "the linked receipt stays byte-identical across the checks" "0" \
    "$(cmp -s "$UPDATE_RECEIPT" "$SCRATCH/original-receipt.json"; echo $?)"
assert_eq "a copy install falls through to ordinary receipt discovery" "" "$(linked_report "$CP_LOG")"
# The same recipe under a link root whose name carries a pipe (repo#1445): the
# lookup stays literal, and the unavailable row escapes the path it shows so
# the report keeps its four columns.
PIPE_ROOT="$SCRATCH/host|canary"; new_root "$PIPE_ROOT"
host_install "$PIPE_ROOT" --channel canary
PIPE_CONSUMER="$SCRATCH/consumer-pipe-root"; new_target "$PIPE_CONSUMER"
link_install "$PIPE_CONSUMER" --link=canary --root "$PIPE_ROOT" -y
assert_eq "the linked receipt records the pipe-named link root literally" "$PIPE_ROOT" \
    "$(jq -r .link_root "$PIPE_CONSUMER/.repo/install-metadata.json")"
assert_eq "the active version is read through a link root whose name carries a pipe" \
    "| repo-skills | $VER | — | $status_cell |" "$(linked_report "$PIPE_CONSUMER")"
chmod u+w "$PIPE_ROOT/repo/canary/"
mv "$PIPE_ROOT/repo/canary/VERSION" "$SCRATCH/pipe-VERSION.off"
assert_eq "a missing channel VERSION under a pipe-named root prints one row with the path escaped" \
    "| repo-skills | unavailable ($SCRATCH/host\\|canary/repo/canary/VERSION) | — | $status_cell |" \
    "$(linked_report "$PIPE_CONSUMER")"
assert_eq "the installed command stays readable with only the channel VERSION missing" "0" \
    "$([[ -r "$PIPE_CONSUMER/.claude/commands/repo/update-tools.md" ]] && echo 0 || echo 1)"
mv "$SCRATCH/pipe-VERSION.off" "$PIPE_ROOT/repo/canary/VERSION"
chmod u-w "$PIPE_ROOT/repo/canary/"

# ---------------------------------------------------------------------------
echo ""
echo "-- L6: fail closed on a missing link root and on an old channel --"
L6_FAIL="$FAIL"

PRE_CMD="$(wired_cmd "$CA" PreToolUse Bash)"
START_CMD="$(wired_cmd "$CA" SessionStart startup)"
if [[ -n "$PRE_CMD" && -n "$START_CMD" ]]; then ok "the wired commands are present"; else no "the wired commands are present" "$(cat "$CA/.claude/settings.json")"; fi
assert_contains "the wired PreToolUse command names the channel's dispatcher" "$PRE_CMD" "$ROOT/repo/stable/hooks/dispatch.sh"
assert_contains "the wired SessionStart command names the channel's dispatcher" "$START_CMD" "$ROOT/repo/stable/hooks/dispatch.sh"
assert_not_contains "the wired command names no shipped hook file (PreToolUse)" "$PRE_CMD" "guard-destructive.sh"
assert_not_contains "the wired command names no shipped hook file (SessionStart)" "$START_CMD" "session-start-handoff.sh"
assert_not_contains "the wired command embeds no version" "$PRE_CMD$START_CMD" "$VER"

# With the root present the wired command reaches the guard.
DEC="$(jq -nc --arg c "$DENY_CMD" --arg w "$CA" '{tool_input:{command:$c}, cwd:$w}' | "${HOOK_ENV[@]}" CLAUDE_PROJECT_DIR="$CA" bash -c "$PRE_CMD" 2>/dev/null | jq -r '.hookSpecificOutput.permissionDecision // "allow"' 2>/dev/null)"
assert_eq "with the link root present, the wired PreToolUse command reaches the guard and denies" "deny" "$DEC"
# With the channel gone the same command BLOCKS (exit 2) and names the root and the fix.
mv "$ROOT/repo/stable" "$ROOT/repo/stable.off"
PRE_OUT="$(jq -nc --arg w "$CA" '{tool_input:{command:"ls"}, cwd:$w}' | bash -c "$PRE_CMD" 2>&1)"; PRE_RC=$?
assert_eq "with the channel missing, a guarded Bash call is blocked (exit 2)" "2" "$PRE_RC"
assert_contains "the block message names the link root" "$PRE_OUT" "$ROOT"
assert_contains "the block message names the --host command" "$PRE_OUT" "--host"
assert_contains "the block message names the wired channel" "$PRE_OUT" "--channel stable"
START_OUT="$(jq -nc --arg w "$CA" '{cwd:$w, source:"startup"}' | CLAUDE_PROJECT_DIR="$CA" bash -c "$START_CMD" 2>&1)"; START_RC=$?
assert_eq "with the channel missing, SessionStart blocks (exit 2)" "2" "$START_RC"
assert_contains "the SessionStart block names the link root" "$START_OUT" "$ROOT"
assert_contains "the SessionStart block names the wired channel" "$START_OUT" "--channel stable"
mv "$ROOT/repo/stable.off" "$ROOT/repo/stable"
# An unexecutable dispatcher blocks the same way.
chmod -x "$ROOT/repo/stable/hooks/dispatch.sh"
PRE_RC="$(jq -nc --arg w "$CA" '{tool_input:{command:"ls"}, cwd:$w}' | bash -c "$PRE_CMD" >/dev/null 2>&1; echo $?)"
chmod +x "$ROOT/repo/stable/hooks/dispatch.sh"
assert_eq "an unexecutable dispatcher blocks (exit 2)" "2" "$PRE_RC"
# dispatch.sh's own fail-closed path (missing guard) names the WIRED channel and
# its host payload, so the remediation it prints repairs the channel (not a new
# one named after the tool home).
GUARD_IN_CHAN="$ROOT/repo/stable/skills/repo/hooks/guard-destructive.sh"
chmod -x "$GUARD_IN_CHAN"
DF_OUT="$(echo '{}' | bash "$ROOT/repo/stable/hooks/dispatch.sh" PreToolUse 2>&1)"; DF_RC=$?
chmod +x "$GUARD_IN_CHAN"
assert_eq "dispatch.sh with an unexecutable guard exits 2" "2" "$DF_RC"
assert_contains "dispatch.sh names the wired channel" "$DF_OUT" "channel:     stable"
assert_contains "dispatch.sh names the channel's host payload" "$DF_OUT" "host payload: $ROOT/repo/stable"
assert_contains "dispatch.sh prints a remediation for the wired channel" "$DF_OUT" "--channel stable"

DF_CD_OK_RC="$(cd "$ROOT" && echo '{}' | CDPATH=. bash repo/stable/hooks/dispatch.sh PreToolUse >/dev/null 2>&1; echo $?)"
assert_eq "dispatch.sh invoked by relative path under CDPATH=. delegates normally (exit 0)" "0" "$DF_CD_OK_RC"
mkdir -p "$SCRATCH/dispatch-decoy/repo/stable/hooks"
DF_DECOY_RC="$(cd "$ROOT" && echo '{}' | CDPATH="$SCRATCH/dispatch-decoy" bash repo/stable/hooks/dispatch.sh PreToolUse >/dev/null 2>&1; echo $?)"
assert_eq "dispatch.sh invoked by relative path under decoy CDPATH delegates normally (exit 0)" "0" "$DF_DECOY_RC"
chmod -x "$GUARD_IN_CHAN"
DF_CD_OUT="$(cd "$ROOT" && echo '{}' | CDPATH=. bash repo/stable/hooks/dispatch.sh PreToolUse 2>&1)"; DF_CD_RC=$?
chmod +x "$GUARD_IN_CHAN"
assert_eq "dispatch.sh with an unexecutable guard under CDPATH=. exits 2" "2" "$DF_CD_RC"
assert_contains "dispatch.sh under CDPATH=. still names the wired channel" "$DF_CD_OUT" "channel:     stable"
assert_contains "dispatch.sh under CDPATH=. still names the host payload" "$DF_CD_OUT" "host payload: $ROOT/repo/stable"

# dispatch.sh itself fails closed on a bad invocation.
D_OUT="$(bash "$ROOT/repo/stable/hooks/dispatch.sh" 2>&1)"; D_RC=$?
assert_eq "dispatch.sh with no event exits 2" "2" "$D_RC"
assert_eq "dispatch.sh with no event names its usage" "usage: dispatch.sh <PreToolUse|SessionStart>" "$D_OUT"
assert_eq "dispatch.sh with an unknown event exits 2" "2" "$(echo '{}' | bash "$ROOT/repo/stable/hooks/dispatch.sh" Telepathy >/dev/null 2>&1; echo $?)"
# SessionStart compares the channel's VERSION with the consumer's min_version.
SRC_OLD="$SCRATCH/src-old"; new_source_copy "$SRC_OLD" "0.0.1"
HOME="$FAKE_HOME" bash "$SRC_OLD/install.sh" --host --root "$ROOT" >/dev/null 2>&1 </dev/null
assert_eq "an older version can be hosted alongside the current one" "0" "$?"
host_install "$ROOT" --activate 0.0.1 --channel stable
assert_eq "rollback test: stable is repointed to the older version" "versions/0.0.1" "$(readlink "$ROOT/repo/stable")"
START_OUT="$(jq -nc --arg w "$CA" '{cwd:$w, source:"startup"}' | CLAUDE_PROJECT_DIR="$CA" bash -c "$START_CMD" 2>&1)"; START_RC=$?
assert_eq "the wired SessionStart command blocks (exit 2) when the channel is older than min_version" "2" "$START_RC"
assert_contains "the SessionStart block names the channel's version" "$START_OUT" "0.0.1"
assert_contains "the SessionStart block names the consumer's min_version" "$START_OUT" "$VER"
assert_contains "the SessionStart block names the link root" "$START_OUT" "$ROOT"
assert_contains "the SessionStart block names the --host command" "$START_OUT" "--host"
assert_contains "the min_version block names the wired channel" "$START_OUT" "--channel stable"
# ...while PreToolUse is not version-gated: the guard still runs on an old channel.
assert_eq "on an old channel the guard itself still denies (only SessionStart is version-gated)" "deny" \
    "$(jq -nc --arg c "$DENY_CMD" --arg w "$CA" '{tool_input:{command:$c}, cwd:$w}' | "${HOOK_ENV[@]}" CLAUDE_PROJECT_DIR="$CA" bash -c "$PRE_CMD" 2>/dev/null | jq -r '.hookSpecificOutput.permissionDecision // "allow"' 2>/dev/null)"
host_install "$ROOT" --activate "$VER" --channel stable
assert_eq "with the channel back at min_version, SessionStart succeeds (exit 0)" "0" \
    "$(jq -nc --arg w "$CA" '{cwd:$w, source:"startup"}' | CLAUDE_PROJECT_DIR="$CA" bash -c "$START_CMD" >/dev/null 2>&1; echo $?)"
# A consumer with no min_version on record is not gated (a bare linked repo).
NOFLOOR="$SCRATCH/consumer-nofloor"; new_target "$NOFLOOR"
link_install "$NOFLOOR" --link --root "$ROOT" -y >/dev/null 2>&1
jq 'del(.min_version)' "$NOFLOOR/.repo/install-metadata.json" >"$NOFLOOR/.repo/install-metadata.json.tmp" && mv "$NOFLOOR/.repo/install-metadata.json.tmp" "$NOFLOOR/.repo/install-metadata.json"
host_install "$ROOT" --activate 0.0.1 --channel stable
assert_eq "a consumer without min_version is not gated on an old channel" "0" \
    "$(jq -nc --arg w "$NOFLOOR" '{cwd:$w, source:"startup"}' | CLAUDE_PROJECT_DIR="$NOFLOOR" bash -c "$(wired_cmd "$NOFLOOR" SessionStart startup)" >/dev/null 2>&1; echo $?)"
host_install "$ROOT" --activate "$VER" --channel stable

# --no-guard: persisted, honored on a plain re-link, SessionStart still wired.
CG="$SCRATCH/consumer-noguard"; new_target "$CG"
preview_link "$CG" --no-guard
assert_eq "the --no-guard preview names the SessionStart dispatchers only (repo#1642)" "startup resume" "$PREVIEWED"
assert_eq "...and writes nothing" "no" "$PREVIEW_WROTE"
link_install "$CG" --link --root "$ROOT" -y --no-guard
assert_eq "--link --no-guard exits 0" "0" "$LINK_RC"
assert_eq "--no-guard wires no PreToolUse dispatcher" "" "$(wired_cmd "$CG" PreToolUse Bash)"
assert_eq "--no-guard is persisted in the linked metadata" "disabled" "$(jq -r .guardHook "$CG/.repo/install-metadata.json" 2>/dev/null)"
assert_eq "the SessionStart dispatcher is still wired under --no-guard" "2" "$(wired_count "$CG" "dispatch.sh")"
assert_eq "...exactly the dispatchers the preview named" "$PREVIEWED" "$(installed_dispatchers "$CG" "$ROOT/repo/stable/hooks/dispatch.sh")"
preview_link "$CG"
assert_eq "a plain re-link preview honors the saved opt-out" "startup resume" "$PREVIEWED"
assert_contains "...and names where it is saved" "$LINK_OUT" "guard policy: disabled via saved in .repo/install-metadata.json"
assert_contains "...for Antigravity too" "$LINK_OUT" ".agents/hooks.json (merge repo-skills-handoff; drop repo-skills-guard; idempotent)"
assert_eq "...and writes nothing" "no" "$PREVIEW_WROTE"
link_install "$CG" --link --root "$ROOT" -y
assert_eq "a plain re-link keeps the saved opt-out" "disabled" "$(jq -r .guardHook "$CG/.repo/install-metadata.json" 2>/dev/null)"
assert_contains "a plain re-link reports the saved policy from .repo/install-metadata.json" "$LINK_OUT" "saved in .repo/install-metadata.json"
assert_eq "...and still wires no PreToolUse dispatcher" "" "$(wired_cmd "$CG" PreToolUse Bash)"
# Coexistence: another guard already wired under Bash -> the dispatcher is not
# doubled up for PreToolUse, and SessionStart is still wired.
CO="$SCRATCH/consumer-coexist"; new_target "$CO"
mkdir -p "$CO/.claude"
jq -n '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:"${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh"}]}]}}' >"$CO/.claude/settings.json"
preview_link "$CO"
assert_eq "the preview beside another tool's guard names no PreToolUse dispatcher (repo#1642)" "startup resume" "$PREVIEWED"
assert_contains "...and says the other guard keeps the matcher" "$LINK_OUT" "another destructive-command guard is already wired; no linked dispatcher added"
assert_contains "...and applies that decision to the Antigravity guard" "$LINK_OUT" ".agents/hooks.json (merge repo-skills-handoff; drop repo-skills-guard; idempotent)"
assert_eq "...and writes nothing" "no" "$PREVIEW_WROTE"
link_install "$CO" --link --root "$ROOT" -y
assert_eq "--link over a consumer with another guard wired exits 0" "0" "$LINK_RC"
assert_eq "the run wires exactly the dispatchers the preview named" "$PREVIEWED" "$(installed_dispatchers "$CO" "$ROOT/repo/stable/hooks/dispatch.sh")"
assert_eq "...and leaves Antigravity without a guard entry, as previewed" "repo-skills-handoff" "$(jq -r 'keys | join(" ")' "$CO/.agents/hooks.json" 2>/dev/null)"
assert_contains "--link says it defers to the other guard" "$LINK_OUT" "deferring to it"
assert_eq "no linked PreToolUse dispatcher is added beside another tool's guard" "" "$(wired_cmd "$CO" PreToolUse Bash)"
assert_eq "the other guard's entry is kept" '${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh' "$(jq -r '.hooks.PreToolUse[] | select(.matcher=="Bash") | .hooks[0].command' "$CO/.claude/settings.json")"
assert_eq "the SessionStart dispatcher is still wired" "2" "$(wired_count "$CO" "dispatch.sh")"
# Reconcile a working install on channel and policy changes. A third-party
# command can mention the dispatcher as data without being owned by it.
REWIRE="$SCRATCH/consumer-rewire"; new_target "$REWIRE"
link_install "$REWIRE" --link --root "$ROOT" -y
settings="$REWIRE/.claude/settings.json"
foreign_cmd="echo $ROOT/repo/stable/hooks/dispatch.sh"
jq --arg cmd "$foreign_cmd" '.hooks.PreToolUse[0].hooks += [{type:"command",command:$cmd}]' "$settings" >"$settings.tmp"
mv "$settings.tmp" "$settings"
preview_link "$REWIRE" --channel canary
assert_eq "the preview of a channel change names all three dispatchers and writes nothing (repo#1642)" "Bash startup resume/no" "$PREVIEWED/$PREVIEW_WROTE"
link_install "$REWIRE" --link=canary --root "$ROOT" -y
assert_eq "all three matchers move to canary" "3" "$(wired_count "$REWIRE" '/canary/hooks/dispatch.sh')"
assert_eq "...the dispatchers the preview named" "$PREVIEWED" "$(installed_dispatchers "$REWIRE" "$ROOT/repo/canary/hooks/dispatch.sh")"
assert_eq "only the third-party reference to stable survives" "1" "$(wired_count "$REWIRE" '/stable/hooks/dispatch.sh')"
preview_link "$REWIRE" --channel canary --no-guard
assert_eq "the preview of an opt-out on a working link drops the Bash dispatcher and writes nothing" "startup resume/no" "$PREVIEWED/$PREVIEW_WROTE"
link_install "$REWIRE" --link=canary --root "$ROOT" --no-guard -y
assert_eq "disabling an existing guard removes only the managed Bash hook" "$foreign_cmd" "$(wired_cmd "$REWIRE" PreToolUse Bash)"
assert_eq "...leaving the dispatchers the preview named" "$PREVIEWED" "$(installed_dispatchers "$REWIRE" "$ROOT/repo/canary/hooks/dispatch.sh")"
assert_eq "both SessionStart hooks stay on canary" "2" "$(wired_count "$REWIRE" '/canary/hooks/dispatch.sh')"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$REWIRE" >/dev/null
assert_eq "uninstall preserves the foreign command and removes both channels' wiring" "$foreign_cmd" "$(jq -r '.hooks[][] | .hooks[].command' "$settings")"

QUOTED_ROOT="$SCRATCH/Team \"A\" and O'Brien"
new_root "$QUOTED_ROOT"
host_install "$QUOTED_ROOT" --channel stable
QUOTED_CONSUMER="$SCRATCH/quoted-consumer"; new_target "$QUOTED_CONSUMER"
chmod 0555 "$QUOTED_ROOT"
link_install "$QUOTED_CONSUMER" --link --root "$QUOTED_ROOT" -y
chmod 0755 "$QUOTED_ROOT"
assert_eq "a consumer links to a read-only host root" "0" "$LINK_RC"
assert_eq "metadata round-trips quotes in the link root" "$QUOTED_ROOT" "$(jq -r .link_root "$QUOTED_CONSUMER/.repo/install-metadata.json")"
quoted_cmd="$(wired_cmd "$QUOTED_CONSUMER" PreToolUse Bash)"
printf '%s\\n' '{}' | sh -c "$quoted_cmd" >/dev/null 2>&1
assert_eq "the generated shell command executes from a quoted path" "0" "$?"
mv "$QUOTED_ROOT/repo/stable" "$QUOTED_ROOT/repo/offline"
quoted_msg="$(sh -c "$quoted_cmd" </dev/null 2>&1)"
assert_eq "the quoted dispatcher still fails closed when offline" "2" "$?"
printf -v expected_repair 'install.sh --host --root %q --channel stable' "$QUOTED_ROOT"
assert_contains "the repair command quotes the path as a shell argument" "$quoted_msg" "$expected_repair"

[[ "$FAIL" -eq "$L6_FAIL" ]] && L6=yes

# ---------------------------------------------------------------------------
# /repo:handoff's step-0 preflight against the wiring install.sh --link writes
# (repo#1417). The published 1b, 2a, 2b, 2L and 3L are lifted from
# commands/repo/handoff.md, so this runs what an operator's agent reads.
echo ""
echo "-- /repo:handoff step-0 preflight on installer-produced linked wiring (repo#1417) --"
HANDOFF_MD="$REPO_ROOT/commands/repo/handoff.md"
# shellcheck source=lib/handoff-preflight.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/handoff-preflight.sh"
PF_1B="$(handoff_lift_1b "$HANDOFF_MD")"; PF_2A="$(handoff_lift_2a "$HANDOFF_MD")"; PF_2B="$(handoff_lift_2b "$HANDOFF_MD")"
PF_2L="$(handoff_lift_2l "$HANDOFF_MD")"; PF_3L="$(handoff_lift_3l "$HANDOFF_MD")"
if [[ -n "$PF_1B" && -n "$PF_2A" && -n "$PF_2B" && -n "$PF_2L" && -n "$PF_3L" ]]; then
    ok "the published 1b, 2a, 2b, 2L and 3L are all extractable from handoff.md"
else
    no "the published 1b, 2a, 2b, 2L and 3L are all extractable from handoff.md" "1b:${#PF_1B} 2a:${#PF_2A} 2b:${#PF_2B} 2L:${#PF_2L} 3L:${#PF_3L}"
fi
TAB=$'\t'
pf_mode() { (cd "$1" && bash -c "$PF_1B"$'\n''printf "%s\t%s\n" "$LINKED" "$D"'); }
pf_2l() { jq -e -r --arg d "$1" --arg re 'session-start-handoff\.sh' "$PF_2L" "$2/.claude/settings.json"; }  # <dispatch-path> <consumer>
pf_3l() { D="$1" bash -c "$PF_3L"; }
pf_copy() { jq -e --arg c '${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/session-start-handoff.sh' --arg abs "$1/.claude/skills/repo/hooks/session-start-handoff.sh" "$2" "$1/.claude/settings.json"; }  # <consumer> <2a|2b program>
pf_foreign_ok() { local p="${2//\$\{CLAUDE_PROJECT_DIR\}/$1}"; p="${p//\"/}"; test -x "$p"; }  # the check-3 rule for a foreign command
pf_ss_count() {  # <consumer> <needle> — SessionStart commands mentioning <needle> (the PreToolUse dispatcher is not one)
    jq --arg n "$2" '[.hooks.SessionStart[]? | .hooks[]? | .command // "" | select(contains($n))] | length' "$1/.claude/settings.json"
}

if [[ -n "$PF_1B" && -n "$PF_2A" && -n "$PF_2B" && -n "$PF_2L" && -n "$PF_3L" ]]; then
    DS="$ROOT/repo/stable/hooks/dispatch.sh"
    assert_eq "1b recognises an installer-produced linked consumer and derives the dispatcher path" "true${TAB}$DS" "$(pf_mode "$CA")"
    out="$(pf_2l "$DS" "$CA")"; rc=$?
    assert_eq "2L accepts the dispatcher install.sh --link wired, on both matchers" "0" "$rc"
    assert_eq "2L lists the managed dispatcher for startup and resume" "startup${TAB}managed${TAB}$DS
resume${TAB}managed${TAB}$DS
true" "$out"
    pf_copy "$CA" "$PF_2A" >/dev/null 2>&1
    assert_eq "the reported defect: the copy-mode 2a is false on that same healthy install" "1" "$?"
    pf_copy "$CA" "$PF_2B" >/dev/null 2>&1
    assert_eq "the reported defect: the copy-mode 2b is false on that same healthy install" "1" "$?"
    pf_3l "$DS"
    assert_eq "3L passes on a healthy channel: dispatcher and handoff script executable" "0" "$?"
    chmod -x "$ROOT/repo/stable/skills/repo/hooks/session-start-handoff.sh"
    pf_3l "$DS"
    assert_eq "3L blocks when the handoff script the dispatcher delegates to is not executable" "1" "$?"
    pf_2l "$DS" "$CA" >/dev/null 2>&1
    assert_eq "...while the wiring check still passes: the failure is the payload, not the consumer" "0" "$?"
    chmod +x "$ROOT/repo/stable/skills/repo/hooks/session-start-handoff.sh"
    chmod -x "$ROOT/repo/stable/hooks/dispatch.sh"
    pf_3l "$DS"
    assert_eq "3L blocks when the dispatcher is not executable" "1" "$?"
    chmod +x "$ROOT/repo/stable/hooks/dispatch.sh"
    mv "$ROOT/repo/stable" "$ROOT/repo/stable.off"
    pf_3l "$DS"
    assert_eq "3L blocks when the channel is missing from the link root" "1" "$?"
    pf_2l "$DS" "$CA" >/dev/null 2>&1
    assert_eq "...and the wiring check alone would have passed: step 0 needs 3L" "0" "$?"
    START_OUT="$(jq -nc --arg w "$CA" '{cwd:$w, source:"startup"}' | CLAUDE_PROJECT_DIR="$CA" bash -c "$(wired_cmd "$CA" SessionStart startup)" 2>&1)"; START_RC=$?
    printf -v pf_repair 'install.sh --host --root %q --channel stable' "$ROOT"
    assert_eq "with the channel missing, the wired command itself still fails closed (exit 2)" "2" "$START_RC"
    assert_contains "its message names the link root the preflight reads from the receipt" "$START_OUT" "$(jq -r .link_root "$CA/.repo/install-metadata.json")"
    assert_contains "its message carries the host repair the linked table names" "$START_OUT" "$pf_repair"
    mv "$ROOT/repo/stable.off" "$ROOT/repo/stable"
    pf_3l "$DS"
    assert_eq "fixture restored: 3L passes again" "0" "$?"

    # The quoted-root fixture L6 left linked: its installer-produced SessionStart
    # command carries the shell-quoted root, and 1b and 2L read both from the receipt.
    QUOTED_D="$(jq -r '.link_root + "/repo/" + .channel + "/hooks/dispatch.sh"' "$QUOTED_CONSUMER/.repo/install-metadata.json")"
    assert_eq "1b derives the dispatcher under a link root that needs shell quoting" "true${TAB}$QUOTED_D" "$(pf_mode "$QUOTED_CONSUMER")"
    pf_2l "$QUOTED_D" "$QUOTED_CONSUMER" >/dev/null 2>&1
    assert_eq "2L accepts the installer-produced SessionStart command under a shell-quoted root" "0" "$?"
    pf_3l "$QUOTED_D"
    assert_eq "3L blocks there: L6 left that fixture's channel offline, so its dispatcher is missing" "1" "$?"

    # A custom channel: the receipt's channel decides which dispatcher is a reader.
    PF_CANARY="$SCRATCH/consumer-preflight-canary"; new_target "$PF_CANARY"
    link_install "$PF_CANARY" --link=canary --root "$ROOT" -y
    assert_eq "--link=canary for the preflight fixture exits 0" "0" "$LINK_RC"
    DC="$ROOT/repo/canary/hooks/dispatch.sh"
    assert_eq "1b derives the canary dispatcher from the receipt" "true${TAB}$DC" "$(pf_mode "$PF_CANARY")"
    pf_2l "$DC" "$PF_CANARY" >/dev/null 2>&1
    assert_eq "2L accepts the canary dispatcher" "0" "$?"
    pf_2l "$DS" "$PF_CANARY" >/dev/null 2>&1
    assert_eq "2L rejects the stable dispatcher for a consumer recorded on canary" "1" "$?"

    # Partial wiring is rejected, and the documented re-link repairs it.
    PF_PARTIAL="$SCRATCH/consumer-preflight-partial"; new_target "$PF_PARTIAL"
    link_install "$PF_PARTIAL" --link --root "$ROOT" -y
    jq 'del(.hooks.SessionStart[] | select(.matcher == "resume"))' "$PF_PARTIAL/.claude/settings.json" >"$PF_PARTIAL/.claude/settings.json.tmp"
    mv "$PF_PARTIAL/.claude/settings.json.tmp" "$PF_PARTIAL/.claude/settings.json"
    out="$(pf_2l "$DS" "$PF_PARTIAL")"; rc=$?
    assert_eq "2L rejects a linked consumer whose resume dispatcher was removed" "1" "$rc"
    assert_eq "...naming the matcher that still has a reader" "startup${TAB}managed${TAB}$DS
false" "$out"
    pf_relink="$(jq -r '"install.sh --link --root " + .link_root + " --channel " + .channel' "$PF_PARTIAL/.repo/install-metadata.json")"
    link_install "$PF_PARTIAL" --link --root "$ROOT" --channel stable -y
    assert_eq "the documented re-link (--link --root <root> --channel <channel>) exits 0" "0" "$LINK_RC"
    assert_contains "the receipt's values spell the re-link the table documents" "install.sh --link --root $ROOT --channel stable" "$pf_relink"
    pf_2l "$DS" "$PF_PARTIAL" >/dev/null 2>&1
    assert_eq "...and 2L passes after it" "0" "$?"

    # Coexistence per event: the installer defers to a foreign handoff hook under
    # one matcher and wires the dispatcher under the other; both must be readers.
    PF_MIX="$SCRATCH/consumer-preflight-mixed"; new_target "$PF_MIX"
    mkdir -p "$PF_MIX/.claude/hooks"
    printf '#!/bin/sh\nexit 0\n' >"$PF_MIX/.claude/hooks/session-start-handoff.sh"; chmod +x "$PF_MIX/.claude/hooks/session-start-handoff.sh"
    PF_FOREIGN='"${CLAUDE_PROJECT_DIR}/.claude/hooks/session-start-handoff.sh"'
    jq -n --arg c "$PF_FOREIGN" '{hooks:{SessionStart:[{matcher:"startup",hooks:[{type:"command",command:$c}]}]}}' >"$PF_MIX/.claude/settings.json"
    preview_link "$PF_MIX"
    assert_eq "the preview leaves startup to the foreign handoff hook (repo#1642)" "Bash resume" "$PREVIEWED"
    assert_contains "...and says so" "$LINK_OUT" "(SessionStart→startup: another session-start handoff hook is already wired; no linked dispatcher added)"
    assert_eq "...and writes nothing" "no" "$PREVIEW_WROTE"
    link_install "$PF_MIX" --link --root "$ROOT" -y
    assert_eq "--link over a consumer with a foreign handoff hook on one matcher exits 0" "0" "$LINK_RC"
    assert_eq "the run wires exactly the dispatchers the preview named" "$PREVIEWED" "$(installed_dispatchers "$PF_MIX" "$DS")"
    out="$(pf_2l "$DS" "$PF_MIX")"; rc=$?
    assert_eq "2L passes on the installer-supported mix of a foreign hook and a dispatcher" "0" "$rc"
    assert_eq "2L names the reader each matcher actually uses" "startup${TAB}foreign${TAB}$PF_FOREIGN
resume${TAB}managed${TAB}$DS
true" "$out"
    assert_eq "the installer wired the dispatcher only under the matcher the foreign hook left free" "1" "$(pf_ss_count "$PF_MIX" "dispatch.sh")"
    pf_3l "$DS"
    assert_eq "3L: the managed half of the mix is executable" "0" "$?"
    pf_foreign_ok "$PF_MIX" "$PF_FOREIGN"
    assert_eq "3L: the foreign half of the mix is executable" "0" "$?"
    chmod -x "$PF_MIX/.claude/hooks/session-start-handoff.sh"
    pf_foreign_ok "$PF_MIX" "$PF_FOREIGN"
    assert_eq "3L: the mix fails when the foreign reader is not executable, dispatcher or not" "1" "$?"
    chmod +x "$PF_MIX/.claude/hooks/session-start-handoff.sh"

    # A foreign hook under a pattern covering both matchers: no dispatcher at all.
    PF_ALL="$SCRATCH/consumer-preflight-foreign-both"; new_target "$PF_ALL"
    mkdir -p "$PF_ALL/.claude/hooks"
    printf '#!/bin/sh\nexit 0\n' >"$PF_ALL/.claude/hooks/session-start-handoff.sh"; chmod +x "$PF_ALL/.claude/hooks/session-start-handoff.sh"
    jq -n --arg c "$PF_FOREIGN" '{hooks:{SessionStart:[{matcher:"startup|resume",hooks:[{type:"command",command:$c}]}]}}' >"$PF_ALL/.claude/settings.json"
    preview_link "$PF_ALL"
    assert_eq "the preview leaves both events to a foreign hook under startup|resume (repo#1642)" "Bash" "$PREVIEWED"
    assert_not_contains "...and promises no SessionStart dispatcher" "$LINK_OUT" "merge SessionStart"
    assert_eq "...and writes nothing" "no" "$PREVIEW_WROTE"
    link_install "$PF_ALL" --link --root "$ROOT" -y
    assert_eq "a foreign hook under startup|resume takes both events: no SessionStart dispatcher is wired" "0" "$(pf_ss_count "$PF_ALL" "dispatch.sh")"
    assert_eq "the run wires exactly the dispatcher the preview named" "$PREVIEWED" "$(installed_dispatchers "$PF_ALL" "$DS")"
    out="$(pf_2l "$DS" "$PF_ALL")"; rc=$?
    assert_eq "2L passes with the foreign reader covering both matchers, by the installer's pattern rule" "0" "$rc"
    assert_eq "2L lists it for each matcher" "startup${TAB}foreign${TAB}$PF_FOREIGN
resume${TAB}foreign${TAB}$PF_FOREIGN
true" "$out"

    # A foreign hook under an unrelated matcher leaves both events to the dispatcher.
    PF_CLEAR="$SCRATCH/consumer-preflight-foreign-clear"; new_target "$PF_CLEAR"
    mkdir -p "$PF_CLEAR/.claude/hooks"
    printf '#!/bin/sh\nexit 0\n' >"$PF_CLEAR/.claude/hooks/session-start-handoff.sh"; chmod +x "$PF_CLEAR/.claude/hooks/session-start-handoff.sh"
    jq -n --arg c "$PF_FOREIGN" '{hooks:{SessionStart:[{matcher:"clear",hooks:[{type:"command",command:$c}]}]}}' >"$PF_CLEAR/.claude/settings.json"
    link_install "$PF_CLEAR" --link --root "$ROOT" -y
    out="$(pf_2l "$DS" "$PF_CLEAR")"; rc=$?
    assert_eq "a foreign hook under clear only: the dispatcher is wired for both events and 2L passes" "0" "$rc"
    assert_eq "2L lists the dispatcher, not the clear hook, as each event's reader" "startup${TAB}managed${TAB}$DS
resume${TAB}managed${TAB}$DS
true" "$out"

    # The same preflight reaches the Codex surface: the generated repo-handoff
    # skill is rendered from handoff.md.
    PF_SKILL="$CA/.agents/skills/repo/repo-handoff/SKILL.md"   # a per-verb skill sits below the linked Codex parent
    if [[ -f "$PF_SKILL" ]]; then
        ok "the linked consumer carries a generated repo-handoff skill"
        PF_SKILL_BODY="$(cat "$PF_SKILL")"
        assert_contains "the generated skill carries the 1b mode block" "$PF_SKILL_BODY" "LINKED=false D=''"
        assert_contains "the generated skill carries the 2L managed predicate" "$PF_SKILL_BODY" 'def managed($d):'
        assert_contains "the generated skill carries the 2L SessionStart event requirement" "$PF_SKILL_BODY" 'exec \"$d\" SessionStart; else '
        assert_contains "the generated skill carries the 3L executability line" "$PF_SKILL_BODY" 'test -x "$D" && test -x "$(dirname "$(dirname "$D")")/skills/repo/hooks/session-start-handoff.sh"'
        assert_contains "the generated skill carries the linked repair table's host command" "$PF_SKILL_BODY" 'install.sh --host --root <link_root> --channel <channel>'
    else
        no "the linked consumer carries a generated repo-handoff skill" "missing $PF_SKILL"
    fi
else
    skip "the published preflight checks against installer-produced wiring" "1b/2a/2b/2L/3L not all extractable from handoff.md"
fi

# A linked consumer whose .repo/ metadata is absent (links committed, .repo/ not
# — every fresh clone of such a repo) is still linked: a copy install must not
# write through the links into the shared tree, and uninstall must unwire the
# dispatcher it can no longer read from the metadata.
echo ""
echo "-- linked consumer with no metadata --"
NM_FP_BEFORE="$(tree_fingerprint "$ROOT")"
NM1="$SCRATCH/consumer-nometa-copy"; new_target "$NM1"
link_install "$NM1" --link --root "$ROOT" -y
rm -f "$NM1/.repo/install-metadata.json"
copy_install "$NM1"
assert_eq "a copy install over a linked consumer without metadata leaves the link root byte-identical" "$NM_FP_BEFORE" "$(tree_fingerprint "$ROOT")"
assert_eq "...and the consumer is switched to copy mode (no skills link left)" "0" "$([[ ! -L "$NM1/.claude/skills/repo" && -f "$NM1/.claude/skills/repo/SKILL.md" ]] && echo 0 || echo 1)"
assert_eq "...and no linked dispatcher entry is left wired" "0" "$(wired_count "$NM1" "$ROOT/repo/stable/hooks/dispatch.sh" || true)"
NM2="$SCRATCH/consumer-nometa-uninstall"; new_target "$NM2"
link_install "$NM2" --link --root "$ROOT" -y
rm -f "$NM2/.repo/install-metadata.json"
(cd "$NM2" && HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$NM2" >/dev/null 2>&1 </dev/null)
assert_eq "uninstall without metadata removes the links" "0" "$([[ ! -L "$NM2/.claude/skills/repo" ]] && echo 0 || echo 1)"
assert_eq "uninstall without metadata leaves no dispatcher entry wired" "0" "$(wired_count "$NM2" "dispatch.sh" || true)"
assert_eq "uninstall without metadata leaves the link root byte-identical" "$NM_FP_BEFORE" "$(tree_fingerprint "$ROOT")"

# ---------------------------------------------------------------------------
echo ""
echo "-- L7 & L8: resync, uninstall and mode switching leave no mix; what stays in the consumer --"
L7_FAIL="$FAIL"

# Adding a shipped command or reference guide upstream needs no consumer change.
CL7="$SCRATCH/consumer-l7"; new_target "$CL7"
link_install "$CL7" --link --root "$ROOT" -y
(cd "$CL7" && git add -A >/dev/null 2>&1 && git commit -qm "linked" >/dev/null 2>&1)
SRC3="$SCRATCH/src-three"; new_source_copy "$SRC3" "9.9.8"
printf 'A guide added after linking.\n' >"$SRC3/skills/repo/references/new-guide.md"
printf -- '---\nname: "zzz-new"\ndescription: "A command added after the consumer was linked"\ndomain: repo\ntype: command\n---\n\n# /repo:zzz-new\n' >"$SRC3/commands/repo/zzz-new.md"
HOME="$FAKE_HOME" bash "$SRC3/install.sh" --host --root "$ROOT" >/dev/null 2>&1 </dev/null
assert_eq "a new release with an added command hosts cleanly" "0" "$?"
host_install "$ROOT" --activate 9.9.8 --channel stable
assert_eq "the new release is activated" "0" "$HOST_RC"
assert_eq "the linked consumer sees the new command through the link" "0" "$([[ -f "$CL7/.claude/commands/repo/zzz-new.md" ]] && echo 0 || echo 1)"
assert_eq "the linked consumer sees the new per-verb Codex skill through the link" "0" "$([[ -f "$CL7/.agents/skills/repo/repo-zzz-new/SKILL.md" ]] && echo 0 || echo 1)"
for surface in .claude/skills/repo .agents/skills/repo; do
    if cmp -s "$SRC3/skills/repo/references/new-guide.md" "$CL7/$surface/references/new-guide.md"; then
        ok "advancing the channel delivers the new guide through $surface"
    else
        no "advancing the channel delivers the new guide through $surface"
    fi
done
assert_eq "re-pointing the channel leaves the committed consumer with no diff" "" "$(git -C "$CL7" status --porcelain)"
assert_eq "...and no unstaged diff" "" "$(git -C "$CL7" diff)"
host_install "$ROOT" --activate "$VER" --channel stable
assert_eq "rolling the channel back leaves the committed consumer with no diff either" "" "$(git -C "$CL7" status --porcelain)"

# resync-installed.sh, reached through the link, writes nothing.
RS="$CL7/.claude/skills/repo/scripts/resync-installed.sh"
FP_BEFORE="$(tree_fingerprint "$CL7/.repo")"$'\n'"$(tree_fingerprint "$ROOT")"
RS_OUT="$(cd "$CL7" && bash "$RS" 2>&1)"; RS_RC=$?
assert_eq "the linked resync exits 0 when layout_version matches" "0" "$RS_RC"
assert_contains "the linked resync says there is nothing to refresh" "$RS_OUT" "linked: nothing to refresh"
RS_OUT="$(cd "$CL7" && bash "$RS" --dry-run 2>&1)"; RS_RC=$?
assert_eq "the linked resync --dry-run exits 0 on a match" "0" "$RS_RC"
assert_eq "the linked resync writes nothing (consumer .repo and link root byte-identical)" "$FP_BEFORE" \
    "$(tree_fingerprint "$CL7/.repo")"$'\n'"$(tree_fingerprint "$ROOT")"
jq '.layout_version = 99' "$CL7/.repo/install-metadata.json" >"$CL7/.repo/install-metadata.json.tmp" \
    && mv "$CL7/.repo/install-metadata.json.tmp" "$CL7/.repo/install-metadata.json"
RS_OUT="$(cd "$CL7" && bash "$RS" 2>&1)"; RS_RC=$?
assert_eq "the linked resync exits 2 on a layout_version mismatch" "2" "$RS_RC"
assert_contains "the mismatch names the consumer's layout_version" "$RS_OUT" "99"
assert_contains "the mismatch names install.sh --link as the repair" "$RS_OUT" "--link"
jq '.layout_version = 1' "$CL7/.repo/install-metadata.json" >"$CL7/.repo/install-metadata.json.tmp" \
    && mv "$CL7/.repo/install-metadata.json.tmp" "$CL7/.repo/install-metadata.json"
mv "$ROOT/repo/stable" "$ROOT/repo/stable.off"
# With the channel gone the copy reached through the link is gone too, so this
# case runs the script from the source, pointed at the consumer.
RS_OUT="$(bash "$RESYNC" --target "$CL7" 2>&1)"; RS_RC=$?
assert_eq "the linked resync exits 1 when the channel is missing" "1" "$RS_RC"
assert_contains "the missing-channel message names the link root" "$RS_OUT" "$ROOT"
assert_contains "the missing-channel message names the --host command" "$RS_OUT" "--host"
mv "$ROOT/repo/stable.off" "$ROOT/repo/stable"
assert_eq "after all of that the link root is still byte-identical" "$FP_BEFORE" "$(tree_fingerprint "$CL7/.repo")"$'\n'"$(tree_fingerprint "$ROOT")"

# Copy-mode resync never writes through a symlinked parent into a link root.
SY_TGT="$SCRATCH/sy-target"; new_target "$SY_TGT"
copy_install "$SY_TGT" -y
SY_OUTSIDE="$SCRATCH/sy-outside"; mkdir -p "$SY_OUTSIDE"
rm -rf "$SY_TGT/.claude/commands/repo"
ln -s "$SY_OUTSIDE" "$SY_TGT/.claude/commands/repo"
printf 'stale copy\n' >"$SY_OUTSIDE/help.md"
SY_OUT="$(cd "$SY_TGT" && bash "$SY_TGT/.claude/skills/repo/scripts/resync-installed.sh" --source "$REPO_ROOT" 2>&1)"
assert_contains "the copy-mode resync names the symlinked parent it skipped" "$SY_OUT" "symlinked parent"
assert_eq "the copy-mode resync does not write through a symlinked parent" "stale copy" "$(cat "$SY_OUTSIDE/help.md")"
SY_DRY="$(cd "$SY_TGT" && bash "$SY_TGT/.claude/skills/repo/scripts/resync-installed.sh" --source "$REPO_ROOT" --dry-run 2>&1)"
assert_contains "the dry run reports the symlinked parent as skipped" "$SY_DRY" "symlinked parent"
assert_not_contains "the dry run does not report the symlinked parent as drift" "$SY_DRY" "would sync .claude/commands/repo/help.md"
# A --dev per-file symlink is still reported as before, not as a symlinked parent.
rm -f "$SY_TGT/.claude/skills/repo/SKILL.md"
ln -s "$REPO_ROOT/skills/repo/SKILL.md" "$SY_TGT/.claude/skills/repo/SKILL.md"
SY_DEV="$(cd "$SY_TGT" && bash "$SY_TGT/.claude/skills/repo/scripts/resync-installed.sh" --source "$REPO_ROOT" 2>&1)"
assert_contains "a --dev per-file symlink is still skipped as a dev link" "$SY_DEV" ".claude/skills/repo/SKILL.md  (symlinked (dev-mode install))"
assert_not_contains "...and not as a symlinked parent" "$SY_DEV" "symlinked parent (.claude/skills"

# Nor does it read OWNERSHIP through one (repo#1692). Checkout B links its
# .agents/skills at checkout A's. A's marker is then not B's permission to drop
# a stale skill, stamp metadata or uninstall anything there. The resync and the
# uninstaller both ask lib/codex-skill.sh, and so does an updater installed from
# an older release: it sources that file from the clone.
PAIR_A="$SCRATCH/pair-a"; PAIR_B="$SCRATCH/pair-b"
new_target "$PAIR_A"; new_target "$PAIR_B"
copy_install "$PAIR_A" --skills=tidy
copy_install "$PAIR_B" --no-codex --skills=help
printf '\nLocal edit\n' >>"$PAIR_A/.agents/skills/repo-tidy/SKILL.md"
mkdir -p "$PAIR_B/.agents"
ln -s "$PAIR_A/.agents/skills" "$PAIR_B/.agents/skills"
# A third checkout links the router and one command directory, not a parent.
PAIR_D="$SCRATCH/pair-d"; mkdir -p "$PAIR_D/.agents/skills"
ln -s "$PAIR_A/.agents/skills/repo" "$PAIR_D/.agents/skills/repo"
ln -s "$PAIR_A/.agents/skills/repo-tidy" "$PAIR_D/.agents/skills/repo-tidy"
if [[ -f "$PAIR_A/.agents/hooks.json" && -f "$PAIR_A/.agents/skills/repo/install-metadata.json" ]]; then
    ok "fixture: the owning checkout has Codex skills, metadata and .agents/hooks.json"
else
    no "fixture: the owning checkout has Codex skills, metadata and .agents/hooks.json" "$(ls -A "$PAIR_A/.agents" 2>&1)"
fi
PAIR_A_FP="$(tree_fingerprint "$PAIR_A/.agents")"
pair_predicate() (  # the shared check, asked the ways its callers ask it
    source "$REPO_ROOT/lib/codex-skill.sh"
    codex_skill_is_managed "$PAIR_A/.agents/skills/repo/SKILL.md" || { echo "owner: router not managed"; exit 1; }
    codex_command_skill_is_managed "$PAIR_A/.agents/skills/repo-tidy" || { echo "owner: command not managed"; exit 1; }
    ! codex_skill_is_managed "$PAIR_B/.agents/skills/repo/SKILL.md" || { echo "linked parent: router managed"; exit 1; }
    ! codex_skill_is_managed "$PAIR_B/.agents/skills/repo-tidy/SKILL.md" --include-pinned || { echo "linked parent: command managed"; exit 1; }
    ! codex_command_skill_is_managed "$PAIR_B/.agents/skills/repo-tidy" || { echo "linked parent: command dir managed"; exit 1; }
    [[ "$(codex_skill_linked_parent "$PAIR_B/.agents/skills/repo/SKILL.md")" == "$PAIR_B/.agents/skills" ]] || { echo "linked parent: link not named"; exit 1; }
    ! codex_skill_is_managed "$PAIR_D/.agents/skills/repo/SKILL.md" || { echo "linked router: managed"; exit 1; }
    # Retirement removes a linked command directory as a link, so its marker still reads.
    codex_skill_is_managed "$PAIR_D/.agents/skills/repo-tidy/SKILL.md" --include-pinned || { echo "linked command: not managed"; exit 1; }
    # A remover re-reads the marker as ./SKILL.md from inside the directory it verified.
    cd -P "$PAIR_A/.agents/skills/repo-tidy" && codex_skill_is_managed ./SKILL.md --include-pinned || { echo "relative path: not managed"; exit 1; }
)
if PAIR_PRED="$(pair_predicate 2>&1)"; then
    ok "the shared marker check rejects a linked .agents/skills or router, and nothing else"
else
    no "the shared marker check rejects a linked .agents/skills or router, and nothing else" "$PAIR_PRED"
fi
PAIR_RESYNC="$PAIR_B/.claude/skills/repo/scripts/resync-installed.sh"
PAIR_DRY="$(cd "$PAIR_B" && bash "$PAIR_RESYNC" --source "$REPO_ROOT" --dry-run 2>&1)"; PAIR_RC=$?
assert_eq "a resync preview behind a linked .agents/skills finds no drift (exit 0)" "0" "$PAIR_RC"
assert_not_contains "...and proposes removing nothing behind the link" "$PAIR_DRY" "would drop"
assert_contains "...and names the link" "$PAIR_DRY" ".agents/skills/repo/SKILL.md  (symlinked parent (.agents/skills is a link))"
assert_eq "...once, not per file behind it" "1" "$(grep -c 'symlinked parent' <<<"$PAIR_DRY")"
printf 'local drift\n' >>"$PAIR_B/.claude/commands/repo/help.md"
PAIR_OUT="$(cd "$PAIR_B" && bash "$PAIR_RESYNC" --source "$REPO_ROOT" 2>&1)"; PAIR_RC=$?
assert_eq "applying that resync exits 0" "0" "$PAIR_RC"
assert_contains "a real Claude edit in the linking checkout is still repaired" "$PAIR_OUT" "synced    .claude/commands/repo/help.md"
assert_not_contains "...on disk too" "$(cat "$PAIR_B/.claude/commands/repo/help.md")" "local drift"
assert_eq "the resync leaves the other checkout's skills and Codex metadata as they were" "$PAIR_A_FP" "$(tree_fingerprint "$PAIR_A/.agents")"
# The installer asks the same question, so a reinstall writes nothing there either.
PAIR_OUT="$(cd "$PAIR_B" && HOME="$FAKE_HOME" bash "$INSTALL_SH" -y --skills=help "$PAIR_B" 2>&1 </dev/null)"; PAIR_RC=$?
assert_eq "reinstalling the linking checkout with Codex on exits 0" "0" "$PAIR_RC"
assert_contains "...and names the link instead of a missing marker" "$PAIR_OUT" ".agents/skills/repo is reached through the symlink .agents/skills"
assert_eq "...and leaves the other checkout as it was" "$PAIR_A_FP" "$(tree_fingerprint "$PAIR_A/.agents")"
link_install "$PAIR_B" --link --root "$ROOT" -y
assert_eq "install.sh --link refuses to replace a skill behind the link (exit 1)" "1" "$LINK_RC"
assert_contains "...naming the link" "$LINK_OUT" ".agents/skills/repo is reached through the symlink .agents/skills"
assert_eq "...with the other checkout as it was" "$PAIR_A_FP" "$(tree_fingerprint "$PAIR_A/.agents")"
PAIR_UN="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$PAIR_B" 2>&1)"; PAIR_RC=$?
assert_eq "uninstalling the linking checkout exits 0" "0" "$PAIR_RC"
assert_contains "the uninstall preview names the link it will not follow" "$PAIR_UN" "Will NOT follow .agents/skills (a symlink -> $PAIR_A/.agents/skills)"
assert_not_contains "...and lists no Codex skill for removal" "$PAIR_UN" "per-command Codex skills"
assert_eq "the uninstall leaves the other checkout as it was" "$PAIR_A_FP" "$(tree_fingerprint "$PAIR_A/.agents")"
assert_eq "...and the link in place" "$PAIR_A/.agents/skills" "$(readlink "$PAIR_B/.agents/skills")"
if [[ ! -e "$PAIR_B/.claude/skills/repo" && ! -e "$PAIR_B/.claude/commands/repo" ]]; then
    ok "...while the linking checkout's own Claude surface is removed"
else
    no "...while the linking checkout's own Claude surface is removed"
fi
# The file behind the link may not be a regular one. Opening a FIFO blocks until
# something writes to it, so the resync must decide without reading it.
PAIR_E="$SCRATCH/pair-e"; PAIR_F="$SCRATCH/pair-f"
new_target "$PAIR_E"; copy_install "$PAIR_E" --no-codex --skills=help
mkdir -p "$PAIR_E/.agents" "$PAIR_F/.agents/skills/repo"
rm -rf "$PAIR_E/.agents/skills"
ln -s "$PAIR_F/.agents/skills" "$PAIR_E/.agents/skills"
mkfifo "$PAIR_F/.agents/skills/repo/SKILL.md"
for mode in --dry-run ""; do
    PAIR_OUT="$(cd "$PAIR_E" && run_bounded 60 bash "$PAIR_E/.claude/skills/repo/scripts/resync-installed.sh" --source "$REPO_ROOT" $mode 2>&1)"; PAIR_RC=$?
    assert_eq "resync ${mode:-apply} returns when the skill behind the link is a FIFO (exit 0)" "0" "$PAIR_RC"
done
if [[ -p "$PAIR_F/.agents/skills/repo/SKILL.md" ]]; then ok "...and leaves the FIFO in place"; else no "...and leaves the FIFO in place"; fi
# A router link that is not a channel link is named too, whatever its marker
# says, and the command skills beside it are still this checkout's to remove.
PAIR_G="$SCRATCH/pair-g"; new_target "$PAIR_G"
copy_install "$PAIR_G" --skills=help
rm -rf "$PAIR_G/.agents/skills/repo"
ln -s "$PAIR_A/.agents/skills/repo" "$PAIR_G/.agents/skills/repo"
PAIR_UN="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$PAIR_G" 2>&1)"; PAIR_RC=$?
assert_eq "uninstalling beside a linked router exits 0" "0" "$PAIR_RC"
assert_contains "the preview names the router link" "$PAIR_UN" "Will NOT follow .agents/skills/repo (a symlink -> $PAIR_A/.agents/skills/repo)"
assert_contains "...and so does the removal" "$PAIR_UN" "Left .agents/skills/repo in place: it is a symlink"
assert_not_contains "...without claiming its marker is missing" "$PAIR_UN" "carries no Repo Skills marker"
assert_eq "only the router link remains under .agents/skills" "repo" "$(ls -A "$PAIR_G/.agents/skills")"
assert_eq "...and the skill it points at is as it was" "$PAIR_A_FP" "$(tree_fingerprint "$PAIR_A/.agents")"
# One level higher, .agents itself is the link: hooks.json and the local ignore
# file behind it are the other checkout's as well.
PAIR_C="$SCRATCH/pair-c"; new_target "$PAIR_C"
copy_install "$PAIR_C" --no-codex --skills=help
rm -rf "$PAIR_C/.agents"
ln -s "$PAIR_A/.agents" "$PAIR_C/.agents"
PAIR_OUT="$(cd "$PAIR_C" && bash "$PAIR_C/.claude/skills/repo/scripts/resync-installed.sh" --source "$REPO_ROOT" 2>&1)"; PAIR_RC=$?
assert_eq "a resync behind a linked .agents exits 0" "0" "$PAIR_RC"
assert_contains "...and names .agents as the link" "$PAIR_OUT" "symlinked parent (.agents is a link)"
PAIR_OUT="$(cd "$PAIR_C" && HOME="$FAKE_HOME" bash "$INSTALL_SH" -y --skills=help "$PAIR_C" 2>&1 </dev/null)"; PAIR_RC=$?
assert_eq "reinstalling behind a linked .agents exits 0" "0" "$PAIR_RC"
assert_contains "...and skips the hooks file behind it" "$PAIR_OUT" "Skipping .agents/hooks.json: $PAIR_C/.agents is a symlink"
assert_eq "...leaving the other checkout's skills and hooks.json as they were" "$PAIR_A_FP" "$(tree_fingerprint "$PAIR_A/.agents")"
PAIR_UN="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$PAIR_C" 2>&1)"; PAIR_RC=$?
assert_eq "uninstalling behind a linked .agents exits 0" "0" "$PAIR_RC"
assert_contains "that preview names .agents as the link" "$PAIR_UN" "Will NOT follow .agents (a symlink -> $PAIR_A/.agents)"
assert_not_contains "...and offers nothing behind it for removal" "$PAIR_UN" ".agents/hooks.json"
assert_eq "the other checkout keeps its skills, hooks.json and ignore file" "$PAIR_A_FP" "$(tree_fingerprint "$PAIR_A/.agents")"
assert_eq "...and .agents stays a link" "$PAIR_A/.agents" "$(readlink "$PAIR_C/.agents")"
# The link may also appear while the resync runs, after it planned this checkout's
# own skills. It asks again before it retires, removes or stamps anything.
if git -C "$REPO_ROOT" cat-file -e 'v0.26.12:commands/repo/remote.md' 2>/dev/null; then
    git -C "$REPO_ROOT" show v0.26.12:commands/repo/remote.md >"$PAIR_A/.agents/skills/repo/references/remote.md"
    PAIR_RETIRE="$(source "$REPO_ROOT/lib/codex-skill.sh"; source "$REPO_ROOT/lib/resync-ignore.sh"; source "$REPO_ROOT/lib/retired-files.sh"
        for root in "$PAIR_A" "$PAIR_C"; do resync_ignore_load "$root"; retire_owned_installed_files "$root" true true "$REPO_ROOT"; echo "--"; done)"
    assert_eq "retirement asks about the link itself, whatever its caller decided" \
        "$(printf 'would drop\t.agents/skills/repo/references/remote.md\n--\n--')" "$PAIR_RETIRE"
else
    skip "a retired reference behind a link that appears mid-run" "checkout lacks v0.26.12"
fi
# The other checkout pinned an edited pre-#676 reference. The linking one has the
# same legacy names to migrate, and a stale repo-tidy unless it selected that verb.
echo 'Local edit' >"$PAIR_A/.agents/skills/repo/references/tidy.md"
mkdir -p "$PAIR_A/.repo"; echo '.agents/skills/repo/references/tidy.md' >"$PAIR_A/.repo/resync-ignore"
PAIR_A_LATE_FP="$(tree_fingerprint "$PAIR_A/.agents")"
PAIR_LATE_CHANGES=(  # <tool>:<suffix>:<linked path>:<when>:<verb installed>:<exit status>:<what it says, if not that the link appeared>
    "mkdir:.claude/skills/repo:.agents/skills:after planning:help:0:"
    "mkdir:.claude/skills/repo:.agents/skills/repo:after planning:help:0:"
    "mktemp:repo-tidy/.resync-installed.XXXXXX:.agents/skills:while a skill is staged:tidy:0:"
    "rm:/help.md:.agents/skills:between two migrated references:help:1:"
    "rm:/help.md:.agents:between two migrated references:help:1:"
    "rm:/help.md:.agents/skills/repo:between two migrated references:help:1:"
    "find:-print:.agents/skills:after a stale skill was inspected:help:1:.agents/skills/repo-tidy/ (stale skill removal failed)"
    "mv:.claude/skills/repo/install-metadata.json:.agents/skills:before the Codex stamp:help:0:"
    "mktemp:.agents/skills/repo/.install-metadata.XXXXXX:.agents/skills:while the Codex stamp is staged:help:0:Could not update .agents/skills/repo/install-metadata.json"
)
if [[ -f "$PAIR_A/.agents/skills/repo/references/remote.md" ]] && command -v sha256sum >/dev/null 2>&1; then
    PAIR_LATE_CHANGES+=("sha256sum:sha256sum:.agents/skills:after a retired reference was verified:help:1:.agents/skills/repo/references/remote.md (retirement failed)")
else
    skip "a link that appears after a retired reference was verified" "checkout lacks v0.26.12 or the host lacks sha256sum"
fi
for change in "${PAIR_LATE_CHANGES[@]}"; do
    IFS=: read -r tool suffix rel when verb rc says <<<"$change"
    PAIR_H="$SCRATCH/pair-h"; rm -rf "$PAIR_H" "$SCRATCH/swap-in"; new_target "$PAIR_H"
    copy_install "$PAIR_H" --skills="$verb"
    [[ -d "$PAIR_H/.agents/skills/repo-tidy" ]] || cp -R "$PAIR_H/.agents/skills/repo-help" "$PAIR_H/.agents/skills/repo-tidy"
    for name in help tidy; do echo legacy >"$PAIR_H/.agents/skills/repo/references/$name.md"; done
    [[ "$tool" != sha256sum ]] || cp "$PAIR_A/.agents/skills/repo/references/remote.md" "$PAIR_H/.agents/skills/repo/references/"
    ln -s "$PAIR_A/$rel" "$SCRATCH/swap-in"
    PAIR_OUT="$(cd "$PAIR_H" && swap_after "$tool" "$suffix" "$PAIR_H/$rel" "$SCRATCH/swap-in" \
        bash "$PAIR_H/.claude/skills/repo/scripts/resync-installed.sh" --source "$REPO_ROOT" 2>&1)"; PAIR_RC=$?
    assert_swapped "$PAIR_H/$rel"
    assert_eq "a resync with $rel linked $when exits $rc" "$rc" "$PAIR_RC"
    assert_contains "...and says what it left alone" "$PAIR_OUT" "${says:-$rel became a symlink during this run}"
    assert_eq "...and writes, retires, removes and stamps nothing behind it" "$PAIR_A_LATE_FP" "$(tree_fingerprint "$PAIR_A/.agents")"
done
# The migration's last step removes the emptied directory. A current source always
# ships references, so the resync never gets there. Ask the library itself.
PAIR_J="$SCRATCH/pair-j"; PAIR_K="$SCRATCH/pair-k"
for root in "$PAIR_J" "$PAIR_K"; do
    mkdir -p "$root/.agents/skills/repo/references"
    cp "$PAIR_A/.agents/skills/repo/SKILL.md" "$root/.agents/skills/repo/"
done
echo legacy >"$PAIR_J/.agents/skills/repo/references/help.md"
rm -rf "$SCRATCH/swap-in"; ln -s "$PAIR_K/.agents/skills" "$SCRATCH/swap-in"
PAIR_OUT="$(swap_after rm /help.md "$PAIR_J/.agents/skills" "$SCRATCH/swap-in" \
    bash -c 'source "$1/lib/codex-skill.sh"; codex_migrate_unpinned_references "$2" false echo' _ "$REPO_ROOT" "$PAIR_J" 2>&1)"; PAIR_RC=$?
assert_swapped "$PAIR_J/.agents/skills"
assert_eq "a migration whose directory became a link before the last step fails" "1" "$PAIR_RC"
assert_eq "...having reported only its own file" "removed .agents/skills/repo/references/help.md" "$PAIR_OUT"
if [[ -d "$PAIR_K/.agents/skills/repo/references" ]]; then ok "...and keeps the other checkout's empty references/"; else no "...and keeps the other checkout's empty references/"; fi
# A hand-written skill can appear in the same way. It is not overwritten, so no
# marker lands in it and a later uninstall leaves it too.
for name in repo repo-help; do
    PAIR_H="$SCRATCH/pair-h"; rm -rf "$PAIR_H" "$SCRATCH/swap-in"; new_target "$PAIR_H"
    copy_install "$PAIR_H" --skills=help
    mkdir "$SCRATCH/swap-in"; echo 'by hand' >"$SCRATCH/swap-in/SKILL.md"; echo 'notes' >"$SCRATCH/swap-in/notes.txt"
    HAND_FP="$(tree_fingerprint "$SCRATCH/swap-in")"
    PAIR_OUT="$(cd "$PAIR_H" && swap_after mkdir .claude/skills/repo "$PAIR_H/.agents/skills/$name" "$SCRATCH/swap-in" \
        bash "$PAIR_H/.claude/skills/repo/scripts/resync-installed.sh" --source "$REPO_ROOT" 2>&1)"; PAIR_RC=$?
    # Not assert_swapped: the resync may drop repo-help.aside as a stale skill.
    if [[ ! -e "$SCRATCH/swap-in" ]]; then ok "fixture: $name was replaced during the run"; else no "fixture: $name was replaced during the run"; fi
    assert_eq "a resync exits 0 when a hand-written $name skill appears after planning" "0" "$PAIR_RC"
    assert_contains "...reports it as skipped" "$PAIR_OUT" "skipped   .agents/skills/$name/SKILL.md"
    assert_eq "...and leaves it as it was" "$HAND_FP" "$(tree_fingerprint "$PAIR_H/.agents/skills/$name")"
    HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$PAIR_H" >/dev/null 2>&1
    assert_eq "...as does the uninstall after it" "$HAND_FP" "$(tree_fingerprint "$PAIR_H/.agents/skills/$name")"
done
# A source clone older than the link check would install an updater without it.
# The current updater refuses that, before it writes anything. It has no reason to
# refuse when nothing behind the link carries the marker.
if git -C "$REPO_ROOT" cat-file -e 'v0.31.20^{commit}' 2>/dev/null; then
    OLD_SRC="$SCRATCH/src-v03120"; mkdir -p "$OLD_SRC"
    git -C "$REPO_ROOT" archive v0.31.20 | tar -x -C "$OLD_SRC"
    PAIR_I="$SCRATCH/pair-i"; new_target "$PAIR_I"
    copy_install "$PAIR_I" --no-codex --skills=help
    mkdir -p "$PAIR_I/.agents"; rm -rf "$PAIR_I/.agents/skills"
    ln -s "$PAIR_A/.agents/skills" "$PAIR_I/.agents/skills"
    PAIR_I_FP="$(tree_fingerprint "$PAIR_I")"
    for mode in --dry-run ""; do
        PAIR_OUT="$(cd "$PAIR_I" && bash "$PAIR_I/.claude/skills/repo/scripts/resync-installed.sh" --source "$OLD_SRC" $mode 2>&1)"; PAIR_RC=$?
        assert_eq "resync ${mode:-apply} from a source without the link check refuses (exit 1)" "1" "$PAIR_RC"
        assert_contains "...says how to go on" "$PAIR_OUT" "Update the source clone"
        assert_eq "...leaves the linking checkout and its updater as they were" "$PAIR_I_FP" "$(tree_fingerprint "$PAIR_I")"
        assert_eq "...and the other checkout too" "$PAIR_A_LATE_FP" "$(tree_fingerprint "$PAIR_A/.agents")"
    done
    mkdir -p "$SCRATCH/unmarked-skills/repo"; echo 'by hand' >"$SCRATCH/unmarked-skills/repo/SKILL.md"
    rm "$PAIR_I/.agents/skills"; ln -s "$SCRATCH/unmarked-skills" "$PAIR_I/.agents/skills"
    PAIR_OUT="$(cd "$PAIR_I" && bash "$PAIR_I/.claude/skills/repo/scripts/resync-installed.sh" --source "$OLD_SRC" 2>&1)"; PAIR_RC=$?
    assert_eq "the same source still refreshes a checkout whose link leads to unmarked skills" "0" "$PAIR_RC"
    # The link may appear after that refusal was passed. The older updater must not
    # be installed then either, or the same command would do the damage next time.
    for flags in "" --no-codex; do
        PAIR_H="$SCRATCH/pair-h"; rm -rf "$PAIR_H" "$SCRATCH/swap-in"; new_target "$PAIR_H"
        copy_install "$PAIR_H" --skills=help $flags
        mkdir -p "$PAIR_H/.agents/skills"
        ln -s "$PAIR_A/.agents/skills" "$SCRATCH/swap-in"
        PAIR_RESYNC="$PAIR_H/.claude/skills/repo/scripts/resync-installed.sh"
        PAIR_OUT="$(cd "$PAIR_H" && swap_after mkdir .claude/skills/repo "$PAIR_H/.agents/skills" "$SCRATCH/swap-in" \
            bash "$PAIR_RESYNC" --source "$OLD_SRC" 2>&1)"; PAIR_RC=$?
        assert_swapped "$PAIR_H/.agents/skills"
        assert_eq "an older source is refused the updater when the link appears after planning (exit 1${flags:+, $flags})" "1" "$PAIR_RC"
        assert_contains "...says how to go on" "$PAIR_OUT" "update the source clone and retry"
        if cmp -s "$RESYNC" "$PAIR_RESYNC"; then ok "...and the installed updater stays"; else no "...and the installed updater stays"; fi
        PAIR_OUT="$(cd "$PAIR_H" && bash "$PAIR_RESYNC" --source "$OLD_SRC" 2>&1)"; PAIR_RC=$?
        assert_eq "...so the same command again refuses before writing" "1" "$PAIR_RC"
        assert_contains "...and says so" "$PAIR_OUT" "Nothing was written"
        assert_eq "...with the other checkout as it was after both" "$PAIR_A_LATE_FP" "$(tree_fingerprint "$PAIR_A/.agents")"
    done
else
    skip "resync from a source without the link check" "checkout lacks v0.31.20"
fi
# The owner's own uninstall is unchanged: its real directories still go.
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$PAIR_A" >/dev/null 2>&1
assert_eq "the owning checkout's own uninstall still removes its Codex skills" "" "$(find "$PAIR_A/.agents" -name SKILL.md 2>/dev/null)"

# uninstall.sh removes the links and the tool's entries, never the link root.
CU="$SCRATCH/consumer-uninstall"; new_target "$CU"
link_install "$CU" --link --root "$ROOT" -y
printf '%s' '{"guards":{"rmScope":"repo"}}' >"$CU/.repo/config.json"
(cd "$CU" && git add -A >/dev/null 2>&1 && git commit -qm "linked" >/dev/null 2>&1)
ROOT_FP="$(tree_fingerprint "$ROOT")"
UN_OUT="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$CU" 2>&1)"; UN_RC=$?
assert_eq "uninstall.sh -y on a linked consumer exits 0" "0" "$UN_RC"
assert_eq "the three links are gone" "" "$(find "$CU/.claude" "$CU/.agents" -type l 2>/dev/null)"
if [[ ! -e "$CU/.repo/install-metadata.json" ]]; then ok ".repo/install-metadata.json is removed"; else no ".repo/install-metadata.json is removed"; fi
if [[ -f "$CU/.repo/config.json" ]]; then ok "other .repo/ files are left alone"; else no "other .repo/ files are left alone" "$(ls -a "$CU/.repo" 2>&1)"; fi
assert_eq "the linked settings.json entries are removed" "" "$(wired_count "$CU" "dispatch.sh" | sed 's/^0$//')"
assert_not_contains "the REPO-SKILLS block is removed from CLAUDE.md" "$(cat "$CU/CLAUDE.md" 2>/dev/null)" "REPO-SKILLS"
assert_eq "uninstall leaves the link root byte-identical" "$ROOT_FP" "$(tree_fingerprint "$ROOT")"
assert_contains "the uninstall preview says it will not touch the link root" "$UN_OUT" "Will NOT touch the link root $ROOT"
# ...including when the links dangle (the root is not mounted).
CD="$SCRATCH/consumer-dangling"; new_target "$CD"
link_install "$CD" --link --root "$ROOT" -y
mv "$ROOT/repo/stable" "$ROOT/repo/stable.off"
UN_OUT="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$CD" 2>&1)"; UN_RC=$?
mv "$ROOT/repo/stable.off" "$ROOT/repo/stable"
assert_eq "uninstall.sh -y removes a dangling linked install (exit 0)" "0" "$UN_RC"
assert_eq "the dangling links are gone" "" "$(find "$CD/.claude" "$CD/.agents" -type l 2>/dev/null)"
if [[ ! -e "$CD/.repo/install-metadata.json" ]]; then ok "the dangling install's metadata is removed"; else no "the dangling install's metadata is removed"; fi

# Switching copy -> linked leaves no copied payload behind. This consumer keeps
# its settings behind a relative link, at its own mode, next to a setting and a
# hook that are not ours. The hooks are merged through that link (repo#1710):
# replacing it left a private regular file beside a backing file that still
# named the copied hooks, which the consumer's later edits never reached.
CS="$SCRATCH/consumer-switch"; new_target "$CS"
CS_LINK="$CS/.claude/settings.json"; CS_BACKING="$CS/project-settings.json"
mkdir -p "$CS/.claude"
jq -n '{model: "opus", hooks: {PostToolUse: [{matcher: "Edit", hooks: [{type: "command", command: "echo unrelated"}]}]}}' >"$CS_BACKING"
chmod 0640 "$CS_BACKING"; ln -s ../project-settings.json "$CS_LINK"
cs_backing_count() {  # <needle> — the hook commands in the backing file that mention it
    jq -r '.hooks[]?[]?.hooks[]?.command // empty' "$CS_BACKING" 2>/dev/null | grep -c -- "$1"
}
assert_cs_settings_kept() {  # <when> — the link, the mode behind it, and what was not ours
    assert_eq "$1 keeps the consumer's settings.json link" "../project-settings.json" "$(readlink "$CS_LINK" 2>/dev/null)"
    assert_eq "$1 keeps mode 0640 on the backing file" "$CS_BACKING" "$(find "$CS_BACKING" -perm 0640 2>/dev/null)"
    assert_eq "$1 keeps the model setting and the unrelated hook" "opus echo unrelated" \
        "$(jq -r '.model + " " + .hooks.PostToolUse[0].hooks[0].command' "$CS_BACKING" 2>/dev/null)"
    assert_eq "$1 leaves no staging directory in the consumer" "" "$(find "$CS" -name '.settings.*' 2>/dev/null)"
}
copy_install "$CS" -y
assert_eq "fixture: the copy install wired its three hooks into the backing file" "3" "$(cs_backing_count .claude/skills/repo/hooks/)"
GITIGNORE_BEFORE="$(cksum <"$CS/.gitignore" 2>/dev/null || echo none)"
printf '%s' '{"guards":{"rmScope":"repo"}}' >"$CS/.claude/skills/repo/config.json"
jq -nc --arg c "$DENY_CMD" --arg w "$CS" '{tool_input:{command:$c}, cwd:$w}' \
    | "${HOOK_ENV[@]}" REPO_GUARD_DECISION_LOG=1 bash "$CS/.claude/skills/repo/hooks/guard-destructive.sh" >/dev/null 2>&1
if [[ -f "$CS/.claude/skills/repo/logs/guard-decisions.log" ]]; then ok "fixture: the copy install wrote a runtime log"; else no "fixture: the copy install wrote a runtime log"; fi
CS_COPY_SETTINGS="$(cat "$CS/.claude/settings.json")"
# The preview decides as the run does, after the copied entries are gone: the
# copy install's own guard is not "another guard" (repo#1642).
CS_ROOT_BEFORE="$(tree_fingerprint "$ROOT")"
check_failed_rename "$CS"
preview_link "$CS"
assert_eq "the preview over a copy install names all three dispatchers" "Bash startup resume" "$PREVIEWED"
assert_not_contains "...and does not defer to the copy install's own guard" "$LINK_OUT" "another destructive-command guard is already wired"
assert_contains "...and keeps the Antigravity guard" "$LINK_OUT" ".agents/hooks.json (merge repo-skills-handoff + repo-skills-guard; idempotent)"
assert_eq "...and writes nothing in the consumer" "no" "$PREVIEW_WROTE"
assert_eq "...or in the link root" "$CS_ROOT_BEFORE" "$(tree_fingerprint "$ROOT")"
assert_cs_settings_kept "the switch preview"
link_install "$CS" --link --root "$ROOT" -y
assert_eq "install.sh --link over a copy install exits 0" "0" "$LINK_RC"
assert_eq "the switch wires exactly the dispatchers the preview named" "$PREVIEWED" "$(installed_dispatchers "$CS" "$ROOT/repo/stable/hooks/dispatch.sh")"
assert_eq "...and the Antigravity guard with them" "repo-skills-guard repo-skills-handoff" "$(jq -r 'keys | join(" ")' "$CS/.agents/hooks.json" 2>/dev/null)"
assert_cs_settings_kept "the switch"
assert_eq "the switch leaves no copy-mode hook in the backing file" "0" "$(cs_backing_count .claude/skills/repo/hooks/)"
assert_eq "the switch wires the three dispatchers into the backing file" "3" "$(cs_backing_count dispatch.sh)"
if [[ -L "$CS/.claude/skills/repo" && -L "$CS/.claude/commands/repo" && -L "$CS/.agents/skills/repo" ]]; then
    ok "the copied directories became links"
else
    no "the copied directories became links"
fi
assert_eq "no copied payload file remains under the linked directories" "" "$(find "$CS/.claude/skills" "$CS/.claude/commands" "$CS/.agents/skills" -type f 2>/dev/null)"
assert_eq "the managed per-verb Codex directories are removed" "" "$(ls -d "$CS"/.agents/skills/repo-*/ 2>/dev/null)"
assert_eq "config.json migrates to .repo/config.json" '{"guards":{"rmScope":"repo"}}' "$(cat "$CS/.repo/config.json" 2>/dev/null)"
if [[ -f "$CS/.repo/logs/guard-decisions.log" ]]; then ok "the runtime log migrates to .repo/logs/"; else no "the runtime log migrates to .repo/logs/"; fi
assert_eq "no copy-mode hook entry survives the switch" "" "$(wired_count "$CS" ".claude/skills/repo/hooks/" | sed 's/^0$//')"
assert_eq "the linked dispatcher is wired after the switch" "3" "$(wired_count "$CS" "dispatch.sh")"
if [[ -f "$CS/.repo/install-metadata.json" ]] && jq -e '.mode == "linked"' "$CS/.repo/install-metadata.json" >/dev/null 2>&1; then
    ok "linked metadata is written by the switch"
else
    no "linked metadata is written by the switch"
fi
assert_eq "the switch leaves the consumer's .gitignore as it was" "$GITIGNORE_BEFORE" "$(cksum <"$CS/.gitignore" 2>/dev/null || echo none)"
# A re-link with nothing to change writes nothing. One that rewrites the hooks
# publishes through the link a second time.
CS_SETTINGS_BEFORE="$(cksum <"$CS_BACKING")"
link_install "$CS" --link --root "$ROOT" -y
assert_eq "re-linking the switched consumer exits 0" "0" "$LINK_RC"
assert_eq "a re-link with nothing to change leaves the backing file byte-identical" "$CS_SETTINGS_BEFORE" "$(cksum <"$CS_BACKING")"
link_install "$CS" --link --root "$ROOT" -y --no-guard
assert_eq "re-linking with --no-guard exits 0" "0" "$LINK_RC"
assert_cs_settings_kept "a re-link that rewrites the hooks"
assert_eq "...and leaves the two handoff dispatchers in the backing file" "2" "$(cs_backing_count dispatch.sh)"
# The copied hooks wired by absolute path are the copy install's entries too.
CSA="$SCRATCH/consumer-switch-abs"; new_target "$CSA"
copy_install "$CSA" -y
jq --arg t "$CSA" '(.hooks.PreToolUse[].hooks[].command) = $t + "/.claude/skills/repo/hooks/guard-destructive.sh"
    | (.hooks.SessionStart[].hooks[].command) = $t + "/.claude/skills/repo/hooks/session-start-handoff.sh"' \
    "$CSA/.claude/settings.json" >"$CSA/.claude/settings.json.tmp" && mv "$CSA/.claude/settings.json.tmp" "$CSA/.claude/settings.json"
preview_link "$CSA"
assert_eq "the preview over absolute copy-mode spellings names all three dispatchers and writes nothing" "Bash startup resume/no" "$PREVIEWED/$PREVIEW_WROTE"
link_install "$CSA" --link --root "$ROOT" -y
assert_eq "...and the switch wires exactly those" "$PREVIEWED" "$(installed_dispatchers "$CSA" "$ROOT/repo/stable/hooks/dispatch.sh")"
assert_eq "...leaving no absolute copy-mode entry behind" "" "$(wired_count "$CSA" ".claude/skills/repo/hooks/" | sed 's/^0$//')"
# With no copied directory to convert, a copy-mode entry is not the link's to
# replace: the run keeps it and defers to it, and so does the preview.
CSN="$SCRATCH/consumer-copy-entries-only"; new_target "$CSN"; mkdir -p "$CSN/.claude"
printf '%s\n' "$CS_COPY_SETTINGS" >"$CSN/.claude/settings.json"
preview_link "$CSN"
assert_eq "the preview defers to copy-mode entries that no conversion removes, and writes nothing" "/no" "$PREVIEWED/$PREVIEW_WROTE"
assert_contains "...for the guard" "$LINK_OUT" "another destructive-command guard is already wired; no linked dispatcher added"
assert_contains "...and for each SessionStart source" "$LINK_OUT" "(SessionStart→resume: another session-start handoff hook is already wired; no linked dispatcher added)"
link_install "$CSN" --link --root "$ROOT" -y
assert_eq "...as the run does: no dispatcher is wired" "$PREVIEWED" "$(installed_dispatchers "$CSN" "$ROOT/repo/stable/hooks/dispatch.sh")"
assert_eq "...and the three entries it deferred to are kept" "3" "$(wired_count "$CSN" ".claude/skills/repo/hooks/")"
# A link root whose path mentions both hook scripts: the previous dispatcher's
# own command matches the coexistence patterns, and a re-link still replaces it.
NAMED_ROOT="$SCRATCH/root-guard-destructive.sh-session-start-handoff.sh"; new_root "$NAMED_ROOT"
host_install "$NAMED_ROOT" --channel stable
CNR="$SCRATCH/consumer-named-root"; new_target "$CNR"
link_install "$CNR" --link --root "$NAMED_ROOT" -y
assert_eq "fixture: a link into a root named after the hooks wires all three dispatchers" "Bash startup resume" \
    "$(installed_dispatchers "$CNR" "$NAMED_ROOT/repo/stable/hooks/dispatch.sh")"
CNR_BEFORE="$(tree_fingerprint "$CNR")"
link_install "$CNR" --link --root "$NAMED_ROOT" --dry-run
assert_eq "the re-link preview does not take the previous dispatcher for another tool's hook" "Bash startup resume" "$(previewed_dispatchers "$LINK_OUT")"
assert_eq "...and writes nothing" "$CNR_BEFORE" "$(tree_fingerprint "$CNR")"
link_install "$CNR" --link --root "$NAMED_ROOT" -y
assert_eq "...and the re-link changes nothing: the same three dispatchers, once each" "$CNR_BEFORE" "$(tree_fingerprint "$CNR")"
# Refuse when both config homes exist.
CBOTH="$SCRATCH/consumer-bothcfg"; new_target "$CBOTH"
copy_install "$CBOTH" -y
printf '%s' '{"guards":{"sqlDdl":false}}' >"$CBOTH/.claude/skills/repo/config.json"
mkdir -p "$CBOTH/.repo"; printf '%s' '{"guards":{"sqlDdl":true}}' >"$CBOTH/.repo/config.json"
cfg_settings_before="$(cksum <"$CBOTH/.claude/settings.json")"
link_install "$CBOTH" --link --root "$ROOT" -y
assert_eq "--link refuses when both config.json homes exist (exit 1)" "1" "$LINK_RC"
assert_contains "that refusal names .repo/config.json" "$LINK_OUT" ".repo/config.json"
if [[ -d "$CBOTH/.claude/skills/repo" && ! -L "$CBOTH/.claude/skills/repo" ]]; then ok "that refusal leaves the copy install in place"; else no "that refusal leaves the copy install in place"; fi

assert_eq "a config collision preserves the working settings byte-for-byte" "$cfg_settings_before" "$(cksum <"$CBOTH/.claude/settings.json")"

BAD="$SCRATCH/bad-settings"; new_target "$BAD"; mkdir -p "$BAD/.claude"
for invalid in '{' '' '{} {}' '[]' '{"hooks":{"SessionStart":"invalid"}}'; do
    printf '%s' "$invalid" >"$BAD/.claude/settings.json"
    preview_link "$BAD"
    assert_eq "the preview of invalid hook settings exits 0 and writes nothing (repo#1642)" "no" "$PREVIEW_WROTE"
    assert_contains "...warning that the real run stops at the file" "$LINK_OUT" "The real run stops there and writes nothing"
    assert_not_contains "...and listing no write the run will not make" "$LINK_OUT" "Would write:"
    link_install "$BAD" --link --root "$ROOT" -y
    assert_eq "invalid hook settings refuse linking" "1" "$LINK_RC"
    assert_eq "failed wiring preserves the original settings" "$invalid" "$(cat "$BAD/.claude/settings.json")"
    if [[ ! -e "$BAD/.repo/install-metadata.json" && ! -L "$BAD/.claude/skills/repo" ]]; then
        ok "failed wiring publishes neither metadata nor links"
    else no "failed wiring published an incomplete install"; fi
done

# A re-link that only REMOVES dispatchers still writes settings.json, so the
# preview lists it; beside foreign hooks alone there is nothing to write.
UNWIRES="settings.json (remove the hook entries of the previous Repo Skills install"
FOREIGN_GUARD='${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh'
FOREIGN_HANDOFF='${CLAUDE_PROJECT_DIR}/.loom/hooks/session-start-handoff.sh'
CRM="$SCRATCH/consumer-relink-removes"; new_target "$CRM"
preview_link "$CRM"
assert_not_contains "a fresh link preview lists no removal" "$LINK_OUT" "$UNWIRES"
link_install "$CRM" --link --root "$ROOT" -y
preview_link "$CRM"
assert_contains "a re-link preview lists the removal of the previous dispatchers" "$LINK_OUT" "$UNWIRES"
cp -R "$CRM" "$CRM-noguard"
jq --arg g "$FOREIGN_GUARD" --arg h "$FOREIGN_HANDOFF" '.hooks.PreToolUse += [{matcher:"Bash",hooks:[{type:"command",command:$g}]}]
    | .hooks.SessionStart += [{matcher:"startup|resume",hooks:[{type:"command",command:$h}]}]' \
    "$CRM/.claude/settings.json" >"$CRM/.claude/settings.json.tmp" && mv "$CRM/.claude/settings.json.tmp" "$CRM/.claude/settings.json"
preview_link "$CRM"
assert_eq "with every matcher taken by a foreign hook the preview adds no dispatcher, and writes nothing" "/no" "$PREVIEWED/$PREVIEW_WROTE"
assert_contains "...but lists settings.json for the dispatchers it removes" "$LINK_OUT" "$UNWIRES"
link_install "$CRM" --link --root "$ROOT" -y
assert_eq "...as the run does, leaving the two foreign commands" "$FOREIGN_GUARD
$FOREIGN_HANDOFF" "$(hook_commands "$CRM")"
CRM_BEFORE="$(cksum <"$CRM/.claude/settings.json")"
preview_link "$CRM"
assert_not_contains "a consumer with only foreign hooks gets no settings.json line" "$LINK_OUT" "$CRM/.claude/settings.json"
link_install "$CRM" --link --root "$ROOT" -y
assert_eq "...and the run leaves that file alone" "$CRM_BEFORE" "$(cksum <"$CRM/.claude/settings.json")"
jq --arg h "$FOREIGN_HANDOFF" '.hooks.SessionStart += [{matcher:"startup|resume",hooks:[{type:"command",command:$h}]}]' \
    "$CRM-noguard/.claude/settings.json" >"$CRM-noguard/.claude/settings.json.tmp" && mv "$CRM-noguard/.claude/settings.json.tmp" "$CRM-noguard/.claude/settings.json"
preview_link "$CRM-noguard" --no-guard
assert_eq "the same holds for a foreign handoff with --no-guard: no dispatcher named, nothing written" "/no" "$PREVIEWED/$PREVIEW_WROTE"
assert_contains "...and the removal is listed" "$LINK_OUT" "$UNWIRES"
link_install "$CRM-noguard" --link --root "$ROOT" --no-guard -y
assert_eq "...leaving the foreign handoff alone" "$FOREIGN_HANDOFF" "$(hook_commands "$CRM-noguard")"

# A malformed entry can defeat the removal of the entries a link replaces. The
# run then stops before it publishes anything, rather than wire a dispatcher
# beside the command it replaces, and the preview says so.
MALCOPY="$SCRATCH/malformed-copy"; new_target "$MALCOPY"; copy_install "$MALCOPY" -y
MALLINK="$SCRATCH/malformed-link"; new_target "$MALLINK"; link_install "$MALLINK" --link --root "$ROOT" -y
for mal in "$MALCOPY" "$MALLINK"; do
    cp "$mal/.claude/settings.json" "$SCRATCH/malformed-good.json"
    for edit in '.hooks.PreToolUse |= [{matcher:"Read",hooks:["bad"]}] + .' \
                '.hooks.SessionStart |= [{matcher:"clear",hooks:["bad"]}] + .' \
                '.hooks.PreToolUse[0].hooks += ["bad"]'; do
        jq "$edit" "$SCRATCH/malformed-good.json" >"$mal/.claude/settings.json"
        MAL_BEFORE="$(tree_fingerprint "$mal")"
        preview_link "$mal"
        assert_eq "${mal##*/}: the preview with $edit exits 0 and writes nothing" "no" "$PREVIEW_WROTE"
        assert_contains "...and warns that the real run stops" "$LINK_OUT" "The real run stops there and writes nothing"
        assert_not_contains "...listing no write" "$LINK_OUT" "Would write:"
        link_install "$mal" --link --root "$ROOT" -y
        assert_eq "...the run refuses" "1" "$LINK_RC"
        assert_contains "...naming what the file must hold" "$LINK_OUT" "each with a list of hook objects"
        assert_eq "...and changes nothing, so no command is wired twice" "$MAL_BEFORE" "$(tree_fingerprint "$mal")"
    done
    cp "$SCRATCH/malformed-good.json" "$mal/.claude/settings.json"
    link_install "$mal" --link --root "$ROOT" -y
    assert_eq "${mal##*/}: with the entry fixed the link wires three dispatchers and no other command" "0/3/3" \
        "$LINK_RC/$(hook_commands "$mal" | grep -c .)/$(wired_count "$mal" "$ROOT/repo/stable/hooks/dispatch.sh")"
done
# With nothing to replace, the same entry is another author's and is left alone.
MALFRESH="$SCRATCH/malformed-fresh"; new_target "$MALFRESH"; mkdir -p "$MALFRESH/.claude"
echo '{"hooks":{"PreToolUse":[{"matcher":"Read","hooks":["bad"]}]}}' >"$MALFRESH/.claude/settings.json"
preview_link "$MALFRESH"
link_install "$MALFRESH" --link --root "$ROOT" -y
assert_eq "a malformed entry that blocks no removal does not stop a fresh link" "0/Bash startup resume" "$LINK_RC/$(installed_dispatchers "$MALFRESH" "$ROOT/repo/stable/hooks/dispatch.sh")"
assert_eq "...which wires what the preview named" "$PREVIEWED" "$(installed_dispatchers "$MALFRESH" "$ROOT/repo/stable/hooks/dispatch.sh")"

# A settings path that is not a regular file is refused before it is opened: a
# FIFO with no writer would block the reader forever.
ODD="$SCRATCH/odd-settings"; new_target "$ODD"; mkdir -p "$ODD/.claude"
mkfifo "$ODD/.claude/pipe"
for kind in fifo link-to-fifo dangling-link directory; do
    rm -rf "$ODD/.claude/settings.json"
    case "$kind" in
        fifo) mkfifo "$ODD/.claude/settings.json" ;;
        link-to-fifo) ln -s pipe "$ODD/.claude/settings.json" ;;
        dangling-link) ln -s missing "$ODD/.claude/settings.json" ;;
        directory) mkdir "$ODD/.claude/settings.json" ;;
    esac
    ODD_FIFO="$ODD/.claude/pipe"; if [[ "$kind" == fifo ]]; then ODD_FIFO="$ODD/.claude/settings.json"; fi
    bounded_link "$ODD_FIFO" "$ODD" --link --root "$ROOT" --dry-run
    assert_eq "the preview over a $kind at settings.json returns with exit 0" "0" "$LINK_RC"
    assert_contains "...warning that the real run stops" "$LINK_OUT" "The real run stops there and writes nothing"
    assert_not_contains "...and listing no write" "$LINK_OUT" "Would write:"
    bounded_link "$ODD_FIFO" "$ODD" --link --root "$ROOT" -y
    assert_eq "...and the run refuses it" "1" "$LINK_RC"
    assert_contains "...saying why" "$LINK_OUT" "is not a regular file or a link to one"
    if [[ ! -e "$ODD/.repo/install-metadata.json" && ! -L "$ODD/.claude/skills/repo" ]]; then
        ok "...publishing neither metadata nor links"
    else no "...publishing neither metadata nor links"; fi
done
rm -rf "$ODD/.claude/settings.json"
echo '{"model":"kept"}' >"$ODD/.claude/shared.json"; ln -s shared.json "$ODD/.claude/settings.json"
preview_link "$ODD"
assert_eq "a link to a regular file previews as usual and writes nothing" "Bash startup resume/no" "$PREVIEWED/$PREVIEW_WROTE"
link_install "$ODD" --link --root "$ROOT" -y
assert_eq "...and the run wires those dispatchers, keeping the other settings" "$PREVIEWED/kept" \
    "$(installed_dispatchers "$ODD" "$ROOT/repo/stable/hooks/dispatch.sh")/$(jq -r .model "$ODD/.claude/settings.json")"
assert_eq "...through the link, which it keeps (repo#1710)" "shared.json" "$(readlink "$ODD/.claude/settings.json" 2>/dev/null)"

# settings.json is followed only to a regular file that is in this checkout and
# stays put (repo#1710). Refused before anything changes: one that leads outside,
# through its own link or through .claude, even if it comes back from there; one
# reached through a copied directory the switch removes, wherever the file itself
# is (the scan lets config.json through as the tool's own) and whatever the links
# on the way are called; one reached through a link of ours that the run removes
# (unlinked) or points at another channel (relinked-*); one behind a link that
# cannot be read, which might do the same; and one the run writes for its own use,
# even if neither name exists yet, or only once such a link has moved.
SL_OUTSIDE="$SCRATCH/settings-outside"; mkdir "$SL_OUTSIDE"
printf '%s' '{"model":"outside"}' >"$SL_OUTSIDE/shared.json"
# unreadable_link <suffix> <command...> — run <command> with a readlink that fails
# for any path ending in <suffix>.
unreadable_link() {
    local bin="$SCRATCH/unreadable-bin"
    rm -rf "$bin"; mkdir "$bin"
    cat >"$bin/readlink" <<'SHIM'
#!/usr/bin/env bash
if [[ "${!#}" == *"$UNREADABLE" ]]; then exit 1; fi
exec "$REAL_READLINK" "$@"
SHIM
    chmod +x "$bin/readlink"
    REAL_READLINK="$(command -v readlink)" UNREADABLE="$1" PATH="$bin:$PATH" "${@:2}"
}
# bsd_readlink <command...> — run <command> with a readlink that prints as the one
# on macOS does: no newline of its own after a target that already ends in one.
bsd_readlink() {
    local bin="$SCRATCH/bsd-readlink-bin"
    rm -rf "$bin"; mkdir "$bin"
    cat >"$bin/readlink" <<'SHIM'
#!/usr/bin/env bash
out="$("$REAL_READLINK" -n "${!#}" && echo .)" || exit 1
out="${out%.}"
printf '%s' "$out"
if [[ "$1" != -n && "$out" != *$'\n' ]]; then echo; fi
SHIM
    chmod +x "$bin/readlink"
    REAL_READLINK="$(command -v readlink)" PATH="$bin:$PATH" "$@"
}
# climb <dir> — the ../ steps that lead from <dir>, past any link, to $SCRATCH.
climb() {
    local up=""
    while [[ "${#up}" -lt 60 && ! "$1/$up" -ef "$SCRATCH" ]]; do up+=../; done
    printf '%s' "$up"
}
# A root one level deeper than $ROOT: the same climb out of its channel ends elsewhere.
DEEP_ROOT="$SCRATCH/deeper/linkroot"; new_root "$DEEP_ROOT"
host_install "$DEEP_ROOT" --channel stable
for kind in outside parent parent-empty parent-back removed through through-newline through-newline-bsd unreadable dotdot \
            unlinked relinked-commands relinked-skills relinked-codex relinked-claude-md metadata agents-hooks claude-md; do
    SL="$SCRATCH/settings-link-$kind"; new_target "$SL"
    SL_SETTINGS="$SL/.claude/settings.json"
    SL_RUN=(); SL_ARGS=(); SL_VIA=""
    case "$kind" in
        parent-empty|claude-md) ;;
        unlinked) link_install "$SL" --link --root "$ROOT" -y ;;
        relinked-*) link_install "$SL" --link --root "$DEEP_ROOT" -y ;;
        *) copy_install "$SL" -y ;;
    esac
    case "$kind" in
        outside)
            what="a settings.json link that leaves the checkout"; why="is not a regular file or a link to one inside $SL"
            rm -f "$SL_SETTINGS"; ln -s "$SL_OUTSIDE/shared.json" "$SL_SETTINGS" ;;
        parent)
            what="a settings.json in a .claude outside the checkout"; why="is not in a directory inside $SL"
            mv "$SL/.claude" "$SL_OUTSIDE/claude"; ln -s "$SL_OUTSIDE/claude" "$SL/.claude" ;;
        parent-empty)
            what="a .claude outside the checkout with no settings.json yet"; why="is not in a directory inside $SL"
            mkdir "$SL_OUTSIDE/claude-empty"; ln -s "$SL_OUTSIDE/claude-empty" "$SL/.claude" ;;
        parent-back)
            what="a .claude outside the checkout whose settings.json links back into it"; why="is not in a directory inside $SL"
            mv "$SL_SETTINGS" "$SL/project-settings.json"; ln -s "$SL/project-settings.json" "$SL_SETTINGS"
            mv "$SL/.claude" "$SL_OUTSIDE/claude-back"; ln -s "$SL_OUTSIDE/claude-back" "$SL/.claude" ;;
        removed)
            what="a settings.json link into a copied directory"; why="reached through the copied .claude/skills/repo that linking removes"
            mv "$SL_SETTINGS" "$SL/.claude/skills/repo/config.json"
            ln -s skills/repo/config.json "$SL_SETTINGS" ;;
        through)
            what="a settings.json link through a second link in a copied directory"; why="reached through the copied .claude/skills/repo that linking removes"
            mv "$SL_SETTINGS" "$SL/backing.json"; ln -s "$SL/backing.json" "$SL/.claude/skills/repo/config.json"
            ln -s skills/repo/config.json "$SL_SETTINGS" ;;
        through-newline)
            what="a settings.json link into a copied directory by way of a link whose name ends in a newline"
            why="reached through the copied .claude/skills/repo that linking removes"
            mv "$SL_SETTINGS" "$SL/backing.json"; ln -s "$SL/backing.json" "$SL/.claude/skills/repo/config.json"
            ln -s skills/repo/config.json "$SL/.claude/bridge"$'\n'; ln -s "bridge"$'\n' "$SL_SETTINGS" ;;
        through-newline-bsd)
            # The shorter name is a link too, straight to the file that survives.
            what="the same link beside one of the shorter name, under the readlink of macOS"
            why="reached through the copied .claude/skills/repo that linking removes"
            SL_RUN=(bsd_readlink)
            mv "$SL_SETTINGS" "$SL/backing.json"; ln -s "$SL/backing.json" "$SL/.claude/skills/repo/config.json"
            ln -s ../backing.json "$SL/.claude/bridge"
            ln -s skills/repo/config.json "$SL/.claude/bridge"$'\n'; ln -s "bridge"$'\n' "$SL_SETTINGS" ;;
        unreadable)
            what="a settings.json link that cannot be read"; why="a link on the way to $SL_SETTINGS cannot be read"
            SL_RUN=(unreadable_link .claude/settings.json)
            mv "$SL_SETTINGS" "$SL/backing.json"; ln -s "$SL/backing.json" "$SL/.claude/skills/repo/config.json"
            ln -s skills/repo/config.json "$SL_SETTINGS" ;;
        dotdot)
            what="a settings.json link that climbs out of a copied directory"; why="reached through the copied .claude/skills/repo that linking removes"
            mv "$SL_SETTINGS" "$SL/backing.json"; ln -s skills/repo/../../../backing.json "$SL_SETTINGS" ;;
        unlinked)
            what="a settings.json link that climbs out of the link --no-codex removes"; SL_ARGS=(--no-codex); SL_VIA=.agents/skills/repo ;;
        relinked-commands)
            what="a settings.json link that climbs out of a commands link pointed at another root"; SL_VIA=.claude/commands/repo ;;
        relinked-skills)
            # .claude is a link as well, so the path names our link by another directory.
            what="a settings.json link that climbs out of a skills link pointed at another root"; SL_VIA=.claude/skills/repo
            mv "$SL/.claude" "$SL/config"; ln -s config "$SL/.claude" ;;
        relinked-codex)
            what="a settings.json link that climbs out of a Codex link pointed at another root"; SL_VIA=.agents/skills/repo ;;
        relinked-claude-md)
            # It leads nowhere yet: only from the new root does the climb end at the settings.
            what="a CLAUDE.md link that reaches the settings file once our link is pointed at another root"
            why="CLAUDE.md is reached through the link .claude/skills/repo that linking removes or points elsewhere"
            rm -f "$SL/CLAUDE.md"
            ln -s ".claude/skills/repo/$(climb "$ROOT/repo/stable/skills/repo")${SL##*/}/.claude/settings.json" "$SL/CLAUDE.md" ;;
        metadata)
            what="a settings.json link to the linked metadata file"; why="shares its file with .repo/install-metadata.json, which linking writes for its own use"
            mkdir -p "$SL/.repo"; mv "$SL_SETTINGS" "$SL/.repo/install-metadata.json"
            ln -s ../.repo/install-metadata.json "$SL_SETTINGS" ;;
        agents-hooks)
            what="a settings.json link to the Antigravity hooks file"; why="shares its file with .agents/hooks.json, which linking writes for its own use"
            mv "$SL_SETTINGS" "$SL/.agents/hooks.json"; ln -s ../.agents/hooks.json "$SL_SETTINGS" ;;
        claude-md)
            what="a CLAUDE.md link to a settings.json that does not exist yet"; why="shares its file with CLAUDE.md, which linking writes for its own use"
            ln -s .claude/settings.json "$SL/CLAUDE.md" ;;
    esac
    if [[ -n "$SL_VIA" ]]; then
        why="settings.json is reached through the link $SL_VIA that linking removes or points elsewhere"
        mv "$SL_SETTINGS" "$SL/backing.json"
        ln -s "../$SL_VIA/$(climb "$SL/$SL_VIA")${SL##*/}/backing.json" "$SL_SETTINGS"
        if [[ "$SL_SETTINGS" -ef "$SL/backing.json" ]]; then ok "fixture: $kind settings resolve through $SL_VIA"; else no "fixture: $kind settings resolve through $SL_VIA"; fi
    fi
    SL_FP="$(tree_fingerprint "$SL")"; SL_OUTSIDE_FP="$(tree_fingerprint "$SL_OUTSIDE")"
    ${SL_RUN[@]+"${SL_RUN[@]}"} preview_link "$SL" ${SL_ARGS[@]+"${SL_ARGS[@]}"}
    assert_eq "the preview over $what exits 0 and writes nothing" "no" "$PREVIEW_WROTE"
    assert_contains "...saying why" "$LINK_OUT" "$why"
    assert_contains "...warning that the real run stops" "$LINK_OUT" "The real run stops there and writes nothing"
    assert_not_contains "...and listing no write" "$LINK_OUT" "Would write:"
    ${SL_RUN[@]+"${SL_RUN[@]}"} link_install "$SL" --link --root "$ROOT" -y ${SL_ARGS[@]+"${SL_ARGS[@]}"}
    assert_eq "...and the run refuses it (exit 1)" "1" "$LINK_RC"
    assert_contains "...for the same reason" "$LINK_OUT" "$why"
    assert_eq "...changing nothing in the consumer" "$SL_FP" "$(tree_fingerprint "$SL")"
    assert_eq "...or outside it" "$SL_OUTSIDE_FP" "$(tree_fingerprint "$SL_OUTSIDE")"
done
# A link of ours that the run leaves as it is does not get in the way: the last
# unlinked case re-links with the Codex surface kept, and --no-guard rewrites the file.
SL="$SCRATCH/settings-link-unlinked"
preview_link "$SL" --no-guard
link_install "$SL" --link --root "$ROOT" -y --no-guard
assert_eq "a settings.json link through a link of ours that stays is merged into, as previewed" "0/startup resume/startup resume" \
    "$LINK_RC/$PREVIEWED/$(installed_dispatchers "$SL" "$ROOT/repo/stable/hooks/dispatch.sh")"
if [[ -L "$SL/.claude/settings.json" && "$SL/.claude/settings.json" -ef "$SL/backing.json" ]]; then ok "...and kept"; else no "...and kept"; fi
# The path is used exactly as it is: without the newline that ends this directory's
# name, it is the name of a link to another checkout's settings.
SN="$SCRATCH/settings-newline"; new_target "$SN"; copy_install "$SN" -y
SN_DIR="$SN/cfg"$'\n'; SN_OTHER="$SCRATCH/settings-newline-other"
mkdir "$SN_DIR" "$SN_OTHER"; ln -s "$SN_OTHER" "$SN/cfg"; printf '%s' '{"model":"other"}' >"$SN_OTHER/settings.json"
mv "$SN/.claude/settings.json" "$SN_DIR/settings.json"; ln -s "../cfg"$'\n'"/settings.json" "$SN/.claude/settings.json"
SN_OTHER_FP="$(tree_fingerprint "$SN_OTHER")"
preview_link "$SN"
assert_eq "the preview over a settings directory whose name ends in a newline writes nothing" "no" "$PREVIEW_WROTE"
assert_eq "...or in the directory of the shorter name" "$SN_OTHER_FP" "$(tree_fingerprint "$SN_OTHER")"
link_install "$SN" --link --root "$ROOT" -y
assert_eq "the switch wires the dispatchers into that directory, as previewed" "0/Bash startup resume/Bash startup resume" \
    "$LINK_RC/$PREVIEWED/$(installed_dispatchers "$SN" "$ROOT/repo/stable/hooks/dispatch.sh")"
if [[ -f "$SN_DIR/settings.json" && ! -L "$SN_DIR/settings.json" && "$SN_DIR/settings.json" -ef "$SN/.claude/settings.json" ]]; then
    ok "...through the link, which it keeps"
else
    no "...through the link, which it keeps"
fi
assert_eq "...leaving no copied hook" "0" "$(wired_count "$SN" .claude/skills/repo/hooks/)"
assert_eq "...and writing nothing in the directory of the shorter name" "$SN_OTHER_FP" "$(tree_fingerprint "$SN_OTHER")"

# The same goes for the checkout itself, which is refused under such a name, also
# when a link of another name leads to it.
SNC="$SCRATCH/checkout-newline"; new_target "$SNC"; new_target "$SNC"$'\n'; ln -s "$SNC"$'\n' "$SNC-alias"
for args in --dry-run -y; do
    link_install "$SNC"$'\n' --link --root "$ROOT" "$args"
    assert_eq "--link $args refuses a checkout whose name ends in a newline (exit 1)" "1" "$LINK_RC"
    assert_contains "...saying why" "$LINK_OUT" "the target directory's name ends in a newline"
    link_install "$SNC-alias" --link --root "$ROOT" "$args"
    assert_eq "...and refuses it through a link to it (exit 1)" "1" "$LINK_RC"
    assert_contains "...for the same reason" "$LINK_OUT" "the target directory's name ends in a newline"
done
assert_eq "...writing nothing there, or in the checkout with the shorter name" "" \
    "$(find "$SNC" "$SNC"$'\n' -mindepth 1 -maxdepth 1 ! -name .git)"

# A .claude that is itself a link stays usable while it leads into the checkout.
SLI="$SCRATCH/settings-link-inside"; new_target "$SLI"; mkdir -p "$SLI/config/claude"
ln -s config/claude "$SLI/.claude"; printf '%s' '{"model":"kept"}' >"$SLI/config/claude/settings.json"
preview_link "$SLI"
link_install "$SLI" --link --root "$ROOT" -y
assert_eq "a .claude linked to a directory in the checkout still links, as previewed" "0/Bash startup resume/kept" \
    "$LINK_RC/$PREVIEWED/$(jq -r .model "$SLI/config/claude/settings.json")"
assert_eq "...wiring the file behind it" "$PREVIEWED" "$(installed_dispatchers "$SLI" "$ROOT/repo/stable/hooks/dispatch.sh")"
# So does a checkout named through a link, before it has a .claude at all.
SLV="$SCRATCH/settings-via-link"; new_target "$SLV"; ln -s "$SLV" "$SLV-alias"
link_install "$SLV-alias" --link --root "$ROOT" -y
assert_eq "a first link through a symlinked checkout path exits 0" "0" "$LINK_RC"
assert_eq "...and wires all three dispatchers" "Bash startup resume" "$(installed_dispatchers "$SLV" "$ROOT/repo/stable/hooks/dispatch.sh")"

# The link is resolved again before the hooks are published. Here it is pointed
# at another file of the checkout while the payload links are written: that
# file was never staged, so neither it nor the first one is written.
SW="$SCRATCH/settings-retarget"; new_target "$SW"; mkdir -p "$SW/.claude"
printf '%s\n' '{"model":"first"}' >"$SW/project-settings.json"; printf '%s\n' '{"model":"second"}' >"$SW/other-settings.json"
ln -s ../project-settings.json "$SW/.claude/settings.json"
ln -s ../other-settings.json "$SW/.claude/swap-in"
copy_install "$SW" -y
SW_FIRST="$(cksum <"$SW/project-settings.json")"
LINK_OUT="$(cd "$SW" && swap_after ln .claude/skills/repo "$SW/.claude/settings.json" "$SW/.claude/swap-in" \
    bash "$INSTALL_SH" --link --root "$ROOT" -y "$SW" 2>&1 </dev/null)"; LINK_RC=$?
assert_swapped "$SW/.claude/settings.json"
assert_eq "a settings.json link retargeted during the run stops the link (exit 1)" "1" "$LINK_RC"
assert_contains "...naming the file it was staged from" "$LINK_OUT" "stopped resolving to $SW/project-settings.json"
assert_contains "...and what a re-run needs first" "$LINK_OUT" "Remove its Repo Skills entries by hand"
assert_eq "...without writing the file it was staged from" "$SW_FIRST" "$(cksum <"$SW/project-settings.json")"
assert_eq "...or the file the link names now" '{"model":"second"}' "$(cat "$SW/other-settings.json")"
assert_eq "...or leaving its staging directory behind" "" "$(find "$SW" -name '.settings.*' 2>/dev/null)"
if [[ ! -e "$SW/.repo/install-metadata.json" ]]; then ok "...or recording a linked install"; else no "...or recording a linked install"; fi

# The same checks hold when the re-link has nothing to write, and for the file
# behind the link: what is there now may lack the hooks, hold a save the staged
# copy never saw, or block whoever opens it. In each case the run stops and
# leaves what it found.
SAVED='{"model":"saved-later","other":"keep"}'
for kind in relink-retarget relink-fifo relink-save switch-save first-save-late first-save; do
    SV="$SCRATCH/settings-$kind"; new_target "$SV"; mkdir -p "$SV/.claude"
    SV_LINK="$SV/.claude/settings.json"; SV_BACKING="$SV/project-settings.json"; SV_IN="$SV/.claude/swap-in"
    if [[ "$kind" != first-save* ]]; then
        echo '{"model":"initial"}' >"$SV_BACKING"; ln -s ../project-settings.json "$SV_LINK"
    fi
    case "$kind" in
        relink-*) link_install "$SV" --link --root "$ROOT" -y ;;
        switch-*) copy_install "$SV" -y ;;
    esac
    SV_AT=(ln .claude/skills/repo)
    SV_PATH="$SV_BACKING"; SV_WHY="$SV_BACKING changed while the links were written"; SV_NEXT="left as it is. Re-run install.sh --link"
    case "$kind" in
        relink-retarget)
            what="a re-link whose settings.json link is pointed at a file without the hooks"
            printf '%s' "$SAVED" >"$SV/other-settings.json"; ln -s ../other-settings.json "$SV_IN"
            SV_PATH="$SV_LINK"; SV_WHY="stopped resolving to $SV_BACKING" ;;
        relink-fifo)
            what="a re-link whose settings file becomes a FIFO"; mkfifo "$SV_IN"
            SV_WHY="stopped resolving to $SV_BACKING" ;;
        relink-save) what="a re-link during which the settings file is saved"; printf '%s' "$SAVED" >"$SV_IN" ;;
        switch-save)
            what="a switch during which the settings file is saved"; printf '%s' "$SAVED" >"$SV_IN"
            SV_NEXT="Remove its Repo Skills entries by hand" ;;
        first-save-late)
            # The last comparison of the run's own two files must not come after
            # the last look at the consumer's.
            what="a first link during which settings.json is created after the links"; printf '%s' "$SAVED" >"$SV_IN"
            SV_AT=(cmp /original.json); SV_PATH="$SV_LINK"; SV_WHY="$SV_LINK changed while the links were written" ;;
        first-save)
            what="a first link during which settings.json is created"; printf '%s' "$SAVED" >"$SV_IN"
            SV_PATH="$SV_LINK"; SV_WHY="$SV_LINK changed while the links were written" ;;
    esac
    SV_META="$(cksum <"$SV/.repo/install-metadata.json" 2>/dev/null || echo none)"
    LINK_OUT="$(cd "$SV" && swap_after "${SV_AT[@]}" "$SV_PATH" "$SV_IN" \
        run_bounded 60 bash "$INSTALL_SH" --link --root "$ROOT" -y "$SV" 2>&1 </dev/null)"; LINK_RC=$?
    if [[ "$kind" != first-save* ]]; then assert_swapped "$SV_PATH"; fi
    assert_eq "$what stops (exit 1)" "1" "$LINK_RC"
    assert_contains "...saying what happened to the file" "$LINK_OUT" "$SV_WHY"
    assert_contains "...and what to do next" "$LINK_OUT" "$SV_NEXT"
    if [[ "$kind" == relink-fifo ]]; then
        if [[ -p "$SV_BACKING" ]]; then ok "...without opening or replacing the FIFO"; else no "...without opening or replacing the FIFO"; fi
    else
        assert_eq "...keeping what settings.json holds now" "$SAVED" "$(cat "$SV_LINK")"
    fi
    assert_eq "...recording no new install" "$SV_META" "$(cksum <"$SV/.repo/install-metadata.json" 2>/dev/null || echo none)"
    assert_eq "...and leaving no staging directory behind" "" "$(find "$SV" -name '.settings.*' 2>/dev/null)"
done
# The advice works: with the file left alone, the next run merges into the save.
link_install "$SV" --link --root "$ROOT" -y
assert_eq "a re-run merges the hooks into the saved file" "0/Bash startup resume/saved-later keep" \
    "$LINK_RC/$(installed_dispatchers "$SV" "$ROOT/repo/stable/hooks/dispatch.sh")/$(jq -r '.model + " " + .other' "$SV_LINK")"

# Copying mode 0444 onto the staging file makes mv prompt only on a terminal.
# The preview suppresses that prompt, so the user cannot see why it waits.
RO="$SCRATCH/readonly-settings"; new_target "$RO"; mkdir -p "$RO/.claude"
echo '{"model":"kept"}' >"$RO/.claude/settings.json"
chmod 0444 "$RO/.claude/settings.json"
RO_BEFORE="$(tree_fingerprint "$RO")"
tty_link_install "$RO" --link --root "$ROOT" --dry-run
assert_eq "the preview of read-only settings finishes without terminal input" "0" "$LINK_RC"
assert_eq "...and lists all three dispatchers" "Bash startup resume" "$(previewed_dispatchers "$LINK_OUT")"
assert_eq "...leaving the consumer untouched" "$RO_BEFORE" "$(tree_fingerprint "$RO")"
assert_eq "...including the read-only mode" "$RO/.claude/settings.json" "$(find "$RO/.claude/settings.json" -perm 0444)"
tty_link_install "$RO" --link --root "$ROOT" -y
assert_eq "the link also finishes without terminal input" "0" "$LINK_RC"
assert_eq "...and installs all three dispatchers alongside the original setting" "Bash startup resume/kept" \
    "$(installed_dispatchers "$RO" "$ROOT/repo/stable/hooks/dispatch.sh")/$(jq -r .model "$RO/.claude/settings.json")"
assert_eq "...in a file that is still read-only (repo#1710)" "$RO/.claude/settings.json" "$(find "$RO/.claude/settings.json" -perm 0444)"

COPY_EXTRAS="$SCRATCH/copy-extras"; new_target "$COPY_EXTRAS"; copy_install "$COPY_EXTRAS"
mkdir -p "$COPY_EXTRAS/.agents/skills/repo/references"
for rel in .agents/skills/repo-help/local-notes.txt .agents/skills/repo/references/team.md; do
    echo keep >"$COPY_EXTRAS/$rel"
    link_install "$COPY_EXTRAS" --link --root "$ROOT" --no-codex -y
    assert_eq "copy conversion refuses an unknown file at $rel" "1" "$LINK_RC"
    assert_contains "conversion reports the unknown file" "$LINK_OUT" "$rel"
    assert_eq "conversion preserves the unknown file" "keep" "$(cat "$COPY_EXTRAS/$rel")"
    rm -f "$COPY_EXTRAS/$rel"
done
link_install "$COPY_EXTRAS" --link --root "$ROOT" --no-codex -y
assert_eq "a managed copy converts with --no-codex" "0" "$LINK_RC"
if [[ ! -e "$COPY_EXTRAS/.agents/skills/repo" && ! -e "$COPY_EXTRAS/.agents/skills/repo-help" ]]; then
    ok "--no-codex removes the copied umbrella and per-verb skills"
else no "--no-codex left copied Codex skills"; fi

FOREIGN_LINK="$SCRATCH/foreign-codex-link"; new_target "$FOREIGN_LINK"
mkdir -p "$FOREIGN_LINK/.agents/skills" "$FOREIGN_LINK/hand-authored"
ln -s "$FOREIGN_LINK/hand-authored" "$FOREIGN_LINK/.agents/skills/repo"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$FOREIGN_LINK" >/dev/null
assert_eq "standalone uninstall keeps a foreign skill symlink" "$FOREIGN_LINK/hand-authored" "$(readlink "$FOREIGN_LINK/.agents/skills/repo")"
link_install "$FOREIGN_LINK" --link --root "$ROOT" --no-codex -y
copy_install "$FOREIGN_LINK"
assert_eq "both mode switches preserve a foreign Codex symlink" "$FOREIGN_LINK/hand-authored" "$(readlink "$FOREIGN_LINK/.agents/skills/repo")"
assert_eq "copy mode writes nothing under the foreign link" "" "$(ls -A "$FOREIGN_LINK/hand-authored")"

# Switching linked -> copy is a plain copy install, and leaves no link behind.
link_install "$CG" --link --root "$ROOT" -y --no-guard >/dev/null 2>&1
copy_install "$CG" -y
assert_eq "switching linked -> copy removes the links" "" "$(find "$CG/.claude" "$CG/.agents" -type l 2>/dev/null)"
if [[ -f "$CG/.claude/skills/repo/SKILL.md" && ! -L "$CG/.claude/skills/repo" ]]; then ok "switching linked -> copy restores a real copied skill directory"; else no "switching linked -> copy restores a real copied skill directory"; fi
if [[ ! -e "$CG/.repo/install-metadata.json" ]]; then ok "the linked metadata is removed by the switch"; else no "the linked metadata is removed by the switch"; fi
assert_eq "no linked dispatcher entry survives the switch to copy mode" "" "$(wired_count "$CG" "dispatch.sh" | sed 's/^0$//')"
assert_eq "the copy-mode guard policy carries into copy-mode metadata" "disabled" "$(jq -r .guardHook "$CG/.claude/skills/repo/install-metadata.json" 2>/dev/null)"
assert_contains "the copy-mode CLAUDE.md block states the version again" "$(cat "$CG/CLAUDE.md")" "v$VER"
assert_eq "the switch to copy leaves the link root untouched" "$ROOT_FP" "$(tree_fingerprint "$ROOT")"

# L8: what stays in the consumer states no version and is committed.
assert_not_contains "settings.json states no version" "$(cat "$CS/.claude/settings.json")" "v$VER"
assert_not_contains "the CLAUDE.md block states no version" "$(cat "$CS/CLAUDE.md")" "v$VER"
if [[ -f "$CS/.repo/config.json" && -f "$CS/.repo/install-metadata.json" ]]; then
    ok "consumer config and metadata live in .repo/, outside every linked directory"
else
    no "consumer config and metadata live in .repo/, outside every linked directory"
fi
assert_eq "nothing under the consumer's .repo is a link into the root" "" "$(find "$CS/.repo" -type l 2>/dev/null)"
[[ "$FAIL" -eq "$L7_FAIL" ]] && { L7=yes; L8=yes; }

# ---------------------------------------------------------------------------
echo ""
echo "-- review regressions: uninstall safety, host serialization, flag validation, layout --"

# (1) A linked uninstall removes links and wiring it owns; a real directory where
# a link belongs is the consumer's own and is reported, never deleted.
RD="$SCRATCH/consumer-realdirs"; new_target "$RD"
link_install "$RD" --link --root "$ROOT" -y
for rel in .claude/skills/repo .claude/commands/repo .agents/skills/repo; do
    rm -f "$RD/$rel"; mkdir -p "$RD/$rel"
done
mkdir -p "$RD/.agents/skills/repo-readme"
for slug in repo repo-readme; do
    cp "$ROOT/repo/stable/codex-skills/$slug/SKILL.md" "$RD/.agents/skills/$slug/SKILL.md"
done
preserved=(.claude/skills/repo .claude/commands/repo .agents/skills/repo .agents/skills/repo-readme)
for rel in "${preserved[@]}"; do printf 'notes for %s\n' "$rel" >"$RD/$rel/team-notes.md"; done
for run in 1 2; do
    UN_OUT="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$RD" 2>&1)"; UN_RC=$?
    assert_eq "linked uninstall over preserved directories exits 0 on run $run" "0" "$UN_RC"
    for rel in "${preserved[@]}"; do
        assert_eq "uninstall $run preserves $rel/team-notes.md" "notes for $rel" "$(cat "$RD/$rel/team-notes.md" 2>/dev/null)"
    done
    assert_contains "uninstall $run reports the files it preserved" "$UN_OUT" "team-notes.md"
    assert_eq "uninstall $run leaves no dispatcher entries" "0" "$(wired_count "$RD" dispatch.sh || true)"
    assert_eq "uninstall $run leaves no installed metadata" "" "$(find "$RD/.repo" -name install-metadata.json)"
done
for rel in "${preserved[@]}"; do mv "$RD/$rel" "$SCRATCH/saved-${rel//\//-}"; done
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$RD" >/dev/null
assert_eq "cleanup after moving the directories removes the receipt" "" "$(find "$RD/.repo" -type f 2>/dev/null)"

# The same directories may arrive while the prompt is open. The preview did not
# see them, so the record has to come from the tree as it is once confirmed.
# Without it the second run takes them for a copy install and deletes the notes.
real_codex_dir() {  # <target> <slug> — a marked skill directory with local notes
    rm -f "$1/.agents/skills/$2"; mkdir -p "$1/.agents/skills/$2"
    cp "$ROOT/repo/stable/codex-skills/$2/SKILL.md" "$1/.agents/skills/$2/SKILL.md"
    printf 'notes for %s\n' "$2" >"$1/.agents/skills/$2/team-notes.md"
}
swap_router() { real_codex_dir "$1" repo; }
add_command() { real_codex_dir "$1" repo-help; }
for change in swap_router:repo add_command:repo-help; do
    slug="${change#*:}"; PW="$SCRATCH/prompt-$slug"; new_target "$PW"
    link_install "$PW" --link --root "$ROOT" -y
    uninstall_during_prompt "$PW" "${change%:*}"
    assert_eq "uninstall with $slug made real during the prompt exits 0" "0" "$UN_RC"
    assert_contains "...and reports it as left in place" "$UN_OUT" "Left .agents/skills/$slug/ in place"
    if [[ -f "$PW/.repo/linked-uninstall-preserved" ]]; then ok "...and records that it was preserved"; else no "...and records that it was preserved" "$UN_OUT"; fi
    assert_eq "...and removes every link" "" "$(find "$PW/.claude" "$PW/.agents" -type l 2>/dev/null)"
    HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$PW" >/dev/null 2>&1
    assert_eq "a second uninstall keeps the notes in $slug" "notes for $slug" "$(cat "$PW/.agents/skills/$slug/team-notes.md" 2>/dev/null)"
done
# The parent can become a link in that window as well. Nothing behind it is then
# removed or recorded, although the preview listed this checkout's own link.
link_parent() { mv "$1/.agents/skills" "$1/skills-aside"; ln -s "$PW_SHARED" "$1/.agents/skills"; }
PW_SHARED="$SCRATCH/prompt-shared"; mkdir -p "$PW_SHARED"
ln -s "$ROOT/repo/stable/codex-skills" "$PW_SHARED/repo"
PW="$SCRATCH/prompt-parent"; new_target "$PW"
link_install "$PW" --link --root "$ROOT" -y
uninstall_during_prompt "$PW" link_parent
assert_eq "uninstall with .agents/skills linked during the prompt exits 0" "0" "$UN_RC"
assert_contains "...and names the link it left" "$UN_OUT" "Left .agents/skills in place: it is a symlink"
assert_eq "...and keeps the channel link behind it" "$ROOT/repo/stable/codex-skills" "$(readlink "$PW_SHARED/repo")"

# Nor do the answers hold once removal has begun. Each of these changes the tree
# after the Claude surface is gone and before the Codex one is looked at.
late_uninstall() {  # <target> <path-in-target> — swap in $SCRATCH/swap-in, output in UN_OUT
    UN_OUT="$(swap_after rm .claude/commands/repo "$1/$2" "$SCRATCH/swap-in" bash "$UNINSTALL_SH" -y "$1" 2>&1)"; UN_RC=$?
    assert_swapped "$1/$2"
    assert_eq "uninstall with $2 replaced after the Claude cleanup exits 0" "0" "$UN_RC"
}
unmarked_skill() { mkdir -p "$1"; echo 'by hand' >"$1/SKILL.md"; echo 'local notes' >"$1/team-notes.md"; }
LATE_SHARED="$SCRATCH/late-shared"; unmarked_skill "$LATE_SHARED/repo"
LATE_FP="$(tree_fingerprint "$LATE_SHARED")"
LATE="$SCRATCH/late-parent"; new_target "$LATE"; copy_install "$LATE" --skills=help
ln -s "$LATE_SHARED" "$SCRATCH/swap-in"
late_uninstall "$LATE" .agents/skills
assert_contains "...names the link" "$UN_OUT" "Left .agents/skills in place: it is a symlink"
assert_eq "...and deletes nothing behind it" "$LATE_FP" "$(tree_fingerprint "$LATE_SHARED")"
LATE="$SCRATCH/late-router"; new_target "$LATE"; copy_install "$LATE" --skills=help
unmarked_skill "$SCRATCH/swap-in"
late_uninstall "$LATE" .agents/skills/repo
assert_eq "...and keeps an unmarked skill that took the router's place" "$LATE_FP" \
    "$(rm -rf "$LATE/.agents/skills/repo.aside"; tree_fingerprint "$LATE/.agents/skills")"
LATE="$SCRATCH/late-agents"; new_target "$LATE"; copy_install "$LATE" --skills=help
mkdir -p "$SCRATCH/late-empty/skills"; ln -s "$SCRATCH/late-empty" "$SCRATCH/swap-in"
late_uninstall "$LATE" .agents
if [[ -d "$SCRATCH/late-empty/skills" ]]; then ok "...and does not prune an empty directory behind the link"; else no "...and does not prune an empty directory behind the link"; fi
LATE="$SCRATCH/late-channel"; new_target "$LATE"; link_install "$LATE" --link --root "$ROOT" -y
ln -s "$PW_SHARED" "$SCRATCH/swap-in"
late_uninstall "$LATE" .agents/skills
assert_eq "...and keeps the channel link behind it" "$ROOT/repo/stable/codex-skills" "$(readlink "$PW_SHARED/repo")"
# In a linked install the directory is kept, so a second run has to know that.
for slug in repo repo-help; do
    LATE="$SCRATCH/late-real-$slug"; new_target "$LATE"; link_install "$LATE" --link --root "$ROOT" -y
    mkdir -p "$SCRATCH/late-build/.agents/skills" "$LATE/.agents/skills/$slug"
    real_codex_dir "$SCRATCH/late-build" "$slug"
    mv "$SCRATCH/late-build/.agents/skills/$slug" "$SCRATCH/swap-in"
    [[ "$slug" == repo ]] || echo 'no marker yet' >"$LATE/.agents/skills/$slug/SKILL.md"
    late_uninstall "$LATE" ".agents/skills/$slug"
    HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$LATE" >/dev/null 2>&1
    assert_eq "...and a second uninstall keeps the notes in $slug" "notes for $slug" "$(cat "$LATE/.agents/skills/$slug/team-notes.md" 2>/dev/null)"
done

# A remaining link still proves the mode if the metadata disappeared first.
# Creating a receipt must not replace an unrelated consumer file at its path.
partial="$SCRATCH/no-metadata-real-directory"; new_target "$partial"
link_install "$partial" --link --root "$ROOT" -y
rm "$partial/.repo/install-metadata.json" "$partial/.claude/commands/repo"
mkdir "$partial/.claude/commands/repo"
echo 'local notes' >"$partial/.claude/commands/repo/team-notes.md"
receipt="$partial/.repo/linked-uninstall-preserved"
echo 'consumer file' >"$receipt"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$partial" >/dev/null 2>&1
assert_eq "a receipt name collision refuses uninstall" "1" "$?"
assert_eq "...and leaves the consumer file intact" "consumer file" "$(cat "$receipt")"
assert_eq "...before removing the remaining links" "2" "$(find "$partial" -type l | wc -l | tr -d ' ')"
mv "$receipt" "$SCRATCH/consumer-receipt"
for run in 1 2; do
    HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$partial" >/dev/null
    assert_eq "metadata-less uninstall $run succeeds" "0" "$?"
    assert_eq "...and preserves the real directory" "local notes" "$(cat "$partial/.claude/commands/repo/team-notes.md" 2>/dev/null)"
done
mv "$partial/.claude/commands/repo" "$SCRATCH/consumer-notes"
copy_install "$partial"
assert_eq "a fresh copy install clears the receipt" "" "$(find "$partial" -name linked-uninstall-preserved)"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$partial" >/dev/null
assert_eq "the subsequent copy uninstall removes its payload" "" "$(find "$partial/.claude" "$partial/.agents" -name 'repo*' 2>/dev/null)"

# Losing one link does not stop cleanup.
for rel in .claude/skills/repo .claude/commands/repo .agents/skills/repo; do
    partial="$SCRATCH/partial-${rel//\//-}"; new_target "$partial"
    link_install "$partial" --link --root "$ROOT" -y
    rm "$partial/$rel"
    UN_OUT="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$partial" 2>&1)"; UN_RC=$?
    assert_eq "uninstall with $rel already missing exits 0" "0" "$UN_RC"
    assert_eq "...removes the remaining links" "" "$(find "$partial" -type l)"
    assert_eq "...removes every dispatcher entry" "0" "$(wired_count "$partial" dispatch.sh || true)"
    assert_eq "...removes linked metadata" "" "$(find "$partial" -name install-metadata.json)"
done

# Hold the same kernel lock a host writer takes. Readiness is signalled only
# after acquisition. Killing the holder releases it to all queued operations.
hold_host_lock() {
    local root="$1" ready="$2" tick
    python3 - "$root" "$ready" <<'PY' &
import fcntl, os, pathlib, sys, time
fd = os.open(sys.argv[1], os.O_RDONLY)
fcntl.flock(fd, fcntl.LOCK_EX)
pathlib.Path(sys.argv[2]).touch()
time.sleep(60)
PY
    HOLDER=$!
    for ((tick=0; tick<100; tick++)); do
        [[ -f "$ready" ]] && return 0
        sleep 0.05
    done
    no "test process acquired host lock" "$root"
    return 1
}

HL="$SCRATCH/hostlock"; new_root "$HL"
host_install "$HL" --channel stable
SV="$SCRATCH/src-lock"; new_source_copy "$SV" "9.9.1"
hold_host_lock "$HL" "$SCRATCH/holder-ready"
(HOME="$FAKE_HOME" bash "$SV/install.sh" --host --root "$HL" >"$SCRATCH/lock-install.out" 2>&1 </dev/null) & P1=$!
(HOME="$FAKE_HOME" bash "$INSTALL_SH" --host --root "$HL" --prune >"$SCRATCH/lock-prune.out" 2>&1 </dev/null) & P2=$!
(HOME="$FAKE_HOME" bash "$INSTALL_SH" --host --root "$HL" --activate "$VER" --channel canary >"$SCRATCH/lock-activate.out" 2>&1 </dev/null) & P3=$!
sleep 1
if kill -0 "$P1" "$P2" "$P3" 2>/dev/null && [[ ! -d "$HL/repo/versions/9.9.1" && ! -L "$HL/repo/canary" ]]; then
    ok "install, activation and prune wait while the host lock is held"
else
    no "install, activation and prune wait while the host lock is held"
fi
kill -KILL "$HOLDER"; wait "$HOLDER" 2>/dev/null
for pid in "$P1" "$P2" "$P3"; do
    wait "$pid"; assert_eq "waiting host operation $pid succeeds after the holder dies" "0" "$?"
done
HR="$SCRATCH/hostrace"; new_root "$HR"
hold_host_lock "$HR" "$SCRATCH/race-holder-ready"
waiters=()
for ((i=0; i<8; i++)); do
    HOME="$FAKE_HOME" bash "$INSTALL_SH" --host --root "$HR" >"$SCRATCH/race-$i.out" 2>&1 </dev/null &
    waiters+=("$!")
done
sleep 1
assert_eq "waiting installers leave the root empty" "" "$(find "$HR" -mindepth 1)"
kill -KILL "$HOLDER"; wait "$HOLDER" 2>/dev/null
for pid in "${waiters[@]}"; do
    wait "$pid"; assert_eq "concurrent installer $pid succeeds on recovery" "0" "$?"
done
assert_eq "exactly one installer published the version" "1" "$(grep -l 'Wrote version tree' "$SCRATCH"/race-*.out | wc -l | tr -d ' ')"
assert_eq "no competing staging tree was published" "" "$(find "$HR" -name '.staging-*')"
host_install "$HR"
assert_eq "an ordinary host install after concurrent recovery verifies the tree" "0" "$HOST_RC"
assert_contains "...and reports it unchanged" "$HOST_OUT" "unchanged"

# (4) Host-only flags never fall through to a copy-mode install.
FC="$SCRATCH/consumer-flags"; new_target "$FC"
link_install "$FC" --link --root "$ROOT" -y
FC_FP="$(tree_fingerprint "$FC")"
for flags in "--prune -y" "--activate $VER --channel stable" "--channel stable" "--root $ROOT"; do
    # shellcheck disable=SC2086
    FOUT="$(cd "$FC" && HOME="$FAKE_HOME" bash "$INSTALL_SH" $flags "$FC" 2>&1 </dev/null)"; FRC=$?
    if [[ "$FRC" -ne 0 ]]; then ok "'install.sh $flags <consumer>' is refused (exit $FRC)"; else no "'install.sh $flags <consumer>' is refused" "$FOUT"; fi
    assert_eq "...and the linked consumer is untouched after '$flags'" "$FC_FP" "$(tree_fingerprint "$FC")"
done
host_install "$HL" --list --prune --dry-run
if [[ "$HOST_RC" -ne 0 ]]; then ok "--host --list --prune is refused as conflicting actions"; else no "--host --list --prune is refused as conflicting actions" "$HOST_OUT"; fi
host_install "$HL" --list --activate "$VER" --channel stable
if [[ "$HOST_RC" -ne 0 ]]; then ok "--host --list --activate is refused as conflicting actions"; else no "--host --list --activate is refused as conflicting actions" "$HOST_OUT"; fi

# (5) A channel at a layout this installer does not write is refused before the
# consumer changes, and the resync repair command names the configured root.
LR="$SCRATCH/layoutroot"; new_root "$LR"
host_install "$LR" --channel stable
LC1="$SCRATCH/consumer-layout"; new_target "$LC1"
link_install "$LC1" --link --root "$LR" -y
assert_eq "linking at the matching layout succeeds" "0" "$LINK_RC"
chmod u+w "$LR/repo/stable/" "$LR/repo/stable/layout_version"
printf '2\n' >"$LR/repo/stable/layout_version"
RS_OUT="$(cd "$LC1" && bash "$LC1/.claude/skills/repo/scripts/resync-installed.sh" --source "$REPO_ROOT" 2>&1)"; RS_RC=$?
assert_eq "resync against a newer channel layout exits 2" "2" "$RS_RC"
assert_contains "the repair command carries the configured --root" "$RS_OUT" "--root $LR"
LC2="$SCRATCH/consumer-layout-new"; new_target "$LC2"
link_install "$LC2" --link --root "$LR" -y
if [[ "$LINK_RC" -ne 0 ]]; then ok "--link against a layout-2 channel is refused"; else no "--link against a layout-2 channel is refused" "$LINK_OUT"; fi
assert_eq "...before any link is written" "" "$(find "$LC2/.claude" "$LC2/.agents" "$LC2/.repo" 2>/dev/null)"
assert_contains "...naming both layouts" "$LINK_OUT" "layout 2"

for marker_state in empty missing unreadable; do
    case "$marker_state" in
        empty) : >"$LR/repo/stable/layout_version" ;;
        missing) rm "$LR/repo/stable/layout_version" ;;
        unreadable)
            printf '1\n' >"$LR/repo/stable/layout_version"
            chmod 000 "$LR/repo/stable/layout_version"
            [[ ! -r "$LR/repo/stable/layout_version" ]] || continue ;;
    esac
    before="$(tree_fingerprint "$LC2")"
    link_install "$LC2" --link --root "$LR" -y
    assert_eq "--link rejects a $marker_state layout marker" "1" "$LINK_RC"
    assert_contains "...identifying the channel marker" "$LINK_OUT" "$LR/repo/stable/layout_version"
    assert_eq "...before writing any consumer files" "$before" "$(tree_fingerprint "$LC2")"
    assert_eq "...or creating any install directories" "" "$(find "$LC2" -mindepth 1 -maxdepth 1 ! -name .git)"
done

# ---------------------------------------------------------------------------
echo ""
echo "-- the conformance table matches what was just derived --"
# Columns are | # | loom | anvil | repo | squad |, so awk field 5 is `repo`.
documented_repo_cell() {  # <L1..L8> -> "yes" | "no" | "" (row not found)
    local cell
    cell="$(awk -F'|' -v id="$1" '
        $2 ~ ("^ " id " ") { gsub(/^[ \t]+|[ \t]+$/, "", $5); print $5; exit }
    ' "$CONTRACT")"
    case "$cell" in
        "")   echo "" ;;
        ✅*)  echo "yes" ;;
        *)    echo "no" ;;
    esac
}
for id in L1 L2 L3 L4 L5 L6 L7 L8; do
    documented="$(documented_repo_cell "$id")"
    derived="${!id}"
    if [[ -z "$documented" ]]; then
        no "$id has a row in the linked conformance table"
    else
        assert_eq "$id: table says '$documented', tree says '$derived'" "$derived" "$documented"
    fi
done
CT="$(cat "$CONTRACT")"
for id in L1 L2 L3 L4 L5 L6 L7 L8; do
    assert_contains "the contract has a section for $id" "$CT" "### $id"
done
assert_contains "the contract documents the three links (the Codex parent holds repo/ and every repo-<verb>/)" "$CT" "<link-root>/repo/<channel>/codex-skills"
assert_contains "the contract documents the consumer-owned metadata home" "$CT" ".repo/install-metadata.json"
assert_contains "the contract documents the consumer-owned config home" "$CT" ".repo/config.json"
assert_contains "the contract names the suite that re-derives the linked column" "$CT" "test-linked-install.sh"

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
