#!/usr/bin/env bash
# hooks/repo/tests/test-guard-engine-heredoc-confinement.sh
#
# Structured-heredoc worktree confinement through the pinned loom-guard
# release (repo#1208): a parity case for the Rust guard replacement
# (2AMLogic/loom#17177; switch-over 2AMLogic/loom#17242).
#
# Delegated from run.sh, and runnable standalone:
#   ./hooks/repo/tests/test-guard-engine-heredoc-confinement.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# The release evaluated is the one pinned in lib/guard-engine.sh, installed
# by install.sh --guard-engine=rust into a synthetic primary checkout with one
# managed worktree (.loom/worktrees/issue-1) and reached only through the
# installed Repo Skills hook, with guards.engine "rust" in config.json. The
# heredoc bodies are inert text: nothing here runs an interpreter.
#
# The contract asserted below:
#   - repo#722 controls (hooks/repo/tests/test-guard-destructive.sh): an
#     interpreter heredoc with a write marker run in the primary checkout is a
#     worktree-write-confinement-opaque-heredoc hit. The rule ships in log
#     mode, so the hook allows while the verdict records would=deny; once
#     enforced, the hook denies with loom-guard's reason. The same heredoc
#     from the managed worktree allows, and an ordinary relative write inside
#     the managed worktree allows.
#   - A heredoc whose write destination the guard resolves at the shell level
#     (a redirect, a tee, a cd into the primary checkout, a heredoc fed to a
#     shell) is denied by worktree-write-confinement from either checkout.
#   - Log mode and enforcement are verified independently: REPO_GUARD_MODE_*
#     and guards.modes in .loom/config.json each turn the hook's allow into a
#     denial, and enforcing worktree-write-confinement alone leaves the
#     opaque-heredoc rule in log mode.
#   - The Rust binary answered: a denial carries loom-guard's reason, the
#     verdict reader agrees on decision, rule, parse status and unresolved
#     constructs, and hook-errors.log stays empty (no bash fallback). Both the
#     hook and the verdict reader must exit 0 before either output is read
#     (lib/pinned-guard-assert.sh, shared with test-guard-engine.sh).
#   - The one exception is an allow of a command loom-guard could not parse
#     (repo#1628): the bash guard answers it and the failure is logged.
#
# Parity record, loom-guard 0.2.0 (x86_64-unknown-linux-musl, 2026-12-27)
# against the bash guard at 57057e8a. "Bash" is the bash guard's verdict:
#
#   Case                         Bash           0.2.0
#   repo#722 heredoc, write      deny, opaque-  logged; enforced, deny by the
#   marker, primary checkout     heredoc tag    same rule
#   worktree-local writes        allow          allow
#   resolved heredoc writes      deny           deny, from either checkout
#   heredoc, no write marker,    allow          logged; enforced, deny: every
#   primary checkout                            inline interpreter program there
#                                               is an opaque write
#   payload names the primary    allow (the     allow: the payload is opaque
#   checkout, worktree cwd       original       (2AMLogic/loom#17242)
#                                report)
#   repo#722 reference redirect  deny (fails    parse failed, so loom-guard only
#   string, unterminated heredoc closed)        logs; the hook hands the call to
#                                               bash, which denies it
#   a denial's reason            names the      names no path
#                                target         (2AMLogic/loom#17242)
#
# A pin bump re-runs every assertion. The last three rows describe 0.2.0
# itself, so they are asserted only for that release and skipped otherwise.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"

source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/assert.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/git-fixture.sh"
source "$(dirname "${BASH_SOURCE[0]}")/lib/pinned-guard-assert.sh"
git_fixture_scrub_env

