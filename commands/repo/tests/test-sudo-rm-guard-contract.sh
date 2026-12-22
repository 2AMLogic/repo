#!/usr/bin/env bash
# Test suite pinning commands/repo/sudo.md's guard note — both the DOCUMENTED
# claims and the guard BEHAVIOUR those claims describe (repo#249).
#
# Usage: ./commands/repo/tests/test-sudo-rm-guard-contract.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-scrub-contract.sh and
# test-skill-commands-table.sh: pure bash, no test framework, PASS/FAIL/SKIP/
# TOTAL counters and a summary block. `pnpm test` delegates to this file via
# hooks/repo/tests/run.sh.
#
# Read the guard note from sudo.md and the Bash fences from its reference.
# The hook must reject the complete transaction before any policy write, even in a
# repository without managed worktrees. The allowed control runs the same
# transaction against a scratch directory with an unprivileged sudo shim.
#
# Normalize whitespace in the note so prose checks survive reflow.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
SUDO_MD="$REPO_ROOT/commands/repo/sudo.md"
SUDO_REF="$REPO_ROOT/skills/repo/references/sudo-reference.md"
GUARD="$REPO_ROOT/hooks/repo/guard-destructive.sh"

# Every case here is unconditional — nothing in this suite is environment- or
# version-gated — so SKIP (defined below via the shared helpers) stays 0. The
# column is kept because run.sh's delegated-suite plumbing parses the shared
# `Skipped:` summary line when present.

for f in "$SUDO_MD" "$SUDO_REF" "$GUARD"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: required file not found at $f" >&2
        exit 1
    fi
done
if ! command -v jq >/dev/null 2>&1; then
    echo "FATAL: jq is required to run these tests" >&2
    exit 1
fi

# --- Ambient guard-env neutralization ---------------------------------------
# Same hazard as hooks/repo/tests/test-guard-destructive.sh's preamble (repo#134):
# a dispatched agent's shell exports LOOM_FORCE_SCOPE / LOOM_GUARD_DECISION_LOG
# (and friends) into every child process, which silently redefines what "default"
# means for the behaviour cases below — the ones that assert the guard's
# factory-default rmScope=repo posture. Neutralize BOTH the REPO_* name and its
# legacy LOOM_* alias before any case runs; cases that need a non-default value
# set it explicitly and locally via `env VAR=val` in guard_run.
for _guard_env_var in \
    REPO_GUARD_READONLY_FASTPATH LOOM_GUARD_READONLY_FASTPATH \
    REPO_GUARD_SQL LOOM_GUARD_SQL \
    REPO_GUARD_CLOUD LOOM_GUARD_CLOUD \
    REPO_GUARD_REVERSIBLE_GH LOOM_GUARD_REVERSIBLE_GH \
    REPO_GUARD_DECISION_LOG LOOM_GUARD_DECISION_LOG \
    REPO_GUARD_DECISION_LOG_FILE LOOM_GUARD_DECISION_LOG_FILE \
    REPO_RM_SCOPE LOOM_RM_SCOPE \
    REPO_FORCE_SCOPE LOOM_FORCE_SCOPE \
    REPO_DEFAULT_BRANCH LOOM_DEFAULT_BRANCH \
    LOOM_WORKTREE_ROOT; do
    unset "$_guard_env_var"
done
unset _guard_env_var

SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT

# ---------------------------------------------------------------------------
# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see lib/assert.sh (repo#307).
# ---------------------------------------------------------------------------

source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"
# Fixture hermeticity (repo#518): a Loom-dispatched session overrides
# core.hooksPath through GIT_CONFIG_* env pairs (loom-daemon's provenance
# hooks), which fixture repos inherit unless the override is scrubbed — see
# lib/git-fixture.sh.
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

