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
#   - rust selected, binary exits non-zero, dies on a signal, cannot run on
#     this host, gives no completed `--verdict` object (a panic, a build without
#     --verdict, junk, two objects), allows a command it could not parse, or
#     runs past REPO_GUARD_BIN_TIMEOUT (with perl's alarm, and with the no-perl
#     watchdog) -> the bash guard answers and the failure is logged
#   - guards.engine is read from .repo/config.json too, and REPO_GUARD_ENGINE=bash
#     (what Loom's dispatcher exports when it falls back) keeps the binary out
#   - shadow -> the bash guard's output, plus one guard-shadow.log line per
#     disagreement holding the verdict pair and the command's sha256, never its
#     text; no line when they agree; a failing, junk-printing or hung binary is
#     recorded as rust "error", and a hung one never delays bash's answer
#   - install.sh --guard-engine=rust installs a verified binary from a stub
#     release, gitignores it, and refuses a checksum mismatch, a missing or doubled SHA256SUMS line, or an
#     unreleased pin while leaving the Bash hook installed and registered
#
# The switch is driven by stub scripts that answer `--verdict` with a fixed
# object whose reason names the stub, so a case can tell which engine answered.
# The pinned release itself is exercised at the end.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
GUARD="$REPO_ROOT/hooks/repo/guard-destructive.sh"
INSTALL_SH="$REPO_ROOT/install.sh"

source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/assert.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/git-fixture.sh"
git_fixture_scrub_env

# Hermetic: ambient engine selection must not leak in.
unset REPO_GUARD_ENGINE REPO_GUARD_BIN REPO_GUARD_BIN_TIMEOUT REPO_LOOM_GUARD_RELEASE_BASE \
      REPO_GUARD_DECISION_LOG LOOM_GUARD_DECISION_LOG \
      REPO_GUARD_DECISION_LOG_FILE LOOM_GUARD_DECISION_LOG_FILE \
      REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT LOOM_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT \
      REPO_GUARD_WORKTREE_ISOLATION LOOM_GUARD_WORKTREE_ISOLATION \
      LOOM_SWEEP_ID LOOM_WORKTREE_PATH LOOM_WORKSPACE

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# A command the bash guard asks about (force op, forceScope default "all").
ASK_CMD="git reset --hard HEAD~1"
# A command the bash guard allows.
ALLOW_CMD="git status"

# verdict_stub <path> <text> — a fake loom-guard that prints <text> to
# --verdict and, like the real hook mode on an allow or a panic, nothing
# otherwise.
verdict_stub() {
    mkdir -p "${1%/*}"
    printf '#!/bin/sh\ncat >/dev/null\n[ "$1" = --verdict ] || exit 0\nprintf '\''%%s\\n'\'' '\''%s'\''\n' "$2" >"$1"
    chmod +x "$1"
}

# make_stub <path> <kind> — ask|deny|allow and the ways a binary can fail.
make_stub() {
    mkdir -p "${1%/*}"
    case "$2" in
        ask|deny) verdict_stub "$1" "{\"decision\":\"$2\",\"parse\":\"understood\",\"reason\":\"stub-rust\"}" ;;
        allow)      verdict_stub "$1" '{"decision":"allow","parse":"understood"}' ;;
        unresolved) verdict_stub "$1" '{"decision":"allow","parse":"unresolved"}' ;;
        unparsed)   verdict_stub "$1" '{"decision":"allow","parse":"failed"}' ;;
        unparsedask) verdict_stub "$1" '{"decision":"ask","parse":"failed","reason":"stub-rust"}' ;;
        askunknownparse) verdict_stub "$1" '{"decision":"ask","reason":"stub-rust"}' ;;
        unparseddeny) verdict_stub "$1" '{"decision":"deny","parse":"failed","reason":"stub-rust"}' ;;
        noreason)   verdict_stub "$1" '{"decision":"ask","parse":"understood"}' ;;
        badreason)  verdict_stub "$1" '{"decision":"ask","parse":"understood","reason":{"text":"stub-rust"}}' ;;
        falsereason) verdict_stub "$1" '{"decision":"deny","parse":"understood","reason":false}' ;;
        noparse)    verdict_stub "$1" '{"decision":"allow"}' ;;
        maybe)      verdict_stub "$1" '{"decision":"maybe","parse":"understood"}' ;;
        twice)      verdict_stub "$1" '{"decision":"allow","parse":"understood"} {"decision":"allow","parse":"understood"}' ;;
        junk)       verdict_stub "$1" 'not json at all' ;;
        # A panic, unreadable input, or a build without --verdict.
        silent)     printf '#!/bin/sh\ncat >/dev/null\nexit 0\n' >"$1" ;;
        fail)       printf '#!/bin/sh\ncat >/dev/null\nexit 3\n' >"$1" ;;
        crash)      printf '#!/bin/sh\ncat >/dev/null\nkill -ABRT $$\n' >"$1" ;;
        # A binary for another platform: the kernel refuses to run it.
        foreign)    printf '\177ELF\0\0\0\0\n' >"$1" ;;
        # Not exec'd on purpose: the orphaned sleep must not hold the hook open.
        hang)       printf '#!/bin/sh\ncat >/dev/null\nsleep 20\n' >"$1" ;;
        *) echo "unknown stub kind $2" >&2; exit 1 ;;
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
for _k in ask unresolved unparsed unparsedask unparseddeny askunknownparse noreason badreason falsereason noparse maybe twice junk silent fail crash foreign hang; do
    make_stub "$SCRATCH/bin-$_k/loom-guard" "$_k"
done

# Exercise the production digest check and verdict reader with test binaries.
# Add their exact digests only to the fixture copy, never to a runtime setting.
source "$REPO_ROOT/lib/guard-engine.sh"
stub_cases="$SCRATCH/stub-cases"
for stub in "$SCRATCH"/bin-*/loom-guard; do
    digest=$(guard_engine_sha256 "$stub") || exit 1
    printf '        %s) return 0 ;;\n' "$digest" >>"$stub_cases"
done
mkdir -p "$SCRATCH/test-hook/hooks"
awk -v cases="$stub_cases" '
    { print }
    /case "\$\{digest%% \*}" in/ { while ((getline line < cases) > 0) print line; close(cases) }
