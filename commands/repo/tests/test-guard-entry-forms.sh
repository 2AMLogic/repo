#!/usr/bin/env bash
# Quoted vs unquoted guard-destructive.sh entry handling (repo#798).
#
# Usage: ./commands/repo/tests/test-guard-entry-forms.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# When install.sh defers to another guard, or uninstall.sh removes ours,
# a quoted command used to stay wired to a deleted script. Both forms must
# be removed, other hooks in the same matcher kept, and a re-run be a no-op.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
source "$SCRIPT_DIR/lib/assert.sh"
source "$SCRIPT_DIR/lib/git-fixture.sh"
git_fixture_scrub_env

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT
FAKE_HOME="$SCRATCH/home"; mkdir -p "$FAKE_HOME"

OURS='${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/guard-destructive.sh'
OTHER='${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh'
UNRELATED='${CLAUDE_PROJECT_DIR}/tools/other-hook.sh'

# fixture <dir> <our-command-string> [with-other-guard: yes|no]
fixture() {
    local t="$1" ours="$2" other="${3:-yes}"
    mkdir -p "$t"; git_fixture_init "$t"
    HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$t" >/dev/null 2>&1 </dev/null
    mkdir -p "$t/.claude"
    if [[ "$other" == yes ]]; then
        jq -n --arg o "$ours" --arg l "$OTHER" --arg u "$UNRELATED" '
          {hooks:{PreToolUse:[{matcher:"Bash",hooks:[
            {type:"command",command:$l},{type:"command",command:$o},{type:"command",command:$u}]}]}}' \
          >"$t/.claude/settings.json"
    else
        jq -n --arg o "$ours" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:$o}]}]}}' \
          >"$t/.claude/settings.json"
    fi
}

cmds() { jq -r '[.hooks.PreToolUse[]?.hooks[]?.command] | join("\n")' "$1/.claude/settings.json"; }