assert_guard_defines() {  # <label> <ere>  -- grep the guard source file directly
    # Greps the FILE, not a `printf "$GUARD_SRC" | grep -q` pipeline: under
    # `set -o pipefail`, grep -q's early exit on a 5000-line haystack makes
    # printf die on SIGPIPE (141), so the pipeline reports failure even on a
    # match. That produced four bogus failures while developing this file.
    if grep -qE -- "$2" "$GUARD"; then
        ok "$1"
    else
        no "$1" "no match for /$2/ in hooks/repo/guard-destructive.sh"
    fi
}

# flatten <text> -> one line: leading blockquote markers stripped, lines folded,
# runs of whitespace squeezed to a single space. This is what makes every prose
# assertion below reflow-proof (see REFLOW-PROOFING in the header).
flatten() {
    printf '%s\n' "$1" \
        | sed -e 's/^[[:space:]]*>[[:space:]]\{0,1\}//' \
        | tr '\n' ' ' \
        | tr -s '[:space:]' ' '
}

# fence <regex on the fence's first line> -> that bash fence of the reference, as
# written (indented fences included). The behaviour sections drive the doc's
# real text, never a copy.
fence() {
    awk -v first="$1" '
        /^[[:space:]]*```bash[[:space:]]*$/ { inf = 1; buf = ""; next }
        /^[[:space:]]*```[[:space:]]*$/ { if (inf) { if (buf ~ first) { print buf; exit }; inf = 0 }; next }
        inf { buf = buf $0 "\n" }
    ' "$SUDO_REF"
}
F_HELPERS="$(fence '^ *# repo-sudo helpers ')"
F_TRANSACTION="$(fence '^ *# repo-sudo transaction ')"

# guard_run <cwd> <command> [ENV=VAL ...]
# Drives the REAL hook with a Claude Code PreToolUse payload and sets:
#   GUARD_DECISION  deny|ask|allow   (no output at all == allow)
#   GUARD_TAG       the rule tag from the guard's own decision log, or ""
# The decision log is the only place the tag is exposed (deny() logs it but does
# not put it in the JSON), so it is enabled per-invocation against a private
# scratch file — never the repo's default log path.
GUARD_DECISION=""
GUARD_TAG=""
guard_run() {
    local cwd="$1" cmd="$2"; shift 2
    local logf="$SCRATCH/decision.log"
    rm -f "$logf"
    local out
    out=$(jq -n --arg cmd "$cmd" --arg cwd "$cwd" \
            '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' \
          | env "$@" REPO_GUARD_DECISION_LOG=1 REPO_GUARD_DECISION_LOG_FILE="$logf" \
                bash "$GUARD" 2>/dev/null) || true
    if [[ -z "$out" ]]; then
        GUARD_DECISION="allow"
    else
        GUARD_DECISION=$(printf '%s' "$out" \
            | jq -r '.hookSpecificOutput.permissionDecision // "allow"' 2>/dev/null) || GUARD_DECISION="allow"
        [[ -n "$GUARD_DECISION" ]] || GUARD_DECISION="allow"
    fi
    GUARD_TAG=""
    if [[ -f "$logf" ]]; then
        GUARD_TAG=$(jq -r 'select(.decision == "deny" or .decision == "ask") | .pattern' "$logf" 2>/dev/null | tail -1)
    fi
}

# assert_decision <label> <expected> <cwd> <command> [ENV=VAL ...]
assert_decision() {
    local label="$1" expected="$2" cwd="$3" cmd="$4"; shift 4
    guard_run "$cwd" "$cmd" "$@"
    if [[ "$GUARD_DECISION" == "$expected" ]]; then
        ok "$label"
    else
        no "$label" "got $GUARD_DECISION, want $expected"
    fi
}

# assert_deny_tag <label> <expected-tag> <cwd> <command> [ENV=VAL ...]
assert_deny_tag() {
    local label="$1" tag="$2" cwd="$3" cmd="$4"; shift 4
    guard_run "$cwd" "$cmd" "$@"
    if [[ "$GUARD_DECISION" == "deny" && "$GUARD_TAG" == "$tag" ]]; then
        ok "$label"
    else
        no "$label" "got ${GUARD_DECISION}/${GUARD_TAG:-<no tag>}, want deny/$tag"
    fi
}

