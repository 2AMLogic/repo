#!/usr/bin/env bash
# Regression suite for install.sh's guard-hook coexistence branch (repo#490).
#
# Usage: ./hooks/repo/tests/test-install-guard-coexistence.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like test-install-sidecar-untracking.sh next door: pure bash, no
# test framework, PASS/FAIL counters and a summary block, scratch git repos the
# real install.sh is driven against.
#
# THE BUG UNDER TEST (repo#490): when install.sh finds a destructive-command
# guard already wired in the target's .claude/settings.json (e.g. from a Loom
# install), merge_settings_hook correctly defers and adds no second PreToolUse
# entry — but before this fix, hooks/repo/guard-destructive.sh (~6,700 lines)
# was copied into .claude/skills/repo/hooks/ regardless, where nothing would
# ever run it. There was also no recorded install-time decision, so
# resync-installed.sh independently re-planned the same file on every run with
# no coexistence check at all.
#
# The contract asserted below:
#   - another guard already wired -> the file is NOT copied, install-metadata.json
#     records guardHookInstalled:false, and settings.json still defers (no
#     duplicate PreToolUse entry)
#   - no existing guard -> unchanged happy path: the file IS copied, chmod'd,
#     wired, and install-metadata.json records guardHookInstalled:true
#   - a REPEAT install of an already-fully-wired target does not mistake its own
#     prior wiring for "another" guard and stop maintaining itself
#   - resync-installed.sh respects the recorded decision: it does not re-add a
#     hand-deleted (or never-installed) guard-destructive.sh once
#     guardHookInstalled is false, but keeps refreshing one recorded as true
#   - Bash hooks spread over several groups (repo#1687): a missing guard is
#     written once, into the first group, not once per group; a guard in any
#     group still stops the insertion; uninstall restores the original content

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"
RESYNC_SH="$REPO_ROOT/scripts/repo/resync-installed.sh"
UNINSTALL_SH="$REPO_ROOT/uninstall.sh"
GUARD_DEST=".claude/skills/repo/hooks/guard-destructive.sh"
META=".claude/skills/repo/install-metadata.json"
SETTINGS=".claude/settings.json"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see commands/repo/tests/lib/assert.sh
# (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/assert.sh"

if [[ ! -f "$INSTALL_SH" ]]; then
    echo "FATAL: install.sh not found at $INSTALL_SH" >&2
    exit 1
fi

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

new_target() {  # <name> -> prints the target path
    local t="$SCRATCH/$1"
    mkdir -p "$t"
    git init -q "$t" 2>/dev/null
    printf "%s" "$t"
}

# Seed a target's .claude/settings.json with a PreToolUse->Bash hook whose
# command matches guard-destructive.sh but is NOT this installer's own path —
# simulating an existing Loom install (or any other tool) that already wired a
# guard before Repo Skills' install.sh runs.
seed_foreign_guard() {  # <target>
    mkdir -p "$1/.claude"
    cat >"$1/$SETTINGS" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh" }
        ]
      }
    ]
  }
}
EOF
}

# ===========================================================================
echo "install.sh guard-hook coexistence suite (repo#490)"
echo "===================================================="

# ---------------------------------------------------------------------------
echo ""
echo "-- another guard already wired: skip the copy entirely --"

T1="$(new_target foreign-guard)"
seed_foreign_guard "$T1"
OUT1="$(bash "$INSTALL_SH" -y "$T1" 2>&1)"; RC1=$?

assert_eq "install exits 0" "0" "$RC1"
if [[ ! -e "$T1/$GUARD_DEST" ]]; then
    ok "guard-destructive.sh is NOT copied when another guard is already wired"
else
    no "guard-destructive.sh is NOT copied when another guard is already wired" \
       "file exists at $T1/$GUARD_DEST"
fi
assert_contains "install-metadata.json records guardHookInstalled:false" \
    "$(cat "$T1/$META" 2>/dev/null)" '"guardHookInstalled": false'
