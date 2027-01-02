#!/usr/bin/env bash
# Regression suite for Antigravity CLI (agy) support (2AMLogic/repo#1143):
#   1. hooks/repo/guard-agy-bridge.sh (PreToolUse + SessionStart protocol bridge)
#   2. .agents/hooks.json wiring in install.sh and cleanup in uninstall.sh
#   3. AGENTS.md REPO-SKILLS marker block in install.sh / resync / uninstall
#   4. skills/repo/references/*.md copy/sync/uninstall when present
#   5. commands/repo/handoff.md ANTIGRAVITY_AGENT=1 awareness
#   6. skills/repo/references/handoff-runtimes.md step-0 preflight block: the
#      reader check alone decides its exit status; the .claude/handoff.md
#      ignore verdict is printed and auto-fixes (#1602)
#
# Usage: ./hooks/repo/tests/test-guard-agy-bridge.sh
# Exit code 0 = all tests pass, 1 = failures detected.

set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BRIDGE="$REPO_ROOT/hooks/repo/guard-agy-bridge.sh"
INSTALL_SH="$REPO_ROOT/install.sh"
UNINSTALL_SH="$REPO_ROOT/uninstall.sh"
HANDOFF_MD="$REPO_ROOT/commands/repo/handoff.md"
REPO_AGENTS_MD="$REPO_ROOT/AGENTS.md"

source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/assert.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/git-fixture.sh"
git_fixture_scrub_env

SCRATCH="$(mktemp -d)" && [[ -n "$SCRATCH" ]] || exit 1
SCRATCH="$(cd -- "$SCRATCH" && pwd -P)" || exit 1
# Hosted version trees are read-only; restore owner write before removing them.
trap 'find "$SCRATCH" -type d ! -perm -0200 -exec chmod u+w {} +; rm -rf -- "$SCRATCH"' EXIT
FAKE_HOME="$SCRATCH/home"
mkdir -p "$FAKE_HOME"
HOOK_ENV=(env -u LOOM_FORCE_SCOPE -u LOOM_GUARD_DECISION_LOG)
HANDOFF_ENV=("${HOOK_ENV[@]}" -u LOOM_ROLE -u REPO_HANDOFF_SIBLING_ROOT)

new_target() {
    local t="$SCRATCH/$1"
    mkdir -p "$t"
    git_fixture_init "$t"
    printf '%s\n' '# scratch' > "$t/README.md"
    git -C "$t" -c user.email=test@example.com -c user.name='Repo Skills Test' \
        -c commit.gpgsign=false add README.md >/dev/null
    git -C "$t" -c user.email=test@example.com -c user.name='Repo Skills Test' \
        -c commit.gpgsign=false commit -qm "initial" >/dev/null
    printf '%s' "$t"
}

install_into() {
    local t="$1"; shift
    HOME="$FAKE_HOME" bash "$INSTALL_SH" -y "$@" "$t" 2>&1
}

assert_file() {
    if [[ -f "$2" ]]; then ok "$1"; else no "$1" "no such file: $2"; fi
}
assert_absent() {
    if [[ ! -e "$2" ]]; then ok "$1"; else no "$1" "unexpectedly present: $2"; fi
}
file_mode() {
    stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

echo "Antigravity CLI (agy) bridge & wiring suite (#1143)"
echo "=================================================="

# Run the failure from a disposable caller directory. Even a regression in
# the cleanup trap may only remove this fixture, never the real checkout.
if [[ "${AGY_SCRATCH_FAILURE_CHILD:-}" != 1 ]]; then
    mkdir -p "$SCRATCH/failing-bin"
    printf '#!/bin/sh\necho "simulated scratch allocation failure" >&2\nexit 1\n' >"$SCRATCH/failing-bin/mktemp"
    chmod +x "$SCRATCH/failing-bin/mktemp"
    for suite in test-guard-agy-bridge test-install-codex-skill test-skill-parity; do
        caller="$SCRATCH/caller-$suite"
        mkdir -p "$caller"
        : >"$caller/sentinel"
        (cd "$caller" && AGY_SCRATCH_FAILURE_CHILD=1 \
            PATH="$SCRATCH/failing-bin:$PATH" bash "$SCRIPT_DIR/$suite.sh") >"$SCRATCH/allocation-$suite.log" 2>&1
        assert_eq "$suite exits when scratch allocation fails" "1" "$?"
        assert_file "$suite preserves the caller's sentinel" "$caller/sentinel"
    done
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- 1. guard-agy-bridge.sh direct protocol tests --"

if [[ -x "$BRIDGE" ]]; then
    ok "guard-agy-bridge.sh exists and is executable"
else
    no "guard-agy-bridge.sh exists and is executable" "$BRIDGE"
fi

# Worktree repo for PreToolUse tests (guard allows safe commands, denies/asks dangerous ones)
WT_REPO="$(new_target bridge-repo)"

if [[ -x "$BRIDGE" ]]; then
    # PreToolUse: run_command -> deny (rm -rf /)
    OUT_DENY="$(jq -nc --arg w "$WT_REPO" '{
        cwd: $w,
        conversationId: "conv-1",
        hookEventName: "PreToolUse",
        toolCall: { id: "tc-1", name: "run_command", args: { CommandLine: "rm -rf /" } }
    }' | "${HOOK_ENV[@]}" bash "$BRIDGE" 2>/dev/null)"
    RC_DENY=$?
    assert_eq "PreToolUse deny exits 0" "0" "$RC_DENY"
    assert_eq "PreToolUse deny emits decision=deny" "deny" "$(printf '%s' "$OUT_DENY" | jq -r '.decision // empty')"
    assert_matches "PreToolUse deny includes non-empty reason" "$(printf '%s' "$OUT_DENY" | jq -r '.reason // empty')" '.+'

    # PreToolUse: run_command -> ask (git push --force origin feature-branch)
    OUT_ASK="$(jq -nc --arg w "$WT_REPO" '{
        cwd: $w,
        conversationId: "conv-2",
        hookEventName: "PreToolUse",
        toolCall: { id: "tc-2", name: "run_command", args: { CommandLine: "git push --force origin feat-x" } }
    }' | "${HOOK_ENV[@]}" bash "$BRIDGE" 2>/dev/null)"
    RC_ASK=$?
    assert_eq "PreToolUse ask exits 0" "0" "$RC_ASK"
    assert_eq "PreToolUse ask emits decision=ask" "ask" "$(printf '%s' "$OUT_ASK" | jq -r '.decision // empty')"
    assert_matches "PreToolUse ask includes non-empty reason" "$(printf '%s' "$OUT_ASK" | jq -r '.reason // empty')" '.+'

    # PreToolUse: run_command -> allow (ls -la)
    OUT_ALLOW="$(jq -nc --arg w "$WT_REPO" '{
        cwd: $w,
        conversationId: "conv-3",
        hookEventName: "PreToolUse",
        toolCall: { id: "tc-3", name: "run_command", args: { CommandLine: "ls -la" } }
    }' | "${HOOK_ENV[@]}" bash "$BRIDGE" 2>/dev/null)"
    RC_ALLOW=$?
    assert_eq "PreToolUse allow exits 0" "0" "$RC_ALLOW"
    assert_eq "PreToolUse allow emits decision=allow" '{"decision":"allow"}' "$(printf '%s' "$OUT_ALLOW" | jq -c .)"

    # PreToolUse: non-run_command tool (view_file) -> {}
    OUT_OTHER="$(jq -nc --arg w "$WT_REPO" '{
        cwd: $w,
        conversationId: "conv-4",
        hookEventName: "PreToolUse",
        toolCall: { id: "tc-4", name: "view_file", args: { AbsolutePath: "/etc/passwd" } }
    }' | bash "$BRIDGE" 2>/dev/null)"
    assert_eq "PreToolUse non-command tool emits {}" "{}" "$(printf '%s' "$OUT_OTHER" | jq -c .)"

    # PreToolUse: empty CommandLine -> {}
    OUT_EMPTY_CMD="$(jq -nc --arg w "$WT_REPO" '{
        cwd: $w,
        conversationId: "conv-5",
        hookEventName: "PreToolUse",
        toolCall: { id: "tc-5", name: "run_command", args: { CommandLine: "" } }
    }' | bash "$BRIDGE" 2>/dev/null)"
    assert_eq "PreToolUse empty CommandLine emits {}" "{}" "$(printf '%s' "$OUT_EMPTY_CMD" | jq -c .)"
    BAD_COMMAND='{"hookEventName":"PreToolUse","toolCall":{"name":"run_command","args":{"CommandLine":42}}}'
    assert_eq "PreToolUse non-string CommandLine emits {}" "{}" \
        "$(printf '%s' "$BAD_COMMAND" | bash "$BRIDGE")"

    # SessionStart without handoff note -> {}
    OUT_SS_EMPTY="$(jq -nc --arg w "$WT_REPO" '{
        cwd: $w,
        conversationId: "conv-6",
        hookEventName: "SessionStart"
    }' | "${HANDOFF_ENV[@]}" bash "$BRIDGE" 2>/dev/null)"
    assert_eq "SessionStart without handoff note emits {}" "{}" "$(printf '%s' "$OUT_SS_EMPTY" | jq -c .)"

    # SessionStart with handoff note -> injectSteps systemMessage. The message
    # is a pointer (path, age) and never the note (#1606): a repository can
    # ship that file, and agy weighs a system message.
    agy_session_message() {  # -> the systemMessage text, or {} when there is none
        local out
        out="$(jq -nc --arg w "$WT_REPO" '{cwd:$w, hookEventName:"SessionStart"}' \
            | "${HANDOFF_ENV[@]}" bash "$BRIDGE" 2>/dev/null)"
        jq -r 'if .injectSteps then .injectSteps[0].systemMessage.systemMessage else "{}" end' <<<"$out"
    }
    mkdir -p "$WT_REPO/.claude"
    printf '# Heading-marker-small-1606\nNext: verify bridge\n' > "$WT_REPO/.claude/handoff.md"
    OUT_SS_NOTE="$(jq -nc --arg w "$WT_REPO" '{
        cwd: $w,
        conversationId: "conv-7",
        hookEventName: "SessionStart"
    }' | "${HANDOFF_ENV[@]}" bash "$BRIDGE" 2>/dev/null)"
    RC_SS_NOTE=$?
    assert_eq "SessionStart with handoff note exits 0" "0" "$RC_SS_NOTE"
    assert_eq "SessionStart with handoff note injects one systemMessage step" "1" \
        "$(printf '%s' "$OUT_SS_NOTE" | jq '.injectSteps | length')"
    SS_MSG="$(printf '%s' "$OUT_SS_NOTE" | jq -r '.injectSteps[0].systemMessage.systemMessage // empty')"
    assert_contains "SessionStart announces the note's path via systemMessage" "$SS_MSG" "$WT_REPO/.claude/handoff.md"
    assert_contains "SessionStart pointer tells the agent to read the file" "$SS_MSG" "Read it from the path above"
    assert_not_contains "SessionStart systemMessage carries no note text (#1606)" "$SS_MSG" "Next: verify bridge"
    assert_not_contains "SessionStart systemMessage carries no note heading (#1606)" "$SS_MSG" "Heading-marker-small-1606"

    # An older hook pinned across an upgrade ignores the pointer-only flag and
    # answers with the note in additionalContext. The bridge forwards none of
    # it, nor any other answer that is not a well-formed pointer.
    MIXED="$SCRATCH/mixed-version-bridge"
    mkdir -p "$MIXED"
    cp "$BRIDGE" "$MIXED/guard-agy-bridge.sh"
    mixed_answer() {  # <hook stdout> -> the bridge's output
        printf '%s' "$1" > "$MIXED/answer"
        printf '#!/usr/bin/env bash\ncat >/dev/null\ncat "$(dirname "$0")/answer"\n' \
            > "$MIXED/session-start-handoff.sh"
        chmod +x "$MIXED/session-start-handoff.sh"
        jq -nc --arg w "$WT_REPO" '{cwd:$w, hookEventName:"SessionStart"}' \
            | bash "$MIXED/guard-agy-bridge.sh" 2>/dev/null
    }
    assert_eq "a legacy hook's additionalContext is not forwarded (#1606)" "{}" \
        "$(mixed_answer '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"legacy-note-body"}}')"
    for _bad in \
        '{"handoffPointer":"legacy-note-body"}' \
        '{"handoffPointer":{"kind":"local","path":"legacy-note-body","ageHours":0}}' \
        '{"handoffPointer":{"kind":"local","path":"/r\nbody/.claude/handoff.md","ageHours":0}}' \
        '{"handoffPointer":{"kind":"local","path":"/r/.claude/handoff.md","ageHours":"body"}}' \
        '{"handoffPointer":{"kind":"sibling","notes":[{"path":"body","ageHours":0}]}}'; do
        assert_eq "a malformed pointer emits {}: $_bad" "{}" "$(mixed_answer "$_bad")"
    done
    MIXED_OUT="$(mixed_answer '{"handoffPointer":{"kind":"local","path":"/r/.claude/handoff.md","ageHours":200,"extra":"legacy-note-body"}}')"
    assert_contains "a valid pointer is worded with path and stale age" "$MIXED_OUT" "8d old, STALE"
    assert_not_contains "fields outside the pointer are not forwarded" "$MIXED_OUT" "legacy-note-body"
    MIXED_OUT="$(mixed_answer '{"handoffPointer":{"kind":"sibling","capped":false,"notes":[{"path":"/s/.claude/handoff.md","ageHours":3}]}}')"
    assert_contains "a sibling pointer is announced" "$MIXED_OUT" "/s/.claude/handoff.md (3h old)"
    SIB_ROOT="$SCRATCH/bridge-siblings"
    git_fixture_init "$SIB_ROOT/here" 2>/dev/null || git init -q "$SIB_ROOT/here"
    mkdir -p "$SIB_ROOT/there/.claude"
    printf 'sibling-note-body\n' > "$SIB_ROOT/there/.claude/handoff.md"
    MIXED_OUT="$(jq -nc --arg w "$SIB_ROOT/here" '{cwd:$w, hookEventName:"SessionStart"}' \
        | "${HANDOFF_ENV[@]}" REPO_HANDOFF_SIBLING_ROOT="$SIB_ROOT" bash "$BRIDGE" 2>/dev/null)"
    assert_contains "the matched hook's sibling scan still reaches agy" "$MIXED_OUT" "there/.claude/handoff.md"
    assert_not_contains "the sibling announcement carries no note text" "$MIXED_OUT" "sibling-note-body"

    mkdir -p "$SIB_ROOT/here/.agents"
    REL_OUT="$(cd "$SIB_ROOT/here/.agents" && jq -nc --arg w "$PWD" '{cwd:$w, hookEventName:"SessionStart"}' \
        | "${HANDOFF_ENV[@]}" REPO_HANDOFF_SIBLING_ROOT=../.. "$BRIDGE")"
    assert_eq "relative sibling root from .agents yields the same pointer as the absolute root" \
        "$MIXED_OUT" "$REL_OUT"

    # A linked channel activated between the protocol probes and the dispatch
    # must not change which release runs: version 1's probe re-points the
    # channel at version 2, whose bridge is a legacy one.
    FLIP="$SCRATCH/channel-flip/repo"
    for _v in 1 2; do
        mkdir -p "$FLIP/versions/$_v/hooks" "$FLIP/versions/$_v/skills/repo/hooks"
        printf '%s.0.0\n' "$_v" > "$FLIP/versions/$_v/VERSION"
        cp "$REPO_ROOT/hooks/repo/dispatch.sh" "$FLIP/versions/$_v/hooks/dispatch.sh"
        cp "$REPO_ROOT/hooks/repo/agy-handoff.sh" "$BRIDGE" \
            "$REPO_ROOT/hooks/repo/session-start-handoff.sh" "$FLIP/versions/$_v/skills/repo/hooks/"
    done
    printf '#!/usr/bin/env bash\necho legacy-release-ran\n' \
        > "$FLIP/versions/2/skills/repo/hooks/guard-agy-bridge.sh"
    cat > "$FLIP/versions/1/skills/repo/hooks/session-start-handoff.sh" <<FLIPPING