# ---------------------------------------------------------------------------
echo "1. The guard note matches the published transaction"
NOTE_RAW="$(awk '
    /^>[[:space:]]*\*\*Guard note\.\*\*/ { f = 1 }
    f { if ($0 !~ /^>/) exit; print }
' "$SUDO_MD")"
NOTE="$(flatten "$NOTE_RAW")"
assert_contains "the note names the unresolved rm rule" "$NOTE" '`rm-scope-unresolved-var`'
assert_contains "the note names the literal path rule" "$NOTE" '`rm-scope-outside-repo`'
assert_contains "the note names the unresolved write rule" "$NOTE" '`worktree-write-confinement-unresolved-var`'
assert_contains "the note covers repositories without worktrees" "$NOTE" 'even without managed worktrees'
assert_contains "the note describes the default rm scope" "$NOTE" '`guards.rmScope=repo`'
assert_contains "the note covers confirmation, retirement, rollback, and cleanup" "$NOTE" \
    'handles confirmed removal, legacy retirement, rollback of a new drop-in and staging cleanup'
assert_contains "the note requires the transaction in one call" "$NOTE" \
    'Keep the helpers and the complete transaction in that call'
assert_contains "the note gives the host session remedy" "$NOTE" \
    'plain host shell outside these guards'
assert_contains "the note gives the rollback remedy" "$NOTE" \
    'restore the reported backup or remove the newly created file by its literal path'
assert_contains "the note covers a lock left by a stop that ran no cleanup" "$NOTE" \
    'When the holder has exited, follow the recovery report and remove the lock last'
assert_contains "the note preserves the lock and backups for a live or uncertain holder" "$NOTE" \
    'If the holder is still running or its identity is uncertain, leave the lock and saved files in place and retry'
assert_guard_defines "the guard implements unresolved rm" 'rm-scope-unresolved-var'
assert_guard_defines "the guard implements out-of-repo rm" 'rm-scope-outside-repo'
assert_guard_defines "the guard implements unresolved writes" 'worktree-write-confinement-unresolved-var'

FENCES="$(awk '
    /^[[:space:]]*```bash[[:space:]]*$/ { f = 1; next }
    /^[[:space:]]*```[[:space:]]*$/     { f = 0; next }
    f { print }
' "$SUDO_MD" "$SUDO_REF")"
RM_COMMAND="$(sed -nE 's/^[[:space:]]*((sudo[[:space:]]+)?rm[[:space:]].*)/\1/p' <<< "$FENCES")"
assert_eq "the published fences use the documented rm command" 'rm -f "$path"' "$RM_COMMAND"
# The Markdown delimiters are literal text. Written inside double quotes, a
# backtick pair is a command substitution: it would RUN the extracted command
# and compare the note with that command's output — empty, and every note
# contains the empty string. note_shows_command is the comparison as text, and
# it fails outright when there is no command to look for.
note_shows_command() {   # <note> <command>: the note quotes that command in backticks
    [[ -n "${2}" && "${1}" == *'`'"${2}"'`'* ]]
}
if note_shows_command "$NOTE" "$RM_COMMAND"; then
    ok "the note shows the published deletion command"
else
    no "the note shows the published deletion command" "the note does not quote [$RM_COMMAND] in backticks"
fi
# The comparison itself is pinned: it must not run what it compares, and a
# missing command or a note about something else must fail it.
RM_RAN="$SCRATCH/rm-ran"
rm() { : > "$RM_RAN"; }
if note_shows_command "unrelated prose" "$RM_COMMAND"; then
    no "a note that does not quote the command fails the comparison" "unrelated prose was accepted"
else
    ok "a note that does not quote the command fails the comparison"
fi
if note_shows_command "$NOTE" ""; then
    no "a missing deletion command fails the comparison" "an empty command was accepted"
else
    ok "a missing deletion command fails the comparison"
fi
unset -f rm
if [[ -e "$RM_RAN" ]]; then
    no "comparing the deletion command never executes it" "the comparison called rm"
