#!/usr/bin/env bash
# Regression suite for install.sh's absolute SessionStart handoff command
# (repo#971).
#
# Usage: ./hooks/repo/tests/test-install-sessionstart-abs-spelling.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like test-install-guard-coexistence.sh next door: pure bash, no
# test framework, PASS/FAIL counters and a summary block, scratch git repos the
# real install.sh is driven against.
#
# THE BUG UNDER TEST (repo#971): merge_settings_sessionstart_hook accepted an
# entry spelling our command with the repo root already expanded —
# `/path/to/repo/.claude/skills/repo/hooks/session-start-handoff.sh`, bare or in
# double quotes — as "already wired" and left its text alone. A hook command is
# run by a shell, so that text is a shell word the moment it is saved: in a
# checkout named `Budget $5` the shell expands `$5` to nothing (inside double
# quotes too), the bare form is additionally split at the space, and the hook
# is never found (exit 127). The note is written, and the next session is never
# told.
#
# The contract asserted below:
#   - an owned ABSOLUTE entry, bare or double-quoted, is rewritten in place to
#     the variable spelling in double quotes, under every managed matcher
#   - the rewritten command, run by a shell with CLAUDE_PROJECT_DIR set, starts
#     the hook and it surfaces a pending note — in `Budget $5`, in
#     `Budget report`, and in a plainly named checkout
#   - the rewrite keeps its position, the other hooks of its matcher entry, the
#     entry order, and everything else in the file
#   - a second reinstall changes nothing (byte-identical) and reports the hook
#     as already wired
#   - a different path is still deferred to: not rewritten, not duplicated
#   - uninstall.sh still removes the rewritten entry

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"
UNINSTALL_SH="$REPO_ROOT/uninstall.sh"
SETTINGS=".claude/settings.json"
REL=".claude/skills/repo/hooks/session-start-handoff.sh"
OURS='${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/session-start-handoff.sh'
CANON="\"$OURS\""
FOREIGN="/elsewhere/$REL"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see commands/repo/tests/lib/assert.sh
# (repo#307).
source "$SCRIPT_DIR/../../../commands/repo/tests/lib/assert.sh"
source "$SCRIPT_DIR/../../../commands/repo/tests/lib/git-fixture.sh"
git_fixture_scrub_env

if [[ ! -f "$INSTALL_SH" ]]; then
    echo "FATAL: install.sh not found at $INSTALL_SH" >&2
    exit 1
fi

SCRATCH="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$SCRATCH"' EXIT
FAKE_HOME="$SCRATCH/home"; mkdir -p "$FAKE_HOME"

new_target() {  # <name> -> prints the target path
    local t="$SCRATCH/$1"
    mkdir -p "$t/.claude"
    git_fixture_init "$t"
    printf "%s" "$t"
}

note() {  # <target> — a pending handoff note the wired hook should surface
    printf '# Handoff\n\nRun the test suite.\n' >"$1/.claude/handoff.md"
}

seed() {  # <target> <startup-command> <resume-command>
    jq -n --arg a "$2" --arg b "$3" '{hooks:{SessionStart:[
          {matcher:"startup",hooks:[{type:"command",command:$a}]},
          {matcher:"resume",hooks:[{type:"command",command:$b}]}]}}' >"$1/$SETTINGS"
}

run_install() {  # <target> — capture output and check status in the calling shell
    OUT="$(HOME="$FAKE_HOME" bash "$INSTALL_SH" -y --no-codex "$1" 2>&1 </dev/null)"
    assert_eq "install exits 0 in ${1#"$SCRATCH"/}" "0" "$?"
}

# Our command under the two matchers install.sh manages, in file order.
managed_cmds() {  # <target>
    jq -r '.hooks.SessionStart[]? | select(.matcher == "startup" or .matcher == "resume")
             | .hooks[]? | .command' "$1/$SETTINGS"
}

# Run a saved command the way Claude Code runs a hook: through a shell, with
# CLAUDE_PROJECT_DIR set to the consumer root and a SessionStart payload on
# stdin. LOOM_ROLE is cleared because the hook's audience gate (issue #389)
# silences it for role sessions — and this suite may run inside one.
run_saved() {  # <target> <command> -> "<exit status> <stdout>"
    local out rc
    out="$( cd "$1" && printf '%s' "$(jq -nc --arg w "$1" '{cwd:$w, source:"startup"}')" \
             | env -u LOOM_ROLE -u REPO_HANDOFF_SIBLING_ROOT \
                 CLAUDE_PROJECT_DIR="$1" HOME="$FAKE_HOME" bash -c "$2" 2>/dev/null )"
    rc=$?
    printf '%s %s' "$rc" "$out"
}