assert_contains "install still reports deferring" \
    "$OUT1" "deferring to it"
assert_not_contains "install does not claim it installed the guard script" \
    "$OUT1" "Installed .claude/skills/repo/hooks/guard-destructive.sh"

# The foreign guard's own entry must be untouched — install.sh adds no second
# PreToolUse entry (the pre-existing coexistence contract, now shared with the
# copy decision via existing_guard_wired()).
SETTINGS_BODY1="$(cat "$T1/$SETTINGS")"
FOREIGN_COUNT="$(printf '%s' "$SETTINGS_BODY1" | grep -c 'guard-destructive\.sh')"
assert_eq "settings.json still has exactly one guard command (no duplicate added)" \
    "1" "$FOREIGN_COUNT"
assert_contains "the foreign guard's own command is preserved verbatim" \
    "$SETTINGS_BODY1" '.loom/hooks/guard-destructive.sh'

# ---------------------------------------------------------------------------
# repo#1628: with another guard wired, asking for the Rust engine must not give
# the repo a second enforcing guard. Nothing is downloaded (the release base
# names no directory, so a fetch would fail the install).
echo ""
echo "-- another guard already wired: --guard-engine=rust installs no engine --"

T1R="$(new_target foreign-guard-rust)"
seed_foreign_guard "$T1R"
DRY1R="$(bash "$INSTALL_SH" -y --dry-run --guard-engine=rust "$T1R" 2>&1)"; RC1RD=$?
assert_eq "dry-run with another guard exits 0" "0" "$RC1RD"
assert_contains "dry-run reports deferral" "$DRY1R" "guard-destructive.sh skipped"
assert_not_contains "dry-run omits the Rust binary" "$DRY1R" "bin/loom-guard"
assert_not_contains "dry-run defers PreToolUse to the existing guard" "$DRY1R" "merge PreToolUse"
assert_contains "dry-run still wires the handoff hook" "$DRY1R" "merge SessionStart"
assert_contains "dry-run drops the Antigravity guard" "$DRY1R" "drop repo-skills-guard"

OUT1R="$(REPO_LOOM_GUARD_RELEASE_BASE="file:///nonexistent/loom-guard" bash "$INSTALL_SH" -y --guard-engine=rust "$T1R" 2>&1)"; RC1R=$?

assert_eq "install exits 0" "0" "$RC1R"
assert_contains "says the flag was ignored" "$OUT1R" "--guard-engine=rust ignored"
if [[ ! -e "$T1R/.claude/skills/repo/bin" && ! -e "$T1R/$GUARD_DEST" ]]; then
    ok "neither the loom-guard binary nor the Repo Skills hook is installed"
else
    no "neither the loom-guard binary nor the Repo Skills hook is installed"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- no existing guard: unchanged happy path --"

T2="$(new_target no-guard)"
DRY2="$(bash "$INSTALL_SH" -y --dry-run "$T2" 2>&1)"; RC2D=$?
assert_eq "fresh dry-run exits 0" "0" "$RC2D"
assert_contains "fresh dry-run wires the guard" "$DRY2" "merge PreToolUse"
assert_contains "fresh dry-run wires the handoff hook" "$DRY2" "merge SessionStart"
assert_contains "fresh dry-run includes the Antigravity guard" "$DRY2" " + repo-skills-guard"

OUT2="$(bash "$INSTALL_SH" -y "$T2" 2>&1)"; RC2=$?

assert_eq "install exits 0" "0" "$RC2"
if [[ -f "$T2/$GUARD_DEST" ]]; then
    ok "guard-destructive.sh IS copied when nothing else is wired"
else
    no "guard-destructive.sh IS copied when nothing else is wired" "file missing"
fi
if [[ -x "$T2/$GUARD_DEST" ]]; then
    ok "the copied guard script is executable"
else
    no "the copied guard script is executable"