else
    ok "comparing the deletion command never executes it"
fi
assert_deny_tag "the published rm command is denied" \
    "rm-scope-unresolved-var" "$REPO_ROOT" "$RM_COMMAND"

echo ""
echo "2. Behaviour: literal target, multi-line forms, asymmetry, opt-out"
# ---------------------------------------------------------------------------

# 7a. The fully-resolved literal target the note says would "still be denied,
# just by the ordinary out-of-repo rule". Asserting the TAG is what proves the
# note's claim about WHICH rule fires, not merely that something denied.
assert_deny_tag "literal /etc/sudoers.d/repo-sudo-<hex> denies (rm-scope-outside-repo)" \
    "rm-scope-outside-repo" "$REPO_ROOT" 'sudo rm -f /etc/sudoers.d/repo-sudo-616c696365'
assert_deny_tag "literal legacy /etc/sudoers.d/<user>-nopasswd denies (rm-scope-outside-repo)" \
    "rm-scope-outside-repo" "$REPO_ROOT" 'sudo rm -f /etc/sudoers.d/alice-nopasswd'

DELETE_FN="$(awk '
    /^delete_file\(\) \{/ { f = 1 }
    f { print; if ($0 ~ /^\}/) exit }
' <<< "$F_TRANSACTION")"
assert_deny_tag "the complete deletion function is denied" \
    "rm-scope-unresolved-var" "$REPO_ROOT" "$DELETE_FN"

# 7c. The write/rm ASYMMETRY, which is the whole point of section 3's prose.
# A scratch git repo with ZERO managed worktrees: the write guard fails open,
# the rm guard still fails closed. If these two ever agree, the note is wrong.
NOWT_REPO="$SCRATCH/no-worktrees"
mkdir -p "$NOWT_REPO"
git_fixture_init "$NOWT_REPO"

assert_decision "zero managed worktrees: sudo cp \"\$TMP\" \"\$DROPIN\" runs (write fails open)" \
    "allow" "$NOWT_REPO" 'sudo cp "$TMP" "$DROPIN"'
assert_decision "zero managed worktrees: { ... } > \"\$TMP\" runs (write fails open)" \
    "allow" "$NOWT_REPO" '{ echo "# header"; } > "$TMP"'
assert_decision "zero managed worktrees: sudo tee \"\$DROPIN\" > /dev/null runs (write fails open)" \
    "allow" "$NOWT_REPO" 'printf "%s\n" "$PREV" | sudo tee "$DROPIN" >/dev/null'
assert_decision "zero managed worktrees: sudo rm -f \"\$DROPIN\" STILL denied (config-only trigger)" \
    "deny" "$NOWT_REPO" 'sudo rm -f "$DROPIN"'
assert_decision "zero managed worktrees: sudo rm -f \"\$LEGACY_DROPIN\" STILL denied (config-only trigger)" \
    "deny" "$NOWT_REPO" 'sudo rm -f "$LEGACY_DROPIN"'
assert_decision "zero managed worktrees: rm -f \"\$TMP\" STILL denied (config-only trigger)" \
    "deny" "$NOWT_REPO" 'rm -f "$TMP"'

# The other side of the asymmetry: with a managed worktree present the write
# guard does fire, exactly as the note says. Without this case, "fails open" and
# "keyed to whether any managed worktree exists" are both untested.
WT_REPO="$SCRATCH/with-worktree"
mkdir -p "$WT_REPO/.loom/worktrees/issue-1"
git_fixture_init "$WT_REPO"
: > "$WT_REPO/.loom/worktrees/issue-1/.loom-managed"

assert_decision "managed worktree present: sudo cp \"\$TMP\" \"\$DROPIN\" denied (write fails closed)" \
    "deny" "$WT_REPO" 'sudo cp "$TMP" "$DROPIN"'
assert_decision "managed worktree present: { ... } > \"\$TMP\" denied (write fails closed)" \
    "deny" "$WT_REPO" '{ echo "# header"; } > "$TMP"'