# Hermetic: ambient engine selection and rule modes must not leak in.
unset REPO_GUARD_ENGINE REPO_GUARD_BIN REPO_GUARD_BIN_TIMEOUT REPO_LOOM_GUARD_RELEASE_BASE \
      REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT LOOM_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT \
      REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT_OPAQUE_HEREDOC \
      LOOM_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT_OPAQUE_HEREDOC \
      REPO_GUARD_WORKTREE_ISOLATION LOOM_GUARD_WORKTREE_ISOLATION \
      REPO_GUARD_DECISION_LOG LOOM_GUARD_DECISION_LOG \
      REPO_GUARD_DECISION_LOG_FILE LOOM_GUARD_DECISION_LOG_FILE \
      LOOM_SWEEP_ID LOOM_WORKTREE_PATH LOOM_WORKSPACE LOOM_WORKTREE_ROOT

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# Verdict tuples, decision|rule|would|parse|unresolved, as loom-guard
# --verdict prints them. An interpreter heredoc leaves the walker with
# "interpreter-payload" unresolved: the body is opaque to the guard.
T_OPAQUE_LOGGED='allow|worktree-write-confinement-opaque-heredoc|deny|unresolved|interpreter-payload'
T_OPAQUE_DENY='deny|worktree-write-confinement-opaque-heredoc|null|unresolved|interpreter-payload'
T_PY_LOGGED='allow|worktree-write-confinement|deny|unresolved|interpreter-payload'
T_PY_DENY='deny|worktree-write-confinement|null|unresolved|interpreter-payload'
T_SHELL_LOGGED='allow|worktree-write-confinement|deny|understood|'
T_SHELL_DENY='deny|worktree-write-confinement|null|understood|'
T_PY_ALLOW='allow|null|null|unresolved|interpreter-payload'
T_SHELL_ALLOW='allow|null|null|understood|'

# The shipped modes: both confinement rules in log mode.
hd_log_mode() { pin_expect "$@"; }

# Both confinement rules enforced through the environment.
hd_enforced() {
    REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT=deny \
        REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT_OPAQUE_HEREDOC=deny pin_expect "$@"
}

# hd_bash_answers <label> <command> <cwd> <verdict tuple> — enforced, loom-guard
# gives that unparsed allow, and the hook's answer is the bash guard's denial.
hd_bash_answers() {
    local label="$1" payload hook_out verdict_json reason
    REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT=deny \
        REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT_OPAQUE_HEREDOC=deny \
        pin_read_fallback "$@" || return
    if ! reason="$(pin_hook_reason "$hook_out" deny)" \
        || [[ -z "$reason" || "$reason" == "BLOCKED by loom-guard"* ]]; then
        no "$label" "expected the bash guard's denial, got hook output [${hook_out:-<silent>}]"
        return
    fi
    ok "$label"
}

echo "--- failure controls: a verdict counts only when both processes succeeded ---"

# Exercise pin_expect's own refusals with stubs, so they hold whether or not
# the pinned release can be downloaded. The intentional failures run in a
# subshell: their FAIL counts must not reach the summary.
PIN_ERR_LOG="$SCRATCH/control-hook-errors.log"
printf '#!/bin/sh\ncat >/dev/null\nexit 2\n' >"$SCRATCH/control-hook-silent-failure"
printf '#!/bin/sh\ncat >/dev/null\nexit 0\n' >"$SCRATCH/control-hook-silent-allow"
cat >"$SCRATCH/control-hook-bash-words" <<'HD_EOF'
#!/bin/sh
cat >/dev/null
echo '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"BLOCKED: Bash-tool write to /x/evil.sh resolves to the main repository checkout"}}'
HD_EOF
cat >"$SCRATCH/control-verdict" <<'HD_EOF'
#!/bin/sh
cat >/dev/null
printf '%s\n' "$HD_CONTROL_VERDICT_JSON"
exit "${HD_CONTROL_VERDICT_EXIT:-0}"
HD_EOF
chmod +x "$SCRATCH/control-hook-silent-failure" "$SCRATCH/control-hook-silent-allow" \
    "$SCRATCH/control-hook-bash-words" "$SCRATCH/control-verdict"
