#!/usr/bin/env bash
# hooks/repo/tests/test-guard-destructive-rm-scope.sh
#
# rm operand and call-site DIRECTORY accounting in the guard's rm-scope check
# (guards.rmScope=repo, the default): where an `rm` runs decides which path a
# relative operand names.
#
# Covered here:
#   - quoted and escaped filenames stay ONE operand, and a `)` inside one does
#     not close a subshell;
#   - nested function definitions: the body's operands are judged again at the
#     CALL site, under the directory in effect there;
#   - a `cd <literal>` before the rm (or before a call) moves the directory the
#     operand is judged against; a subshell's `cd` does not leak out of it;
#   - an UNKNOWN destination (non-literal cd argument, `cd -`, bare `cd`, an
#     unsupported cd option) is handled conservatively: a relative operand fails
#     closed under rmScope=repo, an absolute one is judged on its own, and
#     rmScope=off keeps the old permissive behaviour;
#   - guards.rmAllowDirs still applies to the resolved directory.
#
# Delegated from run.sh; self-contained (same helper vocabulary as
# test-guard-destructive.sh) so it stays runnable standalone:
#   ./hooks/repo/tests/test-guard-destructive-rm-scope.sh
# Exit status: 0 if all cases pass, 1 otherwise.
#
# Ported from 2AMLogic/loom tests/hooks/test-guard-destructive-rm-scope.sh
# (#15112, #15218, #15221, #15246, #15463, #16203). Bare #NNNN refs are
# 2AMLogic/loom issues. NOTHING IN THIS FILE EXECUTES the commands it names:
# each is a STRING handed to the guard as hook input, and every directory it
# creates is a throwaway under mktemp.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
GUARD="$REPO_ROOT/hooks/repo/guard-destructive.sh"

# Ambient guard-env neutralization (same hermeticity argument as
# test-guard-destructive.sh's preamble): a dispatched agent's shell exports
# these, and every no-env assertion here exercises the DEFAULT.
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
    LOOM_WORKTREE_ROOT LOOM_WORKTREE_PATH LOOM_WORKSPACE LOOM_ROLE LOOM_SWEEP_ID; do
    unset "$_guard_env_var"
done
unset _guard_env_var

# Throwaway git repos: the guard resolves its repo root and every guards.*
# toggle from the hook input's cwd, so each config variant gets its own.
_TMP_DIRS=()
cleanup() {
    local d
    for d in "${_TMP_DIRS[@]:-}"; do
        [[ -n "$d" ]] && rm -rf "$d"
    done
}
trap cleanup EXIT

make_repo() {
    local config_json="${1:-}"
    local dir
    dir=$(mktemp -d 2>/dev/null || mktemp -d -t repo-guard-test)
    dir=$(cd "$dir" && pwd -P)
    git -C "$dir" init -q >/dev/null 2>&1
    git -C "$dir" checkout -q -b main >/dev/null 2>&1 || true
    git -C "$dir" -c user.email=guard-test@example.com -c user.name=guard-test \
        commit -q --allow-empty -m "hermetic guard test repo" >/dev/null 2>&1
    if [[ -n "$config_json" ]]; then
        mkdir -p "$dir/.loom"
        printf '%s' "$config_json" > "$dir/.loom/config.json"
    fi
    _TMP_DIRS+=("$dir")
    echo "$dir"
}

# These must be created in the parent shell: make_repo records its directory for
# cleanup, which a command substitution (a subshell) would lose.
TEST_REPO=""
OFF_REPO=""
ALLOW_REPO=""
_mk() { _MK=$(make_repo "$1"); _TMP_DIRS+=("$_MK"); }
_mk "";                                               TEST_REPO="$_MK"
_mk '{"guards":{"rmScope":"off"}}';                   OFF_REPO="$_MK"
_mk '{"guards":{"rmAllowDirs":["/srv/clones/"]}}';    ALLOW_REPO="$_MK"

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

run_guard() {
    local cmd="$1"
    local cwd="${2:-$TEST_REPO}"
    local output exit_code=0
    output=$(make_input "$cmd" "$cwd" | "$GUARD" 2>&1) || exit_code=$?
    echo "$output"
    return $exit_code
}

_report_fail() {
    echo -e "  ${RED}FAIL${NC}: $1"
    echo -e "       Command: $2"
    echo -e "       Expected: $3"
    echo -e "       Got: $4"
    FAIL=$((FAIL + 1))
}

