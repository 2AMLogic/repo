#!/usr/bin/env bash
# Guard test: no suite may resolve its own directory with a bare
# `cd "$(dirname "$0")"` or `cd "$(dirname "${BASH_SOURCE[0]}")"` — the
# CDPATH class of repo#1291.
#
# WHY THIS FILE EXISTS (repo#1300, repo#1302): bash consults CDPATH for a cd
# operand that begins with none of `/`, `.` or `..`. It enters the first
# same-named directory on that path AND echoes the directory it entered, so
# with `CDPATH=.` exported and a suite invoked by bare relative path
# (`bash commands/repo/tests/test-foo.sh`) the capture comes back as two
# copies of the path joined by a newline, the `cd "$SCRIPT_DIR/../.."` on the
# next line fails, and every path derived from the root is wrong. 52 suites
# carried the bare `"$0"` lookup (repo#1300), and the runner, five standalone
# suites, and a shared harness carried the same lookup spelled with
# `"${BASH_SOURCE[0]}"` (repo#1302). Each now clears CDPATH for that one
# command, as test-installer-cdpath.sh does (repo#1291). The `./` and
# absolute-path invocation forms never consult CDPATH, and
# hooks/repo/tests/run.sh registers every suite by absolute path, so only a
# developer running the runner or a suite by hand from a shell with an
# exported CDPATH sees it. This suite fails the run that introduces the next
# site.
#
# The fix it asks for is command-local, `CDPATH= cd "<dir>"`, and changes
# nothing when CDPATH is unused.
#
# Scope: every *.sh under commands/repo/tests/ and hooks/repo/tests/ — the
# suites, the runner and their lib/ helpers. Flags `cd` with a `dirname`
# operand applied to `$0` or `${BASH_SOURCE[0]}` (with or without a parent
# suffix such as `/../../..`). Not scanned:
#   - fixtures/ — test data, not suite logic
#   - other `dirname` operands not derived from the script's own path (such as
#     `$GUARD`)
#
# A matching line is skipped when it is a comment — the suites describe the
# old spelling in prose. The check is line-based: a `cd` that is neither the
# first command of a command substitution nor the first word of its line is
# not seen.
#
# This suite scans its own source, so the literal shape appears here only
# inside comments: a fixture that must carry the bare shape is written with
# @CD@ standing in for the word cd and substituted on the way out.
#
# Usage: ./hooks/repo/tests/test-no-bare-cd-dirname.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like test-no-pipe-grep-q.sh: pure bash, no test framework,
# PASS/FAIL/TOTAL counters via commands/repo/tests/lib/assert.sh. `pnpm test`
# delegates to this file via hooks/repo/tests/run.sh.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see commands/repo/tests/lib/assert.sh
# (repo#307).
source "$SCRIPT_DIR/../../../commands/repo/tests/lib/assert.sh"

# A cd whose operand starts with the dirname of "$0" or "${BASH_SOURCE[0]}",
# quoted in either style or not at all (with or without a parent suffix such
# as /../../..), behind any cd options — with nothing before the cd, so no
# command-local CDPATH= assignment. The lookup is either the first command of
# a command substitution (first pattern) or the first word of its line
# (second pattern).
# shellcheck disable=SC2016
CD_DIRNAME_OPERAND='[[:space:]]+["'"'"']?\$\(dirname[[:space:]]+["'"'"']?(\$0|\$[{]BASH_SOURCE\[0\][}])["'"'"']?'
CD_OPTIONS='([[:space:]]+(--[A-Za-z]*|-[A-Za-z]+))*'
CAPTURE_CD_RE='\$\([[:space:]]*cd'"$CD_OPTIONS$CD_DIRNAME_OPERAND"
LINE_START_CD_RE='^[[:space:]]*cd'"$CD_OPTIONS$CD_DIRNAME_OPERAND"