for form in unquoted quoted; do
    if [[ "$form" == quoted ]]; then C="\"$OURS\""; else C="$OURS"; fi
    echo ""; echo "-- $form entry --"

    # install.sh deferral heal: another guard is wired, ours must go.
    T="$SCRATCH/inst-$form"; fixture "$T" "$C" yes
    HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null
    OUT="$(cmds "$T")"
    assert_not_contains "install heal removes the $form entry" "$OUT" "skills/repo/hooks/guard-destructive.sh"
    assert_contains "install heal keeps the other guard" "$OUT" "$OTHER"
    assert_contains "install heal keeps unrelated hooks" "$OUT" "$UNRELATED"
    BEFORE="$(cksum <"$T/.claude/settings.json")"
    HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null
    assert_eq "install re-run is a no-op on settings.json ($form)" "$BEFORE" "$(cksum <"$T/.claude/settings.json")"

    # Our entry alone: not mistaken for "another guard", not duplicated.
    T="$SCRATCH/solo-$form"; fixture "$T" "$C" no
    HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null
    N="$(jq '[.hooks.PreToolUse[]?.hooks[]?] | length' "$T/.claude/settings.json")"
    assert_eq "install keeps exactly one guard entry when only ours is wired ($form)" "1" "$N"
    # Entry count alone passes on the unfixed tree too (it mis-sees our own entry
    # as foreign, defers, and deletes the script while the entry survives), so
    # also require the guard script to still be present (repo#837).
    if [[ -f "$T/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then SE=yes; else SE=no; fi
    assert_eq "install keeps the guard script when only ours is wired ($form)" "yes" "$SE"

    # uninstall.sh
    T="$SCRATCH/uninst-$form"; fixture "$T" "$C" yes
    ( cd "$T" && HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" -y "$T" >/dev/null 2>&1 </dev/null )
    OUT="$(cmds "$T")"
    assert_not_contains "uninstall removes the $form entry" "$OUT" "skills/repo/hooks/guard-destructive.sh"
    assert_contains "uninstall keeps the other guard" "$OUT" "$OTHER"
    assert_contains "uninstall keeps unrelated hooks" "$OUT" "$UNRELATED"

    # SessionStart handoff entry (repo#837): the same two forms must be
    # recognised by the uninstall listing and by a reinstall (no duplicate).
    ss_cmds() { jq -r '[.hooks.SessionStart[]?.hooks[]?.command] | join("\n")' "$1/.claude/settings.json"; }
    # Rewrite every SessionStart command that is ours into the form under test.
    requote() {
        local f="$1/.claude/settings.json" tmp
        tmp="$(mktemp)"
        jq --arg q "$2" '(.hooks.SessionStart[]?.hooks[]?.command |= (
            if test("session-start-handoff\\.sh") then (gsub("^\"|\"$"; "") | if $q == "quoted" then "\"" + . + "\"" else . end) else . end))' \
          "$f" >"$tmp" && mv "$tmp" "$f"
    }

    T="$SCRATCH/ss-inst-$form"; mkdir -p "$T"; git_fixture_init "$T"
    HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null
    requote "$T" "$form"
    SS_BEFORE_N="$(jq '[.hooks.SessionStart[]?.hooks[]?] | length' "$T/.claude/settings.json")"
    assert_contains "SessionStart fixture carries the $form command" "$(ss_cmds "$T")" "session-start-handoff.sh"
    SS_BEFORE="$(cksum <"$T/.claude/settings.json")"
    INST_OUT="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" 2>&1 </dev/null)"
    # Unfixed, the quoted entry is not recognised as ours and install reports
    # "deferring to it" (a foreign hook) instead of "already wired".
    assert_contains "reinstall recognises the $form SessionStart entry as already wired" "$INST_OUT" "SessionStart handoff hook already wired"
    assert_not_contains "reinstall does not treat the $form SessionStart entry as foreign" "$INST_OUT" "A handoff SessionStart hook is already wired"
    SS_AFTER_N="$(jq '[.hooks.SessionStart[]?.hooks[]?] | length' "$T/.claude/settings.json")"
    assert_eq "reinstall does not duplicate the $form SessionStart entry" "$SS_BEFORE_N" "$SS_AFTER_N"
    if [[ "$form" == quoted ]]; then
        assert_eq "reinstall leaves SessionStart $form settings.json untouched" "$SS_BEFORE" "$(cksum <"$T/.claude/settings.json")"
    else
        # A bare entry is rewritten to the quoted form (see the section below),
        # once: the next reinstall changes nothing.
        assert_eq "reinstall quotes every bare SessionStart entry" "" "$(ss_cmds "$T" | grep -v '^"' || true)"
        SS_HEALED="$(cksum <"$T/.claude/settings.json")"
        HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null
        assert_eq "a second reinstall leaves the healed settings.json untouched" "$SS_HEALED" "$(cksum <"$T/.claude/settings.json")"
    fi

    T="$SCRATCH/ss-uninst-$form"; mkdir -p "$T"; git_fixture_init "$T"
    HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null
    requote "$T" "$form"
    OUT="$( cd "$T" && HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" -y "$T" 2>&1 </dev/null )"
    assert_contains "uninstall lists the $form SessionStart entry" "$OUT" "  .claude/settings.json SessionStart handoff entry"
    assert_not_contains "uninstall removes the $form SessionStart entry" "$(ss_cmds "$T")" "session-start-handoff.sh"
done

# -- our hook commands are written quoted --
# A hook command is run by a shell. Written bare, ${CLAUDE_PROJECT_DIR}/... is
# split at the first space of a checkout path that has one, the shell tries to
# run the part before it, and the hook never starts: no handoff note, and for
# the guard no guard. Fleet Judges reproduced this on the Repo Skills install
# PRs of 2026-12-04 (e.g. 2AMLogic/gf180-rcosc#589).
echo ""; echo "-- hook commands are quoted, and run in a path with a space --"
all_cmds() { jq -r '[.hooks.PreToolUse[]?.hooks[]?.command?, .hooks.SessionStart[]?.hooks[]?.command?] | join("\n")' "$1/.claude/settings.json"; }

T="$SCRATCH/dir with space/fresh"; mkdir -p "$T"; git_fixture_init "$T"
HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null
assert_eq "a fresh install wires three hook commands" "3" "$(all_cmds "$T" | grep -c .)"
assert_eq "a fresh install writes every hook command quoted" "" "$(all_cmds "$T" | grep -v '^".*"$' || true)"

SS_CMD="$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$T/.claude/settings.json")"
GUARD_CMD="$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$T/.claude/settings.json")"
run_hook() { ( cd "$T" && CLAUDE_PROJECT_DIR="$T" HOME="$FAKE_HOME" bash -c "$1" <<<"$2" >/dev/null 2>&1 ); echo $?; }
assert_eq "the quoted SessionStart command starts in a path with a space" "0" "$(run_hook "$SS_CMD" '{"source":"startup"}')"
assert_eq "the quoted guard command starts in a path with a space" "0" \
    "$(run_hook "$GUARD_CMD" '{"tool_name":"Bash","tool_input":{"command":"true"}}')"
