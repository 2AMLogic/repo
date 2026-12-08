#!/usr/bin/env bash
# hooks/repo/tests/test-guard-destructive-filesink-heredoc.sh
#
# Direct file-write heredocs (`cat > file <<'EOF' … EOF`) vs. the catastrophic
# scan (loom#9870), the denial floor's independence from awk, and the mktemp
# scan's refusal when its heredoc mask fails (#1179).
#
# Delegated from run.sh; self-contained (same helper vocabulary as
# test-guard-destructive.sh) so it stays runnable standalone:
#   ./hooks/repo/tests/test-guard-destructive-filesink-heredoc.sh
# Exit status: 0 if all cases pass, 1 otherwise.
#
# Ported from 2AMLogic/loom tests/hooks/test-guard-destructive-heredoc-subst.sh
# (its #9870 section). Bare #NNNN refs are 2AMLogic/loom issues.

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
    REPO_GUARD_PRIMARY_CHECKOUT_MUTATION LOOM_GUARD_PRIMARY_CHECKOUT_MUTATION \
    REPO_GUARD_GIT_READ_TREE LOOM_GUARD_GIT_READ_TREE \
    LOOM_WORKTREE_ROOT LOOM_WORKTREE_PATH LOOM_WORKSPACE LOOM_ROLE LOOM_SWEEP_ID; do
    unset "$_guard_env_var"
done
unset _guard_env_var

# Hermetic default cwd: a throwaway git repo with no config file, so every
# toggle sits at its shipped default whatever this checkout's own config says.
TEST_REPO=$(mktemp -d 2>/dev/null || mktemp -d -t repo-guard-test)
TEST_REPO=$(cd "$TEST_REPO" && pwd -P)
trap 'rm -rf "$TEST_REPO"' EXIT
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