# allowed_hit <line:text> -> 0 when the matched line is a comment.
allowed_hit() {
    local text="${1#*:}"
    [[ "$text" =~ ^[[:space:]]*# ]]
}

# scan <file>... -> offending `file:line:text` lines on stdout, empty when clean.
scan() {
    local f hit
    for f in "$@"; do
        while IFS= read -r hit; do
            allowed_hit "$hit" && continue
            printf '%s:%s\n' "$f" "$hit"
        done < <(grep -nE -e "$CAPTURE_CD_RE" -e "$LINE_START_CD_RE" -- "$f" || true)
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
        ok "no CDPATH-sensitive dirname lookup in the suite code under commands/repo/tests or hooks/repo/tests"
        return 0
    fi
    no "CDPATH-sensitive dirname lookup in suite code: with CDPATH exported and a bare relative invocation the capture comes back doubled and the suite cannot find its root" \
"$hits
fix: clear CDPATH for that one command — \`SCRIPT_DIR=\"\$(CDPATH= cd \"\$(dirname \"\$0\")\" && pwd)\"\` or \`SCRIPT_DIR=\"\$(CDPATH= cd \"\$(dirname \"\${BASH_SOURCE[0]}\")\" && pwd)\"\` — as test-installer-cdpath.sh does (repo#1291)."
    return 1
}

# count_lines <text> -> how many non-empty lines the text has.
count_lines() { printf '%s\n' "$1" | sed '/^$/d' | wc -l | tr -d ' '; }

# write_fixture <file> -> stdin with @CD@ replaced by cd, written to <file>.
write_fixture() { sed 's/@CD@/cd/g' > "$1"; }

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

echo "no-bare-cd-dirname lint test suite"
echo "==================================="

# ---------------------------------------------------------------------------
echo "-- control: an exported CDPATH doubles a bare lookup under the running bash --"
# If this ever fails, the lint below guards a hazard this bash no longer has —
# say so here rather than let the tree check pass for that reason.
# ---------------------------------------------------------------------------
PROBE_DIR="$SCRATCH/probe"
mkdir -p "$PROBE_DIR"
write_fixture "$PROBE_DIR/probe.sh" <<'EOF'
case "$1" in
    bare) SCRIPT_DIR="$(@CD@ "$(dirname "$0")" && pwd)" ;;
    fixed) SCRIPT_DIR="$(CDPATH= @CD@ "$(dirname "$0")" && pwd)" ;;
esac
printf '%s\n' "$SCRIPT_DIR"
EOF

# resolve <bare|fixed> -> the probe's SCRIPT_DIR, the probe started by bare
# relative path from its parent with CDPATH exported to it alone.
resolve() {
    (cd "$SCRATCH" && CDPATH=. bash probe/probe.sh "$1" 2>/dev/null)
}

assert_eq "CONTROL: a bare lookup captures the directory twice under an exported CDPATH" \
    "2" "$(count_lines "$(resolve bare)")"
assert_eq "a lookup that clears CDPATH captures it once" "1" "$(count_lines "$(resolve fixed)")"
assert_eq "a lookup that clears CDPATH names the probe's own directory" "$PROBE_DIR" "$(resolve fixed)"

# ---------------------------------------------------------------------------
echo "-- the lint bites: every spelling of the bare lookup is flagged --"
# ---------------------------------------------------------------------------
BITES="$SCRATCH/bites.sh"
write_fixture "$BITES" <<'EOF'
SCRIPT_DIR="$(@CD@ "$(dirname "$0")" && pwd)"
ROOT="$(@CD@ "$(dirname "$0")" && pwd)"
. "$(@CD@ "$(dirname "$0")" && pwd)/lib/harness.sh"
TESTS_DIR="$( @CD@ "$(dirname "$0")" && pwd )"
DIR="$(@CD@ '$(dirname "$0")' && pwd)"
DIR="$(@CD@ $(dirname $0) && pwd)"
DIR="$(@CD@ -- "$(dirname "$0")" && pwd)"
DIR="$(@CD@ -P "$(dirname "$0")" && pwd)"
@CD@ "$(dirname "$0")"
    @CD@ "$(dirname "$0")"
TESTS_DIR="$(@CD@ "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(@CD@ "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
@CD@ "$(dirname "${BASH_SOURCE[0]}")"
    @CD@ "$(dirname "${BASH_SOURCE[0]}")/../../.."
EOF
HITS="$(scan "$BITES")"
assert_eq "lint bites: each of the 14 bare lines is reported once" "14" "$(count_lines "$HITS")"
assert_matches "lint bites: the repo's idiom is flagged with its line number" "$HITS" 'bites\.sh:1:[[:space:]]*SCRIPT_DIR='
assert_matches "lint bites: the lookup is flagged under any variable name" "$HITS" 'bites\.sh:2:[[:space:]]*ROOT='
assert_matches "lint bites: a lookup sourcing a helper inline is flagged" "$HITS" 'bites\.sh:3:[[:space:]]*\. '
assert_matches "lint bites: whitespace inside the capture is flagged" "$HITS" 'bites\.sh:4:[[:space:]]*TESTS_DIR="\$\( cd'
assert_matches "lint bites: a single-quoted operand is flagged" "$HITS" 'bites\.sh:5:'
assert_matches "lint bites: an unquoted operand is flagged" "$HITS" 'bites\.sh:6:'
assert_matches "lint bites: the -- form is flagged" "$HITS" 'bites\.sh:7:'
assert_matches "lint bites: the -P form is flagged" "$HITS" 'bites\.sh:8:'
assert_matches "lint bites: an uncaptured cd at the top level is flagged" "$HITS" 'bites\.sh:9:[[:space:]]*cd'
assert_matches "lint bites: a cd opening a continuation line is flagged" "$HITS" 'bites\.sh:10:[[:space:]]*cd'
assert_matches "lint bites: a bare BASH_SOURCE[0] capture is flagged" "$HITS" 'bites\.sh:11:[[:space:]]*TESTS_DIR='
assert_matches "lint bites: a bare BASH_SOURCE[0] capture with parent suffix is flagged" "$HITS" 'bites\.sh:12:[[:space:]]*REPO_ROOT='
assert_matches "lint bites: an uncaptured cd with BASH_SOURCE[0] is flagged" "$HITS" 'bites\.sh:13:[[:space:]]*cd'
assert_matches "lint bites: an indented uncaptured cd with BASH_SOURCE[0] and parent suffix is flagged" "$HITS" 'bites\.sh:14:[[:space:]]*cd'
assert_contains "lint bites: the hit quotes the offending line" "$HITS" '/lib/harness.sh'

# ---------------------------------------------------------------------------
echo "-- allowed lines pass --"
# ---------------------------------------------------------------------------
SAFE="$SCRATCH/safe.sh"
cat > "$SAFE" <<'EOF'
# cd "$(dirname "$0")" is the shape this suite is about
    # An indented comment is prose too: cd "$(dirname "$0")" there is fine.
# cd "$(dirname "${BASH_SOURCE[0]}")" in a comment is prose too.
SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
SCRIPT_DIR="$( CDPATH= cd "$(dirname "$0")" && pwd )"
DIR="$(CDPATH= cd -- "$(dirname "$0")" && pwd)"
DIR="$(CDPATH= cd '$(dirname "$0")' && pwd)"
TESTS_DIR="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SCRATCH="$(cd "$(mktemp -d)" && pwd -P)"
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"
ln -s "$(cd "$(dirname "$GUARD")" && pwd)/$(basename "$GUARD")" "$DST"
EOF
assert_eq "comments, the CDPATH= form, non-script operands and lookups without cd pass" "" "$(scan "$SAFE")"

# ---------------------------------------------------------------------------
echo "-- the tree check fails on a suite that carries the lookup --"
# ---------------------------------------------------------------------------
TREE="$SCRATCH/tree"
mkdir -p "$TREE/commands/repo/tests" "$TREE/hooks/repo/tests/lib" "$TREE/hooks/repo/tests/fixtures"
echo '# a clean suite' > "$TREE/commands/repo/tests/test-clean.sh"
echo '# a clean helper' > "$TREE/hooks/repo/tests/lib/helper.sh"
write_fixture "$TREE/hooks/repo/tests/test-bites.sh" <<'EOF'
ok "a case that passes when the search path is unset"
SCRIPT_DIR="$(@CD@ "$(dirname "$0")" && pwd)"
EOF
write_fixture "$TREE/hooks/repo/tests/fixtures/retired.sh" <<'EOF'
SCRIPT_DIR="$(@CD@ "$(dirname "$0")" && pwd)"
ROOT="$(@CD@ "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
EOF
OUT="$( (check_tree "$TREE") 2>&1 )"
STATUS=$?
assert_eq "lint bites: a bare lookup in a new hooks suite fails the tree check (exit 1)" "1" "$STATUS"
assert_contains "lint bites: the FAIL case names the file and its line, repo-relative" "$OUT" "hooks/repo/tests/test-bites.sh:2:"
assert_not_contains "lint bites: the clean suite beside it is not named" "$OUT" "test-clean.sh:"
assert_not_contains "fixtures/ scripts are not scanned" "$OUT" "retired.sh"

echo '# a clean suite' > "$TREE/hooks/repo/tests/test-bites.sh"
write_fixture "$TREE/commands/repo/tests/test-bites.sh" <<'EOF'
ROOT="$(@CD@ "$(dirname "$0")" && pwd)"
EOF
OUT="$( (check_tree "$TREE") 2>&1 )"
STATUS=$?
assert_eq "lint bites: a bare lookup in a new commands suite fails the tree check (exit 1)" "1" "$STATUS"
assert_contains "lint bites: that suite is named with its line" "$OUT" "commands/repo/tests/test-bites.sh:1:"
assert_not_contains "lint bites: the repaired hooks suite is no longer named" "$OUT" "hooks/repo/tests/test-bites.sh"

echo '# a clean suite' > "$TREE/commands/repo/tests/test-bites.sh"
write_fixture "$TREE/hooks/repo/tests/lib/helper.sh" <<'EOF'
. "$(@CD@ "$(dirname "$0")" && pwd)/lib/x.sh"
EOF
OUT="$( (check_tree "$TREE") 2>&1 )"
STATUS=$?
assert_eq "lint bites: a lib/ helper is scanned as well (exit 1)" "1" "$STATUS"
assert_contains "lint bites: the helper is named" "$OUT" "hooks/repo/tests/lib/helper.sh:1:"

write_fixture "$TREE/hooks/repo/tests/lib/helper.sh" <<'EOF'
REPO_ROOT="$(@CD@ "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
EOF
OUT="$( (check_tree "$TREE") 2>&1 )"
STATUS=$?
assert_eq "lint bites: a BASH_SOURCE[0] lookup with parent suffix fails the tree check (exit 1)" "1" "$STATUS"
assert_contains "lint bites: the BASH_SOURCE[0] helper hit is named" "$OUT" "hooks/repo/tests/lib/helper.sh:1:"

cat > "$TREE/hooks/repo/tests/lib/helper.sh" <<'EOF'
# cd "$(dirname "$0")" in prose is not a lookup
# cd "$(dirname "${BASH_SOURCE[0]}")" in prose is not a lookup
SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
EOF
OUT="$( (check_tree "$TREE") 2>&1 )"
STATUS=$?
assert_eq "a comment and the CDPATH= form pass the tree check (exit 0)" "0" "$STATUS"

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
assert_contains "this suite scans its own source" "$(suite_files "$REPO_ROOT/hooks/repo/tests")" "test-no-bare-cd-dirname.sh"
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