assert_deny() {
    local description="$1" cmd="$2" cwd="${3:-$TEST_REPO}"
    TOTAL=$((TOTAL + 1))
    local output
    output=$(run_guard "$cmd" "$cwd") || true
    if echo "$output" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then
        PASS=$((PASS + 1))
        echo -e "  ${GREEN}PASS${NC}: $description"
    else
        _report_fail "$description" "$cmd" "deny" "$output"
    fi
}

# A deny whose REASON matches the pattern: pins the resolved path (or the tag)
# so a deny that arrives from some other check cannot make a regression green.
assert_deny_reason_matches() {
    local description="$1" cmd="$2" pattern="$3" cwd="${4:-$TEST_REPO}"
    TOTAL=$((TOTAL + 1))
    local output reason
    output=$(run_guard "$cmd" "$cwd") || true
    reason=$(echo "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)
    if echo "$output" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 && \
       echo "$reason" | grep -qE -- "$pattern"; then
        PASS=$((PASS + 1))
        echo -e "  ${GREEN}PASS${NC}: $description"
    else
        _report_fail "$description" "$cmd" "deny matching /$pattern/" "$output"
    fi
}

# A deny whose resolved path (the substring after the final `: ` in the reason)
# matches the expected string byte-for-byte — used when spaces, tabs, newlines,
# or literal redirection characters must be distinguished without regex looseness.
assert_deny_exact_path() {
    local description="$1" cmd="$2" expected_path="$3" cwd="${4:-$TEST_REPO}"
    TOTAL=$((TOTAL + 1))
    local output reason got_path
    output=$(run_guard "$cmd" "$cwd") || true
    # Preserve trailing newlines via sentinel so byte-for-byte comparison is exact.
    reason=$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null; printf x)
    reason="${reason%x}"
    # Strip the single newline jq -r appends after the raw string.
    reason="${reason%$'\n'}"
    got_path="${reason##*: }"
    if printf '%s' "$output" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1 && \
       [[ "$got_path" == "$expected_path" ]]; then
        PASS=$((PASS + 1))
        echo -e "  ${GREEN}PASS${NC}: $description"
    else
        _report_fail "$description" "$cmd" "deny with exact path <$expected_path>" "got path <$got_path> (raw: $output)"
    fi
}

assert_allow() {
    local description="$1" cmd="$2" cwd="${3:-$TEST_REPO}"
    TOTAL=$((TOTAL + 1))
    local output exit_code=0
    output=$(run_guard "$cmd" "$cwd") || exit_code=$?
    # Allow = exit 0 with no deny/ask decision
    if [[ $exit_code -eq 0 ]] && ! echo "$output" | jq -e '.hookSpecificOutput.permissionDecision' >/dev/null 2>&1; then
        PASS=$((PASS + 1))
        echo -e "  ${GREEN}PASS${NC}: $description"
    else
        _report_fail "$description" "$cmd" "allow (exit 0, no decision)" "exit $exit_code: $output"
    fi
}

echo ""
echo -e "${YELLOW}=== Testing guard-destructive.sh: rm-scope directory and call-site accounting ===${NC}"

# =========================================================================
echo ""
echo -e "${YELLOW}--- Quoted and escaped filenames ---${NC}"
# =========================================================================
# A quoted or escaped filename is ONE operand. Splitting it on its whitespace
# used to yield a fragment that happened to look like an in-repo relative path.
assert_allow "quoted two-word operand in the repo allowed" \
    'rm -rf "two words"'
assert_allow "single-quoted two-word operand in the repo allowed" \
    "rm -rf 'two words'"
assert_deny "out-of-repo operand after a quoted one still checked" \
    'rm -rf "two words" /opt/vendor/x'
assert_deny_reason_matches "quoted-space operand under a cd resolves as ONE path" \
    'cd /usr && rm -f "local note"' '/usr/local note$'
assert_deny_reason_matches "redirection after a quoted-space operand does not hide the real target" \
    'cd /usr && rm -f "local note" 2>/dev/null' '/usr/local note$'
assert_deny_reason_matches "backslash-escaped space is part of the filename" \
    'cd /usr && rm -f local\ note' '/usr/local note$'
assert_allow "quoted-space operand under an in-scope cd allowed" \
    'cd /tmp/scratch-rm-scope && rm -rf "two words"'
assert_deny "operand following a quoted close paren inside a subshell is still checked" \
    '( rm -rf "a)b" /opt/vendor/y )'
assert_deny "operand following an escaped close paren inside a subshell is still checked" \
    '( rm -rf a\)b /opt/vendor/y )'