show_stream() {
    local line
    printf '       %s:\n' "$1"
    if [[ -s "$2" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            printf '         %s\n' "$line"
        done <"$2"
    else
        printf '         <empty>\n'
    fi
}

assert_decision() {
    local description="$1" cmd="$2" expected="$3" reason="${4:-}" cwd="${5:-$TEST_REPO}"
    local output="$TEST_REPO/guard.stdout" errors="$TEST_REPO/guard.stderr" rc=0
    TOTAL=$((TOTAL + 1))
    make_input "$cmd" "$cwd" | "$GUARD" >"$output" 2>"$errors" || rc=$?

    # Silence is the hook's allow response. Any nonempty stdout must parse as
    # a single decision. Keep the original streams for the runner's FAIL log.
    if [[ $rc -eq 0 ]] && {
        [[ "$expected" == allow && ! -s "$output" ]] ||
        jq -es --arg expected "$expected" --arg reason "$reason" '
            length == 1 and (.[0].hookSpecificOutput |
                .permissionDecision == $expected and
                ((.permissionDecisionReason // "") | contains($reason)))
        ' "$output" >/dev/null 2>&1
    }; then
        PASS=$((PASS + 1))
        echo -e "  ${GREEN}PASS${NC}: $description"
    else
        FAIL=$((FAIL + 1))
        echo -e "  ${RED}FAIL${NC}: $description"
        printf 'Command: %s\n' "$cmd" | sed 's/^/       /'
        printf '       Expected: %s%s (exit 0)\n       Got exit: %s\n' "$expected" "${reason:+ matching $reason}" "$rc"
        show_stream stdout "$output"
        show_stream stderr "$errors"
    fi
}

assert_allow() { assert_decision "$1" "$2" allow; }

echo ""
echo -e "${YELLOW}=== Testing guard-destructive.sh: file-write heredocs vs. the catastrophic scan ===${NC}"
echo ""
echo -e "${YELLOW}--- Direct file-write heredocs vs. the catastrophic scan (#9870) ---${NC}"
# =========================================================================
# #9870 — `cat > file <<'EOF' ... EOF` whose body only MENTIONS a
# catastrophic-tier phrase
# =========================================================================
#
# mask_catastrophic_filesink_heredocs() narrows the UNGATED denial floor, so
# this block is mostly negative: the pass is a whole-command sink allowlist,
# and every shape outside it must keep denying at the catastrophic tier (the
# deny helper below pins the REASON, so a deny arriving from some other tier
# cannot make a regression here look green).
#
# NOTHING IN THIS BLOCK EXECUTES. Every command is a STRING handed to the guard
# as JSON. The phrases live in single-quoted variables, and the `$(` / backtick
# openers are spelled through DS/BT so this file contains no live substitution
# of them.
P9870_REPO='gh repo delete o/r'
P9870_RM='rm -rf /'
P9870_PUSH='git push --force origin main'
NL=$'\n'
TAB=$'\t'
DS='$('
BT='`'
# hd9870 <opener line> <body> <terminator line> -> one multi-line command string.
hd9870() { printf '%s\n%s\n%s' "$1" "$2" "$3"; }
deny9870() { assert_decision "$1" "$2" deny 'dangerous pattern'; }

# --- ALLOW: the intended shape, each phrase, `>` and `>>` -------------------
for p9870 in "$P9870_REPO" "$P9870_RM" "$P9870_PUSH"; do
    assert_allow "catastrophic (#9870): cat > file <<'EOF' whose body mentions '$p9870' allows" \
        "$(hd9870 "cat > notes/x.md <<'EOF'" "never run $p9870" "EOF")"
    assert_allow "catastrophic (#9870): cat >> file <<'EOF' whose body mentions '$p9870' allows" \
        "$(hd9870 "cat >> notes/x.md <<'EOF'" "never run $p9870" "EOF")"
done
assert_allow "catastrophic (#9870): a double-quoted <<\"EOF\" delimiter allows" \
    "$(hd9870 'cat > notes/x.md <<"EOF"' "never run $P9870_REPO" "EOF")"
assert_allow "catastrophic (#9870): mentioning printf in the heredoc body preserves masking" \
    "$(hd9870 "cat > notes/x.md <<'EOF'" "printf example: never run $P9870_REPO" "EOF")"
assert_allow "catastrophic (#9870): heredoc-before-redirect order (cat <<'EOF' > file) allows" \
    "$(hd9870 "cat <<'EOF' > notes/x.md" "never run $P9870_RM" "EOF")"
assert_allow "catastrophic (#9870): <<-'EOF' with a tab-indented terminator allows" \
    "$(hd9870 "cat > notes/x.md <<-'EOF'" "${TAB}never run $P9870_PUSH" "${TAB}EOF")"
assert_allow "catastrophic (#9870): no blanks around the operators (cat >f<<'EOF') allows" \
    "$(hd9870 "cat >notes/x.md<<'EOF'" "never run $P9870_REPO" "EOF")"
assert_allow "catastrophic (#9870): a quoted body is inert even when it spells \$( ) around the phrase" \
    "$(hd9870 "cat > notes/x.md <<'EOF'" "example: ${DS} $P9870_REPO ) and ${BT}$P9870_RM${BT}" "EOF")"
assert_allow "catastrophic (#9870): two qualifying blocks separated by a blank line both allow" \
    "$(hd9870 "cat > a.md <<'EOF'" "never run $P9870_REPO" "EOF")${NL}${NL}$(hd9870 "cat >> b.md <<'B2'" "never run $P9870_RM" "B2")"
# A quoted body can document another heredoc. Only the outer opener writes.
example9870=$(hd9870 "cat <<'EXAMPLE' > /dev/null" "never run $P9870_REPO" "EXAMPLE")
assert_allow "catastrophic (#9870): an example redirect in the note is data" \
    "$(hd9870 "cat > notes.md <<'NOTE'" "$example9870" "NOTE")"
assert_allow "catastrophic (#9870): leading and trailing blank lines around the block allow" \
    "${NL}  ${NL}$(hd9870 "  cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")${NL}"

# --- DENY: delimiter not provably quoted, or block not closed ---------------
deny9870 "catastrophic (#9870): an UNQUOTED delimiter still denies" \
    "$(hd9870 "cat > notes/x.md <<EOF" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): an UNQUOTED delimiter with a live \$( ) body still denies" \
    "$(hd9870 "cat > notes/x.md <<EOF" "${DS} $P9870_REPO )" "EOF")"
deny9870 "catastrophic (#9870): an UNQUOTED delimiter with a live backtick body still denies" \
    "$(hd9870 "cat > notes/x.md <<EOF" "${BT} $P9870_REPO ${BT}" "EOF")"
deny9870 "catastrophic (#9870): a backslash-escaped <<\\EOF delimiter still denies (out of scope, fail closed)" \
    "$(hd9870 "cat > notes/x.md <<\\EOF" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): a half-quoted delimiter (<<'EOF) still denies" \
    "$(hd9870 "cat > notes/x.md <<'EOF" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): an UNCLOSED heredoc still denies" \
    "cat > notes/x.md <<'EOF'${NL}never run $P9870_REPO"
deny9870 "catastrophic (#9870): a terminator with trailing blanks does not close the block" \
    "$(hd9870 "cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF ")"
deny9870 "catastrophic (#9870): a tab-indented terminator does not close a plain << block" \
    "$(hd9870 "cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "${TAB}EOF")"
deny9870 "catastrophic (#9870): a herestring (<<<) is not a heredoc" \
    "cat > notes/x.md <<<'never run $P9870_REPO'"
deny9870 "catastrophic (#9870): a body that ends EARLY leaves the following line live" \
    "$(hd9870 "cat > notes/x.md <<'EOF'" "harmless" "EOF")${NL}$P9870_REPO${NL}EOF"

# --- DENY: opener line is not exactly one bare `cat` + one redirect ---------
deny9870 "catastrophic (#9870): opener piped onward (| bash) still denies" \
    "$(hd9870 "cat > notes/x.md <<'EOF' | bash" "$P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): opener followed by ';' still denies" \
    "$(hd9870 "cat > notes/x.md <<'EOF'; true" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): opener chained with && still denies" \
    "$(hd9870 "true && cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): opener inside \$( ) still denies" \
    "$(hd9870 "x=${DS}cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")${NL})"
deny9870 "catastrophic (#9870): opener inside backticks still denies" \
    "$(hd9870 "x=${BT}cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")${NL}${BT}"
deny9870 "catastrophic (#9870): opener inside a ( subshell ) still denies" \
    "$(hd9870 "(cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")${NL}) | bash"
deny9870 "catastrophic (#9870): opener inside a { group; } still denies" \
    "$(hd9870 "{ cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")${NL}} | bash"
deny9870 "catastrophic (#9870): opener backgrounded with & still denies" \
    "$(hd9870 "cat > notes/x.md <<'EOF' &" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): opener with a line continuation still denies" \
    "$(hd9870 "cat > notes/x.md <<'EOF' \\" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): cat with an extra file argument still denies" \
    "$(hd9870 "cat other.txt > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): cat with a '-' argument still denies" \
    "$(hd9870 "cat - > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): cat with a flag still denies" \
    "$(hd9870 "cat -n > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): a second stdout redirect still denies" \
    "$(hd9870 "cat > notes/x.md > notes/y.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): a second (stderr) redirect still denies" \
    "$(hd9870 "cat > notes/x.md 2> notes/err.txt <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): an fd-duplicating redirect (>&2) still denies" \
    "$(hd9870 "cat >&2 <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): a process-substitution target (> >(bash)) still denies" \
    "$(hd9870 "cat > >(bash) <<'EOF'" "$P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): no redirect at all (body goes to stdout) still denies" \
    "$(hd9870 "cat <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): an assignment prefix on the opener still denies" \
    "$(hd9870 "X=1 cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): sudo cat still denies" \
    "$(hd9870 "sudo cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): a path-qualified /bin/cat still denies" \
    "$(hd9870 "/bin/cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): tee (copies the body to stdout) still denies" \
    "$(hd9870 "tee notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): a catastrophic command ON the opener line still denies" \
    "$(hd9870 "cat > notes/x.md <<'EOF'; $P9870_REPO" "harmless" "EOF")"

# --- DENY: target is not a plain literal file -------------------------------
# shellcheck disable=SC2016,SC2088  # the unexpanded $F / ~ spellings ARE the test data
for t9870 in /dev/stdout /dev/fd/1 /proc/self/fd/1 /DEV/stdout ../../dev/stdout notes/../x.md \
             '"$F"' '$F' '${F}' "x${DS}date).md" "x${BT}date${BT}.md" '~/x.md' 'x*.md' '{a,b}.md' \
             '"notes/x.md"' "'notes/x.md'" '=x'; do
    deny9870 "catastrophic (#9870): target $t9870 still denies" \
        "$(hd9870 "cat > $t9870 <<'EOF'" "never run $P9870_REPO" "EOF")"
done

# --- DENY: the target token is literal, but the path on disk is no inert file
# #9870 review: `cat > P` does not create P -- it OPENS whatever P already is.
# A pre-staged FIFO (or a symlink resolving to one) makes the heredoc body the
# reader's INPUT, so the masker must prove the sink before hiding anything
# from the floor. Fixtures live in a throwaway dir; absolute paths, so the
# assertions do not depend on the fixture repo's contents. The deny helper
# pins the catastrophic 'dangerous pattern' reason, i.e. the masking was
# skipped and the FLOOR denied -- not some other tier.
# The macOS runner's temp path contained "rg", which also triggers the query
# sink scan. Exercise that overlap on every host for both allow and deny cases.
S9870_DIR=$(mktemp -d "${TMPDIR:-/tmp}/rg-sink.XXXXXX")
mkfifo "$S9870_DIR/pipe"
mkdir "$S9870_DIR/realdir"
ln -s "$S9870_DIR/pipe" "$S9870_DIR/link-to-pipe"
ln -s "$S9870_DIR/gone" "$S9870_DIR/dangling"
ln -s "$S9870_DIR/realdir" "$S9870_DIR/link-to-dir"
printf 'plain\n' > "$S9870_DIR/plain.md"
deny9870 "catastrophic (#9870 review): a target that is an EXISTING FIFO still denies (the body would feed its reader)" \
    "$(hd9870 "cat > $S9870_DIR/pipe <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870 review): a target that is a SYMLINK TO A FIFO still denies" \
    "$(hd9870 "cat > $S9870_DIR/link-to-pipe <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870 review): a target that is a DANGLING SYMLINK still denies (fail closed)" \
    "$(hd9870 "cat > $S9870_DIR/dangling <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870 review): a target that is a SYMLINK TO A DIRECTORY still denies" \
    "$(hd9870 "cat > $S9870_DIR/link-to-dir <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870 review): a target that is an EXISTING DIRECTORY still denies" \
    "$(hd9870 "cat > $S9870_DIR/realdir <<'EOF'" "never run $P9870_REPO" "EOF")"
assert_allow "catastrophic (#9870 review): a target that is an EXISTING REGULAR FILE still allows" \
    "$(hd9870 "cat > $S9870_DIR/plain.md <<'EOF'" "never run $P9870_REPO" "EOF")"
assert_allow "catastrophic (#9870 review): a target that does not exist yet still allows (fresh regular file)" \
    "$(hd9870 "cat > $S9870_DIR/new.md <<'EOF'" "never run $P9870_REPO" "EOF")"

deny9870 "catastrophic (#9870): a real FIFO after the note keeps every body visible" \
    "$(hd9870 "cat > notes.md <<'NOTE'" "$example9870" "NOTE")${NL}$(hd9870 "cat <<-'END' >> $S9870_DIR/pipe" "sample" "${TAB}END")"

# Relative targets resolve against the SESSION cwd from the hook input, not
# the guard process's own cwd: the same proof must fire through it.
mkfifo "$TEST_REPO/pwn9870.fifo"
printf 'note\n' > "$TEST_REPO/notes9870.md"
deny9870 "catastrophic (#9870 review): a RELATIVE target that is a FIFO in the session cwd still denies" \
    "$(hd9870 "cat > pwn9870.fifo <<'EOF'" "never run $P9870_REPO" "EOF")"
assert_allow "catastrophic (#9870 review): a RELATIVE target that is a regular file in the session cwd still allows" \
    "$(hd9870 "cat > notes9870.md <<'EOF'" "never run $P9870_REPO" "EOF")"
rm -rf "$S9870_DIR" "$TEST_REPO/pwn9870.fifo" "$TEST_REPO/notes9870.md"


# --- DENY: anything else in the command (write-then-execute and friends) ----
W9870=$(hd9870 "cat > x.sh <<'EOF'" "$P9870_REPO" "EOF")
for run9870 in 'bash x.sh' 'sh ./x.sh' '. x.sh' 'source x.sh' 'chmod +x x.sh && ./x.sh' \
               'bash ./*.sh' 'for f in *; do bash "$f"; done' 'true'; do
    deny9870 "catastrophic (#9870): write-then-'$run9870' in the same command still denies" \
        "$W9870${NL}$run9870"
done
deny9870 "catastrophic (#9870): a catastrophic command AFTER the closing delimiter still denies" \
    "$(hd9870 "cat > notes/x.md <<'EOF'" "harmless" "EOF")${NL}$P9870_REPO"
deny9870 "catastrophic (#9870): a catastrophic command BEFORE the opener still denies" \
    "$P9870_PUSH${NL}$(hd9870 "cat > notes/x.md <<'EOF'" "harmless" "EOF")"
deny9870 "catastrophic (#9870): any command line before the opener leaves the body visible" \
    "cd /tmp${NL}$(hd9870 "cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): a comment line before the opener leaves the body visible" \
    "# write a note${NL}$(hd9870 "cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
# The two same-command bypasses a per-block rule would have: an opener that is
# really INSIDE a quoted string (no heredoc exists; the "body" runs after the
# closing quote), and `cat` rebound to an interpreter.
deny9870 "catastrophic (#9870): an opener inside an open double-quoted string still denies" \
    "echo \"${NL}$(hd9870 "cat > notes/x.md <<'EOF'" "\"; $P9870_REPO; : \"" "EOF")${NL}\""
deny9870 "catastrophic (#9870): cat rebound to a shell function first still denies" \
    "cat() { bash; }${NL}$(hd9870 "cat > notes/x.md <<'EOF'" "$P9870_REPO" "EOF")"

# --- DENY: two heredocs where only one qualifies (no partial masking) -------
deny9870 "catastrophic (#9870): qualifying block then bash <<'E2' carrying the phrase still denies" \
    "$(hd9870 "cat > notes/x.md <<'EOF'" "harmless" "EOF")${NL}$(hd9870 "bash <<'E2'" "$P9870_REPO" "E2")"
deny9870 "catastrophic (#9870): bash <<'E2' then a qualifying block carrying the phrase still denies" \
    "$(hd9870 "bash <<'E2'" "true" "E2")${NL}$(hd9870 "cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")"
deny9870 "catastrophic (#9870): qualifying block carrying the phrase then a non-qualifying one still denies" \
    "$(hd9870 "cat > notes/x.md <<'EOF'" "never run $P9870_REPO" "EOF")${NL}$(hd9870 "cat > notes/y.md <<E2" "harmless" "E2")"

# --- DENY: a heredoc fed to anything that is not a file-writing cat ---------
for sink9870 in 'ssh host' 'bash' 'sh -s' 'zsh' 'python3' 'python' 'psql db' 'sudo -s' 'xargs -I{} sh -c {}' 'eval'; do
    deny9870 "catastrophic (#9870): '$sink9870 <<EOF' (quoted) carrying the phrase still denies" \
        "$(hd9870 "$sink9870 <<'EOF'" "$P9870_RM" "EOF")"
done
deny9870 "catastrophic (#9870): gh issue comment --body-file - <<'EOF' still denies (out of scope)" \
    "$(hd9870 "gh issue comment 1 --body-file - <<'EOF'" "never run $P9870_REPO" "EOF")"

# --- awk-dialect regression (#9870 review): the on-disk sink proof must run on
# every awk the fleet has (BWK on macOS, mawk, gawk) and FAIL CLOSED if its
# extractor errors. The extractor once held an unescaped "/" inside a /regex/
# bracket expression, which BWK awk rejects (rc 2, no output) -> zero candidates
# -> "inert" -> FIFO/symlink sinks silently allowed on macOS.
#
# Both properties are pinned through the guard's VERDICT, not by extracting the
# sink helpers by name (#16469): the helper names are this guard's internals,
# and a suite that evals them aborts (rc 127) against any guard that implements
# the behaviour under other names. The same input is allowed by a working awk
# (absent target = inert sink, masked) and denied by a broken one, so the deny
# is the sink proof refusing, not a blanket fail-closed.
mkfifo "$TEST_REPO/awk9870.fifo"
deny9870 "catastrophic (#9870 review): the FIFO-sink deny holds on this host's awk" \
    "$(hd9870 "cat > $TEST_REPO/awk9870.fifo <<'EOF'" "never run $P9870_REPO" "EOF")"
rm -f "$TEST_REPO/awk9870.fifo"
# The guard is a Bash script. Its child shell reads BASH_ENV even on a
# noexec temp mount, so the stub needs neither an executable file nor a
# particular implementation of /usr/bin/false.
BADAWK9870="$TEST_REPO/failing-awk.bash"
printf '%s\n' 'awk() { return 1; }' >"$BADAWK9870"
probe_rc=0
BASH_ENV="$BADAWK9870" bash -c '[[ $(type -t awk) == function ]] || exit 3; awk "{ print }" <<< ok' \
    >"$TEST_REPO/probe.stdout" 2>"$TEST_REPO/probe.stderr" || probe_rc=$?
TOTAL=$((TOTAL + 1))
if [[ $probe_rc -eq 1 && ! -s "$TEST_REPO/probe.stdout" && ! -s "$TEST_REPO/probe.stderr" ]]; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}: failing-awk fixture returns 1 silently (#9870 review)"
    # The filename also triggers the "awk" query and "-m" flag substring gates.
    BASH_ENV="$BADAWK9870" assert_decision \
        "a failing awk extractor makes the sink proof fail closed (#9870 review)" \
        "$(hd9870 "cat > $TEST_REPO/awk9870-missing <<'EOF'" "never run $P9870_REPO" "EOF")" deny
    BASH_ENV="$BADAWK9870" assert_allow \
        "a failing awk extractor does not make the guard deny everything (ls still allows)" "ls"
else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}: failing-awk fixture must return 1 silently (#9870 review)"
    printf '       Got exit: %s\n' "$probe_rc"
    show_stream stdout "$TEST_REPO/probe.stdout"
    show_stream stderr "$TEST_REPO/probe.stderr"
    echo '  SKIP: both failing-awk decisions require a working fixture'
fi

# --- mktemp scan-text regression (#1179): both same-command mktemp proofs (rm
# scope and write confinement) read one lazily built scan text whose heredoc
# bodies mktemp_scan_text_ensure() masks away. Its awk call is guarded, so a
# failed mask leaves the text EMPTY instead of tripping the fail-open ERR trap.
# The empty text is no explicit "scan unavailable" state: it refuses only
# because it yields the binding proof no assignment at all. Pin that through
# the verdict, so a consumer that ever reads an empty scan as "no decoy found"
# cannot flip it silently.
#
# A PATH stub, not the BASH_ENV one above: exactly one invocation must fail
# (the only awk program that calls mask_heredoc_bodies(buf)) and every other
# awk the guard runs must stay real. With a working awk the verdicts are the
# same, so each row also pins the stub's fire count -- the evidence that the
# row exercised the failure path at all.
M1179_STUB="$TEST_REPO/awk-stub-1179"
M1179_LOG="$TEST_REPO/awk-stub-1179.log"
mkdir -p "$M1179_STUB"
cat >"$M1179_STUB/awk" <<STUB1179
#!/usr/bin/env bash
for _a in "\$@"; do
    case "\$_a" in *mask_heredoc_bodies\(buf\)*) printf 'fired\n' >>"$M1179_LOG"; exit 2 ;; esac
done
exec "$(command -v awk)" "\$@"
STUB1179
chmod +x "$M1179_STUB/awk"
# m1179_assert <expected-stub-fires> <allow|deny> <description> <cwd> <command> [reason]
m1179_assert() {
    local fires="$1" want="$2" got
    : >"$M1179_LOG"
    PATH="$M1179_STUB:$PATH" assert_decision "$3" "$5" "$want" "${6:-}" "$4"
    got=$(wc -l <"$M1179_LOG" | tr -d ' ')
    TOTAL=$((TOTAL + 1))
    if [[ "$got" == "$fires" ]]; then
        PASS=$((PASS + 1)); echo -e "  ${GREEN}PASS${NC}: awk stub fired ${fires}x: $3"
    else
        FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC}: awk stub fired ${fires}x: $3"
        printf '       Got: %s\n' "$got"
    fi
}

