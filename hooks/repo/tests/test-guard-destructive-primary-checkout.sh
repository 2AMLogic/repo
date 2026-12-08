#!/usr/bin/env bash
# hooks/repo/tests/test-guard-destructive-primary-checkout.sh
#
# Primary-checkout mutation guard (loom#13589, ported in 2AMLogic/loom#16469):
# git commit / switch / checkout <branch> / gh pr checkout in a workspace's
# PRIMARY checkout during an autonomous agent step is denied; default-off
# outside Loom agent steps (no LOOM_SWEEP_ID / LOOM_WORKTREE_PATH /
# LOOM_WORKSPACE exported).
#
# Delegated from run.sh; self-contained so it stays runnable standalone:
#   ./hooks/repo/tests/test-guard-destructive-primary-checkout.sh
# Pass --timing-only to run the 100 KB deadline case on its own.
# Exit status: 0 if all cases pass, 1 otherwise.
# Bare #NNNN refs are 2AMLogic/loom issues.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
GUARD="${LOOM_GUARD_OVERRIDE:-$REPO_ROOT/hooks/repo/guard-destructive.sh}"

# Ambient guard-env neutralization so every case exercises the shipped default
# unless it explicitly injects env vars.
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
    REPO_GUARD_WORKTREE_ISOLATION LOOM_GUARD_WORKTREE_ISOLATION \
    REPO_GUARD_STASH_SCOPE LOOM_GUARD_STASH_SCOPE \
    REPO_GUARD_CARGO_CLEAN LOOM_GUARD_CARGO_CLEAN \
    REPO_GUARD_TMPFS_SCRATCH LOOM_GUARD_TMPFS_SCRATCH \
    REPO_GUARD_SCRATCH_ROOT LOOM_GUARD_SCRATCH_ROOT \
    REPO_GUARD_PRIMARY_CHECKOUT_MUTATION LOOM_GUARD_PRIMARY_CHECKOUT_MUTATION \
    CARGO_TARGET_DIR \
    LOOM_WORKTREE_ROOT LOOM_WORKTREE_PATH LOOM_WORKSPACE LOOM_ROLE LOOM_SWEEP_ID; do
    unset "$_guard_env_var"
done
unset _guard_env_var

TEST_REPO=$(mktemp -d 2>/dev/null || mktemp -d -t repo-pcm-test)
TEST_REPO=$(cd "$TEST_REPO" && pwd -P)
git -C "$TEST_REPO" init -q >/dev/null 2>&1
git -C "$TEST_REPO" checkout -q -b main >/dev/null 2>&1 || true
git -C "$TEST_REPO" -c user.email=guard-test@example.com -c user.name=guard-test \
    commit -q --allow-empty -m "hermetic guard test repo" >/dev/null 2>&1

PASS=0
FAIL=0
TOTAL=0
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

make_input() {
    local cmd="$1"
    local cwd="${2:-$TEST_REPO}"
    jq -n --arg cmd "$cmd" --arg cwd "$cwd" '{
        tool_name: "Bash",
        tool_input: { command: $cmd },
        cwd: $cwd
    }'
}

# Keep stdout byte-for-byte: command substitution would hide a stray newline.
pc_run() {   # command, cwd, then any env options or assignments
    local cmd="$1" cwd="$2"
    shift 2
    pc_status=0
    make_input "$cmd" "$cwd" | env "$@" "$GUARD" >"$pc_stdout" 2>"$pc_stderr" || pc_status=$?
}

