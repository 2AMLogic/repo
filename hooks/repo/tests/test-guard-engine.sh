#!/usr/bin/env bash
# Regression suite for the guard's engine switch and install.sh
# --guard-engine=rust (2AMLogic/loom#17177).
#
# Usage: ./hooks/repo/tests/test-guard-engine.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# The contract asserted below:
#   - default (no env, no config) -> the bash guard answers, even with a
#     loom-guard binary on PATH
#   - rust selected, no binary -> the bash guard answers
#   - rust selected, binary present -> the binary's output is the answer, found
#     through REPO_GUARD_BIN, through <skill>/bin/loom-guard with guards.engine
#     in config, or on PATH
#   - rust selected, binary exits non-zero -> the bash guard answers and the
#     failure is logged
#   - shadow -> the bash guard's output, plus one guard-shadow.log line per
#     disagreement holding the verdict pair and the command's sha256, never its
#     text; no line when they agree
#   - install.sh --guard-engine=rust installs a verified binary from a stub
#     release, gitignores it, and refuses a checksum mismatch, a missing or doubled SHA256SUMS line, or an
#     unreleased pin before writing anything
#
# The loom-guard binary is a stub script: no loom-guard release exists yet.
# Each stub prints a fixed decision whose reason names the stub, so a case can
# tell which engine answered.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
GUARD="$REPO_ROOT/hooks/repo/guard-destructive.sh"
INSTALL_SH="$REPO_ROOT/install.sh"

source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/assert.sh"

# Hermetic: ambient engine selection must not leak in.
unset REPO_GUARD_ENGINE REPO_GUARD_BIN REPO_LOOM_GUARD_RELEASE_BASE \
      REPO_GUARD_DECISION_LOG LOOM_GUARD_DECISION_LOG \
      REPO_GUARD_DECISION_LOG_FILE LOOM_GUARD_DECISION_LOG_FILE \
      LOOM_SWEEP_ID LOOM_WORKTREE_PATH LOOM_WORKSPACE

SCRATCH="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$SCRATCH"' EXIT

# A command the bash guard asks about (force op, forceScope default "all").
ASK_CMD="git reset --hard HEAD~1"
# A command the bash guard allows.
ALLOW_CMD="git status"

# make_stub <path> <decision|allow|fail> — a fake loom-guard.
make_stub() {
    mkdir -p "${1%/*}"
    case "$2" in
        allow) printf '#!/bin/sh\ncat >/dev/null\nexit 0\n' >"$1" ;;
        fail)  printf '#!/bin/sh\ncat >/dev/null\nexit 3\n' >"$1" ;;
        *)     printf '#!/bin/sh\ncat >/dev/null\necho %s\n' \
                   "'{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"$2\",\"permissionDecisionReason\":\"stub-rust\"}}'" >"$1" ;;
    esac
    chmod +x "$1"
}

new_repo() {  # <name> -> path of a fresh git repo
    local r="$SCRATCH/$1"
    mkdir -p "$r"
    git -C "$r" init -q 2>/dev/null
    printf '%s' "$r"
}

input() {  # <command> <cwd>
    jq -cn --arg c "$1" --arg d "$2" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$d}'
}

decision() { jq -r '.hookSpecificOutput.permissionDecision // "allow"' <<<"${1:-{\}}" 2>/dev/null; }
reason()   { jq -r '.hookSpecificOutput.permissionDecisionReason // ""' <<<"${1:-{\}}" 2>/dev/null; }

REPO="$(new_repo plain)"
make_stub "$SCRATCH/bin-deny/loom-guard" deny
make_stub "$SCRATCH/bin-allow/loom-guard" allow
make_stub "$SCRATCH/bin-fail/loom-guard" fail
BASE_PATH="$PATH"

echo "--- engine switch ---"

OUT="$(input "$ASK_CMD" "$REPO" | PATH="$SCRATCH/bin-deny:$BASE_PATH" "$GUARD")"
assert_eq "default: the bash guard answers (binary on PATH ignored)" "ask" "$(decision "$OUT")"
assert_not_contains "default: the stub was not consulted" "$OUT" "stub-rust"

OUT="$(input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$SCRATCH/none" "$GUARD")"
assert_eq "rust, no binary: the bash guard answers" "ask" "$(decision "$OUT")"
assert_not_contains "rust, no binary: no stub reason" "$OUT" "stub-rust"

OUT="$(input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$SCRATCH/bin-deny/loom-guard" "$GUARD")"
assert_eq "rust via REPO_GUARD_BIN: the binary's decision" "deny" "$(decision "$OUT")"
assert_eq "rust via REPO_GUARD_BIN: the binary's reason" "stub-rust" "$(reason "$OUT")"

