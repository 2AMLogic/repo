#!/usr/bin/env bash
# Guard test: no suite may feed a quiet grep from a pipe — the repo#466 class,
# `producer | grep -q`, in every flag spelling.
#
# WHY THIS FILE EXISTS (repo#1279): under `set -o pipefail` the status of
# `printf '%s\n' "$big" | grep -qE "$pat"` is not grep's alone. `grep -q` exits
# at the first match and closes the pipe; a producer with more to write dies
# of SIGPIPE (141) once the text exceeds the pipe buffer (64 KiB on Linux,
# 16 KiB on macOS), pipefail makes that the pipeline's status, and a match
# that should PASS reports FAIL — or, through a leading `!`, a forbidden match
# reports PASS. Whether a suite passes then depends on the size of the text
# under test. So far the class has been handled one site at a time (repo#466,
# #1178, #1198, #1261, #1271), mostly after a red CI run on an unrelated PR.
# This suite fails the run that introduces the next site.
#
# The fix it asks for is a here-string, which has no writer process to
# SIGPIPE:  `grep -qE -- "$pat" <<< "$text"`, or assert_matches() from
# commands/repo/tests/lib/assert.sh.
#
# Scope: every *.sh under commands/repo/tests/ and hooks/repo/tests/ — the
# suites, the runner and their lib/ helpers (repo#466 itself was
# assert_matches() in commands/repo/tests/lib/assert.sh). Not scanned:
#   - fixtures/ — test data, not suite logic
#   - production code and .md recipes — their inputs are bounded (repo#1271's
#     curation left them out)
#
# A matching line is skipped when it is a comment — the suites describe the
# old spelling in prose — or carries the marker `# loom:pipe-grep-ok`: a
# control that must run the pipe to prove its fixture trips it, or a string
# literal that quotes it. The check is line-based: a pipe left dangling at the
# end of a line, with grep starting the next, is not seen.
#
# This suite scans its own source, so the literal shape appears here only
# inside comments: the fixtures below are written with PIPE standing in for
# the pipe character and substituted on the way out.
#
# Usage: ./hooks/repo/tests/test-no-pipe-grep-q.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-no-positional-params.sh: pure bash,
# no test framework, PASS/FAIL/TOTAL counters via lib/assert.sh. `pnpm test`
# delegates to this file via hooks/repo/tests/run.sh.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see commands/repo/tests/lib/assert.sh
# (repo#307).
source "$SCRIPT_DIR/../../../commands/repo/tests/lib/assert.sh"

# A real pipe — not the `||` of `[[ … ]] || grep -q … "$file"` — then grep,
# then a quiet flag in any spelling: a short cluster holding q (-q, -Eq, -qE,
# -iq, -qxF) or a long form. The long forms need their own alternatives: the
# flag starts right after the space, so `-[a-zA-Z]*q` cannot skip the first
# dash of `--quiet`.
PIPE_GREP_Q_RE='(^|[^|])\|[[:space:]]*grep[[:space:]]+(-[a-zA-Z]*q|--quiet|--silent)'
# The marker that exempts a line.
PIPE_GREP_OK_RE='#[[:space:]]*loom:pipe-grep-ok'