pc_matches() {   # expected decision, then any required substrings of the deny reason
    local want="$1"
    shift
    [[ $pc_status -eq 0 ]] || return 1
    if [[ "$want" == allow ]]; then
        [[ ! -s "$pc_stdout" ]]
    else
        jq -se --args '
            length == 1 and (.[0].hookSpecificOutput |
                .permissionDecision == "deny" and
                ((.permissionDecisionReason // "") as $reason |
                 all($ARGS.positional[]; . as $part | $reason | contains($part))))
        ' "$@" <"$pc_stdout" >/dev/null 2>&1
    fi
}

# A failing tool or the 400-byte cutoff can end mid-character. Escape the
# bytes for the delegated runner, whose BSD sed expects valid text.
pc_preview() {
    python3 -c 'import sys; print(sys.stdin.buffer.read(400))' < "$1"
}

pc_check() {   # expected decision, description, command context, optional reason substrings
    local want="$1" desc="$2" ctx="$3"
    shift 3
    TOTAL=$((TOTAL + 1))
    if pc_matches "$want" "$@"; then
        PASS=$((PASS + 1)); printf '  %bPASS%b: %s\n' "$GREEN" "$NC" "$desc"
    else
        FAIL=$((FAIL + 1)); printf '  %bFAIL%b: %s\n' "$RED" "$NC" "$desc"
        printf '       %s\n       Expected %s, exit=%s, stdout=%s, stderr=%s (first 400 bytes)\n' \
            "$ctx" "$want" "$pc_status" "$(pc_preview "$pc_stdout")" "$(pc_preview "$pc_stderr")"
    fi
}

pc_verdict() {   # expected decision, description, command, cwd, then env options or assignments
    local want="$1" desc="$2" cmd="$3" cwd="$4"
    shift 4
    pc_run "$cmd" "$cwd" "$@"
    pc_check "$want" "$desc" "Command: $cmd (env: $*, cwd: $cwd)"
}

assert_deny_env() {
    pc_verdict deny "$1" "$3" "${4:-$TEST_REPO}" ${2:+"$2"}
}

assert_allow_env() {
    pc_verdict allow "$1" "$3" "${4:-$TEST_REPO}" ${2:+"$2"}
}

make_wt_repo_linked() {
    local dir
    dir=$(mktemp -d 2>/dev/null || mktemp -d -t repo-pcm-wt)
    dir=$(cd "$dir" && pwd -P)
    git -C "$dir" init -q >/dev/null 2>&1
    git -C "$dir" -c user.email=loom@test -c user.name=loom \
        commit -q --allow-empty -m init >/dev/null 2>&1
    mkdir -p "$dir/defaults/hooks" "$dir/.loom/worktrees"
    git -C "$dir" worktree add -q "$dir/.loom/worktrees/issue-1" \
        -b feature/issue-1 >/dev/null 2>&1
    mkdir -p "$dir/.loom/worktrees/issue-1/src"
    : > "$dir/.loom/worktrees/issue-1/.loom-managed"
    echo "$dir"
}

make_standalone_repo() {
    local dir
    dir=$(mktemp -d 2>/dev/null || mktemp -d -t repo-pcm-sa)
    dir=$(cd "$dir" && pwd -P)
    git -C "$dir" init -q >/dev/null 2>&1
    echo "$dir"
}

print_summary() {
    [[ -n "${TEST_REPO:-}" && "$TEST_REPO" == /*/* ]] && rm -rf "$TEST_REPO"
    echo "========================================="
    echo -e "  Total:  $TOTAL"
    echo -e "  ${GREEN}Passed${NC}: $PASS"
    echo -e "  ${RED}Failed${NC}: $FAIL"
    echo "========================================="
    if [[ $FAIL -gt 0 ]]; then
        echo -e "\n${RED}TESTS FAILED${NC}"
        exit 1
    else
        echo -e "\n${GREEN}ALL TESTS PASSED${NC}"
        exit 0
    fi
}

# Hermetic: a dispatched sweep exports these; the "operator session" cases need them unset.
unset LOOM_SWEEP_ID LOOM_WORKTREE_PATH
AGENT="LOOM_SWEEP_ID=step-builder-1-1"

# Hermetic too (#15499): with a usable LOOM_WORKSPACE the guard also protects
# every root the machine workspace registry lists, reading $LOOM_WORKSPACES_PATH
# — else the operator's real ~/.loom/workspaces.json. Point it at a scratch
# file so no case ever consults the real one; the #15499 block writes entries.
PC_REGISTRY_DIR=$(mktemp -d 2>/dev/null)
pc_stdout="$PC_REGISTRY_DIR/hook.stdout"
pc_stderr="$PC_REGISTRY_DIR/hook.stderr"
export LOOM_WORKSPACES_PATH="$PC_REGISTRY_DIR/workspaces.json"

echo -e "${YELLOW}--- Primary-checkout mutation guard (#13589) ---${NC}"

PC_REPO=$(make_wt_repo_linked)

# Quadratic-cost regression check: 100 KB single-line substitution body took ~26s
# pre-#16138 (O(n^2) in pcm_blank under mawk and in segment trailing-blank trim
# under both gawk and mawk) vs ~0.35s linear. A 10s cap catches a quadratic
# regression without flaking under CI load.
# Use a monotonic deadline and reap the whole hook pipeline on timeout. The
# elapsed time and decision are included for both outcomes in the CI log.
TOTAL=$((TOTAL + 1))
if _pc_100k_result=$(LOOM_SWEEP_ID=step-builder-1-1 python3 - "$GUARD" "$PC_REPO" <<'PYTHON'
import json
import os
import signal
import subprocess
import sys
import time

command = 'echo "$(' + 'a' * 102400 + ')"; git commit -m z'
payload = json.dumps({"tool_name": "Bash", "tool_input": {"command": command}, "cwd": sys.argv[2]}).encode()
limit = 10
timed_out = False
start = time.monotonic()
with subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                      start_new_session=True) as hook:
    try:
        output, _ = hook.communicate(payload, timeout=max(0, limit - (time.monotonic() - start)))
    except subprocess.TimeoutExpired:
        timed_out = True
        try:
            os.killpg(hook.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        output, _ = hook.communicate()
elapsed = time.monotonic() - start
try:
    decision = json.loads(output)["hookSpecificOutput"]["permissionDecision"]
except (ValueError, KeyError, TypeError):
    decision = "invalid output" if output.strip() else "no decision"
print(f"elapsed={elapsed:.3f}s, decision={decision}, timed_out={timed_out}, exit={hook.returncode}")
sys.exit(0 if hook.returncode == 0 and decision == "deny" and not timed_out and elapsed <= limit else 1)
PYTHON
); then
    PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC}: 100 KB single-line substitution body denies within 10s (#16138): $_pc_100k_result"
else
    FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}: 100 KB single-line substitution body denies within 10s (#16138): $_pc_100k_result"
fi
if [[ "${1:-}" == --timing-only ]]; then
    rm -rf "$PC_REPO" "$PC_REGISTRY_DIR"
    print_summary
fi

PC_WT="$PC_REPO/.loom/worktrees/issue-1"
git -C "$PC_REPO" branch other >/dev/null 2>&1
DEFAULT_BR=$(git -C "$PC_REPO" symbolic-ref --short HEAD)
# The guard exempts only main/master as "return to default branch".
if [[ "$DEFAULT_BR" != "main" && "$DEFAULT_BR" != "master" ]]; then
    git -C "$PC_REPO" branch -m main >/dev/null 2>&1
    DEFAULT_BR=main
fi
# A tracked, present file (a `git checkout <path>` restore target) and a
# tracked file deleted from the worktree (the classic restore shape): both
# must stay allowed when a checkout target is not a ref (#14973).
echo present > "$PC_REPO/somefile"
git -C "$PC_REPO" add somefile
echo gone > "$PC_REPO/gonefile"
git -C "$PC_REPO" add gonefile
# #15003: quoted pathspec targets ('*.md'), quoted paths with spaces (present
# AND deleted-from-worktree tracked), and a tracked file literally named `-`
# (git still treats a bare `git checkout -` as the ${-1} switch even when that
# file exists — only `git checkout -- -` restores it).
echo doc > "$PC_REPO/doc.md"
git -C "$PC_REPO" add doc.md
echo present > "$PC_REPO/space file"
git -C "$PC_REPO" add "space file"
echo gone > "$PC_REPO/space gone"
git -C "$PC_REPO" add "space gone"
# Keep literal quoting and expansion distinguishable in the path probe.
PC_NOTES="release 'v2' notes.md"
touch "$PC_REPO/$PC_NOTES" "$PC_REPO/"'$UNBOUND' "$PC_REPO/"'prices$.md' "$PC_REPO/"'prices$1.md'
git -C "$PC_REPO" add -- "$PC_NOTES" '$UNBOUND' 'prices$.md' 'prices$1.md'
echo dash > "$PC_REPO/-"
git -C "$PC_REPO" add ./-
git -C "$PC_REPO" -c user.email=loom@test -c user.name=loom \
    commit -q -m files >/dev/null 2>&1
rm "$PC_REPO/gonefile"
rm "$PC_REPO/space gone"

# --- DENY in the primary checkout during an agent step ---
assert_deny_env "git commit in primary is denied" "$AGENT" "git commit -m x" "$PC_REPO"
assert_deny_env "git checkout -b in primary is denied" "$AGENT" "git checkout -b x" "$PC_REPO"
assert_deny_env "git checkout -B (non-default) in primary is denied" "$AGENT" "git checkout -B x origin/main" "$PC_REPO"
assert_deny_env "git switch <branch> in primary is denied" "$AGENT" "git switch other" "$PC_REPO"
assert_deny_env "git switch -c in primary is denied" "$AGENT" "git switch -c x" "$PC_REPO"
assert_deny_env "git checkout <branch> in primary is denied" "$AGENT" "git checkout other" "$PC_REPO"
assert_deny_env "git checkout --detach in primary is denied" "$AGENT" "git checkout --detach" "$PC_REPO"
assert_deny_env "git checkout <sha> (detached) in primary is denied" "$AGENT" \
    "git checkout $(git -C "$PC_REPO" rev-parse HEAD)" "$PC_REPO"
assert_deny_env "git -C <primary> commit from a worktree cwd is denied" "$AGENT" \
    "git -C $PC_REPO commit -m x" "$PC_WT"
assert_deny_env "cd <primary> && git commit from a worktree cwd is denied" "$AGENT" \
    "cd $PC_REPO && git commit -m x" "$PC_WT"
assert_deny_env "LOOM_WORKTREE_PATH also marks an agent step" "LOOM_WORKTREE_PATH=$PC_WT" \
    "git commit -m x" "$PC_REPO"

# --- #14973: a ref the same command creates (fetch :<ref> chains), and gh pr checkout ---
assert_deny_env "git fetch :prN && git checkout prN in primary is denied" "$AGENT" \
    "git fetch origin pull/7/head:pr7 && git checkout pr7" "$PC_REPO"
assert_deny_env "git fetch :refs/review/prN && git checkout refs/review/prN in primary is denied" "$AGENT" \
    "git fetch origin pull/7/head:refs/review/pr7 && git checkout refs/review/pr7" "$PC_REPO"
assert_deny_env "git checkout FETCH_HEAD chained after a fetch in primary is denied" "$AGENT" \
    "git fetch origin main && git checkout FETCH_HEAD" "$PC_REPO"
assert_deny_env "git checkout of a target that is no ref and no path in primary is denied" "$AGENT" \
    "git checkout nosuchref" "$PC_REPO"
assert_deny_env "git -C <primary> fetch-chain from a worktree cwd is denied" "$AGENT" \
    "git -C $PC_REPO fetch origin pull/7/head:pr7 && git -C $PC_REPO checkout pr7" "$PC_WT"
assert_deny_env "gh pr checkout in primary is denied" "$AGENT" "gh pr checkout 7" "$PC_REPO"
assert_deny_env "cd <primary> && gh pr checkout from a worktree cwd is denied" "$AGENT" \
    "cd $PC_REPO && gh pr checkout 7" "$PC_WT"
assert_allow_env "gh pr checkout inside a worktree is allowed" "$AGENT" "gh pr checkout 7" "$PC_WT"
assert_allow_env "quoted text mentioning gh pr checkout is inert" "$AGENT" "echo 'gh pr checkout 7'" "$PC_REPO"
assert_allow_env "operator session gh pr checkout (no agent env) is untouched" "" "gh pr checkout 7" "$PC_REPO"
pc_run "git commit -m x" "$PC_REPO" "$AGENT"
pc_check deny "deny names worktree.sh and the toggle" "git commit -m x" \
    'worktree.sh <issue-number>' 'guards.primaryCheckoutMutation'

# --- #16475: the scanner feeds awk the shell's newline-separated keyword and
# builtin list. BSD awk (macOS) refuses a newline in a `-v` value, so that list
# must not travel by `-v`: an awk with exactly that refusal has to see the deny.
# Sourced via BASH_ENV (never exec'd from /tmp) so this also runs cleanly on a
# noexec temp mount.
PC_STRICT_AWK="$PC_REGISTRY_DIR/strict-awk.bash"
cat >"$PC_STRICT_AWK" <<'EOF'
awk() {
    local want=0 arg val
    for arg in "$@"; do
        if [[ "$want" -eq 1 || "$arg" == -v*=* ]]; then
            val="${arg#*=}"
            if [[ "$val" == *$'\n'* ]]; then
                echo "awk: newline in string ${val}... at source line 1" >&2
                return 2
            fi
        fi
        want=0
        [[ "$arg" == -v ]] && want=1
    done
    command awk "$@"
}
EOF
pc_verdict deny "the deny survives an awk that refuses a newline in a -v value (BSD awk, macOS)" \
    "git commit -m x" "$PC_REPO" "$AGENT" "BASH_ENV=$PC_STRICT_AWK"
rm -f "$PC_STRICT_AWK"
unset PC_STRICT_AWK

# --- DENY (#15505): the mutation inside a LIVE command substitution ---
# `$( ... )` and backticks run their body as a command, in a subshell that has
# the parent's cwd, wherever they sit. Single-quoted literals below need no
# escaping and cannot run anything while this suite loads.
assert_deny_env "substitution inside double quotes: echo (git commit) in primary is denied" "$AGENT" \
    'echo "$(git commit -m z)"' "$PC_REPO"
assert_deny_env "unquoted substitution after echo in primary is denied" "$AGENT" \
    'echo $(git commit -m z)' "$PC_REPO"
assert_deny_env "assignment capture x=(git commit) in primary is denied" "$AGENT" \
    'x=$(git commit -m z)' "$PC_REPO"
assert_deny_env "backtick substitution inside double quotes in primary is denied" "$AGENT" \
    'echo "`git commit -m z`"' "$PC_REPO"
assert_deny_env "backtick substitution with an inner quoted argument in primary is denied" "$AGENT" \
    'echo "`git commit -m "a b"`"' "$PC_REPO"
assert_deny_env "substitution at top level in primary is denied" "$AGENT" \
    '$(git commit -m z)' "$PC_REPO"
assert_deny_env "substitution holding git checkout <branch> in primary is denied" "$AGENT" \
    'echo "$(git checkout other)"' "$PC_REPO"
assert_deny_env "substitution holding gh pr checkout in primary is denied" "$AGENT" \
    'echo "$(gh pr checkout 7)"' "$PC_REPO"
assert_deny_env "substitution as an if-condition in primary is denied" "$AGENT" \
    'if $(git commit -m z); then echo y; fi' "$PC_REPO"
assert_deny_env "nested substitution in primary is denied" "$AGENT" \
    'echo "$(echo "$(git commit -m z)")"' "$PC_REPO"
assert_deny_env "a substitution earlier on the line survives an arithmetic expansion later on it" "$AGENT" \
    'x=$(git checkout other); y=$(( $(printf 1) + 1 ))' "$PC_REPO"
assert_deny_env "single quotes inside double quotes are literal, so the substitution is live" "$AGENT" \
    "echo \"note '\$(git commit -m z)'\"" "$PC_REPO"
assert_deny_env "substitution with git -C <primary> commit from a worktree cwd is denied" "$AGENT" \
    "echo \"\$(git -C $PC_REPO commit -m z)\"" "$PC_WT"

# The body runs in the cwd in effect WHERE it appears, and its own cd stays in
# the subshell.
assert_deny_env "cd <primary> then a substitution, from a worktree cwd, is denied" "$AGENT" \
    "cd $PC_REPO && echo \"\$(git commit -m z)\"" "$PC_WT"
assert_deny_env "cd <worktree> then a substitution that cd's to <primary> is denied" "$AGENT" \
    "cd $PC_WT && echo \"\$(cd $PC_REPO && git commit -m z)\"" "$PC_REPO"
assert_deny_env "cd <worktree> then a substitution with git -C <primary> is denied" "$AGENT" \
    "cd $PC_WT && echo \"\$(git -C $PC_REPO commit -m z)\"" "$PC_REPO"
assert_deny_env "a cd inside a body that shares its line with the mutation is kept" "$AGENT" \
    "cd $PC_WT && echo \"\$(cd $PC_REPO && git commit -m z)\"" "$PC_WT"

# Heredoc bodies: a QUOTED delimiter makes the body literal; an unquoted one
# does not (the shell expands it, even inside single quotes in the body).
PC_NL=$'\n'
PC_TAB=$'\t'
assert_deny_env "substitution in an unquoted-delimiter heredoc body is denied" "$AGENT" \
    "cat <<EOF${PC_NL}x=\$(git commit -m z)${PC_NL}EOF" "$PC_REPO"
assert_deny_env "single-quoted substitution in an unquoted-delimiter heredoc body is denied" "$AGENT" \
    "cat <<EOF${PC_NL}x='\$(git commit -m z)'${PC_NL}EOF" "$PC_REPO"
assert_deny_env "a substitution after a quoted heredoc closes is live again" "$AGENT" \
    "cat <<'EOF'${PC_NL}x=\$(git commit -m z)${PC_NL}EOF${PC_NL}echo \"\$(git commit -m z)\"" "$PC_REPO"

# --- ALLOW controls (#15505): inert text and read-only captures ---
assert_allow_env "read-only capture x=(git rev-parse HEAD) in primary is allowed" "$AGENT" \
    'x=$(git rev-parse HEAD)' "$PC_REPO"
assert_allow_env "read-only capture echo (git status) in primary is allowed" "$AGENT" \
    'echo "$(git status)"' "$PC_REPO"
assert_allow_env "read-only capture echo (git log -1) in primary is allowed" "$AGENT" \
    'echo "$(git log -1)"' "$PC_REPO"
assert_allow_env "read-only backtick capture in primary is allowed" "$AGENT" \
    'x=`git rev-parse HEAD`' "$PC_REPO"
assert_allow_env "read-only capture holding a pipe into a non-git command is allowed" "$AGENT" \
    'echo "$(git log --oneline | grep commit)"' "$PC_REPO"
assert_allow_env "a left shift in an arithmetic expansion does not open a heredoc" "$AGENT" \
    "x=\$(( 1 << shift ))${PC_NL}echo '\$(git commit -m z)'" "$PC_REPO"
assert_allow_env "single-quoted substitution text is inert" "$AGENT" \
    "echo '\$(git commit -m z)'" "$PC_REPO"
assert_allow_env "single-quoted backtick text is inert" "$AGENT" \
    "echo '\`git commit -m z\`'" "$PC_REPO"
assert_allow_env "backslash-escaped substitution in double quotes is inert" "$AGENT" \
    'echo "\$(git commit -m z)"' "$PC_REPO"
assert_allow_env "git commit -m (date) inside a worktree is allowed" "$AGENT" \
    "git commit -m \"\$(date)\"" "$PC_WT"
assert_allow_env "cd <worktree> then a substitution runs in the worktree and is allowed" "$AGENT" \
    "cd $PC_WT && echo \"\$(git commit -m z)\"" "$PC_REPO"
assert_allow_env "substitution in a quoted-delimiter heredoc body is inert" "$AGENT" \
    "cat <<'EOF'${PC_NL}x=\$(git commit -m z)${PC_NL}EOF" "$PC_REPO"
assert_allow_env "substitution in a dash-form quoted-delimiter heredoc body is inert" "$AGENT" \
    "cat <<-'EOF'${PC_NL}${PC_TAB}x=\$(git commit -m z)${PC_NL}${PC_TAB}EOF" "$PC_REPO"
assert_allow_env "body-comment heredoc idiom with inert text, then nothing chained, is allowed" "$AGENT" \
    "gh pr comment 7 --body \"\$(cat <<'EOF'${PC_NL}x=\$(git commit -m z)${PC_NL}EOF${PC_NL})\"" "$PC_REPO"
assert_allow_env "multi-line single-quoted example text is inert" "$AGENT" \
    "printf '%s\\n' 'Example:${PC_NL}x=\$(git commit -m z)'" "$PC_REPO"
assert_allow_env "an escaped apostrophe inside an ANSI-C string does not end it" "$AGENT" \
    "printf '%s\\n' \$'can\\'t run \$(git commit -m z)'" "$PC_REPO"
assert_allow_env "a here-string operator is not a heredoc opener" "$AGENT" \
    "cat <<<word${PC_NL}printf '%s\\n' '\$(git commit -m z)'" "$PC_REPO"
assert_allow_env "a backslash-quoted heredoc delimiter makes a quoted heredoc" "$AGENT" \
    "cat <<\\EOF${PC_NL}x=\$(git commit -m z)${PC_NL}EOF" "$PC_REPO"
assert_allow_env "a partly quoted heredoc delimiter makes a quoted heredoc" "$AGENT" \
    "cat <<E'OF'${PC_NL}x=\$(git commit -m z)${PC_NL}EOF" "$PC_REPO"
assert_allow_env "a quoted heredoc delimiter containing a dash is read whole" "$AGENT" \
    "cat <<'END-DOC'${PC_NL}x=\$(git commit -m z)${PC_NL}END-DOC" "$PC_REPO"
assert_allow_env "a heredoc data line with a trailing blank is not the terminator" "$AGENT" \
    "cat <<'EOF'${PC_NL}EOF ${PC_NL}x=\$(git commit -m z)${PC_NL}EOF" "$PC_REPO"
assert_allow_env "two quoted heredocs on one command: example in the second body" "$AGENT" \
    "cat <<'A' <<'B'${PC_NL}one${PC_NL}A${PC_NL}x=\$(git commit -m z)${PC_NL}B" "$PC_REPO"
assert_deny_env "live substitution after a multi-line single-quoted argument is still denied" "$AGENT" \
    "printf '%s\\n' 'a${PC_NL}b'${PC_NL}x=\$(git commit -m z)" "$PC_REPO"
assert_deny_env "live substitution after a closed ANSI-C string is still denied" "$AGENT" \
    "printf '%s\\n' \$'a\\'b'; x=\$(git commit -m z)" "$PC_REPO"
assert_deny_env "unquoted heredoc after a here-string keeps its live substitution" "$AGENT" \
    "cat <<<word <<EOF${PC_NL}x=\$(git commit -m z)${PC_NL}EOF" "$PC_REPO"
assert_deny_env "second heredoc is unquoted: its live substitution is denied" "$AGENT" \
    "cat <<'A' <<B${PC_NL}one${PC_NL}A${PC_NL}x=\$(git commit -m z)${PC_NL}B" "$PC_REPO"
assert_allow_env "operator session substitution (no agent env) is untouched" "" \
    'x=$(git commit -m z)' "$PC_REPO"

# --- #15523 gap 1: a guarded command that does not START its segment ---
# The resolver judged a segment by its first word, so `then git commit -m z`
# and `timeout 5 git commit -m z` were no record at all, and each of them
# parks the primary checkout exactly as the bare form does. The command word
# is looked for past the shell keywords and the command launchers -- with the
# options those carry -- from the one list index_mutation_unisolated() skips
# by (cmd_is_prefix). A process substitution runs its body like a command
# substitution does. Every primary row has a worktree control.
assert_deny_env "git commit after if/then in primary is denied" "$AGENT" \
    "if true; then git commit -m z; fi" "$PC_REPO"
assert_deny_env "git commit after else in primary is denied" "$AGENT" \
    "if false; then echo n; else git commit -m z; fi" "$PC_REPO"
assert_deny_env "git commit in a for loop body in primary is denied" "$AGENT" \
    "for f in a; do git commit -m z; done" "$PC_REPO"
assert_deny_env "git commit in a while loop body in primary is denied" "$AGENT" \
    "while true; do git commit -m z; break; done" "$PC_REPO"
assert_deny_env "negated git commit in primary is denied" "$AGENT" "! git commit -m z" "$PC_REPO"
assert_deny_env "time git commit in primary is denied" "$AGENT" "time git commit -m z" "$PC_REPO"
assert_deny_env "time -p git commit in primary is denied" "$AGENT" "time -p git commit -m z" "$PC_REPO"
assert_deny_env "nohup git commit in primary is denied" "$AGENT" "nohup git commit -m z" "$PC_REPO"
assert_deny_env "command git commit in primary is denied" "$AGENT" "command git commit -m z" "$PC_REPO"
assert_deny_env "nice -n 10 git commit in primary is denied" "$AGENT" "nice -n 10 git commit -m z" "$PC_REPO"
assert_deny_env "timeout 5 git commit in primary is denied" "$AGENT" "timeout 5 git commit -m z" "$PC_REPO"
assert_deny_env "timeout --signal=TERM 5s git commit in primary is denied" "$AGENT" \
    "timeout --signal=TERM 5s git commit -m z" "$PC_REPO"
assert_deny_env "env -u K V=1 git commit in primary is denied" "$AGENT" "env -u K V=1 git commit -m z" "$PC_REPO"
assert_deny_env "sudo -u x git commit in primary is denied" "$AGENT" "sudo -u x git commit -m z" "$PC_REPO"
assert_deny_env "sudo -E env A=1 git commit in primary is denied" "$AGENT" "sudo -E env A=1 git commit -m z" "$PC_REPO"
assert_deny_env "xargs -I{} git commit in primary is denied" "$AGENT" "xargs -I{} git commit -m z <<< a" "$PC_REPO"
assert_deny_env "time git switch <branch> in primary is denied" "$AGENT" "time git switch other" "$PC_REPO"
assert_deny_env "nohup gh pr checkout in primary is denied" "$AGENT" "nohup gh pr checkout 7" "$PC_REPO"
assert_deny_env "timeout 5 git -C <primary> commit from a worktree cwd is denied" "$AGENT" \
    "timeout 5 git -C $PC_REPO commit -m z" "$PC_WT"
assert_deny_env "git commit inside a process substitution in primary is denied" "$AGENT" \
    "diff <(git commit -m z) f" "$PC_REPO"
assert_deny_env "git commit inside an output process substitution in primary is denied" "$AGENT" \
    "cat > >(git commit -m z)" "$PC_REPO"
assert_deny_env "git commit in a process substitution that cd's to <primary> is denied" "$AGENT" \
    "cd $PC_WT && diff <(cd $PC_REPO && git commit -m z) f" "$PC_WT"
# The same shapes stay allowed inside a linked worktree.
assert_allow_env "git commit after if/then inside a worktree is allowed" "$AGENT" \
    "if true; then git commit -m z; fi" "$PC_WT"
assert_allow_env "git commit in a for loop body inside a worktree is allowed" "$AGENT" \
    "for f in a; do git commit -m z; done" "$PC_WT"
assert_allow_env "git commit in a while loop body inside a worktree is allowed" "$AGENT" \
    "while true; do git commit -m z; break; done" "$PC_WT"
assert_allow_env "time git commit inside a worktree is allowed" "$AGENT" "time git commit -m z" "$PC_WT"
assert_allow_env "nohup git commit inside a worktree is allowed" "$AGENT" "nohup git commit -m z" "$PC_WT"
assert_allow_env "command git commit inside a worktree is allowed" "$AGENT" "command git commit -m z" "$PC_WT"
assert_allow_env "nice -n 10 git commit inside a worktree is allowed" "$AGENT" "nice -n 10 git commit -m z" "$PC_WT"
assert_allow_env "timeout 5 git commit inside a worktree is allowed" "$AGENT" "timeout 5 git commit -m z" "$PC_WT"
assert_allow_env "xargs -I{} git commit inside a worktree is allowed" "$AGENT" \
    "xargs -I{} git commit -m z <<< a" "$PC_WT"
assert_allow_env "git commit inside a process substitution inside a worktree is allowed" "$AGENT" \
    "diff <(git commit -m z) f" "$PC_WT"
assert_allow_env "cd <worktree> && time git commit from the primary cwd is allowed" "$AGENT" \
    "cd $PC_WT && time git commit -m z" "$PC_REPO"
assert_allow_env "cd <worktree> && timeout 5 git commit from the primary cwd is allowed" "$AGENT" \
    "cd $PC_WT && timeout 5 git commit -m z" "$PC_REPO"
# What precedes the command word is data when it is quoted, a launcher may
# run something else, and an interpreter argument stays out of scope (#14973).
assert_allow_env "double-quoted text naming a keyword before git commit is inert" "$AGENT" \
    "echo \"then git commit -m z\"" "$PC_REPO"
assert_allow_env "single-quoted text naming a launcher before git commit is inert" "$AGENT" \
    "echo 'timeout 5 git commit -m z'" "$PC_REPO"
assert_allow_env "double-quoted text naming a process substitution is inert" "$AGENT" \
    "echo \"<(git commit -m z)\"" "$PC_REPO"
assert_allow_env "an argument of a plain command does not become the command word" "$AGENT" \
    "echo time git commit -m z" "$PC_REPO"
assert_allow_env "xargs running another command is allowed" "$AGENT" \
    "xargs -I{} echo git commit -m z <<< a" "$PC_REPO"
assert_allow_env "read-only git behind a launcher is allowed" "$AGENT" "timeout 5 git status" "$PC_REPO"
assert_allow_env "git commit help behind a launcher is allowed" "$AGENT" "timeout 5 git commit -h" "$PC_REPO"
assert_allow_env "bash -c carrying git commit stays out of scope (#14973)" "$AGENT" \
    "bash -c 'git commit -m z'" "$PC_REPO"

# --- #916: the command word and the subcommand under quotes ---
# Quote removal makes `"git" commit -m z` and `'git' commit -m z` the same
# command as `git commit -m z`, and `git "commit" -m z` the same subcommand.
# The trigger pre-filter wanted a blank directly behind the `git` word, and
# resolve_primary_mutations() compared the quoted token itself, so neither was
# a record and both were allowed in the primary. The pre-filter now admits a
# quote character on either side of `git`, `gh`, `pr` and `checkout`, and the
# resolver reads the command word, the subcommand and the `cd` after quote
# removal. Every primary row has a worktree control.
assert_deny_env "\"git\" commit in primary is denied" "$AGENT" '"git" commit -m z' "$PC_REPO"
assert_deny_env "'git' commit in primary is denied" "$AGENT" "'git' commit -m z" "$PC_REPO"
assert_deny_env "\"git\" \"commit\" in primary is denied" "$AGENT" '"git" "commit" -m z' "$PC_REPO"
assert_deny_env "git \"commit\" in primary is denied" "$AGENT" 'git "commit" -m z' "$PC_REPO"
assert_deny_env "git 'commit' in primary is denied" "$AGENT" "git 'commit' -m z" "$PC_REPO"
assert_deny_env "\"git\" switch <branch> in primary is denied" "$AGENT" '"git" switch other' "$PC_REPO"
assert_deny_env "'git' switch <branch> in primary is denied" "$AGENT" "'git' switch other" "$PC_REPO"
assert_deny_env "\"git\" checkout <branch> in primary is denied" "$AGENT" '"git" checkout other' "$PC_REPO"
assert_deny_env "'git' checkout -b in primary is denied" "$AGENT" "'git' checkout -b x" "$PC_REPO"
assert_deny_env "git \"checkout\" <branch> in primary is denied" "$AGENT" 'git "checkout" other' "$PC_REPO"
assert_deny_env "\"git\" checkout --detach in primary is denied" "$AGENT" '"git" checkout --detach' "$PC_REPO"
assert_deny_env "\"gh\" pr checkout in primary is denied" "$AGENT" '"gh" pr checkout 7' "$PC_REPO"
assert_deny_env "'gh' pr checkout in primary is denied" "$AGENT" "'gh' pr checkout 7" "$PC_REPO"
assert_deny_env "\"gh\" \"pr\" checkout in primary is denied" "$AGENT" '"gh" "pr" checkout 7' "$PC_REPO"
assert_deny_env "gh \"pr\" checkout in primary is denied" "$AGENT" 'gh "pr" checkout 7' "$PC_REPO"
assert_deny_env "gh pr \"checkout\" in primary is denied" "$AGENT" 'gh pr "checkout" 7' "$PC_REPO"
assert_deny_env "\"gh\" with a global flag before pr checkout in primary is denied" "$AGENT" \
    '"gh" -R 2AMLogic/loom pr checkout 7' "$PC_REPO"
assert_deny_env "\"git\" -C <primary> commit from a worktree cwd is denied" "$AGENT" \
    "\"git\" -C $PC_REPO commit -m z" "$PC_WT"
assert_deny_env "cd <primary> && \"git\" commit from a worktree cwd is denied" "$AGENT" \
    "cd $PC_REPO && \"git\" commit -m z" "$PC_WT"
assert_deny_env "a later substitution does not hide a quoted command word" "$AGENT" \
    '"git" commit -m "$(date)"' "$PC_REPO"
# A parameterized command word behind env stays unknown: pcm_cmdidx() and
# pcm_seg() decode it the same way, so it is not misread as git (PR #923).
assert_allow_env "env \"\$X\" with X=cd is not read as git" "$AGENT" \
    'X=cd; env "$X" commit; echo "git commit"' "$PC_REPO"
assert_allow_env "env \"\$X\" with X=gh is not read as git" "$AGENT" \
    'X=gh; env "$X" commit; echo "git commit"' "$PC_REPO"
assert_allow_env "env \"\$X\" checkout -b with X=cd is not read as git" "$AGENT" \
    'X=cd; env "$X" checkout -b feat2; echo "git commit"' "$PC_REPO"
assert_deny_env "env \"git\" commit in primary is still denied" "$AGENT" \
    'env "git" commit -m z' "$PC_REPO"
# Where the command word may stand is unchanged: past a keyword or a launcher,
# in a process substitution, and inside a LIVE command substitution (#15505).
assert_deny_env "\"git\" commit after if/then in primary is denied" "$AGENT" \
    "if true; then \"git\" commit -m z; fi" "$PC_REPO"
assert_deny_env "time 'git' commit in primary is denied" "$AGENT" "time 'git' commit -m z" "$PC_REPO"
assert_deny_env "command \"git\" commit in primary is denied" "$AGENT" 'command "git" commit -m z' "$PC_REPO"
assert_deny_env "timeout 5 'git' commit in primary is denied" "$AGENT" "timeout 5 'git' commit -m z" "$PC_REPO"
assert_deny_env "\"git\" commit inside a process substitution in primary is denied" "$AGENT" \
    'diff <("git" commit -m z) f' "$PC_REPO"
assert_deny_env "quoted command word inside a double-quoted substitution is denied" "$AGENT" \
    'echo "$("git" commit -m z)"' "$PC_REPO"
assert_deny_env "quoted subcommand inside an unquoted substitution is denied" "$AGENT" \
    'echo $(git "commit" -m z)' "$PC_REPO"
assert_deny_env "quoted command word inside a backtick substitution is denied" "$AGENT" \
    'echo "`"git" commit -m z`"' "$PC_REPO"
assert_deny_env "quoted command word in a substitution that is an if-condition is denied" "$AGENT" \
    "if \$('git' commit -m z); then echo y; fi" "$PC_REPO"
# A quoted `cd` is the builtin too, so it names the checkout the mutation runs
# in. It used to be skipped: a quoted cd to <primary> left the commit recorded
# against the worktree cwd and was allowed.
assert_deny_env "\"cd\" <primary> && git commit from a worktree cwd is denied" "$AGENT" \
    "\"cd\" $PC_REPO && git commit -m z" "$PC_WT"
assert_deny_env "'cd' <primary> && \"git\" commit from a worktree cwd is denied" "$AGENT" \
    "'cd' $PC_REPO && \"git\" commit -m z" "$PC_WT"
assert_deny_env "\"cd\" \"<primary>\" && git commit from a worktree cwd is denied" "$AGENT" \
    "\"cd\" \"$PC_REPO\" && git commit -m z" "$PC_WT"
assert_deny_env "time \"cd\" <primary> && git commit from a worktree cwd is denied" "$AGENT" \
    "time \"cd\" $PC_REPO && git commit -m z" "$PC_WT"
assert_deny_env "a quoted cd to <primary> inside a substitution from a worktree cwd is denied" "$AGENT" \
    "echo \"\$(\"cd\" $PC_REPO && git commit -m z)\"" "$PC_WT"
assert_deny_env "env \"cd\" <worktree> is not the builtin: the commit stays in the primary" "$AGENT" \
    "env \"cd\" $PC_WT && git commit -m z" "$PC_REPO"
assert_deny_env "timeout 5 \"cd\" <worktree> is not the builtin: the commit stays in the primary" "$AGENT" \
    "timeout 5 \"cd\" $PC_WT && git commit -m z" "$PC_REPO"
# The same shapes inside a linked worktree, and a quoted cd into one.
assert_allow_env "\"git\" commit inside a worktree is allowed" "$AGENT" '"git" commit -m x' "$PC_WT"
assert_allow_env "git 'commit' inside a worktree is allowed" "$AGENT" "git 'commit' -m x" "$PC_WT"
assert_allow_env "'git' switch <branch> inside a worktree is allowed" "$AGENT" "'git' switch other" "$PC_WT"
assert_allow_env "\"git\" checkout -b inside a worktree is allowed" "$AGENT" '"git" checkout -b y' "$PC_WT"
assert_allow_env "\"gh\" pr checkout inside a worktree is allowed" "$AGENT" '"gh" pr checkout 7' "$PC_WT"
assert_allow_env "cd <worktree> && \"git\" commit from primary cwd is allowed" "$AGENT" \
    "cd $PC_WT && \"git\" commit -m x" "$PC_REPO"
assert_allow_env "cd <worktree> && a quoted command word in a substitution is allowed" "$AGENT" \
    "cd $PC_WT && echo \"\$(\"git\" commit -m z)\"" "$PC_REPO"
assert_allow_env "\"cd\" <worktree> && git commit from primary cwd is allowed" "$AGENT" \
    "\"cd\" $PC_WT && git commit -m x" "$PC_REPO"
assert_allow_env "\"cd\" \"<worktree>\" && \"git\" commit from primary cwd is allowed" "$AGENT" \
    "\"cd\" \"$PC_WT\" && \"git\" commit -m x" "$PC_REPO"
assert_allow_env "time 'cd' <worktree> && git commit from primary cwd is allowed" "$AGENT" \
    "time 'cd' $PC_WT && git commit -m x" "$PC_REPO"
assert_allow_env "\"cd\" <worktree> in a while condition moves the loop body" "$AGENT" \
    "while \"cd\" $PC_WT; do git commit -m z; break; done" "$PC_REPO"
assert_allow_env "a quoted cd to <worktree> inside a substitution from the primary cwd is allowed" "$AGENT" \
    "echo \"\$(\"cd\" $PC_WT && git commit -m z)\"" "$PC_REPO"
assert_allow_env "env \"cd\" <worktree> is not the builtin: a worktree commit after it is allowed" "$AGENT" \
    "env \"cd\" $PC_WT && git commit -m z" "$PC_WT"
# Legitimate primary-clone shapes, spelled with the command word quoted.
assert_allow_env "\"git\" checkout main in primary is allowed" "$AGENT" '"git" checkout main' "$PC_REPO"
assert_allow_env "\"git\" checkout 'main' (quoted default branch) is allowed" "$AGENT" \
    "\"git\" checkout 'main'" "$PC_REPO"
assert_allow_env "git \"switch\" main in primary is allowed" "$AGENT" 'git "switch" main' "$PC_REPO"
assert_allow_env "\"git\" checkout -B main origin/main is allowed" "$AGENT" \
    '"git" checkout -B main origin/main' "$PC_REPO"
assert_allow_env "\"git\" checkout -- <file> restore is allowed" "$AGENT" '"git" checkout -- somefile' "$PC_REPO"
assert_allow_env "git \"checkout\" <path> (not a ref) is allowed" "$AGENT" 'git "checkout" somefile' "$PC_REPO"
assert_allow_env "\"git\" checkout of a tracked file deleted from the worktree is allowed" "$AGENT" \
    '"git" checkout gonefile' "$PC_REPO"
assert_allow_env "\"git\" checkout \"<path with spaces>\" is allowed" "$AGENT" '"git" checkout "space file"' "$PC_REPO"
assert_allow_env "\"git\" checkout '<quoted pathspec>' is allowed" "$AGENT" "\"git\" checkout '*.md'" "$PC_REPO"
assert_allow_env "\"git\" commit -h is allowed" "$AGENT" '"git" commit -h' "$PC_REPO"
assert_allow_env "git \"commit\" --help is allowed" "$AGENT" 'git "commit" --help' "$PC_REPO"
# Quoted text that is not one of those words stays inert, wherever a quote
# now lets it past the pre-filter.
assert_allow_env "single-quoted text mentioning a quoted git commit is inert" "$AGENT" \
    "echo '\"git\" commit -m x'" "$PC_REPO"
assert_allow_env "double-quoted text mentioning a quoted git commit is inert" "$AGENT" \
    'echo "\"git\" commit -m x"' "$PC_REPO"
assert_allow_env "a quoted command word after prose inside single quotes is inert" "$AGENT" \
    "echo 'run \"git\" commit -m x'" "$PC_REPO"
assert_allow_env "a quoted command word after a keyword inside double quotes is inert" "$AGENT" \
    "echo \"then 'git' commit -m z\"" "$PC_REPO"
assert_allow_env "quoted text mentioning a quoted gh checkout is inert" "$AGENT" "echo 'gh pr \"checkout\" 7'" "$PC_REPO"
assert_allow_env "a quoted command word in a grep pattern is inert" "$AGENT" "grep '\"git\" commit' f" "$PC_REPO"
assert_allow_env "a single-quoted assignment value is inert" "$AGENT" "x='\"git\" commit -m z'" "$PC_REPO"
assert_allow_env "a double-quoted assignment value the pre-filter's quote admits is inert" "$AGENT" \
    'X="git commit -m z"' "$PC_REPO"
assert_allow_env "a single-quoted assignment value naming gh pr checkout is inert" "$AGENT" "X='gh pr checkout 7'" "$PC_REPO"
assert_allow_env "a quoted echo carrying a quoted git commit is inert" "$AGENT" '"echo" "\"git\" commit -m x"' "$PC_REPO"
assert_allow_env "single-quoted text inside a live substitution is inert (#15505)" "$AGENT" \
    "echo \"\$(echo '\"git\" commit -m z')\"" "$PC_REPO"
assert_allow_env "single-quoted text with a quoted subcommand inside a live substitution is inert" "$AGENT" \
    "echo \"\$(echo 'git \"commit\" -m z')\"" "$PC_REPO"
assert_allow_env "operator session \"git\" commit (no agent env) is untouched" "" '"git" commit -m x' "$PC_REPO"
# Documentation that quotes the command word is exempt before the resolver
# runs (#15487, #15504), exactly like its bare spelling. Each form's
# executable control still denies.
qcat_doc="cat > $PC_WT/examples.md <<'EOF'
\"git\" commit -m x
| 'gh' pr checkout 7 |
EOF"
qverdict_doc="./.loom/scripts/post-verdict.sh 1 approved abc --body-file - <<'EOF'
| \"git\" commit -m x |
EOF"
qissue_doc="gh issue create --title t --body 'line one
\"git\" checkout nosuchref
'"
qcomment_doc="gh issue comment 1 --body 'line one
\"git\" commit -m z
'"
qpr_doc="gh pr create --title t --body 'line one
\"git\" commit -m z
'"
# A body that itself spells 'git' needs the close-escape-reopen idiom, so the
# literal apostrophes stay part of one inert word.
qcomment_lit_doc="gh issue comment 1 --body 'line one
'\"'\"'git'\"'\"' commit -m z
'"
qci_doc="./.loom/scripts/create-issue.sh --title t --body-file - <<'EOF'
'git' commit -m z
EOF"
assert_allow_env "quoted cat heredoc quotes the command word" "$AGENT" "$qcat_doc" "$PC_REPO"
assert_allow_env "quoted verdict stdin quotes the command word" "$AGENT" "$qverdict_doc" "$PC_REPO"
assert_allow_env "single-quoted multiline gh issue body quotes the command word" "$AGENT" "$qissue_doc" "$PC_REPO"
assert_allow_env "gh issue comment --body quotes the command word" "$AGENT" "$qcomment_doc" "$PC_REPO"
assert_allow_env "gh pr create --body quotes the command word" "$AGENT" "$qpr_doc" "$PC_REPO"
assert_allow_env "a body whose text carries literal apostrophes around git is inert" "$AGENT" "$qcomment_lit_doc" "$PC_REPO"
assert_allow_env "create-issue.sh stdin quotes the command word" "$AGENT" "$qci_doc" "$PC_REPO"
for example in '"git" commit -m z' '"git" switch other' '"git" checkout other' '"gh" pr checkout 7'; do
    assert_allow_env "printf prints a multiline example of $example" "$AGENT" \
        "printf '%s\n' 'Example:
$example
'" "$PC_REPO"
    assert_allow_env "gh pr comment posts a multiline example of $example" "$AGENT" \
        "gh pr comment 7 --body 'Example:
$example
'" "$PC_REPO"
    assert_allow_env "post-comment reads a literal example of $example from stdin" "$AGENT" \
        "./.loom/scripts/post-comment.sh 7 --pr --body-file - <<'EOF'
$example
EOF" "$PC_REPO"
    assert_allow_env "cat prints a quoted heredoc containing $example" "$AGENT" \
        "cat <<'EOF'
$example
EOF" "$PC_REPO"
done
# The same example can be a pattern, a variable value, or pipeline input.
literal_example="Example:
\"git\" commit -m z
"
assert_allow_env "grep searches for a multiline literal pattern" "$AGENT" \
    "grep -F '$literal_example' README.md" "$PC_REPO"
for separator in ' && ' "$PC_NL" '; ' ' || '; do
    assert_allow_env "grep after git status treats a multiline pattern as data ($(printf %q "$separator"))" "$AGENT" \
        "git status --short${separator}grep -F '$literal_example' README.md" "$PC_REPO"
done
assert_allow_env "printf after git status prints a multiline literal" "$AGENT" \
    "git status --short${PC_NL}printf '%s\n' '$literal_example'" "$PC_REPO"
assert_allow_env "sort reads an example from a quoted heredoc" "$AGENT" \
    "sort -u <<'EOF'${PC_NL}${literal_example}EOF" "$PC_REPO"
assert_allow_env "a read-only pipeline can precede a sorted heredoc" "$AGENT" \
    "LC_ALL=C git status --short 2>/dev/null | wc -l && sort --unique <<'EOF'${PC_NL}${literal_example}EOF" "$PC_REPO"
assert_deny_env "a primary checkout before a multiline search still counts" "$AGENT" \
    "git checkout other && grep -F '$literal_example' README.md" "$PC_REPO"
assert_allow_env "a worktree cd before a multiline search applies to the following checkout" "$AGENT" \
    "cd '$PC_WT' && grep -F '$literal_example' README.md; git checkout other" "$PC_REPO"
assert_deny_env "a checkout after git status and a sorted heredoc still counts" "$AGENT" \
    "git status && sort -u <<'EOF'${PC_NL}${literal_example}EOF${PC_NL}git checkout other" "$PC_REPO"
assert_deny_env "a shell reading sorted input keeps its executable scan" "$AGENT" \
    "git status && sort -u <<'EOF' | sh${PC_NL}${literal_example}EOF" "$PC_REPO"
assert_allow_env "a multiline literal assignment is inert" "$AGENT" \
    "example='$literal_example'" "$PC_REPO"
for example in '"git" commit -m z' 'git commit -m z'; do
    sample="Example:${PC_NL}${example}${PC_NL}"
    assignment="v='$sample'"
    assert_allow_env "echo reads an assigned example of $example" "$AGENT" \
        "${assignment}${PC_NL}"'echo "$v"' "$PC_REPO"
    assert_allow_env "wc follows an assigned example of $example" "$AGENT" \
        "${assignment}${PC_NL}wc -l README.md" "$PC_REPO"
    assert_allow_env "echo follows an assigned example of $example after a semicolon" "$AGENT" \
        "$assignment; echo done" "$PC_REPO"
    assert_allow_env "a second assignment follows an assigned example of $example" "$AGENT" \
        "${assignment}${PC_NL}b=2" "$PC_REPO"
    assert_allow_env "grep with a locale prefix searches for $example" "$AGENT" \
        "LC_ALL=C grep -F '$sample' README.md" "$PC_REPO"
    assert_allow_env "a trailing comment after printing $example is inert" "$AGENT" \
        "printf '%s\n' '$sample' # print it" "$PC_REPO"
    assert_allow_env "a leading comment before printing $example is inert" "$AGENT" \
        "# print an example${PC_NL}printf '%s\n' '$sample'" "$PC_REPO"
    assert_allow_env "a comment on the cat opener leaves $example inert" "$AGENT" \
        "cat <<'EOF' # print an example${PC_NL}${sample}EOF" "$PC_REPO"
done
unset assignment sample
assert_allow_env "multiple assignments can prefix a later pipeline stage" "$AGENT" \
    "cat README.md | LC_ALL=C LC_MESSAGES= grep -F '$literal_example'" "$PC_REPO"
assert_allow_env "a hash within a literal pattern stays in the word" "$AGENT" \
    "LC_ALL=C grep -F '# $literal_example' README.md # search" "$PC_REPO"
assert_allow_env "a commented assignment after a quoted heredoc stays inert" "$AGENT" \
    "cat <<'EOF'${PC_NL}text${PC_NL}EOF${PC_NL}v='$literal_example' # example${PC_NL}wc -l README.md" "$PC_REPO"
assert_deny_env "a live commit follows a literal assignment and a comment" "$AGENT" \
    "v='some${PC_NL}notes' # example ends here${PC_NL}git commit -m x" "$PC_REPO"
assert_deny_env "a commented data prefix leaves a following primary checkout visible" "$AGENT" \
    "printf '%s\n' '$literal_example' # print it${PC_NL}git checkout other" "$PC_REPO"
assert_allow_env "a commented data prefix leaves a following worktree checkout visible" "$AGENT" \
    "printf '%s\n' '$literal_example' # print it${PC_NL}cd '$PC_WT' && git checkout other" "$PC_REPO"
assert_deny_env "a live checkout follows the terminator of a commented heredoc" "$AGENT" \
    "cat <<'EOF' # example${PC_NL}${literal_example}EOF${PC_NL}git checkout other" "$PC_REPO"
assert_deny_env "a hash attached to a heredoc delimiter is part of the word" "$AGENT" \
    "cat <<'EOF'#tag${PC_NL}text${PC_NL}EOF#tag${PC_NL}git checkout other${PC_NL}EOF" "$PC_REPO"
assert_deny_env "a shell still receives its input after a locale-prefixed data stage" "$AGENT" \
    "LC_ALL=C printf '%s\n' '$literal_example' | sh" "$PC_REPO"
# Redirections on a data consumer keep its literal argument or heredoc inert.
assert_allow_env "grep with stdin redirected from a file keeps its pattern literal" "$AGENT" \
    "grep -F '$literal_example' < README.md" "$PC_REPO"
assert_allow_env "grep with stderr discarded keeps its pattern literal" "$AGENT" \
    "grep -F '$literal_example' README.md 2>/dev/null" "$PC_REPO"
assert_allow_env "printf with stdout discarded keeps its text literal" "$AGENT" \
    "printf '%s\n' '$literal_example' >/dev/null" "$PC_REPO"
assert_allow_env "sort with stdout discarded reads a quoted heredoc" "$AGENT" \
    "sort -u >/dev/null <<'EOF'${PC_NL}${literal_example}EOF" "$PC_REPO"
assert_allow_env "wc reads a quoted heredoc and discards its output" "$AGENT" \
    "wc -l <<'EOF' >/dev/null${PC_NL}${literal_example}EOF" "$PC_REPO"
assert_deny_env "a redirected search still leaves a later checkout live" "$AGENT" \
    "grep -F '$literal_example' < README.md; git checkout other" "$PC_REPO"
assert_deny_env "a redirected shell stage still sees its input" "$AGENT" \
    "printf '%s\n' '$literal_example' >/dev/null | sh" "$PC_REPO"
# A literal assignment ahead of a read-only Git command stays inert.
assert_allow_env "an assignment before git status keeps its value literal" "$AGENT" \
    "note='$literal_example'; git status --short" "$PC_REPO"
assert_allow_env "an assignment before git diff on the next line keeps its value literal" "$AGENT" \
    "note='$literal_example'${PC_NL}git diff --stat" "$PC_REPO"
assert_allow_env "an assignment prefix on git status keeps its value literal" "$AGENT" \
    "note='$literal_example' git status --short" "$PC_REPO"
assert_deny_env "a live commit after a literal assignment and git status still counts" "$AGENT" \
    "note='$literal_example'; git status --short; git commit -m x" "$PC_REPO"
assert_allow_env "wc counts a quoted heredoc" "$AGENT" \
    "wc -l <<'EOF'${PC_NL}${literal_example}EOF" "$PC_REPO"
assert_allow_env "wc counts multiline printf output" "$AGENT" \
    "printf '%s\n' '$literal_example' | wc -l" "$PC_REPO"
assert_allow_env "wc counts a quoted cat heredoc" "$AGENT" \
    "cat <<'EOF' | wc -l${PC_NL}${literal_example}EOF" "$PC_REPO"
assert_allow_env "two literal data pipelines in a command list are inert" "$AGENT" \
    "echo start && grep -F '$literal_example' README.md; printf '%s\n' '$literal_example' | wc -l" "$PC_REPO"
assert_allow_env "commands after a multiline search pattern still run in the worktree" "$AGENT" \
    "grep -F '$literal_example' README.md; cd '$PC_WT' && git commit -m x" "$PC_REPO"
assert_deny_env "checkout after a multiline search pattern is live" "$AGENT" \
    "grep -F '$literal_example' README.md; git checkout other" "$PC_REPO"
assert_allow_env "a quoted heredoc flows through multiple read-only filters" "$AGENT" \
    "cat <<-'EOF' | grep -F git | wc -l${PC_NL}${literal_example}${PC_TAB}EOF" "$PC_REPO"
assert_deny_env "commit after a data pipeline heredoc is live" "$AGENT" \
    "cat <<'EOF' | wc -l${PC_NL}${literal_example}EOF${PC_NL}git commit -m x" "$PC_REPO"
assert_deny_env "an interpreter at the end of a multiline printf pipeline still sees its input" "$AGENT" \
    "printf '%s\n' '$literal_example' | cat | sh" "$PC_REPO"
unset literal_example
for print_text in "echo" "printf" 'printf "%s\n"' 'printf -- %s'; do
    assert_allow_env "$print_text writes a literal multiline example" "$AGENT" \
        "$print_text 'Example:
\"git\" commit -m z
'" "$PC_REPO"
done
for commenter in "gh pr comment 7" "gh issue comment 7" ".loom/scripts/post-comment.sh 7"; do
    assert_allow_env "$commenter reads quoted examples from stdin" "$AGENT" \
        "$commenter --body-file - <<-'EXAMPLE'
'git' checkout other
EXAMPLE" "$PC_REPO"
    assert_allow_env "$commenter posts an apostrophe in a literal multiline body" "$AGENT" \
        "$commenter --body 'It'\"'\"'s an example:
\"git\" commit -m z
'" "$PC_REPO"
done
assert_deny_env "a live commit after a multiline printf argument is denied" "$AGENT" \
    "printf '%s\n' 'Example:
text'; \"git\" commit -m x" "$PC_REPO"
assert_deny_env "a checkout after a gh pr comment body is denied" "$AGENT" \
    "gh pr comment 7 --body 'Example:
text' && \"git\" checkout other" "$PC_REPO"
assert_deny_env "a commit after the comment stdin terminator is denied" "$AGENT" \
    "./.loom/scripts/post-comment.sh 7 --body-file - <<'EOF'
text
EOF
\"git\" commit -m x" "$PC_REPO"
assert_deny_env "cat piping a quoted example to a shell keeps the executable scan" "$AGENT" \
    "cat <<'EOF' | sh
\"git\" commit -m x
EOF" "$PC_REPO"
assert_deny_env "quoted heredoc fed to bash executes the quoted command word" "$AGENT" \
    "bash <<'EOF'
\"git\" checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "multiline bash -c argument with a quoted command word executes" "$AGENT" \
    "bash -c '
\"git\" checkout nosuchref
'" "$PC_REPO"
assert_deny_env "quoted command word committed after the closing body quote" "$AGENT" \
    "gh issue create --body 'line one
line two' && \"git\" commit -m x" "$PC_REPO"
assert_deny_env "quoted PR checkout after a semicolon" "$AGENT" \
    "gh issue comment 1 --body 'line one
line two'; \"gh\" pr checkout 7" "$PC_REPO"
assert_deny_env "quoted checkout after the heredoc terminator" "$AGENT" \
    "cat > $PC_WT/examples.md <<'EOF'
literal
EOF
\"git\" checkout nosuchref" "$PC_REPO"
unset qcat_doc qverdict_doc qissue_doc qcomment_doc qpr_doc qcomment_lit_doc qci_doc

# --- repo#1072: a cd to a directory that is not there ---
# bash fails a cd to a directory that is not there and leaves the shell where
# it was. The tracker adopted the operand regardless, and the consumer drops a
# record whose cwd does not exist, so from the primary checkout
# `cd <worktree-typo>; git commit` committed on main and was allowed -- as were
# the newline and || forms. A plain literal operand is now resolved against the
# cwd at that point: a directory that is not there makes the cd the no-op it
# is, and what follows is judged from the directory the cd started in. The &&
# list joined to the cd never runs: it keeps the directory the cd named (a
# record against it is dropped, as before), and once that list has ended the
# shell is still where the cd started.
pcm_missing_deny() {   # description, command, subcommand as the deny reason names it
    pc_run "$2" "$PC_REPO" "$AGENT"
    pc_check deny "$1" "Command: $2 (cwd: $PC_REPO)" "$3 " 'during an agent step'
}
PC_MISS="$PC_REPO/.loom/worktrees/issue-999"
for _pcm_op in ';' '||'; do
    pcm_missing_deny "cd <missing worktree> $_pcm_op commit from the primary cwd is denied" \
        "cd $PC_MISS $_pcm_op git commit -m z" "git commit"
    pcm_missing_deny "cd <absolute missing> $_pcm_op commit from the primary cwd is denied" \
        "cd /nonexistent-dir-xyz $_pcm_op git commit -m z" "git commit"
done
unset _pcm_op
pcm_missing_deny "newline-separated: cd <missing worktree>, then a commit on the next line, is denied" \
    "cd $PC_MISS${PC_NL}git commit -m z" "git commit"
pcm_missing_deny "a silenced cd to <missing worktree> is still a failed cd" \
    "cd $PC_MISS 2>/dev/null; git commit -m z" "git commit"
pcm_missing_deny "quoted: cd \"<missing worktree>\"; commit from the primary cwd is denied" \
    "cd \"$PC_MISS\"; git commit -m z" "git commit"
pcm_missing_deny "a tilde operand is expanded before the directory is looked up" \
    "cd ~/nonexistent-dir-xyz; git commit -m z" "git commit"
pcm_missing_deny "dot segments: cd ./.loom/worktrees/./issue-999 from the primary cwd is denied" \
    "cd ./.loom/worktrees/./issue-999; git commit -m z" "git commit"
pcm_missing_deny "a regular file is no directory either" "cd somefile; git commit -m z" "git commit"
# bash walks `X/..` only when X is a directory: the text may point at the
# worktree, the cd still fails.
pcm_missing_deny "a parent step through a directory that is not there is a failed cd" \
    "cd nonexistent/../.loom/worktrees/issue-1; git commit -m z" "git commit"
pcm_missing_deny "a parent step through a file is a failed cd" \
    "cd somefile/../.loom/worktrees/issue-1; git commit -m z" "git commit"
pcm_missing_deny "the parent of a directory that is not there is not reached either" \
    "cd /nonexistent-dir-xyz/..; git commit -m z" "git commit"
assert_allow_env "a parent step through a real directory is taken: .. stays in the worktree" "$AGENT" \
    "cd ..; git commit -m z" "$PC_WT/src"
assert_deny_env "a parent step through a real directory is taken: ../.. from the worktree lands in the primary" "$AGENT" \
    "cd ../..; git commit -m z" "$PC_WT/src"
assert_allow_env "a failed parent step leaves the commit in the directory it started in" "$AGENT" \
    "cd ../nope; git commit -m z" "$PC_WT/src"
pcm_missing_deny "command cd <missing worktree>; commit from the primary cwd is denied" \
    "command cd $PC_MISS; git commit -m z" "git commit"
pcm_missing_deny "time cd <missing worktree>; commit from the primary cwd is denied" \
    "time cd $PC_MISS; git commit -m z" "git commit"
pcm_missing_deny "( ) group: a failed cd inside it leaves the commit in the primary" \
    "(cd $PC_MISS; git commit -m z)" "git commit"
pcm_missing_deny "{ } group: a failed cd inside it leaves the commit in the primary" \
    "{ cd $PC_MISS; git commit -m z; }" "git commit"
pc_run "cd ../issue-999; git commit -m z" "$PC_REPO/.loom/worktrees" "$AGENT"
pc_check deny "parent traversal: cd ../<missing> from a subdirectory of the primary is denied" \
    "Command: cd ../issue-999; git commit -m z (cwd: $PC_REPO/.loom/worktrees)" 'git commit ' 'during an agent step'
pcm_missing_deny "switch after a failed cd is denied" "cd $PC_MISS; git switch other" "git switch"
pcm_missing_deny "checkout -b after a failed cd is denied" "cd $PC_MISS; git checkout -b x" "git checkout"
pcm_missing_deny "gh pr checkout after a failed cd is denied" "cd $PC_MISS; gh pr checkout 7" "gh pr checkout"
# The && list of a failed cd never runs; the command after it runs where the cd
# started.
pcm_missing_deny "a commit after the && list of a failed cd is denied" \
    "cd $PC_MISS && echo hi; git commit -m z" "git commit"
pcm_missing_deny "a commit after || inside the && list of a failed cd is denied" \
    "cd $PC_MISS && echo hi || git commit -m z" "git commit"
pcm_missing_deny "a commit on the next line after the && list of a failed cd is denied" \
    "cd $PC_MISS && echo hi${PC_NL}git commit -m z" "git commit"
pcm_missing_deny "an absolute cd inside the && list of a failed cd did not run" \
    "cd $PC_MISS && cd $PC_REPO; git commit -m z" "git commit"
pcm_missing_deny "a substitution body after a failed cd runs where the cd started" \
    "echo \"\$(cd $PC_MISS; git commit -m z)\"" "git commit"
# The directory the cd started in reaches the command after the dead list
# through every scope that list opens.
pcm_missing_deny "a heredoc inside the && list of a failed cd: the commit after the delimiter is denied" \
    "cd $PC_MISS && cat <<EOF${PC_NL}body${PC_NL}EOF${PC_NL}git commit -m z" "git commit"
pcm_missing_deny "a subshell inside the && list of a failed cd does not carry its directory past it" \
    "cd $PC_MISS && (echo hi); git commit -m z" "git commit"
pcm_missing_deny "a pipeline inside the && list of a failed cd does not carry its directory past it" \
    "cd $PC_MISS && echo hi | cat; git commit -m z" "git commit"
pcm_missing_deny "a backgrounded && list of a failed cd does not move the next command" \
    "cd $PC_MISS && echo hi & git commit -m z" "git commit"
pcm_missing_deny "a failed cd inside the && list of a failed cd does not reset the directory" \
    "cd $PC_MISS && cd /nonexistent-dir-abc && echo hi; git commit -m z" "git commit"
pcm_missing_deny "an assignment inside the && list of a failed cd keeps the list marked" \
    "cd $PC_MISS && x=1; git commit -m z" "git commit"
pcm_missing_deny "a && list of a failed cd that spans lines ends in the directory the cd started in" \
    "cd $PC_MISS &&${PC_NL}echo hi${PC_NL}git commit -m z" "git commit"
pcm_missing_deny "( ) group: the && list of a failed cd inside it is judged the same way" \
    "(cd $PC_MISS && echo hi; git commit -m z)" "git commit"
pcm_missing_deny "a failed cd after a read-only command: the commit after its && list is denied" \
    "echo hi && cd $PC_MISS && echo x; git commit -m z" "git commit"
assert_allow_env "a && list of a failed cd that spans lines still never runs" "$AGENT" \
    "cd $PC_MISS &&${PC_NL}git commit -m z" "$PC_REPO"
assert_allow_env "a failed cd after a read-only command keeps its && verdict" "$AGENT" \
    "echo hi && cd $PC_MISS && git commit -m z" "$PC_REPO"
assert_allow_env "the worktree a cd reached survives a second failed cd" "$AGENT" \
    "cd $PC_MISS; cd $PC_WT; cd $PC_MISS; git commit -m z" "$PC_REPO"
assert_allow_env "a failed cd inside the && list of a failed cd stays dead" "$AGENT" \
    "cd $PC_MISS && (cd /nonexistent-dir-abc && x; git commit -m z)" "$PC_REPO"
# The mirror image: the shell stays in the last directory a cd DID reach.
assert_deny_env "cd <primary>; cd <missing> then commit from a worktree cwd is denied" "$AGENT" \
    "cd $PC_REPO; cd $PC_MISS; git commit -m z" "$PC_WT"
assert_deny_env "cd <primary> && cd <missing>; commit from a worktree cwd is denied" "$AGENT" \
    "cd $PC_REPO && cd $PC_MISS; git commit -m z" "$PC_WT"
# The same shapes stay allowed inside a worktree: the commit lands there.
assert_allow_env "cd <missing worktree>; commit from a worktree cwd is allowed" "$AGENT" \
    "cd $PC_MISS; git commit -m z" "$PC_WT"
assert_allow_env "cd <missing worktree> || commit from a worktree cwd is allowed" "$AGENT" \
    "cd $PC_MISS || git commit -m z" "$PC_WT"
assert_allow_env "newline-separated: cd <missing worktree>, then a commit from a worktree cwd is allowed" "$AGENT" \
    "cd $PC_MISS${PC_NL}git commit -m z" "$PC_WT"
assert_allow_env "the last directory a cd reached is the one the commit is judged in" "$AGENT" \
    "cd $PC_WT; cd $PC_MISS; git commit -m z" "$PC_REPO"
assert_allow_env "cd <worktree> && cd <missing>; the commit is judged in the worktree" "$AGENT" \
    "cd $PC_WT && cd $PC_MISS; git commit -m z" "$PC_REPO"
assert_allow_env "( ) group: cd <worktree>; cd <missing>; the commit is judged in the worktree" "$AGENT" \
    "(cd $PC_WT; cd $PC_MISS; git commit -m z)" "$PC_REPO"
assert_allow_env "a later cd to the worktree replaces the failed one" "$AGENT" \
    "cd $PC_MISS; cd $PC_WT; git commit -m z" "$PC_REPO"
assert_allow_env "git -C <worktree> keeps selecting its own directory after a failed cd" "$AGENT" \
    "cd $PC_MISS; git -C $PC_WT commit -m z" "$PC_REPO"
# The && list joined to a failed cd never runs: a commit in it keeps its verdict.
assert_allow_env "control: cd <missing worktree> && commit from the primary cwd is allowed" "$AGENT" \
    "cd $PC_MISS && git commit -m z" "$PC_REPO"
assert_allow_env "control: cd <absolute missing> && commit from the primary cwd is allowed" "$AGENT" \
    "cd /nonexistent-dir-xyz && git commit -m z" "$PC_REPO"
assert_allow_env "a commit later in the && list of a failed cd is allowed" "$AGENT" \
    "cd $PC_MISS && echo hi && git commit -m z" "$PC_REPO"
assert_allow_env "a substitution inside the && list of a failed cd is allowed" "$AGENT" \
    "cd $PC_MISS && echo \"\$(git commit -m z)\"" "$PC_REPO"
assert_allow_env "a subshell opened under the && list of a failed cd is allowed" "$AGENT" \
    "cd $PC_MISS && (echo hi; git commit -m z)" "$PC_REPO"
# Controls: a cd that succeeds keeps its verdict.
assert_allow_env "control: cd <worktree>; commit from the primary cwd is allowed" "$AGENT" \
    "cd $PC_WT; git commit -m z" "$PC_REPO"
assert_allow_env "control: cd <worktree> && commit from the primary cwd is allowed" "$AGENT" \
    "cd $PC_WT && git commit -m z" "$PC_REPO"
assert_deny_env "control: cd <primary>; commit from a worktree cwd is denied" "$AGENT" \
    "cd $PC_REPO; git commit -m z" "$PC_WT"
# A child environment's failed cd moves nothing, as before.
assert_deny_env "control: a backgrounded cd to <missing worktree> does not move the next command" "$AGENT" \
    "cd $PC_MISS & git commit -m z" "$PC_REPO"
assert_deny_env "control: a pipeline element's cd to <missing worktree> does not move the next command" "$AGENT" \
    "cd $PC_MISS | cat; git commit -m z" "$PC_REPO"
assert_deny_env "control: a heredoc body's cd to <missing worktree> does not move the next line" "$AGENT" \
    "cat <<'EOF'${PC_NL}cd $PC_MISS${PC_NL}EOF${PC_NL}git commit -m z" "$PC_REPO"
# Each deny is this rule's: the decision log carries its tag.
for _pcm_probe in "cd $PC_MISS; git commit -m z:primary-checkout-mutation:commit" \
                  "cd $PC_MISS; git switch other:primary-checkout-mutation:switch" \
                  "cd $PC_MISS; gh pr checkout 7:primary-checkout-mutation:gh-pr-checkout"; do
    _pcm_cmd="${_pcm_probe%%:*}"
    _pcm_want="${_pcm_probe#*:}"
    _pcm_dl="$(mktemp)"
    pc_run "$_pcm_cmd" "$PC_REPO" "$AGENT" LOOM_GUARD_DECISION_LOG=1 LOOM_GUARD_DECISION_LOG_FILE="$_pcm_dl"
    TOTAL=$((TOTAL + 1))
    if pc_matches deny && [[ "$(tail -1 "$_pcm_dl" | jq -r '.pattern')" == "$_pcm_want" ]]; then
        PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC}: $_pcm_cmd denies with tag $_pcm_want"
    else
        FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}: $_pcm_cmd denies with tag $_pcm_want"
        echo "       Record: $(cat "$_pcm_dl" 2>/dev/null)"
    fi
    rm -f "$_pcm_dl"
done
unset _pcm_probe _pcm_cmd _pcm_want _pcm_dl

# --- #15523 gap 2: a `cd` that is not a cd of the line ---
# The cwd was one scalar threaded through every segment of every line, so a
# `cd` written inside a heredoc body, a `( ... )` group or a pipeline element
# moved the cwd of everything scanned after it: with a worktree named from
# the primary, a false allow; with the two swapped, a false deny. The cwd now
# belongs to a shell environment, and each of those is scanned in a scope of
# its own that never hands its `cd` back.
assert_deny_env "heredoc body: a cd to <worktree> does not move a later substitution" "$AGENT" \
    "cat <<'EOF'${PC_NL}cd $PC_WT${PC_NL}EOF${PC_NL}x=\$(git commit -m z)" "$PC_REPO"
assert_deny_env "heredoc body: a cd to <worktree> does not move a later command" "$AGENT" \
    "cat <<'EOF'${PC_NL}cd $PC_WT${PC_NL}EOF${PC_NL}git commit -m z" "$PC_REPO"
assert_deny_env "heredoc body (dash form): a cd to <worktree> does not move a later command" "$AGENT" \
    "cat <<-'EOF'${PC_NL}${PC_TAB}cd $PC_WT${PC_NL}${PC_TAB}EOF${PC_NL}git commit -m z" "$PC_REPO"
assert_allow_env "heredoc body: a cd to <primary> does not move a later command (worktree)" "$AGENT" \
    "cat <<'EOF'${PC_NL}cd $PC_REPO${PC_NL}EOF${PC_NL}git commit -m z" "$PC_WT"
assert_allow_env "quoted cat document: a cd to <primary> and a checkout example are inert" "$AGENT" \
    "cat > $PC_WT/examples.md <<'EOF'${PC_NL}cd $PC_REPO${PC_NL}git checkout nosuchref${PC_NL}EOF" "$PC_REPO"
# The body of an interpreter-fed heredoc keeps a scope of its own: a cd in it
# moves the lines of that body, and nothing after the delimiter.
assert_allow_env "bash fed a heredoc: cd <worktree> then commit in the body is allowed" "$AGENT" \
    "bash <<'EOF'${PC_NL}cd $PC_WT${PC_NL}git commit -m z${PC_NL}EOF" "$PC_REPO"
assert_allow_env "bash fed an unquoted heredoc: cd <worktree> then commit in the body is allowed" "$AGENT" \
    "bash <<EOF${PC_NL}cd $PC_WT${PC_NL}git commit -m z${PC_NL}EOF" "$PC_REPO"
assert_deny_env "bash fed a heredoc: its cd to <worktree> does not reach the line after the delimiter" "$AGENT" \
    "bash <<'EOF'${PC_NL}cd $PC_WT${PC_NL}EOF${PC_NL}git commit -m z" "$PC_REPO"
assert_deny_env "bash fed a heredoc: cd <primary> then commit in the body, from a worktree, is denied" "$AGENT" \
    "bash <<'EOF'${PC_NL}cd $PC_REPO${PC_NL}git commit -m z${PC_NL}EOF" "$PC_WT"
# `( ... )` is a subshell, also across physical lines; `{ ...; }` is not.
assert_deny_env "( ) group: a cd to <worktree> does not move a later substitution" "$AGENT" \
    "(cd $PC_WT && echo hi); x=\$(git commit -m z)" "$PC_REPO"
assert_deny_env "( ) group: a cd to <worktree> does not move a later command" "$AGENT" \
    "(cd $PC_WT && echo hi); git commit -m z" "$PC_REPO"
assert_deny_env "( ) group before &&: its cd does not move the commit" "$AGENT" \
    "(cd $PC_WT && echo hi) && git commit -m z" "$PC_REPO"
assert_deny_env "( ) group in an if condition: its cd does not move the commit" "$AGENT" \
    "if (cd $PC_WT); then git commit -m z; fi" "$PC_REPO"
assert_deny_env "( ) group spanning lines: its cd does not reach the next line" "$AGENT" \
    "(cd $PC_WT && echo hi);${PC_NL}git commit -m z" "$PC_REPO"
assert_deny_env "nested ( ) group: its cd does not reach the outer group's next line" "$AGENT" \
    "(${PC_NL}(cd $PC_WT && echo hi)${PC_NL}git commit -m z${PC_NL})" "$PC_REPO"
assert_allow_env "( ) group: a cd inside it moves the rest of the group" "$AGENT" \
    "(cd $PC_WT && echo hi && git commit -m z)" "$PC_REPO"
assert_allow_env "( ) group spanning lines: its cd moves the group's next line" "$AGENT" \
    "(cd $PC_WT &&${PC_NL}git commit -m z${PC_NL})" "$PC_REPO"
assert_allow_env "( ) group: a cd to <primary> does not move a later substitution (worktree)" "$AGENT" \
    "(cd $PC_REPO && echo hi); x=\$(git commit -m z)" "$PC_WT"
assert_allow_env "( ) group: a cd to <primary> does not move a later bare command (worktree)" "$AGENT" \
    "(cd $PC_REPO && echo hi); git commit -m z" "$PC_WT"
assert_allow_env "{ } is the current shell: its cd still threads to the next command" "$AGENT" \
    "{ cd $PC_WT; }; git commit -m z" "$PC_REPO"
assert_allow_env "{ } group: cd <worktree> then a commit after || is allowed" "$AGENT" \
    "{ cd $PC_WT && echo hi; } || git commit -m z" "$PC_REPO"
assert_deny_env "{ } is the current shell: its cd to <primary> threads too (worktree)" "$AGENT" \
    "{ cd $PC_REPO; }; git commit -m z" "$PC_WT"
# A pipeline element runs in a subshell of its own.
assert_deny_env "pipeline element: a cd to <worktree> does not move a later substitution" "$AGENT" \
    "cd $PC_WT | cat; x=\$(git commit -m z)" "$PC_REPO"
assert_deny_env "last pipeline element: a cd to <worktree> does not move a later command" "$AGENT" \
    "cat | cd $PC_WT; git commit -m z" "$PC_REPO"
assert_deny_env "pipeline element: a cd before && inside it does not move the commit" "$AGENT" \
    "echo hi | cd $PC_WT && git commit -m z" "$PC_REPO"
assert_allow_env "a cd before a pipeline still threads: its elements run in that cwd" "$AGENT" \
    "cd $PC_WT && git commit -m z | cat" "$PC_REPO"
assert_allow_env "pipeline element: a cd to <primary> does not move a later command (worktree)" "$AGENT" \
    "cd $PC_REPO | cat; git commit -m z" "$PC_WT"
# A backgrounded list is a child environment too.
assert_deny_env "a backgrounded cd to <worktree> does not move the next command" "$AGENT" \
    "cd $PC_WT & git commit -m z" "$PC_REPO"
assert_deny_env "a backgrounded list: its cd does not move the command after &" "$AGENT" \
    "cd $PC_WT && git commit & git commit -m z" "$PC_REPO"
# A substitution body is recorded once, against the cwd of the body: the
# segment scan no longer reads the body as commands of the line.
assert_allow_env "cd <worktree> and commit inside a double-quoted substitution is allowed" "$AGENT" \
    "echo \"\$(cd $PC_WT && git commit -m z)\"" "$PC_REPO"
assert_allow_env "cd <worktree> and commit inside an assignment substitution is allowed" "$AGENT" \
    "x=\$(cd $PC_WT && git commit -m z)" "$PC_REPO"
assert_allow_env "cd <worktree> and commit inside a backtick substitution is allowed" "$AGENT" \
    "echo \"\`cd $PC_WT && git commit -m z\`\"" "$PC_REPO"
assert_deny_env "a cd to <worktree> and echo inside a substitution does not move the next command" "$AGENT" \
    "echo \"\$(cd $PC_WT && echo hi)\"; git commit -m z" "$PC_REPO"
assert_deny_env "a commit inside a cd <worktree> substitution does not cover a commit after it" "$AGENT" \
    "echo \"\$(cd $PC_WT && git commit -m z)\"; git commit -m z" "$PC_REPO"
assert_allow_env "cd <worktree> and commit inside a substitution after a cd to <primary> (worktree)" "$AGENT" \
    "cd $PC_REPO && echo \"\$(cd $PC_WT && git commit -m z)\"" "$PC_WT"
# A substitution that spans lines runs in a scope of its own.
assert_allow_env "multi-line substitution: cd <worktree> on its first line moves the body" "$AGENT" \
    "x=\"\$(cd $PC_WT &&${PC_NL}git commit -m z${PC_NL})\"" "$PC_REPO"
assert_deny_env "multi-line substitution: cd <primary> on its first line moves the body (worktree)" "$AGENT" \
    "x=\"\$(cd $PC_REPO &&${PC_NL}git commit -m z${PC_NL})\"" "$PC_WT"
assert_deny_env "multi-line substitution: its cd does not reach the command after it" "$AGENT" \
    "x=\"\$(cd $PC_WT &&${PC_NL}git commit -m z${PC_NL})\"; git commit -m z" "$PC_REPO"
assert_deny_env "multi-line substitution: its cd to <worktree> does not move the next line" "$AGENT" \
    "x=\"\$(cd $PC_WT &&${PC_NL}echo hi)\"${PC_NL}git commit -m z" "$PC_REPO"
assert_deny_env "multi-line substitution: a commit after it runs in the cwd of the line" "$AGENT" \
    "x=\"\$(cd $PC_WT &&${PC_NL}echo hi)\" && git commit -m z" "$PC_REPO"
assert_allow_env "multi-line substitution: a commit after it runs in the cwd of the line (worktree)" "$AGENT" \
    "x=\"\$(cd $PC_REPO &&${PC_NL}echo hi)\" && git commit -m z" "$PC_WT"
assert_allow_env "a nested multi-line substitution keeps the cd of the inner body" "$AGENT" \
    "x=\"\$(echo \"\$(cd $PC_WT &&${PC_NL}git commit -m z)\"${PC_NL})\"" "$PC_REPO"
assert_allow_env "unquoted heredoc body: a multi-line substitution in it keeps its own cd" "$AGENT" \
    "cat <<EOF${PC_NL}x=\$(cd $PC_WT &&${PC_NL}git commit -m z${PC_NL})${PC_NL}EOF" "$PC_REPO"
assert_deny_env "unquoted heredoc body: a substitution's cd does not reach the line after EOF" "$AGENT" \
    "cat <<EOF${PC_NL}x=\$(cd $PC_WT && echo hi)${PC_NL}EOF${PC_NL}git commit -m z" "$PC_REPO"
# A `cd` moves the tracked cwd only behind a keyword or a same-shell builtin:
# behind a process launcher it is an external command and changes nothing.
assert_allow_env "time cd <worktree> && git commit from the primary cwd is allowed" "$AGENT" \
    "time cd $PC_WT && git commit -m z" "$PC_REPO"
assert_allow_env "command cd <worktree> && git commit from the primary cwd is allowed" "$AGENT" \
    "command cd $PC_WT && git commit -m z" "$PC_REPO"
assert_allow_env "builtin cd <worktree> && git commit from the primary cwd is allowed" "$AGENT" \
    "builtin cd $PC_WT && git commit -m z" "$PC_REPO"
assert_allow_env "cd <worktree> in a while condition moves the loop body" "$AGENT" \
    "while cd $PC_WT; do git commit -m z; break; done" "$PC_REPO"
assert_allow_env "an assignment before cd keeps the builtin" "$AGENT" \
    "FOO=1 cd $PC_WT && git commit -m z" "$PC_REPO"
assert_deny_env "sudo cd <worktree> is not the builtin: the commit stays in the primary" "$AGENT" \
    "sudo cd $PC_WT && git commit -m z" "$PC_REPO"
assert_deny_env "env cd <worktree> is not the builtin: the commit stays in the primary" "$AGENT" \
    "env FOO=1 cd $PC_WT && git commit -m z" "$PC_REPO"
assert_deny_env "timeout 5 cd <worktree> is not the builtin: the commit stays in the primary" "$AGENT" \
    "timeout 5 cd $PC_WT && git commit -m z" "$PC_REPO"

# --- #16138: the cwd tracker blanks a substitution body exactly, and stays
# linear on single-line bodies. Pinned through the guard's VERDICT rather than
# by extracting the awk helper by name (#16469), so the suite also runs against
# a guard that implements the behaviour differently. Two failure modes are
# observable: OVER-blanking eats the text AFTER the body (the commit vanishes
# -> allowed in the primary); UNDER-blanking leaves a `cd` inside the body
# visible (the tracker follows it -> allowed in the primary). Both deny; the
# same command in a worktree allows. Body lengths are deliberately not powers
# of two -- the blanker grows its pad by doubling, so an off-by-one in that
# loop shows on these lengths first.
_pc_40k=$(printf '%*s' 40960 '' | tr ' ' a)
_pc_7=$(printf '%*s' 7 '' | tr ' ' a)
for _pcm_pad in 'aaa' "$_pc_7" "$_pc_40k"; do
    assert_deny_env "#16138: ${#_pcm_pad}-byte substitution body ending in cd <worktree>; primary commit after it is denied" "$AGENT" \
        "echo \"\$(echo ${_pcm_pad}; cd $PC_WT && echo hi)\"; git commit -m z" "$PC_REPO"
    assert_allow_env "#16138: ${#_pcm_pad}-byte substitution body ending in cd <worktree>; worktree commit after it is allowed" "$AGENT" \
        "echo \"\$(echo ${_pcm_pad}; cd $PC_WT && echo hi)\"; git commit -m z" "$PC_WT"
done

assert_deny_env "empty substitution body before primary commit is denied (#16138)" "$AGENT" \
    'echo "$()"; git commit -m z' "$PC_REPO"
assert_allow_env "empty substitution body before worktree commit is allowed (#16138)" "$AGENT" \
    'echo "$()"; git commit -m z' "$PC_WT"
assert_deny_env "1-byte substitution body before primary commit is denied (#16138)" "$AGENT" \
    'echo "$(:)"; git commit -m z' "$PC_REPO"
assert_deny_env "blank-padded and empty segments around substitution still deny primary commit (#16138)" "$AGENT" \
    "  ${PC_TAB}echo \"\$(echo hi)\" ${PC_TAB} ;   ${PC_TAB}  ;  git commit -m z  ${PC_TAB}" "$PC_REPO"
assert_allow_env "blank-padded and empty segments around substitution still allow worktree commit (#16138)" "$AGENT" \
    "  ${PC_TAB}echo \"\$(echo hi)\" ${PC_TAB} ;   ${PC_TAB}  ;  git commit -m z  ${PC_TAB}" "$PC_WT"
assert_deny_env "40 KB single-line substitution body before primary commit is denied (#16138)" "$AGENT" \
    "echo \"\$(${_pc_40k})\"; git commit -m z" "$PC_REPO"
assert_allow_env "40 KB single-line substitution body before worktree commit is allowed (#16138)" "$AGENT" \
    "echo \"\$(${_pc_40k})\"; git commit -m z" "$PC_WT"

unset _pc_40k _pc_7 _pcm_pad

# Behavioural pin for the one-true-awk quadratic behind that row (#16267,
# rewritten to drive the guard's verdict without extracting internal function
# names per #16469). One-true-awk >= 20220531 makes every substr(s, ...) walk
# length(s) bytes, turning a per-character substr(s, i, 1) loop into O(n^2) even
# when gawk's O(1) substr finishes fast by wall clock. A BASH_ENV awk shim
# meters simulated one-true-awk substr byte-walks across 2 KB vs 8 KB inputs
# (4x size): subtracting the non-PCM control (`true`) isolates the primary-
# checkout scanner's own substr work, which must scale linearly (<= 6.5x, not
# ~16x quadratic) while still denying the primary-checkout commit.
PC_OTAWK_ENV="$PC_REGISTRY_DIR/otawk-meter.bash"
cat >"$PC_OTAWK_ENV" <<'EOF'
awk() {
    local _ot_args=() _ot_done=0 _ot_skip=0 _ot_arg _ot_rw
    for _ot_arg in "$@"; do
        if [[ $_ot_skip -eq 1 ]]; then
            _ot_args+=("$_ot_arg"); _ot_skip=0; continue
        fi
        if [[ $_ot_done -eq 0 ]]; then
            case "$_ot_arg" in
                -F|-v) _ot_args+=("$_ot_arg"); _ot_skip=1; continue ;;
                -f) command awk "$@"; return $? ;;
                -F*|-v*|--*) _ot_args+=("$_ot_arg"); continue ;;
                *)
                    _ot_rw=$(printf '%s' "$_ot_arg" | command awk '
                    function rw(src,   out, n, i, c, q, dep, arg, j, ch, C, DQ, BS) {
                        DQ = sprintf("%c", 34); BS = sprintf("%c", 92)
                        n = split(src, C, ""); out = ""; i = 1; q = ""
                        while (i <= n) {
                            c = C[i]
                            if (q == DQ) {
                                out = out c
                                if (c == BS && i < n) { i++; out = out C[i] }
                                else if (c == DQ) q = ""
                                i++; continue
                            }
                            if (c == "#") {
                                while (i <= n && C[i] != "\n") { out = out C[i]; i++ }
                                continue
                            }
                            if (c == DQ) { q = DQ; out = out c; i++; continue }
                            if (c == "s" && substr(src, i, 7) == "substr(" && (i == 1 || C[i - 1] !~ /[A-Za-z0-9_]/)) {
                                j = i + 7; dep = 1; q = ""
                                while (j <= n && dep > 0) {
                                    ch = C[j]
                                    if (q == DQ) {
                                        if (ch == BS && j < n) j++
                                        else if (ch == DQ) q = ""
                                    } else {
                                        if (ch == DQ) q = DQ
                                        else if (ch == "(" || ch == "[") dep++
                                        else if (ch == ")" || ch == "]") { dep--; if (dep == 0) break }
                                        else if (ch == "," && dep == 1) break
                                    }
                                    j++
                                }
                                if (j <= n && ch == "," && dep == 1) {
                                    # Keep substr a builtin. Routing it through an awk
                                    # function crashed gawk on the instrumented PCM scanner.
                                    # Evaluate its string once. A zero cumulative count
                                    # means this string is empty too.
                                    arg = rw(substr(src, i + 7, j - (i + 7)))
                                    out = out "substr(((_OTAWK_W += length(_otawk_s = (" arg "))) ? _otawk_s : \"\"),"
                                    i = j + 1; q = ""; continue
                                }
                            }
                            out = out c; i++
                        }
                        return out
                    }
                    BEGIN { src = "" }
                    { src = src (NR > 1 ? "\n" : "") $0 }
                    END {
                        trl = "\nEND{if(ENVIRON[\"OTAWK_LOG\"]!=\"\")printf \"%d\\n\",_OTAWK_W+0 >> ENVIRON[\"OTAWK_LOG\"]}\n"
                        printf "%s", rw(src) trl
                    }')
                    _ot_args+=("$_ot_rw"); _ot_done=1; continue ;;
            esac
        fi
        _ot_args+=("$_ot_arg")
    done
    command awk ${_ot_args[@]+"${_ot_args[@]}"}
}
EOF
_pc_otawk_work() {
    local cmd="$1" sample="$2"
    : > "$sample.log"
    make_input "$cmd" "$PC_REPO" \
        | env "$AGENT" "BASH_ENV=$PC_OTAWK_ENV" "OTAWK_LOG=$sample.log" "$GUARD" \
            >"$sample.out" 2>"$sample.err" || return $?
    awk '{s+=$1} END{print s+0}' "$sample.log"
}
_pc_otawk_measure() {
    local kb="$1" sample="$PC_REGISTRY_DIR/otawk-$1" pad prefix control commit commit_rc=0
    pad=$(printf '%*s' "$((kb * 1000))" '' | tr ' ' a)
    prefix="echo \"\$($pad)\";"
    control=$(_pc_otawk_work "$prefix true '$pad'" "$sample.control") || control=-1
    commit=$(_pc_otawk_work "$prefix git commit -m '$pad'" "$sample.commit") || commit_rc=$?

    TOTAL=$((TOTAL + 1))
    if [[ $commit_rc -eq 0 ]] && jq -se 'length == 1 and .[0].hookSpecificOutput.permissionDecision == "deny"' \
            "$sample.commit.out" >/dev/null 2>&1; then
        PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC}: primary-checkout substr byte-walk: ${kb}KB commit decision=deny (#16267)"
    else
        FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}: primary-checkout substr byte-walk: ${kb}KB commit expected decision=deny (#16267)"
        printf '       exit=%s stdout=%s stderr=%s (first 400 bytes each)\n' "$commit_rc" \
            "$(pc_preview "$sample.commit.out")" "$(pc_preview "$sample.commit.err")"
    fi
    _pc_walk[kb]=0
    if (( control >= 0 && commit_rc == 0 )); then
        _pc_walk[kb]=$((commit - control))
    fi
}
_pc_walk=()
_pc_otawk_measure 2
_pc_otawk_measure 8
TOTAL=$((TOTAL + 1))
if (( _pc_walk[2] > 0 && _pc_walk[8] > 0 && _pc_walk[8] * 10 <= _pc_walk[2] * 65 )); then
    PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC}: primary-checkout substr byte-walk scales linearly (2KB=${_pc_walk[2]}, 8KB=${_pc_walk[8]}; #16267)"
else
    FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}: primary-checkout substr byte-walk must scale linearly (2KB=${_pc_walk[2]}, 8KB=${_pc_walk[8]}; #16267)"
fi
unset PC_OTAWK_ENV _pc_walk
unset -f _pc_otawk_work _pc_otawk_measure

# --- #15003 gap 1: a quoted positional is unquoted before classification ---
assert_allow_env "git checkout '<quoted pathspec>' is allowed" "$AGENT" "git checkout '*.md'" "$PC_REPO"
assert_allow_env "git checkout \"<quoted pathspec>\" is allowed" "$AGENT" 'git checkout "*.md"' "$PC_REPO"
assert_allow_env "git checkout \"<path with spaces>\" (present) is allowed" "$AGENT" 'git checkout "space file"' "$PC_REPO"
assert_allow_env "git checkout '<deleted tracked path with spaces>' is allowed" "$AGENT" "git checkout 'space gone'" "$PC_REPO"
assert_allow_env "git checkout 'main' (quoted default branch) is allowed" "$AGENT" "git checkout 'main'" "$PC_REPO"
assert_allow_env "git checkout \"main\" (quoted default branch) is allowed" "$AGENT" 'git checkout "main"' "$PC_REPO"
assert_allow_env "git switch 'main' (quoted default branch) is allowed" "$AGENT" "git switch 'main'" "$PC_REPO"
assert_deny_env "git checkout 'other' (quoted non-default branch) is denied" "$AGENT" "git checkout 'other'" "$PC_REPO"
assert_deny_env "git checkout \"nosuchref\" (quoted unknown target) is denied" "$AGENT" 'git checkout "nosuchref"' "$PC_REPO"

assert_allow_env "double quotes preserve apostrophes in a tracked path" "$AGENT" \
    "git checkout \"$PC_NOTES\"" "$PC_REPO"
assert_allow_env "a bound path keeps apostrophes after expansion" "$AGENT" \
    "FILE=\"$PC_NOTES\"; git checkout \"\$FILE\"" "$PC_REPO"
assert_allow_env "single quotes preserve a literal dollar in a tracked path" "$AGENT" \
    "git checkout '\$UNBOUND'" "$PC_REPO"
assert_deny_env "unknown expansion cannot match a literal dollar filename" "$AGENT" \
    'git checkout "$UNBOUND"' "$PC_REPO"
assert_allow_env "a dollar before a period is literal in an unquoted path" "$AGENT" \
    'git checkout prices$.md' "$PC_REPO"
assert_allow_env "a dollar before a period is literal in a double-quoted path" "$AGENT" \
    'git checkout "prices$.md"' "$PC_REPO"
assert_allow_env "a literal dollar is preserved in an assigned path" "$AGENT" \
    'FILE=prices$.md; git checkout "$FILE"' "$PC_REPO"
assert_deny_env "a positional parameter cannot establish a literal dollar path" "$AGENT" \
    'git checkout "prices$1.md"' "$PC_REPO"

# --- #15003 gap 2: gh global flags before `pr checkout` ---
assert_deny_env "gh --repo owner/repo pr checkout in primary is denied" "$AGENT" \
    "gh --repo 2AMLogic/loom pr checkout 7" "$PC_REPO"
assert_deny_env "gh -R owner/repo pr checkout in primary is denied" "$AGENT" \
    "gh -R 2AMLogic/loom pr checkout 7" "$PC_REPO"
assert_deny_env "gh --repo=owner/repo pr checkout in primary is denied" "$AGENT" \
    "gh --repo=2AMLogic/loom pr checkout 7" "$PC_REPO"
assert_deny_env "gh -Rowner/repo (attached) pr checkout in primary is denied" "$AGENT" \
    "gh -R2AMLogic/loom pr checkout 7" "$PC_REPO"
assert_deny_env "cd <primary> && gh --repo owner/repo pr checkout from a worktree cwd is denied" "$AGENT" \
    "cd $PC_REPO && gh --repo 2AMLogic/loom pr checkout 7" "$PC_WT"
assert_allow_env "gh -h before pr checkout is help, allowed" "$AGENT" "gh -h pr checkout 7" "$PC_REPO"
assert_allow_env "gh ... pr checkout --help is allowed" "$AGENT" \
    "gh -R 2AMLogic/loom pr checkout 7 --help" "$PC_REPO"
assert_allow_env "gh --repo owner/repo pr checkout inside a worktree is allowed" "$AGENT" \
    "gh --repo 2AMLogic/loom pr checkout 7" "$PC_WT"
assert_allow_env "operator session gh --repo ... pr checkout (no agent env) is untouched" "" \
    "gh --repo 2AMLogic/loom pr checkout 7" "$PC_REPO"

# The harness feeds these strings to the hook as JSON. It never executes them.
assert_deny_env "flag-shaped commit message is an operand" "$AGENT" \
    'git commit --dry-run -m "--help"' "$PC_REPO"
assert_allow_env "a separate commit help flag after a message is recognized" "$AGENT" \
    'git commit -m "message" -h' "$PC_REPO"
assert_deny_env "bundled message option still takes an operand" "$AGENT" \
    'git commit --dry-run -qm "-h"' "$PC_REPO"
assert_allow_env "help after an attached message is recognized" "$AGENT" \
    'git commit -mtext -h' "$PC_REPO"
assert_allow_env "help after a flag without an operand is recognized" "$AGENT" \
    'git commit --dry-run -h' "$PC_REPO"
assert_deny_env "global repository operand is distinct from gh help" "$AGENT" \
    'gh --repo "--help" pr checkout 7' "$PC_REPO"
assert_deny_env "checkout branch operand is distinct from gh help" "$AGENT" \
    'gh pr checkout 7 --branch "-h"' "$PC_REPO"
assert_allow_env "gh help remains available after a branch operand" "$AGENT" \
    'gh pr checkout 7 --branch topic --help' "$PC_REPO"

# Known option position with an unknown ($VAR) attached value keeps the option
# name, so help is still recognized and an operand is not mistaken for one.
assert_allow_env "gh --repo=\$VAR with trailing --help is help" "$AGENT" \
    'gh pr checkout --repo="$REVIEW_REPO" --help' "$PC_REPO"
assert_allow_env "gh --branch=\$VAR with trailing --help is help" "$AGENT" \
    'gh pr checkout --branch="$REVIEW_BRANCH" --help' "$PC_REPO"
assert_allow_env "git commit --message=\$VAR -h is help" "$AGENT" \
    'git commit --message="$MSG" -h' "$PC_REPO"
assert_allow_env "git checkout --conflict=\$VAR -h is help" "$AGENT" \
    'git checkout --conflict="$STYLE" -h' "$PC_REPO"
assert_allow_env "git switch --conflict=\$VAR -h is help" "$AGENT" \
    'git switch --conflict="$STYLE" -h' "$PC_REPO"
assert_deny_env "gh --repo=\$VAR pr checkout without help is still denied" "$AGENT" \
    'gh --repo="$REVIEW_REPO" pr checkout 7' "$PC_REPO"
assert_deny_env "git checkout --conflict=\$VAR <unknown target> stays denied" "$AGENT" \
    'git checkout --conflict="$STYLE" "$TARGET"' "$PC_REPO"
# Explicit gh help spellings: affirmative values and short-flag bundles.
assert_allow_env "gh --help=true before pr checkout is help" "$AGENT" \
    'gh --help=true pr checkout 7' "$PC_REPO"
assert_allow_env "gh pr checkout --help=true is help" "$AGENT" \
    'gh pr checkout --help=true' "$PC_REPO"
assert_allow_env "gh pr checkout -fh bundle is help" "$AGENT" \
    'gh pr checkout -fh' "$PC_REPO"
assert_deny_env "gh pr checkout --help=false is not help" "$AGENT" \
    'gh pr checkout 7 --help=false' "$PC_REPO"
assert_deny_env "gh pr checkout -bh (h is the branch value) is not help" "$AGENT" \
    'gh pr checkout 7 -bh' "$PC_REPO"
# Last explicit boolean wins on gh's help flag (both orderings, leading and
# trailing positions).
assert_deny_env "gh --help --help=false pr checkout: last value wins (not help)" "$AGENT" \
    'gh --help --help=false pr checkout 7' "$PC_REPO"
assert_allow_env "gh --help=false --help pr checkout: last value wins (help)" "$AGENT" \
    'gh --help=false --help pr checkout 7' "$PC_REPO"
assert_deny_env "gh --help pr checkout --help=false: trailing false overrides leading" "$AGENT" \
    'gh --help pr checkout 7 --help=false' "$PC_REPO"
assert_allow_env "gh --help=false pr checkout --help: trailing true overrides leading" "$AGENT" \
    'gh --help=false pr checkout 7 --help' "$PC_REPO"
assert_deny_env "gh pr checkout --help --help=false is not help" "$AGENT" \
    'gh pr checkout 7 --help --help=false' "$PC_REPO"
assert_allow_env "gh pr checkout --help=false --help is help" "$AGENT" \
    'gh pr checkout 7 --help=false --help' "$PC_REPO"

# A nonempty short operand and an equals-delimited long operand both leave
# the following word in option position.
assert_allow_env "gh -R\"\$VAR\" --help is help" "$AGENT" \
    'REVIEW_REPO=owner/repo; gh pr checkout -R"$REVIEW_REPO" --help' "$PC_REPO"
assert_allow_env "gh -b\"\$VAR\" --help is help" "$AGENT" \
    'TOPIC=topic; gh pr checkout -b"$TOPIC" --help' "$PC_REPO"
assert_allow_env "gh quoted \"--repo=\$VAR\" --help is help" "$AGENT" \
    'gh pr checkout "--repo=$REVIEW_REPO" --help' "$PC_REPO"
assert_allow_env "git commit -m\"\$VAR\" -h is help" "$AGENT" \
    'MSG=sample; git commit -m"$MSG" -h' "$PC_REPO"
assert_allow_env "git commit quoted \"--message=\$VAR\" -h is help" "$AGENT" \
    'git commit "--message=$MSG" -h' "$PC_REPO"
assert_allow_env "git checkout -b\"\$VAR\" -h is help" "$AGENT" \
    'TOPIC=topic; git checkout -b"$TOPIC" -h' "$PC_REPO"
assert_allow_env "git switch -c\"\$VAR\" -h is help" "$AGENT" \
    'TOPIC=topic; git switch -c"$TOPIC" -h' "$PC_REPO"
assert_deny_env "gh -R\"\$VAR\" without help stays denied" "$AGENT" \
    'gh pr checkout -R"$REVIEW_REPO" 7' "$PC_REPO"
assert_deny_env "git commit -m\"\$VAR\" without help stays denied" "$AGENT" \
    'git commit -m"$MSG"' "$PC_REPO"

# Exercise raw argument words directly. Both operand boundaries must establish
# help, including when the same option is parsed before the gh subcommand.
# Driven through the guard's VERDICT (#16469) rather than by extracting the
# parser's awk functions by name: a command that reaches help is ALLOWED in the
# primary, one that stays ordinary is DENIED there. `$EMPTY`/`$SET` are bound
# by an assignment prefix in the same command (the shell shape of the parser
# table's bindings); `$UNKNOWN` is left unbound -- its unresolvable value.
assert_env_help() { # <help|ordinary> <subcommand> <shell words...>
    local expected="$1" subcmd="$2" cmd
    shift 2
    case "$subcmd" in
        commit) cmd="git commit" ;;
        switch) cmd="git switch" ;;
        checkout) cmd="git checkout" ;;
        gh-pr-checkout) cmd="gh pr checkout" ;;
        gh-global) cmd="gh" ;;
        *) FAIL=$((FAIL + 1)); printf 'FAIL: unknown parser subcommand %s\n' "$subcmd"; return ;;
    esac
    cmd="EMPTY= SET=sample; $cmd $*"
    if [[ "$expected" == "help" ]]; then
        assert_allow_env "parser: $subcmd $* reaches help" "$AGENT" "$cmd" "$PC_REPO"
    else
        assert_deny_env "parser: $subcmd $* stays ordinary" "$AGENT" "$cmd" "$PC_REPO"
    fi
}
for spec in 'commit:-m' 'commit:-qF' 'switch:-c' 'checkout:-b' 'gh-pr-checkout:-b' 'gh-pr-checkout:-R'; do
    subcmd="${spec%:*}"
    flag="${spec#*:}"
    assert_env_help ordinary "$subcmd" "${flag}"'$EMPTY' --help
    assert_env_help help    "$subcmd" "${flag}"'"$SET"' --help
    assert_env_help ordinary "$subcmd" "${flag}"'"$UNKNOWN"' --help
    assert_env_help help    "$subcmd" "${flag}"'"$UNKNOWN"' sample --help
done
assert_env_help ordinary gh-global '-R"$UNKNOWN"' sample pr checkout
assert_env_help ordinary gh-global '-R"$UNKNOWN"' --help pr checkout
assert_env_help help    gh-global '-R"$UNKNOWN"' --help pr checkout --help
assert_env_help ordinary gh-global '-R"$EMPTY"' --help pr checkout
assert_env_help help    gh-global '-R"$SET"' --help pr checkout
for flag in -h --help; do
    assert_env_help ordinary gh-global --help "${flag}=\"\$UNKNOWN\"" pr checkout
    assert_env_help ordinary gh-global --help pr checkout "${flag}=\"\$UNKNOWN\""
    assert_env_help help    gh-global "${flag}=\"\$UNKNOWN\"" --help pr checkout
    assert_env_help help    gh-global "${flag}=\"\$UNKNOWN\"" --help pr checkout --help
    assert_env_help help    gh-pr-checkout "${flag}=\"\$UNKNOWN\"" "${flag}=true"
done

# Optional attached operands (git commit -S[<key-id>] / -u[<mode>]): letters in
# the attached text are not short flags, and the next word is not consumed.
assert_deny_env "git commit -Sabch: h in the key id is not help" "$AGENT" \
    'git commit -Sabch -m x' "$PC_REPO"
assert_deny_env "git commit -uhello: h in the mode is not help" "$AGENT" \
    'git commit -uhello -m x' "$PC_REPO"
assert_deny_env "git commit -S\"\$KEY\" without help is denied" "$AGENT" \
    'git commit -S"$KEY" -m x' "$PC_REPO"
assert_allow_env "git commit -S -h (bare -S takes no next word) is help" "$AGENT" \
    'git commit -S -h' "$PC_REPO"
assert_allow_env "git commit -Sabc -h is help" "$AGENT" \
    'git commit -Sabc -h' "$PC_REPO"
assert_allow_env "git commit -vh bundle (booleans) is help" "$AGENT" \
    'git commit -vh' "$PC_REPO"

# --- #15003 gap 3: bare `git checkout -` is a branch switch, not a flag ---
assert_deny_env "git checkout - (previous-branch switch) is denied" "$AGENT" "git checkout -" "$PC_REPO"
assert_deny_env "git checkout - stays denied with a tracked file named -" "$AGENT" "git checkout -" "$PC_REPO"
assert_allow_env "checkout reads pathspecs from stdin (separate operand)" "$AGENT" \
    'git checkout --pathspec-from-file -' "$PC_REPO"
assert_allow_env "checkout reads pathspecs from stdin (attached operand)" "$AGENT" \
    'git checkout --pathspec-from-file=-' "$PC_REPO"
assert_allow_env "git checkout -- - (path restore) is allowed" "$AGENT" "git checkout -- -" "$PC_REPO"
assert_allow_env "git checkout - inside a worktree is allowed" "$AGENT" "git checkout -" "$PC_WT"

# --- #15003: the new deny shapes log their documented decision-log tags ---
# (the tag is the JSONL record's pattern field, #3772 — same seam the
# decision-log suite asserts on, see test-guard-destructive-decision-log.sh)
for _pcm_probe in "gh --repo 2AMLogic/loom pr checkout 7:primary-checkout-mutation:gh-pr-checkout" \
                  "git checkout -:primary-checkout-mutation:checkout" \
                  "\"git\" commit -m z:primary-checkout-mutation:commit" \
                  "'gh' pr checkout 7:primary-checkout-mutation:gh-pr-checkout"; do
    _pcm_cmd="${_pcm_probe%%:*}"
    _pcm_want="${_pcm_probe#*:}"
    _pcm_dl="$(mktemp)"
    pc_run "$_pcm_cmd" "$PC_REPO" "$AGENT" LOOM_GUARD_DECISION_LOG=1 LOOM_GUARD_DECISION_LOG_FILE="$_pcm_dl"
    TOTAL=$((TOTAL + 1))
    if pc_matches deny && [[ "$(tail -1 "$_pcm_dl" | jq -r '.pattern')" == "$_pcm_want" ]]; then
        PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC}: $_pcm_cmd denies with tag $_pcm_want"
    else
        FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}: $_pcm_cmd denies with tag $_pcm_want"
        echo "       Record: $(cat "$_pcm_dl" 2>/dev/null)"
    fi
    rm -f "$_pcm_dl"
done
unset _pcm_probe _pcm_cmd _pcm_want _pcm_dl


# --- #15003: same-command literal assignment resolves a "$VAR" checkout target ---
assert_allow_env "BR=main; git checkout \"\$BR\" matches the literal branch" "$AGENT" \
    'BR=main; git checkout "$BR"' "$PC_REPO"
assert_allow_env "a literal default branch after pwd is allowed" "$AGENT" \
    'pwd; BR=main; git checkout main' "$PC_REPO"
assert_allow_env "a fresh assignment after pwd matches the literal checkout" "$AGENT" \
    'pwd; BR=main; git checkout "$BR"' "$PC_REPO"
assert_allow_env "a fresh export after pwd matches the literal checkout" "$AGENT" \
    'pwd; export BR=main; git checkout "$BR"' "$PC_REPO"
assert_allow_env "a fresh assignment after pwd establishes the switch target" "$AGENT" \
    'pwd; BR=main; git switch "$BR"' "$PC_REPO"
assert_allow_env "a new assignment on its own line supersedes a skipped assignment" "$AGENT" \
    $'false && BR=other\nBR=main\ngit checkout "$BR"' "$PC_REPO"
assert_allow_env "an ordinary command with a variable argument permits a fresh assignment" "$AGENT" \
    'git status --short -- "$FILE"; BR=main; git switch "$BR"' "$PC_REPO"
assert_allow_env "a fresh literal assignment supersedes an unknown value" "$AGENT" \
    'BR="$UNBOUND"; BR=main; git checkout "$BR"' "$PC_REPO"
assert_deny_env "an unknown value supersedes an earlier literal assignment" "$AGENT" \
    'pwd; BR=main; BR="$UNBOUND"; git checkout "$BR"' "$PC_REPO"
assert_deny_env "a new assignment does not revive a stale binding of another name" "$AGENT" \
    'BR=main; unset BR; FILE=somefile; git checkout "$BR"' "$PC_REPO"
assert_deny_env "a conditional assignment after a continued operator stays unknown" "$AGENT" \
    $'false &&\n\nBR=main; git checkout "$BR"' "$PC_REPO"
assert_deny_env "assignments in a skipped compound command stay unknown" "$AGENT" \
    'if false; then pwd; BR=main; fi; git checkout "$BR"' "$PC_REPO"
assert_deny_env "a later assignment to a readonly variable stays unknown" "$AGENT" \
    'readonly BR=other; BR=main; git checkout "$BR"' "$PC_REPO"
assert_allow_env "a literal assignment on the preceding line establishes the branch" "$AGENT" \
    $'BR=main\ngit checkout "$BR"' "$PC_REPO"
assert_allow_env "a later literal export on its own line updates the binding" "$AGENT" \
    $'BR=other\nexport BR=main;\n\ngit checkout "$BR"' "$PC_REPO"
assert_deny_env "a skipped assignment on the preceding line stays unknown" "$AGENT" \
    $'false && BR=main\ngit checkout "$BR"' "$PC_REPO"
assert_deny_env "a background assignment on the preceding line stays unknown" "$AGENT" \
    $'BR=main &\ngit checkout "$BR"' "$PC_REPO"
assert_allow_env "BR=main && git switch \"\$BR\" matches the literal branch" "$AGENT" \
    'BR=main && git switch "$BR"' "$PC_REPO"
assert_allow_env "BR=main; git checkout \$BR (unquoted) matches the literal branch" "$AGENT" \
    'BR=main; git checkout $BR' "$PC_REPO"
assert_deny_env "BR=other; git checkout \"\$BR\" (non-default) is denied" "$AGENT" \
    'BR=other; git checkout "$BR"' "$PC_REPO"
assert_deny_env "BR=nosuchref; git checkout \"\$BR\" (unknown value) stays denied" "$AGENT" \
    'BR=nosuchref; git checkout "$BR"' "$PC_REPO"
assert_deny_env "single-quoted '\$BR' stays a literal, unresolved target" "$AGENT" \
    'BR=main; git checkout '"'"'$BR'"'"'' "$PC_REPO"
assert_deny_env "env-prefix BR=main git checkout \"\$BR\" stays unresolved" "$AGENT" \
    'BR=main git checkout "$BR"' "$PC_REPO"

assert_deny_env "a skipped assignment cannot establish the target" "$AGENT" \
    'false && BR=main; git checkout "$BR"' "$PC_REPO"
assert_deny_env "a background assignment cannot establish the target" "$AGENT" \
    'BR=main & git checkout "$BR"' "$PC_REPO"
assert_deny_env "a later export supersedes the initial assignment" "$AGENT" \
    'BR=main; export BR=other; git checkout "$BR"' "$PC_REPO"
assert_allow_env "a later literal export can establish the default target" "$AGENT" \
    'BR=other; export BR=main; git checkout "$BR"' "$PC_REPO"
assert_deny_env "unset invalidates a previous assignment" "$AGENT" \
    'BR=main; unset BR; git checkout "$BR"' "$PC_REPO"

# --- ALLOW: worktrees unaffected ---
assert_allow_env "git commit inside a worktree is allowed" "$AGENT" "git commit -m x" "$PC_WT"
assert_allow_env "git checkout -b inside a worktree is allowed" "$AGENT" "git checkout -b y" "$PC_WT"
assert_allow_env "git switch inside a worktree is allowed" "$AGENT" "git switch other" "$PC_WT"
assert_allow_env "cd <worktree> && git commit from primary cwd is allowed" "$AGENT" \
    "cd $PC_WT && git commit -m x" "$PC_REPO"

# --- ALLOW: legitimate primary-clone shapes ---
assert_allow_env "git checkout main (Auditor) in primary is allowed" "$AGENT" "git checkout main" "$PC_REPO"
assert_allow_env "git checkout -B main origin/main (Auditor) is allowed" "$AGENT" "git checkout -B main origin/main" "$PC_REPO"
assert_allow_env "git switch main in primary is allowed" "$AGENT" "git switch main" "$PC_REPO"
assert_deny_env "an explicit detach at main is denied" "$AGENT" "git checkout --detach main" "$PC_REPO"
assert_deny_env "bundled detach at master is denied" "$AGENT" "git checkout -qd master" "$PC_REPO"
assert_deny_env "switch with bundled detach at main is denied" "$AGENT" "git switch -qd main" "$PC_REPO"
assert_allow_env "switch reads the default branch after the option terminator" "$AGENT" "git switch -- main" "$PC_REPO"
# The standalone primary permits the log write under the worktree-isolation rule.
assert_allow_env "switch returns to main after a redirection" "$AGENT" "git switch 2>restore.log main" "$TEST_REPO"
assert_allow_env "switch returns to main after a terminator and redirection" "$AGENT" "git switch -- 2>restore.log main" "$TEST_REPO"
assert_deny_env "switch still reads the topic branch after a redirection" "$AGENT" "git switch -- 2>main other" "$TEST_REPO"
assert_deny_env "switch reads a topic branch after the option terminator" "$AGENT" "git switch -- other" "$PC_REPO"
assert_allow_env "checkout of the default branch with a trailing separator is allowed" "$AGENT" "git checkout main --" "$PC_REPO"
assert_deny_env "checkout of a topic branch with a trailing separator is denied" "$AGENT" "git checkout other --" "$PC_REPO"
assert_allow_env "checkout restores a quoted path following a revision" "$AGENT" "git checkout HEAD 'space file'" "$PC_REPO"
assert_allow_env "checkout restores a path from a branch" "$AGENT" "git checkout other somefile" "$PC_REPO"
assert_allow_env "short patch mode restores hunks from HEAD without a path" "$AGENT" "git checkout -p HEAD" "$PC_REPO"
assert_allow_env "long patch mode restores hunks from HEAD without a path" "$AGENT" "git checkout --patch HEAD" "$PC_REPO"
assert_allow_env "bundled patch mode restores hunks from a topic branch" "$AGENT" "git checkout -qp other" "$PC_REPO"
assert_deny_env "negating patch mode leaves a topic branch checkout" "$AGENT" "git checkout -p --no-patch other" "$PC_REPO"
assert_deny_env "a branch name containing p is not a patch option" "$AGENT" "git checkout -btopic" "$PC_REPO"
assert_allow_env "checkout restores a path after a revision and separator" "$AGENT" "git checkout other -- somefile" "$PC_REPO"
assert_deny_env "a redirection target is not a checkout path" "$AGENT" "git checkout other > somefile" "$PC_REPO"
printf '%s\n' somefile > "$PC_REPO/paths"
: > "$PC_REPO/empty-paths"
assert_allow_env "checkout restores from HEAD using a separate pathspec file operand" "$AGENT" \
    "git checkout --pathspec-from-file paths HEAD" "$PC_REPO"
assert_allow_env "checkout restores from a branch using a populated pathspec file" "$AGENT" \
    "git checkout other --pathspec-from-file=paths" "$PC_REPO"
assert_deny_env "an empty pathspec file leaves a topic branch checkout" "$AGENT" \
    "git checkout other --pathspec-from-file=empty-paths" "$PC_REPO"
assert_allow_env "checkout can restore from HEAD using pathspecs on stdin" "$AGENT" \
    "git checkout HEAD --pathspec-from-file=-" "$PC_REPO"
if [[ "$DEFAULT_BR" == main ]]; then pc_tag=master; else pc_tag=main; fi
git -C "$PC_REPO" tag "$pc_tag"
assert_deny_env "a default-named tag alone would detach HEAD" "$AGENT" "git checkout $pc_tag" "$PC_REPO"
assert_allow_env "a file restore can use a default-named tag" "$AGENT" "git checkout $pc_tag -- doc.md" "$PC_REPO"
git -C "$PC_REPO" tag -d "$pc_tag" >/dev/null
assert_allow_env "git checkout -- <file> restore is allowed" "$AGENT" "git checkout -- somefile" "$PC_REPO"
assert_allow_env "git checkout <path> (not a ref) is allowed" "$AGENT" "git checkout somefile" "$PC_REPO"
assert_allow_env "git checkout of a tracked file deleted from the worktree is allowed" "$AGENT" \
    "git checkout gonefile" "$PC_REPO"
assert_allow_env "git switch --help is allowed" "$AGENT" "git switch --help" "$PC_REPO"
assert_allow_env "read-only git status is allowed" "$AGENT" "git status" "$PC_REPO"
assert_allow_env "read-only git log is allowed" "$AGENT" "git log --oneline" "$PC_REPO"
assert_allow_env "git commit-tree is not git commit" "$AGENT" "git commit-tree HEAD^{tree} -m x" "$PC_REPO"
assert_allow_env "quoted text mentioning git commit is inert" "$AGENT" "echo 'git commit -m x'" "$PC_REPO"

# A primary checkout with no managed worktrees lets the hook decide these
# restores independently of the rule about writing logs in a managed checkout.
printf '%s\n' tracked > "$TEST_REPO/tracked.txt"
git -C "$TEST_REPO" add tracked.txt
git -C "$TEST_REPO" -c user.email=guard-test@example.com -c user.name=guard-test commit -qm tracked
git -C "$TEST_REPO" branch other
printf '%s\n' tracked.txt > "$TEST_REPO/paths"
assert_allow_env "stderr redirection preserves an explicit restore path" "$AGENT" \
    "git checkout HEAD -- tracked.txt 2>restore.log"
assert_allow_env "a separate redirection target before the path is skipped" "$AGENT" \
    "git checkout HEAD -- 2> restore.log tracked.txt"
assert_allow_env "a path after descriptor duplication still reaches Git" "$AGENT" \
    "git checkout HEAD -- 2>&1 tracked.txt"
assert_allow_env "redirection attached to the path preserves an implicit restore" "$AGENT" \
    "git checkout HEAD tracked.txt>restore.log"
assert_deny_env "a trailing separator and stderr redirection supply no paths" "$AGENT" \
    "git checkout other -- 2> restore.log"
restore_path=tracked.txt assert_allow_env "a quoted environment variable supplies one restore path" "$AGENT" \
    'git checkout HEAD -- "$restore_path"'
restore_dir=. assert_allow_env "a quoted directory and literal filename supply a restore path" "$AGENT" \
    'git checkout HEAD -- "$restore_dir/tracked.txt"'
restore_dir=. assert_allow_env "a braced directory and stderr redirection preserve a restore path" "$AGENT" \
    'git checkout HEAD -- "${restore_dir}/tracked.txt" 2>restore.log'
restore_name=tracked assert_allow_env "a quoted filename between literal path components supplies a restore path" "$AGENT" \
    'git checkout HEAD -- ./"$restore_name".txt'
assert_deny_env "quoted positional parameters can supply zero restore paths" "$AGENT" \
    'git checkout other -- "$@"'
assert_allow_env "a matching shell glob supplies a restore path" "$AGENT" \
    "git checkout HEAD -- *.txt"
assert_deny_env "a glob with no match can leave a trailing separator" "$AGENT" \
    "git checkout other -- *.missing"
assert_allow_env "an unquoted expansion after a literal restore path cannot remove it" "$AGENT" \
    'git checkout other -- tracked.txt $more_paths'
assert_deny_env "an unquoted unset variable alone cannot establish a restore path" "$AGENT" \
    'git checkout other -- $more_paths'
assert_allow_env "stderr redirection preserves a pathspec file operand at HEAD" "$AGENT" \
    "git checkout HEAD --pathspec-from-file=paths 2>restore.log"
assert_allow_env "redirecting to a distinct log preserves a populated pathspec file" "$AGENT" \
    "git checkout other --pathspec-from-file paths 2> restore.log"
assert_deny_env "redirecting into the pathspec file empties it before checkout" "$AGENT" \
    "git checkout other --pathspec-from-file paths 2>./paths"
ln "$TEST_REPO/paths" "$TEST_REPO/paths-link"
assert_deny_env "redirecting to a hard link also empties the pathspec file" "$AGENT" \
    "git checkout other --pathspec-from-file=paths 2>paths-link"

# Compare the guard's decision with Bash and Git on a real two-revision file.
restore_repo="$TEST_REPO/restore-fixture"
git init -q -b main "$restore_repo"
mkdir -p "$restore_repo/docs"
restore_names=(guide.md résumé.md 日本語.md 'C#.md')
for name in "${restore_names[@]}"; do
    printf 'first\n' > "$restore_repo/docs/$name"
done
git -C "$restore_repo" add -- docs
git -C "$restore_repo" -c user.email=guard-test@example.com -c user.name=guard-test commit -qm first
git -C "$restore_repo" branch source
git -C "$restore_repo" branch révision
for name in "${restore_names[@]}"; do
    printf 'second\n' > "$restore_repo/docs/$name"
done
git -C "$restore_repo" -c user.email=guard-test@example.com -c user.name=guard-test commit -qam second
restore_head=$(git -C "$restore_repo" rev-parse HEAD)
printf 'guide.md\n' > "$restore_repo/docs/paths"
printf 'docs/guide.md\n' > "$restore_repo/docs/root-paths"
: > "$restore_repo/paths"
ln -s docs "$restore_repo/docs link"
ln -s "$restore_repo" "$TEST_REPO/reader's checkout"

assert_file_restore() {
    local cmd="$1" expected="$2" cwd="${3:-$restore_repo}"
    local file="$restore_repo/${4:-docs/guide.md}"
    git -C "$restore_repo" restore --source=HEAD --staged --worktree -- "$file"
    printf 'dirty\n' > "$file"
    assert_allow_env "$cmd allows a file restore" "$AGENT" "$cmd" "$cwd"
    TOTAL=$((TOTAL + 1))
    if (cd -- "$cwd" && bash -c "$cmd") && [[ "$(<"$file")" == "$expected" ]] &&
        [[ "$(git -C "$restore_repo" symbolic-ref -q HEAD)" == refs/heads/main ]] &&
        [[ "$(git -C "$restore_repo" rev-parse HEAD)" == "$restore_head" ]]; then
        PASS=$((PASS + 1))
        echo "  PASS: $cmd restored $expected and kept main at $restore_head"
    else
        FAIL=$((FAIL + 1))
        echo "  FAIL: $cmd did not restore $expected with main still at $restore_head"
    fi
}

assert_file_restore 'git checkout HEAD~1 -- guide.md' first "$restore_repo/docs"
assert_file_restore 'git checkout HEAD^ -- guide.md' first "$restore_repo/docs"
assert_file_restore 'git checkout HEAD~1 --pathspec-from-file=paths' first "$restore_repo/docs"
assert_file_restore 'git checkout HEAD docs/*.md' second
assert_file_restore 'cd docs && git checkout HEAD -- *.md' second
assert_file_restore 'cd docs && git checkout source --pathspec-from-file=paths' first
assert_file_restore 'cd docs && git checkout source *.md' first
assert_file_restore 'cd -- . && cd docs\ link && git checkout HEAD^ -- *.md' first "$TEST_REPO/reader's checkout"
assert_file_restore 'cd docs && git -C .. checkout source --pathspec-from-file=docs/root-paths 2>log' first
# A later command must not change the verdict on an earlier restore, and
# reflog / peeled revisions are literal words with explicit restore paths.
assert_file_restore 'git checkout source docs/*.md && git status --short' first
assert_file_restore 'git checkout source docs/*.md ; git status --short' first
assert_file_restore 'git checkout source --pathspec-from-file=docs/root-paths && git status --short' first
assert_file_restore 'cd docs && git checkout source *.md && git status --short' first
assert_file_restore 'cd docs && git checkout source --pathspec-from-file=paths ; git status --short' first
assert_file_restore 'git checkout HEAD@{1} -- docs/guide.md' first
assert_file_restore 'git checkout @{1} -- docs/guide.md' first
assert_file_restore 'git checkout source^{tree} -- docs/guide.md' first
assert_file_restore 'git checkout source^{} -- docs/guide.md' first
assert_file_restore 'git checkout source@{0} --pathspec-from-file=docs/root-paths' first
for name in "${restore_names[@]:1}"; do
    assert_file_restore "git checkout source -- docs/$name" first "$restore_repo" "docs/$name"
done
assert_file_restore 'git checkout révision -- docs/guide.md' first
assert_file_restore 'git checkout révision^{tree} -- docs/guide.md' first
assert_file_restore 'git checkout source -- docs/日*.md' first "$restore_repo" docs/日本語.md
for reader in 'pwd' 'git status --short'; do
    assert_file_restore "$reader && git checkout source -- docs/*.md" first
    assert_file_restore "$reader && git checkout source --pathspec-from-file=docs/root-paths" first
done
assert_file_restore 'pwd; git status -s && cd docs && pwd -P && git checkout source --pathspec-from-file=paths' first
assert_file_restore 'command -v git && printf "%s\n" progress && git status -sb -- docs && git checkout source -- docs/*.md' first
assert_deny_env "a literal non-ASCII ref alone still switches branches" "$AGENT" 'git checkout révision' "$restore_repo"
assert_deny_env "a Unicode file restore before a branch switch still denies the switch" "$AGENT" \
    'git checkout source -- docs/日本語.md && git checkout révision' "$restore_repo"
assert_deny_env "a leading hash after the separator starts a comment" "$AGENT" 'git checkout révision -- #docs/guide.md' "$restore_repo"
assert_deny_env "a read-only prefix cannot populate an empty path list" "$AGENT" \
    'pwd && git checkout source --pathspec-from-file=paths' "$restore_repo"
assert_deny_env "a redirected status can empty the path list before checkout" "$AGENT" \
    'git status --short >docs/root-paths && git checkout source --pathspec-from-file=docs/root-paths' "$restore_repo"
assert_deny_env "a read-only command cannot reestablish evidence after a write" "$AGENT" \
    ': > docs/root-paths && pwd && git checkout source --pathspec-from-file=docs/root-paths' "$restore_repo"
assert_deny_env "a semicolon after a read-only command does not prove the preceding cd succeeded" "$AGENT" \
    'cd docs && pwd; git checkout source --pathspec-from-file=paths' "$restore_repo"
assert_deny_env "a lone ancestry revision can detach HEAD" "$AGENT" 'git checkout HEAD^' "$restore_repo"
assert_deny_env "a quoted byte in the original cwd preserves an empty path-list check" "$AGENT" \
    'cd . && git checkout source --pathspec-from-file=paths' "$TEST_REPO/reader's checkout"
assert_deny_env "an unmatched glob cannot establish an implicit restore" "$AGENT" \
    'git checkout source docs/*.missing' "$restore_repo"
assert_deny_env "a preceding write invalidates evidence from a populated path list" "$AGENT" \
    'cd docs && : > paths && git checkout source --pathspec-from-file=paths' "$restore_repo"
assert_deny_env "a redirection after cd can empty the path list used by git -C" "$AGENT" \
    'cd docs && git -C .. checkout source --pathspec-from-file=docs/root-paths 2>root-paths' "$restore_repo"
: > "$restore_repo/docs/-notes.md"
assert_deny_env "an implicit path glob can also expand to an option" "$AGENT" \
    'git checkout source *.md' "$restore_repo/docs"

# Documentation passed to the hook as command text, never executed (#15487).
cat_doc="cat > $PC_WT/examples.md <<'EOF'
git checkout nosuchref
| gh pr checkout 7 |
EOF"
verdict_doc="./.loom/scripts/post-verdict.sh 1 approved abc --body-file - <<'EOF'
| git commit -m x |
EOF"
issue_doc="gh issue create --title t --body 'line one
git checkout nosuchref
'"
assert_allow_env "quoted cat heredoc contains checkout examples" "$AGENT" "$cat_doc" "$PC_REPO"
assert_allow_env "quoted verdict stdin contains a commit table row" "$AGENT" "$verdict_doc" "$PC_REPO"
assert_allow_env "single-quoted multiline gh issue body contains a checkout example" "$AGENT" "$issue_doc" "$PC_REPO"

assert_deny_env "checkout after the heredoc terminator" "$AGENT" \
    "cat > $PC_WT/examples.md <<'EOF'
literal
EOF
git checkout nosuchref" "$PC_REPO"
assert_deny_env "commit chained after the closing body quote" "$AGENT" \
    "gh issue create --body 'line one
line two' && git commit -m x" "$PC_REPO"
assert_deny_env "PR checkout after a semicolon" "$AGENT" \
    "gh issue create --body 'line one
line two'; gh pr checkout 7" "$PC_REPO"
assert_deny_env "quoted heredoc fed to bash executes" "$AGENT" \
    "bash <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "multiline bash -c argument executes" "$AGENT" \
    "bash -c '
git checkout nosuchref
'" "$PC_REPO"
assert_deny_env "unquoted cat heredoc keeps its existing decision" "$AGENT" \
    "cat > $PC_WT/examples.md <<EOF
git checkout nosuchref
EOF" "$PC_REPO"

# --- #15504: the sanctioned issue-filing and verdict-posting forms -------------
# Same state as the #15487 block above. Every approval carries --review-started
# and one --issue-body-sha per linked issue (judge.md, #12614), and
# create-issue.sh is the mandated way to file (CLAUDE.md, #5047). Each new
# allowance below is pinned by its own executable controls.
verdict_ts=2026-01-01T00:00:00Z
verdict_flag_doc="./.loom/scripts/post-verdict.sh 1 approved abc --review-started $verdict_ts --body-file - <<'EOF'
| git commit -m x |
EOF"
assert_allow_env "verdict stdin with --review-started contains a commit table row" "$AGENT" "$verdict_flag_doc" "$PC_REPO"
verdict_set_doc="./.loom/scripts/post-verdict.sh 1 approved abc --issue-body-sha 7=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef --review-started 2026-11-30T07:03:23.880119535+00:00 --issue-body-sha 8=ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789 --body-file - <<'EOF'
| git commit -m x |
EOF"
assert_allow_env "verdict flags are a set in any order and --issue-body-sha repeats" "$AGENT" "$verdict_set_doc" "$PC_REPO"
assert_allow_env "verdict stdin without the leading ./ is the same script" "$AGENT" \
    ".loom/scripts/post-verdict.sh 1 approved abc --body-file - <<'EOF'
| git commit -m x |
EOF" "$PC_REPO"
assert_allow_env "verdict stdin without the leading ./ accepts the flag set too" "$AGENT" \
    ".loom/scripts/post-verdict.sh 1 changes-requested abc --review-started $verdict_ts --body-file - <<'EOF'
| git commit -m x |
EOF" "$PC_REPO"
assert_deny_env "verdict: unknown flag" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --bogus x --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: --acknowledged-comment is outside the admitted flag set" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --acknowledged-comment 123 --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: --reviews-reconciled is outside the admitted flag set" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --reviews-reconciled 'x' --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: --body-file names a path, not stdin" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --review-started $verdict_ts --body-file notes.md <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: no --body-file at all" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --review-started $verdict_ts <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: non-hex sha" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved zzzz --review-started $verdict_ts --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: non-hex --issue-body-sha" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --issue-body-sha 7=zzzz --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: --issue-body-sha without N=HASH" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --issue-body-sha 0123456789abcdef --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: --review-started value is not RFC 3339" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --review-started 2026-01-01 --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: a flag before the positional arguments" "$AGENT" \
    "./.loom/scripts/post-verdict.sh --review-started $verdict_ts 1 approved abc --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: commit chained on the opener line" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --review-started $verdict_ts --body-file - <<'EOF' && git commit -m x
y
EOF" "$PC_REPO"
assert_deny_env "verdict: checkout after the heredoc terminator" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --review-started $verdict_ts --body-file - <<'EOF'
y
EOF
git checkout nosuchref" "$PC_REPO"
assert_deny_env "verdict: unquoted heredoc delimiter" "$AGENT" \
    "./.loom/scripts/post-verdict.sh 1 approved abc --review-started $verdict_ts --body-file - <<EOF
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: heredoc fed to bash executes" "$AGENT" \
    "bash <<'EOF'
./.loom/scripts/post-verdict.sh 1 approved abc --review-started $verdict_ts --body-file -
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: heredoc fed to python3 executes" "$AGENT" \
    "python3 - <<'EOF'
./.loom/scripts/post-verdict.sh 1 approved abc --review-started $verdict_ts --body-file -
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: multiline bash -c argument executes" "$AGENT" \
    "bash -c './.loom/scripts/post-verdict.sh 1 approved abc --review-started $verdict_ts --body-file - <<EOF
y
EOF
git checkout nosuchref'" "$PC_REPO"
assert_deny_env "verdict: a file write before it could replace its script" "$AGENT" \
    "cat > .loom/scripts/post-verdict.sh <<'EOF'
x
EOF
./.loom/scripts/post-verdict.sh 1 approved abc --review-started $verdict_ts --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "verdict: reached through a path other than [.]/.loom/scripts/post-verdict.sh" "$AGENT" \
    "../.loom/scripts/post-verdict.sh 1 approved abc --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"

issue_ci_doc="./.loom/scripts/create-issue.sh --title t --label loom:triage --body 'line one
git checkout nosuchref
'"
assert_allow_env "create-issue.sh --body carries a checkout example" "$AGENT" "$issue_ci_doc" "$PC_REPO"
assert_allow_env "create-issue.sh without the leading ./ carries a checkout example" "$AGENT" \
    ".loom/scripts/create-issue.sh --title t --body 'line one
git checkout nosuchref
'" "$PC_REPO"
assert_allow_env "gh issue comment --body carries a checkout example" "$AGENT" \
    "gh issue comment 1 --body 'line one
git checkout nosuchref
'" "$PC_REPO"
assert_allow_env "gh pr create --body carries a checkout example" "$AGENT" \
    "gh pr create --title t --body 'line one
git checkout nosuchref
'" "$PC_REPO"
assert_deny_env "gh pr create: commit chained after the closing body quote" "$AGENT" \
    "gh pr create --body 'line one
line two' && git commit -m x" "$PC_REPO"
assert_deny_env "gh issue comment: PR checkout after a semicolon" "$AGENT" \
    "gh issue comment 1 --body 'line one
line two'; gh pr checkout 7" "$PC_REPO"
assert_deny_env "create-issue.sh: checkout on the line after the closing body quote" "$AGENT" \
    "./.loom/scripts/create-issue.sh --title t --body 'line one'
git checkout nosuchref" "$PC_REPO"
assert_deny_env "create-issue.sh: multiline bash -c argument executes" "$AGENT" \
    "bash -c './.loom/scripts/create-issue.sh --title t --body \"line one\"
git checkout nosuchref'" "$PC_REPO"
assert_deny_env "create-issue.sh: double-quoted body can expand, so it stays visible" "$AGENT" \
    "./.loom/scripts/create-issue.sh --title t --body \"line one
git checkout nosuchref\"" "$PC_REPO"
assert_deny_env "gh pr create: unquoted body is a command line" "$AGENT" \
    "gh pr create --title t --body line_one
git checkout nosuchref" "$PC_REPO"
assert_deny_env "gh pr create: command substitution in an option word stays visible" "$AGENT" \
    "gh pr create --title \"\$(git checkout nosuchref)\" --body 'line one
line two'" "$PC_REPO"
assert_deny_env "create-issue.sh reached through a path other than [.]/.loom/scripts" "$AGENT" \
    "../.loom/scripts/create-issue.sh --title t --body 'line one
git checkout nosuchref
'" "$PC_REPO"

issue_stdin_doc="gh issue create --title t --body-file - <<'EOF'
git checkout nosuchref
EOF"
assert_allow_env "gh issue create reads a checkout example from stdin" "$AGENT" "$issue_stdin_doc" "$PC_REPO"
assert_allow_env "gh issue create stdin form with a double-quoted title and a label" "$AGENT" \
    "gh issue create --title \"fix: thing\" --label loom:triage --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "gh issue create: commit chained on the opener line" "$AGENT" \
    "gh issue create --title t --body-file - <<'EOF' && git commit -m x
y
EOF" "$PC_REPO"
assert_deny_env "gh issue create: checkout after the heredoc terminator" "$AGENT" \
    "gh issue create --title t --body-file - <<'EOF'
y
EOF
git checkout nosuchref" "$PC_REPO"
assert_deny_env "gh issue create: unquoted heredoc delimiter" "$AGENT" \
    "gh issue create --title t --body-file - <<EOF
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "gh issue create: heredoc fed to bash executes" "$AGENT" \
    "bash <<'EOF'
gh issue create --title t --body-file -
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "gh issue create: heredoc fed to python3 executes" "$AGENT" \
    "python3 - <<'EOF'
gh issue create --title t --body-file -
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "gh issue create: multiline bash -c argument executes" "$AGENT" \
    "bash -c 'gh issue create --title t --body-file - <<EOF
y
EOF
git checkout nosuchref'" "$PC_REPO"
assert_deny_env "gh issue create: --body-file names a path, not stdin" "$AGENT" \
    "gh issue create --title t --body-file notes.md <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "gh issue create: command substitution in an option word stays visible" "$AGENT" \
    "gh issue create --title \"\$(git checkout nosuchref)\" --body-file - <<'EOF'
y
EOF" "$PC_REPO"
# The delimiter is read from the FIRST `<<` on the line, so a `<` inside an
# option word could point that read at the word. The second shape is the
# bypass that would otherwise open: a one-space "terminator" found only after
# a real `git checkout`, hiding that line inside the masked block.
assert_deny_env "gh issue create: a '<' inside a quoted word misplaces the delimiter read" "$AGENT" \
    "gh issue create --title 'a<<' --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "gh issue create: '<' in a quoted word plus a fake terminator after the real one" "$AGENT" \
    "gh issue create --title 'a<<' 'x' --body-file - <<'EOF'
y
EOF
git checkout nosuchref
 
" "$PC_REPO"
assert_deny_env "gh issue create: a file write before it could replace gh" "$AGENT" \
    "cat > gh <<'EOF'
x
EOF
gh issue create --title t --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"

ci_stdin_doc="./.loom/scripts/create-issue.sh --title t --body-file - <<'EOF'
git checkout nosuchref
EOF"
assert_allow_env "create-issue.sh reads a checkout example from stdin" "$AGENT" "$ci_stdin_doc" "$PC_REPO"
assert_allow_env "create-issue.sh without the leading ./, with a single-quoted title" "$AGENT" \
    ".loom/scripts/create-issue.sh --title 'fix: thing' --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "create-issue.sh: checkout after the heredoc terminator" "$AGENT" \
    "./.loom/scripts/create-issue.sh --title t --body-file - <<'EOF'
y
EOF
git checkout nosuchref" "$PC_REPO"
assert_deny_env "create-issue.sh: unquoted heredoc delimiter" "$AGENT" \
    "./.loom/scripts/create-issue.sh --title t --body-file - <<EOF
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "create-issue.sh: heredoc fed to bash executes" "$AGENT" \
    "bash <<'EOF'
./.loom/scripts/create-issue.sh --title t --body-file -
git checkout nosuchref
EOF" "$PC_REPO"

# --- #16098: the judge.md approval spelling, with double-quoted variables ------
# Same state as the #15504 block above. judge.md writes every approval as
# `post-verdict.sh <number> approved "$VERDICT_SHA" --review-started
# "$REVIEW_STARTED" --issue-body-sha "<N>=$ISSUE_HASH_N"`, because a Judge
# captures those values at review start, and #15504 admitted literals only --
# so the prescribed spelling was still denied in a primary checkout during an
# agent step. Inside double quotes a BARE name performs no substitution, no
# word splitting and no globbing, so it is admitted in the four value
# positions of the verdict opener and nowhere else; the deny rows below pin
# every neighbouring spelling that could execute back to deny.
vq='./.loom/scripts/post-verdict.sh'
vq_body="git checkout nosuchref
EOF"
assert_allow_env "verdict variable: --review-started takes a double-quoted variable" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: --review-started takes a braced double-quoted variable" "$AGENT" \
    "$vq 1 approved abc --review-started \"\${REVIEW_STARTED}\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: the judge.md approval spelling in every value position" "$AGENT" \
    "$vq 1 approved \"\$VERDICT_SHA\" --review-started \"\$REVIEW_STARTED\" --issue-body-sha \"7=\$ISSUE_HASH_7\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: braced variables, a variable PR number and a variable issue number" "$AGENT" \
    "$vq \"\$N\" approved \"\$VERDICT_SHA\" --review-started \"\${REVIEW_STARTED}\" --issue-body-sha \"\$N=\${ISSUE_HASH_N}\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: --issue-body-sha takes a double-quoted variable" "$AGENT" \
    "$vq 1 approved abc --issue-body-sha \"\$ISSUE_SHA\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: --issue-body-sha mixes a variable number with a literal hash" "$AGENT" \
    "$vq 1 approved abc --issue-body-sha \"\$N=0123456789abcdef\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: a variable sha on its own" "$AGENT" \
    "$vq 1 approved \"\$VERDICT_SHA\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: variable flag values in either order, --issue-body-sha repeating" "$AGENT" \
    "$vq 1 approved abc --issue-body-sha \"7=\$ISSUE_HASH_7\" --review-started \"\$REVIEW_STARTED\" --issue-body-sha \"8=\$ISSUE_HASH_8\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: literal and variable values side by side" "$AGENT" \
    "$vq 1 approved abc --review-started $verdict_ts --issue-body-sha \"7=\$ISSUE_HASH_7\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: changes-requested with variable values" "$AGENT" \
    "$vq 1 changes-requested \"\$VERDICT_SHA\" --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: without the leading ./" "$AGENT" \
    ".loom/scripts/post-verdict.sh \"\$N\" approved \"\$VERDICT_SHA\" --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: a name may begin with an underscore and carry digits" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$_REVIEW_STARTED_1\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_allow_env "verdict variable: a cat file-write block may follow the variable-valued opener" "$AGENT" \
    "$vq \"\$N\" approved \"\$VERDICT_SHA\" --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF'
$vq_body
cat > $PC_WT/examples.md <<'EOF'
git commit -m x
EOF" "$PC_REPO"
assert_deny_env "verdict variable: command substitution in a flag value" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$(git checkout nosuchref)\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: backtick substitution in a flag value" "$AGENT" \
    "$vq 1 approved abc --review-started \"\`git checkout nosuchref\`\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: a :- modifier carrying command substitution" "$AGENT" \
    "$vq 1 approved abc --review-started \"\${REVIEW_STARTED:-\$(git checkout nosuchref)}\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: an array subscript carrying command substitution" "$AGENT" \
    "$vq 1 approved abc --review-started \"\${REVIEW_STARTED[\$(git checkout nosuchref)]}\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: command substitution adjacent after the variable" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$REVIEW_STARTED\$(git checkout nosuchref)\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: backticks adjacent after the variable" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$REVIEW_STARTED\`git checkout nosuchref\`\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: command substitution adjacent after a braced variable" "$AGENT" \
    "$vq 1 approved abc --review-started \"\${REVIEW_STARTED}\$(git checkout nosuchref)\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: arithmetic expansion" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$((1+1))\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: command substitution in the positional sha" "$AGENT" \
    "$vq 1 approved \"\$(git checkout nosuchref)\" --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: command substitution in the PR number" "$AGENT" \
    "$vq \"\$(git checkout nosuchref)\" approved abc --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: command substitution inside --issue-body-sha" "$AGENT" \
    "$vq 1 approved abc --issue-body-sha \"7=\$(git checkout nosuchref)\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: unquoted variable reference in a flag value" "$AGENT" \
    "$vq 1 approved abc --review-started \$REVIEW_STARTED --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: unquoted variable reference in the positional sha" "$AGENT" \
    "$vq 1 approved \$VERDICT_SHA --body-file - <<'EOF'
$vq_body" "$PC_REPO"
# The masker requires the verdict opener to be the first non-blank line, so no
# assignment in the same command can establish an admitted variable -- with or
# without a live substitution on that earlier line.
assert_deny_env "verdict variable: an assignment on the line before the opener" "$AGENT" \
    "REVIEW_STARTED=$verdict_ts
$vq 1 approved abc --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: an assignment carrying command substitution on the line before the opener" "$AGENT" \
    "REVIEW_STARTED=\$(git checkout nosuchref)
$vq 1 approved abc --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: an assignment prefix on the opener line" "$AGENT" \
    "REVIEW_STARTED=x $vq 1 approved abc --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: a non-variable double-quoted timestamp" "$AGENT" \
    "$vq 1 approved abc --review-started \"not-a-ts\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: a double-quoted RFC 3339 timestamp is not a variable" "$AGENT" \
    "$vq 1 approved abc --review-started \"$verdict_ts\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: a non-hex --issue-body-sha composite" "$AGENT" \
    "$vq 1 approved abc --issue-body-sha \"7=zzzz\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: an --issue-body-sha composite with an empty hash" "$AGENT" \
    "$vq 1 approved abc --issue-body-sha \"7=\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: an indirect expansion" "$AGENT" \
    "$vq 1 approved abc --review-started \"\${!REVIEW_STARTED}\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: a length expansion" "$AGENT" \
    "$vq 1 approved abc --review-started \"\${#REVIEW_STARTED}\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: a :- modifier without command substitution" "$AGENT" \
    "$vq 1 approved abc --review-started \"\${REVIEW_STARTED:-x}\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: a variable in a flag name" "$AGENT" \
    "$vq 1 approved abc \"\$FLAG\" x --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: a blank inside the quotes" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$REVIEW_STARTED \" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: two quoted variables glued together" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$REVIEW_STARTED\"\"\$X\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: '<' after the variable name" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$REVIEW_STARTED<<\" --body-file - <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: --body-file takes a variable, not stdin" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$REVIEW_STARTED\" --body-file \"\$BODY\" <<'EOF'
$vq_body" "$PC_REPO"
assert_deny_env "verdict variable: commit chained on the opener line" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF' && git commit -m x
y
EOF" "$PC_REPO"
assert_deny_env "verdict variable: checkout after the heredoc terminator" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$REVIEW_STARTED\" --body-file - <<'EOF'
y
EOF
git checkout nosuchref" "$PC_REPO"
assert_deny_env "verdict variable: unquoted heredoc delimiter" "$AGENT" \
    "$vq 1 approved abc --review-started \"\$REVIEW_STARTED\" --body-file - <<EOF
git checkout nosuchref
EOF" "$PC_REPO"
# The allowance is scoped to the verdict opener: the issue-filing and file-write
# openers take literal words only, as before.
assert_deny_env "gh issue create: a double-quoted variable title stays outside the allowance" "$AGENT" \
    "gh issue create --title \"\$TITLE\" --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "create-issue.sh: a double-quoted variable title stays outside the allowance" "$AGENT" \
    "./.loom/scripts/create-issue.sh --title \"\$TITLE\" --body-file - <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"
assert_deny_env "cat: a double-quoted variable target stays outside the allowance" "$AGENT" \
    "cat > \"\$NOTES\" <<'EOF'
git checkout nosuchref
EOF" "$PC_REPO"

# --- repo#921: sanctioned comment writers and apostrophe-bearing --body ------
# Same state as the #15504 block above. post-comment.sh, gh pr comment and
# gh issue comment fed from stdin (`--body-file - <<'DELIM'`) and single-quoted
# `--body` values carrying the `'"'"'` contraction idiom are inert
# documentation; each new allowance is pinned by executable deny controls.
post_comment_doc="./.loom/scripts/post-comment.sh 1 --body-file - <<'EOF'
git commit -m z
EOF"
post_comment_table_doc="./.loom/scripts/post-comment.sh 1 --body-file - <<'EOF'
| git commit -m z | deny |
EOF"
gh_pr_comment_stdin_doc="gh pr comment 7 --body-file - <<'EOF'
git commit -m z
EOF"
gh_issue_comment_stdin_doc="gh issue comment 1 --body-file - <<'EOF'
git commit -m z
EOF"
assert_allow_env "post-comment.sh stdin body contains a bare git commit line" "$AGENT" "$post_comment_doc" "$PC_REPO"
assert_allow_env "post-comment.sh stdin body contains a git commit probe table row" "$AGENT" "$post_comment_table_doc" "$PC_REPO"
assert_allow_env "post-comment.sh without the leading ./ reads a git commit line from stdin" "$AGENT" \
    ".loom/scripts/post-comment.sh 1 --body-file - <<'EOF'
git commit -m z
EOF" "$PC_REPO"
assert_allow_env "post-comment.sh stdin body with literal flags (--pr, --repo)" "$AGENT" \
    "./.loom/scripts/post-comment.sh 7 --pr --repo owner/repo --body-file - <<'EOF'
| git commit -m z | deny |
EOF" "$PC_REPO"
assert_allow_env "gh pr comment stdin body contains a bare git commit line" "$AGENT" "$gh_pr_comment_stdin_doc" "$PC_REPO"
assert_allow_env "gh pr comment stdin body with literal --repo option" "$AGENT" \
    "gh pr comment 7 --repo owner/repo --body-file - <<'EOF'
| git commit -m z | deny |
EOF" "$PC_REPO"
assert_allow_env "gh issue comment stdin body contains a bare git commit line" "$AGENT" "$gh_issue_comment_stdin_doc" "$PC_REPO"
assert_allow_env "gh issue comment stdin body with dash heredoc and double-quoted literal option" "$AGENT" \
    "gh issue comment 1 --repo \"owner/repo\" --body-file - <<-'EOF'
	git commit -m z
	EOF" "$PC_REPO"

# Apostrophe-bearing single-quoted --body values using the '"'"' idiom.
assert_allow_env "gh issue create --body with '\"'\"' apostrophe carries a checkout example" "$AGENT" \
    "gh issue create --title t --body 'it'\"'\"'s line one
git checkout nosuchref
'" "$PC_REPO"
assert_allow_env "gh issue comment --body with '\"'\"' apostrophe carries a commit example" "$AGENT" \
    "gh issue comment 1 --body 'it'\"'\"'s line one
git commit -m z
'" "$PC_REPO"
assert_allow_env "gh pr create --body with multiple '\"'\"' apostrophes carries a checkout example" "$AGENT" \
    "gh pr create --title t --body 'it'\"'\"'s don'\"'\"'t
git checkout nosuchref
'" "$PC_REPO"
assert_allow_env "create-issue.sh --body with '\"'\"' apostrophe carries a checkout example" "$AGENT" \
    "./.loom/scripts/create-issue.sh --title t --body 'it'\"'\"'s line one
git checkout nosuchref
'" "$PC_REPO"
assert_allow_env "gh issue comment --body with '\"'\"' apostrophe at word boundaries" "$AGENT" \
    "gh issue comment 1 --body ''\"'\"'starts
git commit -m z
ends'\"'\"''" "$PC_REPO"

# Deny controls for the new stdin-fed comment openers.
assert_deny_env "post-comment.sh: commit chained on the opener line" "$AGENT" \
    "./.loom/scripts/post-comment.sh 1 --body-file - <<'EOF' && git commit -m x
y
EOF" "$PC_REPO"
assert_deny_env "gh pr comment: commit chained on the opener line" "$AGENT" \
    "gh pr comment 7 --body-file - <<'EOF' && git commit -m x
y
EOF" "$PC_REPO"
assert_deny_env "gh issue comment: commit chained with semicolon on the opener line" "$AGENT" \
    "gh issue comment 1 --body-file - <<'EOF'; git commit -m x
y
EOF" "$PC_REPO"
assert_deny_env "post-comment.sh: checkout after the heredoc terminator" "$AGENT" \
    "./.loom/scripts/post-comment.sh 1 --body-file - <<'EOF'
y
EOF
git checkout nosuchref" "$PC_REPO"
assert_deny_env "gh pr comment: checkout after the heredoc terminator" "$AGENT" \
    "gh pr comment 7 --body-file - <<'EOF'
y
EOF
git checkout nosuchref" "$PC_REPO"
assert_deny_env "gh issue comment: checkout after the heredoc terminator" "$AGENT" \
    "gh issue comment 1 --body-file - <<'EOF'
y
EOF
git checkout nosuchref" "$PC_REPO"
assert_deny_env "post-comment.sh: unquoted heredoc delimiter" "$AGENT" \
    "./.loom/scripts/post-comment.sh 1 --body-file - <<EOF
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "gh pr comment: unquoted heredoc delimiter" "$AGENT" \
    "gh pr comment 7 --body-file - <<EOF
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "gh issue comment: unquoted heredoc delimiter" "$AGENT" \
    "gh issue comment 1 --body-file - <<EOF
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "post-comment.sh: heredoc fed to bash executes" "$AGENT" \
    "bash <<'EOF'
./.loom/scripts/post-comment.sh 1 --body-file -
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "gh pr comment: heredoc fed to python3 executes" "$AGENT" \
    "python3 - <<'EOF'
gh pr comment 7 --body-file -
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "gh issue comment: multiline bash -c argument executes" "$AGENT" \
    "bash -c 'gh issue comment 1 --body-file - <<EOF
y
EOF
git commit -m z'" "$PC_REPO"
assert_deny_env "post-comment.sh: --body-file names a path, not stdin" "$AGENT" \
    "./.loom/scripts/post-comment.sh 1 --body-file notes.md <<'EOF'
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "gh pr comment: --body-file names a path, not stdin" "$AGENT" \
    "gh pr comment 7 --body-file notes.md <<'EOF'
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "gh issue comment: --body-file names a path, not stdin" "$AGENT" \
    "gh issue comment 1 --body-file notes.md <<'EOF'
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "post-comment.sh: command substitution in an option word stays visible" "$AGENT" \
    "./.loom/scripts/post-comment.sh 1 --repo \"\$(git checkout nosuchref)\" --body-file - <<'EOF'
y
EOF" "$PC_REPO"
assert_deny_env "post-comment.sh: backtick substitution in an option word stays visible" "$AGENT" \
    "./.loom/scripts/post-comment.sh 1 --repo \"\`git checkout nosuchref\`\" --body-file - <<'EOF'
y
EOF" "$PC_REPO"
assert_deny_env "gh pr comment: command substitution in an option word stays visible" "$AGENT" \
    "gh pr comment 7 --repo \"\$(git checkout nosuchref)\" --body-file - <<'EOF'
y
EOF" "$PC_REPO"
assert_deny_env "gh pr comment: backtick substitution in an option word stays visible" "$AGENT" \
    "gh pr comment 7 --repo \"\`git checkout nosuchref\`\" --body-file - <<'EOF'
y
EOF" "$PC_REPO"
assert_deny_env "gh issue comment: command substitution in an option word stays visible" "$AGENT" \
    "gh issue comment 1 --repo \"\$(git checkout nosuchref)\" --body-file - <<'EOF'
y
EOF" "$PC_REPO"
assert_deny_env "gh issue comment: backtick substitution in an option word stays visible" "$AGENT" \
    "gh issue comment 1 --repo \"\`git checkout nosuchref\`\" --body-file - <<'EOF'
y
EOF" "$PC_REPO"
assert_deny_env "post-comment.sh: a file write before it could replace its script" "$AGENT" \
    "cat > .loom/scripts/post-comment.sh <<'EOF'
x
EOF
./.loom/scripts/post-comment.sh 1 --body-file - <<'EOF'
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "gh pr comment: a file write before it could replace gh" "$AGENT" \
    "cat > gh <<'EOF'
x
EOF
gh pr comment 7 --body-file - <<'EOF'
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "post-comment.sh: reached through a path other than [.]/.loom/scripts/post-comment.sh" "$AGENT" \
    "../.loom/scripts/post-comment.sh 1 --body-file - <<'EOF'
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "post-comment.sh: missing numeric issue/PR argument" "$AGENT" \
    "./.loom/scripts/post-comment.sh --body-file - <<'EOF'
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "post-comment.sh: double-quoted variable argument stays outside the allowance" "$AGENT" \
    "./.loom/scripts/post-comment.sh \"\$N\" --body-file - <<'EOF'
git commit -m z
EOF" "$PC_REPO"
assert_deny_env "gh pr comment: a '<' inside a quoted option word misplaces the delimiter read" "$AGENT" \
    "gh pr comment 7 --repo 'a<<' --body-file - <<'EOF'
git commit -m z
EOF" "$PC_REPO"

# Deny controls for the --body arm with apostrophe quoting.
assert_deny_env "gh issue create --body: arbitrary double-quoted command substitution spliced into body" "$AGENT" \
    "gh issue create --title t --body 'it'\"\$(git commit -m z)\"'s line one
line two'" "$PC_REPO"
assert_deny_env "gh issue create --body: arbitrary double-quoted text spliced into body is not admitted" "$AGENT" \
    "gh issue create --title t --body 'it'\"not-a-quote\"'s line one
git checkout nosuchref
'" "$PC_REPO"
assert_deny_env "gh issue create --body: backslash-escaped apostrophe is outside the '\"'\"' idiom" "$AGENT" \
    "gh issue create --title t --body 'it'\''s line one
git checkout nosuchref
'" "$PC_REPO"
assert_deny_env "gh issue comment --body: commit chained after apostrophe-bearing body" "$AGENT" \
    "gh issue comment 1 --body 'it'\"'\"'s line one
line two' && git commit -m x" "$PC_REPO"
assert_deny_env "gh issue create --body: command substitution in double-quoted option word stays visible" "$AGENT" \
    "gh issue create --title \"\$(git checkout nosuchref)\" --body 'it'\"'\"'s line one
line two'" "$PC_REPO"
assert_deny_env "gh issue comment --body: backtick in double-quoted option word stays visible" "$AGENT" \
    "gh issue comment 1 --repo \"\`git checkout nosuchref\`\" --body 'it'\"'\"'s line one
line two'" "$PC_REPO"

assert_allow_env "worktree.sh invocation is allowed" "$AGENT" "./.loom/scripts/worktree.sh 5" "$PC_REPO"
assert_allow_env "merge-pr.sh invocation is allowed" "$AGENT" "./.loom/scripts/merge-pr.sh 5" "$PC_REPO"
assert_allow_env "resync-installed.sh invocation is allowed" "$AGENT" "./.loom/scripts/resync-installed.sh" "$PC_REPO"

# --- #15483: LOOM_WORKSPACE narrows the guard to the workspace's own clone ---
# The dispatcher exports LOOM_SWEEP_ID and LOOM_WORKSPACE together. This
# block exports the sweep id for its duration and
# passes the workspace per invocation. Every case above ran with LOOM_WORKSPACE
# unset — the fail-closed half of the rule — so the two halves together cover
# each shape with and without the signal.
export LOOM_SWEEP_ID=step-builder-1-1
PC_WS="LOOM_WORKSPACE=$PC_REPO"
PC_FIXTURE=$(make_standalone_repo)
PC_OUTSIDE=$(mktemp -d 2>/dev/null)   # a cwd inside no repository at all
PC_NESTED="$PC_REPO/throwaway-clone"  # a second repository INSIDE the workspace dir
mkdir -p "$PC_NESTED"
git -C "$PC_NESTED" init -q >/dev/null 2>&1

# ALLOW: a repository other than the workspace's is out of scope
assert_allow_env "A: git commit in an independent repository (tool-call cwd) is allowed" "$PC_WS" \
    "git commit -q -m second" "$PC_FIXTURE"
assert_allow_env "cd <independent> && git commit from the workspace cwd is allowed" "$PC_WS" \
    "cd $PC_FIXTURE && git commit -q -m second" "$PC_REPO"
assert_allow_env "cd <independent> && git commit from a worktree cwd is allowed" "$PC_WS" \
    "cd $PC_FIXTURE && git commit -q -m second" "$PC_WT"
assert_allow_env "B: git -C <independent> commit from a cwd outside any repository is allowed" "$PC_WS" \
    "git -C $PC_FIXTURE commit -q -m second" "$PC_OUTSIDE"
assert_allow_env "git -C <independent> commit from the workspace cwd is allowed" "$PC_WS" \
    "git -C $PC_FIXTURE commit -q -m second" "$PC_REPO"
assert_allow_env "D: mkdir + init + commit of a directory that already exists is allowed" "$PC_WS" \
    "mkdir -p $PC_FIXTURE && cd $PC_FIXTURE && git init -q -b main && git commit --allow-empty -q -m first" "$PC_OUTSIDE"
assert_allow_env "git checkout -b in an independent repository is allowed" "$PC_WS" "git checkout -b x" "$PC_FIXTURE"
assert_allow_env "git switch -c in an independent repository is allowed" "$PC_WS" "git switch -c x" "$PC_FIXTURE"
assert_allow_env "a second repository nested inside the workspace directory is allowed" "$PC_WS" \
    "git commit -q -m second" "$PC_NESTED"

# Explicit selectors are relative to Git's final -C directory. A linked
# worktree's .git is a gitfile; its common directory alone cannot identify it.
ln -s "$TEST_REPO" "$PC_REPO/independent repo"
for pc_target in 'independent repo' .loom/worktrees/issue-1; do
    for pc_command in 'switch other' 'checkout other' 'commit --allow-empty -m test'; do
        assert_allow_env "joined selectors target $pc_target for $pc_command" "$PC_WS" \
            "git --git-dir='$pc_target/.git' --work-tree='$pc_target' $pc_command" "$PC_REPO"
        assert_allow_env "separate selectors target $pc_target for $pc_command" "$PC_WS" \
            "git --git-dir '$pc_target/.git' --work-tree '$pc_target' $pc_command" "$PC_REPO"
        assert_allow_env "inline selectors target $pc_target for $pc_command" "$PC_WS" \
            "GIT_DIR='$pc_target/.git' GIT_WORK_TREE='$pc_target' git $pc_command" "$PC_REPO"
        assert_allow_env "env selectors target $pc_target for $pc_command" "$PC_WS" \
            "env GIT_DIR='$pc_target/.git' GIT_WORK_TREE='$pc_target' git $pc_command" "$PC_REPO"
        assert_allow_env "exported selectors target $pc_target for $pc_command" "$PC_WS" \
            "export GIT_DIR='$pc_target/.git' GIT_WORK_TREE='$pc_target'; git $pc_command" "$PC_REPO"
        assert_allow_env "env -C selects $pc_target for $pc_command" "$PC_WS" \
            "env -C '$pc_target' git $pc_command" "$PC_REPO"
        assert_allow_env "env --chdir selects $pc_target for $pc_command" "$PC_WS" \
            "env --chdir='$pc_target' git $pc_command" "$PC_REPO"
    done
done
for pc_lookup in "printf '%s\n' progress" 'command -v git' 'command -V git'; do
    for pc_command in 'switch other' 'checkout other' 'commit --allow-empty -m test'; do
        assert_allow_env "exported selectors survive $pc_lookup before git $pc_command" "$PC_WS" \
            "export GIT_DIR='independent repo/.git' GIT_WORK_TREE='independent repo'; $pc_lookup; git $pc_command" "$PC_REPO"
    done
done
for pc_writer in 'printf -v GIT_DIR %s .git' 'printf %n GIT_DIR' 'command unset GIT_DIR' 'printf "$fmt" GIT_DIR'; do
    assert_deny_env "selector tracking stays conservative across $pc_writer" "$PC_WS" \
        "export GIT_DIR='independent repo/.git'; $pc_writer; git commit -m test" "$PC_REPO"
done
assert_allow_env "separate exports survive an intervening Git command" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git && export GIT_WORK_TREE=throwaway-clone; git status; git switch other" "$PC_REPO"
assert_allow_env "a later export of a shell variable passes it to Git" "$PC_WS" \
    "GIT_DIR=throwaway-clone/.git; export GIT_DIR; git commit -m test" "$PC_REPO"
assert_deny_env "an unexported shell variable does not select a repository" "$PC_WS" \
    "GIT_DIR=throwaway-clone/.git; git commit -m test" "$PC_REPO"
assert_deny_env "a command prefix overrides an exported selector" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git; GIT_DIR=.git git commit -m test" "$PC_REPO"
assert_deny_env "an export builtin with a prefix can replace its previous value" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git; GIT_DIR=.git export GIT_DIR; git commit -m test" "$PC_REPO"
assert_deny_env "a Git option overrides an exported selector" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git; git --git-dir=.git commit -m test" "$PC_REPO"
assert_allow_env "a command prefix leaves the export in place for the next command" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git; GIT_DIR=.git git status; git commit -m test" "$PC_REPO"
assert_deny_env "reassignment changes an exported selector" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git; GIT_DIR=.git; git commit -m test" "$PC_REPO"
assert_deny_env "unset clears an exported selector" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git; unset GIT_DIR; git commit -m test" "$PC_REPO"
assert_deny_env "removing the export attribute keeps the selector shell-local" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git; export -n GIT_DIR; git commit -m test" "$PC_REPO"
assert_deny_env "env can unset an inherited export for one command" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git; env -u GIT_DIR git commit -m test" "$PC_REPO"
assert_deny_env "an exported primary Git directory protects its HEAD from an independent cwd" "$PC_WS" \
    "export GIT_DIR=../.git; git commit -m test" "$PC_NESTED"
assert_deny_env "a conditional export cannot establish an independent target" "$PC_WS" \
    "false && export GIT_DIR=throwaway-clone/.git; git commit -m test" "$PC_REPO"
assert_deny_env "a subshell export does not change the parent" "$PC_WS" \
    "(export GIT_DIR=throwaway-clone/.git); git commit -m test" "$PC_REPO"
assert_deny_env "a background export does not change the parent" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git & git commit -m test" "$PC_REPO"
assert_allow_env "a subshell inherits an exported selector" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git; (git commit -m test)" "$PC_REPO"
assert_allow_env "a subshell assignment leaves the parent export intact" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git; (export GIT_DIR=.git); git commit -m test" "$PC_REPO"
assert_deny_env "a pipeline export does not change the parent" "$PC_WS" \
    "export GIT_DIR=throwaway-clone/.git | cat; git commit -m test" "$PC_REPO"
assert_allow_env "a command substitution inherits an export from an earlier line" "$PC_WS" \
    $'export GIT_DIR=throwaway-clone/.git\necho "$(git commit -m test)"' "$PC_REPO"
assert_allow_env "nested env and Git directory options compose" "$PC_WS" \
    "env --chdir .loom env -Cworktrees git -C issue-1 switch other" "$PC_REPO"
assert_deny_env "env changes the child working directory only" "$PC_WS" \
    "env -C throwaway-clone git status; git commit -m test" "$PC_REPO"
assert_deny_env "env can select the primary checkout from an independent cwd" "$PC_WS" \
    "env -C .. git switch other" "$PC_NESTED"
assert_deny_env "gh also runs in the working directory chosen by env" "$PC_WS" \
    "env --chdir=.. gh pr checkout 7" "$PC_NESTED"
assert_allow_env "relative exported selectors resolve after env chdir and Git -C" "$PC_WS" \
    "export GIT_DIR=.git GIT_WORK_TREE=.; env -C .loom git -C worktrees/issue-1 switch other" "$PC_REPO"
assert_deny_env "an unresolved env working directory may select the primary" "$PC_WS" \
    'env --chdir="$TARGET" git commit -m test' "$PC_NESTED"
assert_allow_env "redirection before a selector leaves the switch target intact" "$PC_WS" \
    "git 2>/dev/null --git-dir='independent repo/.git' --work-tree='independent repo' switch other" "$PC_REPO"
assert_allow_env "a later -C determines where relative selectors resolve" "$PC_WS" \
    "git --git-dir=.git --work-tree=. -C throwaway-clone switch other" "$PC_REPO"
assert_allow_env "Git resolves relative environment selectors after -C" "$PC_WS" \
    "GIT_DIR=.git GIT_WORK_TREE=. git -C throwaway-clone switch other" "$PC_REPO"
assert_allow_env "a Git option overrides the environment Git directory" "$PC_WS" \
    "env GIT_DIR=.git GIT_WORK_TREE=throwaway-clone git --git-dir throwaway-clone/.git switch other" "$PC_REPO"
assert_deny_env "a Git option overrides only the environment work tree" "$PC_WS" \
    "GIT_DIR=throwaway-clone/.git GIT_WORK_TREE=throwaway-clone git --work-tree=. switch other" "$PC_REPO"
assert_deny_env "a primary Git directory in the environment selects the primary HEAD" "$PC_WS" \
    "GIT_DIR=../.git git commit -m test" "$PC_NESTED"
assert_deny_env "an unresolved environment selector cannot prove an independent target" "$PC_WS" \
    'env GIT_DIR="$TARGET/.git" git commit -m test' "$PC_NESTED"
assert_allow_env "env accepts a quoted assignment and replaces the inline value" "$PC_WS" \
    "GIT_DIR=.git env 'GIT_DIR=independent repo/.git' git commit -m test" "$PC_REPO"
assert_deny_env "env can clear inline selectors before Git starts" "$PC_WS" \
    "GIT_DIR=throwaway-clone/.git env -i git commit -m test" "$PC_REPO"
assert_deny_env "env can unset an inline selector before Git starts" "$PC_WS" \
    "GIT_DIR=throwaway-clone/.git env -u GIT_DIR git commit -m test" "$PC_REPO"
assert_deny_env "a command-local selector does not persist into the next commit" "$PC_WS" \
    "GIT_DIR=throwaway-clone/.git git commit -m one && git commit -m two" "$PC_REPO"
assert_deny_env "the last explicit selectors can select the primary from an independent cwd" "$PC_WS" \
    "git --git-dir=.git --work-tree=. --git-dir ../.git --work-tree .. checkout other" "$PC_NESTED"
assert_deny_env "changing only the work tree still commits on the selected primary HEAD" "$PC_WS" \
    "git --work-tree=throwaway-clone commit -m test" "$PC_REPO"
assert_allow_env "an explicit linked gitfile selects its own HEAD for a commit" "$PC_WS" \
    "git --git-dir=.loom/worktrees/issue-1/.git commit -m test" "$PC_REPO"
assert_deny_env "switch using independent metadata still writes the primary work tree" "$PC_WS" \
    "git --git-dir=throwaway-clone/.git --work-tree=. switch other" "$PC_REPO"
assert_deny_env "an unresolved Git directory cannot establish an independent target" "$PC_WS" \
    'git --git-dir="$TARGET/.git" switch other' "$PC_NESTED"
assert_allow_env "known file restore with an unresolved Git directory" "$PC_WS" \
    'git --git-dir="$TARGET/.git" checkout -- somefile' "$PC_REPO"
touch "$PC_FIXTURE/other"
assert_allow_env "checkout resolves a deleted tracked file in the selected index" "$PC_WS" \
    "git --git-dir='$PC_REPO/.git' --work-tree='$PC_REPO' checkout gonefile" "$PC_FIXTURE"
assert_deny_env "checkout resolves a branch in the selected repository before a same-named file" "$PC_WS" \
    "git --git-dir='$PC_REPO/.git' --work-tree='$PC_REPO' checkout other" "$PC_FIXTURE"

printf '%s\n' somefile > "$PC_REPO/restore-list"
assert_allow_env "pathspec file is relative to the selected work tree when the caller is outside" "$PC_WS" \
    "git --git-dir='$PC_REPO/.git' --work-tree='$PC_REPO' checkout other --pathspec-from-file=restore-list" "$PC_FIXTURE"
: > "$PC_REPO/restore-list"
printf '%s\n' somefile > "$PC_FIXTURE/restore-list"
assert_deny_env "only the selected work tree's pathspec file supplies restore paths" "$PC_WS" \
    "git --git-dir='$PC_REPO/.git' --work-tree='$PC_REPO' checkout other --pathspec-from-file=restore-list" "$PC_FIXTURE"

# DENY: the workspace's own primary checkout stays protected
assert_deny_env "F: git commit in the workspace primary is still denied" "$PC_WS" "git commit -m x" "$PC_REPO"
assert_deny_env "git checkout -b in the workspace primary is still denied" "$PC_WS" "git checkout -b x" "$PC_REPO"
assert_deny_env "git switch <branch> in the workspace primary is still denied" "$PC_WS" "git switch other" "$PC_REPO"
assert_deny_env "fetch-chain checkout in the workspace primary is still denied" "$PC_WS" \
    "git fetch origin pull/7/head:pr7 && git checkout pr7" "$PC_REPO"
assert_deny_env "gh pr checkout in the workspace primary is still denied" "$PC_WS" "gh pr checkout 7" "$PC_REPO"
assert_deny_env "git -C <workspace primary> commit from a worktree cwd is still denied" "$PC_WS" \
    "git -C $PC_REPO commit -m x" "$PC_WT"
assert_deny_env "git -C <workspace primary> commit from an independent repository is still denied" "$PC_WS" \
    "git -C $PC_REPO commit -m x" "$PC_FIXTURE"
assert_deny_env "cd <workspace primary> && git commit from a worktree cwd is still denied" "$PC_WS" \
    "cd $PC_REPO && git commit -m x" "$PC_WT"

# The workspace value may itself be a linked worktree (`loom-daemon spawn
# --worktree` exports the worktree): the clone behind it stays protected.
PC_WSWT="LOOM_WORKSPACE=$PC_WT"
assert_deny_env "LOOM_WORKSPACE naming a linked worktree still denies a commit in its clone" "$PC_WSWT" \
    "git commit -m x" "$PC_REPO"
assert_deny_env "LOOM_WORKSPACE naming a linked worktree still denies git -C <clone> commit" "$PC_WSWT" \
    "git -C $PC_REPO commit -m x" "$PC_WT"
assert_allow_env "LOOM_WORKSPACE naming a linked worktree allows a commit in that worktree" "$PC_WSWT" \
    "git commit -m x" "$PC_WT"
assert_allow_env "LOOM_WORKSPACE naming a linked worktree allows an independent repository" "$PC_WSWT" \
    "git commit -q -m second" "$PC_FIXTURE"
assert_deny_env "LOOM_WORKSPACE naming a repository makes THAT repository the protected one" \
    "LOOM_WORKSPACE=$PC_FIXTURE" "git commit -q -m second" "$PC_FIXTURE"

# A separate Git directory can live inside another repository's working tree.
PC_SEPARATE="$PC_OUTSIDE/workspace"
PC_SEPARATE_WT="$PC_OUTSIDE/linked"
git clone -q --separate-git-dir="$PC_FIXTURE/metadata" "$PC_REPO" "$PC_SEPARATE"
git -C "$PC_SEPARATE" worktree add -q --detach "$PC_SEPARATE_WT"
assert_deny_env "a workspace with a separate Git directory protects its primary checkout" \
    "LOOM_WORKSPACE=$PC_SEPARATE" "git commit -m x" "$PC_SEPARATE"
assert_allow_env "the independent repository containing workspace metadata is allowed" \
    "LOOM_WORKSPACE=$PC_SEPARATE" "git commit -m x" "$PC_FIXTURE"
assert_allow_env "a workspace with a separate Git directory allows its linked worktree" \
    "LOOM_WORKSPACE=$PC_SEPARATE" "git commit -m x" "$PC_SEPARATE_WT"
assert_deny_env "a linked workspace still protects its primary checkout with a separate Git directory" \
    "LOOM_WORKSPACE=$PC_SEPARATE_WT" "git commit -m x" "$PC_SEPARATE"
assert_deny_env "LOOM_WORKSPACE unset: a primary checkout with a separate Git directory is denied" \
    "" "git commit -m x" "$PC_SEPARATE"

# --- #15499: a root the machine workspace registry lists is protected too ---
# On a multi-workspace host a sibling Loom workspace's primary clone is "a
# repository other than LOOM_WORKSPACE's" — exactly the #15483 allowance above
# — yet a stray commit there parks it off the default branch as surely as in
# the agent's own. The guard consults the daemon's registry only at that point
# (LOOM_WORKSPACES_PATH, exported above to a scratch file), and identifies a
# registered root by its Git common directory, never by its path string.
PC_SIBLING="$PC_OUTSIDE/sibling"          # a registered sibling's primary clone
PC_SIBLING_WT="$PC_OUTSIDE/sibling-wt"    # a linked worktree of that clone
git clone -q "$PC_REPO" "$PC_SIBLING" >/dev/null 2>&1
git -C "$PC_SIBLING" branch other >/dev/null 2>&1
git -C "$PC_SIBLING" worktree add -q --detach "$PC_SIBLING_WT" >/dev/null 2>&1
pc_registry() {   # list exactly the given roots in the scratch registry
    jq -n --args '{version: 1, workspaces: [$ARGS.positional[] | {root: ., weight: 1}]}' "$@" \
        > "$LOOM_WORKSPACES_PATH"
}
# DENY: a registered sibling's primary clone, LOOM_WORKSPACE naming repo A
pc_registry "$PC_SIBLING"
assert_deny_env "registered sibling: git commit in its primary is denied" "$PC_WS" \
    "git commit -q -m second" "$PC_SIBLING"
assert_deny_env "registered sibling: git switch <branch> in its primary is denied" "$PC_WS" \
    "git switch other" "$PC_SIBLING"
assert_deny_env "registered sibling: git checkout <branch> in its primary is denied" "$PC_WS" \
    "git checkout other" "$PC_SIBLING"
assert_deny_env "registered sibling: git checkout -b in its primary is denied" "$PC_WS" \
    "git checkout -b x" "$PC_SIBLING"
assert_deny_env "registered sibling: gh pr checkout in its primary is denied" "$PC_WS" \
    "gh pr checkout 7" "$PC_SIBLING"
assert_deny_env "registered sibling: cd <sibling> && git commit from the workspace cwd is denied" "$PC_WS" \
    "cd $PC_SIBLING && git commit -q -m second" "$PC_REPO"
assert_deny_env "registered sibling: git -C <sibling> commit from a worktree cwd is denied" "$PC_WS" \
    "git -C $PC_SIBLING commit -q -m second" "$PC_WT"
assert_deny_env "registered sibling selected explicitly from an independent repository" "$PC_WS" \
    "git --git-dir '$PC_SIBLING/.git' --work-tree '$PC_SIBLING' switch other" "$PC_FIXTURE"
assert_deny_env "registered sibling: LOOM_WORKSPACE naming a linked worktree still denies it" \
    "LOOM_WORKSPACE=$PC_WT" "git commit -q -m second" "$PC_SIBLING"

# ALLOW: everything that was out of scope stays out of scope
assert_allow_env "registered sibling: an unregistered independent repository is still allowed" "$PC_WS" \
    "git commit -q -m second" "$PC_FIXTURE"
assert_allow_env "registered sibling: the unregistered repository nested in the workspace is still allowed" \
    "$PC_WS" "git commit -q -m second" "$PC_NESTED"
assert_allow_env "registered sibling: a commit inside the sibling's own linked worktree is allowed" "$PC_WS" \
    "git commit -q -m second" "$PC_SIBLING_WT"
assert_allow_env "registered sibling: a file restore in the sibling primary is allowed" "$PC_WS" \
    "git checkout -- somefile" "$PC_SIBLING"
assert_allow_env "registered sibling: a return to the default branch in the sibling primary is allowed" \
    "$PC_WS" "git checkout $DEFAULT_BR" "$PC_SIBLING"
assert_allow_env "registered sibling: read-only git in the sibling primary is allowed" "$PC_WS" \
    "git status" "$PC_SIBLING"

# ADDED to the workspace's own protection, not substituted for it
assert_deny_env "registered sibling: the workspace's own primary is still denied" "$PC_WS" \
    "git commit -m x" "$PC_REPO"
assert_deny_env "registered sibling: git -C <workspace primary> commit from the sibling is still denied" \
    "$PC_WS" "git -C $PC_REPO commit -m x" "$PC_SIBLING"

# LOOM_WORKSPACES_PATH is the seam (and what keeps this suite off the real
# registry): pointed elsewhere, the sibling is a stranger again.
pc_verdict allow "LOOM_WORKSPACES_PATH naming another file: the sibling is allowed" \
    "git commit -q -m second" "$PC_SIBLING" "LOOM_WORKSPACE=$PC_REPO" \
    "LOOM_WORKSPACES_PATH=$PC_REGISTRY_DIR/none.json"
pc_verdict deny "LOOM_WORKSPACES_PATH naming the listing: the sibling is denied" \
    "git commit -q -m second" "$PC_SIBLING" "LOOM_WORKSPACE=$PC_REPO" \
    "LOOM_WORKSPACES_PATH=$LOOM_WORKSPACES_PATH"

# With LOOM_WORKSPACES_PATH unset the registry is ~/.loom/workspaces.json —
# the daemon's own default — and is honoured the same way.
PC_HOME="$PC_REGISTRY_DIR/home"
mkdir -p "$PC_HOME/.loom"
pc_registry "$PC_SIBLING"
cp "$LOOM_WORKSPACES_PATH" "$PC_HOME/.loom/workspaces.json"
pc_verdict deny "LOOM_WORKSPACES_PATH unset: a root under the default ~/.loom path is denied" \
    "git commit -q -m second" "$PC_SIBLING" -u LOOM_WORKSPACES_PATH "HOME=$PC_HOME" "$PC_WS"
: > "$PC_HOME/.loom/workspaces.json"
pc_verdict allow "LOOM_WORKSPACES_PATH unset: an empty default registry protects nothing extra" \
    "git commit -q -m second" "$PC_SIBLING" -u LOOM_WORKSPACES_PATH "HOME=$PC_HOME" "$PC_WS"

# A missing, unreadable or malformed registry means "no extra roots": the
# stranger stays allowed exactly as on main, the workspace's own protection is
# untouched, and nothing reaches hook-errors.log (the hook logs errors there,
# not to stderr). Where a shape could carry the sibling's root it does, so a
# lenient parser would turn these allows into denies.
# The hook logs relative to its invocation path. Give these cases a private
# log, including when the caller selected a guard via LOOM_GUARD_OVERRIDE.
pc_original_guard="$GUARD"
mkdir "$PC_REGISTRY_DIR/hooks"
ln -s "$(cd "$(dirname "$GUARD")" && pwd)/$(basename "$GUARD")" "$PC_REGISTRY_DIR/hooks/guard"
GUARD="$PC_REGISTRY_DIR/hooks/guard"
pc_hookerr="$(dirname "$GUARD")/../logs/hook-errors.log"
mkdir -p "$(dirname "$pc_hookerr")"
: > "$pc_hookerr"
# Positive control: the count below must observe a real error from the hook.
pc_run "git commit -m x" "$PC_REGISTRY_DIR/missing-cwd" "$PC_WS"
TOTAL=$((TOTAL + 1))
if [[ $pc_status -eq 0 ]] && grep -Fq "cwd does not exist: $PC_REGISTRY_DIR/missing-cwd" "$pc_hookerr"; then
    PASS=$((PASS + 1)); echo "  PASS: registry checks observe a hook error for a missing cwd"
else
    FAIL=$((FAIL + 1)); echo "  FAIL: registry checks missed the missing-cwd diagnostic in $pc_hookerr"
fi
pc_bad_registry() {   # $1 = shape; rewrites the scratch registry in that shape
    local shape="$1"
    [[ -d "$LOOM_WORKSPACES_PATH" ]] && rmdir "$LOOM_WORKSPACES_PATH"
    rm -f "$LOOM_WORKSPACES_PATH"
    case "$shape" in
        missing) ;;
        unreadable) mkdir "$LOOM_WORKSPACES_PATH" ;;   # unparseable for every user, root included
        empty) : > "$LOOM_WORKSPACES_PATH" ;;
        truncated) printf '{"version": 1, "workspaces": [{"root": "%s"' "$PC_SIBLING" > "$LOOM_WORKSPACES_PATH" ;;
        not-json) printf 'not json at all' > "$LOOM_WORKSPACES_PATH" ;;
        wrong-shape) printf '{"workspaces": "%s"}' "$PC_SIBLING" > "$LOOM_WORKSPACES_PATH" ;;
        bare-array) printf '[{"root": "%s"}]' "$PC_SIBLING" > "$LOOM_WORKSPACES_PATH" ;;
        rootless) printf '%s' '{"workspaces": [{}, {"weight": 1}, {"root": 42}, {"root": ""}, {"root": "relative"}]}' \
            > "$LOOM_WORKSPACES_PATH" ;;
    esac
}
for _pc_shape in missing unreadable empty truncated not-json wrong-shape bare-array rootless; do
    pc_bad_registry "$_pc_shape"
    _pc_err_before=$(wc -l < "$pc_hookerr")
    assert_allow_env "bad registry ($_pc_shape): the sibling is allowed, as on main" "$PC_WS" \
        "git commit -q -m second" "$PC_SIBLING"
    assert_deny_env "bad registry ($_pc_shape): the workspace's own primary is still denied" "$PC_WS" \
        "git commit -m x" "$PC_REPO"
    _pc_err_after=$(wc -l < "$pc_hookerr")
    TOTAL=$((TOTAL + 1))
    if [[ "$_pc_err_before" -eq "$_pc_err_after" ]]; then
        PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC}: bad registry ($_pc_shape): no hook error"
    else
        FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}: bad registry ($_pc_shape): no hook error"
        echo "       hook-errors.log grew by:"; tail -n +"$((_pc_err_before + 1))" "$pc_hookerr"
    fi
done
GUARD="$pc_original_guard"
unset _pc_shape _pc_err_before _pc_err_after

# Edge: an entry that no longer exists on disk is skipped; the rest still count.
pc_registry "$PC_OUTSIDE/removed-long-ago" "$PC_SIBLING"
assert_deny_env "stale entry: a registered sibling beside a root that no longer exists is denied" "$PC_WS" \
    "git commit -q -m second" "$PC_SIBLING"
pc_registry "$PC_OUTSIDE/removed-long-ago"
assert_allow_env "stale entry: a registry of only missing roots protects nothing extra" "$PC_WS" \
    "git commit -q -m second" "$PC_SIBLING"

# Edge: a symlinked root — identity is the Git directory, not the path string.
PC_LINK="$PC_OUTSIDE/sibling-link"
ln -s "$PC_SIBLING" "$PC_LINK"
pc_registry "$PC_LINK"
assert_deny_env "symlinked root: the clone behind the link is denied by its real path" "$PC_WS" \
    "git commit -q -m second" "$PC_SIBLING"
assert_deny_env "symlinked root: and reached through the link" "$PC_WS" \
    "git commit -q -m second" "$PC_LINK"

# Edge: a registry root that is itself a linked worktree path — the clone
# behind it is protected, the worktree itself stays allowed (as for
# LOOM_WORKSPACE naming a linked worktree, above).
pc_registry "$PC_SIBLING_WT"
assert_deny_env "registered linked worktree: a commit in the clone behind it is denied" "$PC_WS" \
    "git commit -q -m second" "$PC_SIBLING"
assert_allow_env "registered linked worktree: a commit inside the worktree is allowed" "$PC_WS" \
    "git commit -q -m second" "$PC_SIBLING_WT"

# Edge: a registered root with a separate Git directory (.git is a file, so the
# directory identity must be resolved rather than compared) — and the
# repository merely holding that metadata stays a stranger.
pc_registry "$PC_SEPARATE"
assert_deny_env "registered separate Git dir: its primary checkout is denied" "$PC_WS" \
    "git commit -m x" "$PC_SEPARATE"
assert_allow_env "registered separate Git dir: the repository holding that metadata is allowed" "$PC_WS" \
    "git commit -m x" "$PC_FIXTURE"

# Cost: the registry is read only once a command has matched the mutation
# prefilter AND resolved to a primary checkout outside LOOM_WORKSPACE — so the
# workspace's own primary, a worktree, and a non-mutation command never pay for
# it. A FIFO as the registry path blocks any reader, so a prompt verdict proves
# no read happened (the denies above are the positive control).
pc_registry
PC_FIFO="$PC_REGISTRY_DIR/registry.fifo"
mkfifo "$PC_FIFO"
pc_no_read() {   # the hook must finish unaided and return the expected decision
    local want="$1" desc="$2" cmd="$3" cwd="$4" rc="$PC_REGISTRY_DIR/rc" i
    rm -f "$rc"
    # This shell is the FIFO's only holder, so the release below can never
    # block, and closing fd 3 is the EOF that ends a reader for good.
    exec 3<>"$PC_FIFO"
    ( exec 3>&-
      pc_run "$cmd" "$cwd" "$PC_WS" LOOM_WORKSPACES_PATH="$PC_FIFO"
      printf '%s\n' "$pc_status" > "$rc" ) &
    for ((i = 0; i < 100; i++)); do [[ -s "$rc" ]] && break; sleep 0.1; done
    if [[ -s "$rc" ]]; then
        read -r pc_status < "$rc"
        pc_check "$want" "$desc" "Command: $cmd (cwd: $cwd)"
    else
        echo '{}' > "$PC_FIFO"   # release a reader that must never have opened the registry
        TOTAL=$((TOTAL + 1))
        FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}: $desc"
        echo -e "       The hook blocked reading the registry: $cmd (cwd: $cwd)"
    fi
    exec 3>&-
    wait
}
pc_no_read deny "no registry read: the workspace's own primary (denied by LOOM_WORKSPACE alone)" \
    "git commit -m x" "$PC_REPO"
pc_no_read allow "no registry read: a commit inside a linked worktree" "git commit -m x" "$PC_WT"
pc_no_read allow "no registry read: a non-mutation command in a stranger's primary" "git status" "$PC_SIBLING"
pc_no_read allow "no registry read: quoted text mentioning git commit" "echo 'git commit -m x'" "$PC_SIBLING"

# FAIL CLOSED: an unusable LOOM_WORKSPACE keeps the wider rule (any primary checkout)
assert_deny_env "LOOM_WORKSPACE unset: a commit in an independent repository is still denied" "" \
    "git commit -q -m second" "$PC_FIXTURE"
assert_deny_env "LOOM_WORKSPACE unset: git -C <independent> commit is still denied" "" \
    "git -C $PC_FIXTURE commit -q -m second" "$PC_OUTSIDE"
assert_deny_env "LOOM_WORKSPACE empty: a commit in an independent repository is still denied" "LOOM_WORKSPACE=" \
    "git commit -q -m second" "$PC_FIXTURE"
assert_deny_env "LOOM_WORKSPACE naming a missing directory: an independent repository is still denied" \
    "LOOM_WORKSPACE=$PC_OUTSIDE/no-such-dir" "git commit -q -m second" "$PC_FIXTURE"
assert_deny_env "LOOM_WORKSPACE relative: an independent repository is still denied" "LOOM_WORKSPACE=." \
    "git commit -q -m second" "$PC_FIXTURE"
assert_deny_env "LOOM_WORKSPACE naming a directory outside any repository: an independent repository is still denied" \
    "LOOM_WORKSPACE=$PC_OUTSIDE" "git commit -q -m second" "$PC_FIXTURE"
PC_BARE="$PC_OUTSIDE/bare.git"   # a repository with no working tree at all
git init -q --bare "$PC_BARE" >/dev/null 2>&1
assert_deny_env "LOOM_WORKSPACE naming a bare repository: an independent repository is still denied" \
    "LOOM_WORKSPACE=$PC_BARE" "git commit -q -m second" "$PC_FIXTURE"
assert_deny_env "LOOM_WORKSPACE naming a bare repository: a workspace's primary checkout is still denied" \
    "LOOM_WORKSPACE=$PC_BARE" "git commit -m x" "$PC_REPO"
assert_allow_env "a directory the same command creates does not exist at scan time: not scanned" "" \
    "mkdir -p $PC_OUTSIDE/fresh && cd $PC_OUTSIDE/fresh && git init -q -b main && git commit --allow-empty -q -m first" "$PC_OUTSIDE"

unset LOOM_SWEEP_ID
rm -rf "$PC_OUTSIDE" "$PC_FIXTURE" "$PC_NESTED"

# --- not an agent step / toggle off ---
assert_allow_env "operator session (no agent env) is untouched" "" "git commit -m x" "$PC_REPO"
pc_verdict allow "toggle off via env allows" "git commit -m x" "$PC_REPO" \
    LOOM_SWEEP_ID=s LOOM_GUARD_PRIMARY_CHECKOUT_MUTATION=0

# --- #16371: a role-runner step is an agent step too ---
# The role runner starts every tick in the workspace's PRIMARY checkout
# (role_runner/launch.rs: current_dir(workspace_root)) and exports LOOM_WORKSPACE,
# LOOM_ROLE and LOOM_RUNTIME into it — never LOOM_SWEEP_ID or LOOM_WORKTREE_PATH,
# the two markers this guard gated on. So a reviewer that fetched a PR head and
# ran `git checkout prN` in the cwd it was given was allowed, and the primary
# checkout stayed parked on that PR branch (three chip checkouts, 17–22 h).
# LOOM_WORKSPACE is the third marker: every Loom-spawned session exports it
# (sweep dispatch, role-runner tick, tmux/MOM launch, phase run) and an
# operator's interactive session has none. LOOM_SWEEP_ID is unset here.
RR_ENV=(LOOM_WORKSPACE="$PC_REPO" LOOM_ROLE=ratification-ee LOOM_RUNTIME=claude)
pc_verdict deny "role-runner step: git commit in the primary is denied" "git commit -m x" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict deny "role-runner step: git fetch :prN && git checkout prN in the primary is denied" \
    "git fetch origin pull/7/head:pr7 && git checkout pr7" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict deny "role-runner step: git checkout <branch> in the primary is denied" "git checkout other" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict deny "role-runner step: git checkout <sha> in the primary is denied" \
    "git checkout $(git -C "$PC_REPO" rev-parse HEAD)" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict deny "role-runner step: git switch <branch> in the primary is denied" "git switch other" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict deny "role-runner step: gh pr checkout in the primary is denied" "gh pr checkout 7" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict deny "role-runner step: git -C <primary> checkout from a worktree cwd is denied" \
    "git -C $PC_REPO checkout other" "$PC_WT" "${RR_ENV[@]}"
pc_verdict deny "role-runner step: cd <primary> && git commit from a worktree cwd is denied" \
    "cd $PC_REPO && git commit -m x" "$PC_WT" "${RR_ENV[@]}"
pc_verdict deny "role-runner step: LOOM_WORKSPACE alone (no role or runtime) marks the step" \
    "git checkout other" "$PC_REPO" "LOOM_WORKSPACE=$PC_REPO"
pc_verdict deny "role-runner step: an unusable LOOM_WORKSPACE value still marks the step (fail closed)" \
    "git checkout other" "$PC_REPO" "LOOM_WORKSPACE=." "LOOM_ROLE=judge"
# The deny a reviewer sees names the sanctioned way to read a PR tree.
pc_run "git checkout pr7" "$PC_REPO" "${RR_ENV[@]}"
pc_check deny "role-runner deny names pr-worktree.sh and git show" "git checkout pr7" \
    'pr-worktree.sh <PR>' 'git show'

pc_verdict allow "role-runner step: git checkout main in the primary is allowed" "git checkout main" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict allow "role-runner step: git checkout -B main origin/main (the Auditor's refresh) is allowed" \
    "git checkout -B main origin/main" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict allow "role-runner step: a file restore in the primary is allowed" "git checkout -- somefile" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict allow "role-runner step: git show <ref>:<path> in the primary is allowed" "git show other:somefile" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict allow "role-runner step: a fetch and git show FETCH_HEAD in the primary is allowed" \
    "git fetch origin pull/7/head && git show FETCH_HEAD:somefile" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict allow "role-runner step: pr-worktree.sh from the primary is allowed" "./.loom/scripts/pr-worktree.sh 7" "$PC_REPO" "${RR_ENV[@]}"
pc_verdict allow "role-runner step: git commit inside a linked worktree is allowed" "git commit -m x" "$PC_WT" "${RR_ENV[@]}"
pc_verdict allow "role-runner step: git checkout <branch> inside a linked worktree is allowed" "git checkout other" "$PC_WT" "${RR_ENV[@]}"
pc_verdict allow "role-runner step: gh pr checkout inside a linked worktree is allowed" "gh pr checkout 7" "$PC_WT" "${RR_ENV[@]}"
pc_verdict allow "role-runner step: LOOM_WORKSPACE naming a linked worktree allows a commit there" \
    "git commit -m x" "$PC_WT" "LOOM_WORKSPACE=$PC_WT" "LOOM_ROLE=judge"
pc_verdict allow "role-runner step: LOOM_GUARD_PRIMARY_CHECKOUT_MUTATION=0 still opts out" \
    "git checkout other" "$PC_REPO" "${RR_ENV[@]}" "LOOM_GUARD_PRIMARY_CHECKOUT_MUTATION=0"

# The predicate widened, the operator's session did not: no dispatcher marker.
pc_verdict allow "operator session git checkout <branch> (no agent env) is untouched" "git checkout other" "$PC_REPO"
pc_verdict allow "operator session git switch <branch> (no agent env) is untouched" "git switch other" "$PC_REPO"

PC_CFG=$(make_wt_repo_linked)
mkdir -p "$PC_CFG/.loom"
printf '%s' '{"guards":{"primaryCheckoutMutation":false}}' > "$PC_CFG/.loom/config.json"
assert_allow_env "toggle off via config allows" "$AGENT" "git commit -m x" "$PC_CFG"



# --- Repo Skills default-off vs Loom-enabled & config/env precedence ---
# Outside Loom (no LOOM_SWEEP_ID / LOOM_WORKTREE_PATH / LOOM_WORKSPACE), the
# guard is completely off by default even in a primary checkout with worktrees.
assert_allow_env "default-off outside Loom: git commit in primary checkout allowed" \
    "" "git commit -m x" "$PC_REPO"
assert_allow_env "default-off outside Loom: git checkout -b in primary checkout allowed" \
    "" "git checkout -b feat/new" "$PC_REPO"
assert_allow_env "default-off outside Loom: git switch in primary checkout allowed" \
    "" "git switch other" "$PC_REPO"
assert_allow_env "default-off outside Loom: gh pr checkout in primary checkout allowed" \
    "" "gh pr checkout 7" "$PC_REPO"

PC_REPO_CFG=$(make_wt_repo_linked)
mkdir -p "$PC_REPO_CFG/.claude/skills/repo"
printf '%s' '{"guards":{"primaryCheckoutMutation":false}}' > "$PC_REPO_CFG/.claude/skills/repo/config.json"
assert_allow_env "Repo Skills config primaryCheckoutMutation:false opts out during Loom step" \
    "$AGENT" "git commit -m x" "$PC_REPO_CFG"

PC_PROJ_CFG=$(make_wt_repo_linked)
mkdir -p "$PC_PROJ_CFG/.loom-project" "$PC_PROJ_CFG/.loom"
printf '%s' '{"guards":{"primaryCheckoutMutation":false}}' > "$PC_PROJ_CFG/.loom-project/project.json"
printf '%s' '{"guards":{"primaryCheckoutMutation":true}}' > "$PC_PROJ_CFG/.loom/config.json"
assert_allow_env ".loom-project primaryCheckoutMutation:false beats .loom true" \
    "$AGENT" "git commit -m x" "$PC_PROJ_CFG"

PC_PREC_CFG=$(make_wt_repo_linked)
mkdir -p "$PC_PREC_CFG/.claude/skills/repo" "$PC_PREC_CFG/.loom"
printf '%s' '{"guards":{"primaryCheckoutMutation":true}}' > "$PC_PREC_CFG/.claude/skills/repo/config.json"
printf '%s' '{"guards":{"primaryCheckoutMutation":false}}' > "$PC_PREC_CFG/.loom/config.json"
assert_deny_env ".claude/skills/repo primaryCheckoutMutation:true beats .loom false" \
    "$AGENT" "git commit -m x" "$PC_PREC_CFG"

assert_allow_env "REPO_GUARD_PRIMARY_CHECKOUT_MUTATION=0 opts out during Loom step" \
    "REPO_GUARD_PRIMARY_CHECKOUT_MUTATION=0" "git commit -m x" "$PC_REPO"
pc_verdict allow "REPO_GUARD_PRIMARY_CHECKOUT_MUTATION=0 beats LOOM_GUARD_PRIMARY_CHECKOUT_MUTATION=1" \
    "git commit -m x" "$PC_REPO" "$AGENT" "LOOM_GUARD_PRIMARY_CHECKOUT_MUTATION=1" "REPO_GUARD_PRIMARY_CHECKOUT_MUTATION=0"
pc_verdict deny "REPO_GUARD_PRIMARY_CHECKOUT_MUTATION=1 beats LOOM_GUARD_PRIMARY_CHECKOUT_MUTATION=0" \
    "git commit -m x" "$PC_REPO" "$AGENT" "LOOM_GUARD_PRIMARY_CHECKOUT_MUTATION=0" "REPO_GUARD_PRIMARY_CHECKOUT_MUTATION=1"

rm -rf "$PC_REPO" "$PC_CFG" "$PC_REPO_CFG" "$PC_PROJ_CFG" "$PC_PREC_CFG" "$PC_REGISTRY_DIR"
echo ""
print_summary