fi
assert_contains "install-metadata.json records guardHookInstalled:true" \
    "$(cat "$T2/$META" 2>/dev/null)" '"guardHookInstalled": true'
assert_contains "install reports the guard as installed" \
    "$OUT2" "Installed .claude/skills/repo/hooks/guard-destructive.sh"
assert_contains "the guard is wired into settings.json" \
    "$(cat "$T2/$SETTINGS" 2>/dev/null)" 'guard-destructive.sh'

# ---------------------------------------------------------------------------
echo ""
echo "-- a REPEAT install of a self-wired target does not defer to itself --"

# T2 is already fully installed from the previous block: its own hook is now
# wired. A second run must not mistake that prior self-wiring for "another"
# guard (the existing_guard_wired() `.command != $c` filter under test).
OUT2B="$(bash "$INSTALL_SH" -y "$T2" 2>&1)"; RC2B=$?
assert_eq "re-install exits 0" "0" "$RC2B"
assert_contains "re-install still reports the guard as installed" \
    "$OUT2B" "Installed .claude/skills/repo/hooks/guard-destructive.sh"
assert_not_contains "re-install does not claim it deferred to itself" \
    "$OUT2B" "deferring to it"
assert_contains "re-install keeps recording guardHookInstalled:true" \
    "$(cat "$T2/$META" 2>/dev/null)" '"guardHookInstalled": true'
if [[ -f "$T2/$GUARD_DEST" ]]; then
    ok "the guard script still exists after a re-install"
