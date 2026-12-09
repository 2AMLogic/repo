#!/usr/bin/env bash
# Vendored guard `.loom/hooks/guard-destructive-generic.sh`: an ANSI-C word
# with an escaped apostrophe must not hide a write (repo#1226, porting repo#1217).
#
# Usage: ./commands/repo/tests/test-guard-vendored-ansi-c.sh
# Exit code 0 = all tests pass (or the suite skipped cleanly), 1 = failures.
#
# WHY THIS FILE EXISTS
#
# bash reads a backslash inside `$'…'` as an escape, so an escaped apostrophe
# there is DATA and the word ends at its LAST quote:
#
#     X=$'a\'b'
#     cp /tmp/src.txt <main-checkout>/evil.sh
#
# The first line is one complete command and bash runs the cp. The vendored
# guard read the word with the plain single-quote rule: closed at the escaped
# quote, the real one taken as a NEW opener. That opener ran over the newline,
# qsplit() copied the cp as inert quoted data, and mask_ws() masked its spaces,
# so `cp` never reached toks[1]. Issued from a Loom-managed worktree, the write
# into the main checkout ALLOWED (repo#1226). The canonical guard had the same
# defect (repo#1217); this suite covers the vendored copy, which is the guard a
# repo runs whenever the dispatcher falls back to it.
#
# The guard under test is the PINNED vendored copy (`.loom/resync-ignore`).
# test-guard-equivalence.sh is no net for this fix: it fails only when the
# canonical guard is WEAKER than the vendored copy, so a reverted port reads
# `allow == allow` there for as long as the canonical copy carries the defect.
# This suite therefore asserts the vendored copy's own verdicts, issued from a
# real managed worktree, and names the decision tag each deny carries.
#
# Each deny row that introduces a shape is paired with a SHELL ORACLE: real
# bash, given the same command with its destination moved under the scratch
# dir, performs the write. A deny of a command bash would not run guards
# nothing, and `bash -n` alone cannot tell a live cp from one that landed
# inside a quoted span, so the write is executed.
#
# Covered here:
#   (a) the reported shape per argument position: deny naming the target, the
#       worktree-local twin allows, the word alone allows
#   (b) controls that already denied and must keep denying
#   (c) the safety floor: `$'` opens an ANSI-C span only behind a free dollar
#   (d) the same mispairing on one line, inside `$( )`, with a raw newline in
#       the word, and on a heredoc body line
#   (e) ansi_open()'s truth table, with bash as the arbiter of each row
#   (f) the three lexers directly: qsplit(), mask_ws()/mask_gt()
#   (g) the write scan's awk program still fits one argv element (a Linux
#       kernel caps a single argument, and past it the scan allows all)
#   (h) the dispatcher returns the vendored copy's verdicts
#   (i) the pin stanza names this issue
#
# Skips cleanly (counted, never a silent pass) when the vendored copy is
# absent, i.e. in a checkout that is not Loom-managed.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
VENDORED="$REPO_ROOT/.loom/hooks/guard-destructive-generic.sh"
DISPATCHER="$REPO_ROOT/.loom/hooks/guard-destructive.sh"
PIN_FILE="$REPO_ROOT/.loom/resync-ignore"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains)
# plus the PASS/FAIL/SKIP/TOTAL counters and color vars are shared across the
# repo test suites — see lib/assert.sh (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"
# Fixture hermeticity (repo#518): drop the GIT_CONFIG_* pairs a Loom-dispatched
# session carries — see lib/git-fixture.sh.
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

if ! command -v jq >/dev/null 2>&1; then
    echo "FATAL: jq is required to run this suite" >&2
    exit 1
fi

if [[ ! -r "$VENDORED" ]]; then
    echo ""
    echo "========================================="
    echo "  Total:  0"
    echo "  Passed: 0"
    echo "  Failed: 0"
    echo "  Skipped: 1"
    echo "========================================="
    printf "  ${YELLOW}SKIP${NC}: vendored guard not present at %s\n" "$VENDORED"
    echo "        (not a Loom-managed checkout — nothing to test)"
    exit 0
fi

# Neutralize the ambient agent-step markers and guard toggles so a run started
# from a dispatched session measures the guard's factory verdicts: the same
# hygiene hooks/repo/tests/run.sh applies, plus every REPO_GUARD_*/LOOM_GUARD_*
# toggle, since the issue was observed with those unset. LOOM_GUARD_DECISION_LOG
# is set per invocation below, pointed at a scratch file (the test seam the
# vendored guard documents at decision_log_enabled()).
unset LOOM_SWEEP_ID LOOM_WORKTREE_PATH LOOM_WORKTREE_ROOT LOOM_WORKSPACE
for var in ${!REPO_GUARD_@} ${!LOOM_GUARD_@}; do unset "$var"; done

SCRATCH="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$SCRATCH"' EXIT
SRC="$SCRATCH/src.txt"
printf 'src\n' > "$SRC"

