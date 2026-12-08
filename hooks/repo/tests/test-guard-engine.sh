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
#   - rust selected, binary exits non-zero, prints anything but nothing or
#     ask/deny decision JSON, or runs past REPO_GUARD_BIN_TIMEOUT (with perl's
#     alarm, and with the no-perl watchdog) -> the bash guard answers and the
#     failure is logged
#   - shadow -> the bash guard's output, plus one guard-shadow.log line per
#     disagreement holding the verdict pair and the command's sha256, never its
#     text; no line when they agree; a failing, junk-printing or hung binary is
#     recorded as rust "error", and a hung one never delays bash's answer
#   - install.sh --guard-engine=rust installs a verified binary from a stub
#     release, gitignores it, and refuses a checksum mismatch, a missing or doubled SHA256SUMS line, an
#     unreleased pin, or a pin whose binary digest is not the one in the archive, before writing anything
#   - the opt-in is persisted as "guardEngineBinary": "rust" in the tracked
#     install-metadata.json (repo#1118): a plain reinstall fetches the binary
#     when it is missing or is not the pinned one (a pin bump reaches the
#     consumer), downloads nothing when it is current, and downloads nothing
#     at all without the field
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
unset REPO_GUARD_ENGINE REPO_GUARD_BIN REPO_GUARD_BIN_TIMEOUT REPO_LOOM_GUARD_RELEASE_BASE \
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
        junk)  printf '#!/bin/sh\ncat >/dev/null\necho not json at all\n' >"$1" ;;
        allowjson) printf '#!/bin/sh\ncat >/dev/null\necho %s\n' \
                   "'{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"maybe\"}}'" >"$1" ;;
        # Not exec'd on purpose: the orphaned sleep must not hold the hook open.
        hang)  printf '#!/bin/sh\ncat >/dev/null\nsleep 20\n' >"$1" ;;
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
make_stub "$SCRATCH/bin-junk/loom-guard" junk
make_stub "$SCRATCH/bin-badjson/loom-guard" allowjson
make_stub "$SCRATCH/bin-hang/loom-guard" hang

# wait_lines <file> <n> — wait up to 10 s for <file> to hold <n> lines (the
# shadow comparison runs detached, after the hook has answered).
wait_lines() {
    local i=0
    while [[ $i -lt 100 ]]; do
        [[ -f "$1" && "$(grep -c . "$1" 2>/dev/null)" -ge "$2" ]] && return 0
        sleep 0.1; i=$((i + 1))
    done
    return 0
}

# A PATH with every tool on the current one except perl, to drive the
# watchdog fallback.
NOPERL="$SCRATCH/noperl-bin"
mkdir -p "$NOPERL"
_old_ifs="$IFS"; IFS=:
for _d in $PATH; do
    [[ -d "$_d" ]] || continue
    for _f in "$_d"/*; do
        _n="${_f##*/}"
        case "$_n" in perl*) continue ;; esac
        [[ -e "$NOPERL/$_n" || ! -x "$_f" ]] || ln -s "$_f" "$NOPERL/$_n" 2>/dev/null
    done
done
IFS="$_old_ifs"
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

for _b in junk badjson; do
    OUT="$(input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$SCRATCH/bin-$_b/loom-guard" "$IGUARD")"
    assert_eq "rust, binary prints $_b: the bash guard answers" "ask" "$(decision "$OUT")"
    assert_not_contains "rust, binary prints $_b: its output is not passed through" "$OUT" "not json"
done
assert_contains "rust, invalid output: logged to hook-errors.log" \
    "$(cat "$INST/.claude/skills/repo/logs/hook-errors.log" 2>/dev/null)" "not ask/deny decision JSON"

for _p in perl noperl; do
    _path="$BASE_PATH"; [[ "$_p" == noperl ]] && _path="$NOPERL"
    if [[ "$_p" == noperl ]] && PATH="$_path" command -v perl >/dev/null 2>&1; then
        skip "rust, binary hangs ($_p)" "could not hide perl"; continue
    fi
    _t0=$SECONDS
    OUT="$(input "$ASK_CMD" "$REPO" | PATH="$_path" REPO_GUARD_ENGINE=rust REPO_GUARD_BIN_TIMEOUT=1 REPO_GUARD_BIN="$SCRATCH/bin-hang/loom-guard" "$IGUARD")"
    _dt=$((SECONDS - _t0))
    assert_eq "rust, binary hangs ($_p): the bash guard answers" "ask" "$(decision "$OUT")"
    if [[ $_dt -le 5 ]]; then ok "rust, binary hangs ($_p): bounded by the limit (${_dt}s)"; else no "rust, binary hangs ($_p): bounded by the limit" "took ${_dt}s"; fi