else
    no "the guard script still exists after a re-install"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- resync-installed.sh respects a recorded deferral (repo#490) --"

if [[ ! -f "$RESYNC_SH" ]]; then
    skip "resync respects guardHookInstalled:false" "resync-installed.sh not found at $RESYNC_SH"
    skip "resync keeps refreshing guardHookInstalled:true" "resync-installed.sh not found at $RESYNC_SH"
else
    # T1 deferred at install time (guardHookInstalled:false). A dry-run resync
    # must not propose adding the file back.
    RESYNC_OUT1="$(cd "$T1" && bash "$RESYNC_SH" --dry-run --source "$REPO_ROOT" 2>&1)"
    assert_not_contains "dry-run resync does not propose adding guard-destructive.sh back" \
        "$RESYNC_OUT1" "guard-destructive.sh"
    bash "$RESYNC_SH" --target "$T1" --source "$REPO_ROOT" >/dev/null 2>&1
    if [[ ! -e "$T1/$GUARD_DEST" ]]; then
        ok "apply resync still does not create guard-destructive.sh"
    else
        no "apply resync still does not create guard-destructive.sh" \
           "file exists at $T1/$GUARD_DEST"
    fi

    # T2 installed normally (guardHookInstalled:true). Hand-delete the guard
    # script to simulate drift, and confirm resync still refreshes it — the
    # deferral must be selective, not a blanket "never touch this file".
    rm -f "$T2/$GUARD_DEST"
    bash "$RESYNC_SH" --target "$T2" --source "$REPO_ROOT" >/dev/null 2>&1
    if [[ -f "$T2/$GUARD_DEST" ]]; then
        ok "resync keeps refreshing a guard recorded as installed (guardHookInstalled:true)"
    else
        no "resync keeps refreshing a guard recorded as installed (guardHookInstalled:true)" \
           "file was not restored"
    fi
fi

# ===========================================================================
# repo#557: explicit, PERSISTED opt-out (`install.sh --no-guard` ->
# "guardHook": "disabled"). Distinct from the deferral above: deferral is
# re-evaluated every run, the opt-out holds across plain reinstalls and
# resyncs until the operator clears it.
# ===========================================================================
CODEX_META=".agents/skills/repo/install-metadata.json"

# tree_fingerprint <dir> — content+mode manifest of every file (symlinks by
# target), so "dry-run wrote nothing" is asserted rather than trusted.
tree_fingerprint() {
    ( cd "$1" && find . -path ./.git -prune -o \( -type f -o -type l \) -print | LC_ALL=C sort \
      | while IFS= read -r f; do
          if [[ -L "$f" ]]; then printf '%s SYMLINK %s\n' "$f" "$(readlink "$f")"
          else printf '%s %s %s\n' "$f" "$(cksum <"$f")" "$([[ -x "$f" ]] && echo x || echo -)"; fi
        done )
}

# Unrelated settings an opted-out install must leave alone.
seed_unrelated_settings() {  # <target>
    mkdir -p "$1/.claude"
    cat >"$1/$SETTINGS" <<'EOF'
{
  "permissions": { "allow": ["Bash(ls:*)"], "deny": ["Read(./.env)"] },
  "hooks": {
    "PreToolUse": [
      { "matcher": "Edit", "hooks": [ { "type": "command", "command": "/opt/tools/edit-check.sh" } ] }
    ],
    "SessionStart": [
      { "matcher": "startup", "hooks": [ { "type": "command", "command": "/opt/tools/hello.sh" } ] }
    ]
  }
}
EOF
}

echo ""
echo "-- --dry-run --no-guard on a fresh target writes nothing and claims no guard (repo#557) --"
T3="$(new_target optout)"
seed_unrelated_settings "$T3"
FP3_BEFORE="$(tree_fingerprint "$T3")"
DRY3="$(bash "$INSTALL_SH" -y --dry-run --no-guard "$T3" 2>&1)"; RC3D=$?
assert_eq "dry-run --no-guard exits 0" "0" "$RC3D"
assert_eq "dry-run --no-guard leaves the target byte-identical" "$FP3_BEFORE" "$(tree_fingerprint "$T3")"
assert_contains "dry-run reports the effective guard policy" "$DRY3" "guard policy: disabled via --no-guard"
assert_not_contains "dry-run does not list guard-destructive.sh as a write" \
    "$DRY3" "  $T3/.claude/skills/repo/hooks/guard-destructive.sh"
assert_not_contains "dry-run does not claim PreToolUse guard wiring" "$DRY3" "merge PreToolUse"

echo ""
echo "-- --no-guard install: no payload, no wiring, policy persisted, unrelated settings kept --"
PERMS3_BEFORE="$(jq -c '.permissions' "$T3/$SETTINGS")"
PRE3_BEFORE="$(jq -c '.hooks.PreToolUse' "$T3/$SETTINGS")"
OUT3="$(bash "$INSTALL_SH" -y --no-guard "$T3" 2>&1)"; RC3=$?
assert_eq "--no-guard install exits 0" "0" "$RC3"
if [[ ! -e "$T3/$GUARD_DEST" && ! -L "$T3/$GUARD_DEST" ]]; then
    ok "--no-guard does not copy guard-destructive.sh"
else
    no "--no-guard does not copy guard-destructive.sh" "found $T3/$GUARD_DEST"
fi
assert_not_contains "--no-guard does not wire a guard into settings.json" \
    "$(cat "$T3/$SETTINGS")" "guard-destructive.sh"
assert_contains "metadata records guardHook:disabled" "$(cat "$T3/$META")" '"guardHook": "disabled"'
assert_contains "metadata records guardHookInstalled:false" "$(cat "$T3/$META")" '"guardHookInstalled": false'
assert_contains "Codex metadata records guardHook:disabled too" "$(cat "$T3/$CODEX_META" 2>/dev/null)" '"guardHook": "disabled"'
assert_eq "permissions are unchanged" "$PERMS3_BEFORE" "$(jq -c '.permissions' "$T3/$SETTINGS")"
assert_eq "unrelated PreToolUse entries are unchanged" "$PRE3_BEFORE" "$(jq -c '.hooks.PreToolUse' "$T3/$SETTINGS")"
assert_contains "the pre-existing SessionStart hook is preserved" "$(cat "$T3/$SETTINGS")" "/opt/tools/hello.sh"
assert_contains "the SessionStart handoff hook is still wired normally" \
    "$(cat "$T3/$SETTINGS")" "session-start-handoff.sh"
assert_not_contains "install does not claim the guard was installed" \
    "$OUT3" "Installed .claude/skills/repo/hooks/guard-destructive.sh"

echo ""
echo "-- a later PLAIN reinstall keeps the saved opt-out --"
OUT3B="$(bash "$INSTALL_SH" -y "$T3" 2>&1)"; RC3B=$?
assert_eq "plain reinstall exits 0" "0" "$RC3B"
assert_contains "plain reinstall reports the saved policy" "$OUT3B" "saved in .claude/skills/repo/install-metadata.json"
if [[ ! -e "$T3/$GUARD_DEST" ]]; then
    ok "plain reinstall still does not copy guard-destructive.sh"
else
    no "plain reinstall still does not copy guard-destructive.sh"
fi
assert_not_contains "plain reinstall still does not wire the guard" "$(cat "$T3/$SETTINGS")" "guard-destructive.sh"
assert_contains "the saved policy survives the plain reinstall" "$(cat "$T3/$META")" '"guardHook": "disabled"'
assert_eq "permissions still unchanged after reinstall" "$PERMS3_BEFORE" "$(jq -c '.permissions' "$T3/$SETTINGS")"

echo ""
echo "-- dry-run with a SAVED opt-out writes nothing and claims no guard --"
FP3B="$(tree_fingerprint "$T3")"
DRY3B="$(bash "$INSTALL_SH" -y --dry-run "$T3" 2>&1)"
assert_eq "dry-run with saved opt-out leaves the target byte-identical" "$FP3B" "$(tree_fingerprint "$T3")"
assert_contains "dry-run reports the saved policy" "$DRY3B" "guard policy: disabled via saved"
assert_not_contains "dry-run does not claim PreToolUse guard wiring" "$DRY3B" "merge PreToolUse"

echo ""
echo "-- resync honors the opt-out and preserves it in both metadata files --"
if [[ -f "$RESYNC_SH" ]]; then
    RS3="$(bash "$RESYNC_SH" --target "$T3" --source "$REPO_ROOT" 2>&1)"
    if [[ ! -e "$T3/$GUARD_DEST" ]]; then
        ok "resync does not add guard-destructive.sh under the opt-out"
    else
        no "resync does not add guard-destructive.sh under the opt-out"
    fi
    assert_contains "resync preserves guardHook:disabled (Claude metadata)" "$(cat "$T3/$META")" '"guardHook": "disabled"'
    assert_contains "resync preserves guardHook:disabled (Codex metadata)" "$(cat "$T3/$CODEX_META")" '"guardHook": "disabled"'
else
    skip "resync honors the opt-out" "resync-installed.sh not found"
fi

echo ""
echo "-- re-enable: clearing the policy field restores the default on the next install --"
grep -v '"guardHook":' "$T3/$META" >"$T3/$META.new" && mv "$T3/$META.new" "$T3/$META"
OUT3C="$(bash "$INSTALL_SH" -y "$T3" 2>&1)"
assert_contains "re-enabled install copies the guard" "$OUT3C" "Installed .claude/skills/repo/hooks/guard-destructive.sh"
assert_contains "re-enabled install wires the guard" "$(cat "$T3/$SETTINGS")" "guard-destructive.sh"
assert_not_contains "re-enabled install no longer records the opt-out" "$(cat "$T3/$META")" '"guardHook"'
assert_not_contains "re-enabled install clears the Codex copy of the policy too" "$(cat "$T3/$CODEX_META")" '"guardHook"'

echo ""
echo "-- legacy guardHookInstalled:false (no policy field) is NOT a permanent opt-out --"
# T1 deferred to a foreign guard. Remove that guard: with no saved policy the
# next install must fall back to the automatic behavior and install ours.
jq 'del(.hooks.PreToolUse)' "$T1/$SETTINGS" >"$T1/$SETTINGS.new" && mv "$T1/$SETTINGS.new" "$T1/$SETTINGS"
assert_not_contains "precondition: T1 metadata has no guardHook policy" "$(cat "$T1/$META")" '"guardHook"'
OUT1C="$(bash "$INSTALL_SH" -y "$T1" 2>&1)"
assert_contains "install proceeds with the default guard" "$OUT1C" "Installed .claude/skills/repo/hooks/guard-destructive.sh"
assert_contains "guardHookInstalled flips back to true" "$(cat "$T1/$META")" '"guardHookInstalled": true'

echo ""
echo "-- --dev --no-guard creates no guard symlink --"
T4="$(new_target optout-dev)"
bash "$INSTALL_SH" -y --dev --no-guard "$T4" >/dev/null 2>&1
if [[ ! -e "$T4/$GUARD_DEST" && ! -L "$T4/$GUARD_DEST" ]]; then
    ok "--dev --no-guard does not symlink guard-destructive.sh"
else
    no "--dev --no-guard does not symlink guard-destructive.sh"
fi
assert_contains "--dev --no-guard records the policy" "$(cat "$T4/$META")" '"guardHook": "disabled"'
assert_not_contains "--dev --no-guard does not wire the guard" "$(cat "$T4/$SETTINGS" 2>/dev/null)" "guard-destructive.sh"

echo ""
echo "-- default installs stay byte-compatible (no policy field emitted) --"
assert_not_contains "a default install does not emit guardHook" "$(cat "$T2/$META")" '"guardHook"'

# ---------------------------------------------------------------------------
# repo#733: BOTH our own guard entry and a foreign guard are wired (Loom
# installed after Repo Skills). The deferral must unwire ours so the recorded
# guardHookInstalled:false matches the tree.
echo ""
echo "-- both guards wired: deferral unwires our own entry (repo#733) --"

T7="$(new_target both-wired)"
mkdir -p "$T7/.claude" "$T7/.claude/skills/repo/hooks"
printf '#!/bin/sh\n' >"$T7/$GUARD_DEST"
cat >"$T7/$SETTINGS" <<'EOF2'
{
  "permissions": { "allow": ["Bash(ls:*)"] },
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh" },
          { "type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/guard-destructive.sh" },
          { "type": "command", "command": "/opt/third-party/audit.sh" }
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/guard-destructive.sh" }
        ]
      },
      { "matcher": "Edit", "hooks": [ { "type": "command", "command": "/opt/x.sh" } ] }
    ]
  }
}
EOF2
OUT7="$(bash "$INSTALL_SH" -y "$T7" 2>&1)"; RC7=$?
assert_eq "install exits 0" "0" "$RC7"
S7="$(cat "$T7/$SETTINGS")"
assert_eq "exactly one guard-destructive.sh entry remains" "1" \
    "$(printf '%s' "$S7" | grep -c 'guard-destructive\.sh')"