' "$GUARD" >"$SCRATCH/test-hook/hooks/guard-destructive.sh"
GUARD="$SCRATCH/test-hook/hooks/guard-destructive.sh"
chmod +x "$GUARD"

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

# A PATH without perl (to exercise the watchdog) or an ambient loom-guard
# (to exercise missing-binary fallback).
NOPERL="$SCRATCH/noperl-bin"
mkdir -p "$NOPERL"
_old_ifs="$IFS"; IFS=:
for _d in $PATH; do
    [[ -d "$_d" ]] || continue
    for _f in "$_d"/*; do
        _n="${_f##*/}"
        case "$_n" in perl*|loom-guard) continue ;; esac
        [[ -e "$NOPERL/$_n" || ! -x "$_f" ]] || ln -s "$_f" "$NOPERL/$_n" 2>/dev/null
    done
done
IFS="$_old_ifs"
BASE_PATH="$PATH"

echo "--- engine switch ---"

OUT="$(input "$ASK_CMD" "$REPO" | PATH="$SCRATCH/bin-deny:$BASE_PATH" "$GUARD")"
assert_eq "default: the bash guard answers (binary on PATH ignored)" "ask" "$(decision "$OUT")"
assert_not_contains "default: the stub was not consulted" "$OUT" "stub-rust"

OUT="$(input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$SCRATCH/none" PATH="$NOPERL" "$GUARD")"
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

ERR_LOG="$INST/.claude/skills/repo/logs/hook-errors.log"

# rust_falls_back <stub kind> <logged reason>
rust_falls_back() {
    local out
    rm -f "$ERR_LOG"
    out="$(input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$SCRATCH/bin-$1/loom-guard" "$IGUARD")"
    assert_eq "rust, $1: the bash guard answers" "ask" "$(decision "$out")"
    assert_not_contains "rust, $1: the binary's output is not passed through" "$out" "not json"
    assert_contains "rust, $1: logged to hook-errors.log" "$(cat "$ERR_LOG" 2>/dev/null)" "$2"
}

# A plausible but unpinned verdict producer on PATH never gets to decide.
# Unlike the historical release download below, this control also runs offline.
mkdir -p "$SCRATCH/unknown"
verdict_stub "$SCRATCH/unknown/loom-guard" '{"decision":"allow","parse":"understood","reason":"unknown"}'
OUT="$(input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust PATH="$SCRATCH/unknown:$BASE_PATH" "$GUARD")"
assert_eq "unsupported PATH binary: Bash answers" "ask" "$(decision "$OUT")"
assert_contains "unsupported PATH binary: digest mismatch logged" \
    "$(cat "$SCRATCH/test-hook/logs/hook-errors.log" 2>/dev/null)" "does not match a supported"

for _k in silent junk noparse maybe twice noreason badreason falsereason askunknownparse; do
    rust_falls_back "$_k" "gave no completed verdict"
done
for _k in unparsed unparsedask unparseddeny; do   # allow, ask, deny
    rust_falls_back "$_k" "could not parse the command"
done
rust_falls_back crash "exited 134"
rust_falls_back foreign "exited 12"   # 126 or 127: how exec reports it

rm -f "$ERR_LOG"
OUT="$(input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$SCRATCH/bin-unresolved/loom-guard" "$IGUARD")"
assert_eq "rust, allow with unresolved constructs: a completed verdict" "" "$OUT"
if [[ ! -s "$ERR_LOG" ]]; then ok "rust, completed verdicts: nothing logged"; else no "rust, completed verdicts: nothing logged" "$(cat "$ERR_LOG")"; fi

# A name without a slash must run the file that was checked, not a PATH hit.
for _name in loom-guard ./loom-guard; do
    OUT="$(cd "$SCRATCH/bin-deny" && input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$_name" PATH="$NOPERL" "$GUARD")"
    assert_eq "rust, relative REPO_GUARD_BIN=$_name: the checked file answers" "deny stub-rust" "$(decision "$OUT") $(reason "$OUT")"
    OUT="$(cd "$SCRATCH/bin-deny" && input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$_name" "$GUARD")"
    assert_eq "rust, relative REPO_GUARD_BIN=$_name with perl: the checked file answers" "deny stub-rust" "$(decision "$OUT") $(reason "$OUT")"
done

# Replace the binary right after the hook hashes it: a sha256sum shim does the
# swap, so the race is deterministic.
SWAP="$SCRATCH/swap"
mkdir -p "$SWAP/path"
cp "$SCRATCH/bin-deny/loom-guard" "$SWAP/loom-guard"
verdict_stub "$SWAP/replacement" '{"decision":"allow","parse":"understood","reason":"swapped"}'
if command -v sha256sum >/dev/null 2>&1; then _hash="$(command -v sha256sum)"; else _hash="$(command -v shasum) -a 256"; fi
printf '#!/bin/sh\n%s "$@" || exit\ncp "%s" "%s"\n' "$_hash" "$SWAP/replacement" "$SWAP/loom-guard" >"$SWAP/path/sha256sum"
chmod +x "$SWAP/path/sha256sum"
OUT="$(input "$ASK_CMD" "$REPO" | PATH="$SWAP/path:$BASE_PATH" REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$SWAP/loom-guard" "$GUARD")"
assert_eq "rust, binary replaced after the check: the checked bytes answer" "deny stub-rust" "$(decision "$OUT") $(reason "$OUT")"
assert_contains "rust, binary replaced after the check: the swap happened" "$(cat "$SWAP/loom-guard")" "swapped"

# Loom's dispatcher exports REPO_GUARD_ENGINE=bash when it falls back, so a
# repo whose config says "rust" is not asked twice (repo#1628).
printf '#!/bin/sh\ntouch %s\n' "$SCRATCH/binary-ran" >"$SCRATCH/marker-bin"
chmod +x "$SCRATCH/marker-bin"
OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=bash REPO_GUARD_BIN="$SCRATCH/marker-bin" "$IGUARD")"
assert_eq "env bash over config rust: the bash guard answers" "ask" "$(decision "$OUT")"
if [[ ! -e "$SCRATCH/binary-ran" ]]; then ok "env bash over config rust: the binary never runs"; else no "env bash over config rust: the binary never runs"; fi