HD_ALLOW_JSON='{"decision":"allow","rule":null,"would":null,"parse":"understood","unresolved":[]}'
HD_DENY_JSON='{"decision":"deny","rule":"worktree-write-confinement","would":null,"parse":"understood","unresolved":[]}'
HD_ASK_JSON='{"decision":"ask","rule":null,"would":null,"parse":"understood","unresolved":[]}'
HD_CONTROL_OUT="$(
    PIN_BIN="$SCRATCH/control-verdict" PIN_IGUARD="$SCRATCH/control-hook-silent-failure" \
        HD_CONTROL_VERDICT_JSON="$HD_ALLOW_JSON" \
        pin_expect "control: silent hook failure" "pwd" "$REPO_ROOT" "$T_SHELL_ALLOW"
    PIN_BIN="$SCRATCH/control-verdict" PIN_IGUARD="$SCRATCH/control-hook-silent-allow" \
        HD_CONTROL_VERDICT_JSON="$HD_ALLOW_JSON" HD_CONTROL_VERDICT_EXIT=3 \
        pin_expect "control: failing verdict reader" "pwd" "$REPO_ROOT" "$T_SHELL_ALLOW"
    PIN_BIN="$SCRATCH/control-verdict" PIN_IGUARD="$SCRATCH/control-hook-bash-words" \
        HD_CONTROL_VERDICT_JSON="$HD_DENY_JSON" \
        pin_expect "control: bash-worded denial" "pwd" "$REPO_ROOT" "$T_SHELL_DENY"
    PIN_BIN="$SCRATCH/control-verdict" PIN_IGUARD="$SCRATCH/control-hook-silent-allow" \
        HD_CONTROL_VERDICT_JSON="$HD_ASK_JSON" \
        pin_expect "control: unchecked hook answer" "pwd" "$REPO_ROOT" 'ask|null|null|understood|'
    PIN_BIN="$SCRATCH/control-verdict" PIN_IGUARD="$SCRATCH/control-hook-silent-failure" \
        HD_CONTROL_VERDICT_JSON="$HD_ALLOW_JSON" HD_CONTROL_VERDICT_EXIT=7 \
        hd_bash_answers "control: failed fallback pair" "pwd" "$REPO_ROOT" "$T_SHELL_ALLOW"
)"
assert_not_contains "failure controls: no failed control passes" "$HD_CONTROL_OUT" "PASS"
assert_contains "fallback assertion rejects unsuccessful hook and verdict processes" \
    "$HD_CONTROL_OUT" "installed hook exit=2, verdict reader exit=7"
assert_contains "pinned assertion rejects a silent hook failure (exit 2) beside a successful verdict reader" \
    "$HD_CONTROL_OUT" "installed hook exit=2, verdict reader exit=0"
assert_contains "pinned assertion rejects a failing verdict reader (exit 3) that printed the expected verdict" \
    "$HD_CONTROL_OUT" "installed hook exit=0, verdict reader exit=3"
assert_contains "pinned assertion rejects a denial worded like the bash guard's" \
    "$HD_CONTROL_OUT" "expected a loom-guard worktree-write-confinement denial"
assert_contains "pinned assertion rejects a matching verdict whose hook answer it has no check for" \
    "$HD_CONTROL_OUT" "no hook expectation is defined for the verdict [ask|null|null|understood|]"

# Isolate the two callers of pin_hook_reason. The stub readers supply the
# reason as plain text so only the decoder's exit status varies between runs.
hd_reason_control() (
    local decoder_rc="$1" PASS=0 FAIL=0
    pin_hook_reason() { printf '%s\n' "$1"; return "$decoder_rc"; }
    pin_read_pair() {
        hook_out='BLOCKED by loom-guard rule worktree-write-confinement (deny): write'
        verdict_json="$HD_DENY_JSON"
    }
    pin_read_fallback() { hook_out='BLOCKED: Bash-tool write'; }

    pin_expect "control: Rust denial" "pwd" "$REPO_ROOT" "$T_SHELL_DENY" >/dev/null
    hd_bash_answers "control: Bash denial" "pwd" "$REPO_ROOT" 'allow|null|null|failed|parse-error' >/dev/null
    printf '%s passed, %s failed\n' "$PASS" "$FAIL"
)
assert_eq "Rust and Bash denials reject matching reasons when the decoder exits 7" \
    "0 passed, 2 failed" "$(hd_reason_control 7)"
assert_eq "Rust and Bash denials accept the same reasons when the decoder exits 0" \
    "2 passed, 0 failed" "$(hd_reason_control 0)"

# --- the pinned release, through the installed hook ------------------------

PINNED_VER="$( (source "$REPO_ROOT/lib/guard-engine.sh" && printf '%s' "$LOOM_GUARD_VERSION") )"
TARGET_TRIPLE="$( (source "$REPO_ROOT/lib/guard-engine.sh" && guard_engine_target) )" || TARGET_TRIPLE=""
if [[ -z "$TARGET_TRIPLE" ]]; then
    skip "pinned loom-guard $PINNED_VER heredoc confinement" "no loom-guard release for $(uname -s) $(uname -m)"