assert_contains "the foreign (Loom) guard is kept" "$S7" '.loom/hooks/guard-destructive.sh'
assert_not_contains "our own entry is removed" "$S7" '.claude/skills/repo/hooks/guard-destructive.sh'
assert_contains "third-party hook sharing the matcher is kept" "$S7" '/opt/third-party/audit.sh'
assert_contains "unrelated hooks are kept" "$S7" '/opt/x.sh'
assert_contains "permissions are kept" "$S7" 'Bash(ls:*)'
assert_eq "the matcher block our removal emptied is dropped" "2" \
    "$(printf '%s' "$S7" | jq '.hooks.PreToolUse | length')"
if [[ ! -e "$T7/$GUARD_DEST" ]]; then
    ok "stale guard-destructive.sh copy is deleted"
else
    no "stale guard-destructive.sh copy is deleted" "file still exists"
fi
assert_contains "metadata records guardHookInstalled:false" "$(cat "$T7/$META")" '"guardHookInstalled": false'

# (.install-local.json carries a timestamp, so compare only the files this
# fix touches rather than the whole tree.)
fp7() { cksum <"$T7/$SETTINGS"; cksum <"$T7/$META"; ls "$T7/.claude/skills/repo/hooks"; }
FP7="$(fp7)"
OUT7B="$(bash "$INSTALL_SH" -y "$T7" 2>&1)"
assert_eq "a second run is a no-op" "$FP7" "$(fp7)"
assert_not_contains "a second run removes nothing" "$OUT7B" "Removed"