assert_allow "a quoted close paren alone is just a filename" \
    '( rm -rf "a)b" )'

# =========================================================================
echo ""
echo -e "${YELLOW}--- Function bodies are judged at the call site ---${NC}"
# =========================================================================
# The body of `name() { rm … }` does not run where it is written. An rm that is
# the ONLY statement of the body must still be seen (no preceding `;`), and its
# relative operands must be judged under the directory in effect at each call.
assert_deny_reason_matches "rm as the only statement of a function body: unresolved variable denies" \
    'probe() { rm -rf "$P"; }; probe' 'unexpanded shell variable'
assert_deny_reason_matches "function keyword form: unresolved variable denies" \
    'function probe { rm -rf "$P"; }; probe' 'unexpanded shell variable'
assert_deny_reason_matches "subshell-bodied function: unresolved variable denies" \
    'probe() ( rm -rf "$P" ); probe' 'unexpanded shell variable'
assert_deny_reason_matches "a never-invoked definition is still judged" \
    'probe() { rm -rf "$P"; }' 'unexpanded shell variable'
assert_deny_reason_matches "spaced parens, name ( ) { rm … }" \
    'probe ( ) { rm -rf "$P"; }; probe' 'unexpanded shell variable'
assert_deny_reason_matches "hyphenated function name" \
    'my-probe() { rm -rf "$P"; }; my-probe' 'unexpanded shell variable'
assert_deny_reason_matches "namespaced function name" \
    'ns:probe() { rm -rf "$P"; }; ns:probe' 'unexpanded shell variable'
assert_deny_reason_matches "sudo inside a group opener" \
    '( sudo rm -rf "$P" )' 'unexpanded shell variable'
assert_allow "relative operand in a function body, called in the repo, allowed" \
    'finish() { rm -f local-note; }; finish'
assert_deny_reason_matches "brace body called under /usr resolves its relative operand there" \
    'cd /usr && finish() { rm -f local-note; } && finish' '/usr/local-note$'
assert_deny_reason_matches "function keyword body called under /usr" \
    'cd /usr && function finish { rm -f local-note; } && finish' '/usr/local-note$'
assert_deny_reason_matches "subshell body called under /usr" \
    'cd /usr && finish() ( rm -f local-note ) && finish' '/usr/local-note$'
assert_deny_reason_matches "spaced-paren function called under /usr" \
    'cd /usr && finish ( ) ( rm -f local-note ) && finish' '/usr/local-note$'
assert_deny_reason_matches "body redirected with 2>/dev/null still keeps the call directory" \
    'cd /usr && finish() { rm -f local-note; } 2>/dev/null && finish' '/usr/local-note$'
assert_deny_reason_matches "NESTED definition keeps the call directory" \
    'cd /usr && outer() { finish() { rm -f local-note; }; } && finish' '/usr/local-note$'
assert_allow "nested definitions with an in-repo call allowed" \
    'outer() { inner() { rm -f local-note; }; inner; }; outer'
assert_allow "a definition whose body is never given a bad directory stays allowed" \
    'cd /usr && { echo hi; } && finish() { rm -f /tmp/x/foo; } && finish'
assert_deny_reason_matches "a body rm judged now AND at the call: the call under /usr denies" \
    'finish() { rm -f local-note; }; cd /usr && finish' '/usr/local-note$'
assert_deny_reason_matches "&> redirection on the definition keeps the cd link to the call" \
    'cd /usr && finish() ( rm -f local-note ) &>/dev/null && finish' '/usr/local-note$'
assert_deny_reason_matches "&>> redirection on the definition keeps the cd link to the call" \
    'cd /usr && finish() ( rm -f local-note ) &>>/dev/null && finish' '/usr/local-note$'

# =========================================================================
echo ""
echo -e "${YELLOW}--- A cd before the rm moves the directory it is judged against ---${NC}"
# =========================================================================
assert_deny_reason_matches "cd /usr && relative rm resolves under /usr" \
    'cd /usr && rm -f local-note' '/usr/local-note$'
assert_allow "cd into an ephemeral dir makes a relative target allowed" \
    'cd /tmp/scratch-rm-scope && rm -f note.md'
assert_deny_reason_matches "cd to /opt then a relative rm denies with the resolved path" \
    'cd /opt && rm -rf vendor' '/opt/vendor$'
assert_deny_reason_matches "relative cd chains join onto the previous directory" \
    'cd /opt && cd vendor && rm -rf cache' '/opt/vendor/cache$'