done
assert_contains "rust, binary hangs: logged as a timeout" \
    "$(cat "$INST/.claude/skills/repo/logs/hook-errors.log" 2>/dev/null)" "timed out after 1s"

echo "--- shadow ---"

SHADOW_LOG="$INST/.claude/skills/repo/logs/guard-shadow.log"
rm -f "$SHADOW_LOG"
BASH_OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=bash "$IGUARD")"
OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=shadow "$IGUARD")"
assert_eq "shadow: output is the bash guard's, byte for byte" "$BASH_OUT" "$OUT"
wait_lines "$SHADOW_LOG" 1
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
sleep 3   # nothing to wait for: give the detached comparison time to (not) write
if [[ ! -s "$SHADOW_LOG" ]]; then ok "shadow, agreement: no log line"; else no "shadow, agreement: no log line" "$(cat "$SHADOW_LOG")"; fi

OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=shadow REPO_GUARD_BIN="$SCRATCH/bin-fail/loom-guard" "$IGUARD")"
assert_eq "shadow, binary fails: bash output" "ask" "$(decision "$OUT")"
wait_lines "$SHADOW_LOG" 1
assert_eq "shadow, binary fails: recorded as rust=error" "error" "$(jq -r '.rust' "$SHADOW_LOG" 2>/dev/null)"

rm -f "$SHADOW_LOG"
OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=shadow REPO_GUARD_BIN="$SCRATCH/bin-junk/loom-guard" "$IGUARD")"
assert_eq "shadow, binary prints junk: bash output" "ask" "$(decision "$OUT")"
wait_lines "$SHADOW_LOG" 1
assert_eq "shadow, binary prints junk: recorded as rust=error" "error" "$(jq -r '.rust' "$SHADOW_LOG" 2>/dev/null)"

rm -f "$SHADOW_LOG"
_t0=$SECONDS
OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=shadow REPO_GUARD_BIN_TIMEOUT=3 REPO_GUARD_BIN="$SCRATCH/bin-hang/loom-guard" "$IGUARD")"
_dt=$((SECONDS - _t0))
assert_eq "shadow, binary hangs: bash output" "ask" "$(decision "$OUT")"
if [[ $_dt -le 1 ]]; then ok "shadow, binary hangs: bash answers without waiting (${_dt}s)"; else no "shadow, binary hangs: bash answers without waiting" "took ${_dt}s against a 3s limit"; fi
wait_lines "$SHADOW_LOG" 1
assert_eq "shadow, binary hangs: recorded as rust=error" "error" "$(jq -r '.rust' "$SHADOW_LOG" 2>/dev/null)"

echo "--- install.sh --guard-engine=rust ---"

invalid_engine_output="$(bash "$INSTALL_SH" -y --no-codex --guard-engine=bash "$REPO" 2>&1)"
assert_eq "unknown --guard-engine value: install fails" "1" "$?"
assert_contains "unknown --guard-engine value is refused" "$invalid_engine_output" "Unknown --guard-engine value 'bash'"

# Build a stub release for this host's target.
TARGET_TRIPLE="$(source "$REPO_ROOT/lib/guard-engine.sh" && guard_engine_target)" || TARGET_TRIPLE=""
if [[ -z "$TARGET_TRIPLE" ]]; then
    skip "install.sh --guard-engine=rust" "no loom-guard target for $(uname -s) $(uname -m)"