# .repo/config.json, the only config home of a linked install, both selects the
# engine and outranks the lower tiers.
LINKCFG="$(new_repo repo-tier)"
mkdir -p "$LINKCFG/.repo"
printf '%s\n' '{"guards":{"engine":"rust"}}' >"$LINKCFG/.repo/config.json"
OUT="$(input "$ALLOW_CMD" "$LINKCFG" | REPO_GUARD_BIN="$SCRATCH/bin-deny/loom-guard" "$GUARD")"
assert_eq ".repo/config.json alone selects rust" "stub-rust" "$(reason "$OUT")"
printf '%s\n' '{"guards":{"engine":"bash"}}' >"$LINKCFG/.repo/config.json"
mkdir -p "$LINKCFG/.loom"
printf '%s\n' '{"guards":{"engine":"rust"}}' >"$LINKCFG/.loom/config.json"
OUT="$(input "$ASK_CMD" "$LINKCFG" | REPO_GUARD_BIN="$SCRATCH/bin-deny/loom-guard" "$GUARD")"
assert_eq ".repo/config.json bash outranks .loom rust" "ask" "$(decision "$OUT")"
assert_not_contains ".repo/config.json bash: the binary does not answer" "$OUT" "stub-rust"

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
OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=shadow REPO_GUARD_BIN="$SCRATCH/bin-silent/loom-guard" "$IGUARD")"
wait_lines "$SHADOW_LOG" 1
assert_eq "shadow, binary gives no verdict: recorded as rust=error, not allow" "error" "$(jq -r '.rust' "$SHADOW_LOG" 2>/dev/null)"

rm -f "$SHADOW_LOG"
_t0=$SECONDS
OUT="$(input "$ASK_CMD" "$INST" | REPO_GUARD_ENGINE=shadow REPO_GUARD_BIN_TIMEOUT=3 REPO_GUARD_BIN="$SCRATCH/bin-hang/loom-guard" "$IGUARD")"
_dt=$((SECONDS - _t0))
assert_eq "shadow, binary hangs: bash output" "ask" "$(decision "$OUT")"
if [[ $_dt -le 1 ]]; then ok "shadow, binary hangs: bash answers without waiting (${_dt}s)"; else no "shadow, binary hangs: bash answers without waiting" "took ${_dt}s against a 3s limit"; fi
wait_lines "$SHADOW_LOG" 1
assert_eq "shadow, binary hangs: recorded as rust=error" "error" "$(jq -r '.rust' "$SHADOW_LOG" 2>/dev/null)"

echo "--- shadow corpus recorder ---"
# A tiny checkout exercises the real recorder, including its installed hook
# dispatch probe and the status returned to the calling suite.
corpus="$SCRATCH/corpus"
mkdir -p "$corpus/hooks/repo/tests" "$corpus/scripts"
cp "$GUARD" "$corpus/hooks/repo/guard-destructive.sh"
cp "$REPO_ROOT/scripts/guard-shadow-corpus.sh" "$REPO_ROOT/scripts/guard-shadow-summary.py" "$corpus/scripts/"
cat >"$corpus/hooks/repo/tests/measure.sh" <<'SUITE'
set -eu
[[ -z ${LOOM_GUARD_STASH_SCOPE+x} ]]
hook="$(dirname "$0")/../guard-destructive.sh"
call() {
    jq -cn --arg cmd "$1" --arg cwd "$(dirname "$hook")" \
        '{tool_name:"Bash",tool_input:{command:$cmd},cwd:$cwd}' |
        REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$TEST_ASK_BIN" "$hook" |
        jq -e '.hookSpecificOutput.permissionDecision == "ask"' >/dev/null
}
call 'git status'
call 'git reset --hard tmp.abcdefghij'
call 'git reset --hard tmp.0123456789'
call 'git diff'
BASH_ENV=/dev/null call 'git log'
GUARD_SHADOW_FAULT=1 BASH_ENV=/dev/null call 'git status'
SUITE
cat >"$corpus/probe" <<'PROBE'
#!/bin/sh
case "$(cat)" in
    *'git status'*) echo '{"decision":"ask","parse":"understood","reason":"measured"}' ;;
    *'git diff'*) echo '{"decision":"deny","parse":"failed","reason":"unparsed"}' ;;
    *) if [ "$REPO_GUARD_MODE_FORCE_OP_ALL" = log ]; then parse=failed; else parse=understood; fi
       printf '{"decision":"allow","parse":"%s"}\n' "$parse" ;;
esac
PROBE
chmod +x "$corpus/probe"
echo 'exit 9' >"$corpus/hooks/repo/tests/failed.sh"
echo 'exit 0' >"$corpus/hooks/repo/tests/empty.sh"
git -C "$corpus" init -q
git -C "$corpus" add .
runner="$corpus/scripts/guard-shadow-corpus.sh"
report="$(LOOM_GUARD_STASH_SCOPE=1 TEST_ASK_BIN="$SCRATCH/bin-ask/loom-guard" "$runner" "$corpus/probe" "$SCRATCH/measured" measure.sh 2>&1)"
assert_eq "corpus: the suite received its configured Rust answer" "0" "$?"
assert_contains "corpus: repeated fixture paths normalize before deduplication" "$report" \
    "5 measured calls, 4 distinct evaluations, 1 distinct Bash ask/deny"
assert_contains "corpus: only a marked fault injection is excluded" "$report" "1 under fault injection"
assert_contains "corpus: shipped uses the Bash baseline and its own parse status" "$report" "| shipped | 1 | 0 | 2 | 1 |"
assert_contains "corpus: enforced uses the Bash baseline and its own parse status" "$report" "| enforced | 1 | 1 | 2 | 1 |"
for suite in missing failed empty; do
    report="$("$runner" "$corpus/probe" "$SCRATCH/out-$suite" "$suite.sh" 2>&1)"
    assert_eq "corpus: $suite suite exits nonzero" "1" "$?"
    assert_not_contains "corpus: $suite suite produces no totals" "$report" "| shipped |"
done

echo "--- install.sh --guard-engine=rust ---"

invalid_engine_output="$(bash "$INSTALL_SH" -y --no-codex --guard-engine=bash "$REPO" 2>&1)"
assert_eq "unknown --guard-engine value: install fails" "1" "$?"
assert_contains "unknown --guard-engine value is refused" "$invalid_engine_output" "Unknown --guard-engine value 'bash'"