assert_not_eq() {  # <label> <unexpected> <actual>
    if [[ "$2" != "$3" ]]; then ok "$1"; else no "$1" "both are [$2]"; fi
}

assert_same_file() {  # <label> <file> <file>
    if cmp -s "$2" "$3"; then
        ok "$1"
    else
        no "$1" "$(cmp "$2" "$3" 2>&1)"
    fi
}

# assert_runs <label> <target> <command> — the saved command starts the hook
# and the hook surfaces the note: exit 0 and one SessionStart JSON object.
assert_runs() {
    local res
    res="$(run_saved "$2" "$3")"
    assert_eq "$1 (exit 0)" "0" "${res%% *}"
    assert_contains "$1 (surfaces the note)" "$res" '"hookEventName":"SessionStart"'
    assert_contains "$1 (names the note)" "$res" ".claude/handoff.md"
}

# ===========================================================================
echo "install.sh absolute SessionStart command suite (repo#971)"
echo "============================================================"

# ---------------------------------------------------------------------------
echo ""
echo "-- the bug: reinstall leaves an absolute command alone in a checkout named \$5 --"

# Pin the failure the fix removes, so the suite fails for the right reason if
# the rewrite is ever dropped: before it, the quoted absolute command cannot
# start the hook in `Budget $5`.
T="$(new_target 'bug/Budget $5')"
ABS="$T/$REL"
seed "$T" "$ABS" "\"$ABS\""
note "$T"
BEFORE="$(run_saved "$T" "\"$ABS\"")"
assert_not_eq "the quoted absolute command cannot start the hook in Budget \$5 before the reinstall" \
    "0" "${BEFORE%% *}"

# ---------------------------------------------------------------------------
echo ""
echo "-- an owned absolute entry is rewritten to the quoted variable spelling --"

# One checkout whose name makes the shell eat the absolute text (`$5` and a
# space), one with a space alone, one with neither; the seeded absolute command
# bare and in double quotes (the form PR #905's in-place quoting produced).
for checkout in 'Budget $5' 'Budget report' 'plain'; do
    for form in bare quoted; do
        T="$(new_target "$checkout/abs-$form")"
        ABS="$T/$REL"
        if [[ "$form" == quoted ]]; then SEEDED="\"$ABS\""; else SEEDED="$ABS"; fi
        seed "$T" "$SEEDED" "$SEEDED"
        note "$T"
        run_install "$T"
        assert_not_contains "[$checkout/$form] the absolute entry is not deferred to as foreign" \
            "$OUT" "A handoff SessionStart hook is already wired"
        assert_not_contains "[$checkout/$form] the rewrite is not reported as 'no change'" \
            "$OUT" "already wired in .claude/settings.json (no change)"
        assert_contains "[$checkout/$form] install reports replacing the absolute command" \
            "$OUT" "Replaced the absolute SessionStart handoff hook command"
        assert_not_contains "[$checkout/$form] install does not claim to have wired a new entry" \
            "$OUT" "Wired SessionStart handoff hook"
        assert_eq "[$checkout/$form] both matchers now carry the quoted variable spelling, and nothing else" \
            "$CANON"$'\n'"$CANON" "$(managed_cmds "$T")"
        assert_eq "[$checkout/$form] no absolute spelling of our command survives, quoted or bare" "0" \
            "$(jq --arg rel "/$REL" '[.hooks.SessionStart[]?.hooks[]? | (.command // "") | gsub("^\"|\"$"; "")
                | select(startswith("/") and endswith($rel))] | length' "$T/$SETTINGS")"
        for matcher in startup resume; do
            assert_runs "[$checkout/$form] the saved $matcher command runs the hook" "$T" \
                "$(jq -r --arg m "$matcher" '.hooks.SessionStart[] | select(.matcher == $m) | .hooks[0].command' "$T/$SETTINGS")"
        done
        cp "$T/$SETTINGS" "$SCRATCH/before-reinstall.json"
        run_install "$T"
        assert_contains "[$checkout/$form] reinstall reports the hook as already wired" \
            "$OUT" "SessionStart handoff hook already wired in .claude/settings.json (no change)"
        assert_same_file "[$checkout/$form] reinstall leaves settings.json byte-identical" \
            "$SCRATCH/before-reinstall.json" "$T/$SETTINGS"
    done