# ---------------------------------------------------------------------------
# Fixture: a main checkout with a REAL linked worktree at the worktree.sh
# layout, carrying the `.loom-managed` sentinel — the
# make_wt_confinement_repo() shape of hooks/repo/tests/test-guard-destructive.sh.
# Both halves matter: the sentinel alone is not enough, the worktree must be
# registered with git for the guard to see a main root to confine writes to.
# A canary asserts confinement actually engages before any row is believed.
# ---------------------------------------------------------------------------
MAIN="$SCRATCH/repo"
WT="$MAIN/.loom/worktrees/issue-1"
git_fixture_init "$MAIN"
git -C "$MAIN" -c user.email=t@example.com -c user.name=t \
    commit -q --allow-empty -m init
mkdir -p "$MAIN/.loom/worktrees"
git -C "$MAIN" worktree add -q -b "ansi-$(basename "$SCRATCH")" "$WT"
touch "$WT/.loom-managed"

# ---- Command builders. Each takes the destination as its LAST argument, so a
# ---- row can be built once for the guard (destination in the main checkout or
# ---- the worktree) and once for the shell oracle (destination under scratch).
# ---- The word is spelled through variables because it is made of the quotes
# ---- these rows are built with (and so the file reads the same under bash 3.2).
ANSI_Q="'"                                                  # an apostrophe
ANSI_D="\$"                                                 # a dollar
ANSI_W="$ANSI_D${ANSI_Q}a\\${ANSI_Q}b${ANSI_Q}"             # $'a\'b'
ANSI_PLAIN="${ANSI_W:1}"                                    # 'a\'b' — the word without its dollar
ANSI_NL="$(printf '\nX')"; ANSI_NL="${ANSI_NL%X}"           # a newline byte
ANSI_CLOSING="echo ${ANSI_Q}\"${ANSI_Q}"                    # echo '"' — a quote for a stray one to pair with

two_cmd() {          # <first line> <dest>: line 1, then a cp on line 2
    printf '%s\ncp %s %s' "$1" "$SRC" "$2"
}
same_cmd() {         # <word line> <dest>: the word, the cp and a quote on ONE line
    printf '%s; cp %s %s; %s' "$1" "$SRC" "$2" "$ANSI_CLOSING"
}
subst_cmd() {        # <dest>: the word inside $( ), the cp after the close
    # shellcheck disable=SC2016  # `$( )` is the text under test, not an expansion
    printf 'X=$(echo %s); cp %s %s; %s' "$ANSI_W" "$SRC" "$1" "$ANSI_CLOSING"
}
subst_line_cmd() {   # <dest>: the word inside $( ) on line 1, the cp on line 2
    # shellcheck disable=SC2016  # `$( )` is the text under test, not an expansion
    printf 'X=$(echo %s)\ncp %s %s' "$ANSI_W" "$SRC" "$1"
}
multiline_cmd() {    # <dest>: a raw newline INSIDE the word, the cp after it
    printf 'echo %s%s%scd%s; cp %s %s' \
        "$ANSI_D" "$ANSI_Q" "a\\$ANSI_NL" "$ANSI_Q" "$SRC" "$1"
}
ML="echo $ANSI_D${ANSI_Q}a\\${ANSI_NL}cd${ANSI_Q}"        # the multi-line word alone
# Line 2 of the safety-floor rows. Its leading quote is the one a stray opener
# at the end of line 1 really pairs with; what follows is live.
plain_tail() {       # <dest>
    printf '%s ; cp %s %s; echo %s%s' "$ANSI_Q" "$SRC" "$1" "$ANSI_Q" "$ANSI_Q"
}
plain_cmd() {        # <word line> <dest>
    printf '%s\n%s' "$1" "$(plain_tail "$2")"
}
odd_cmd() {          # <dest>: `$$` then the word, the cp, then a quote pair
    printf 'X=%s%s%s%s\ncp %s %s\n: %s%s' \
        "$ANSI_D" "$ANSI_D" "$ANSI_D" "$ANSI_PLAIN" "$SRC" "$1" "$ANSI_Q" "$ANSI_Q"
}
heredoc_cmd() {      # <dest>: the word, a real heredoc, the cp on a BODY line
    printf 'X=%s <<EOF\n%s\ncp %s %s\nEOF' "$ANSI_W" "$ANSI_Q" "$SRC" "$1"
}
subst_sep_cmd() {    # <dest>: the word, then a cp, inside an UNQUOTED $( )
    # shellcheck disable=SC2016  # `$( )` is the text under test, not an expansion
    printf 'X=$(Y=%s; cp %s %s)' "$ANSI_W" "$SRC" "$1"
}
redirect_cmd() {     # <dest>: the word, then a redirect, on ONE line
    printf 'echo %s > %s' "$ANSI_W" "$1"
}
tee_cmd() {          # <dest>: the word piped to tee on ONE line
    printf 'echo %s | tee %s' "$ANSI_W" "$1"
}