OUT="$(input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust PATH="$SCRATCH/bin-allow:$BASE_PATH" "$GUARD")"
assert_eq "rust via PATH: the binary's allow is silence" "" "$OUT"

OUT="$(input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=bash REPO_GUARD_BIN="$SCRATCH/bin-deny/loom-guard" "$GUARD")"
assert_eq "bash named explicitly: the bash guard answers" "ask" "$(decision "$OUT")"

# Installed layout: <repo>/.claude/skills/repo/{hooks,bin,logs}, engine from config.
INST="$(new_repo installed)"
mkdir -p "$INST/.claude/skills/repo/hooks"
cp "$GUARD" "$INST/.claude/skills/repo/hooks/guard-destructive.sh"
make_stub "$INST/.claude/skills/repo/bin/loom-guard" deny
printf '%s\n' '{"guards":{"engine":"rust"}}' >"$INST/.claude/skills/repo/config.json"
IGUARD="$INST/.claude/skills/repo/hooks/guard-destructive.sh"
OUT="$(input "$ALLOW_CMD" "$INST" | "$IGUARD")"
assert_eq "rust via guards.engine config + <skill>/bin/loom-guard" "stub-rust" "$(reason "$OUT")"

OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$SCRATCH/bin-fail/loom-guard" "$IGUARD")"
assert_eq "rust, binary exits non-zero: the bash guard answers" "ask" "$(decision "$OUT")"
assert_contains "rust, binary exits non-zero: logged to hook-errors.log" \
    "$(cat "$INST/.claude/skills/repo/logs/hook-errors.log" 2>/dev/null)" "exited 3"

echo "--- shadow ---"

SHADOW_LOG="$INST/.claude/skills/repo/logs/guard-shadow.log"
rm -f "$SHADOW_LOG"
BASH_OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=bash "$IGUARD")"
OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=shadow "$IGUARD")"
assert_eq "shadow: output is the bash guard's, byte for byte" "$BASH_OUT" "$OUT"
LINE="$(cat "$SHADOW_LOG" 2>/dev/null)"
assert_eq "shadow: one disagreement line" "1" "$(grep -c . <<<"$LINE")"
assert_eq "shadow: verdict pair recorded" "ask deny" "$(jq -r '"\(.bash) \(.rust)"' <<<"$LINE" 2>/dev/null)"
if command -v sha256sum >/dev/null 2>&1; then
    WANT="$(printf '%s' "$ASK_CMD" | sha256sum)"
else
    WANT="$(printf '%s' "$ASK_CMD" | shasum -a 256)"
fi
assert_eq "shadow: command recorded as its sha256" "${WANT%% *}" "$(jq -r '.command_sha256' <<<"$LINE" 2>/dev/null)"
assert_not_contains "shadow: command text never logged" "$LINE" "reset"

rm -f "$SHADOW_LOG"
make_stub "$INST/.claude/skills/repo/bin/loom-guard" ask
OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=shadow "$IGUARD")"
assert_eq "shadow, agreement: bash output" "ask" "$(decision "$OUT")"
if [[ ! -s "$SHADOW_LOG" ]]; then ok "shadow, agreement: no log line"; else no "shadow, agreement: no log line" "$(cat "$SHADOW_LOG")"; fi

OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=shadow REPO_GUARD_BIN="$SCRATCH/bin-fail/loom-guard" "$IGUARD")"
assert_eq "shadow, binary fails: bash output" "ask" "$(decision "$OUT")"
assert_eq "shadow, binary fails: recorded as rust=error" "error" "$(jq -r '.rust' "$SHADOW_LOG" 2>/dev/null)"

echo "--- install.sh --guard-engine=rust ---"

# Build a stub release for this host's target.
TARGET_TRIPLE="$(source "$REPO_ROOT/lib/guard-engine.sh" && guard_engine_target)" || TARGET_TRIPLE=""
if [[ -z "$TARGET_TRIPLE" ]]; then
    skip "install.sh --guard-engine=rust" "no loom-guard target for $(uname -s) $(uname -m)"