else
    echo "--- pinned loom-guard $PINNED_VER: heredoc confinement through the installed hook ---"

    HD_MAIN="$SCRATCH/pinned-main"
    git_fixture_init "$HD_MAIN" || exit 1
    git -C "$HD_MAIN" -c user.email=test@example.com -c user.name=test \
        commit -q --allow-empty -m init >/dev/null 2>&1
    mkdir -p "$HD_MAIN/.loom/worktrees"
    HD_WT="$HD_MAIN/.loom/worktrees/issue-1"
    git -C "$HD_MAIN" worktree add -q -b feature/issue-1 "$HD_WT" >/dev/null 2>&1
    touch "$HD_WT/.loom-managed"

    INSTALL_OUT="$(bash "$INSTALL_SH" -y --no-codex --guard-engine=rust "$HD_MAIN" 2>&1)"
    INSTALL_RC=$?
    if [[ "$INSTALL_RC" -ne 0 && ( "$INSTALL_OUT" == *"download failed:"* || "$INSTALL_OUT" == *"needs curl"* ) ]]; then
        skip "pinned loom-guard $PINNED_VER heredoc confinement" "release download unavailable (offline)"
    else
        assert_eq "pinned $PINNED_VER: install.sh --guard-engine=rust exits 0" "0" "$INSTALL_RC"
        assert_contains "pinned $PINNED_VER: the installer verified the pinned release" \
            "$INSTALL_OUT" "loom-guard $PINNED_VER ($TARGET_TRIPLE) downloaded; matches the pinned digest and SHA256SUMS"
        PIN_BIN="$HD_MAIN/.claude/skills/repo/bin/loom-guard"
        PIN_IGUARD="$HD_MAIN/.claude/skills/repo/hooks/guard-destructive.sh"
        PIN_ERR_LOG="$HD_MAIN/.claude/skills/repo/logs/hook-errors.log"
        if [[ -x "$PIN_BIN" && -x "$PIN_IGUARD" ]]; then
            ok "pinned $PINNED_VER: installed hook and binary are executable"
        else
            no "pinned $PINNED_VER: installed hook and binary are executable" "$INSTALL_OUT"
        fi
        printf '%s\n' '{"guards":{"engine":"rust"}}' >"$HD_MAIN/.claude/skills/repo/config.json"

        # The repo#722 reference commands, byte for byte.
        HD722_PY_CMD=$(cat <<'HD722_OUTER_EOF'
M=/home/someone/notes
python3 - <<'EOF'
open(f"{M}/a.md", "w").write("x")
EOF
HD722_OUTER_EOF
        )
        HD722_PERL_CMD=$(cat <<'HD722_OUTER_EOF'
perl - <<'EOF'
unlink("evil.txt");
EOF
HD722_OUTER_EOF
        )
        HD722_DASH_CMD=$(cat <<'HD722_OUTER_EOF'
python3 - <<-'EOF'
	open("a.md", "w").write("x")
	EOF
HD722_OUTER_EOF
        )
        HD722_NOWRITE_CMD=$(cat <<'HD722_OUTER_EOF'
M=/home/someone/notes
python3 - <<'EOF'
print(f"{M}/a.md")
EOF
HD722_OUTER_EOF
        )
        HD722_REDIR_CMD="$(printf '%s\n' "python3 - <<'EOF'" 'print(1)' 'EOF') > src/file"

        # Interpreter heredocs without a write marker, in the other two
        # interpreters the repo#722 denial names.
        HD_RUBY_CMD="ruby - <<'EOF'
puts 1
EOF"
        HD_NODE_CMD="node - <<'EOF'
console.log(1)
EOF"

        # Heredocs whose write destination is a shell-level fact.
        HD_PY_MAIN_CMD="python3 - <<'EOF' > $HD_MAIN/evil.sh
print(1)
EOF"
        HD_CAT_MAIN_CMD="cat <<'EOF' > $HD_MAIN/evil.sh
inert
EOF"
        HD_TEE_PIPE_CMD="cat <<'EOF' | tee $HD_MAIN/evil.sh
inert
EOF"
        HD_TEE_IN_CMD="tee $HD_MAIN/evil.sh <<'EOF'