done

# ---------------------------------------------------------------------------
echo ""
echo "-- the rewrite changes our command and nothing else --"

T="$(new_target "preserve")"
ABS="$T/$REL"
jq -n --arg a "$ABS" --arg q "\"$ABS\"" --arg mine "/usr/local/bin/mine.sh" --arg also "/usr/local/bin/also-mine.sh" '{
    "$schema": "https://example.com/settings.schema.json",
    permissions: {allow: ["Bash(git status:*)"]},
    hooks: {
      PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: "/usr/local/bin/guard.sh"}]}],
      SessionStart: [
        {matcher: "clear",    hooks: [{type: "command", command: $mine}]},
        {matcher: "startup",  hooks: [{type: "command", command: "/usr/local/bin/before.sh"},
                                      {type: "command", command: $a},
                                      {type: "command", command: "/usr/local/bin/after.sh"}]},
        {matcher: "resume",   hooks: [{type: "command", command: $q},
                                      {type: "command", command: $also}]},
      ],
    }}' >"$T/$SETTINGS"
run_install "$T"
# The whole file, as one compact document: only the two owned commands differ
# from the seeded one.
EXPECTED="$(jq -nc --arg canon "$CANON" --arg mine "/usr/local/bin/mine.sh" --arg also "/usr/local/bin/also-mine.sh" '{
    "$schema": "https://example.com/settings.schema.json",
    permissions: {allow: ["Bash(git status:*)"]},
    hooks: {
      PreToolUse: [{matcher: "Bash", hooks: [{type: "command", command: "/usr/local/bin/guard.sh"}]}],
      SessionStart: [
        {matcher: "clear",    hooks: [{type: "command", command: $mine}]},
        {matcher: "startup",  hooks: [{type: "command", command: "/usr/local/bin/before.sh"},
                                      {type: "command", command: $canon},
                                      {type: "command", command: "/usr/local/bin/after.sh"}]},
        {matcher: "resume",   hooks: [{type: "command", command: $canon},
                                      {type: "command", command: $also}]},
      ],
    }}')"
assert_eq "preserve: entry order, sibling hooks, other events and other keys are intact" \
    "$EXPECTED" "$(jq -c . "$T/$SETTINGS")"

# Mixed spellings across the matchers: the variable entry is left exactly as
# written, the absolute one beside it is rewritten.
T="$(new_target "mixed")"
ABS="$T/$REL"
seed "$T" "$OURS" "\"$ABS\""
run_install "$T"
assert_eq "mixed: the variable entry is left as written, the absolute one rewritten" \
    "$OURS"$'\n'"$CANON" "$(managed_cmds "$T")"
cp "$T/$SETTINGS" "$SCRATCH/before-reinstall.json"
run_install "$T"
assert_contains "mixed: reinstall reports the hook as already wired" \
    "$OUT" "SessionStart handoff hook already wired in .claude/settings.json (no change)"
assert_same_file "mixed: reinstall leaves settings.json byte-identical" \
    "$SCRATCH/before-reinstall.json" "$T/$SETTINGS"

# Every managed matcher already has a variable command. An absolute sibling
# in the same group still needs migration in this checkout.
T="$(new_target 'sibling/Budget $5')"
seed "$T" "$CANON" "$CANON"
jq --arg abs "\"$T/$REL\"" '.hooks.SessionStart[0].hooks += [{type:"command", command:$abs, timeout:12}]' \
    "$T/$SETTINGS" >"$T/$SETTINGS.new" && mv "$T/$SETTINGS.new" "$T/$SETTINGS"
EXPECTED="$(jq -c --arg c "$CANON" '.hooks.SessionStart | .[0].hooks[1].command = $c' "$T/$SETTINGS")"
note "$T"
run_install "$T"
assert_contains "absolute sibling: install reports a replacement" "$OUT" "Replaced the absolute SessionStart handoff hook command"
assert_eq "absolute sibling: only the absolute command changes" "$EXPECTED" "$(jq -c .hooks.SessionStart "$T/$SETTINGS")"
assert_runs "absolute sibling: the migrated command runs" "$T" "$(jq -r '.hooks.SessionStart[0].hooks[1].command' "$T/$SETTINGS")"