else
    REL="$SCRATCH/release"
    mkdir -p "$REL/stage"
    make_stub "$REL/stage/loom-guard" deny
    tar -czf "$REL/loom-guard-$TARGET_TRIPLE.tar.gz" -C "$REL/stage" loom-guard
    (cd "$REL" && if command -v sha256sum >/dev/null 2>&1; then sha256sum loom-guard-*.tar.gz; else shasum -a 256 loom-guard-*.tar.gz; fi >SHA256SUMS)

    T1="$(new_repo install-ok)"
    OUT1="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$INSTALL_SH" -y --no-codex --guard-engine=rust "$T1" 2>&1)"
    RC1=$?
    assert_eq "install: exits 0" "0" "$RC1"
    BIN1="$T1/.claude/skills/repo/bin/loom-guard"
    if [[ -x "$BIN1" ]] && cmp -s "$BIN1" "$REL/stage/loom-guard"; then
        ok "install: verified binary at .claude/skills/repo/bin/loom-guard"
    else
        no "install: verified binary at .claude/skills/repo/bin/loom-guard" "$OUT1"
    fi
    if git -C "$T1" check-ignore -q .claude/skills/repo/bin/loom-guard; then
        ok "install: binary is gitignored"
    else
        no "install: binary is gitignored" "$(cat "$T1/.gitignore" 2>/dev/null)"
    fi
    assert_not_contains "install: C9 sweep does not flag the binary" "$OUT1" "bin/loom-guard  <-"
    OUT="$(input "$ALLOW_CMD" "$T1" | REPO_GUARD_ENGINE=rust "$T1/.claude/skills/repo/hooks/guard-destructive.sh")"
    assert_eq "install: the installed guard finds the installed binary" "stub-rust" "$(reason "$OUT")"
    OUT1B="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$INSTALL_SH" -y --no-codex --guard-engine=rust "$T1" 2>&1)"
    assert_eq "install: a second run adds no second .gitignore entry" "1" \
        "$(grep -cxF '.claude/skills/repo/bin/' "$T1/.gitignore")"

    T2="$(new_repo install-mismatch)"
    cp "$REL/SHA256SUMS" "$SCRATCH/SHA256SUMS.good"
    awk '{ $1 = "0000000000000000000000000000000000000000000000000000000000000000"; print $1 "  " $2 }' \
        "$SCRATCH/SHA256SUMS.good" >"$REL/SHA256SUMS"
    OUT2="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$INSTALL_SH" -y --no-codex --guard-engine=rust "$T2" 2>&1)"
    RC2=$?
    cp "$SCRATCH/SHA256SUMS.good" "$REL/SHA256SUMS"
    assert_eq "checksum mismatch: install fails" "1" "$RC2"
    assert_contains "checksum mismatch: says so" "$OUT2" "checksum mismatch"
    if [[ ! -e "$T2/.claude" ]]; then ok "checksum mismatch: nothing written"; else no "checksum mismatch: nothing written" "$(ls -R "$T2/.claude")"; fi

    # A SHA256SUMS with no line for the asset must fail, not verify nothing:
    # macOS's BSD sha256sum -c exits 0 on empty input, so a grep | sha256sum -c
    # pipeline would pass here. A duplicated line is refused the same way.
    for _case in missing duplicate; do
        if [[ "$_case" == missing ]]; then
            printf '%064d  loom-guard-some-other-target.tar.gz\n' 0 >"$REL/SHA256SUMS"
        else
            cat "$SCRATCH/SHA256SUMS.good" "$SCRATCH/SHA256SUMS.good" >"$REL/SHA256SUMS"
        fi
        T5="$(new_repo "install-$_case-line")"
        OUT5="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$INSTALL_SH" -y --no-codex --guard-engine=rust "$T5" 2>&1)"
        RC5=$?
        cp "$SCRATCH/SHA256SUMS.good" "$REL/SHA256SUMS"
        assert_eq "SHA256SUMS $_case line: install fails" "1" "$RC5"
        assert_contains "SHA256SUMS $_case line: says so" "$OUT5" "has no single entry"
        if [[ ! -e "$T5/.claude" ]]; then ok "SHA256SUMS $_case line: nothing written"; else no "SHA256SUMS $_case line: nothing written" "$(ls -R "$T5/.claude")"; fi
    done

    # The refusal guards a pin that names no release; stub the pin to one.
    T3="$(new_repo install-placeholder)"
    OUT3="$( (error() { echo "$*"; exit 1; }; info() { :; }
              source "$REPO_ROOT/lib/guard-engine.sh"
              LOOM_GUARD_VERSION="0.0.0-unreleased"; guard_engine_fetch) 2>&1)"
    RC3=$?
    assert_eq "unreleased placeholder pin: install fails" "1" "$RC3"
    assert_contains "unreleased placeholder pin: says so" "$OUT3" "no loom-guard release is pinned yet"

    OUT4="$(bash "$INSTALL_SH" -y --no-codex --guard-engine=bash "$T3" 2>&1)"
    assert_contains "unknown --guard-engine value is refused" "$OUT4" "Unknown --guard-engine value"
fi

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