else
    REL="$SCRATCH/release"
    mkdir -p "$REL/stage"

    sha256_of() {
        if command -v sha256sum >/dev/null 2>&1; then sha256sum <"$1" | cut -d' ' -f1
        else shasum -a 256 <"$1" | cut -d' ' -f1; fi
    }

    # repin <decision> [version] — rebuild the stub release around a <decision>
    # stub and point the stub source's pin at it, the way a pin bump moves the
    # archive digest and the digest of the binary inside it together.
    repin() {
        make_stub "$REL/stage/loom-guard" "$1"
        rm -f "$REL"/loom-guard-*.tar.gz
        tar -czf "$REL/loom-guard-$TARGET_TRIPLE.tar.gz" -C "$REL/stage" loom-guard
        local a b
        a="$(sha256_of "$REL/loom-guard-$TARGET_TRIPLE.tar.gz")"
        b="$(sha256_of "$REL/stage/loom-guard")"
        printf '%s  loom-guard-%s.tar.gz\n' "$a" "$TARGET_TRIPLE" >"$REL/SHA256SUMS"
        awk -v t="$TARGET_TRIPLE" -v a="$a" -v b="$b" -v v="${2:-}" '
            /^guard_engine_pinned_sha256\(\)/ { which = "a" }
            /^guard_engine_pinned_binary_sha256\(\)/ { which = "b" }
            v != "" && /^LOOM_GUARD_VERSION=/ { sub(/"[^"]*"/, "\"" v "\"") }
            index($0, "    " t ")") == 1 { sub(/echo [0-9a-f]+/, "echo " (which == "a" ? a : b)) }
            { print }
        ' "$REPO_ROOT/lib/guard-engine.sh" >"$STUB_SRC/lib/guard-engine.sh"
    }

    # The installer checks the download against the digests pinned in
    # lib/guard-engine.sh, and no override relaxes that. So the stub release
    # installs from a copy of the source whose pin names the stub archive.
    STUB_SRC="$SCRATCH/stub-source"
    mkdir -p "$STUB_SRC"
    for _p in install.sh uninstall.sh VERSION lib commands skills hooks scripts; do
        cp -R "$REPO_ROOT/$_p" "$STUB_SRC/$_p"
    done
    rm -rf "$STUB_SRC/hooks/logs"
    repin deny
    STUB_INSTALL_SH="$STUB_SRC/install.sh"

    T1="$(new_repo install-ok)"
    OUT1="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$T1" 2>&1)"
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
    OUT1B="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$T1" 2>&1)"
    assert_eq "install: a second run adds no second .gitignore entry" "1" \
        "$(grep -cxF '.claude/skills/repo/bin/' "$T1/.gitignore")"

    # The real pin with a stub release: the override moves the source, never
    # the digest, so the stub archive is refused. The temp dir is cleaned up.
    T6="$(new_repo install-override-unpinned)"
    mkdir -p "$SCRATCH/tmpdir"
    OUT6="$(TMPDIR="$SCRATCH/tmpdir" REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$INSTALL_SH" -y --no-codex --guard-engine=rust "$T6" 2>&1)"
    RC6=$?
    assert_eq "release-base override, real pin: install fails" "1" "$RC6"
    assert_contains "release-base override, real pin: names the pinned digest" "$OUT6" "lib/guard-engine.sh pins"
    if [[ ! -e "$T6/.claude" ]]; then ok "release-base override, real pin: nothing written"; else no "release-base override, real pin: nothing written" "$(ls -R "$T6/.claude")"; fi
    assert_eq "failed install: temp dir removed" "" "$(ls -A "$SCRATCH/tmpdir")"

    T2="$(new_repo install-mismatch)"
    cp "$REL/SHA256SUMS" "$SCRATCH/SHA256SUMS.good"
    awk '{ $1 = "0000000000000000000000000000000000000000000000000000000000000000"; print $1 "  " $2 }' \
        "$SCRATCH/SHA256SUMS.good" >"$REL/SHA256SUMS"
    OUT2="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$T2" 2>&1)"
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
        OUT5="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$T5" 2>&1)"
        RC5=$?
        cp "$SCRATCH/SHA256SUMS.good" "$REL/SHA256SUMS"
        assert_eq "SHA256SUMS $_case line: install fails" "1" "$RC5"
        assert_contains "SHA256SUMS $_case line: says so" "$OUT5" "has no single entry"
        if [[ ! -e "$T5/.claude" ]]; then ok "SHA256SUMS $_case line: nothing written"; else no "SHA256SUMS $_case line: nothing written" "$(ls -R "$T5/.claude")"; fi
    done

    # The persisted opt-in (repo#1118). An unreachable release base proves a
    # run did not download: a fetch from it fails.
    NOREL="file://$SCRATCH/no-such-release"
    fingerprint() { (cd "$1" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | while IFS= read -r f; do cksum "$f"; done); }

    P1="$(new_repo optin-record)"
    OUTP="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --guard-engine=rust "$P1" 2>&1)"
    assert_eq "opt-in: an install with the Codex surface exits 0" "0" "$?"
    P1META="$P1/.claude/skills/repo/install-metadata.json"
    assert_not_contains "opt-in: the install reports no error" "$OUTP" "Error"
    assert_contains "--guard-engine=rust records guardEngineBinary" "$(cat "$P1META")" '"guardEngineBinary": "rust"'
    assert_contains "the Codex metadata records guardEngineBinary too" \
        "$(cat "$P1/.agents/skills/repo/install-metadata.json")" '"guardEngineBinary": "rust"'
    if jq -e '.guardEngineBinary == "rust" and (.commands | type) == "array"' "$P1META" >/dev/null 2>&1; then
        ok "the metadata with guardEngineBinary is valid JSON"
    else
        no "the metadata with guardEngineBinary is valid JSON" "$(cat "$P1META")"
    fi

    P2="$(new_repo no-optin)"
    OUTP2="$(REPO_LOOM_GUARD_RELEASE_BASE="$NOREL" bash "$STUB_INSTALL_SH" -y --no-codex "$P2" 2>&1)"
    assert_eq "no opt-in: an install exits 0 with an unreachable release" "0" "$?"
    assert_not_contains "an install without the opt-in records no guardEngineBinary" \
        "$(cat "$P2/.claude/skills/repo/install-metadata.json")" "guardEngineBinary"
    if [[ ! -e "$P2/.claude/skills/repo/bin/loom-guard" ]]; then
        ok "an install without the opt-in downloads nothing"
    else
        no "an install without the opt-in downloads nothing" "$OUTP2"
    fi

    # The opt-in is recorded even where nothing would run the binary yet; it
    # takes effect on a later install that does install the guard.
    for _why in deferred disabled; do
        P9="$(new_repo "optin-$_why")"
        if [[ "$_why" == deferred ]]; then
            mkdir -p "$P9/.claude"
            printf '%s\n' '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh"}]}]}}' \
                >"$P9/.claude/settings.json"
            OUT9="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$P9" 2>&1)"
        else
            OUT9="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --no-guard --guard-engine=rust "$P9" 2>&1)"
        fi
        assert_eq "opt-in, guard $_why: install exits 0" "0" "$?"
        assert_contains "opt-in, guard $_why: says nothing would run loom-guard" "$OUT9" "nothing would run loom-guard"
        assert_contains "opt-in, guard $_why: the opt-in is still recorded" \
            "$(cat "$P9/.claude/skills/repo/install-metadata.json")" '"guardEngineBinary": "rust"'
        if [[ ! -e "$P9/.claude/skills/repo/bin/loom-guard" ]]; then
            ok "opt-in, guard $_why: no binary is downloaded"
        else
            no "opt-in, guard $_why: no binary is downloaded" "$OUT9"
        fi
    done

    # T1 was installed with the flag above (deny stub, 0.1.1): the field is
    # what makes a PLAIN reinstall — no flag — keep the binary current.
    T1META="$T1/.claude/skills/repo/install-metadata.json"
    assert_contains "the opted-in install records guardEngineBinary" "$(cat "$T1META")" '"guardEngineBinary": "rust"'
    rm -f "$BIN1"
    OUTD="$(REPO_LOOM_GUARD_RELEASE_BASE="$NOREL" bash "$STUB_INSTALL_SH" --dry-run --no-codex "$T1" 2>&1)"
    assert_contains "dry run lists the missing binary as a planned download" "$OUTD" "bin/loom-guard (loom-guard "
    assert_contains "dry run does not download" "$OUTD" "verified against SHA256SUMS"
    OUT1C="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex "$T1" 2>&1)"
    assert_eq "plain reinstall, binary missing: exits 0" "0" "$?"
    if [[ -x "$BIN1" ]] && cmp -s "$BIN1" "$REL/stage/loom-guard"; then
        ok "plain reinstall, binary missing: fetches and installs it"
    else
        no "plain reinstall, binary missing: fetches and installs it" "$OUT1C"
    fi
    assert_contains "plain reinstall keeps guardEngineBinary" "$(cat "$T1META")" '"guardEngineBinary": "rust"'

    # A pin bump: the source now pins another archive (and the binary inside
    # it). The consumer's plain reinstall must fetch it.
    repin allow 0.1.2
    OUTD="$(REPO_LOOM_GUARD_RELEASE_BASE="$NOREL" bash "$STUB_INSTALL_SH" --dry-run --no-codex "$T1" 2>&1)"
    assert_contains "dry run lists a stale binary as a planned download" "$OUTD" "verified against SHA256SUMS"
    OUT1D="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex "$T1" 2>&1)"
    assert_eq "plain reinstall after a pin bump: exits 0" "0" "$?"
    if [[ -x "$BIN1" ]] && cmp -s "$BIN1" "$REL/stage/loom-guard"; then
        ok "plain reinstall after a pin bump: installs the newly pinned binary"
    else
        no "plain reinstall after a pin bump: installs the newly pinned binary" "$OUT1D"
    fi
    assert_contains "plain reinstall after a pin bump: names the new version" "$OUT1D" "loom-guard 0.1.2"

    # Current binary: no download (an unreachable release base would fail).
    CK1="$(cksum <"$BIN1")"
    OUTD="$(REPO_LOOM_GUARD_RELEASE_BASE="$NOREL" bash "$STUB_INSTALL_SH" --dry-run --no-codex "$T1" 2>&1)"
    assert_contains "dry run on a current binary: no download" "$OUTD" "no download"
    OUT1E="$(REPO_LOOM_GUARD_RELEASE_BASE="$NOREL" bash "$STUB_INSTALL_SH" -y --no-codex "$T1" 2>&1)"
    assert_eq "plain reinstall, binary current: exits 0 with an unreachable release" "0" "$?"
    assert_contains "plain reinstall, binary current: says no download" "$OUT1E" "no download"
    assert_eq "plain reinstall, binary current: the binary is left as is" "$CK1" "$(cksum <"$BIN1")"

    # A failed fetch on a plain reinstall writes nothing.
    rm -f "$BIN1"
    FP1="$(fingerprint "$T1")"
    cp "$REL/SHA256SUMS" "$SCRATCH/SHA256SUMS.cur"
    awk '{ $1 = "0000000000000000000000000000000000000000000000000000000000000000"; print $1 "  " $2 }' \
        "$SCRATCH/SHA256SUMS.cur" >"$REL/SHA256SUMS"
    OUT1F="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex "$T1" 2>&1)"
    assert_eq "plain reinstall, failed fetch: exits 1" "1" "$?"
    assert_contains "plain reinstall, failed fetch: says so" "$OUT1F" "checksum mismatch"
    assert_eq "plain reinstall, failed fetch: target untouched" "$FP1" "$(fingerprint "$T1")"
    cp "$SCRATCH/SHA256SUMS.cur" "$REL/SHA256SUMS"

    # Opting out again is deleting the field (as it is for guardHook).
    grep -v '"guardEngineBinary"' "$T1META" >"$T1META.new" && mv "$T1META.new" "$T1META"
    OUT1G="$(REPO_LOOM_GUARD_RELEASE_BASE="$NOREL" bash "$STUB_INSTALL_SH" -y --no-codex "$T1" 2>&1)"
    assert_eq "opt-out by deleting the field: reinstall exits 0 with an unreachable release" "0" "$?"
    if [[ ! -e "$BIN1" ]]; then
        ok "opt-out by deleting the field: the missing binary is not fetched"
    else
        no "opt-out by deleting the field: the missing binary is not fetched" "$OUT1G"
    fi
    assert_not_contains "opt-out by deleting the field: the field stays gone" "$(cat "$T1META")" "guardEngineBinary"

    # A pin whose binary digest is not the one in the archive it names is
    # refused before anything is written.
    P7="$(new_repo optin-bad-binary-pin)"
    CUR_B="$(sha256_of "$REL/stage/loom-guard")"
    sed "s/$CUR_B/0000000000000000000000000000000000000000000000000000000000000000/" \
        "$STUB_SRC/lib/guard-engine.sh" >"$SCRATCH/guard-engine.sh.bad"
    cp "$STUB_SRC/lib/guard-engine.sh" "$SCRATCH/guard-engine.sh.good"
    cp "$SCRATCH/guard-engine.sh.bad" "$STUB_SRC/lib/guard-engine.sh"
    OUT7="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$P7" 2>&1)"
    RC7=$?
    cp "$SCRATCH/guard-engine.sh.good" "$STUB_SRC/lib/guard-engine.sh"
    assert_eq "binary digest pin mismatch: install fails" "1" "$RC7"
    assert_contains "binary digest pin mismatch: says so" "$OUT7" "not the pinned binary"
    if [[ ! -e "$P7/.claude" ]]; then ok "binary digest pin mismatch: nothing written"; else no "binary digest pin mismatch: nothing written" "$(ls -R "$P7/.claude")"; fi

    # The refusal guards a pin that names no release; stub the pin to one.
    OUT3="$( (error() { echo "$*"; exit 1; }; info() { :; }
              source "$REPO_ROOT/lib/guard-engine.sh"
              LOOM_GUARD_VERSION="0.0.0-unreleased"; guard_engine_fetch) 2>&1)"
    RC3=$?
    assert_eq "unreleased placeholder pin: install fails" "1" "$RC3"
    assert_contains "unreleased placeholder pin: says so" "$OUT3" "no loom-guard release is pinned yet"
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