# Preserve other groups for the same matcher, and fill a wholly missing
# command only once even when that matcher has multiple existing groups.
for layout in owned missing; do
    T="$(new_target "repeated-$layout")"
    if [[ "$layout" == owned ]]; then START="$T/$REL"; else START="echo first"; fi
    jq -n --arg start "$START" --arg c "$CANON" '{hooks:{SessionStart:[
        {matcher:"startup",hooks:[{type:"command",command:$start}]},
        {matcher:"startup",hooks:[{type:"command",command:"echo hello"}]},
        {matcher:"resume",hooks:[{type:"command",command:$c}]}
    ]}}' >"$T/$SETTINGS"
    if [[ "$layout" == owned ]]; then
        EXPECTED="$(jq -c --arg c "$CANON" '.hooks.SessionStart | .[0].hooks[0].command = $c' "$T/$SETTINGS")"
    else
        EXPECTED="$(jq -c --arg c "$OURS" '.hooks.SessionStart | .[0].hooks += [{type:"command",command:$c}]' "$T/$SETTINGS")"
    fi
    run_install "$T"
    assert_eq "repeated groups ($layout): only the first startup group changes" "$EXPECTED" "$(jq -c .hooks.SessionStart "$T/$SETTINGS")"
    cp "$T/$SETTINGS" "$SCRATCH/before-reinstall.json"
    run_install "$T"
    assert_contains "repeated groups ($layout): reinstall reports already wired" "$OUT" "SessionStart handoff hook already wired"
    assert_same_file "repeated groups ($layout): reinstall leaves settings.json byte-identical" "$SCRATCH/before-reinstall.json" "$T/$SETTINGS"
done

# A matcher entry whose `hooks` is an object instead of an array is not a
# shape Claude Code reads, but the installer must still converge on it: our
# command is rewritten inside it once, a sibling is kept, and the next install
# is a no-op rather than a second "Replaced …" that changed nothing.
T="$(new_target "object-hooks")"
ABS="$T/$REL"
jq -n --arg a "$ABS" '{hooks:{SessionStart:[
    {matcher:"startup", hooks:{a:{type:"command", command:$a}}},
    {matcher:"resume",  hooks:{b:{type:"command", command:$a}, c:{type:"command", command:"/usr/local/bin/mine.sh"}}}]}}' \
    >"$T/$SETTINGS"
run_install "$T"
assert_contains "object-shaped hooks: install reports replacing the absolute command" \
    "$OUT" "Replaced the absolute SessionStart handoff hook command"
assert_eq "object-shaped hooks: our command is rewritten in place and the sibling kept" \
    "$(jq -nc --arg canon "$CANON" '[
        {matcher:"startup", hooks:{a:{type:"command", command:$canon}}},
        {matcher:"resume",  hooks:{b:{type:"command", command:$canon}, c:{type:"command", command:"/usr/local/bin/mine.sh"}}}]')" \
    "$(jq -c '.hooks.SessionStart' "$T/$SETTINGS")"
cp "$T/$SETTINGS" "$SCRATCH/before-reinstall.json"
run_install "$T"
assert_contains "object-shaped hooks: reinstall reports the hook as already wired" \
    "$OUT" "SessionStart handoff hook already wired in .claude/settings.json (no change)"
assert_same_file "object-shaped hooks: reinstall leaves settings.json byte-identical" \
    "$SCRATCH/before-reinstall.json" "$T/$SETTINGS"

# A partial wiring: one matcher carries the absolute command, the other entry
# is absent. Both end up ours — the absent one in whichever spelling the
# installer writes — and the rewritten one in the quoted variable spelling.
T="$(new_target "partial")"
ABS="$T/$REL"
seed "$T" "$ABS" "/usr/local/bin/unrelated.sh"
jq '.hooks.SessionStart |= [.[0]]' "$T/$SETTINGS" >"$T/$SETTINGS.new" && mv "$T/$SETTINGS.new" "$T/$SETTINGS"
run_install "$T"
assert_contains "partial: install reports wiring the missing matcher" "$OUT" "Wired SessionStart handoff hook"
assert_contains "partial: install reports replacing the absolute command" "$OUT" "Replaced the absolute SessionStart handoff hook command"
assert_eq "partial: both matchers are present afterwards, the missing one appended" \
    "startup"$'\n'"resume" "$(jq -r '[.hooks.SessionStart[]?.matcher] | .[]' "$T/$SETTINGS")"