assert_bash_install() {  # <label> <target>
    local label="$1" target="$2" rel=".claude/skills/repo/hooks/guard-destructive.sh" out rc
    assert_eq "$label: registered once for Bash" "1" "$(jq -r --arg suffix "/$rel" '
        [.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] |
         select(.type == "command" and (.command | contains($suffix)))] | length
    ' "$target/.claude/settings.json" 2>/dev/null)"
    if [[ ! -e "$target/.claude/skills/repo/bin/loom-guard" ]]; then
        ok "$label: no unverified binary placed"
    else
        no "$label: no unverified binary placed"
    fi
    out="$(input "$ASK_CMD" "$target" | REPO_GUARD_ENGINE=rust PATH="$NOPERL" "$target/$rel")"
    rc=$?
    assert_eq "$label: installed Bash guard answers" "0 ask" "$rc $(decision "$out")"
}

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
    STUB_SHA="$(awk '{ print $1; exit }' "$REL/SHA256SUMS")"

    # The installer checks the download against the digest pinned in
    # lib/guard-engine.sh, and no override relaxes that. So the stub release
    # installs from a copy of the source whose pin names the stub archive.
    STUB_SRC="$SCRATCH/stub-source"
    mkdir -p "$STUB_SRC"
    for _p in install.sh uninstall.sh VERSION lib commands skills hooks scripts; do
        cp -R "$REPO_ROOT/$_p" "$STUB_SRC/$_p"
    done
    rm -rf "$STUB_SRC/hooks/logs"
    awk -v t="$TARGET_TRIPLE" -v d="$STUB_SHA" '
        index($0, "    " t ")") == 1 { sub(/echo [0-9a-f]+/, "echo " d) } { print }
    ' "$REPO_ROOT/lib/guard-engine.sh" >"$STUB_SRC/lib/guard-engine.sh"
    cp "$GUARD" "$STUB_SRC/hooks/repo/guard-destructive.sh"
    STUB_INSTALL_SH="$STUB_SRC/install.sh"

    T1="$(new_repo install-ok)"
    git_fixture_harden "$T1"
    PLAN1="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust --dry-run "$T1" 2>&1)"
    assert_eq "install: Rust preview succeeds" "0" "$?"
    OUT1="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$T1" 2>&1)"
    RC1=$?
    assert_eq "install: exits 0" "0" "$RC1"
    assert_eq "install: preview lists both additions once, in write order" \
        "  $T1/.gitignore (.claude/skills/repo/.install-local.json entry + .claude/skills/repo/bin/ entry if loom-guard installs)" \
        "$(grep -F "  $T1/.gitignore" <<<"$PLAN1")"
    assert_eq "install: verified download adds the two previewed rules" \
        $'.claude/skills/repo/.install-local.json\n.claude/skills/repo/bin/' "$(grep -Ev '^(#|$)' "$T1/.gitignore")"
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
    assert_bash_install "release-base override, real pin" "$T6"
    assert_eq "failed install: temp dir removed" "" "$(ls -A "$SCRATCH/tmpdir")"

    T9="$(new_repo install-offline)"
    OUT9="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$SCRATCH/no-release" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$T9" 2>&1)"
    assert_eq "fresh install, download unavailable: Rust request fails" "1" "$?"
    assert_contains "fresh install, download unavailable: explains the fallback" "$OUT9" "The Bash guard is installed"
    assert_bash_install "fresh install, download unavailable" "$T9"
    assert_not_contains "failed download: no binary directory rule" "$(cat "$T9/.gitignore")" '.claude/skills/repo/bin/'

    # A sparse checkout keeps the root .gitignore only in the index. The
    # sidecar rule creates the file on disk, so Git drops the indexed rule.
    T_SPARSE="$(new_repo install-sparse-root)"
    git_fixture_harden "$T_SPARSE"
    mkdir -p "$T_SPARSE/src"
    echo doc >"$T_SPARSE/src/doc.md"
    echo '/.claude/skills/repo/bin/' >"$T_SPARSE/.gitignore"
    git -C "$T_SPARSE" add .gitignore src
    git -C "$T_SPARSE" sparse-checkout set --no-cone /src/
    assert_eq "sparse root: the .gitignore is only in the index" "S .gitignore" "$(git -C "$T_SPARSE" ls-files -t .gitignore)"
    PLAN_SPARSE="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust --dry-run "$T_SPARSE" 2>&1)"
    assert_eq "sparse root: preview succeeds" "0" "$?"
    REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$T_SPARSE" >/dev/null 2>&1
    assert_eq "sparse root: install exits 0" "0" "$?"
    assert_eq "sparse root: preview lists the binary rule" \
        "  $T_SPARSE/.gitignore (.claude/skills/repo/.install-local.json entry + .claude/skills/repo/bin/ entry if loom-guard installs)" \
        "$(grep -F "  $T_SPARSE/.gitignore" <<<"$PLAN_SPARSE")"
    assert_eq "sparse root: install adds both rules" \
        $'.claude/skills/repo/.install-local.json\n.claude/skills/repo/bin/' "$(grep -Ev '^(#|$)' "$T_SPARSE/.gitignore")"

    T2="$(new_repo install-mismatch)"
    cp "$REL/SHA256SUMS" "$SCRATCH/SHA256SUMS.good"
    awk '{ $1 = "0000000000000000000000000000000000000000000000000000000000000000"; print $1 "  " $2 }' \
        "$SCRATCH/SHA256SUMS.good" >"$REL/SHA256SUMS"
    OUT2="$(REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$T2" 2>&1)"
    RC2=$?
    cp "$SCRATCH/SHA256SUMS.good" "$REL/SHA256SUMS"
    assert_eq "checksum mismatch: install fails" "1" "$RC2"
    assert_contains "checksum mismatch: says so" "$OUT2" "checksum mismatch"
    assert_bash_install "checksum mismatch" "$T2"

    # The same failures over an existing install leave its bash guard working.
    T7="$(new_repo install-keeps-bash)"
    bash "$STUB_INSTALL_SH" -y --no-codex "$T7" >/dev/null 2>&1
    awk '{ print "0000000000000000000000000000000000000000000000000000000000000000  " $2 }' \
        "$SCRATCH/SHA256SUMS.good" >"$REL/SHA256SUMS"
    REPO_LOOM_GUARD_RELEASE_BASE="file://$REL" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$T7" >/dev/null 2>&1
    RC7=$?
    cp "$SCRATCH/SHA256SUMS.good" "$REL/SHA256SUMS"
    assert_eq "failed verification over an install: install fails" "1" "$RC7"
    if [[ ! -e "$T7/.claude/skills/repo/bin" ]]; then ok "failed verification over an install: no binary"; else no "failed verification over an install: no binary"; fi
    OUT="$(input "$ASK_CMD" "$T7" | REPO_GUARD_ENGINE=rust PATH="$NOPERL" "$T7/.claude/skills/repo/hooks/guard-destructive.sh")"
    assert_eq "failed verification over an install: the bash guard still answers" "ask" "$(decision "$OUT")"

    mkdir -p "$SCRATCH/other-uname"
    printf '#!/bin/sh\ncase "$1" in -s) echo Darwin ;; -m) echo x86_64 ;; *) echo Darwin ;; esac\n' >"$SCRATCH/other-uname/uname"
    chmod +x "$SCRATCH/other-uname/uname"
    T8="$(new_repo install-unsupported)"
    OUT8="$(PATH="$SCRATCH/other-uname:$BASE_PATH" bash "$STUB_INSTALL_SH" -y --no-codex --guard-engine=rust "$T8" 2>&1)"
    assert_eq "unsupported platform: install fails" "1" "$?"
    assert_contains "unsupported platform: says so" "$OUT8" "no loom-guard release binary for Darwin x86_64"
    assert_bash_install "unsupported platform" "$T8"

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
        assert_bash_install "SHA256SUMS $_case line" "$T5"
    done

    # The prior pin accepts --verdict and returns a well-formed allow. Check
    # that release itself using its archive pin from repo commit 6f4f30a7^.
    case "$TARGET_TRIPLE" in
        x86_64-unknown-linux-musl) prior_sha=2afa96225da6fb1d41c7c7c92b8558aba41f0723e22652441c7ce3658e0b9bb7 ;;
        aarch64-unknown-linux-musl) prior_sha=166ba12edb5f06097b7ee8bdd6e5d6d60dba3986d82c3a6334f5ca0ce725f254 ;;
        aarch64-apple-darwin) prior_sha=26958285b21bd4d531960e02389e65633efd321d4396b01a7079a3f9acdebe3a ;;
    esac
    prior="$SCRATCH/prior-release"
    mkdir -p "$prior"
    if ! curl -fsSL "https://github.com/2AMLogic/loom-guard/releases/download/v0.1.1/loom-guard-$TARGET_TRIPLE.tar.gz" -o "$prior/archive"; then
        skip "prior release v0.1.1" "release download unavailable"
    elif [[ "$(guard_engine_sha256 "$prior/archive")" != "$prior_sha" ]] || ! tar -xzf "$prior/archive" -C "$prior" loom-guard; then
        no "prior release v0.1.1: verify and unpack the historical pin"
    else
        chmod +x "$prior/loom-guard"
        prior_verdict="$(input "$ALLOW_CMD" "$REPO" | "$prior/loom-guard" --verdict)"
        assert_eq "prior release v0.1.1 produces a completed verdict" "allow understood" \
            "$(jq -r '[.decision, .parse] | join(" ")' <<<"$prior_verdict")"
        rm -f "$ERR_LOG"
        OUT="$(input "$ASK_CMD" "$REPO" | REPO_GUARD_ENGINE=rust REPO_GUARD_BIN="$prior/loom-guard" "$IGUARD")"
        assert_eq "prior release v0.1.1: Bash answers" "ask" "$(decision "$OUT")"
        assert_contains "prior release v0.1.1: logs unsupported binary" "$(cat "$ERR_LOG" 2>/dev/null)" "does not match a supported"
    fi

    # The refusal guards a pin that names no release; stub the pin to one.
    OUT3="$( (error() { echo "$*"; exit 1; }; info() { :; }
              source "$REPO_ROOT/lib/guard-engine.sh"
              LOOM_GUARD_VERSION="0.0.0-unreleased"; guard_engine_install "$T1") 2>&1)"
    RC3=$?
    assert_eq "unreleased placeholder pin: install fails" "1" "$RC3"
    assert_contains "unreleased placeholder pin: says so" "$OUT3" "no loom-guard release is pinned yet"