BARE_RC="$(run_hook "${SS_CMD//\"/}" '{"source":"startup"}')"
if [[ "$BARE_RC" == 126 || "$BARE_RC" == 127 ]]; then ok "the bare form of the same command cannot start there"
else no "the bare form of the same command cannot start there" "exit $BARE_RC"; fi

# An install made by an earlier installer: bare entries, next to someone else's.
jq --arg u "$UNRELATED" '
    (.hooks.PreToolUse[]?.hooks[]?.command, .hooks.SessionStart[]?.hooks[]?.command) |= gsub("^\"|\"$"; "") |
    .hooks.SessionStart += [{matcher: "startup", hooks: [{type: "command", command: $u}]}]
  ' "$T/.claude/settings.json" >"$SCRATCH/bare.json"
SETTINGS="$T/.claude/settings.json"
for layout in regular symlink; do
    BACKING="$SETTINGS"
    if [[ "$layout" == symlink ]]; then
        BACKING="$T/project-settings.json"
        mv "$SETTINGS" "$BACKING"
        ln -s ../project-settings.json "$SETTINGS"
    fi
    cp "$SCRATCH/bare.json" "$BACKING" && chmod 0640 "$BACKING"
    assert_eq "$layout fixture starts with bare commands" "" "$(all_cmds "$T" | grep '^"' || true)"

    for pass in first second; do
        HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null || no "$layout $pass reinstall" "exit $?"
        if [[ "$layout" == symlink ]]; then
            assert_eq "$pass reinstall preserves the relative settings link" "../project-settings.json" "$(readlink "$SETTINGS")"
        fi
        assert_eq "$layout $pass reinstall preserves mode 0640" "$BACKING" "$(find "$BACKING" -perm 0640)"
        assert_eq "$layout $pass reinstall quotes our three bare commands" "3" "$(all_cmds "$T" | grep -c '^".*skills/repo/hooks/.*"$')"
        assert_contains "$layout $pass reinstall keeps the foreign bare command" "$(all_cmds "$T")" "$UNRELATED"
        assert_not_contains "$layout $pass reinstall does not quote the foreign command" "$(all_cmds "$T")" "\"$UNRELATED\""
        assert_eq "$layout $pass reinstall adds no entry while healing" "4" "$(all_cmds "$T" | grep -c .)"
        if [[ "$pass" == first ]]; then
            HEALED="$(cksum <"$BACKING")"
        else
            assert_eq "$layout second reinstall leaves the backing file byte-identical" "$HEALED" "$(cksum <"$BACKING")"
        fi
    done
done

# An external or dangling settings link cannot be migrated within this checkout.
for outside in "$SCRATCH/bare.json" "$SCRATCH/missing.json"; do
    ln -sfn "$outside" "$SETTINGS"
    BEFORE="$(cksum <"$SCRATCH/bare.json")"
    INST_OUT="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" 2>&1 </dev/null)" || no "reinstall with link to $outside" "exit $?"
    assert_contains "reinstall reports the skipped settings migration" "$INST_OUT" "Skipping hook settings"
    assert_eq "reinstall preserves the external link" "$outside" "$(readlink "$SETTINGS")"
    assert_eq "reinstall leaves the external settings byte-identical" "$BEFORE" "$(cksum <"$SCRATCH/bare.json")"
done
if [[ -e "$SCRATCH/missing.json" ]]; then
    no "reinstall leaves the dangling link target absent" "$SCRATCH/missing.json"
else
    ok "reinstall leaves the dangling link target absent"
fi

ln -sfn "$SCRATCH/bare.json" "$SETTINGS"
BEFORE="$(cksum <"$SCRATCH/bare.json")"
OUT="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" -y "$T" 2>&1 </dev/null)" || no "uninstall with external link" "$OUT"
assert_contains "uninstall warns about the external link" "$OUT" "Skipping hook settings"
assert_not_contains "uninstall does not claim to remove external hooks" "$OUT" "from .claude/settings.json"
assert_eq "uninstall preserves the external link" "$SCRATCH/bare.json" "$(readlink "$SETTINGS")"
assert_eq "uninstall leaves external settings byte-identical" "$BEFORE" "$(cksum <"$SCRATCH/bare.json")"