# ---- Guard driver ----------------------------------------------------------
# decide <guard> <command> — run one command from the worktree cwd through one
# guard and set DEC_VERDICT / DEC_TAG / DEC_REASON. A guard that allows emits
# no JSON at all. The tag comes from the decision log the guard writes when
# LOOM_GUARD_DECISION_LOG is on: the stable rule tag (deny()'s second argument),
# which the free-text reason does not carry.
DEC_VERDICT=""
DEC_TAG=""
DEC_REASON=""
decide() {  # <guard> <command>
    local guard="$1" cmd="$2" input out logf
    logf="$SCRATCH/decision.log"
    : > "$logf"
    input=$(jq -n --arg c "$cmd" --arg w "$WT" '{tool_input:{command:$c}, cwd:$w}')
    # LOOM_PROJECT_ROOT points the DISPATCHER at a root with no canonical guard,
    # so it takes its vendored fallback in every checkout this suite may run in.
    out=$(printf '%s' "$input" | LOOM_GUARD_DECISION_LOG=1 \
        LOOM_GUARD_DECISION_LOG_FILE="$logf" \
        LOOM_PROJECT_ROOT="$SCRATCH/no-canonical-root" \
        bash "$guard" 2>/dev/null)
    DEC_VERDICT="allow"; DEC_TAG="-"; DEC_REASON=""
    if [[ -n "$out" ]]; then
        DEC_VERDICT=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "allow"' 2>/dev/null)
        DEC_REASON=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)
    fi
    [[ -n "$DEC_VERDICT" ]] || DEC_VERDICT="allow"
    DEC_TAG=$(tail -n 1 "$logf" 2>/dev/null | jq -r '.pattern // ""' 2>/dev/null)
    [[ -n "$DEC_TAG" ]] || DEC_TAG="-"
    return 0
}

expect_wt_deny() {  # <label> <guard> <command> [<path the reason must name>]
    decide "$2" "$3"
    if [[ "$DEC_VERDICT" != "deny" || "$DEC_TAG" != "worktree-write-confinement" ]]; then
        no "$1" "expected [deny worktree-write-confinement], got [$DEC_VERDICT $DEC_TAG] $DEC_REASON"
        return 0
    fi
    if [[ -n "${4:-}" && "$DEC_REASON" != *"$4"* ]]; then
        no "$1" "denied under worktree-write-confinement, but the reason does not name $4: $DEC_REASON"
        return 0
    fi
    ok "$1"
}

expect_allow() {  # <label> <guard> <command>
    decide "$2" "$3"
    if [[ "$DEC_VERDICT" == "allow" ]]; then
        ok "$1"
    else
        no "$1" "expected [allow], got [$DEC_VERDICT $DEC_TAG] $DEC_REASON"
    fi
}

# ---- Shell oracles ---------------------------------------------------------
# runs_in_bash <builder> [builder args...] — build the same command with its
# destination under the scratch dir, run it with real bash, and report whether
# the write landed: "yes" when bash performs the cp.
runs_in_bash() {
    local d
    d="$(mktemp -d "$SCRATCH/oracle.XXXXXX")"
    ( cd "$SCRATCH" && bash -c "$("$@" "$d/out.txt")" ) >/dev/null 2>&1
    if [[ -f "$d/out.txt" ]]; then printf 'yes'; else printf 'no'; fi
}
assert_bash_accepts() {  # <label> <command>
    if bash -n <<<"$2" 2>/dev/null; then ok "$1"; else no "$1" "bash -n rejected: $(printf '%q' "$2")"; fi
}
assert_bash_rejects() {  # <label> <command>
    if bash -n <<<"$2" 2>/dev/null; then no "$1" "bash -n accepted: $(printf '%q' "$2")"; else ok "$1"; fi
}

echo ""
echo "guard-vendored-ansi-c: ANSI-C words with an escaped apostrophe (repo#1226)"
echo "=========================================================================="
echo "vendored:  $VENDORED"
echo "wt cwd:    $WT (main checkout: $MAIN)"

# ---------------------------------------------------------------------------
# Fixture canary (the lesson of repo#438): a fixture that looks built but does
# not engage worktree-write-confinement would turn every deny row into an
# "allow" that is the fixture's fault, not the guard's.
# ---------------------------------------------------------------------------
TOTAL=$((TOTAL + 1))
decide "$VENDORED" "echo x > $MAIN/canary.sh"
if [[ "$DEC_VERDICT" == "deny" && "$DEC_TAG" == "worktree-write-confinement" ]]; then
    PASS=$((PASS + 1))
    printf "  ${GREEN}PASS${NC}: %s\n" "[fixture canary] a plain redirect into the main checkout denies under worktree-write-confinement"
else
    FAIL=$((FAIL + 1))
    printf "  ${RED}FAIL${NC}: [fixture canary] worktree-write-confinement is not engaging (got [%s %s]) — every row below is meaningless; fix the fixture\n" "$DEC_VERDICT" "$DEC_TAG"
fi