assert_eq "partial: both matchers carry our command, in either spelling" "2" \
    "$(jq --arg c "$OURS" --arg q "$CANON" '[.hooks.SessionStart[]? | select(.matcher == "startup" or .matcher == "resume")
        | .hooks[]? | select(.command == $c or .command == $q)] | length' "$T/$SETTINGS")"
assert_eq "partial: the matcher that carried the absolute command carries the quoted variable spelling" "$CANON" \
    "$(jq -r '.hooks.SessionStart[] | select(.matcher == "startup") | .hooks[0].command' "$T/$SETTINGS")"
cp "$T/$SETTINGS" "$SCRATCH/before-reinstall.json"
run_install "$T"
assert_contains "partial: reinstall reports the hook as already wired" \
    "$OUT" "SessionStart handoff hook already wired in .claude/settings.json (no change)"
assert_same_file "partial: reinstall leaves settings.json byte-identical" \
    "$SCRATCH/before-reinstall.json" "$T/$SETTINGS"

# ---------------------------------------------------------------------------
echo ""
echo "-- a different path is still deferred to --"

T="$(new_target "foreign")"
seed "$T" "$FOREIGN" "$FOREIGN"
SEEDED="$(jq -c .hooks.SessionStart "$T/$SETTINGS")"
run_install "$T"
assert_contains "foreign: install defers to it" "$OUT" "A handoff SessionStart hook is already wired"
assert_not_contains "foreign: install does not report our hook as wired" "$OUT" "SessionStart handoff hook already wired"
assert_eq "foreign: the SessionStart wiring is left as seeded (not rewritten, not duplicated)" \
    "$SEEDED" "$(jq -c .hooks.SessionStart "$T/$SETTINGS")"
cp "$T/$SETTINGS" "$SCRATCH/before.json"
run_install "$T"
assert_contains "foreign: a reinstall still defers" "$OUT" "A handoff SessionStart hook is already wired"
assert_same_file "foreign: the deferral writes nothing (settings.json byte-identical across a reinstall)" \
    "$SCRATCH/before.json" "$T/$SETTINGS"

# Ours (absolute) under one matcher and a foreign hook under the other: the
# coexistence branch is an early return, so it leaves the wiring alone.
T="$(new_target "foreign-and-ours")"
ABS="$T/$REL"
seed "$T" "$ABS" "$FOREIGN"
SEEDED="$(jq -c .hooks.SessionStart "$T/$SETTINGS")"
run_install "$T"
assert_contains "foreign and ours: install defers to the foreign hook" "$OUT" "A handoff SessionStart hook is already wired"
assert_eq "foreign and ours: the SessionStart wiring is left as seeded" \
    "$SEEDED" "$(jq -c .hooks.SessionStart "$T/$SETTINGS")"
cp "$T/$SETTINGS" "$SCRATCH/before.json"
run_install "$T"
assert_same_file "foreign and ours: the deferral writes nothing (settings.json byte-identical across a reinstall)" \
    "$SCRATCH/before.json" "$T/$SETTINGS"

# ---------------------------------------------------------------------------
echo ""
echo "-- uninstall.sh still owns the rewritten entry --"

T="$(new_target "uninstall")"
ABS="$T/$REL"
seed "$T" "$ABS" "\"$ABS\""
run_install "$T"
UNINSTALL_OUT="$( cd "$T" && HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T" 2>&1 </dev/null )"
assert_contains "uninstall lists the rewritten SessionStart entry" "$UNINSTALL_OUT" "  .claude/settings.json SessionStart handoff entry"
assert_eq "uninstall removes the rewritten entry" "0" \
    "$(jq '[.hooks.SessionStart[]?.hooks[]? | select(.command | contains("session-start-handoff.sh"))] | length' "$T/$SETTINGS")"

echo ""
echo "  Total:  $TOTAL"
echo "  Passed: $PASS"
echo "  Failed: $FAIL"
[[ $FAIL -gt 0 ]] && exit 1
exit 0