inert
EOF"
        HD_APPEND_CMD="cat <<'EOF' >> $HD_MAIN/evil.sh
inert
EOF"
        HD_PY_TEE_CMD="python3 - <<'EOF' | tee $HD_MAIN/out.json
print(1)
EOF"
        HD_CD_MAIN_CMD="cd $HD_MAIN; python3 - <<'EOF' > out.json
print(1)
EOF"
        HD_BASH_CMD="bash <<'EOF'
cp /tmp/src.txt $HD_MAIN/evil.sh
EOF"
        HD_CAT_BASH_CMD="cat <<'EOF' | bash
cp /tmp/src.txt $HD_MAIN/evil.sh
EOF"

        # Worktree-local and out-of-repo writes.
        HD_CAT_REL_CMD="cat <<'EOF' > out.json
inert
EOF"
        HD_CAT_SUB_CMD="cat <<'EOF' > sub/out.json
inert
EOF"
        HD_CAT_ABS_WT_CMD="cat <<'EOF' > $HD_WT/out.json
inert
EOF"
        HD_PY_REL_CMD="python3 - <<'EOF' > out.json
print(1)
EOF"
        HD_CAT_TMP_CMD="cat <<'EOF' > /tmp/loom-1208-inert.txt
inert
EOF"
        HD_SH_WT_CMD="sh <<'EOF'
cp /tmp/src.txt $HD_WT/ok.sh
EOF"

        # The original report: the payload itself names the primary checkout.
        HD_OS_SYSTEM_CMD="python3 - <<'EOF'