assert_deny_reason_matches ".. out of the cd directory is normalized and denied" \
    'cd /tmp/scratch-rm-scope && rm -rf ../../opt/vendor' '/opt/vendor$'
assert_deny_reason_matches "cd / then a relative top-level dir is protected" \
    'cd / && rm -rf usr' 'protected system path: /usr$'
assert_deny_reason_matches "cd with -- and a redirection still resolves" \
    'cd -- /opt 2>/dev/null && rm -rf vendor' '/opt/vendor$'
assert_deny_reason_matches "cd with an option word still resolves" \
    'cd -P /opt && rm -rf vendor' '/opt/vendor$'
assert_deny_reason_matches "brace-group cd is honoured" \
    '{ cd /opt && rm -rf vendor; }' '/opt/vendor$'
assert_deny_reason_matches "continued AND-list keeps the outer directory for the next rm" \
    'cd /usr && finish() ( rm -f /tmp/x/foo ) \
        && rm -f local-note' '/usr/local-note$'
assert_allow "a literal cd into the repo makes a relative rm allowed" \
    "cd $TEST_REPO && rm -rf build-output"
assert_allow "a subshell cd does not leak out of the subshell" \
    '( cd /usr && true ) && rm -f local-note'
assert_allow "a cd then a pipe side runs in a child shell: falls back to the session cwd" \
    'cd /usr | cat; rm -f local-note'
assert_allow "a cd separated by ; does not move the next rm (session-cwd verdict)" \
    'cd /usr ; rm -f local-note'
assert_allow "a cd on a previous line does not move the next line's rm" \
    'cd /usr
rm -f local-note'

# =========================================================================
echo ""
echo -e "${YELLOW}--- Unknown destination: conservative handling ---${NC}"
# =========================================================================
# When the guard cannot say where a cd lands, it must not guess in-repo: a
# relative operand fails closed under rmScope=repo.
assert_deny_reason_matches "cd to a variable, then a relative rm, denies as unresolved" \
    'cd "$D" && rm -f note.md' 'relative to a directory this guard could not resolve'
assert_deny_reason_matches "cd to a command substitution, then a relative rm, denies" \
    'cd $(mktemp -d) && rm -f note.md' 'relative to a directory this guard could not resolve'
assert_deny_reason_matches "cd - denies a relative rm" \
    'cd - && rm -f note.md' 'relative to a directory this guard could not resolve'
assert_deny_reason_matches "bare cd denies a relative rm" \
    'cd && rm -f note.md' 'relative to a directory this guard could not resolve'
assert_deny_reason_matches "cd to a glob denies a relative rm" \
    'cd /opt/* && rm -f note.md' 'relative to a directory this guard could not resolve'
assert_deny_reason_matches "a quoted cd path with whitespace stays non-literal" \
    'cd "/opt/my dir" && rm -f note.md' 'not a plain literal path'
assert_deny_reason_matches "a variable cd names the non-literal argument" \
    'cd $D && rm -f note.md' 'not a plain literal path'
assert_deny_reason_matches "an unsupported cd option names the syntax" \
    'cd -x /opt && rm -f note.md' 'could not determine the directory from this cd syntax'
assert_deny_reason_matches "an unresolved cd followed by a relative cd keeps the unresolved reason" \
    'cd $D && cd sub && rm -rf x' 'not a plain literal path'
assert_deny_reason_matches "an unresolved cd also fails a function call site closed" \
    'finish() { rm -f note.md; }; cd "$D" && finish' 'relative to a directory this guard could not resolve'
assert_deny_reason_matches "a literal relative cd with a relative session cwd has no base" \
    'cd sub && rm -f note.md' 'plain absolute session working directory' "relative/dir"
assert_allow "an absolute operand does not depend on the unknown directory" \
    'cd "$D" && rm -f /tmp/scratch-rm-scope/note.md'
assert_deny_reason_matches "an absolute out-of-repo operand is still judged on its own" \
    'cd "$D" && rm -rf /opt/vendor/x' '/opt/vendor/x$'
assert_deny_reason_matches "a later ABSOLUTE cd makes the directory known again (deny: outside)" \
    'cd "$D" && cd /opt && rm -rf vendor' '/opt/vendor$'
assert_allow "a later absolute in-scope cd makes the directory known again (allow)" \
    'cd "$D" && cd /tmp/scratch-rm-scope && rm -rf cache'
assert_allow "an unresolved cd separated by ; is the session-cwd verdict, not a false deny" \
    'cd "$D" ; rm -f note.md'