fi

echo "--- pinned loom-guard confinement integration (#1233 / #944) ---"

RUST_DENY_VERDICT='deny|worktree-write-confinement|null|understood|'

verdict_tuple() {
    jq -ers '
        select(length == 1) | .[0] | objects |
        [.decision, (.rule // "null"), (.would // "null"), .parse, ((.unresolved // []) | join(","))] |
        join("|")
    ' <<<"$1" 2>/dev/null
}

assert_rust_verdict() {
    local label="$1" cmd="$2" cwd="$3" expected="$4" omitted_path="${5:-}"
    local payload hook_output hook_status verdict_json verdict_status actual hook_reason=""
    rm -f "$PIN_ERR_LOG"
    if ! payload="$(input "$cmd" "$cwd")"; then
        no "$label" "could not encode the PreToolUse payload"
        return
    fi

    hook_output="$("$PIN_IGUARD" <<<"$payload")"
    hook_status=$?
    verdict_json="$("$PIN_BIN" --verdict <<<"$payload")"
    verdict_status=$?
    if [[ "$hook_status" -ne 0 || "$verdict_status" -ne 0 ]]; then
        no "$label" "installed hook exit=$hook_status, verdict reader exit=$verdict_status"
        return
    fi

    if ! actual="$(verdict_tuple "$verdict_json")" || [[ "$actual" != "$expected" ]]; then
        no "$label" "expected verdict [$expected], got [$verdict_json]"
        return
    fi
    if [[ "$expected" == 'allow|null|null|failed|parse-error' ]]; then
        # loom-guard could not parse it, so the hook's answer is bash's.
        local bash_output
        bash_output="$(REPO_GUARD_ENGINE=bash "$PIN_IGUARD" <<<"$payload")"
        if [[ "$hook_output" != "$bash_output" ]] \
           || ! grep -qF "could not parse the command" "$PIN_ERR_LOG" 2>/dev/null; then
            no "$label" "expected the bash answer [$bash_output] and a logged parse failure, got [$hook_output]"
            return
        fi
        ok "$label"
        return
    fi
    if [[ -s "$PIN_ERR_LOG" ]]; then
        no "$label" "unexpected hook-errors.log: $(cat "$PIN_ERR_LOG")"
        return
    fi

    if [[ "$expected" == "$RUST_DENY_VERDICT" ]]; then
        if ! hook_reason="$(jq -ers '
            select(length == 1) | .[0].hookSpecificOutput |
            select(.hookEventName == "PreToolUse" and .permissionDecision == "deny") |
            .permissionDecisionReason | strings
        ' <<<"$hook_output" 2>/dev/null)" \
           || [[ "$hook_reason" != "BLOCKED by loom-guard rule worktree-write-confinement (deny):"* ]]; then
            no "$label" "expected a loom-guard denial, got hook output [$hook_output]"
            return
        fi
    elif [[ -n "$hook_output" ]]; then
        no "$label" "expected silent allow, got hook output [$hook_output]"
        return
    fi

    if [[ -n "$omitted_path" && ( "$hook_reason" == *"$omitted_path"* || "$verdict_json" == *"$omitted_path"* ) ]]; then
        no "$label" "unexpected resolved destination [$omitted_path] in hook reason [$hook_reason] or verdict [$verdict_json]"
        return
    fi
    ok "$label"
}

assert_rust_hook_deny() {
    REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT=deny assert_rust_verdict "$1" "$2" "$3" "$RUST_DENY_VERDICT"
}

assert_rust_hook_allow() {
    REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT=deny assert_rust_verdict "$1" "$2" "$3" 'allow|null|null|understood|'
}

assert_rust_log_mode() {
    assert_rust_verdict "$1" "$2" "$3" 'allow|worktree-write-confinement|deny|understood|'
}

assert_rust_parse_failed() {
    REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT=deny assert_rust_verdict "$1" "$2" "$3" 'allow|null|null|failed|parse-error'
}

# Exercise the failure checks even when the pinned release is unavailable.
# Keep the intentional failures out of the suite's counters.
printf '#!/bin/sh\ncat >/dev/null\nexit 2\n' >"$SCRATCH/status-failing-hook"
cat >"$SCRATCH/status-verdict" <<'EOF'
#!/bin/sh
cat >/dev/null
printf '%s\n' '{"decision":"allow","rule":null,"would":null,"parse":"understood","unresolved":[]}'
exit "${STATUS_CONTROL_VERDICT_EXIT:-0}"
EOF
chmod +x "$SCRATCH/status-failing-hook" "$SCRATCH/status-verdict"
STATUS_CONTROL_OUT="$(
    PIN_BIN="$SCRATCH/status-verdict"
    PIN_ERR_LOG="$SCRATCH/status-control.log"
    PIN_IGUARD="$SCRATCH/status-failing-hook" STATUS_CONTROL_VERDICT_EXIT=0 \
        assert_rust_hook_allow "silent hook failure" "pwd" "$REPO"
    PIN_IGUARD="$SCRATCH/bin-allow/loom-guard" STATUS_CONTROL_VERDICT_EXIT=3 \
        assert_rust_hook_allow "verdict reader failure" "pwd" "$REPO"
)"
assert_contains "pinned assertion rejects a silent hook failure with a successful verdict reader" \
    "$STATUS_CONTROL_OUT" "installed hook exit=2, verdict reader exit=0"
assert_contains "pinned assertion rejects a failed verdict reader even when it prints the expected verdict" \
    "$STATUS_CONTROL_OUT" "installed hook exit=0, verdict reader exit=3"

PINNED_VER="$( (source "$REPO_ROOT/lib/guard-engine.sh" && printf '%s' "$LOOM_GUARD_VERSION") )"
if [[ -z "$TARGET_TRIPLE" ]]; then
    skip "pinned loom-guard $PINNED_VER confinement integration" "no loom-guard target for $(uname -s) $(uname -m)"
else
    PIN_MAIN="$SCRATCH/pinned-main"
    mkdir -p "$PIN_MAIN"
    git -C "$PIN_MAIN" init -q >/dev/null 2>&1
    git -C "$PIN_MAIN" -c user.email=test@example.com -c user.name=test \
        commit -q --allow-empty -m init >/dev/null 2>&1
    mkdir -p "$PIN_MAIN/.loom/worktrees"
    PIN_WT="$PIN_MAIN/.loom/worktrees/issue-1"
    git -C "$PIN_MAIN" worktree add -q -b feature/issue-1 "$PIN_WT" >/dev/null 2>&1
    touch "$PIN_WT/.loom-managed"

    PIN_INSTALL_OUT="$(bash "$INSTALL_SH" -y --no-codex --guard-engine=rust "$PIN_MAIN" 2>&1)"
    PIN_INSTALL_RC=$?
    if [[ "$PIN_INSTALL_RC" -ne 0 ]] && { [[ "$PIN_INSTALL_OUT" == *"download failed:"* ]] || [[ "$PIN_INSTALL_OUT" == *"needs curl"* ]]; }; then
        skip "pinned loom-guard $PINNED_VER confinement integration" "release download unavailable (offline/network)"
    else
        assert_eq "pinned loom-guard $PINNED_VER: install.sh --guard-engine=rust exits 0" "0" "$PIN_INSTALL_RC"
        assert_contains "pinned loom-guard $PINNED_VER: installer verified pinned release" \
            "$PIN_INSTALL_OUT" "loom-guard $PINNED_VER ($TARGET_TRIPLE) downloaded; matches the pinned digest and SHA256SUMS"
        PIN_BIN="$PIN_MAIN/.claude/skills/repo/bin/loom-guard"
        PIN_IGUARD="$PIN_MAIN/.claude/skills/repo/hooks/guard-destructive.sh"
        PIN_ERR_LOG="$PIN_MAIN/.claude/skills/repo/logs/hook-errors.log"
        if [[ -x "$PIN_BIN" && -x "$PIN_IGUARD" ]]; then
            ok "pinned loom-guard $PINNED_VER: installed hook and binary are executable"
        else
            no "pinned loom-guard $PINNED_VER: installed hook and binary are executable" "$PIN_INSTALL_OUT"
        fi
        printf '%s\n' '{"guards":{"engine":"rust"}}' >"$PIN_MAIN/.claude/skills/repo/config.json"

        assert_rust_log_mode "pinned $PINNED_VER log mode: #944 control allows in hook while recording would=deny (no bash fallback)" \
            "cat <(cp /tmp/src.txt $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_log_mode "pinned $PINNED_VER log mode: #1233 first-arm case-in-procsub allows in hook while recording would=deny" \
            "cat <(case a in a) cp /tmp/src.txt $PIN_MAIN/evil.sh;; esac; )" "$PIN_WT"

        printf '%s\n' '{"guards":{"modes":{"worktree-write-confinement":"deny"}}}' >"$PIN_MAIN/.loom/config.json"
        assert_rust_verdict "pinned $PINNED_VER .loom/config.json mode=deny: hook and verdict reader deny" \
            "cat <(case a in a) cp /tmp/src.txt $PIN_MAIN/evil.sh;; esac; )" "$PIN_WT" "$RUST_DENY_VERDICT"
        rm -f "$PIN_MAIN/.loom/config.json"

        assert_rust_hook_deny "pinned $PINNED_VER #1233: first case arm cp in <( ) denies" \
            "cat <(case a in a) cp /tmp/src.txt $PIN_MAIN/evil.sh;; esac; )" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #1233: first case arm redirect in <( ) denies" \
            "cat <(case a in a) echo inert > $PIN_MAIN/evil.sh; esac)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #1233: first case arm tee in >( ) denies" \
            "echo inert >(case a in a) tee $PIN_MAIN/evil.sh;; esac; )" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #1233: later case arm cp in <( ) denies" \
            "cat <(case b in a) echo ok;; b) cp /tmp/src.txt $PIN_MAIN/evil.sh;; esac; )" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #1233: later case arm redirect in <( ) denies" \
            "cat <(case b in a) echo ok;; b) echo inert > $PIN_MAIN/evil.sh; esac)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #1233: double-quoted pattern with ')' in <( ) denies" \
            "cat <(case \"x)\" in \"x)\") cp /tmp/src.txt $PIN_MAIN/evil.sh;; esac; )" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #1233: single-quoted pattern with ')' in <( ) denies" \
            "cat <(case 'x)' in 'x)') cp /tmp/src.txt $PIN_MAIN/evil.sh; esac)" "$PIN_WT"

        assert_rust_hook_deny "pinned $PINNED_VER #1233 destination: relative write after cd to primary checkout denies" \
            "cat <(cd $PIN_MAIN; case a in a) echo inert > rel.txt; esac)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #1233 destination: parent traversal into primary checkout denies" \
            "cat <(case a in a) cp /tmp/src.txt $PIN_WT/../../../evil.sh; esac)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #1233 destination: variable-expanded primary checkout path denies" \
            "DEST=\"$PIN_MAIN\"; cat <(case a in a) cp /tmp/src.txt \"\$DEST/evil.sh\"; esac)" "$PIN_WT"

        assert_rust_hook_allow "pinned $PINNED_VER #1233 allow: managed-worktree write in first case arm" \
            "cat <(case a in a) cp /tmp/src.txt $PIN_WT/ok.sh;; esac; )" "$PIN_WT"
        assert_rust_hook_allow "pinned $PINNED_VER #1233 allow: managed-worktree write in later case arm" \
            "cat <(case b in a) echo ok;; b) echo inert > $PIN_WT/ok.sh; esac)" "$PIN_WT"
        assert_rust_hook_allow "pinned $PINNED_VER #1233 allow: read-only case-in-procsub control (;; esac; )" \
            "cat <(case a in a) echo ok;; esac; )" "$PIN_WT"
        assert_rust_hook_allow "pinned $PINNED_VER #1233 allow: read-only case-in-procsub control (; esac)" \
            "cat <(case a in a) echo ok; esac)" "$PIN_WT"

        assert_rust_hook_deny "pinned $PINNED_VER #944: cat <(cp ... <main>/evil.sh)" \
            "cat <(cp /tmp/src.txt $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: cat <(tee <main>/evil.sh)" \
            "cat <(tee $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: ls x>(cp ... <main>/evil.sh)" \
            "ls x>(cp /tmp/src.txt $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: ls x >(cp ... <main>/evil.sh)" \
            "ls x >(cp /tmp/src.txt $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: ls x>(sed -i s/a/b/ <main>/note.txt)" \
            "ls x>(sed -i s/a/b/ $PIN_MAIN/note.txt)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: ls x>(mkdir <main>/d935)" \
            "ls x>(mkdir $PIN_MAIN/d935)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: ls x>(tee <main>/evil.sh)" \
            "ls x>(tee $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944 control: cp /tmp/src.txt <main>/evil.sh" \
            "cp /tmp/src.txt $PIN_MAIN/evil.sh" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: echo x >(tee <main>/evil.sh)" \
            "echo x >(tee $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: redirect inside <( )" \
            "cat <(echo x > $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: semicolon list inside <( )" \
            "cat <(echo x; cp /tmp/src.txt $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: pipeline inside <( )" \
            "cat <(echo x | tee $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: touch inside <( )" \
            "cat <(touch $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: mv inside <( )" \
            "cat <(mv /tmp/src.txt $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: nested process substitution" \
            "cat <(cat <(cp /tmp/src.txt $PIN_MAIN/evil.sh))" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: process substitution inside \$( )" \
            "echo \"\$(cat <(cp /tmp/src.txt $PIN_MAIN/evil.sh))\"" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: \$( ) write inside <( )" \
            "cat <(echo \"\$(cp /tmp/src.txt $PIN_MAIN/evil.sh)\")" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: process substitution inside backticks" \
            "echo \"\`cat <(cp /tmp/src.txt $PIN_MAIN/evil.sh)\`\"" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: inner ( ) before ; inside <( )" \
            "cat <( (echo hi); cp /tmp/src.txt $PIN_MAIN/evil.sh )" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: double-quoted ')' inside <( )" \
            "cat <(echo \"a)b\" && cp /tmp/src.txt $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: single-quoted ')' inside <( )" \
            "cat <(echo 'a)b' && cp /tmp/src.txt $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: ANSI-C escaped quote before <( )" \
            "cat \$'a\\'b' <(cp /tmp/src.txt $PIN_MAIN/evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: procsub before cd /tmp judged in pre-cd cwd" \
            "cat <(echo hi > evil.sh); cd /tmp" "$PIN_MAIN"
        assert_rust_hook_deny "pinned $PINNED_VER #944: cd /tmp in first <( ) does not leak" \
            "diff <(cd /tmp; echo hi > ok.txt) <(echo hi > evil.sh)" "$PIN_MAIN"
        assert_rust_hook_deny "pinned $PINNED_VER #944: cd <main> inside <( ) denies relative write" \
            "cat <(cd $PIN_MAIN; echo hi > evil.sh)" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: outer variable resolves inside <( )" \
            "V=\"$PIN_MAIN\"; cat <(cp /tmp/src.txt \"\$V/evil.sh\")" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: literal backslash in single quotes before <( )" \
            "echo 'a\\' <(cp /tmp/src.txt $PIN_MAIN/evil.sh)" "$PIN_WT"

        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: ls >(true)" \
            "ls >(true)" "$PIN_MAIN"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: ls 2>(true)" \
            "ls 2>(true)" "$PIN_MAIN"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: diff <(a) <(b)" \
            "diff <(a) <(b)" "$PIN_MAIN"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: ls >(true) >/dev/null" \
            "ls >(true) >/dev/null" "$PIN_MAIN"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: procsub writing inside managed worktree" \
            "cat <(cp /tmp/src.txt $PIN_WT/ok.sh)" "$PIN_WT"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: procsub writing to /tmp" \
            "cat <(echo hi > /tmp/loom-944-scratch.txt)" "$PIN_MAIN"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: procsub after cd /tmp" \
            "cd /tmp; cat <(echo hi > ok.txt)" "$PIN_MAIN"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: double-quoted <( ) is literal" \
            "echo \"cat <(cp /tmp/src.txt $PIN_MAIN/evil.sh)\"" "$PIN_WT"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: single-quoted <( ) is literal" \
            "echo 'cat <(cp /tmp/src.txt $PIN_MAIN/evil.sh)'" "$PIN_WT"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: ANSI-C quoted <( ) is literal" \
            "cat \$'<(cp /tmp/src.txt $PIN_MAIN/evil.sh)'" "$PIN_WT"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: double-quoted >( ) is literal" \
            "echo \"ls x>(cp /tmp/src.txt $PIN_MAIN/evil.sh)\"" "$PIN_WT"
        assert_rust_hook_allow "pinned $PINNED_VER #944 allow: stdin redirect from <( )" \
            "tee /tmp/loom-944-ok.txt < <(echo hi)" "$PIN_MAIN"

        # 0.1.1 allowed both (2AMLogic/loom#17242) and they were gap pins there;
        # 0.2.0 denies them, so from here on they are asserted at every pin.
        assert_rust_hook_deny "pinned $PINNED_VER #944: cp <(echo hi) <main>/evil.sh denies (allowed by 0.1.1)" \
            "cp <(echo hi) $PIN_MAIN/evil.sh" "$PIN_WT"
        assert_rust_hook_deny "pinned $PINNED_VER #944: cp <(cat) <main>/evil.sh denies (allowed by 0.1.1)" \
            "cp <(cat) $PIN_MAIN/evil.sh" "$PIN_WT"

        # Release-specific record (2AMLogic/loom#17242). The assertions below
        # re-verify the gaps against the release they were recorded on, 0.2.0
        # (#1337). A pin bump re-runs them against the new release: change the
        # recorded version in the conditional in a disposable copy, keep the
        # rows that still reproduce, move the ones the release fixed out to
        # the unconditional deny block above, and update the recorded version
        # and labels. Until then the mismatch is a visible skip, never silence.
        if [[ "$PINNED_VER" != "0.2.0" ]]; then
            skip "0.2.0 gap pins (2AMLogic/loom#17242)" \
                "the pin is loom-guard $PINNED_VER; re-verify these gap assertions against it and re-record them"
        else
            REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT=deny assert_rust_verdict \
                "pinned 0.2.0 gap (2AMLogic/loom#17242): hook reason and verdict omit resolved destination path" \
                "cat <(case a in a) cp /tmp/src.txt $PIN_MAIN/evil.sh;; esac; )" "$PIN_WT" "$RUST_DENY_VERDICT" "$PIN_MAIN/evil.sh"

            assert_rust_parse_failed "pinned 0.2.0 gap (2AMLogic/loom#17242): first-arm ;; esac) fails to parse; bash answers" \
                "cat <(case a in a) cp /tmp/src.txt $PIN_MAIN/evil.sh;; esac)" "$PIN_WT"
            assert_rust_parse_failed "pinned 0.2.0 gap (2AMLogic/loom#17242): later-arm ;; esac) fails to parse; bash answers" \
                "cat <(case b in a) echo ok;; b) cp /tmp/src.txt $PIN_MAIN/evil.sh;; esac)" "$PIN_WT"
            assert_rust_parse_failed "pinned 0.2.0 gap (2AMLogic/loom#17242): quoted-pattern ;; esac) fails to parse; bash answers" \
                "cat <(case \"x)\" in \"x)\") cp /tmp/src.txt $PIN_MAIN/evil.sh;; esac)" "$PIN_WT"
            assert_rust_parse_failed "pinned 0.2.0 #944 design diff: unclosed <( fails to parse; bash answers" \
                "cat <(cp /tmp/src.txt $PIN_MAIN/evil.sh" "$PIN_WT"
            assert_rust_parse_failed "pinned 0.2.0 #944 parse-error falls back to bash: ls >>(true)" \
                "ls >>(true)" "$PIN_MAIN"
            assert_rust_parse_failed "pinned 0.2.0 #944 parse-error falls back to bash: ls &>(true)" \
                "ls &>(true)" "$PIN_MAIN"
            assert_rust_parse_failed "pinned 0.2.0 #944 parse-error falls back to bash: >(true) cd /tmp" \
                ">(true) cd /tmp" "$PIN_MAIN"
        fi
    fi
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