echo ""; echo "-- uninstall restores the consumer's settings --"
# A malformed hook ahead of ours must neither hide it nor be removed. Share
# the Bash group with another command and keep a separate empty group intact.
ORIGINAL="$(jq -ncS --arg u "$UNRELATED" '{custom:"keep", hooks:{PreToolUse:[
    {matcher:"Other", hooks:["bad", {command:42}]},
    {matcher:"Bash", hooks:[{type:"command", command:$u}]}, {matcher:"Edit", hooks:[]}]}}')"
for layout in regular symlink; do
    T="$SCRATCH/dir with space/uninstall-$layout"
    mkdir -p "$T/.claude"; git_fixture_init "$T"
    SETTINGS="$T/.claude/settings.json"
    BACKING="$SETTINGS"
    if [[ "$layout" == symlink ]]; then
        BACKING="$T/project-settings.json"
        ln -s ../project-settings.json "$SETTINGS"
    fi
    printf '%s\n' "$ORIGINAL" >"$BACKING"
    chmod 0640 "$BACKING"
    HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null || no "$layout install" "exit $?"
    assert_eq "$layout install wires the guard and both handoff commands" "3" "$(all_cmds "$T" | grep -c 'skills/repo/hooks/')"
    OUT="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" -y "$T" 2>&1 </dev/null)" || no "$layout uninstall" "$OUT"
    assert_contains "$layout preview still lists the guard" "$OUT" "PreToolUse guard entry"
    if [[ "$layout" == symlink ]]; then
        assert_eq "uninstall preserves the relative settings link" "../project-settings.json" "$(readlink "$SETTINGS")"
    fi
    assert_eq "$layout uninstall preserves mode 0640" "$BACKING" "$(find "$BACKING" -perm 0640)"
    assert_eq "$layout uninstall removes only our hooks from the backing file" "$ORIGINAL" "$(jq -cS . "$BACKING")"
done

for scenario in invalid foreign-only; do
    T="$SCRATCH/uninstall-$scenario"; mkdir -p "$T"; git_fixture_init "$T"
    HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null || no "$scenario install" "exit $?"
    SETTINGS="$T/.claude/settings.json"
    if [[ "$scenario" == invalid ]]; then
        printf '{' >>"$SETTINGS"
    else
        printf '%s\n' "$ORIGINAL" >"$SETTINGS"
    fi
    BEFORE="$(cksum <"$SETTINGS")"
    OUT="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" -y "$T" 2>&1 </dev/null)" || no "$scenario uninstall" "$OUT"
    assert_eq "uninstall leaves $scenario settings byte-identical" "$BEFORE" "$(cksum <"$SETTINGS")"
done

echo ""; echo "-- uninstall checks the settings again after the prompt --"
T="$SCRATCH/uninstall-retarget"; mkdir -p "$T"; git_fixture_init "$T"
HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null || no "retarget install" "exit $?"
SETTINGS="$T/.claude/settings.json"
mv "$SETTINGS" "$T/settings-a.json"; cp "$T/settings-a.json" "$T/settings-b.json"
ln -s ../settings-a.json "$SETTINGS"
BEFORE="$(cksum <"$T/settings-a.json")"
PAYLOAD="$(find "$T/.claude/skills/repo" "$T/.claude/commands/repo" -type f | LC_ALL=C sort)"
LOG="$SCRATCH/retarget.log"; : >"$LOG"
wait_for_hook_preview() {
    local i
    for ((i = 0; i < 200; i++)); do
        grep -q 'SessionStart handoff entry' "$LOG" && return 0
        sleep 0.05
    done
    return 1
}
# Retarget the link only after the preview has listed the hooks in the first file.
{
    wait_for_hook_preview && ln -sfn ../settings-b.json "$SETTINGS" && echo y
} | HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" "$T" >>"$LOG" 2>&1
RC=$?
assert_eq "uninstall stops when the settings link changes at the prompt" "1" "$RC"
assert_contains "...and asks for another run" "$(cat "$LOG")" "Run uninstall.sh again"
assert_eq "...leaving the previewed settings byte-identical" "$BEFORE" "$(cksum <"$T/settings-a.json")"
assert_eq "...and the new settings byte-identical" "$BEFORE" "$(cksum <"$T/settings-b.json")"
assert_eq "...and every installed file in place" "$PAYLOAD" "$(find "$T/.claude/skills/repo" "$T/.claude/commands/repo" -type f | LC_ALL=C sort)"

# A failed read or write must leave the installed scripts in place for a retry.
if [[ "$EUID" -eq 0 ]]; then
    skip "failed settings read and write" "Run as an unprivileged user to exercise file permissions."