# ---------------------------------------------------------------------------
# repo#1687: a consumer may spread its Bash hooks over several groups. The
# guard used to be appended to every one of them, so two groups saved two
# identical guard entries (three groups, three) and reinstall kept them all.
echo ""
echo "-- repeated Bash groups: a missing guard is added once, to the first (repo#1687) --"

OUR_GUARD='"${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/guard-destructive.sh"'
LOOM_GUARD='${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh'

# seed_bash_groups <target> <command of the LAST Bash group> — two literal Bash
# groups with an Edit group between them, plus permissions.
seed_bash_groups() {
    mkdir -p "$1/.claude"
    jq -n --arg last "$2" '{
        permissions: {allow: ["Bash(ls:*)"], deny: ["Read(./.env)"]},
        hooks: {PreToolUse: [
            {matcher: "Bash", hooks: [{type: "command", command: "echo one"}]},
            {matcher: "Edit", hooks: [{type: "command", command: "/opt/tools/edit-check.sh"}]},
            {matcher: "Bash", hooks: [{type: "command", command: $last}]}
        ]}}' >"$1/$SETTINGS"
}
pretooluse() { jq -c '.hooks.PreToolUse' "$1"; }

T8="$(new_target repeated-bash)"
seed_bash_groups "$T8" "echo two"
cp "$T8/$SETTINGS" "$SCRATCH/t8-seed.json"
EXPECTED8="$(jq -c --arg c "$OUR_GUARD" '.hooks.PreToolUse | .[0].hooks += [{type: "command", command: $c}]' "$T8/$SETTINGS")"
OUT8="$(bash "$INSTALL_SH" -y "$T8" 2>&1)"; RC8=$?
assert_eq "install exits 0" "0" "$RC8"
assert_contains "install reports wiring the guard" "$OUT8" "Wired PreToolUse guard into .claude/settings.json"
assert_eq "only the first Bash group gains the guard; the Edit group and the second Bash group are unchanged" \
    "$EXPECTED8" "$(pretooluse "$T8/$SETTINGS")"