assert_decision "managed worktree present: the doc's own candidate write > \"\$TMP\" denied (write fails closed)" \
    "deny" "$WT_REPO" 'repo_sudo_body canonical "$SCOPE" > "$TMP"'
assert_decision "managed worktree present: rollback's sudo tee \"\$DROPIN\" denied (write fails closed)" \
    "deny" "$WT_REPO" 'printf "%s\n" "$PREV" | sudo tee "$DROPIN" >/dev/null'

# 7d. The documented opt-out, via BOTH surfaces the note names. rmScope=off must
# restore permissive behaviour byte-for-byte — the note tells operators this
# escape hatch is theirs to pull, so it has to keep working.
OFF_REPO="$SCRATCH/rmscope-off"
mkdir -p "$OFF_REPO/.claude/skills/repo"
git_fixture_init "$OFF_REPO"
printf '{"guards":{"rmScope":"off"}}\n' > "$OFF_REPO/.claude/skills/repo/config.json"

assert_decision "guards.rmScope=off (config): sudo rm -f \"\$DROPIN\" allowed" \
    "allow" "$OFF_REPO" 'sudo rm -f "$DROPIN"'
assert_decision "guards.rmScope=off (config): literal /etc/sudoers.d target allowed" \
    "allow" "$OFF_REPO" 'sudo rm -f /etc/sudoers.d/repo-sudo-616c696365'
assert_decision "REPO_RM_SCOPE=off (env): sudo rm -f \"\$DROPIN\" allowed" \
    "allow" "$NOWT_REPO" 'sudo rm -f "$DROPIN"' REPO_RM_SCOPE=off
assert_decision "LOOM_RM_SCOPE=off (legacy env): rm -f \"\$TMP\" allowed" \
    "allow" "$NOWT_REPO" 'rm -f "$TMP"' LOOM_RM_SCOPE=off

# ---------------------------------------------------------------------------
echo ""
echo "3. Behaviour: guard denial blocks the complete transaction"
INSTALL_CALL="$F_TRANSACTION
$F_HELPERS
repo_sudo_apply"
REMOVE_CALL="$F_TRANSACTION
$F_HELPERS
MODE=remove repo_sudo_apply"
assert_deny_tag "the complete install call is denied before any write" \
    "rm-scope-unresolved-var" "$NOWT_REPO" "$INSTALL_CALL"
assert_deny_tag "the complete remove call is denied before any write" \
    "rm-scope-unresolved-var" "$NOWT_REPO" "$REMOVE_CALL"
assert_decision "the complete call also denies with a managed worktree" \
    "deny" "$WT_REPO" "$INSTALL_CALL"

SHIM_BIN="$SCRATCH/shims"
FAKE_SUDOERS="$SCRATCH/fake-sudoers.d"
mkdir -p "$SHIM_BIN" "$FAKE_SUDOERS"
cat > "$SHIM_BIN/sudo" <<'SHIM'
#!/usr/bin/env bash
case "${1:-}" in
    --)
        shift
        [ "${1:-}" = /bin/bash ] || exit 99
        case "${4:-}" in
            *'REPO_SUDO_DIR="'"${FAKE_SUDOERS:?}"'"'*) shift; exec bash "$@" ;;
            *) echo "test shim requires the scratch sudoers directory" >&2; exit 99 ;;
        esac ;;
    -n) printf '    (ALL) PASSWD: ALL\n' ;;
    *) exit 99 ;;
esac
SHIM
cat > "$SHIM_BIN/id" <<'SHIM'
#!/usr/bin/env bash
printf 'alice\n'
SHIM
cat > "$SHIM_BIN/visudo" <<'SHIM'
#!/usr/bin/env bash
[ "${1:-}" = -c ] || exit 0
for dropin in "${FAKE_SUDOERS:?}"/repo-sudo-*; do
    if [ -f "$dropin" ]; then printf '%s: parsed OK\n' "$dropin"; fi
done
SHIM
chmod +x "$SHIM_BIN/sudo" "$SHIM_BIN/id" "$SHIM_BIN/visudo"