#!/usr/bin/env bash
if [[ "\${1:-}" == --handoff-protocol ]]; then
    ln -sfn versions/2 "$FLIP/stable"
    echo handoff-pointer-v1
    exit 0
fi
exec "$REPO_ROOT/hooks/repo/session-start-handoff.sh"
FLIPPING
    chmod +x "$FLIP"/versions/*/hooks/*.sh "$FLIP"/versions/*/skills/repo/hooks/*.sh
    for _entry in skills/repo/hooks/agy-handoff.sh "hooks/dispatch.sh agy:HandoffPointer"; do
        ln -sfn versions/1 "$FLIP/stable"
        read -r _script _arg <<<"$_entry"
        FLIP_OUT="$(cd "$WT_REPO" && jq -nc --arg w "$WT_REPO" '{cwd:$w, hookEventName:"SessionStart"}' \
            | "${HANDOFF_ENV[@]}" bash "$FLIP/stable/$_script" ${_arg:+"$_arg"} 2>/dev/null)"
        assert_eq "the probe re-pointed the channel ($_script)" versions/2 "$(readlink "$FLIP/stable")"
        assert_contains "$_script dispatches to the release it probed" "$FLIP_OUT" "$WT_REPO/.claude/handoff.md"
        assert_not_contains "$_script does not run the newly activated release" "$FLIP_OUT" "legacy-release-ran"
    done

    # Size does not matter: an oversize note yields the same pointer, with
    # neither its section headers nor the body.
    {
        echo "# Oversize-marker-1606"
        echo "## Section-1-heading-marker-1606"
        echo "body-line-1-marker-1606"
        for _ in $(seq 1 300); do echo "filler filler filler filler filler filler filler filler"; done
    } > "$WT_REPO/.claude/handoff.md"
    SS_MSG="$(agy_session_message)"
    assert_contains "SessionStart oversize note is still announced by path" "$SS_MSG" "$WT_REPO/.claude/handoff.md"
    assert_not_contains "SessionStart oversize note carries no heading" "$SS_MSG" "Section-1-heading-marker-1606"
    assert_not_contains "SessionStart oversize note carries no body line" "$SS_MSG" "body-line-1-marker-1606"

    # A note git tracks is not pending, ignore rule or no (#1606): {}.
    printf '.claude/handoff.md\n' > "$WT_REPO/.gitignore"
    git -C "$WT_REPO" add -f .claude/handoff.md
    assert_eq "SessionStart with a tracked note emits {}" "{}" "$(agy_session_message)"
    git -C "$WT_REPO" rm -q --cached .claude/handoff.md
    assert_contains "SessionStart announces the same note again once untracked" "$(agy_session_message)" "$WT_REPO/.claude/handoff.md"

    # A symlink at the note is not pending either.
    rm -f "$WT_REPO/.claude/handoff.md" "$WT_REPO/.gitignore"
    printf 'linked-note-marker-1606\n' > "$SCRATCH/outside-note.md"
    ln -s "$SCRATCH/outside-note.md" "$WT_REPO/.claude/handoff.md"
    assert_eq "SessionStart with a symlinked note emits {}" "{}" "$(agy_session_message)"

    # Nor is a file reached through a symlinked .claude/.
    rm -f "$WT_REPO/.claude/handoff.md"
    rmdir "$WT_REPO/.claude"
    mkdir -p "$SCRATCH/outside-claude"
    printf 'outside-claude-marker-1606\n' > "$SCRATCH/outside-claude/handoff.md"
    ln -s "$SCRATCH/outside-claude" "$WT_REPO/.claude"
    assert_eq "SessionStart with a symlinked .claude/ emits {}" "{}" "$(agy_session_message)"
    rm -f "$WT_REPO/.claude"
    mkdir -p "$WT_REPO/.claude"

    # Malformed stdin -> {} and exit 0
    OUT_BAD="$(printf 'not-json' | bash "$BRIDGE" 2>/dev/null)"
    RC_BAD=$?
    assert_eq "malformed stdin exits 0" "0" "$RC_BAD"
    assert_eq "malformed stdin emits {}" "{}" "$(printf '%s' "$OUT_BAD" | jq -c .)"

    # A guard that cannot give a verdict denies (#1143 operator ruling).
    FAULT_DIR="$SCRATCH/fault-bridge"
    mkdir -p "$FAULT_DIR"
    cp "$BRIDGE" "$FAULT_DIR/guard-agy-bridge.sh"
    FAULT_PAYLOAD="$(jq -nc --arg w "$WT_REPO" '{cwd:$w, hookEventName:"PreToolUse",
        toolCall:{name:"run_command", args:{CommandLine:"ls -la"}}}')"
    assert_fault_denies() {  # <label>
        local out rc
        out="$(printf '%s' "$FAULT_PAYLOAD" | bash "$FAULT_DIR/guard-agy-bridge.sh" 2>/dev/null)"
        rc=$?
        assert_eq "$1 exits 0" "0" "$rc"
        assert_eq "$1 denies" "deny" "$(jq -r '.decision // empty' <<<"$out")"
        assert_matches "$1 gives a reason" "$(jq -r '.reason // empty' <<<"$out")" '.+'
    }
    assert_fault_denies "missing guard"
    printf '#!/bin/sh\nexit 0\n' >"$FAULT_DIR/guard-destructive.sh"
    assert_fault_denies "non-executable guard"
    chmod +x "$FAULT_DIR/guard-destructive.sh"
    printf '#!/bin/sh\nexit 1\n' >"$FAULT_DIR/guard-destructive.sh"
    assert_fault_denies "guard exiting non-zero"
    printf '#!/bin/sh\necho not-json\n' >"$FAULT_DIR/guard-destructive.sh"
    assert_fault_denies "guard printing a non-decision"

    # Without jq the bridge cannot consult the guard at all.
    NOJQ_BIN="$SCRATCH/nojq-bin"
    mkdir -p "$NOJQ_BIN"
    for _tool in bash cat dirname; do ln -s "$(command -v "$_tool")" "$NOJQ_BIN/$_tool"; done
    NOJQ_OUT="$(printf '%s' "$FAULT_PAYLOAD" | PATH="$NOJQ_BIN" "$NOJQ_BIN/bash" "$BRIDGE" 2>/dev/null)"
    assert_eq "run_command without jq denies" "deny" "$(jq -r '.decision // empty' <<<"$NOJQ_OUT")"
    assert_eq "SessionStart without jq emits {}" "{}" \
        "$(printf '%s' '{"hookEventName":"SessionStart"}' | PATH="$NOJQ_BIN" "$NOJQ_BIN/bash" "$BRIDGE" 2>/dev/null)"

    # Snake_case wire payloads (hook_event_name / tool_call) -> handled identically
    OUT_SNAKE_DENY="$(jq -nc --arg w "$WT_REPO" '{
        cwd: $w,
        conversation_id: "conv-snake-1",
        hook_event_name: "PreToolUse",
        tool_call: { id: "tc-s1", name: "run_command", args: { CommandLine: "rm -rf /" } }
    }' | bash "$BRIDGE" 2>/dev/null)"
    assert_eq "PreToolUse snake_case wire payload emits decision=deny" "deny" "$(printf '%s' "$OUT_SNAKE_DENY" | jq -r '.decision // empty')"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- 2. install.sh + uninstall.sh .agents/hooks.json wiring --"

T_HOOKS="$(new_target agy-hooks)"
mkdir -p "$T_HOOKS/.agents"
cat > "$T_HOOKS/.agents/hooks.json" <<'EOF'
{
  "custom-user-hook": {
    "PostToolUse": [
      { "matcher": "run_command", "hooks": [ { "type": "command", "command": "./custom.sh" } ] }
    ]
  }
}
EOF
chmod 0640 "$T_HOOKS/.agents/hooks.json"

install_into "$T_HOOKS" >/dev/null
assert_eq "install with existing .agents/hooks.json exits 0" "0" "$?"
assert_eq "install preserves the existing hook file mode" "640" "$(file_mode "$T_HOOKS/.agents/hooks.json")"
assert_file "guard-agy-bridge.sh is installed" "$T_HOOKS/.claude/skills/repo/hooks/guard-agy-bridge.sh"
if [[ -x "$T_HOOKS/.claude/skills/repo/hooks/guard-agy-bridge.sh" ]]; then
    ok "installed guard-agy-bridge.sh is executable"
else
    no "installed guard-agy-bridge.sh is executable"
fi
assert_contains "pre-existing user hook key is preserved" \
    "$(jq -r '."custom-user-hook".PostToolUse[0].hooks[0].command // empty' "$T_HOOKS/.agents/hooks.json")" \
    "./custom.sh"
assert_eq "repo-skills-handoff SessionStart command points relative to .agents/" \
    "../.claude/skills/repo/hooks/agy-handoff.sh" \
    "$(jq -r '."repo-skills-handoff".SessionStart[0].command // empty' "$T_HOOKS/.agents/hooks.json")"
assert_eq "repo-skills-guard PreToolUse matcher is run_command" \
    "run_command" \
    "$(jq -r '."repo-skills-guard".PreToolUse[0].matcher // empty' "$T_HOOKS/.agents/hooks.json")"
assert_eq "repo-skills-guard PreToolUse command points relative to .agents/" \
    "../.claude/skills/repo/hooks/guard-agy-bridge.sh" \
    "$(jq -r '."repo-skills-guard".PreToolUse[0].hooks[0].command // empty' "$T_HOOKS/.agents/hooks.json")"

# Verify the relative command resolves from <target>/.agents/ and runs end-to-end
OUT_REL="$(cd "$T_HOOKS/.agents" && jq -nc --arg w "$T_HOOKS" '{
    cwd: $w,
    hookEventName: "PreToolUse",
    toolCall: { id: "t", name: "run_command", args: { CommandLine: "rm -rf /" } }
}' | sh -c "$(jq -r '."repo-skills-guard".PreToolUse[0].hooks[0].command' "$T_HOOKS/.agents/hooks.json")" 2>/dev/null)"
assert_eq "installed bridge executes from .agents/ cwd and denies rm -rf /" \
    "deny" "$(printf '%s' "$OUT_REL" | jq -r '.decision // empty')"

# Idempotency check
BEFORE_HOOKS="$(cat "$T_HOOKS/.agents/hooks.json")"
install_into "$T_HOOKS" >/dev/null
assert_eq "re-install leaves .agents/hooks.json identical" "$BEFORE_HOOKS" "$(cat "$T_HOOKS/.agents/hooks.json")"

# Uninstall removes only our keys when custom-user-hook is present
chmod 0640 "$T_HOOKS/.agents/hooks.json"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_HOOKS" >/dev/null 2>&1
assert_file "uninstall keeps .agents/hooks.json when unrelated hooks remain" "$T_HOOKS/.agents/hooks.json"
assert_eq "uninstall preserves the existing hook file mode" "640" "$(file_mode "$T_HOOKS/.agents/hooks.json")"
assert_eq "uninstall keeps unrelated hook key" "./custom.sh" \
    "$(jq -r '."custom-user-hook".PostToolUse[0].hooks[0].command // empty' "$T_HOOKS/.agents/hooks.json")"
assert_eq "uninstall removes repo-skills-handoff" "false" \
    "$(jq 'has("repo-skills-handoff")' "$T_HOOKS/.agents/hooks.json")"
assert_eq "uninstall removes repo-skills-guard" "false" \
    "$(jq 'has("repo-skills-guard")' "$T_HOOKS/.agents/hooks.json")"

# Fresh install + uninstall deletes .agents/hooks.json when it becomes {}
T_CLEAN="$(new_target agy-clean)"
install_into "$T_CLEAN" >/dev/null
assert_file "fresh install creates .agents/hooks.json" "$T_CLEAN/.agents/hooks.json"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_CLEAN" >/dev/null 2>&1
assert_absent "uninstall deletes .agents/hooks.json when empty" "$T_CLEAN/.agents/hooks.json"
assert_absent "uninstall prunes empty .agents/ directory" "$T_CLEAN/.agents"

# install.sh's preview flag is a shell global, and uninstall.sh shares the hook
# editor that reads it. An exported DRY_RUN must not leave wiring behind that
# points at the hooks the same run deletes.
T_ENV_DRY="$(new_target agy-uninstall-env-dry-run)"
install_into "$T_ENV_DRY" >/dev/null
assert_file "fixture: the install wired .agents/hooks.json" "$T_ENV_DRY/.agents/hooks.json"
ENV_DRY_OUT="$(DRY_RUN=true HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_ENV_DRY" 2>&1)"
assert_eq "uninstall with DRY_RUN=true exported exits 0" "0" "$?"
assert_absent "uninstall with DRY_RUN=true exported removes the payload" "$T_ENV_DRY/.claude/skills/repo"
assert_absent "uninstall with DRY_RUN=true exported removes the Antigravity wiring too" "$T_ENV_DRY/.agents/hooks.json"
assert_not_contains "uninstall with DRY_RUN=true exported prints no preview line" "$ENV_DRY_OUT" "(drop repo-skills-guard and repo-skills-handoff)"

# A stream of JSON objects is not a hook configuration. In particular,
# deleting Repo Skills keys from the last object can leave it empty even
# though the first object contained consumer hooks.
T_INVALID_HOOKS="$(new_target agy-invalid-hooks)"
install_into "$T_INVALID_HOOKS" >/dev/null
printf '%s\n' '{"mine":{}}' '{"repo-skills-handoff":{}}' '' >"$SCRATCH/invalid-hooks.json"
cp "$SCRATCH/invalid-hooks.json" "$T_INVALID_HOOKS/.agents/hooks.json"
# The preview refuses what the real run refuses (#1697): it carries the
# diagnostic and never promises the merge the install then declines.
INVALID_PREVIEW_OUT="$(install_into "$T_INVALID_HOOKS" --dry-run)"; INVALID_PREVIEW_RC=$?
assert_eq "--dry-run exits 0 over a hook file with multiple JSON objects" "0" "$INVALID_PREVIEW_RC"
assert_contains "--dry-run diagnoses a hook file with multiple JSON objects" "$INVALID_PREVIEW_OUT" "must contain one JSON object"
assert_not_contains "--dry-run promises no merge of an invalid hook file" "$INVALID_PREVIEW_OUT" "merge repo-skills-handoff"
INVALID_NOCODEX_PREVIEW_OUT="$(install_into "$T_INVALID_HOOKS" --dry-run --no-codex)"
assert_contains "--dry-run --no-codex diagnoses a hook file with multiple JSON objects" "$INVALID_NOCODEX_PREVIEW_OUT" "must contain one JSON object"
assert_not_contains "--dry-run --no-codex promises no removal from an invalid hook file" "$INVALID_NOCODEX_PREVIEW_OUT" "drop repo-skills-guard and repo-skills-handoff"
cmp -s "$SCRATCH/invalid-hooks.json" "$T_INVALID_HOOKS/.agents/hooks.json"
assert_eq "the previews leave an invalid hook file byte for byte" "0" "$?"
INVALID_INSTALL_OUT="$(install_into "$T_INVALID_HOOKS")"
assert_contains "install diagnoses a hook file with multiple JSON objects" "$INVALID_INSTALL_OUT" "must contain one JSON object"
INVALID_UNINSTALL_OUT="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_INVALID_HOOKS" 2>&1)"
assert_contains "uninstall diagnoses a hook file with multiple JSON objects" "$INVALID_UNINSTALL_OUT" "must contain one JSON object"
if cmp -s "$SCRATCH/invalid-hooks.json" "$T_INVALID_HOOKS/.agents/hooks.json"; then
    ok "install and uninstall preserve every byte of an invalid hook file"
else
    no "install and uninstall preserve every byte of an invalid hook file" "$INVALID_UNINSTALL_OUT"
fi
cp "$SCRATCH/invalid-hooks.json" "$T_INVALID_HOOKS/.agents/hooks.json"
INVALID_UNINSTALL_OUT="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_INVALID_HOOKS" 2>&1)"
assert_contains "an invalid hook file alone does not identify an installation" "$INVALID_UNINSTALL_OUT" "No Repo Skills install found"

T_HOOK_LINK="$(new_target agy-hook-link)"
mkdir -p "$T_HOOK_LINK/.agents" "$T_HOOK_LINK/config"
printf '%s\n' '{"mine":{}}' >"$T_HOOK_LINK/config/agy.json"
ln -s ../config/agy.json "$T_HOOK_LINK/.agents/hooks.json"
git -C "$T_HOOK_LINK" add .agents/hooks.json config/agy.json
HOOK_LINK_OUT="$(install_into "$T_HOOK_LINK")"
assert_contains "install diagnoses a symlinked hook file" "$HOOK_LINK_OUT" "is a symlink"
assert_eq "install preserves the tracked hook symlink and its target" "" \
    "$(git -C "$T_HOOK_LINK" diff -- .agents/hooks.json config/agy.json)"

ln -sfn ../config/agy.json "$T_HOOK_LINK/.agents/hooks.json"
printf '%s\n' '{"mine":{},"repo-skills-handoff":{}}' >"$T_HOOK_LINK/config/agy.json"
git -C "$T_HOOK_LINK" add config/agy.json
HOOK_LINK_OUT="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_HOOK_LINK" 2>&1)"
assert_eq "uninstall diagnoses a symlinked hook file once" "1" "$(grep -c "is a symlink" <<<"$HOOK_LINK_OUT")"
assert_eq "uninstall preserves the tracked hook symlink and its target" "" \
    "$(git -C "$T_HOOK_LINK" diff -- .agents/hooks.json config/agy.json)"

# Nor does it edit another checkout's hook file through a linked `.agents` (#1692).
T_DIR_LINK="$(new_target agy-dir-link)"
T_DIR_LINK_OTHER="$(new_target agy-dir-link-other)"
install_into "$T_DIR_LINK" >/dev/null
install_into "$T_DIR_LINK_OTHER" >/dev/null
rm -rf "$T_DIR_LINK/.agents"
ln -s "$T_DIR_LINK_OTHER/.agents" "$T_DIR_LINK/.agents"
cp "$T_DIR_LINK_OTHER/.agents/hooks.json" "$SCRATCH/dir-link-hooks.json"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_DIR_LINK" >/dev/null 2>&1
assert_eq "uninstall exits 0 when .agents links to another checkout" "0" "$?"
assert_absent "...and removes this checkout's payload" "$T_DIR_LINK/.claude/skills/repo"
cmp -s "$SCRATCH/dir-link-hooks.json" "$T_DIR_LINK_OTHER/.agents/hooks.json"
assert_eq "...and leaves the other checkout's hook file byte for byte" "0" "$?"

# --no-guard omits repo-skills-guard and removes it if previously wired
T_NOGUARD="$(new_target agy-noguard)"
install_into "$T_NOGUARD" >/dev/null
assert_eq "initial install wires repo-skills-guard" "true" \
    "$(jq 'has("repo-skills-guard")' "$T_NOGUARD/.agents/hooks.json")"
install_into "$T_NOGUARD" --no-guard >/dev/null
assert_eq "--no-guard keeps repo-skills-handoff" "true" \
    "$(jq 'has("repo-skills-handoff")' "$T_NOGUARD/.agents/hooks.json")"
assert_eq "--no-guard removes repo-skills-guard from .agents/hooks.json" "false" \
    "$(jq 'has("repo-skills-guard")' "$T_NOGUARD/.agents/hooks.json")"

# Loom deferral omits repo-skills-guard too
T_DEFER="$(new_target agy-defer)"
mkdir -p "$T_DEFER/.claude"
cat > "$T_DEFER/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      { "matcher": "Bash", "hooks": [ { "type": "command", "command": "${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh" } ] }
    ]
  }
}
EOF
install_into "$T_DEFER" >/dev/null
assert_eq "deferred guard keeps repo-skills-handoff" "true" \
    "$(jq 'has("repo-skills-handoff")' "$T_DEFER/.agents/hooks.json")"
assert_eq "deferred guard omits repo-skills-guard" "false" \
    "$(jq 'has("repo-skills-guard")' "$T_DEFER/.agents/hooks.json")"

# --dev mode installs symlinked bridge and .agents/hooks.json
T_DEV="$(new_target agy-dev)"
DEV_OUT="$(install_into "$T_DEV" --dev)"
if [[ -L "$T_DEV/.claude/skills/repo/hooks/guard-agy-bridge.sh" ]]; then
    ok "--dev symlinks guard-agy-bridge.sh"
else
    no "--dev symlinks guard-agy-bridge.sh"
fi
assert_file "--dev wires .agents/hooks.json" "$T_DEV/.agents/hooks.json"
assert_not_contains "--dev keeps the local hook configuration out of the C9 warning" "$DEV_OUT" ".agents/hooks.json  <-"

# Stage exactly what a teammate would receive, then inspect a fresh clone.
clone_visible_files() {
    local target="$1"
    git -C "$target" add -A &&
        git -C "$target" -c user.name=Test -c user.email=test@example.com \
            -c commit.gpgsign=false commit -qm install &&
        git clone -q "$target" "${2:-$target-clone}"
}

for mode in dev ignored-copy; do
    args=()
    if [[ "$mode" == dev ]]; then
        private="$T_DEV"
        args=(--dev)
    else
        private="$(new_target agy-ignored-copy)"
        printf '/.claude/\n' > "$private/.gitignore"
        PRIVATE_OUT="$(install_into "$private")"
        assert_not_contains "private copy keeps the local hook configuration out of the C9 warning" \
            "$PRIVATE_OUT" ".agents/hooks.json  <-"
    fi
    assert_eq "$mode wires both hooks locally" true \
        "$(jq 'has("repo-skills-handoff") and has("repo-skills-guard")' "$private/.agents/hooks.json")"
    clone_visible_files "$private" || exit 1
    assert_absent "$mode clone has no machine-local hook configuration" "$private-clone/.agents/hooks.json"
    assert_absent "$mode clone has no machine-local bridge" "$private-clone/.claude/skills/repo/hooks/guard-agy-bridge.sh"

    shared="$(new_target "agy-tracked-$mode")"
    mkdir -p "$shared/.agents"
    printf '%s\n' '{"mine":{"SessionStart":[{"command":"echo hello"}]}}' > "$shared/.agents/hooks.json"
    git -C "$shared" add .agents/hooks.json
    [[ "$mode" == dev ]] || printf '/.claude/\n' > "$shared/.gitignore"
    install_into "$shared" ${args[@]+"${args[@]}"} >/dev/null
    assert_eq "$mode preserves the tracked hook file byte for byte" "" \
        "$(git -C "$shared" diff -- .agents/hooks.json)"
    clone_visible_files "$shared" || exit 1
    assert_eq "$mode clone keeps only the consumer's hook" '["mine"]' \
        "$(jq -c 'keys' "$shared-clone/.agents/hooks.json")"
done

# An existing shared configuration may still contain keys from a copy install.
# Turning that payload private must remove those keys without hiding the file.
T_SWITCH="$(new_target agy-private-switch)"
mkdir -p "$T_SWITCH/.agents"
printf '{"mine":{}}\n' > "$T_SWITCH/.agents/hooks.json"
install_into "$T_SWITCH" >/dev/null
git -C "$T_SWITCH" add .agents/hooks.json
printf '/.claude/\n' > "$T_SWITCH/.gitignore"
PRIVATE_PREVIEW="$(install_into "$T_SWITCH" --dry-run)"
assert_contains "dry run previews clearing shared hooks for a local payload" "$PRIVATE_PREVIEW" "drop repo-skills-guard and repo-skills-handoff"
install_into "$T_SWITCH" >/dev/null
assert_eq "shared config loses only stale machine-local commands" '{"mine":{}}' "$(jq -c . "$T_SWITCH/.agents/hooks.json")"

# Restore the ignored-copy fixture's shareable payload. Its config should
# travel with the bridge again, and a clone must be able to execute the hook.
T_PUBLIC="$SCRATCH/agy-ignored-copy"
printf '.claude/handoff.md\n' > "$T_PUBLIC/.gitignore"
install_into "$T_PUBLIC" >/dev/null
assert_absent "shareable copy releases its private ignore file" "$T_PUBLIC/.agents/.gitignore"
clone_visible_files "$T_PUBLIC" "$T_PUBLIC-public" || exit 1
public_hook="$(jq -r '.["repo-skills-handoff"].SessionStart[0].command' "$T_PUBLIC-public/.agents/hooks.json")"
public_result="$(cd "$T_PUBLIC-public/.agents" && printf '%s\n' '{"hookEventName":"SessionStart"}' | "$public_hook")"
assert_eq "fresh copy clone can run the configured handoff" '{}' "$public_result"

HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_DEV" >/dev/null 2>&1
assert_absent "uninstall cleans up its local hook ignore file" "$T_DEV/.agents/.gitignore"

# --dry-run does not create .agents/hooks.json
T_DRY="$(new_target agy-dry)"
DRY_OUT="$(HOME="$FAKE_HOME" bash "$INSTALL_SH" --dry-run "$T_DRY" 2>&1)"
assert_contains "--dry-run mentions guard-agy-bridge.sh" "$DRY_OUT" "guard-agy-bridge.sh"
assert_contains "--dry-run mentions .agents/hooks.json" "$DRY_OUT" ".agents/hooks.json"
assert_absent "--dry-run creates no .agents/hooks.json" "$T_DRY/.agents/hooks.json"
assert_contains "--dry-run default previews the guard key" "$DRY_OUT" \
    "merge repo-skills-handoff + repo-skills-guard"
if [[ "$DRY_OUT" == *"unbound variable"* ]]; then
    no "--dry-run emits no unbound-variable error" "$DRY_OUT"
else
    ok "--dry-run emits no unbound-variable error"
fi
DRY_NG_OUT="$(HOME="$FAKE_HOME" bash "$INSTALL_SH" --dry-run --no-guard "$T_DRY" 2>&1)"
assert_contains "--dry-run --no-guard previews dropping the guard key" "$DRY_NG_OUT" \
    "merge repo-skills-handoff; drop repo-skills-guard"
if [[ "$DRY_NG_OUT" == *"unbound variable"* ]]; then
    no "--dry-run --no-guard emits no unbound-variable error" "$DRY_NG_OUT"
else
    ok "--dry-run --no-guard emits no unbound-variable error"
fi

# --dry-run must announce the AGENTS.md block write in BOTH arms the real run
# can reach manage_agents_md_block from: the normal tail and the
# dest_is_gitignored early exit. Pin the wording, not just the path.
T_DRY_AG="$(new_target agy-dry-agents)"
printf '%s\n' '# Agents' > "$T_DRY_AG/AGENTS.md"
DRY_AG_OUT="$(HOME="$FAKE_HOME" bash "$INSTALL_SH" --dry-run "$T_DRY_AG" 2>&1)"
assert_contains "--dry-run announces the AGENTS.md block (non-gitignored)" "$DRY_AG_OUT" \
    "AGENTS.md (marker-bounded REPO-SKILLS block)"
T_DRY_GI="$(new_target agy-dry-gitignored)"
printf '%s\n' '# Agents' > "$T_DRY_GI/AGENTS.md"
printf '%s\n' '.claude/commands/' > "$T_DRY_GI/.gitignore"
DRY_GI_OUT="$(HOME="$FAKE_HOME" bash "$INSTALL_SH" --dry-run "$T_DRY_GI" 2>&1)"
assert_contains "--dry-run gitignored destination still skips the CLAUDE.md pointer" "$DRY_GI_OUT" \
    "CLAUDE.md (skipped — install destination is gitignored)"
assert_contains "--dry-run announces the AGENTS.md block (gitignored destination)" "$DRY_GI_OUT" \
    "AGENTS.md (marker-bounded REPO-SKILLS block)"
install_into "$T_DRY_GI" >/dev/null
assert_contains "gitignored-destination real run writes the block the dry run announced" \
    "$(cat "$T_DRY_GI/AGENTS.md")" "BEGIN REPO-SKILLS"

# ---------------------------------------------------------------------------
echo ""
echo "-- 3. AGENTS.md REPO-SKILLS block management --"

# Target without AGENTS.md: install.sh does NOT create AGENTS.md
assert_absent "target without AGENTS.md: install does not create AGENTS.md" "$T_CLEAN/AGENTS.md"

# Target with regular AGENTS.md: install/resync/uninstall manage the block
T_AGENTS="$(new_target agy-agents)"
printf '# Project Agents\n\nExisting notes.\n' > "$T_AGENTS/AGENTS.md"
install_into "$T_AGENTS" >/dev/null
assert_contains "AGENTS.md gets BEGIN REPO-SKILLS marker" "$(cat "$T_AGENTS/AGENTS.md")" "<!-- BEGIN REPO-SKILLS -->"
assert_contains "AGENTS.md gets /repo-<command> guidance" "$(cat "$T_AGENTS/AGENTS.md")" "/repo-<command>"
assert_contains "AGENTS.md gets \$repo-<command> guidance" "$(cat "$T_AGENTS/AGENTS.md")" '$repo-<command>'
assert_contains "AGENTS.md points to .agents/skills/repo/SKILL.md" "$(cat "$T_AGENTS/AGENTS.md")" ".agents/skills/repo/SKILL.md"
assert_contains "AGENTS.md preserves existing prose" "$(cat "$T_AGENTS/AGENTS.md")" "Existing notes."

# resync-installed.sh restamps AGENTS.md version token
SRC_COPY="$SCRATCH/src-copy"
mkdir -p "$SRC_COPY/lib" "$SRC_COPY/skills/repo" "$SRC_COPY/commands/repo" "$SRC_COPY/hooks/repo" "$SRC_COPY/scripts/repo"
cp "$REPO_ROOT/install.sh" "$REPO_ROOT/uninstall.sh" "$REPO_ROOT/VERSION" "$SRC_COPY/"
cp "$REPO_ROOT"/lib/*.sh "$SRC_COPY/lib/"
cp "$REPO_ROOT/skills/repo/SKILL.md" "$SRC_COPY/skills/repo/"
cp "$REPO_ROOT"/commands/repo/*.md "$SRC_COPY/commands/repo/"
cp "$REPO_ROOT"/hooks/repo/*.sh "$SRC_COPY/hooks/repo/"
cp "$REPO_ROOT"/scripts/repo/*.sh "$REPO_ROOT"/scripts/repo/*.py "$SRC_COPY/scripts/repo/"
chmod +x "$SRC_COPY/install.sh" "$SRC_COPY/uninstall.sh" "$SRC_COPY"/scripts/repo/*.sh "$SRC_COPY"/scripts/repo/*.py
echo "9.9.9" > "$SRC_COPY/VERSION"
sed '/<!-- END REPO-SKILLS -->/i\
Keep this local note, including its unrelated version v1.2.3.
' "$T_AGENTS/AGENTS.md" >"$SCRATCH/agents-custom"
sed '/<!-- BEGIN REPO-SKILLS -->/,/<!-- END REPO-SKILLS -->/s/) v[^ ]* installed/) v9.9.9 installed/' \
    "$SCRATCH/agents-custom" >"$SCRATCH/agents-expected"
printf '\nTrailing instruction without a newline.' >>"$SCRATCH/agents-custom"
printf '\nTrailing instruction without a newline.' >>"$SCRATCH/agents-expected"
cp "$SCRATCH/agents-custom" "$T_AGENTS/AGENTS.md"
chmod 0644 "$T_AGENTS/AGENTS.md"
RESYNC_OUT="$(cd "$T_AGENTS" && HOME="$FAKE_HOME" bash "$T_AGENTS/.claude/skills/repo/scripts/resync-installed.sh" --source "$SRC_COPY" 2>&1)"
assert_eq "resync exits 0 with AGENTS.md" "0" "$?"
assert_contains "resync reports syncing AGENTS.md" "$RESYNC_OUT" "synced    AGENTS.md"
assert_contains "resync updates version in AGENTS.md" "$(cat "$T_AGENTS/AGENTS.md")" "v9.9.9"
assert_eq "resync preserves AGENTS.md permissions" "644" "$(file_mode "$T_AGENTS/AGENTS.md")"
cmp -s "$SCRATCH/agents-expected" "$T_AGENTS/AGENTS.md"
assert_eq "resync changes only the AGENTS.md version token" "0" "$?"

HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_AGENTS" >/dev/null 2>&1
assert_not_contains "uninstall removes REPO-SKILLS block from AGENTS.md" "$(cat "$T_AGENTS/AGENTS.md")" "<!-- BEGIN REPO-SKILLS -->"
assert_contains "uninstall preserves existing AGENTS.md prose" "$(cat "$T_AGENTS/AGENTS.md")" "Existing notes."

for mode in ignored-copy dev; do
    target="$(new_target "agy-private-pointer-$mode")"
    printf '# Project instructions\n' >"$target/AGENTS.md"
    install_into "$target" >/dev/null
    printf 'Keep this trailing instruction.\n' >>"$target/AGENTS.md"
    before="$(cat "$target/AGENTS.md")"
    assert_contains "$mode starts with an installed pointer" "$before" "BEGIN REPO-SKILLS"

    args=()
    if [[ "$mode" == dev ]]; then
        args=(--dev)
    else
        printf '\n/.agents/skills/\n' >>"$target/.gitignore"
    fi
    preview="$(install_into "$target" --dry-run ${args[@]+"${args[@]}"})"
    assert_contains "$mode preview lists stale pointer removal" "$preview" \
        'AGENTS.md (remove marker-bounded REPO-SKILLS block)'
    assert_eq "$mode preview preserves AGENTS.md" "$before" "$(cat "$target/AGENTS.md")"

    install_into "$target" ${args[@]+"${args[@]}"} >/dev/null
    clone_visible_files "$target" || exit 1
    assert_absent "$mode clone has no private umbrella skill" "$target-clone/.agents/skills/repo/SKILL.md"
    clone_agents="$(cat "$target-clone/AGENTS.md")"
    assert_not_contains "$mode clone has no stale pointer" "$clone_agents" '.agents/skills/repo/SKILL.md'
    assert_contains "$mode clone keeps instructions preceding the block" "$clone_agents" '# Project instructions'
    assert_contains "$mode clone keeps instructions following the block" "$clone_agents" 'Keep this trailing instruction.'
done

# AGENTS.md symlinked to CLAUDE.md: only CLAUDE.md is managed (not double-written)
T_SYM="$(new_target agy-symlink-agents)"
printf '# Shared Instructions\n' > "$T_SYM/CLAUDE.md"
ln -s CLAUDE.md "$T_SYM/AGENTS.md"
OUT_SYM="$(install_into "$T_SYM")"
assert_contains "symlinked AGENTS.md: CLAUDE.md block updated" "$OUT_SYM" "CLAUDE.md"
assert_not_contains "symlinked AGENTS.md: AGENTS.md not separately rewritten" "$OUT_SYM" "REPO-SKILLS block in AGENTS.md"
assert_contains "symlinked AGENTS.md: target carries Claude block" "$(cat "$T_SYM/CLAUDE.md")" ".claude/skills/repo/SKILL.md"

# An older updater could replace CLAUDE.md with a regular file, leaving the
# original copy of the Claude pointer in AGENTS.md. Without a managed agents
# skill, a subsequent refresh should leave that original file alone.
for layout in shared split; do
    target="$(new_target "agy-claude-pointer-$layout")"
    printf '# Shared instructions\n' >"$target/AGENTS.md"
    ln -s AGENTS.md "$target/CLAUDE.md"
    install_into "$target" --no-codex >/dev/null
    cp "$target/AGENTS.md" "$SCRATCH/agents-before"
    sed 's/) v[^ ]* installed/) v9.9.9 installed/' "$SCRATCH/agents-before" >"$SCRATCH/claude-expected"
    if [[ "$layout" == split ]]; then
        cp "$target/AGENTS.md" "$target/CLAUDE.md.copy"
        mv "$target/CLAUDE.md.copy" "$target/CLAUDE.md"
    fi

    resync="$target/.claude/skills/repo/scripts/resync-installed.sh"
    preview="$(cd "$target" && HOME="$FAKE_HOME" bash "$resync" --source "$SRC_COPY" --dry-run 2>&1)"
    assert_eq "$layout dry-run reports drift" "2" "$?"
    assert_contains "$layout dry-run previews a Claude pointer restamp" "$preview" 'would sync CLAUDE.md'
    assert_not_contains "$layout dry-run omits a separate agents pointer" "$preview" 'would sync AGENTS.md'
    cmp -s "$SCRATCH/agents-before" "$target/AGENTS.md"
    assert_eq "$layout dry-run preserves the original instructions" "0" "$?"

    result="$(cd "$target" && HOME="$FAKE_HOME" bash "$resync" --source "$SRC_COPY" 2>&1)"
    assert_eq "$layout apply succeeds" "0" "$?"
    assert_contains "$layout apply reports the Claude pointer restamp" "$result" 'synced    CLAUDE.md'
    assert_not_contains "$layout apply omits a separate agents pointer" "$result" 'synced    AGENTS.md'
    assert_absent "$layout apply honors --no-codex" "$target/.agents/skills/repo/SKILL.md"
    cmp -s "$SCRATCH/claude-expected" "$target/CLAUDE.md"
    assert_eq "$layout Claude pointer changes only its version" "0" "$?"

    if [[ "$layout" == shared ]]; then
        assert_eq 'resync preserves CLAUDE.md -> AGENTS.md' 'AGENTS.md' "$(readlink "$target/CLAUDE.md")"
        cmp -s "$SCRATCH/claude-expected" "$target/AGENTS.md"
        assert_eq 'resync restamps the common file through the symlink' '0' "$?"
    else
        cmp -s "$SCRATCH/agents-before" "$target/AGENTS.md"
        assert_eq 'resync preserves AGENTS.md after an older updater split the files' '0' "$?"
    fi
done

# ---------------------------------------------------------------------------
echo ""
echo "-- 4. skills/repo/references/*.md copy/sync/uninstall --"

SRC_REFS="$SCRATCH/src-refs"
mkdir -p "$SRC_REFS/lib" "$SRC_REFS/skills/repo/references" "$SRC_REFS/commands/repo" "$SRC_REFS/hooks/repo" "$SRC_REFS/scripts/repo"
cp "$REPO_ROOT/install.sh" "$REPO_ROOT/uninstall.sh" "$REPO_ROOT/VERSION" "$SRC_REFS/"
cp "$REPO_ROOT"/lib/*.sh "$SRC_REFS/lib/"
cp "$REPO_ROOT/skills/repo/SKILL.md" "$SRC_REFS/skills/repo/"
cp "$REPO_ROOT"/commands/repo/*.md "$SRC_REFS/commands/repo/"
cp "$REPO_ROOT"/hooks/repo/*.sh "$SRC_REFS/hooks/repo/"
cp "$REPO_ROOT"/scripts/repo/*.sh "$REPO_ROOT"/scripts/repo/*.py "$SRC_REFS/scripts/repo/"
chmod +x "$SRC_REFS/install.sh" "$SRC_REFS/uninstall.sh" "$SRC_REFS"/scripts/repo/*.sh "$SRC_REFS"/scripts/repo/*.py
printf '# Shared Ref v1\n' > "$SRC_REFS/skills/repo/references/shared-guide.md"

T_REFS="$(new_target agy-refs)"
HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" -y "$T_REFS" >/dev/null 2>&1
assert_file "install copies reference to .claude/skills/repo/references/" "$T_REFS/.claude/skills/repo/references/shared-guide.md"
assert_file "install copies reference to .agents/skills/repo/references/" "$T_REFS/.agents/skills/repo/references/shared-guide.md"

printf '# Shared Ref v2\n' > "$SRC_REFS/skills/repo/references/shared-guide.md"
(cd "$T_REFS" && HOME="$FAKE_HOME" bash "$T_REFS/.claude/skills/repo/scripts/resync-installed.sh" --source "$SRC_REFS" >/dev/null 2>&1)
assert_contains "resync updates .claude reference" "$(cat "$T_REFS/.claude/skills/repo/references/shared-guide.md")" "v2"
assert_contains "resync updates .agents reference" "$(cat "$T_REFS/.agents/skills/repo/references/shared-guide.md")" "v2"

HOME="$FAKE_HOME" bash "$SRC_REFS/uninstall.sh" -y "$T_REFS" >/dev/null 2>&1
assert_absent "uninstall removes .claude/skills/repo/references/" "$T_REFS/.claude/skills/repo/references"
assert_absent "uninstall removes .agents/skills/repo/references/" "$T_REFS/.agents/skills/repo/references"

# ---------------------------------------------------------------------------
echo ""
echo "-- 5. 2AMLogic/repo AGENTS.md and handoff.md checks --"

assert_contains "repo AGENTS.md preserves Loom markers" "$(cat "$REPO_AGENTS_MD")" "<!-- BEGIN LOOM ORCHESTRATION (AGENTS) -->"
assert_contains "handoff.md detects ANTIGRAVITY_AGENT=1" "$(cat "$HANDOFF_MD")" "ANTIGRAVITY_AGENT=1"
assert_contains "handoff.md checks .agents/hooks.json" "$(cat "$HANDOFF_MD")" ".agents/hooks.json"
assert_contains "handoff.md checks agy --version" "$(cat "$HANDOFF_MD")" "agy --version"
assert_contains "handoff.md emits agy update" "$(cat "$HANDOFF_MD")" "agy update"

# ---------------------------------------------------------------------------
echo ""
echo "-- 6. linked installs (--link): Antigravity hooks, AGENTS.md, references --"

link_into() {  # <target> [install.sh args...] — LINK6_RC / LINK6_OUT
    local t="$1"; shift
    LINK6_OUT="$(cd "$t" && HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" --link --root "$LINK_ROOT6" -y "$@" "$t" 2>&1 </dev/null)"
    LINK6_RC=$?
}

printf '# Shared Ref v3\n' > "$SRC_REFS/skills/repo/references/shared-guide.md"
LINK_ROOT6="$SCRATCH/Team O'Brien"
mkdir -p "$LINK_ROOT6"
VER6="$(tr -d '[:space:]' <"$SRC_REFS/VERSION")"
HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" --host --root "$LINK_ROOT6" >/dev/null 2>&1 </dev/null
assert_eq "--host exits 0 with a source-backed reference" "0" "$?"
HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" --host --root "$LINK_ROOT6" --activate "$VER6" --channel stable >/dev/null 2>&1 </dev/null
assert_eq "--activate exits 0" "0" "$?"
CHAN6="$LINK_ROOT6/repo/versions/$VER6"
assert_file "host tree carries the Claude reference" "$CHAN6/skills/repo/references/shared-guide.md"
assert_file "host tree carries the Codex reference" "$CHAN6/codex-skills/references/shared-guide.md"

# The 0.29.12 channel used the same layout but had only the Claude events.
# Model that payload without fetching release history in shallow CI checkouts.
OLD_CHAN="$LINK_ROOT6/repo/versions/0.29.12"
cp -R "$CHAN6" "$OLD_CHAN"
chmod -R u+w "$OLD_CHAN"
printf '0.29.12\n' > "$OLD_CHAN/VERSION"
rm "$OLD_CHAN/skills/repo/hooks/guard-agy-bridge.sh"
cat > "$OLD_CHAN/hooks/dispatch.sh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    PreToolUse|SessionStart) exit 0 ;;
esac
echo "usage: dispatch.sh <PreToolUse|SessionStart>" >&2
exit 2
EOF
ln -s versions/0.29.12 "$LINK_ROOT6/repo/previous"
T_OLD="$(new_target agy-link-previous)"
link_into "$T_OLD" --link=previous
assert_eq "linking to the preceding release with Antigravity enabled fails" "1" "$LINK6_RC"
assert_contains "the refusal explains how to re-host with Antigravity support" "$LINK6_OUT" \
    "Re-host it from a release with Antigravity support: install.sh --host"
assert_eq "the incompatible link leaves the fresh consumer unchanged" "" "$(git -C "$T_OLD" status --porcelain)"
link_into "$T_OLD" --link=previous --no-codex
assert_eq "the preceding release still supports a link without Antigravity wiring" "0" "$LINK6_RC"
assert_absent "the compatible Claude-only link writes no Antigravity hooks" "$T_OLD/.agents/hooks.json"

# A Claude-only link can coexist with a committed skill collection at the
# exact path that a full linked install would register.
for operation in uninstall copy; do
    target="$(new_target "agy-consumer-registration-$operation")"
    skill=.agents/skills/repo/team-support/SKILL.md
    manifest=.agents/skills.json
    mkdir -p "$target/$(dirname "$skill")"
    printf '# Team support\n' >"$target/$skill"
    printf '{ "entries": [{ "path": ".agents/skills/repo" }] }\n' >"$target/$manifest"
    git -C "$target" add -- "$skill" "$manifest"
    git -C "$target" -c user.email=test@example.com -c user.name='Repo Skills Test' \
        -c commit.gpgsign=false commit -qm "Consumer skill registration"
    link_into "$target" --no-codex
    assert_eq "$operation fixture accepts the Claude-only link" "0" "$LINK6_RC"
    if [[ "$operation" == uninstall ]]; then
        preview="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" "$target" <<<n 2>&1)"
    else
        preview="$(install_into "$target" --dry-run --no-codex)"
    fi
    assert_eq "$operation preview succeeds" "0" "$?"
    assert_not_contains "$operation preview leaves discovery alone" "$preview" "$manifest"
    assert_eq "$operation preview keeps the committed files" "" \
        "$(git -C "$target" status --porcelain -- "$manifest" "$skill")"
    if [[ "$operation" == uninstall ]]; then
        HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$target" >/dev/null
    else
        install_into "$target" --no-codex >/dev/null
    fi
    assert_eq "$operation succeeds over the Claude-only link" "0" "$?"
    assert_eq "$operation keeps the consumer manifest and skill byte for byte" "" \
        "$(git -C "$target" status --porcelain -- "$manifest" "$skill")"
done

# A matching entry can also predate a full link, including a subsequent re-link.
T_REGISTERED="$(new_target agy-already-registered)"
mkdir -p "$T_REGISTERED/.agents"
printf '{ "entries": [{ "path": ".agents/skills/repo" }] }\n' >"$T_REGISTERED/.agents/skills.json"
cp "$T_REGISTERED/.agents/skills.json" "$SCRATCH/original-registration"
link_into "$T_REGISTERED"
assert_eq "full link accepts an existing registration" "0" "$LINK6_RC"
link_into "$T_REGISTERED"
assert_eq "re-link accepts the existing registration" "0" "$LINK6_RC"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_REGISTERED" >/dev/null
assert_eq "uninstall succeeds with a preexisting registration" "0" "$?"
cmp -s "$SCRATCH/original-registration" "$T_REGISTERED/.agents/skills.json"
assert_eq "uninstall preserves the preexisting registration after re-link" "0" "$?"

# If the consumer later adds the same registration again, cleanup owns one.
T_DUP="$(new_target agy-duplicate-registration)"
link_into "$T_DUP"
assert_eq "linked install creates a discovery registration" "0" "$LINK6_RC"
printf '{"entries":[{"path":".agents/skills/repo"},{"path":".agents/skills/repo"}]}\n' >"$T_DUP/.agents/skills.json"
link_into "$T_DUP" --no-codex
assert_eq "opting out removes only the entry the installer added" '[{"path":".agents/skills/repo"}]' \
    "$(jq -c '.entries' "$T_DUP/.agents/skills.json")"

# 6a. fresh link: hooks wired, AGENTS.md pointer updated, bridge executable
T_L1="$(new_target agy-link-fresh)"
printf '# Agents\n' > "$T_L1/AGENTS.md"
link_into "$T_L1" --dry-run
assert_contains "linked dry run previews Antigravity discovery" "$LINK6_OUT" "register linked Repo Skills for Antigravity discovery"
assert_contains "linked dry run previews the hooks.json merge" "$LINK6_OUT" "merge repo-skills-handoff + repo-skills-guard"
assert_absent "linked dry run creates no discovery manifest" "$T_L1/.agents/skills.json"
link_into "$T_L1"
assert_eq "fresh --link exits 0" "0" "$LINK6_RC"
assert_file "linked install wires .agents/hooks.json" "$T_L1/.agents/hooks.json"
assert_eq "linked install wires repo-skills-handoff" "true" "$(jq 'has("repo-skills-handoff")' "$T_L1/.agents/hooks.json" 2>/dev/null)"
assert_eq "linked install wires repo-skills-guard" "true" "$(jq 'has("repo-skills-guard")' "$T_L1/.agents/hooks.json" 2>/dev/null)"
if [[ -x "$T_L1/.claude/skills/repo/hooks/guard-agy-bridge.sh" ]]; then ok "linked bridge is executable through the link"; else no "linked bridge is executable through the link" "$T_L1"; fi
assert_contains "linked install adds the AGENTS.md block" "$(cat "$T_L1/AGENTS.md")" "BEGIN REPO-SKILLS"
assert_contains "linked AGENTS.md block says linked mode" "$(cat "$T_L1/AGENTS.md")" "linked"
assert_contains "linked AGENTS.md advertises the discoverable Antigravity help" "$(cat "$T_L1/AGENTS.md")" '/repo-help'
assert_contains "linked install keeps the original AGENTS.md line" "$(cat "$T_L1/AGENTS.md")" "# Agents"
assert_file "linked install exposes the Claude reference" "$T_L1/.claude/skills/repo/references/shared-guide.md"
# The Codex link targets the channel's codex-skills parent (the contract's
# layout: it holds repo/ and every repo-<verb>/), and the reference guides
# sit directly under the link, as copy mode has them.
assert_file "linked install exposes the umbrella SKILL.md" "$T_L1/.agents/skills/repo/repo/SKILL.md"
assert_file "linked install exposes the Codex reference under the link" "$T_L1/.agents/skills/repo/references/shared-guide.md"
link_into "$T_L1"
assert_eq "re-link exits 0" "0" "$LINK6_RC"
assert_eq "re-link leaves one AGENTS.md block" "1" "$(grep -c 'BEGIN REPO-SKILLS' "$T_L1/AGENTS.md")"
clone_visible_files "$T_L1" || exit 1
discovery_path="$(jq -r '.entries[].path' "$T_L1-clone/.agents/skills.json")"
assert_eq "re-link leaves one discovery entry for the linked parent" ".agents/skills/repo" "$discovery_path"
# Antigravity scans each manifest entry's directory one level deep.
for skill in repo-help repo-handoff; do
    skill_md="$T_L1-clone/$discovery_path/$skill/SKILL.md"
    assert_file "linked clone discovers /$skill through the manifest" "$skill_md"
    assert_contains "discovered /$skill has the expected command name" "$(sed -n '2p' "$skill_md")" "name: $skill"
done

for mode in copy linked; do
    target="$(new_target "agy-ignored-config-$mode")"
    printf '%s\n' '/.agents/hooks.json' > "$target/.gitignore"
    if [[ "$mode" == linked ]]; then
        link_into "$target"
        rc="$LINK6_RC"
        output="$LINK6_OUT"
    else
        output="$(install_into "$target")"
        rc=$?
    fi
    assert_eq "$mode install with ignored hook wiring succeeds" "0" "$rc"
    assert_contains "$mode warns about the ignored hook file and its rule" \
        "$output" ".agents/hooks.json  <- .gitignore:1:/.agents/hooks.json"
    assert_eq "$mode leaves the consumer's ignore rule intact" "/.agents/hooks.json" "$(sed -n '1p' "$target/.gitignore")"
    clone_visible_files "$target" || exit 1
    assert_file "$mode clone gets the bridge" "$target-clone/.claude/skills/repo/hooks/guard-agy-bridge.sh"
    assert_absent "$mode clone lacks the ignored wiring" "$target-clone/.agents/hooks.json"
done

# repo#1718: a `!` rule that restores the hook file leaves it shareable. The
# C9 helper is the only check on this path, and it must not count that rule.
target="$(new_target agy-restored-config)"
printf '%s\n' 'hooks.json' '!/.agents/hooks.json' > "$target/.gitignore"
output="$(install_into "$target")"
assert_eq "install with a hook file that a \`!\` rule restores succeeds" "0" "$?"
assert_not_contains "copy stays silent about a hook file that a \`!\` rule restores" \
    "$output" ".agents/hooks.json  <-"
clone_visible_files "$target" || exit 1
assert_file "a clone gets the restored hook wiring" "$target-clone/.agents/hooks.json"

# The linked preview refuses what the real link refuses (#1697). A hook file
# holding more than one JSON object is diagnosed in the plan, never promised
# as a merge, and the link that follows still declines it and keeps every byte.
T_LINK_INVALID="$(new_target agy-link-invalid-hooks)"
mkdir -p "$T_LINK_INVALID/.agents"
printf '%s\n' '{"mine":{}}' '{"repo-skills-handoff":{}}' '' >"$T_LINK_INVALID/.agents/hooks.json"
cp "$T_LINK_INVALID/.agents/hooks.json" "$SCRATCH/linked-invalid-hooks.json"
LINK_INVALID_STATUS="$(git -C "$T_LINK_INVALID" status --porcelain)"
link_into "$T_LINK_INVALID" --dry-run
assert_eq "linked dry run exits 0 over a hook file with multiple JSON objects" "0" "$LINK6_RC"
assert_contains "linked dry run diagnoses a hook file with multiple JSON objects" "$LINK6_OUT" "must contain one JSON object"
assert_not_contains "linked dry run promises no merge of an invalid hook file" "$LINK6_OUT" "merge repo-skills-handoff"
assert_eq "linked dry run leaves the invalid hook consumer untouched" "$LINK_INVALID_STATUS" "$(git -C "$T_LINK_INVALID" status --porcelain)"
cmp -s "$SCRATCH/linked-invalid-hooks.json" "$T_LINK_INVALID/.agents/hooks.json"
assert_eq "linked dry run leaves the invalid hook file byte for byte" "0" "$?"
link_into "$T_LINK_INVALID"
assert_eq "fresh --link exits 0 over a hook file with multiple JSON objects" "0" "$LINK6_RC"
assert_contains "linked install diagnoses a hook file with multiple JSON objects" "$LINK6_OUT" "must contain one JSON object"
assert_not_contains "linked install claims no update of an invalid hook file" "$LINK6_OUT" "Updated Repo Skills hooks"
cmp -s "$SCRATCH/linked-invalid-hooks.json" "$T_LINK_INVALID/.agents/hooks.json"
assert_eq "linked install leaves the invalid hook file byte for byte" "0" "$?"
link_into "$T_LINK_INVALID" --no-codex --dry-run
assert_contains "linked --no-codex dry run diagnoses a hook file with multiple JSON objects" "$LINK6_OUT" "must contain one JSON object"
assert_not_contains "linked --no-codex dry run promises no removal from an invalid hook file" "$LINK6_OUT" "drop repo-skills-guard and repo-skills-handoff"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T_LINK_INVALID" >/dev/null 2>&1
cmp -s "$SCRATCH/linked-invalid-hooks.json" "$T_LINK_INVALID/.agents/hooks.json"
assert_eq "linked uninstall leaves the invalid hook file byte for byte" "0" "$?"

T_HIDDEN_LINK="$(new_target agy-hidden-link)"
printf '# Consumer instructions\n' > "$T_HIDDEN_LINK/AGENTS.md"
printf '/.agents/skills/repo\n' > "$T_HIDDEN_LINK/.gitignore"
link_into "$T_HIDDEN_LINK" --dry-run
assert_eq "preview of ignored skill link succeeds" 0 "$LINK6_RC"
assert_not_contains "preview omits the pointer to an ignored link" "$LINK6_OUT" "AGENTS.md (marker-bounded"
link_into "$T_HIDDEN_LINK"
assert_eq "install with an ignored skill link succeeds" 0 "$LINK6_RC"
assert_eq "install leaves the consumer's instructions intact for an ignored link" \
    '# Consumer instructions' "$(cat "$T_HIDDEN_LINK/AGENTS.md")"

# Reinstalling after a policy change must retire an earlier committed pointer.
: > "$T_HIDDEN_LINK/.gitignore"
link_into "$T_HIDDEN_LINK"
printf '/.agents/skills/repo\n' > "$T_HIDDEN_LINK/.gitignore"
link_into "$T_HIDDEN_LINK" --dry-run
assert_contains "preview reports removing a now-hidden pointer" "$LINK6_OUT" "remove marker-bounded REPO-SKILLS block"
link_into "$T_HIDDEN_LINK"
assert_not_contains "re-link removes the stale pointer" "$(cat "$T_HIDDEN_LINK/AGENTS.md")" "BEGIN REPO-SKILLS"

# 6b. copy -> link with --no-guard drops the owned guard entry, keeps unrelated ones
T_L2="$(new_target agy-link-optout)"
mkdir -p "$T_L2/.agents"
printf '{"mine":{"SessionStart":[{"type":"command","command":"./mine.sh"}]}}\n' > "$T_L2/.agents/hooks.json"
OTHER_SKILLS='{"entries":[{"path":"tools/skills"}],"exclude":["retired-skill"]}'
printf '%s\n' "$OTHER_SKILLS" > "$T_L2/.agents/skills.json"
chmod 0640 "$T_L2/.agents/skills.json"
HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" -y "$T_L2" >/dev/null 2>&1 </dev/null
assert_eq "copy install wired the guard first" "true" "$(jq 'has("repo-skills-guard")' "$T_L2/.agents/hooks.json")"
link_into "$T_L2" --no-guard
assert_eq "copy -> --link --no-guard exits 0" "0" "$LINK6_RC"
assert_eq "--link --no-guard removes repo-skills-guard" "false" "$(jq 'has("repo-skills-guard")' "$T_L2/.agents/hooks.json")"
assert_eq "--link --no-guard keeps repo-skills-handoff" "true" "$(jq 'has("repo-skills-handoff")' "$T_L2/.agents/hooks.json")"
assert_eq "--link --no-guard preserves unrelated entries" "true" "$(jq 'has("mine")' "$T_L2/.agents/hooks.json")"
assert_eq "linked metadata reports the guard disabled" "disabled" "$(jq -r '.guardHook' "$T_L2/.repo/install-metadata.json")"
assert_eq "linked discovery preserves consumer entries and other fields" "$OTHER_SKILLS" \
    "$(jq -c 'del(.entries[1])' "$T_L2/.agents/skills.json")"
assert_eq "linked discovery preserves the manifest permissions" "640" "$(file_mode "$T_L2/.agents/skills.json")"
HOME="$FAKE_HOME" bash "$SRC_REFS/uninstall.sh" -y "$T_L2" >/dev/null
assert_eq "linked uninstall removes only the Repo Skills discovery entry" "$OTHER_SKILLS" \
    "$(jq -c . "$T_L2/.agents/skills.json")"

install_in_mode() {
    local mode="$1" target="$2"
    shift 2
    if [[ "$mode" == linked ]]; then
        link_into "$target" "$@"
        return "$LINK6_RC"
    fi
    HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" -y "$@" "$target" >/dev/null
}
OTHER_HOOKS='{"mine":{"SessionStart":[{"type":"command","command":"./mine.sh"}]}}'
for before in copy linked; do
    for after in copy linked; do
        transition="$before -> $after"
        T_OPT="$(new_target "agy-optout-$before-$after")"
        mkdir -p "$T_OPT/.agents"
        printf '%s\n' "$OTHER_HOOKS" > "$T_OPT/.agents/hooks.json"
        printf '# Consumer instructions\n' > "$T_OPT/AGENTS.md"
        install_in_mode "$before" "$T_OPT"
        assert_eq "$transition starts with owned hooks wired" "true" \
            "$(jq 'has("repo-skills-guard") and has("repo-skills-handoff")' "$T_OPT/.agents/hooks.json")"
        install_in_mode "$after" "$T_OPT" --no-codex --no-guard
        assert_eq "$transition honors the combined opt-out" "0" "$?"
        assert_eq "$transition removes both owned hooks and preserves the consumer entry" "$OTHER_HOOKS" \
            "$(jq -c . "$T_OPT/.agents/hooks.json")"
        assert_eq "$transition removes the stale pointer and preserves consumer instructions" \
            "# Consumer instructions" "$(cat "$T_OPT/AGENTS.md")"
        assert_absent "$transition leaves no managed discovery manifest after opting out" "$T_OPT/.agents/skills.json"
    done
done

# 6c. copy -> link converts source-backed references; consumer-owned ones still refuse
T_L3="$(new_target agy-link-convert)"
HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" -y "$T_L3" >/dev/null 2>&1 </dev/null
assert_file "copy install wrote the Claude reference" "$T_L3/.claude/skills/repo/references/shared-guide.md"
# The preview decides the guard as the link does, once the copy install's own
# entries are gone: previewed_guard and the installed keys must agree.
previewed_guard() {  # <--link --dry-run output> — true | false | none
    case "$1" in
        *".agents/hooks.json (merge repo-skills-handoff + repo-skills-guard; idempotent)"*) echo true ;;
        *".agents/hooks.json (merge repo-skills-handoff; drop repo-skills-guard; idempotent)"*) echo false ;;
        *) echo none ;;
    esac
}
T_L3_SETTINGS="$(cat "$T_L3/.claude/settings.json")"
T_L3_HOOKS="$(cat "$T_L3/.agents/hooks.json")"
link_into "$T_L3" --dry-run
assert_eq "copy -> --link --dry-run exits 0" "0" "$LINK6_RC"
L3_PREVIEWED="$(previewed_guard "$LINK6_OUT")"
assert_eq "the copy -> link preview keeps the guard" "true" "$L3_PREVIEWED"
assert_not_contains "...and does not take the copy install's guard for another tool's" "$LINK6_OUT" "another destructive-command guard is already wired"
assert_eq "...and leaves settings.json as it was" "$T_L3_SETTINGS" "$(cat "$T_L3/.claude/settings.json")"
assert_eq "...and leaves .agents/hooks.json as it was" "$T_L3_HOOKS" "$(cat "$T_L3/.agents/hooks.json")"
link_into "$T_L3"
assert_eq "copy -> --link converts shipped references (exit 0)" "0" "$LINK6_RC"
assert_eq "the link installs the guard decision the preview named" "$L3_PREVIEWED" "$(jq 'has("repo-skills-guard")' "$T_L3/.agents/hooks.json")"

# Another tool's guard beside the copy install's own is still deferred to.
T_L3_OTHER="$(new_target agy-link-convert-other-guard)"
HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" -y "$T_L3_OTHER" >/dev/null 2>&1 </dev/null
jq '.hooks.PreToolUse += [{matcher:"Bash",hooks:[{type:"command",command:"${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh"}]}]' \
    "$T_L3_OTHER/.claude/settings.json" >"$SCRATCH/other-guard.json"
cp "$SCRATCH/other-guard.json" "$T_L3_OTHER/.claude/settings.json"
link_into "$T_L3_OTHER" --dry-run
L3_PREVIEWED="$(previewed_guard "$LINK6_OUT")"
assert_eq "the copy -> link preview defers to another tool's guard" "false" "$L3_PREVIEWED"
link_into "$T_L3_OTHER"
assert_eq "copy -> --link beside another guard exits 0" "0" "$LINK6_RC"
assert_eq "...and the link defers as previewed" "$L3_PREVIEWED" "$(jq 'has("repo-skills-guard")' "$T_L3_OTHER/.agents/hooks.json")"
if [[ -L "$T_L3/.claude/skills/repo" ]]; then ok "converted consumer links .claude/skills/repo"; else no "converted consumer links .claude/skills/repo" "$LINK6_OUT"; fi

# The link and its preview stage settings.json, which can hold secrets, in one
# private directory and read the guard decision from that copy. A fault or a
# cancellation must leave no copy behind and announce no decision. The shims
# fail a rename out of the private directory, fail or cancel at the guard
# lookup, and save settings.json from another process just before it is staged.
FAULT_BIN="$SCRATCH/fault-bin"
mkdir -p "$FAULT_BIN"
cat >"$FAULT_BIN/mktemp" <<EOF
#!/usr/bin/env bash
if [[ "\$FAULT" == save && "\$*" == *"/.claude/.settings."* ]]; then
    cp "$SCRATCH/fault-save.json" "$SCRATCH/fault-save.tmp"
    "$(command -v mv)" -f "$SCRATCH/fault-save.tmp" "\$FAULT_TARGET/.claude/settings.json"
    : >"$SCRATCH/fault-saved"
fi
exec "$(command -v mktemp)" "\$@"
EOF
cat >"$FAULT_BIN/mv" <<EOF
#!/usr/bin/env bash
if [[ "\$FAULT" == rename && "\$*" == *"/repo-settings."* ]]; then exit 1; fi
exec "$(command -v mv)" "\$@"
EOF
cat >"$FAULT_BIN/jq" <<EOF
#!/usr/bin/env bash
if [[ "\$1 \$2 \$3" == "-c --arg previous" ]]; then
    : >"$SCRATCH/fault-lookup"
    if [[ "\$FAULT" == lookup ]]; then exit 5; fi
    if [[ "\$FAULT" == cancel ]]; then kill -TERM "\$(cat "$SCRATCH/fault-pid")"; fi
fi
exec "$(command -v jq)" "\$@"
EOF
chmod +x "$FAULT_BIN/mktemp" "$FAULT_BIN/mv" "$FAULT_BIN/jq"
# SIGTERM only: a suite started in the background inherits SIGINT ignored, and
# the installer could not trap it. Both handlers exit the same way.
fault_link() {  # <rename|lookup|cancel|save> <target> [install.sh args...] — FAULT_RC / FAULT_OUT / FAULT_TMP
    local fault="$1" t="$2"; shift 2
    FAULT_TMP="$(mktemp -d "$SCRATCH/fault-tmp.XXXXXX")"
    rm -f "$SCRATCH/fault-lookup" "$SCRATCH/fault-saved"
    FAULT="$fault" FAULT_TARGET="$t" TMPDIR="$FAULT_TMP" HOME="$FAKE_HOME" PATH="$FAULT_BIN:$PATH" \
        bash "$SRC_REFS/install.sh" --link --root "$LINK_ROOT6" -y "$@" "$t" >"$SCRATCH/fault-out" 2>&1 </dev/null &
    echo "$!" >"$SCRATCH/fault-pid"
    wait "$!"
    FAULT_RC=$?
    FAULT_OUT="$(cat "$SCRATCH/fault-out")"
}
consumer_state() {  # <target> — every path with its checksum or link target
    (cd "$1" && find . -path ./.git -prune -o \( -type f -o -type l \) -print | LC_ALL=C sort |
        while IFS= read -r f; do
            if [[ -L "$f" ]]; then echo "$f -> $(readlink "$f")"; else echo "$f $(cksum <"$f")"; fi
        done)
}
T_FAULT="$(new_target agy-link-fault)"
HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" -y "$T_FAULT" >/dev/null 2>&1 </dev/null
FAULT_STATE="$(consumer_state "$T_FAULT")"
assert_contains "fixture: the copy install wired settings.json" "$FAULT_STATE" "./.claude/settings.json"

for fault in rename lookup cancel; do
    fault_link "$fault" "$T_FAULT" --dry-run
    if [[ "$fault" == cancel ]]; then
        assert_eq "a preview cancelled at the guard lookup exits 143" "143" "$FAULT_RC"
    else
        assert_eq "a preview under the $fault fault exits 0" "0" "$FAULT_RC"
        assert_contains "...and says why there is no plan" "$FAULT_OUT" "The hooks cannot be merged into"
    fi
    if [[ "$fault" != rename ]]; then assert_file "...after reaching the guard lookup" "$SCRATCH/fault-lookup"; fi
    assert_eq "...and announces no guard decision for .agents/hooks.json" "none" "$(previewed_guard "$FAULT_OUT")"
    assert_not_contains "...nor one for settings.json" "$FAULT_OUT" "PreToolUse"
    assert_eq "...and leaves no scratch file" "" "$(ls -A "$FAULT_TMP")"
    assert_eq "...and leaves the consumer untouched" "$FAULT_STATE" "$(consumer_state "$T_FAULT")"
done
for fault in rename lookup; do
    fault_link "$fault" "$T_FAULT"
    assert_eq "a link under the $fault fault exits 1" "1" "$FAULT_RC"
    assert_eq "...and leaves no scratch file" "" "$(ls -A "$FAULT_TMP")"
    assert_eq "...and leaves the copy install untouched" "$FAULT_STATE" "$(consumer_state "$T_FAULT")"
done

# The linked -> copy switch edits settings.json without that private directory.
T_UNLINK="$(new_target agy-unlink-fault)"
link_into "$T_UNLINK"
FAULT_STATE="$(cat "$T_UNLINK/.claude/settings.json")"
FAULT_TMP="$(mktemp -d "$SCRATCH/fault-tmp.XXXXXX")"
FAULT=rename TMPDIR="$FAULT_TMP" HOME="$FAKE_HOME" PATH="$FAULT_BIN:$PATH" \
    bash "$SRC_REFS/install.sh" -y "$T_UNLINK" >/dev/null 2>&1 </dev/null
assert_eq "a linked -> copy switch under the rename fault exits 1" "1" "$?"
assert_eq "...and leaves no copy of the settings in scratch storage" "" "$(find "$FAULT_TMP" -name 'repo-settings.*')"
assert_eq "...and leaves settings.json as it was" "$FAULT_STATE" "$(cat "$T_UNLINK/.claude/settings.json")"

# One decision for both files, read from the settings that are published: a
# save that lands just before staging must not leave both runtimes without a
# guard, nor one Bash block with two.
OTHER_GUARD="\${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh"
jq -n --arg c "$OTHER_GUARD" \
    '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:$c}]}]}}' >"$SCRATCH/with-other-guard.json"
printf '%s\n' '{"env":{"test":"edit"}}' >"$SCRATCH/without-other-guard.json"
bash_guards() {  # <target> — one word per Bash PreToolUse command: other | ours
    jq -r --arg c "$OTHER_GUARD" '[.hooks.PreToolUse[]? | select(.matcher == "Bash") | .hooks[] |
        if .command == $c then "other" else "ours" end] | join(" ")' "$1/.claude/settings.json"
}
for saved in without with; do
    if [[ "$saved" == with ]]; then before=without guards=other agy=false; else before=with guards=ours agy=true; fi
    T_SAVE="$(new_target "agy-link-save-$saved")"
    mkdir -p "$T_SAVE/.claude"
    cp "$SCRATCH/$before-other-guard.json" "$T_SAVE/.claude/settings.json"
    cp "$SCRATCH/$saved-other-guard.json" "$SCRATCH/fault-save.json"
    fault_link save "$T_SAVE"
    assert_eq "a link exits 0 when settings $saved another guard are saved at staging" "0" "$FAULT_RC"
    assert_file "...and the fixture did save them" "$SCRATCH/fault-saved"
    assert_eq "...and settings.json has one Bash guard" "$guards" "$(bash_guards "$T_SAVE")"
    assert_eq "...and .agents/hooks.json follows the same decision" "$agy" "$(jq 'has("repo-skills-guard")' "$T_SAVE/.agents/hooks.json")"
    assert_eq "...and no staged settings are left" "" "$(find "$T_SAVE/.claude" -name '.settings.*')"
done

# The same race on .agents/hooks.json: another tool saves the file while the
# editor computes its change. The save must survive, whether the edit would
# have deleted the file or replaced it. The shims save at the ownership check
# or at staging; `churn` saves new contents at every staging.
SAVE_BIN="$SCRATCH/hooks-save-bin"
mkdir -p "$SAVE_BIN"
cat >"$SAVE_BIN/save" <<EOF
#!/usr/bin/env bash
if [[ "\$SAVE_AT" == churn ]]; then
    echo x >>"$SCRATCH/hooks-saved"
    printf '{"repo-skills-handoff":{},"save":%s}\n' "\$(wc -l <"$SCRATCH/hooks-saved")" >"$SCRATCH/hooks-save.json"
else
    : >"$SCRATCH/hooks-saved"
fi
cp "$SCRATCH/hooks-save.json" "$SCRATCH/hooks-save.tmp"
mv -f "$SCRATCH/hooks-save.tmp" "\$SAVE_TARGET/.agents/hooks.json"
EOF
cat >"$SAVE_BIN/jq" <<EOF
#!/usr/bin/env bash
"$(command -v jq)" "\$@"
rc=\$?
if [[ "\$SAVE_AT" == check && \$rc == 0 && "\$*" == *'has("repo-skills-handoff") or has("repo-skills-guard")'* ]]; then
    "$SAVE_BIN/save"
fi
exit \$rc
EOF
cat >"$SAVE_BIN/mktemp" <<EOF
#!/usr/bin/env bash
if [[ "\$SAVE_AT" == stage || "\$SAVE_AT" == churn ]] && [[ "\$*" == *"/.agents/.hooks."* ]]; then "$SAVE_BIN/save"; fi
exec "$(command -v mktemp)" "\$@"
EOF
chmod +x "$SAVE_BIN/save" "$SAVE_BIN/jq" "$SAVE_BIN/mktemp"
save_during() {  # <check|stage|churn> <copy|linked|uninstall> <target> [install.sh args...] — SAVE_RC / SAVE_OUT
    local at="$1" run="$2" t="$3"; shift 3
    local -a cmd=(bash "$SRC_REFS/install.sh" -y)
    case "$run" in
        linked) cmd+=(--link --root "$LINK_ROOT6") ;;
        uninstall) cmd=(bash "$UNINSTALL_SH" -y) ;;
    esac
    rm -f "$SCRATCH/hooks-saved"
    SAVE_OUT="$(SAVE_AT="$at" SAVE_TARGET="$t" HOME="$FAKE_HOME" PATH="$SAVE_BIN:$PATH" \
        "${cmd[@]}" "$@" "$t" 2>&1 </dev/null)"
    SAVE_RC=$?
}
hook_keys() { jq -rs 'map(keys | join(" ")) | join(" | ")' "$1/.agents/hooks.json" 2>&1; }

T_RACE_COPY="$(new_target agy-hooks-save-copy)"
HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" -y "$T_RACE_COPY" >/dev/null 2>&1 </dev/null
T_RACE_LINKED="$(new_target agy-hooks-save-linked)"
link_into "$T_RACE_LINKED"
for run in copy linked uninstall; do
    fixture="$T_RACE_COPY"; args=(--no-codex)
    if [[ "$run" == linked ]]; then fixture="$T_RACE_LINKED"; fi
    if [[ "$run" == uninstall ]]; then args=(); fi
    for at in check stage; do
        for saved in only beside invalid; do
            T_RACE="$SCRATCH/agy-hooks-save-$run-$at-$saved"
            cp -R "$fixture" "$T_RACE"
            case "$saved" in
                only)   # our keys alone: the edit would delete the file
                    jq '.["loom-guards"] = {}' "$fixture/.agents/hooks.json" >"$SCRATCH/hooks-save.json"
                    want="loom-guards" ;;
                beside) # a sibling is already there: the edit would replace the file
                    jq '.mine = {}' "$fixture/.agents/hooks.json" >"$T_RACE/.agents/hooks.json"
                    jq '.["loom-guards"] = {}' "$T_RACE/.agents/hooks.json" >"$SCRATCH/hooks-save.json"
                    want="loom-guards mine" ;;
                invalid)
                    cp "$SCRATCH/invalid-hooks.json" "$SCRATCH/hooks-save.json"
                    want="mine | repo-skills-handoff" ;;
            esac
            save_during "$at" "$run" "$T_RACE" ${args[@]+"${args[@]}"}
            label="$run removal, save at $at ($saved)"
            assert_eq "$label: exits 0" "0" "$SAVE_RC"
            assert_file "$label: the fixture did save" "$SCRATCH/hooks-saved"
            assert_eq "$label: keeps what was saved" "$want" "$(hook_keys "$T_RACE")"
            if [[ "$saved" == invalid ]]; then
                cmp -s "$SCRATCH/invalid-hooks.json" "$T_RACE/.agents/hooks.json"
                assert_eq "$label: leaves the saved file byte for byte" "0" "$?"
                assert_contains "$label: diagnoses it" "$SAVE_OUT" "must contain one JSON object"
            fi
            assert_eq "$label: leaves no staged file" "" "$(find "$T_RACE/.agents" -name '.hooks.*')"
        done
    done
done

# An install merges into what was saved, also when there was no file to read.
for run in copy linked; do
    for before in absent present; do
        T_RACE="$(new_target "agy-hooks-save-merge-$run-$before")"
        mkdir -p "$T_RACE/.agents"
        if [[ "$before" == present ]]; then printf '{"mine":{}}\n' >"$T_RACE/.agents/hooks.json"; fi
        printf '{"loom-guards":{},"mine":{}}\n' >"$SCRATCH/hooks-save.json"
        save_during stage "$run" "$T_RACE"
        assert_eq "$run install, save at staging (hook file $before): exits 0" "0" "$SAVE_RC"
        assert_file "...and the fixture did save" "$SCRATCH/hooks-saved"
        assert_eq "...and both the save and our keys are there" \
            "loom-guards mine repo-skills-guard repo-skills-handoff" "$(hook_keys "$T_RACE")"
    done
done

# A file that never settles is left as last saved, with a warning.
T_RACE="$SCRATCH/agy-hooks-save-churn"
cp -R "$T_RACE_COPY" "$T_RACE"
save_during churn copy "$T_RACE" --no-codex
assert_eq "a hook file saved at every attempt: exits 0" "0" "$SAVE_RC"
assert_contains "...and says so" "$SAVE_OUT" "kept changing during the edit"
cmp -s "$SCRATCH/hooks-save.json" "$T_RACE/.agents/hooks.json"
assert_eq "...and keeps the last save byte for byte" "0" "$?"
assert_eq "...and leaves no staged file" "" "$(find "$T_RACE/.agents" -name '.hooks.*')"

# Settings the link refuses are refused in the preview too, guard or no guard.
printf '%s\n' '{"env":{}}' '{"hooks":{}}' >"$T_FAULT/.claude/settings.json"
FAULT_STATE="$(consumer_state "$T_FAULT")"
for policy in --yes --no-guard; do
    link_into "$T_FAULT" "$policy" --dry-run
    assert_eq "--link $policy --dry-run exits 0 over invalid settings.json" "0" "$LINK6_RC"
    assert_contains "...and diagnoses the file" "$LINK6_OUT" "The hooks cannot be merged into"
    assert_not_contains "...and promises no write" "$LINK6_OUT" "Would write:"
    link_into "$T_FAULT" "$policy"
    assert_eq "--link $policy refuses the same settings.json" "1" "$LINK6_RC"
    assert_eq "...and changes nothing" "$FAULT_STATE" "$(consumer_state "$T_FAULT")"
done

T_L4="$(new_target agy-link-foreign)"
HOME="$FAKE_HOME" bash "$SRC_REFS/install.sh" -y "$T_L4" >/dev/null 2>&1 </dev/null
printf 'mine\n' > "$T_L4/.claude/skills/repo/references/mine.md"
link_into "$T_L4"
if [[ "$LINK6_RC" -ne 0 ]]; then ok "a consumer-owned reference still refuses conversion"; else no "a consumer-owned reference still refuses conversion" "exit 0"; fi
assert_contains "the refusal names the consumer-owned file" "$LINK6_OUT" "mine.md"
assert_eq "the refusal leaves the consumer copy untouched" "mine" "$(cat "$T_L4/.claude/skills/repo/references/mine.md")"

# 6d. handoff preflight verifies the ACTIVE command, not a basename
PF_BLOCK="$SCRATCH/preflight-block.sh"
awk '/^```bash$/ { block = 1; next } block && /^```$/ { exit } block { print }' \
    "$REPO_ROOT/skills/repo/references/handoff-runtimes.md" > "$PF_BLOCK"
T_PF="$(new_target agy-preflight)"
mkdir -p "$T_PF/.agents" "$T_PF/.claude/skills/repo/hooks"
printf '.claude/handoff.md\n' > "$T_PF/.gitignore"
for _f in agy-handoff.sh guard-agy-bridge.sh session-start-handoff.sh; do
    cp "$REPO_ROOT/hooks/repo/$_f" "$T_PF/.claude/skills/repo/hooks/$_f"
done
preflight() {  # <hooks.json body> -> pass|fail
    printf '%s\n' "$1" > "$T_PF/.agents/hooks.json"
    if (cd "$T_PF" && bash "$PF_BLOCK") >/dev/null 2>&1; then echo pass; else echo fail; fi
}
_cmd='../.claude/skills/repo/hooks/agy-handoff.sh'
_wiring='{"repo-skills-handoff":{"SessionStart":[{"type":"command","command":"'"$_cmd"'"}]}}'
assert_eq "preflight passes for the installer's normal entry" "pass" \
    "$(preflight "$_wiring")"
assert_eq "preflight rejects a second JSON object after the hook configuration" "fail" \
    "$(preflight "$_wiring"$'\n''{}')"
assert_eq "preflight rejects an extra JSON value before the hook configuration" "fail" \
    "$(preflight 'null'$'\n'"$_wiring")"
assert_eq "preflight accepts the default command type" "pass" \
    "$(preflight "$(jq 'del(.["repo-skills-handoff"].SessionStart[0].type)' <<<"$_wiring")")"
assert_eq "preflight rejects an unsupported handler type" "fail" \
    "$(preflight "$(jq '.["repo-skills-handoff"].SessionStart[0].type = "other"' <<<"$_wiring")")"
assert_eq "preflight fails with no reader even when the note is ignored" "fail" "$(preflight '{}')"
assert_eq "preflight fails for a disabled entry" "fail" \
    "$(preflight '{"repo-skills-handoff":{"enabled":false,"SessionStart":[{"type":"command","command":"'"$_cmd"'"}]}}')"
assert_eq "preflight fails for a disabled hook definition" "fail" \
    "$(preflight '{"repo-skills-handoff":{"SessionStart":[{"type":"command","enabled":false,"command":"'"$_cmd"'"}]}}')"
assert_eq "preflight rejects legacy direct-bridge wiring" "fail" \
    "$(preflight '{"repo-skills-handoff":{"SessionStart":[{"type":"command","command":"../.claude/skills/repo/hooks/guard-agy-bridge.sh"}]}}')"
mv "$T_PF/.claude/skills/repo/hooks/agy-handoff.sh" "$SCRATCH/preflight-entry"
assert_eq "preflight rejects a missing managed SessionStart entry" fail "$(preflight "$_wiring")"
mv "$SCRATCH/preflight-entry" "$T_PF/.claude/skills/repo/hooks/agy-handoff.sh"
: > "$T_PF/.gitignore"
assert_eq "preflight passes with a reader when the note is not ignored (check 4 never blocks, #1602)" "pass" "$(preflight "$_wiring")"
assert_eq "an unignored note does not mask a missing reader" "fail" "$(preflight '{}')"
assert_eq "an unignored note does not mask a disabled entry" "fail" \
    "$(preflight '{"repo-skills-handoff":{"enabled":false,"SessionStart":[{"type":"command","command":"'"$_cmd"'"}]}}')"

# 6e. check 4 reports and auto-fixes; it never decides the exit status (#1602).
# install.sh writes no .claude/handoff.md rule, so the block used to exit 1 on
# every fresh install before reaching its reader check — the only runtime
# where a missing rule blocked instead of auto-fixing.
pf_run() { (cd "$1" && bash "$PF_BLOCK" </dev/null 2>&1); }
# Exercise the copy installer and its published preflight with each sibling
# pinned in turn. The legacy protocol accepts an empty probe and returns no
# version token. Log stdin separately so a request reaching it is observable.
for pinned in guard-agy-bridge.sh session-start-handoff.sh; do
    target="$(new_target "pin-$pinned")"
    rel=".claude/skills/repo/hooks/$pinned"
    mkdir -p "$target/.repo" "$target/.claude/skills/repo/hooks"
    printf '%s\n' "$rel" > "$target/.repo/resync-ignore"
    cat > "$target/$rel" <<'LEGACY'
#!/usr/bin/env bash
input=$(cat)
[[ -z "$input" ]] || echo received >> "$EVENT_LOG"
echo '{}'
LEGACY
    chmod +x "$target/$rel"
    cp "$target/$rel" "$SCRATCH/pinned-original"
    install_into "$target" >/dev/null
    assert_eq "copy install succeeds with pinned $pinned" 0 "$?"
    cmp -s "$SCRATCH/pinned-original" "$target/$rel"
    assert_eq "copy install preserves the pinned $pinned" 0 "$?"
    pf_run "$target" >/dev/null
    assert_eq "preflight reports an incompatible $pinned" 1 "$?"
    : > "$target/.claude/handoff.md"
    command_text=$(jq -er '."repo-skills-handoff".SessionStart[0].command' "$target/.agents/hooks.json")
    result="$(cd "$target/.agents" && jq -cn --arg cwd "$PWD" '{cwd:$cwd,hookEventName:"SessionStart"}' \
        | "${HANDOFF_ENV[@]}" EVENT_LOG="$target/events" sh -c "$command_text")"
    assert_eq "installed command emits an empty response with pinned $pinned" '{}' "$result"
    assert_absent "the legacy $pinned receives no event" "$target/events"
    chmod 0644 "$target/$rel"
    install_into "$target" >/dev/null
    assert_eq "reinstall preserves the mode of pinned $pinned" 644 "$(file_mode "$target/$rel")"
done

T_FRESH="$(new_target agy-preflight-fresh)"
install_into "$T_FRESH" >/dev/null
git -C "$T_FRESH" check-ignore -q .claude/handoff.md
assert_eq "a fresh install leaves .claude/handoff.md unignored" "1" "$?"
FRESH_OUT="$(pf_run "$T_FRESH")"
assert_eq "the published block passes on a fresh install with no ignore rule" "0" "$?"
assert_contains "the block reports the missing ignore rule" "$FRESH_OUT" \
    "check 4: .claude/handoff.md is not gitignored"
printf '.claude/handoff.md\n' >> "$T_FRESH/.gitignore"
git -C "$T_FRESH" check-ignore -q .claude/handoff.md
assert_eq "the entry the guide's repair adds makes check-ignore succeed" "0" "$?"
FRESH_OUT="$(pf_run "$T_FRESH")"
assert_eq "the block still passes after the repair" "0" "$?"
assert_contains "the block reports the note as gitignored after the repair" "$FRESH_OUT" \
    "check 4: .claude/handoff.md is gitignored"
assert_not_contains "a repaired rule is not reported missing again" "$FRESH_OUT" "not gitignored"
# A tracked note is in the index already: no ignore rule protects it, and the
# verdict must not call it safe.
mkdir -p "$T_FRESH/.claude"
printf '# Handoff\n' > "$T_FRESH/.claude/handoff.md"
START_CMD_COPY=$(jq -er '."repo-skills-handoff".SessionStart[0].command' "$T_FRESH/.agents/hooks.json")
COPY_OUT="$(cd "$T_FRESH/.agents" && jq -cn --arg cwd "$PWD" '{cwd:$cwd,hookEventName:"SessionStart"}' \
    | "${HANDOFF_ENV[@]}" sh -c "$START_CMD_COPY")"
assert_contains "the preflighted copy emits a pointer for a local note" \
    "$(jq -r '.injectSteps[0].systemMessage.systemMessage' <<<"$COPY_OUT")" "$T_FRESH/.claude/handoff.md"
git -C "$T_FRESH" add -f .claude/handoff.md
FRESH_OUT="$(pf_run "$T_FRESH")"
assert_eq "a tracked note does not block the reader check" "0" "$?"
assert_contains "a tracked note is not reported as safe" "$FRESH_OUT" \
    "check 4: .claude/handoff.md is TRACKED"
# The step-4 write gate is `git check-ignore -q`: it must stay failing for a
# tracked note even with the entry present, and for an entry a `!` rule beats.
git -C "$T_FRESH" check-ignore -q .claude/handoff.md
assert_eq "the write gate fails for a tracked note despite the entry" "1" "$?"
git -C "$T_FRESH" rm -q --cached .claude/handoff.md
printf '!.claude/*.md\n' >> "$T_FRESH/.gitignore"
FRESH_OUT="$(pf_run "$T_FRESH")"
assert_contains "an overridden entry is not reported as safe" "$FRESH_OUT" \
    "check 4: .claude/handoff.md is not gitignored"
git -C "$T_FRESH" check-ignore -q .claude/handoff.md
assert_eq "the write gate fails when a later rule overrides the entry" "1" "$?"
assert_contains "check-ignore -v names the overriding rule" \
    "$(git -C "$T_FRESH" check-ignore -v .claude/handoff.md)" '!.claude/*.md'
# The verdict is a report, not a pass: with no reader the block still fails.
printf '{}\n' > "$T_FRESH/.agents/hooks.json"
pf_run "$T_FRESH" >/dev/null
assert_eq "a fresh install with no reader still fails the preflight" "1" "$?"

# 6f. check 4 asks at the note's destination (repo#1618). From a linked
# worktree /repo:handoff writes the note to the main checkout, because Loom
# removes a merged worktree and an ignored file does not keep it, so the
# verdict must come from the MAIN checkout's ignore rules. The worktree here
# carries the entry and the main checkout does not: the one arrangement where
# asking in the wrong checkout reports a note safe that is not.
T_WTM="$(new_target agy-preflight-main)"
install_into "$T_WTM" >/dev/null
: > "$T_WTM/.gitignore"
git -C "$T_WTM" -c user.email=test@example.com -c user.name='Repo Skills Test' \
    -c commit.gpgsign=false add .gitignore >/dev/null
git -C "$T_WTM" -c user.email=test@example.com -c user.name='Repo Skills Test' \
    -c commit.gpgsign=false commit -qm "gitignore" >/dev/null
T_WTL="$SCRATCH/agy-preflight-wt"
git -C "$T_WTM" worktree add -q -b wt "$T_WTL" >/dev/null 2>&1
printf '.claude/handoff.md\n' > "$T_WTL/.gitignore"
WT_OUT="$(pf_run "$T_WTL")"
assert_contains "linked worktree: check 4 reports the main checkout's missing rule, not the worktree's entry" \
    "$WT_OUT" "check 4: .claude/handoff.md is not gitignored"
assert_not_contains "linked worktree: the worktree's own entry is not consulted" "$WT_OUT" \
    "check 4: .claude/handoff.md is gitignored"
printf '.claude/handoff.md\n' > "$T_WTM/.gitignore"
WT_OUT="$(pf_run "$T_WTL")"
assert_contains "linked worktree: the main checkout's entry is what makes the note safe" "$WT_OUT" \
    "check 4: .claude/handoff.md is gitignored"
mkdir -p "$T_WTM/.claude"
printf '# Handoff\n' > "$T_WTM/.claude/handoff.md"
git -C "$T_WTM" -c commit.gpgsign=false add -f .claude/handoff.md
WT_OUT="$(pf_run "$T_WTL")"
assert_contains "linked worktree: a note tracked in the main checkout is reported TRACKED" "$WT_OUT" \
    "check 4: .claude/handoff.md is TRACKED"
git -C "$T_WTM" rm -q --cached .claude/handoff.md
# The main checkout itself is unchanged by the rule.
WT_OUT="$(pf_run "$T_WTM")"
assert_contains "main checkout: check 4 reads its own rules as before" "$WT_OUT" \
    "check 4: .claude/handoff.md is gitignored"

# Run the exact hook commands from the linked consumer's .agents directory.
printf '.claude/handoff.md\n' > "$T_L1/.gitignore"
printf '# Handoff\nNext: verify linked dispatch\n' > "$T_L1/.claude/handoff.md"
LINK_HOOKS="$T_L1/.agents/hooks.json"
PRE_CMD="$(jq -r '."repo-skills-guard".PreToolUse[0].hooks[0].command' "$LINK_HOOKS")"
START_CMD="$(jq -r '."repo-skills-handoff".SessionStart[0].command' "$LINK_HOOKS")"
PRE_PAYLOAD="$(jq -nc --arg cwd "$T_L1" '{
    cwd:$cwd, hookEventName:"PreToolUse", toolCall:{name:"run_command", args:{CommandLine:"git status"}}
}')"
START_PAYLOAD="$(jq -nc --arg cwd "$T_L1/.agents" '{cwd:$cwd, hookEventName:"SessionStart"}')"
run_linked_hook() { # <command> <payload>
    (cd "$T_L1/.agents" && "${HANDOFF_ENV[@]}" sh -c "$1" <<<"$2")
}
linked_preflight() {
    (cd "$T_L1" && bash "$PF_BLOCK" </dev/null)
}
LINK_ERR="$SCRATCH/linked-hook.err"
assert_eq "linked guard dispatches a harmless command as Antigravity JSON" '{"decision":"allow"}' \
    "$(run_linked_hook "$PRE_CMD" "$PRE_PAYLOAD")"
LINK_START="$(run_linked_hook "$START_CMD" "$START_PAYLOAD")"
assert_eq "linked SessionStart exits 0" "0" "$?"
LINK_MSG="$(jq -r '.injectSteps[0].systemMessage.systemMessage // empty' <<<"$LINK_START")"
assert_contains "linked SessionStart announces the note's path in Antigravity format" \
    "$LINK_MSG" "$T_L1/.claude/handoff.md"
assert_not_contains "linked SessionStart carries no note text (#1606)" \
    "$LINK_MSG" "Next: verify linked dispatch"
LINK_PF_OUT="$(linked_preflight 2>/dev/null)"
assert_eq "preflight accepts the installed linked dispatcher" "0" "$?"
assert_contains "preflight reports the linked consumer's ignored note" "$LINK_PF_OUT" \
    "check 4: .claude/handoff.md is gitignored"
# A linked install leaves .gitignore alone, so its note is unignored until the
# operator adds the entry: the reader check must pass regardless.
: > "$T_L1/.gitignore"
LINK_PF_OUT="$(linked_preflight 2>/dev/null)"
assert_eq "preflight accepts a linked consumer whose note is not ignored" "0" "$?"
assert_contains "preflight reports the linked consumer's unignored note" "$LINK_PF_OUT" \
    "check 4: .claude/handoff.md is not gitignored"
printf '.claude/handoff.md\n' > "$T_L1/.gitignore"

# A host-only upgrade leaves the consumer's wiring as an earlier release wrote
# it, with the agy:SessionStart spelling (#1606).
cp "$LINK_HOOKS" "$SCRATCH/link-hooks.current"
jq '."repo-skills-handoff".SessionStart[0].command |= sub("agy:HandoffPointer"; "agy:SessionStart")' \
    "$SCRATCH/link-hooks.current" >"$LINK_HOOKS"
OLD_CMD="$(jq -r '."repo-skills-handoff".SessionStart[0].command' "$LINK_HOOKS")"
assert_contains "the upgrade fixture carries the earlier spelling" "$OLD_CMD" '"$d" agy:SessionStart &&'
linked_preflight >/dev/null 2>&1
assert_eq "preflight accepts the earlier managed spelling after a host upgrade" "0" "$?"
OLD_MSG="$(run_linked_hook "$OLD_CMD" "$START_PAYLOAD" | jq -r '.injectSteps[0].systemMessage.systemMessage // empty')"
assert_contains "the earlier command still announces the note's path" "$OLD_MSG" "$T_L1/.claude/handoff.md"
assert_not_contains "the earlier command carries no note text" "$OLD_MSG" "Next: verify linked dispatch"
# The same wiring on a channel without pointer support still fails.
LINK_HOOK="$LINK_ROOT6/repo/stable/skills/repo/hooks/session-start-handoff.sh"
cp "$LINK_HOOK" "$SCRATCH/link-handoff.original"
chmod u+w "$LINK_HOOK"   # the version tree is read-only
printf '#!/usr/bin/env bash\nexit 0\n' >"$LINK_HOOK"
linked_preflight >/dev/null 2>&1
assert_eq "preflight rejects the earlier spelling on an incompatible channel" "1" "$?"
cat "$SCRATCH/link-handoff.original" >"$LINK_HOOK"
chmod u-w "$LINK_HOOK"
jq '."repo-skills-handoff".SessionStart[0].command |= sub("agy:HandoffPointer"; "agy:Unmanaged")' \
    "$SCRATCH/link-hooks.current" >"$LINK_HOOKS"
linked_preflight >/dev/null 2>&1
assert_eq "preflight rejects an unmanaged dispatcher event" "1" "$?"
cp "$SCRATCH/link-hooks.current" "$LINK_HOOKS"

LINK_META="$T_L1/.repo/install-metadata.json"
cp "$LINK_META" "$SCRATCH/link-meta.original"
printf '{}\n' >>"$LINK_META"
linked_preflight >/dev/null 2>"$LINK_ERR"
assert_eq "preflight rejects linked metadata with a second JSON object" "1" "$?"
jq '.min_version = "999.0.0"' "$SCRATCH/link-meta.original" >"$LINK_META"
run_linked_hook "$START_CMD" "$START_PAYLOAD" >/dev/null 2>"$LINK_ERR"
assert_eq "linked SessionStart stops when the channel is older than min_version" "2" "$?"
assert_contains "the outdated-channel diagnostic names min_version" "$(cat "$LINK_ERR")" "999.0.0"
linked_preflight >/dev/null 2>"$LINK_ERR"
assert_eq "preflight rejects an outdated linked channel" "1" "$?"
assert_contains "preflight surfaces the minimum-version diagnostic" "$(cat "$LINK_ERR")" "999.0.0"
mv "$SCRATCH/link-meta.original" "$LINK_META"

mv "$LINK_ROOT6/repo/stable" "$LINK_ROOT6/repo/offline"
LINK_DENIAL="$(run_linked_hook "$PRE_CMD" "$PRE_PAYLOAD" 2>"$LINK_ERR")"
assert_eq "a missing channel emits a successful Antigravity deny response" "0" "$?"
assert_eq "a missing channel denies a linked guarded action" "deny" "$(jq -r .decision <<<"$LINK_DENIAL")"
assert_contains "the Antigravity denial names the link root" "$(jq -r .reason <<<"$LINK_DENIAL")" "$LINK_ROOT6"
assert_contains "the Antigravity denial names the host repair" "$(jq -r .reason <<<"$LINK_DENIAL")" "install.sh --host"
run_linked_hook "$START_CMD" "$START_PAYLOAD" >/dev/null 2>"$LINK_ERR"
assert_eq "linked SessionStart stops when its channel is missing" "2" "$?"
assert_contains "the missing-channel diagnostic names the link root" "$(cat "$LINK_ERR")" "$LINK_ROOT6"
linked_preflight >/dev/null 2>&1
assert_eq "preflight rejects a missing linked channel" "1" "$?"
mv "$LINK_ROOT6/repo/offline" "$LINK_ROOT6/repo/stable"

echo ""
echo "========================================="
echo "  Total:  $TOTAL"
printf "  ${GREEN}Passed${NC}: %s\n" "$PASS"
printf "  ${RED}Failed${NC}: %s\n" "$FAIL"
echo "========================================="

if [[ $FAIL -gt 0 ]]; then
    printf "\n${RED}TESTS FAILED${NC}\n"
    exit 1
fi
printf "\n${GREEN}ALL TESTS PASSED${NC}\n"
exit 0