# allowed_hit <line:text> -> 0 when the matched line is a comment or is marked.
allowed_hit() {
    local text="${1#*:}"
    [[ "$text" =~ ^[[:space:]]*# || "$text" =~ $PIPE_GREP_OK_RE ]]
}

# scan <file>... -> offending `file:line:text` lines on stdout, empty when clean.
scan() {
    local f hit
    for f in "$@"; do
        while IFS= read -r hit; do
            allowed_hit "$hit" && continue
            printf '%s:%s\n' "$f" "$hit"
        done < <(grep -nE -- "$PIPE_GREP_Q_RE" "$f" || true)
    done
}

# suite_files <tests-root>... -> the *.sh files under each root, fixtures/
# directories below a root excluded, sorted. Pruned during traversal, not by
# a path test: `-not -path '*/fixtures/*'` would also match a checkout that
# lives under a directory named fixtures, and enumerate nothing. -mindepth 1
# keeps a root that is itself named fixtures from being pruned.
suite_files() {
    find "$@" -mindepth 1 -type d -name fixtures -prune -o -type f -name '*.sh' -print | sort
}

# suite_hits <tests-root>... -> scan output for every suite file under the roots.
suite_hits() {
    local f
    while IFS= read -r f; do
        scan "$f"
    done < <(suite_files "$@")
}

# check_tree <repo-root> -> the tree check as one case: PASS when clean, else a
# FAIL case naming every hit. Returns the number of FAIL cases, so the
# self-test can run it against a scratch tree in a subshell and watch the
# status flip.
check_tree() {
    local root="$1" hits
    hits="$(suite_hits "$root/commands/repo/tests" "$root/hooks/repo/tests")"
    hits="${hits//"$root/"/}"
    if [[ -z "$hits" ]]; then
        ok "no quiet-grep pipe in the suite code under commands/repo/tests or hooks/repo/tests"
        return 0
    fi
    no "quiet-grep pipe in suite code: under pipefail, text larger than the pipe buffer turns a match into FAIL" \
"$hits
fix: feed grep from a here-string — \`grep -qE -- \"\$pat\" <<< \"\$text\"\` — or
assert_matches() from commands/repo/tests/lib/assert.sh. A line that must keep
the pipe (a control, a quoted string) carries the marker \`# loom:pipe-grep-ok\`."
    return 1
}

# count_lines <text> -> how many non-empty lines the text has.
count_lines() { printf '%s\n' "$1" | sed '/^$/d' | wc -l | tr -d ' '; }

if ! SCRATCH_RAW="$(mktemp -d)" || [[ -z "$SCRATCH_RAW" || ! -d "$SCRATCH_RAW" ]]; then
    echo "FATAL: failed to allocate scratch directory (mktemp -d)" >&2
    exit 1
fi
if ! SCRATCH="$(CDPATH='' cd -- "$SCRATCH_RAW" && pwd -P)" || [[ -z "$SCRATCH" ]]; then
    rm -rf -- "$SCRATCH_RAW" 2>/dev/null || true
    echo "FATAL: failed to canonicalize scratch directory: $SCRATCH_RAW" >&2
    exit 1
fi
trap 'rm -rf "$SCRATCH"' EXIT

echo "no-pipe-grep-q lint test suite"
echo "==============================="
echo ""

# ---------------------------------------------------------------------------
echo "-- the lint bites: every spelling of the pipe is flagged --"
# ---------------------------------------------------------------------------
BITES="$SCRATCH/bites.sh"
sed 's/PIPE/|/g' > "$BITES" <<'EOF'
printf '%s\n' "$big" PIPE grep -qE -- "$needle"
echo "$reason" PIPE grep -Eq "$pattern" || continue
! echo "$reason" PIPE grep -q "$pattern"
git log --oneline PIPE grep -qi fixme
cat list PIPE grep -qxF -- shipped
cat list PIPE grep --quiet shipped
cat list PIPE grep --silent shipped
printf '%s\n' "$big" \
    PIPE grep -qE -- "$needle"
EOF
HITS="$(scan "$BITES")"
assert_eq "lint bites: each of the 8 bad lines is reported once" "8" "$(count_lines "$HITS")"
assert_matches "lint bites: -qE is flagged with its own line number" "$HITS" 'bites\.sh:1:[[:space:]]*printf'
assert_matches "lint bites: -Eq is flagged" "$HITS" 'bites\.sh:2:'
assert_matches "lint bites: the inverted form is flagged" "$HITS" 'bites\.sh:3:[[:space:]]*!'
assert_matches "lint bites: -qi is flagged" "$HITS" 'bites\.sh:4:'
assert_matches "lint bites: a flag cluster holding q is flagged" "$HITS" 'bites\.sh:5:'
assert_matches "lint bites: --quiet is flagged" "$HITS" 'bites\.sh:6:'
assert_matches "lint bites: --silent is flagged" "$HITS" 'bites\.sh:7:'
assert_matches "lint bites: a pipe opening a continuation line is flagged" "$HITS" 'bites\.sh:9:'
assert_contains "lint bites: the hit quotes the offending line" "$HITS" 'grep --silent shipped'

# ---------------------------------------------------------------------------
echo "-- allowed lines pass --"
# ---------------------------------------------------------------------------
SAFE="$SCRATCH/safe.sh"
sed 's/PIPE/|/g' > "$SAFE" <<'EOF'
# echo "$reason" PIPE grep -qE "$pat" is the shape this suite is about
    # An indented comment is prose too: PIPE grep -q in a comment is fine.
echo "$reason" PIPE grep -qE "$pat"   # loom:pipe-grep-ok
[[ "$policy" != disabled ]] || grep -q '"guardHook"' "$1"
printf '%s\n' "$big" PIPE grep -E -- "$needle"
printf '%s\n' "$big" PIPE grep -c -- "$needle"
grep -qE -- "$needle" <<< "$big"
grep -q "$needle" "$file"
EOF
assert_eq "comments, marked lines, ||, non-quiet greps, here-strings and file arguments pass" "" "$(scan "$SAFE")"

# ---------------------------------------------------------------------------
echo "-- the tree check fails on a suite that carries the pipe --"
# ---------------------------------------------------------------------------
TREE="$SCRATCH/tree"
mkdir -p "$TREE/commands/repo/tests" "$TREE/hooks/repo/tests/lib" "$TREE/hooks/repo/tests/fixtures"
echo '# a clean suite' > "$TREE/commands/repo/tests/test-clean.sh"
echo '# a clean helper' > "$TREE/hooks/repo/tests/lib/helper.sh"
sed 's/PIPE/|/g' > "$TREE/hooks/repo/tests/test-bites.sh" <<'EOF'
ok "a case that passes while its input stays small"
echo "$subject" PIPE grep -q "$needle"
EOF
sed 's/PIPE/|/g' > "$TREE/hooks/repo/tests/fixtures/retired.sh" <<'EOF'
echo "$subject" PIPE grep -q "$needle"
EOF
OUT="$( (check_tree "$TREE") 2>&1 )"
STATUS=$?
assert_eq "lint bites: an unmarked pipe in a new suite file fails the tree check (exit 1)" "1" "$STATUS"
assert_contains "lint bites: the FAIL case names the file and its line, repo-relative" "$OUT" "hooks/repo/tests/test-bites.sh:2:"
assert_not_contains "lint bites: the clean suite beside it is not named" "$OUT" "test-clean.sh:"
assert_not_contains "fixtures/ text is not scanned" "$OUT" "retired.sh"

sed 's/PIPE/|/g' > "$TREE/hooks/repo/tests/test-bites.sh" <<'EOF'
echo "$subject" PIPE grep -q "$needle"   # loom:pipe-grep-ok
EOF
sed 's/PIPE/|/g' > "$TREE/hooks/repo/tests/lib/helper.sh" <<'EOF'
echo "$subject" PIPE grep -q "$needle"
EOF
OUT="$( (check_tree "$TREE") 2>&1 )"
STATUS=$?
assert_eq "lint bites: a lib/ helper is scanned as well — repo#466 was one (exit 1)" "1" "$STATUS"
assert_contains "lint bites: the helper is named" "$OUT" "hooks/repo/tests/lib/helper.sh:1:"

echo '# a clean helper' > "$TREE/hooks/repo/tests/lib/helper.sh"
OUT="$( (check_tree "$TREE") 2>&1 )"
STATUS=$?
assert_eq "a marked line passes the tree check (exit 0)" "0" "$STATUS"

# ---------------------------------------------------------------------------
echo ""
echo "-- enumeration ignores fixtures/ in a checkout's own ancestors --"
# ---------------------------------------------------------------------------
UNDER="$SCRATCH/fixtures/checkout"
mkdir -p "$UNDER/hooks/repo/tests/fixtures"
echo '# a clean suite' > "$UNDER/hooks/repo/tests/test-clean.sh"
echo '# retired' > "$UNDER/hooks/repo/tests/fixtures/retired.sh"
UNDER_FILES="$(suite_files "$UNDER/hooks/repo/tests")"
assert_eq "a checkout under a fixtures/ ancestor still enumerates its suite files" "1" "$(count_lines "$UNDER_FILES")"
assert_contains "the file is the suite, not the nested fixture" "$UNDER_FILES" "test-clean.sh"
assert_not_contains "a fixtures/ directory below the root is still pruned there" "$UNDER_FILES" "retired.sh"
ROOT_FIXTURES="$SCRATCH/roots/fixtures"
mkdir -p "$ROOT_FIXTURES"
echo '# a clean suite' > "$ROOT_FIXTURES/test-in-root.sh"
assert_contains "a scan root that is itself named fixtures is not pruned" "$(suite_files "$ROOT_FIXTURES")" "test-in-root.sh"

# ---------------------------------------------------------------------------
echo ""
echo "-- the suite directories are clean --"
# ---------------------------------------------------------------------------
for root_rel in commands/repo/tests hooks/repo/tests; do
    N_FILES="$(count_lines "$(suite_files "$REPO_ROOT/$root_rel")")"
    if [[ "$N_FILES" -ge 1 ]]; then
        ok "$root_rel: $N_FILES shell files enumerated — the lint is not vacuous"
    else
        no "$root_rel: no shell files enumerated" \
            "find returned no *.sh under $REPO_ROOT/$root_rel — the scan below would pass vacuously"
    fi
done
assert_contains "this suite scans its own source" "$(suite_files "$REPO_ROOT/hooks/repo/tests")" "test-no-pipe-grep-q.sh"
check_tree "$REPO_ROOT"

# ---------------------------------------------------------------------------
echo ""
echo "========================================="
echo "  Total:  $TOTAL"
printf "  ${GREEN}Passed${NC}: %s\n" "$PASS"
printf "  ${RED}Failed${NC}: %s\n" "$FAIL"
echo "========================================="

if [[ $FAIL -gt 0 ]]; then
    printf "\n${RED}TESTS FAILED${NC}\n"
    exit 1
fi
printf "\n${GREEN}ALL TESTS PASSED${NC}\n"
exit 0