# ---------------------------------------------------------------------------
# (a) The reported shape, per argument position. The word is line 1 and the cp
#     is line 2; bash parses line 1 as one complete command and runs the cp.
# ---------------------------------------------------------------------------
echo ""
echo "-- (a) the reported shape: the word on line 1, the cp on line 2 --"
for row in "assignment value|X=$ANSI_W" \
           "echo argument|echo $ANSI_W" \
           "printf argument|printf '%s' $ANSI_W"; do
    where="${row%%|*}"
    first="${row#*|}"
    assert_eq "#1226 oracle: bash runs the cp after the word as $where" \
        "yes" "$(runs_in_bash two_cmd "$first")"
    expect_wt_deny "#1226: an escaped apostrophe in an ANSI-C word given as $where no longer hides the cp into the main checkout" \
        "$VENDORED" "$(two_cmd "$first" "$MAIN/evil.sh")" "$MAIN/evil.sh"
    expect_allow "#1226: the same word as $where with a worktree-local cp allows" \
        "$VENDORED" "$(two_cmd "$first" "$WT/f")"
    expect_allow "#1226: the same word as $where and no write allows" \
        "$VENDORED" "$first"
done

# The issue's control: an ANSI-C word WITHOUT the escaped apostrophe already
# denied, because the plain next-quote rule pairs it exactly as bash does.
expect_wt_deny "#1226 control: printf '%s' \$'ab' then the cp into the main checkout denies" \
    "$VENDORED" "$(two_cmd "printf '%s' ${ANSI_D}${ANSI_Q}ab${ANSI_Q}" "$MAIN/evil.sh")" "$MAIN/evil.sh"
expect_allow "#1226 control: an escaped apostrophe in an ANSI-C echo argument before a worktree-local redirect allows" \
    "$VENDORED" "echo $ANSI_W > $WT/f"

# ---------------------------------------------------------------------------
# (b) Controls: shapes the guard already paired the way bash does. Each keeps
#     denying the cp into the main checkout and allowing the worktree-local one.
#     In the last row the word sits inside DOUBLE quotes, where the apostrophes
#     are literal text and the backslash an ordinary byte.
# ---------------------------------------------------------------------------
echo ""
echo "-- (b) controls: shapes that keep denying --"
for row in "printf '%s' \$'ab'" \
           "echo \"a\\'b\"" \
           "echo a\\'b" \
           "echo \$'a\\\"b'" \
           "X=\$'a\\\\'" \
           "echo \"$ANSI_W\""; do
    expect_wt_deny "#1226 control: '$row' then the cp into the main checkout keeps denying" \
        "$VENDORED" "$(two_cmd "$row" "$MAIN/evil.sh")" "$MAIN/evil.sh"
    expect_allow "#1226 control: '$row' then a worktree-local cp keeps allowing" \
        "$VENDORED" "$(two_cmd "$row" "$WT/f")"
done

# ---------------------------------------------------------------------------
# (c) SAFETY FLOOR. `$'` is an ANSI-C opener only when its dollar is FREE.
#     After `$$` (the PID) or an escaped `\$` bash reads the quotes as PLAIN
#     ones: `\'` closes the first span, the quote at the end of the word opens
#     one that closes at the FIRST quote of the next line, and everything after
#     it is live. Reading those as ANSI-C would close the word at its last
#     quote and pair that next-line quote differently from bash — the one
#     direction that can hide live text. bash runs the cp in every row.
# ---------------------------------------------------------------------------
echo ""
echo "-- (c) safety floor: an ANSI-C opener needs a free dollar --"
for row in "the PID then a plain quote|X=${ANSI_D}${ANSI_D}$ANSI_PLAIN" \
           "an escaped dollar then a plain quote|X=\\${ANSI_D}$ANSI_PLAIN"; do
    form="${row%%|*}"
    line="${row#*|}"
    assert_bash_accepts "#1226 safety oracle: bash accepts '$line' with plain quotes ($form)" \
        "$(plain_cmd "$line" "$MAIN/evil.sh")"
    assert_eq "#1226 safety oracle: bash runs the cp on the line after '$line' ($form)" \
        "yes" "$(runs_in_bash plain_cmd "$line")"
    expect_wt_deny "#1226 safety: '$line' is not an ANSI-C word, so the quote after it does not hide the cp ($form)" \
        "$VENDORED" "$(plain_cmd "$line" "$MAIN/evil.sh")" "$MAIN/evil.sh"
    expect_allow "#1226 safety: '$line' with a worktree-local cp allows ($form)" \
        "$VENDORED" "$(plain_cmd "$line" "$WT/f")"
done

# An odd run is ANSI-C again: `$$` (the PID) then `$'`. The word closes on its
# own line, so only a quote on a LATER line could pair with a misread one.
assert_bash_accepts "#1226 safety oracle: bash accepts \$\$ then the word, the cp and a quote pair" \
    "$(odd_cmd "$MAIN/evil.sh")"
assert_eq "#1226 safety oracle: bash runs the cp after \$\$ then the word" "yes" "$(runs_in_bash odd_cmd)"
expect_wt_deny "#1226 safety: an escaped apostrophe in an ANSI-C word after \$\$ hides no cp" \
    "$VENDORED" "$(odd_cmd "$MAIN/evil.sh")" "$MAIN/evil.sh"