assert_allow "rmScope=off keeps an unresolved cd permissive" \
    'cd "$D" && rm -f note.md' "$OFF_REPO"
assert_allow "rmScope=off keeps a resolved out-of-repo cd permissive" \
    'cd /opt && rm -rf vendor' "$OFF_REPO"
assert_deny_reason_matches "the catastrophic floor still holds with rmScope=off" \
    'cd / && rm -rf usr' 'protected system path: /usr$' "$OFF_REPO"

# =========================================================================
echo ""
echo -e "${YELLOW}--- guards.rmAllowDirs applies to the resolved directory ---${NC}"
# =========================================================================
assert_allow "cd into an allowlisted dir makes a relative rm allowed" \
    'cd /srv/clones && rm -rf x' "$ALLOW_REPO"
assert_allow "relative cd under an allowlisted dir stays allowed" \
    'cd /srv/clones && cd proj && rm -rf x' "$ALLOW_REPO"
assert_deny_reason_matches "a sibling sharing the allowlist prefix is still denied" \
    'cd /srv/clones-other && rm -rf x' '/srv/clones-other/x$' "$ALLOW_REPO"
assert_deny_reason_matches ".. out of the allowlisted dir is denied" \
    'cd /srv/clones && rm -rf ../elsewhere' '/srv/elsewhere$' "$ALLOW_REPO"
assert_deny_reason_matches "an unresolved cd is not rescued by the allowlist" \
    'cd "$D" && rm -rf x' 'relative to a directory this guard could not resolve' "$ALLOW_REPO"
assert_deny_reason_matches "the allowlist does not lift the catastrophic floor" \
    'cd / && rm -rf srv' 'protected system path: /srv$' "$ALLOW_REPO"

# =========================================================================
echo ""
echo -e "${YELLOW}--- Multi-statement, multiline, and redefined function bodies ---${NC}"
# =========================================================================
assert_deny_exact_path "brace body with two statements: second operand gets call directory" \
    'cleanup() { rm -f /tmp/scratch-rm-scope/first.tmp; rm -f second.tmp; }; cd /usr && cleanup' \
    '/usr/second.tmp'
assert_deny_exact_path "brace body with two relative statements: call directory applies to second after allowlisted first" \
    'cleanup() { rm -f node_modules; rm -f second.tmp; }; cd /usr && cleanup' \
    '/usr/second.tmp'
assert_deny_exact_path "multiline brace body: first operand gets call directory" \
    $'cleanup() {\n  rm -f first.tmp\n  rm -f second.tmp\n}\ncd /usr && cleanup' \
    '/usr/first.tmp'
assert_deny_exact_path "multiline brace body: second operand gets call directory" \
    $'cleanup() {\n  rm -f /tmp/scratch-rm-scope/first.tmp\n  rm -f second.tmp\n}\ncd /usr && cleanup' \
    '/usr/second.tmp'
assert_deny_exact_path "Allman-style multiline brace body: every operand gets call directory" \
    $'cleanup()\n{\n  rm -f /tmp/scratch-rm-scope/first.tmp\n  rm -f second.tmp\n}\ncd /usr && cleanup' \
    '/usr/second.tmp'
assert_deny_exact_path "subshell body with two statements: second operand gets call directory" \
    'cleanup() ( rm -f /tmp/scratch-rm-scope/first.tmp; rm -f second.tmp ); cd /usr && cleanup' \
    '/usr/second.tmp'
assert_deny_exact_path "multiline subshell body: second operand gets call directory" \
    $'cleanup() (\n  rm -f /tmp/scratch-rm-scope/first.tmp\n  rm -f second.tmp\n)\ncd /usr && cleanup' \
    '/usr/second.tmp'
assert_deny_exact_path "inner brace group does not prematurely close enclosing brace function" \
    'cleanup() { { rm -f /tmp/scratch-rm-scope/first.tmp; }; rm -f second.tmp; }; cd /usr && cleanup' \
    '/usr/second.tmp'
assert_deny_exact_path "inner subshell does not prematurely close enclosing brace function" \
    'cleanup() { ( rm -f /tmp/scratch-rm-scope/first.tmp ); rm -f second.tmp; }; cd /usr && cleanup' \
    '/usr/second.tmp'
assert_deny_exact_path "inner subshell does not prematurely close enclosing subshell function" \
    'cleanup() ( ( rm -f /tmp/scratch-rm-scope/first.tmp ); rm -f second.tmp ); cd /usr && cleanup' \
    '/usr/second.tmp'