assert_eq "permissions are unchanged" \
    "$(jq -c '.permissions' "$SCRATCH/t8-seed.json")" "$(jq -c '.permissions' "$T8/$SETTINGS")"

cp "$T8/$SETTINGS" "$SCRATCH/t8-installed.json"
OUT8B="$(bash "$INSTALL_SH" -y "$T8" 2>&1)"
assert_contains "reinstall reports the guard as already wired" \
    "$OUT8B" "PreToolUse guard already wired in .claude/settings.json (no change)"
if cmp -s "$SCRATCH/t8-installed.json" "$T8/$SETTINGS"; then
    ok "reinstall leaves settings.json byte-identical"
else
    no "reinstall leaves settings.json byte-identical" "$(cmp "$SCRATCH/t8-installed.json" "$T8/$SETTINGS" 2>&1)"
fi

bash "$UNINSTALL_SH" -y "$T8" >/dev/null 2>&1; RC8U=$?
assert_eq "uninstall exits 0" "0" "$RC8U"
assert_eq "uninstall restores the original JSON content" \
    "$(jq -S . "$SCRATCH/t8-seed.json")" "$(jq -S . "$T8/$SETTINGS" 2>&1)"

echo ""
echo "-- repeated Bash groups: a guard in ANY group still stops the insertion (repo#1687) --"