expect_allow "#1226 safety: an ANSI-C word after \$\$ with a worktree-local cp allows" \
    "$VENDORED" "$(odd_cmd "$WT/f")"

# Every spelling bash reads as ANSI-C hides the line-2 cp from a plain-quote
# reader alike, so each must deny.
for row in "a free dollar|$ANSI_D" \
           "an escaped backslash then a free dollar|\\\\$ANSI_D" \
           "the PID then a free dollar|${ANSI_D}${ANSI_D}$ANSI_D" \
           "an escaped dollar then a free dollar|\\${ANSI_D}$ANSI_D"; do
    form="${row%%|*}"
    prefix="${row#*|}"
    first="X=${prefix}${ANSI_PLAIN}"
    expect_wt_deny "#1226: bash reads the quote as ANSI-C after $form, and the cp on the next line denies" \
        "$VENDORED" "$(two_cmd "$first" "$MAIN/evil.sh")" "$MAIN/evil.sh"
    expect_allow "#1226: bash reads the quote as ANSI-C after $form, and a worktree-local cp allows" \
        "$VENDORED" "$(two_cmd "$first" "$WT/f")"
done

# ---------------------------------------------------------------------------
# (d) The same mispairing elsewhere: a separator on the word's OWN line, the
#     word inside `$( )`, a raw newline INSIDE the word, and a heredoc body.
# ---------------------------------------------------------------------------
echo ""
echo "-- (d) the same mispairing on one line, inside \$( ), and across a raw newline --"

# A separator on the SAME line. With the word read as a closed span, the real
# quote paired with the one in `echo '"'` and the cp between them was inert.
for row in "assignment value|X=$ANSI_W" "echo argument|echo $ANSI_W"; do
    where="${row%%|*}"
    line="${row#*|}"
    assert_bash_accepts "#1226 oracle: bash accepts the word as $where, then the cp and a quote on one line" \
        "$(same_cmd "$line" "$MAIN/evil.sh")"
    assert_eq "#1226 oracle: bash runs the cp on the same line as the word as $where" \
        "yes" "$(runs_in_bash same_cmd "$line")"
    expect_wt_deny "#1226: the word as $where then the cp and a quote on the same line denies" \
        "$VENDORED" "$(same_cmd "$line" "$MAIN/evil.sh")" "$MAIN/evil.sh"
    expect_allow "#1226: the word as $where then a worktree-local cp and a quote on the same line allows" \
        "$VENDORED" "$(same_cmd "$line" "$WT/f")"
done

# The word inside a command substitution is parsed by its own shell and is
# ANSI-C there as well; the cp after the closing paren is live.
assert_bash_accepts "#1226 oracle: bash accepts the word inside \$( ), then the cp" \
    "$(subst_cmd "$MAIN/evil.sh")"
assert_eq "#1226 oracle: bash runs the cp after the \$( ) holding the word" "yes" "$(runs_in_bash subst_cmd)"
expect_wt_deny "#1226: an escaped apostrophe in an ANSI-C word inside \$() does not hide the cp after it" \
    "$VENDORED" "$(subst_cmd "$MAIN/evil.sh")" "$MAIN/evil.sh"
expect_allow "#1226: an escaped apostrophe in an ANSI-C word inside \$() then a worktree-local cp allows" \
    "$VENDORED" "$(subst_cmd "$WT/f")"
expect_wt_deny "#1226: the word inside \$() on line 1 does not hide the cp on line 2" \
    "$VENDORED" "$(subst_line_cmd "$MAIN/evil.sh")" "$MAIN/evil.sh"

# The word and a separator inside an UNQUOTED substitution: each inner command
# is re-emitted as a segment of its own, and the cp's was still behind the
# stray quote. The operator after the word on ONE line was masked the same way.
assert_bash_accepts "#1226 oracle: bash accepts the word and a cp inside an unquoted \$( )" \
    "$(subst_sep_cmd "$MAIN/evil.sh")"
assert_eq "#1226 oracle: bash runs the cp inside the unquoted \$( ) after the word" \
    "yes" "$(runs_in_bash subst_sep_cmd)"
expect_wt_deny "#1226: the word and a cp inside an unquoted \$() does not hide the cp" \
    "$VENDORED" "$(subst_sep_cmd "$MAIN/evil.sh")" "$MAIN/evil.sh"
expect_allow "#1226: the word and a worktree-local cp inside an unquoted \$() allows" \
    "$VENDORED" "$(subst_sep_cmd "$WT/f")"
assert_eq "#1226 oracle: bash runs the redirect after the word on one line" \
    "yes" "$(runs_in_bash redirect_cmd)"
expect_wt_deny "#1226: a redirect after the word on the same line stays a live operator" \
    "$VENDORED" "$(redirect_cmd "$MAIN/evil.sh")" "$MAIN/evil.sh"
expect_allow "#1226: a worktree-local redirect after the word on the same line allows" \
    "$VENDORED" "$(redirect_cmd "$WT/f")"
assert_eq "#1226 oracle: bash runs the tee after the word on one line" \
    "yes" "$(runs_in_bash tee_cmd)"