assert_deny_exact_path "multiline brace body in && chain keeps outer cd for call" \
    $'cd /usr && cleanup() {\n  rm -f /tmp/scratch-rm-scope/first.tmp\n  rm -f second.tmp\n} && cleanup' \
    '/usr/second.tmp'
assert_allow "redefining a brace function to a no-op replaces the old body" \
    'cleanup() { rm -f preview.tmp; }; cleanup() { true; }; cd /usr && cleanup'
assert_allow "redefining a brace function to a subshell no-op replaces the old body" \
    'cleanup() { rm -f preview.tmp; }; cleanup() ( true ); cd /usr && cleanup'
assert_allow "redefining a subshell function to a brace no-op replaces the old body" \
    'cleanup() ( rm -f preview.tmp ); cleanup() { true; }; cd /usr && cleanup'
assert_allow "redefining via function keyword to a no-op replaces the old body" \
    'cleanup() { rm -f preview.tmp; }; function cleanup { true; }; cd /usr && cleanup'
assert_deny_exact_path "redefining a function to a new body replays only the new operand" \
    'cleanup() { rm -f old.tmp; }; cleanup() { rm -f new.tmp; }; cd /usr && cleanup' \
    '/usr/new.tmp'

# The same relative change of directory applies inline and in either function form.
assert_allow "inline relative cd reaches the allowlisted directory" \
    'cd /srv && cd clones && rm -f preview.tmp' "$ALLOW_REPO"
assert_allow "brace body changes directory relative to its caller" \
    'cleanup() { cd clones && rm -f preview.tmp; }; cd /srv && cleanup' "$ALLOW_REPO"
assert_allow "subshell body changes directory relative to its caller" \
    'cleanup() ( cd clones && rm -f preview.tmp ); cd /srv && cleanup' "$ALLOW_REPO"
assert_deny_exact_path "each brace-body operand retains its own directory at each call" \
    'cleanup() { cd clones && rm -f first.tmp && cd ../other && rm -f second.tmp; }; cleanup; cd /srv && cleanup' \
    '/srv/other/second.tmp' "$ALLOW_REPO"
assert_deny_exact_path "a relative cd chain in a subshell body starts at the caller" \
    'cleanup() ( cd clones && cd archive && rm -f preview.tmp ); cd /srv && cleanup' \
    '/srv/clones/archive/preview.tmp'
assert_deny_exact_path "leaving a nested subshell restores the body-relative directory" \
    'cleanup() { cd clones && ( cd other ) && rm -f preview.tmp; }; cd /srv && cleanup' \
    '/srv/clones/preview.tmp'
assert_allow "an absolute cd in the function is independent of an unknown caller directory" \
    'cleanup() { cd /srv/clones && cd archive && rm -f preview.tmp; }; cd "$D" && cleanup' "$ALLOW_REPO"
assert_deny_reason_matches "a body-relative cd still needs a known caller directory" \
    'cleanup() { cd clones && rm -f preview.tmp; }; cd "$D" && cleanup' 'not a plain literal path'
assert_deny_exact_path "redefinition drops the previous relative directory" \
    'cleanup() { cd old && rm -f first.tmp; }; cleanup() ( rm -f second.tmp ); cd /srv && cleanup' \
    '/srv/second.tmp'

# =========================================================================
echo ""
echo -e "${YELLOW}--- Attached and word-boundary redirections ---${NC}"
# =========================================================================
assert_allow "cd with attached output redirect resolves allowlisted dir" \
    'cd /srv/clones>log && rm -f preview.tmp' "$ALLOW_REPO"
assert_allow "cd with attached append redirect resolves allowlisted dir" \
    'cd /srv/clones>>log && rm -f preview.tmp' "$ALLOW_REPO"
assert_allow "cd with attached combined redirect resolves allowlisted dir" \
    'cd /srv/clones&>log && rm -f preview.tmp' "$ALLOW_REPO"
assert_allow "cd with attached noclobber redirect resolves allowlisted dir" \
    'cd /srv/clones>|log && rm -f preview.tmp' "$ALLOW_REPO"
assert_allow "cd with fd-dup redirect resolves allowlisted dir" \
    'cd /srv/clones 2>&1 && rm -f preview.tmp' "$ALLOW_REPO"
assert_allow "cd with spaced output redirect resolves allowlisted dir" \
    'cd /srv/clones > log && rm -f preview.tmp' "$ALLOW_REPO"
assert_allow "cd with redirect attached to cd command word resolves allowlisted dir" \
    'cd>log /srv/clones && rm -f preview.tmp' "$ALLOW_REPO"