SCRATCH_CALL="$(sed "s#/etc/sudoers\.d#$FAKE_SUDOERS#g" <<< "$INSTALL_CALL")"
run_guarded_install() {
    local output rc
    guard_run "$NOWT_REPO" "$SCRATCH_CALL" "$@"
    if [ "$GUARD_DECISION" = deny ]; then
        assert_eq "blocked call cannot create a drop-in or a lock" "" "$(ls -A "$FAKE_SUDOERS")"
        return
    fi
    output="$(cd "$NOWT_REPO" && env FAKE_SUDOERS="$FAKE_SUDOERS" \
        PATH="$SHIM_BIN:$PATH" CONFIRMED=install:616c696365:all:absent:absent \
        bash -c "$SCRATCH_CALL" 2>&1)"
    rc=$?
    assert_eq "the allowed transaction returns failure after verification" "1" "$rc"
    assert_contains "the allowed transaction reaches rollback" "$output" 'previous policy restored'
    assert_eq "rollback leaves no new drop-in or lock" "" "$(ls -A "$FAKE_SUDOERS")"
}
run_guarded_install
assert_eq "the scratch transaction is denied with the default guard" "deny" "$GUARD_DECISION"
run_guarded_install REPO_RM_SCOPE=off
assert_eq "the same transaction runs with the guard test control" "allow" "$GUARD_DECISION"

# ---------------------------------------------------------------------------
echo ""
echo "4. Every rm call sits where the rm-scope guard looks"
# ---------------------------------------------------------------------------
# The rm-scope guard finds an rm that STARTS ITS OWN LINE, outside a `case`
# body — and nothing else. Driven on its own (observed while writing
# repo#1465; filed separately against the guard):
#
#   sudo rm -f "$v"                      deny    line-initial
#   true && sudo rm -f "$v"              deny    after a list separator
#   if true; then sudo rm -f "$v"; fi    ALLOW   behind a compound keyword
#   if ! sudo rm -f "$v"; then …         ALLOW   in an if/while/until head
#   { sudo rm -f "$v"; }  ( … )          ALLOW   in a group or subshell
#   case "$x" in a) sudo rm -f "$v";; esac   ALLOW   in a case branch
#
# An rm written in any of the ALLOW shapes would pass straight through the
# guard this note promises — and section 6 would stay green, because it drives
# each rm line on its own. So the shapes themselves are pinned.
HIDDEN_RM=""
CASE_DEPTH=0
while IFS= read -r line; do
    if grep -qE '^[[:space:]]*#' <<< "$line"; then
        continue   # a comment line: `# rm -f …` in prose is not an rm call
    fi
    if grep -qE '(^|[^[:alnum:]_-])(sudo[[:space:]]+)?rm[[:space:]]+-f[[:space:]]' <<< "$line"; then
        if ! grep -qE '^[[:space:]]*(sudo[[:space:]]+)?rm[[:space:]]+-f[[:space:]]' <<< "$line"; then
            HIDDEN_RM="$HIDDEN_RM"$'\n'"does not start its line: $line"
        elif [[ "$CASE_DEPTH" -gt 0 ]]; then
            HIDDEN_RM="$HIDDEN_RM"$'\n'"inside a case body: $line"
        fi
    fi
    # a `case` opened and closed on one line changes nothing
    if grep -qE '^[[:space:]]*case[[:space:]]' <<< "$line" && ! grep -q 'esac' <<< "$line"; then
        CASE_DEPTH=$((CASE_DEPTH + 1))
    fi
    if grep -qE '^[[:space:]]*esac' <<< "$line"; then
        CASE_DEPTH=$((CASE_DEPTH - 1))
    fi
done <<< "$FENCES"
if [[ -z "$HIDDEN_RM" ]]; then
    ok "every rm call starts its own line, outside any case body (where the rm-scope guard sees it)"
else
    no "every rm call starts its own line, outside any case body (where the rm-scope guard sees it)" "$HIDDEN_RM"
fi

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