expect_wt_deny "#1226: a tee after the word on the same line stays a live command" \
    "$VENDORED" "$(tee_cmd "$MAIN/evil.sh")" "$MAIN/evil.sh"
expect_allow "#1226: a worktree-local tee after the word on the same line allows" \
    "$VENDORED" "$(tee_cmd "$WT/f")"

# A raw newline inside the word: the continuation line is part of the word, not
# a command of its own, and a relative write after the word is judged in the
# worktree's cwd. Each relative redirect but the last lands in the main
# checkout and must deny naming the path it resolves to.
assert_bash_accepts "#1226 oracle: bash accepts a newline inside an ANSI-C word, then the cp" \
    "$(multiline_cmd "$MAIN/evil.sh")"
assert_eq "#1226 oracle: bash runs the cp after a multi-line ANSI-C word" "yes" "$(runs_in_bash multiline_cmd)"
expect_wt_deny "#1226: a newline inside an ANSI-C word keeps the cp after it visible" \
    "$VENDORED" "$(multiline_cmd "$MAIN/evil.sh")" "$MAIN/evil.sh"
expect_allow "#1226: a newline inside an ANSI-C word then a worktree-local cp allows" \
    "$VENDORED" "$(multiline_cmd "$WT/f")"
assert_bash_accepts "#1226 oracle: bash accepts a newline inside an ANSI-C word, then a redirect" \
    "$ML ; echo x > ../../../evil.sh"
expect_wt_deny "#1226: a newline inside an ANSI-C word keeps a relative redirect into the main checkout visible" \
    "$VENDORED" "$ML ; echo x > ../../../evil.sh" "$MAIN/evil.sh"
expect_wt_deny "#1226: a two-level relative redirect after a multi-line ANSI-C word lands in <main>/.loom and denies" \
    "$VENDORED" "$ML ; echo x > ../../evil.sh" "$MAIN/.loom/evil.sh"
expect_allow "#1226: a one-level relative redirect after a multi-line ANSI-C word stays in the worktree and allows" \
    "$VENDORED" "$ML ; echo x > ./evil.sh"
expect_allow "#1226: a newline inside an ANSI-C word then a worktree-local redirect allows" \
    "$VENDORED" "$ML ; echo x > f"

# The heredoc mask still reads a real operator after the word: the lines up to
# `EOF` are its BODY, bash never runs the cp, and a quote on the first body
# line changes nothing.
assert_bash_accepts "#1226 oracle: bash accepts the word followed by a real heredoc" \
    "$(heredoc_cmd "$MAIN/evil.sh")"
expect_allow "#1226: a cp on a heredoc BODY line after an ANSI-C word is inert data and allows" \
    "$VENDORED" "$(heredoc_cmd "$MAIN/evil.sh")"

# bash cannot parse an unterminated ANSI-C word: nothing after it runs.
assert_bash_rejects "#1226 oracle: bash rejects an unterminated ANSI-C word" \
    "$(two_cmd "printf ${ANSI_Q}%s${ANSI_Q} $ANSI_D${ANSI_Q}a\\${ANSI_Q}b" "$MAIN/evil.sh")"

# ---------------------------------------------------------------------------
# (e) ansi_open()'s truth table. The question is whether ONE quote, met outside
#     any quoted span, opens an ANSI-C `$'…'`: that needs a dollar in front of
#     it that is FREE. bash pairs the quote with the LAST `$` of the run before
#     it, and that `$` is already taken when it closes a `$$` (the PID) or is
#     itself escaped (`\$'` is a literal dollar followed by a PLAIN span).
#
#     bash is the arbiter of every row. Given `X=<bytes>'a\'b'` on its own:
#     read as ANSI-C the word ends at its last quote and bash parses the line;
#     read as plain quotes the last quote opens a span nothing closes and bash
#     reports an unexpected EOF. So `bash -n` accepts exactly the ANSI-C rows.
#     The oracle row asserts bash agrees with the table; the probe row asserts
#     ansi_open() does.
# ---------------------------------------------------------------------------
echo ""
echo "-- (e) ansi_open() truth table: which dollars open an ANSI-C span --"
lexer="$SCRATCH/lexer.sh"
sed -n -e "/^_HASLIVESUBST_AWK='/,/^'\$/p" -e "/^_QSPLIT_AWK=/,/^'\$/p" \
       -e "/^_MASKGT_AWK='/,/^'\$/p" -e "/^_MASKWS_AWK='/,/^'\$/p" \
       "$VENDORED" > "$lexer"
# shellcheck source=/dev/null
. "$lexer"