# Fixture self-check: the stub delegates every other program and fails the
# masked-scan one silently (rc 2, no output), the way an awk dialect error does.
probe1179_rc=0
"$M1179_STUB/awk" 'BEGIN { print "delegated" }' >"$TEST_REPO/probe1179.stdout" 2>"$TEST_REPO/probe1179.stderr" \
    || probe1179_rc=$?
"$M1179_STUB/awk" 'END { printf "%s", mask_heredoc_bodies(buf) }' </dev/null \
    >>"$TEST_REPO/probe1179.stdout" 2>>"$TEST_REPO/probe1179.stderr" || probe1179_rc=$?
TOTAL=$((TOTAL + 1))
if [[ $probe1179_rc -eq 2 && "$(cat "$TEST_REPO/probe1179.stdout")" == delegated && ! -s "$TEST_REPO/probe1179.stderr" ]]; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}: awk stub delegates other programs and fails the mask one (#1179)"
    # A main checkout with one sentinel-managed linked worktree: the write
    # rows must run where the proof is actually consulted.
    M1179_BASE=$(mktemp -d "${TMPDIR:-/tmp}/mktemp-scan.XXXXXX")
    M1179_MAIN="$M1179_BASE/main"
    M1179_WT="$M1179_MAIN/.loom/worktrees/issue-1"
    mkdir -p "$M1179_MAIN"
    git -C "$M1179_MAIN" init -q >/dev/null 2>&1
    git -C "$M1179_MAIN" -c user.email=guard-test@example.com -c user.name=guard-test \
        commit -q --allow-empty -m "mktemp scan fixture" >/dev/null 2>&1 || true
    git -C "$M1179_MAIN" worktree add -q -b feature/issue-1 "$M1179_WT" >/dev/null 2>&1 || true
    printf '# Loom-managed worktree marker\n# Issue: 1\n# Branch: feature/issue-1\n' >"$M1179_WT/.loom-managed"
    M1179_RM=$'export d=$(cat /etc/hostname); rm -rf "$d"; cat <<\'EOF\'\nd=$(mktemp -d)\nEOF'
    M1179_WRITE=$'echo x > "$tmp/o"; cat <<\'EOF\'\ntmp=$(mktemp -d)\nEOF'
    M1179_REASON='is an unexpanded shell variable from the path root down'
    m1179_assert 1 deny "mktemp scan (#1179): a failed heredoc mask denies an rm decoy at the main checkout" \
        "$M1179_MAIN" "$M1179_RM" "$M1179_REASON"
    m1179_assert 1 deny "mktemp scan (#1179): a failed heredoc mask denies a write decoy at the main checkout" \
        "$M1179_MAIN" "$M1179_WRITE" "$M1179_REASON"
    m1179_assert 1 deny "mktemp scan (#1179): a failed heredoc mask denies a write decoy at a managed worktree" \
        "$M1179_WT" "$M1179_WRITE" "$M1179_REASON"
    # Companion: with no `<<` the scan never reaches awk, so the stub is inert
    # and a legitimate binding still passes the proof -- the denies above are
    # the proof refusing, not the stub failing the guard closed.
    m1179_assert 0 allow "mktemp scan (#1179): the stub spares a legitimate mktemp binding at the main checkout" \
        "$M1179_MAIN" 'tmp=$(mktemp -d); echo x > "$tmp/o"'
    m1179_assert 0 allow "mktemp scan (#1179): the stub spares a legitimate mktemp binding at a managed worktree" \
        "$M1179_WT" 'tmp=$(mktemp -d); echo x > "$tmp/o"'
    rm -rf "$M1179_BASE"
else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}: awk stub must delegate other programs and fail the mask one (#1179)"
    printf '       Got exit: %s\n' "$probe1179_rc"
    show_stream stdout "$TEST_REPO/probe1179.stdout"
    show_stream stderr "$TEST_REPO/probe1179.stderr"
    echo '  SKIP: every mktemp scan decision requires a working stub'
fi
rm -rf "$M1179_STUB" "$M1179_LOG" "$TEST_REPO/probe1179.stdout" "$TEST_REPO/probe1179.stderr"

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