else
    chmod 000 "$T/settings-b.json"
    OUT="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" -y "$T" 2>&1 </dev/null)"; RC=$?
    chmod 0600 "$T/settings-b.json"
    assert_eq "unreadable settings stop uninstall" "1" "$RC"
    assert_contains "...and the error names the backing file" "$OUT" "$T/settings-b.json"
    assert_eq "...with the hooks intact" "$BEFORE" "$(cksum <"$T/settings-b.json")"
    assert_eq "...and every installed file in place" "$PAYLOAD" "$(find "$T/.claude/skills/repo" "$T/.claude/commands/repo" -type f | LC_ALL=C sort)"

    mkdir "$T/locked"; mv "$T/settings-b.json" "$T/locked/settings.json"
    ln -sfn ../locked/settings.json "$SETTINGS"; chmod a-w "$T/locked"
    OUT="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" -y "$T" 2>&1 </dev/null)"; RC=$?
    chmod u+w "$T/locked"
    assert_eq "a failed settings write stops uninstall" "1" "$RC"
    assert_eq "...before any installed file is removed" "$PAYLOAD" "$(find "$T/.claude/skills/repo" "$T/.claude/commands/repo" -type f | LC_ALL=C sort)"
    OUT="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" -y "$T" 2>&1 </dev/null)" || no "retried uninstall" "$OUT"
    assert_eq "a retry removes the hooks" "{}" "$(jq -c . "$T/locked/settings.json")"
fi

echo ""; echo "-- a regular settings file reached through a changed parent --"
T="$SCRATCH/uninstall-parent"; mkdir -p "$T"; git_fixture_init "$T"
HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null || no "parent install" "exit $?"
BEFORE="$(cksum <"$T/.claude/settings.json")"
cp -R "$T/.claude" "$SCRATCH/external-claude"
: >"$LOG"
{
    wait_for_hook_preview && mv "$T/.claude" "$T/previewed" &&
        ln -s "$SCRATCH/external-claude" "$T/.claude" && echo y
} | HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" "$T" >>"$LOG" 2>&1
RC=$?
assert_eq "uninstall stops when the settings parent changes at the prompt" "1" "$RC"
assert_contains "...and asks for another run" "$(cat "$LOG")" "Run uninstall.sh again"
assert_eq "...leaving the previewed settings intact" "$BEFORE" "$(cksum <"$T/previewed/settings.json")"
assert_eq "...and the external settings intact" "$BEFORE" "$(cksum <"$SCRATCH/external-claude/settings.json")"
assert_eq "...and the external guard in place" "yes" "$([[ -f "$T/.claude/skills/repo/hooks/guard-destructive.sh" ]] && echo yes)"

echo ""; echo "-- hook settings with mode 0444 --"
if [[ "$EUID" -eq 0 ]]; then
    skip "read-only settings" "Run as an unprivileged user to exercise write permissions."
else
    for scenario in wiring migration; do
        T="$SCRATCH/dir with space/readonly-$scenario"
        mkdir -p "$T/.claude"; git_fixture_init "$T"
        SETTINGS="$T/.claude/settings.json"
        if [[ "$scenario" == migration ]]; then
            jq '.custom = "keep"' "$SCRATCH/bare.json" >"$SETTINGS"
        else
            printf '%s\n' '{"custom":"keep"}' >"$SETTINGS"
        fi
        chmod 0444 "$SETTINGS"
        INST_OUT="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" 2>&1 </dev/null)" ||
            no "read-only settings $scenario install" "$INST_OUT"
        assert_eq "read-only settings $scenario writes our three quoted commands" "3" \
            "$(all_cmds "$T" | grep -c '^".*skills/repo/hooks/.*"$')"
        assert_eq "read-only settings $scenario keeps the unrelated key" "keep" "$(jq -r '.custom' "$SETTINGS")"
        assert_eq "read-only settings $scenario preserves mode 0444" "$SETTINGS" "$(find "$SETTINGS" -perm 0444)"
        HEALED="$(cksum <"$SETTINGS")"
        HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$T" >/dev/null 2>&1 </dev/null ||
            no "read-only settings $scenario reinstall" "exit $?"
        assert_eq "read-only settings $scenario is byte-identical after reinstall" "$HEALED" "$(cksum <"$SETTINGS")"
    done
fi

echo ""
echo "  Total:  $TOTAL"
echo "  Passed: $PASS"
echo "  Failed: $FAIL"
[[ $FAIL -gt 0 ]] && exit 1
exit 0