assert_allow "cd with leading redirect before cd resolves allowlisted dir" \
    '>log cd /srv/clones && rm -f preview.tmp' "$ALLOW_REPO"
assert_deny_exact_path "double-quoted > in cd path is preserved as directory name data" \
    'cd "/srv/clones>log" && rm -f preview.tmp' \
    '/srv/clones>log/preview.tmp' "$ALLOW_REPO"
assert_deny_exact_path "single-quoted > in cd path is preserved as directory name data" \
    "cd '/srv/clones>log' && rm -f preview.tmp" \
    '/srv/clones>log/preview.tmp' "$ALLOW_REPO"
assert_deny_reason_matches "escaped \\> in cd path is not stripped as a redirection" \
    'cd /srv/clones\>log && rm -f preview.tmp' \
    'not a plain literal path' "$ALLOW_REPO"

assert_deny_exact_path "attached output redirect on rm operand is separated from filename" \
    'cd /usr && rm -f a>log' '/usr/a'
assert_deny_exact_path "attached append redirect on rm operand is separated from filename" \
    'cd /usr && rm -f a>>log' '/usr/a'
assert_deny_exact_path "attached input redirect on rm operand is separated from filename" \
    'cd /usr && rm -f a<in' '/usr/a'
assert_deny_exact_path "attached read-write redirect on rm operand is separated from filename" \
    'cd /usr && rm -f a<>rw' '/usr/a'
assert_deny_exact_path "attached noclobber redirect on rm operand is separated from filename" \
    'cd /usr && rm -f a>|log' '/usr/a'
assert_deny_exact_path "attached fd-dup redirect on rm operand is separated from filename" \
    'cd /usr && rm -f a>&2' '/usr/a'
assert_deny_exact_path "attached combined &> redirect on rm operand is separated from filename" \
    'cd /usr && rm -f a&>log' '/usr/a'
assert_deny_exact_path "attached combined &>> redirect on rm operand is separated from filename" \
    'cd /usr && rm -f a&>>log' '/usr/a'
assert_deny_exact_path "word-boundary output redirect before rm operand is skipped" \
    'cd /usr && rm -f >log a' '/usr/a'
assert_deny_exact_path "unquoted fd prefix 2> is treated as redirection, not operand" \
    'cd /usr && rm -f 2>log a' '/usr/a'
assert_deny_exact_path "unquoted {fd}> prefix is treated as redirection, not operand" \
    'cd /usr && rm -f {fd}>log a' '/usr/a'
assert_deny_exact_path "trailing digit in word a2>log stays part of operand, not fd prefix" \
    'cd /usr && rm -f a2>log' '/usr/a2'
assert_deny_exact_path "quoted digit \"2\">log is an operand, not an fd prefix" \
    'cd /usr && rm -f "2">log' '/usr/2'
assert_deny_exact_path "operand after an attached redirect on an earlier operand is still checked" \
    'cd /usr && rm -f /tmp/scratch-rm-scope/ok>log a' '/usr/a'
assert_deny_exact_path "leading redirect before rm command word still checks operand" \
    'cd /usr && >log rm -f a' '/usr/a'
assert_deny_exact_path "redirect attached to rm command word still checks operand" \
    'cd /usr && rm>log -f a' '/usr/a'
assert_deny_exact_path "redirect attached to rm flag still checks operand" \
    'cd /usr && rm -f>log a' '/usr/a'
assert_deny_exact_path "redirect attached to function call still replays body under call dir" \
    'finish() { rm -f local-note; }; cd /usr && finish>log' '/usr/local-note'
assert_deny_exact_path "double-quoted > in rm operand is preserved as filename data" \
    'cd /usr && rm -f "a>log"' '/usr/a>log'
assert_deny_exact_path "single-quoted > in rm operand is preserved as filename data" \
    "cd /usr && rm -f 'a>log'" '/usr/a>log'
assert_deny_exact_path "escaped \\> in rm operand is preserved as filename data" \
    'cd /usr && rm -f a\>log' '/usr/a>log'
assert_deny_exact_path "double-quoted < in rm operand is preserved as filename data" \
    'cd /usr && rm -f "a<in"' '/usr/a<in'
assert_deny_exact_path "escaped \\< in rm operand is preserved as filename data" \
    'cd /usr && rm -f a\<in' '/usr/a<in'

# =========================================================================
echo ""
echo -e "${YELLOW}--- Lossless byte preservation (space, tab, newline, percent) ---${NC}"
# =========================================================================
assert_deny_exact_path "double-quoted space reaches consumer as exact 0x20 byte" \
    'cd /usr && rm -f "a b"' '/usr/a b'