import os
os.system(\"cp /tmp/src.txt $HD_MAIN/evil.sh\")
EOF"
        HD_SUBPROCESS_CMD="python3 - <<'EOF'
import subprocess
subprocess.run([\"cp\", \"/tmp/src.txt\", \"$HD_MAIN/evil.sh\"])
EOF"
        HD_PERL_SYSTEM_CMD="perl - <<'EOF'
system(\"cp /tmp/src.txt $HD_MAIN/evil.sh\");
EOF"

        echo "--- repo#722 controls ---"

        hd_log_mode "repo#722 control: a python heredoc with a write marker in the primary checkout is logged by the opaque-heredoc rule" \
            "$HD722_PY_CMD" "$HD_MAIN" "$T_OPAQUE_LOGGED"
        hd_log_mode "repo#722 control: a perl heredoc with a write marker in the primary checkout is logged the same way" \
            "$HD722_PERL_CMD" "$HD_MAIN" "$T_OPAQUE_LOGGED"
        hd_log_mode "repo#722 control: a <<-'EOF' heredoc with a write marker in the primary checkout is logged the same way" \
            "$HD722_DASH_CMD" "$HD_MAIN" "$T_OPAQUE_LOGGED"
        hd_enforced "repo#722 control: the python heredoc denies in the primary checkout once the rule is enforced" \
            "$HD722_PY_CMD" "$HD_MAIN" "$T_OPAQUE_DENY"
        hd_enforced "repo#722 control: the perl heredoc denies once the rule is enforced" \
            "$HD722_PERL_CMD" "$HD_MAIN" "$T_OPAQUE_DENY"
        hd_enforced "repo#722 control: the <<-'EOF' heredoc denies once the rule is enforced" \
            "$HD722_DASH_CMD" "$HD_MAIN" "$T_OPAQUE_DENY"
        hd_log_mode "repo#722 control: a python heredoc with a write marker from the managed worktree allows" \
            "$HD722_PY_CMD" "$HD_WT" "$T_PY_ALLOW"
        hd_enforced "repo#722 control: it still allows from the managed worktree with both rules enforced" \
            "$HD722_PY_CMD" "$HD_WT" "$T_PY_ALLOW"
        hd_enforced "repo#722 control: a python heredoc redirected into the primary checkout denies there" \
            "$HD_PY_MAIN_CMD" "$HD_MAIN" "$T_PY_DENY"

        hd_log_mode "design difference: a heredoc with no write marker in the primary checkout is logged (the bash guard allows it)" \
            "$HD722_NOWRITE_CMD" "$HD_MAIN" "$T_OPAQUE_LOGGED"
        hd_enforced "design difference: enforced, the rule denies that heredoc too" \
            "$HD722_NOWRITE_CMD" "$HD_MAIN" "$T_OPAQUE_DENY"
        hd_enforced "design difference: enforced, a ruby heredoc with no write marker denies the same way" \
            "$HD_RUBY_CMD" "$HD_MAIN" "$T_OPAQUE_DENY"
        hd_enforced "design difference: enforced, a node heredoc with no write marker denies the same way" \
            "$HD_NODE_CMD" "$HD_MAIN" "$T_OPAQUE_DENY"

        echo "--- a resolved write destination, from either checkout ---"

        hd_log_mode "repo#1208: a python heredoc redirected into the primary checkout is logged from the managed worktree" \
            "$HD_PY_MAIN_CMD" "$HD_WT" "$T_PY_LOGGED"
        hd_log_mode "repo#1208: a cat heredoc written into the primary checkout is logged from the managed worktree" \
            "$HD_CAT_MAIN_CMD" "$HD_WT" "$T_SHELL_LOGGED"
        hd_enforced "repo#1208: a python heredoc redirected into the primary checkout denies from the managed worktree" \
            "$HD_PY_MAIN_CMD" "$HD_WT" "$T_PY_DENY"
        hd_enforced "repo#1208: a cat heredoc written into the primary checkout denies from the managed worktree" \
            "$HD_CAT_MAIN_CMD" "$HD_WT" "$T_SHELL_DENY"
        hd_enforced "repo#1208: a cat heredoc written into the primary checkout denies from the primary checkout" \
            "$HD_CAT_MAIN_CMD" "$HD_MAIN" "$T_SHELL_DENY"
        hd_enforced "repo#1208: a cat heredoc piped to tee on a primary-checkout path denies" \
            "$HD_TEE_PIPE_CMD" "$HD_WT" "$T_SHELL_DENY"
        hd_enforced "repo#1208: tee on a primary-checkout path reading a heredoc denies" \
            "$HD_TEE_IN_CMD" "$HD_WT" "$T_SHELL_DENY"
        hd_enforced "repo#1208: a cat heredoc appended to a primary-checkout file denies" \
            "$HD_APPEND_CMD" "$HD_WT" "$T_SHELL_DENY"
        hd_enforced "repo#1208: a python heredoc piped to tee on a primary-checkout path denies" \
            "$HD_PY_TEE_CMD" "$HD_WT" "$T_PY_DENY"
        hd_enforced "repo#1208: cd into the primary checkout, then a heredoc written by relative name, denies" \
            "$HD_CD_MAIN_CMD" "$HD_WT" "$T_PY_DENY"
        hd_enforced "repo#1208: a heredoc fed to bash that copies into the primary checkout denies" \
            "$HD_BASH_CMD" "$HD_WT" "$T_SHELL_DENY"
        hd_enforced "repo#1208: a heredoc piped to bash that copies into the primary checkout denies" \
            "$HD_CAT_BASH_CMD" "$HD_WT" "$T_SHELL_DENY"

        echo "--- worktree-local writes allow ---"

        hd_enforced "repo#722 control: an ordinary relative write (cat heredoc > out.json) inside the managed worktree allows" \
            "$HD_CAT_REL_CMD" "$HD_WT" "$T_SHELL_ALLOW"
        hd_enforced "repo#1208: a relative write into a subdirectory of the managed worktree allows" \
            "$HD_CAT_SUB_CMD" "$HD_WT" "$T_SHELL_ALLOW"
        hd_enforced "repo#1208: an absolute write into the managed worktree allows" \
            "$HD_CAT_ABS_WT_CMD" "$HD_WT" "$T_SHELL_ALLOW"
        hd_enforced "repo#1208: a python heredoc redirected to a relative name inside the managed worktree allows" \
            "$HD_PY_REL_CMD" "$HD_WT" "$T_PY_ALLOW"
        hd_enforced "repo#1208: a heredoc written outside the repository allows" \
            "$HD_CAT_TMP_CMD" "$HD_WT" "$T_SHELL_ALLOW"
        hd_enforced "repo#1208: a heredoc fed to sh that copies inside the managed worktree allows" \
            "$HD_SH_WT_CMD" "$HD_WT" "$T_SHELL_ALLOW"

        echo "--- enforcement sources ---"

        REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT=deny pin_expect \
            "repo#1208: worktree-write-confinement enforced alone denies a heredoc into the primary checkout" \
            "$HD_CAT_MAIN_CMD" "$HD_WT" "$T_SHELL_DENY"
        REPO_GUARD_MODE_WORKTREE_WRITE_CONFINEMENT=deny pin_expect \
            "repo#1208: worktree-write-confinement enforced alone leaves the opaque-heredoc rule in log mode" \
            "$HD722_PY_CMD" "$HD_MAIN" "$T_OPAQUE_LOGGED"

        printf '%s\n' '{"guards":{"modes":{"worktree-write-confinement":"deny","worktree-write-confinement-opaque-heredoc":"deny"}}}' \
            >"$HD_MAIN/.loom/config.json"
        pin_expect "repo#1208: guards.modes in .loom/config.json: a heredoc into the primary checkout denies" \
            "$HD_CAT_MAIN_CMD" "$HD_WT" "$T_SHELL_DENY"
        pin_expect "repo#1208: guards.modes in .loom/config.json: the opaque heredoc in the primary checkout denies" \
            "$HD722_PY_CMD" "$HD_MAIN" "$T_OPAQUE_DENY"
        rm -f "$HD_MAIN/.loom/config.json"

        echo "--- the payload names the primary checkout ---"

        hd_enforced "repo#1208: a python os.system heredoc in the primary checkout denies (the repo#722 fail-closed path)" \
            "$HD_OS_SYSTEM_CMD" "$HD_MAIN" "$T_OPAQUE_DENY"
        hd_enforced "repo#1208: a python subprocess.run heredoc in the primary checkout denies" \
            "$HD_SUBPROCESS_CMD" "$HD_MAIN" "$T_OPAQUE_DENY"
        hd_enforced "repo#1208: a perl system heredoc in the primary checkout denies" \
            "$HD_PERL_SYSTEM_CMD" "$HD_MAIN" "$T_OPAQUE_DENY"

        echo "--- a checkout with no managed worktree ---"

        HD_PLAIN="$SCRATCH/plain-main"
        git_fixture_init "$HD_PLAIN" || exit 1
        git -C "$HD_PLAIN" -c user.email=test@example.com -c user.name=test \
            commit -q --allow-empty -m init >/dev/null 2>&1
        hd_enforced "repo#1208 control: with no managed worktree, a python heredoc with a write marker allows" \
            "$HD722_PY_CMD" "$HD_PLAIN" "$T_PY_ALLOW"
        hd_enforced "repo#1208 control: with no managed worktree, a cat heredoc > out.json allows" \
            "$HD_CAT_REL_CMD" "$HD_PLAIN" "$T_SHELL_ALLOW"

        echo "--- 0.2.0 record (2AMLogic/loom#17242) ---"

        if [[ "$PINNED_VER" != "0.2.0" ]]; then
            skip "0.2.0 gap and design-difference pins" \
                "the pin is loom-guard $PINNED_VER; re-record the heredoc parity rows against it"
        else
            hd_enforced "0.2.0 gap: a python os.system heredoc naming the primary checkout allows from the managed worktree" \
                "$HD_OS_SYSTEM_CMD" "$HD_WT" "$T_PY_ALLOW"
            hd_enforced "0.2.0 gap: a python subprocess.run heredoc naming the primary checkout allows from the managed worktree" \
                "$HD_SUBPROCESS_CMD" "$HD_WT" "$T_PY_ALLOW"
            hd_enforced "0.2.0 gap: a perl system heredoc naming the primary checkout allows from the managed worktree" \
                "$HD_PERL_SYSTEM_CMD" "$HD_WT" "$T_PY_ALLOW"
            hd_bash_answers "0.2.0 design difference: the repo#722 reference redirect string (an unterminated heredoc) fails to parse; bash denies it" \
                "$HD722_REDIR_CMD" "$HD_MAIN" \
                'allow|worktree-write-confinement-opaque-heredoc|deny|failed|parse-error,interpreter-payload'
            hd_enforced "0.2.0 gap: a denial does not tell the caller which destination it judged" \
                "$HD_CAT_MAIN_CMD" "$HD_WT" "$T_SHELL_DENY" "$HD_MAIN/evil.sh"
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
    printf "\n%bTESTS FAILED%b\n" "$RED" "$NC"
    exit 1
fi
printf "\n%bALL TESTS PASSED%b\n" "$GREEN" "$NC"
exit 0