# The deciding checks read every Bash group; only the write picks the first.
# `duplicate` carries our guard in both groups already: a duplicate someone
# else saved is left alone, not collapsed.
for layout in ours foreign duplicate; do
    T9="$(new_target "later-$layout")"
    case "$layout" in
        ours)      seed_bash_groups "$T9" "$OUR_GUARD";  SAYS9="PreToolUse guard already wired" ;;
        foreign)   seed_bash_groups "$T9" "$LOOM_GUARD"; SAYS9="deferring to it" ;;
        duplicate) seed_bash_groups "$T9" "$OUR_GUARD";  SAYS9="PreToolUse guard already wired"
                   jq --arg c "$OUR_GUARD" '.hooks.PreToolUse[0].hooks += [{type: "command", command: $c}]' \
                       "$T9/$SETTINGS" >"$T9/$SETTINGS.new" && mv "$T9/$SETTINGS.new" "$T9/$SETTINGS" ;;
    esac
    BEFORE9="$(pretooluse "$T9/$SETTINGS")"
    OUT9="$(bash "$INSTALL_SH" -y "$T9" 2>&1)"; RC9=$?
    assert_eq "last group ($layout): install exits 0" "0" "$RC9"
    assert_contains "last group ($layout): install says why it adds nothing" "$OUT9" "$SAYS9"
    assert_eq "last group ($layout): PreToolUse is unchanged" "$BEFORE9" "$(pretooluse "$T9/$SETTINGS")"
done

echo ""
echo "-- repeated Bash groups: a shape the installer cannot read still refuses the write (repo#1687) --"

# `later-hooks`: the hooks of the LAST Bash group are a string. Writing to the
# first group alone would skip over it, and uninstall.sh could then no longer
# remove the entry: it maps over the hooks of every group.
# `group-object`: PreToolUse is an object of groups, which uninstall.sh leaves
# alone. (The old per-group map turned it into a list, dropping its keys.)
for layout in later-hooks group-object; do
    T10="$(new_target "unreadable-$layout")"
    seed_bash_groups "$T10" "echo two"
    case "$layout" in
        later-hooks)  SHAPE10='.hooks.PreToolUse[2].hooks = "echo two"' ;;
        group-object) SHAPE10='.hooks.PreToolUse |= {first: .[0], edit: .[1], second: .[2]}' ;;
    esac
    jq "$SHAPE10" "$T10/$SETTINGS" >"$T10/$SETTINGS.new" && mv "$T10/$SETTINGS.new" "$T10/$SETTINGS"
    BEFORE10="$(pretooluse "$T10/$SETTINGS")"
    OUT10="$(bash "$INSTALL_SH" -y "$T10" 2>&1)"; RC10=$?
    assert_eq "$layout: install exits 0" "0" "$RC10"
    assert_contains "$layout: install warns that settings.json was left unchanged" \
        "$OUT10" "settings.json — left unchanged"
    assert_not_contains "$layout: install does not claim it wired the guard" "$OUT10" "Wired PreToolUse guard"
    assert_eq "$layout: PreToolUse is unchanged" "$BEFORE10" "$(pretooluse "$T10/$SETTINGS")"
done

# ---------------------------------------------------------------------------
echo ""
echo "========================================="
echo "  Total:  $TOTAL"
printf "  ${GREEN}Passed${NC}: %s\n" "$PASS"
printf "  ${RED}Failed${NC}: %s\n" "$FAIL"
echo "  Skipped: $SKIP"
echo "========================================="

if [[ $FAIL -gt 0 ]]; then
    printf "\n${RED}TESTS FAILED${NC}\n"
    exit 1
fi
printf "\n${GREEN}ALL TESTS PASSED${NC}\n"
exit 0