assert_deny_exact_path "double quotes preserve a backslash before an ordinary letter" \
    'cd /srv/example && rm -f "report\draft.txt"' '/srv/example/report\draft.txt'
assert_deny_exact_path "double quotes remove backslashes before shell-special characters" \
    'cd /srv/example && rm -f "report\\copy\"\$\`draft.txt"' '/srv/example/report\copy"$`draft.txt'
assert_deny_exact_path "a double-quoted backslash-newline continues the filename" \
    'cd /srv/example && rm -f "report\
draft.txt"' '/srv/example/reportdraft.txt'
assert_allow "the former record marker is ordinary filename data inside the repo" \
    $'rm -f missing\035file'
assert_deny_exact_path "single-quoted space reaches consumer as exact 0x20 byte" \
    "cd /usr && rm -f 'a b'" '/usr/a b'
assert_deny_exact_path "double-quoted tab reaches consumer as exact 0x09 byte (not space)" \
    $'cd /usr && rm -f "a\tb"' $'/usr/a\tb'
assert_deny_exact_path "single-quoted tab reaches consumer as exact 0x09 byte (not space)" \
    $'cd /usr && rm -f \'a\tb\'' $'/usr/a\tb'
assert_deny_exact_path "backslash-escaped tab reaches consumer as exact 0x09 byte" \
    $'cd /usr && rm -f a\\\tb' $'/usr/a\tb'
assert_deny_exact_path "double-quoted newline stays one operand with exact 0x0A byte" \
    $'cd /usr && rm -f "a\nb"' $'/usr/a\nb'
assert_deny_exact_path "single-quoted newline stays one operand with exact 0x0A byte" \
    $'cd /usr && rm -f \'a\nb\'' $'/usr/a\nb'
assert_deny_exact_path "space, tab, and newline together in one operand are all preserved" \
    $'cd /usr && rm -f "a b\tc\nd"' $'/usr/a b\tc\nd'
assert_deny_exact_path "literal percent sequences (%0A, %09, %25) round-trip losslessly" \
    'cd /usr && rm -f "a%0Ab%09c%25d"' '/usr/a%0Ab%09c%25d'
assert_deny_exact_path "quoted tab in function body replays losslessly at call site" \
    $'f() { rm -f "a\tb"; }; cd /usr && f' $'/usr/a\tb'
assert_deny_exact_path "quoted newline in function body replays losslessly at call site" \
    $'f() { rm -f "a\nb"; }; cd /usr && f' $'/usr/a\nb'
assert_allow "in-repo quoted tab operand allowed" \
    $'rm -f "a\tb"'
assert_allow "in-repo quoted newline operand with /opt suffix stays one in-repo path" \
    $'rm -f "a\n/opt/vendor/not-a-second-arg"'

# =========================================================================
echo ""
echo -e "${YELLOW}--- Full record consumption (no 20-record truncation) ---${NC}"
# =========================================================================
_LONG_IN_SCOPE=""
_LONG_TMP_SCOPE=""
for _i in 01 02 03 04 05 06 07 08 09 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do
    _LONG_IN_SCOPE="${_LONG_IN_SCOPE} f${_i}"
    _LONG_TMP_SCOPE="${_LONG_TMP_SCOPE} /tmp/scratch-rm-scope/f${_i}"
done
unset _i

assert_allow "all-in-scope 25-operand cleanup allowed" \
    "rm -f${_LONG_IN_SCOPE}"
assert_deny_exact_path "consumer visits operand #26 after 25 all-in-scope operands" \
    "rm -f${_LONG_IN_SCOPE} /opt/vendor/last" '/opt/vendor/last'
assert_allow "all-in-scope function definition + call exceeding 20 records allowed" \
    "cleanup() { rm -f${_LONG_IN_SCOPE}; }; cleanup"
assert_deny_exact_path "consumer visits trailing operand after >20 definition+call records" \
    "cleanup() { rm -f${_LONG_IN_SCOPE}; }; cleanup; rm -f /opt/vendor/after-fn" \
    '/opt/vendor/after-fn'
assert_deny_exact_path "consumer visits final relative operand of long function body at call site (record #52)" \
    "cleanup() { rm -f${_LONG_TMP_SCOPE} tail.tmp; }; cd /usr && cleanup" \
    '/usr/tail.tmp'

echo ""

# =========================================================================
# Summary
# =========================================================================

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