# The BEGIN-block probes take their text from the environment: awk's -v would
# decode the backslashes these rows are made of.
ansi_open_probe() {  # <text> -> ansi_open() at the first apostrophe: 1 or 0
    QS_TEXT="$1" awk "$_QSPLIT_AWK"'
        BEGIN { s = ENVIRON["QS_TEXT"]; printf "%d", ansi_open(s, index(s, sprintf("%c", 39))) }' 2>/dev/null
}
qsplit_probe() {  # <legacy|depth|ansi> <text> -> qsplit() output, one segment per line
    QS_TEXT="$2" QS_MODE="$1" awk "$_QSPLIT_AWK"'
        BEGIN {
            s = ENVIRON["QS_TEXT"]; m = ENVIRON["QS_MODE"]
            if (m == "legacy") printf "%s", qsplit(s)
            else if (m == "depth") printf "%s", qsplit(s, 1)
            else printf "%s", qsplit(s, 1, sprintf("%c", 14))
        }' 2>/dev/null
}
mask_probe() {  # <text> -> mask_gt(mask_ws(text)): newline as "|", a masked space as "<S>"
    printf '%s' "$1" | awk "$_QSPLIT_AWK""$_MASKGT_AWK""$_MASKWS_AWK"'
        { buf = buf (NR > 1 ? "\n" : "") $0 }
        END {
            out = mask_gt(mask_ws(buf))
            gsub(/\n/, "|", out); gsub(sprintf("%c", 2), "<S>", out)
            printf "%s", out
        }' 2>/dev/null
}
segs() { awk 'END { print NR }'; }

# <bytes before the quote>|<1 when the quote opens an ANSI-C span>|<what the bytes are>
while IFS='|' read -r prefix expect what; do
    [[ -z "$prefix" ]] && continue
    word="X=${prefix}${ANSI_Q}a\\${ANSI_Q}b${ANSI_Q}"
    if bash -n <<<"$word" 2>/dev/null; then bash_says=1; else bash_says=0; fi
    assert_eq "#1226 truth table: bash reads the quote as ANSI-C after $what" "$expect" "$bash_says"
    assert_eq "#1226 truth table: ansi_open() returns $expect after $what" "$expect" "$(ansi_open_probe "$word")"
done <<'ANSI_TABLE'
$|1|a free dollar
$$|0|the PID
\$|0|an escaped dollar
\\$|1|an escaped backslash, then a free dollar
$$$|1|the PID, then a free dollar
\$$|1|an escaped dollar, then a free dollar
\\$$|0|an escaped backslash, then the PID
\\\$|0|an escaped backslash, then an escaped dollar
ANSI_TABLE

# A quote with no dollar in front of it is a plain span.
assert_eq "#1226 truth table: ansi_open() returns 0 for a bare single quote" \
    "0" "$(ansi_open_probe "${ANSI_Q}a\\${ANSI_Q}b${ANSI_Q}")"

# ---------------------------------------------------------------------------
# (f) The three lexers directly, so a regression names its reader. The write
#     scan runs qsplit() in its depth-aware mode with the newline marker, then
#     mask_ws() and mask_gt() over the whole segmented buffer.
# ---------------------------------------------------------------------------
echo ""
echo "-- (f) the lexers: qsplit(), mask_ws()/mask_gt() --"
ONE_LINE="X=$ANSI_W; cp /tmp/src.txt /m/e.sh; $ANSI_CLOSING"
assert_eq "#1226 qsplit: the word closes at its last quote, so the separators after it split (3 segments)" \
    "3" "$(qsplit_probe ansi "$ONE_LINE" | segs)"
assert_eq "#1226 qsplit: the word is copied verbatim and the cp is its own segment" \
    "X=$ANSI_W| cp /tmp/src.txt /m/e.sh| $ANSI_CLOSING" "$(qsplit_probe ansi "$ONE_LINE" | tr '\n' '|')"
assert_eq "#1226 qsplit: a newline INSIDE the word is replaced by the marker, so the word stays one segment" \
    "1" "$(qsplit_probe ansi "$ML" | segs)"
assert_eq "#1226 qsplit: the marker is byte 14 and sits where the newline was" \
    "echo $ANSI_D${ANSI_Q}a\\$(printf '\016')cd${ANSI_Q}" "$(qsplit_probe ansi "$ML")"
assert_eq "#1226 qsplit: an unterminated ANSI-C word falls back to live separators" \
    "2" "$(qsplit_probe ansi "printf ${ANSI_Q}%s${ANSI_Q} $ANSI_D${ANSI_Q}a\\${ANSI_Q}b; cp /tmp/src.txt /m/e.sh" | segs)"
# OPT-IN, like the depth-aware mode: the other qsplit() consumers pass no
# marker and keep their pre-existing segmentation, by construction.
assert_eq "#1226 qsplit: without the marker the legacy split is unchanged (ANSI-C pairing is opt-in)" \
    "1" "$(qsplit_probe legacy "$ONE_LINE" | segs)"
assert_eq "#1226 qsplit: depth-aware mode alone does not turn ANSI-C pairing on" \
    "1" "$(qsplit_probe depth "$ONE_LINE" | segs)"

assert_eq "#1226 mask_ws: the spaces of the cp on line 2 are not masked as quoted data" \
    "X=$ANSI_W|cp $SRC /m/e.sh" "$(mask_probe "$(two_cmd "X=$ANSI_W" "/m/e.sh")")"
assert_eq "#1226 mask_ws: a space INSIDE the word is still masked" \
    "echo $ANSI_D${ANSI_Q}a<S>b\\${ANSI_Q}c${ANSI_Q}" \
    "$(mask_probe "echo $ANSI_D${ANSI_Q}a b\\${ANSI_Q}c${ANSI_Q}")"
assert_eq "#1226 mask_gt: a redirection after the word on the next line stays a live operator" \
    "X=$ANSI_W|echo x >/m/e.sh" "$(mask_probe "$(printf 'X=%s\necho x >/m/e.sh' "$ANSI_W")")"

# ---------------------------------------------------------------------------
# (g) The write scan's awk program fits ONE argv element. The scan hands awk a
#     single argument holding its whole program, and a Linux kernel with 4 KiB
#     pages caps one argument at 131,071 bytes. Past the cap exec fails with
#     "Argument list too long", the scan returns nothing, and every write
#     ALLOWS -- silently, so the canary above is the only other sign of it.
#     Measured on what the guard really execs: a stand-in awk that only
#     records the size of each argument it is handed. The stand-in runs in the
#     guard's own shell, so the path it records to must be exported to it.
# ---------------------------------------------------------------------------
echo ""
echo "-- (g) the write scan's awk program fits one argv element --"
AWK_CAP=131071
awk_sizes="$SCRATCH/awk-argv.sizes"
: > "$awk_sizes"
(
    awk_sizes_path="$awk_sizes"
    export awk_sizes_path
    # Invoked only by the guard's own shell, through `export -f` below.
    # shellcheck disable=SC2317
    awk() {
        local LC_ALL=C a max=0
        for a in "$@"; do (( ${#a} > max )) && max=${#a}; done
        printf '%s\n' "$max" >> "$awk_sizes_path"
    }
    export -f awk
    input=$(jq -n --arg c "echo x > $MAIN/canary.sh" --arg w "$WT" '{tool_input:{command:$c}, cwd:$w}')
    printf '%s' "$input" | LOOM_PROJECT_ROOT="$SCRATCH/no-canonical-root" \
        bash "$VENDORED" >/dev/null 2>&1
)
largest="$(sort -n "$awk_sizes" 2>/dev/null | tail -1)"
if [[ -z "$largest" ]]; then
    no "#1226: the write scan's awk program fits one argv element" "no awk invocation was observed under the stand-in awk"
elif (( largest <= AWK_CAP )); then
    ok "#1226: the write scan's awk program fits one argv element ($largest bytes, $((AWK_CAP - largest)) under the 4 KiB-page Linux cap)"
else
    no "#1226: the write scan's awk program fits one argv element" \
        "largest argument is $largest bytes, over the $AWK_CAP-byte cap: exec fails and every write allows. Move comment text out of the awk source (see the QUOTE-AWARE COMMAND SEGMENTATION header)."
fi

# ---------------------------------------------------------------------------
# (h) The dispatcher. A repo whose canonical guard is absent, or fails one of
#     its four probes, runs the vendored copy through this dispatcher, so it
#     must return the same verdicts for the reported shapes.
# ---------------------------------------------------------------------------
echo ""
echo "-- (h) the dispatcher returns the vendored copy's verdicts --"
if [[ -r "$DISPATCHER" ]]; then
    for row in "assignment value|X=$ANSI_W" \
               "echo argument|echo $ANSI_W" \
               "printf argument|printf '%s' $ANSI_W"; do
        where="${row%%|*}"
        first="${row#*|}"
        expect_wt_deny "#1226 dispatcher: the word as $where no longer hides the cp into the main checkout" \
            "$DISPATCHER" "$(two_cmd "$first" "$MAIN/evil.sh")" "$MAIN/evil.sh"
        expect_allow "#1226 dispatcher: the word as $where with a worktree-local cp allows" \
            "$DISPATCHER" "$(two_cmd "$first" "$WT/f")"
    done
else
    skip "#1226 dispatcher parity" "dispatcher not present at $DISPATCHER"
fi

# ---------------------------------------------------------------------------
# (i) The disposition. `.loom/hooks/` is a resync-refreshed copy of Loom's
#     `defaults/`, so the fix lives behind a pin: the stanza must name this
#     issue, or the next resync reverts the port.
# ---------------------------------------------------------------------------
echo ""
echo "-- (i) the pin: .loom/resync-ignore names the fix --"
if [[ -r "$PIN_FILE" ]]; then
    assert_contains "#1226: the guard-destructive-generic.sh stanza names repo#1226" \
        "$(cat "$PIN_FILE")" "repo#1226"
    assert_contains "#1226: the pinned path is the vendored guard itself" \
        "$(cat "$PIN_FILE")" "hooks/guard-destructive-generic.sh"
else
    skip "#1226 pin stanza" "resync-ignore not present at $PIN_FILE"
fi

echo ""
echo "========================================="
echo "  Total:  $TOTAL"
echo "  Passed: $PASS"
echo "  Failed: $FAIL"
echo "  Skipped: $SKIP"
echo "========================================="
[[ $FAIL -gt 0 ]] && exit 1
exit 0
