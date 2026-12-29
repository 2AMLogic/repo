#!/usr/bin/env bash
# Test suite for hooks/repo/session-start-handoff.sh (and the install.sh /
# uninstall.sh settings.json wiring that installs it).
#
# Usage: ./hooks/repo/tests/test-session-start-handoff.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like test-guard-destructive.sh next door: pure bash, no test
# framework, PASS/FAIL counters and a summary block. Each hook case pipes a
# synthetic Claude Code SessionStart payload ({"cwd":...,"source":...}) to the
# hook and asserts on stdout + exit status.
#
# The contract under test (see the hook's header):
#   - fires only for source "startup"/"resume"
#   - emits hookSpecificOutput.hookEventName == "SessionStart" with
#     additionalContext describing .claude/handoff.md (path, age, staleness) and
#     the note payload: the full body inlined at/under the size cap, a
#     headers-only outline plus an oversize warning above it (issue #33)
#   - announces only the operator's own untracked, regular-file note: one git
#     tracks, or one reached through a symlink, is not pending (issue #1606)
#   - with REPO_HANDOFF_POINTER_ONLY=1 (the Antigravity bridge, issue #1606)
#     announces the path and age and carries no byte of the note
#   - never exits non-zero, never emits malformed JSON, never writes the note

set -uo pipefail
# Default fixtures model Claude Code. The Antigravity case opts in explicitly.
unset ANTIGRAVITY_AGENT

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
HOOK="$REPO_ROOT/hooks/repo/session-start-handoff.sh"
INSTALL_SH="$REPO_ROOT/install.sh"
UNINSTALL_SH="$REPO_ROOT/uninstall.sh"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see commands/repo/tests/lib/assert.sh
# (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/assert.sh"
source "$REPO_ROOT/commands/repo/tests/lib/git-fixture.sh"

if [[ ! -f "$HOOK" ]]; then
    echo "FATAL: hook not found at $HOOK" >&2
    exit 1
fi
if ! command -v jq >/dev/null 2>&1; then
    echo "FATAL: jq is required to run these tests" >&2
    exit 1
fi

# Resolve to a PHYSICAL path: on macOS mktemp -d hands back /var/folders/... but
# `git rev-parse --show-toplevel` reports /private/var/folders/..., and the hook
# emits git's answer. Without `pwd -P` here every path assertion below would
# compare the two spellings and fail.
SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# ---------------------------------------------------------------------------

assert_empty() {  # <label> <actual>
    if [[ -z "$2" ]]; then ok "$1"; else no "$1" "expected no output, got [$2]"; fi
}

# run_hook <cwd> <source> -> stdout on HOOK_OUT, exit status in HOOK_EXIT.
# A raw stdin payload can be supplied instead via run_hook_raw.
HOOK_OUT=""
HOOK_EXIT=0
run_hook_raw() {  # <stdin-payload>
    # Explicitly clear LOOM_ROLE so these "ordinary" runs are deterministic
    # regardless of the calling environment - this test suite may itself be
    # invoked from inside a Loom role session (LOOM_ROLE set), which would
    # otherwise silently trip the issue #389 Layer 2 gate under test below.
    # REPO_HANDOFF_SIBLING_ROOT is cleared for the same reason: an operator who
    # has opted into the issue #257 sibling scan in their own shell must not
    # change what these baseline cases observe.
    HOOK_OUT=$(printf '%s' "$1" | LOOM_ROLE= REPO_HANDOFF_SIBLING_ROOT= bash "$HOOK" 2>/dev/null)
    HOOK_EXIT=$?
}
run_hook() {  # <cwd> <source>
    run_hook_raw "$(jq -nc --arg w "$1" --arg s "$2" '{cwd:$w, source:$s}')"
}

# run_hook_as_role <cwd> <source> <LOOM_ROLE value> -> like run_hook, but with
# LOOM_ROLE set in the hook's environment (issue #389 audience gating).
run_hook_as_role() {  # <cwd> <source> <role>
    HOOK_OUT=$(jq -nc --arg w "$1" --arg s "$2" '{cwd:$w, source:$s}' \
        | LOOM_ROLE="$3" REPO_HANDOFF_SIBLING_ROOT= bash "$HOOK" 2>/dev/null)
    HOOK_EXIT=$?
}

# run_hook_sibling <cwd> <source> <REPO_HANDOFF_SIBLING_ROOT> -> like run_hook,
# but with the issue #257 sibling-scan opt-in set in the hook's environment.
run_hook_sibling() {  # <cwd> <source> <sibling-root>
    HOOK_OUT=$(jq -nc --arg w "$1" --arg s "$2" '{cwd:$w, source:$s}' \
        | LOOM_ROLE= REPO_HANDOFF_SIBLING_ROOT="$3" bash "$HOOK" 2>/dev/null)
    HOOK_EXIT=$?
}

# run_hook_sibling_as_role <cwd> <source> <sibling-root> <role>
run_hook_sibling_as_role() {  # <cwd> <source> <sibling-root> <role>
    HOOK_OUT=$(jq -nc --arg w "$1" --arg s "$2" '{cwd:$w, source:$s}' \
        | LOOM_ROLE="$4" REPO_HANDOFF_SIBLING_ROOT="$3" bash "$HOOK" 2>/dev/null)
    HOOK_EXIT=$?
}

# run_hook_pointer <cwd> <source> <REPO_HANDOFF_POINTER_ONLY value> -> like
# run_hook, but with the pointer-only mode guard-agy-bridge.sh selects for
# Antigravity (issue #1606).
run_hook_pointer() {  # <cwd> <source> <pointer-only value>
    HOOK_OUT=$(jq -nc --arg w "$1" --arg s "$2" '{cwd:$w, source:$s}' \
        | LOOM_ROLE= REPO_HANDOFF_SIBLING_ROOT= REPO_HANDOFF_POINTER_ONLY="$3" bash "$HOOK" 2>/dev/null)
    HOOK_EXIT=$?
}

# Portable "N units ago" mtime setter (BSD `date -v` vs GNU `date -d`).
set_mtime_ago() {  # <file> <bsd-spec e.g. -8d> <gnu-spec e.g. "8 days ago">
    local stamp
    stamp=$(date -v"$2" +%Y%m%d%H%M 2>/dev/null) || stamp=""
    [[ -n "$stamp" ]] || stamp=$(date -d "$3" +%Y%m%d%H%M 2>/dev/null) || stamp=""
    if [[ -z "$stamp" ]]; then
        echo "FATAL: neither BSD nor GNU date available for relative timestamps" >&2
        exit 1
    fi
    touch -t "$stamp" "$1"
}

# Portable mtime reader (BSD/macOS `stat -f %m` vs GNU `stat -c %Y`). GNU
# `stat -f` means "filesystem status" (not "-f FORMAT"), so it doesn't fail
# cleanly on GNU — it prints a filesystem report (including free-block counts
# that change between calls) which corrupts an unguarded `stat -f %m ... ||
# stat -c %Y ...` fallback. Capture, then validate against ^[0-9]+$, matching
# the pattern already proven correct in session-start-handoff.sh:117-119.
mtime_of() {  # <file> -> epoch seconds
    local m
    m=$(stat -f %m "$1" 2>/dev/null)
    [[ "$m" =~ ^[0-9]+$ ]] || m=$(stat -c %Y "$1" 2>/dev/null)
    printf '%s' "$m"
}

# A throwaway git repo with a handoff note in it.
make_repo() {  # <name> -> echoes path
    local d="$SCRATCH/$1"
    mkdir -p "$d/.claude"
    git -C "$d" init -q 2>/dev/null || { git init -q "$d"; }
    printf '%s' "$d"
}

NOTE_BODY='# Handoff — 2026-07-27

Prose that is inlined verbatim when the note is under the size cap.

## 1. In-flight — resolve before anything else

PR #41 awaits review. [verified]

## 2. Decisions — settled, do not relitigate

The shell wrapper is deferred. [verified]

## 3. The precise next action

Run the test suite.
'

echo "session-start-handoff.sh test suite"
echo "==================================="
echo ""

# ---------------------------------------------------------------------------
echo "-- fresh note present --"
# ---------------------------------------------------------------------------
FRESH="$(make_repo fresh)"
printf '%s' "$NOTE_BODY" > "$FRESH/.claude/handoff.md"

run_hook "$FRESH" startup
assert_eq        "startup: exit 0"                       "0" "$HOOK_EXIT"
if printf '%s' "$HOOK_OUT" | jq -e . >/dev/null 2>&1; then
    ok "startup: stdout is well-formed JSON"
else
    no "startup: stdout is well-formed JSON" "got [$HOOK_OUT]"
fi
EVENT=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.hookEventName // ""' 2>/dev/null)
assert_eq        "startup: hookEventName is SessionStart" "SessionStart" "$EVENT"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "startup: context names the note path"   "$CTX" "$FRESH/.claude/handoff.md"
assert_contains  "startup: context reports age"           "$CTX" "just now"
assert_contains  "startup: renders a section header"      "$CTX" "1. In-flight — resolve before anything else"
assert_contains  "startup: renders the title header"      "$CTX" "Handoff — 2026-07-27"
assert_contains  "startup: inlines note body prose"       "$CTX" "PR #41 awaits review"
assert_not_contains "startup: fresh note is not stale"    "$CTX" "STALE"
# Exactly one JSON object on stdout (a second would corrupt the hook protocol).
LINES=$(printf '%s' "$HOOK_OUT" | grep -c . || true)
assert_eq        "startup: exactly one output line"       "1" "$LINES"

run_hook "$FRESH" resume
assert_eq        "resume: exit 0"                         "0" "$HOOK_EXIT"
EVENT=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.hookEventName // ""' 2>/dev/null)
assert_eq        "resume: also fires"                     "SessionStart" "$EVENT"

# Read-only guarantee: content and mtime are untouched by the hook.
BEFORE_SUM=$(cksum < "$FRESH/.claude/handoff.md")
BEFORE_MTIME=$(mtime_of "$FRESH/.claude/handoff.md")
run_hook "$FRESH" startup
AFTER_SUM=$(cksum < "$FRESH/.claude/handoff.md")
AFTER_MTIME=$(mtime_of "$FRESH/.claude/handoff.md")
assert_eq        "read-only: note content unchanged"      "$BEFORE_SUM" "$AFTER_SUM"
assert_eq        "read-only: note mtime unchanged"        "$BEFORE_MTIME" "$AFTER_MTIME"

# Resolves the repo root from a subdirectory cwd, not just the root itself.
mkdir -p "$FRESH/src/deep"
run_hook "$FRESH/src/deep" startup
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "subdir cwd: resolves repo root note"    "$CTX" "$FRESH/.claude/handoff.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- age labelling and staleness --"
# ---------------------------------------------------------------------------
AGED="$(make_repo aged)"
printf '%s' "$NOTE_BODY" > "$AGED/.claude/handoff.md"

set_mtime_ago "$AGED/.claude/handoff.md" -5H "5 hours ago"
run_hook "$AGED" startup
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "5h old: hour-granularity age label"     "$CTX" "5h old"
assert_not_contains "5h old: not flagged stale"           "$CTX" "STALE"

set_mtime_ago "$AGED/.claude/handoff.md" -3d "3 days ago"
run_hook "$AGED" startup
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "3d old: day-granularity age label"      "$CTX" "3d old"
assert_not_contains "3d old: not yet stale (<7d)"         "$CTX" "STALE"

set_mtime_ago "$AGED/.claude/handoff.md" -8d "8 days ago"
run_hook "$AGED" startup
assert_eq        "8d old: exit 0"                         "0" "$HOOK_EXIT"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "8d old: age label"                      "$CTX" "8d old"
assert_contains  "8d old: flagged STALE (>=7d)"           "$CTX" "STALE"

# The 7d boundary itself is stale; 6d is not.
set_mtime_ago "$AGED/.claude/handoff.md" -6d "6 days ago"
run_hook "$AGED" startup
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_not_contains "6d old: below the stale threshold"   "$CTX" "STALE"

# ---------------------------------------------------------------------------
echo ""
echo "-- oversize fallback: header outline is capped and headers-only --"
# ---------------------------------------------------------------------------
# This note must exceed MAX_BODY_BYTES (10 KB) so the hook takes the headers-only
# fallback; each section is padded to push the whole note past the cap.
MANY="$(make_repo many)"
{
    for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
        echo "## Section $i"
        echo "body-line-$i should never be injected"
        for _ in $(seq 1 20); do
            echo "padding padding padding padding padding padding padding padding"
        done
        echo ""
    done
    echo "### Deep heading level three"
} > "$MANY/.claude/handoff.md"
run_hook "$MANY" startup
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains     "cap: oversize note warns it is too large" "$CTX" "OVERSIZE"
assert_contains     "cap: first header rendered"          "$CTX" "Section 1"
assert_contains     "cap: ninth header rendered"          "$CTX" "Section 9"
assert_not_contains "cap: tenth header dropped"           "$CTX" "Section 10"
assert_not_contains "cap: body lines never injected"      "$CTX" "body-line-1 should never be injected"
assert_not_contains "cap: h3 headings not treated as sections" "$CTX" "Deep heading level three"

# A note with no headers at all is still announced (path + age), and since it is
# small it is inlined verbatim.
NOHDR="$(make_repo nohdr)"
printf 'just some prose, no headings at all\n' > "$NOHDR/.claude/handoff.md"
run_hook "$NOHDR" startup
assert_eq        "no headers: exit 0"                     "0" "$HOOK_EXIT"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "no headers: still announces the note"   "$CTX" "$NOHDR/.claude/handoff.md"
assert_contains  "no headers: inlines the prose body"     "$CTX" "just some prose"

# ---------------------------------------------------------------------------
echo ""
echo "-- payload policy: capped body inline vs oversize fallback (issue #33) --"
# ---------------------------------------------------------------------------
# Under the cap: the FULL body is inlined verbatim, wrapped in markers, with no
# oversize warning and the read-in-full directive present.
UNDER="$(make_repo under)"
printf '%s' "$NOTE_BODY" > "$UNDER/.claude/handoff.md"
run_hook "$UNDER" startup
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "under cap: inlines full body prose"     "$CTX" "PR #41 awaits review"
assert_contains  "under cap: inlines the next-action line" "$CTX" "Run the test suite."
assert_contains  "under cap: wraps body in a begin marker" "$CTX" "BEGIN HANDOFF NOTE"
assert_contains  "under cap: wraps body in an end marker"  "$CTX" "END HANDOFF NOTE"
assert_not_contains "under cap: no oversize warning"      "$CTX" "OVERSIZE"
assert_contains  "under cap: directive present"           "$CTX" "Read the note in full before doing anything else"
assert_contains  "under cap: conditions deletion on operator session" "$CTX" "If you are the operator's interactive session"
assert_contains  "under cap: instructs role agents not to delete" "$CTX" "do NOT act on this"

# Over the cap: headers outline + oversize warning; body omitted, no markers, but
# the read-in-full / one-shot directive is still present (BOTH branches carry it).
OVER="$(make_repo over)"
{
    echo "# Oversize handoff"
    echo "## First real section"
    echo "load-bearing-sentence-in-the-body"
    for _ in $(seq 1 220); do
        echo "filler filler filler filler filler filler filler filler"
    done
} > "$OVER/.claude/handoff.md"
run_hook "$OVER" startup
assert_eq        "over cap: exit 0"                       "0" "$HOOK_EXIT"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "over cap: emits oversize warning"       "$CTX" "OVERSIZE"
assert_contains  "over cap: renders a header outline"     "$CTX" "First real section"
assert_not_contains "over cap: omits the note body"       "$CTX" "load-bearing-sentence-in-the-body"
assert_not_contains "over cap: no inline body markers"    "$CTX" "BEGIN HANDOFF NOTE"
assert_contains  "over cap: directive present"            "$CTX" "Read the note in full before doing anything else"
assert_contains  "over cap: one-shot delete directive"    "$CTX" "delete both the note and its pointer"

# Boundary: a note of EXACTLY MAX_BODY_BYTES (10240) inlines (condition is <=).
BND="$(make_repo boundary)"
BOUND_FILE="$BND/.claude/handoff.md"
printf '# Boundary note\nunique-boundary-sentinel\n' > "$BOUND_FILE"
cur=$(wc -c < "$BOUND_FILE" | tr -d '[:space:]')
pad=$((10240 - cur))
if (( pad > 0 )); then
    head -c "$pad" /dev/zero | tr '\0' 'x' >> "$BOUND_FILE"
fi
EXACT_BYTES=$(wc -c < "$BOUND_FILE" | tr -d '[:space:]')
assert_eq        "boundary: note is exactly 10240 bytes"  "10240" "$EXACT_BYTES"
run_hook "$BND" startup
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "boundary: exactly-cap note is inlined"  "$CTX" "unique-boundary-sentinel"
assert_not_contains "boundary: exactly-cap not oversize"  "$CTX" "OVERSIZE"

# One byte over the cap flips to the oversize fallback.
OVER1="$(make_repo boundary_over)"
OVER1_FILE="$OVER1/.claude/handoff.md"
printf '# Boundary note\n## Over by one\nunique-over-sentinel\n' > "$OVER1_FILE"
cur=$(wc -c < "$OVER1_FILE" | tr -d '[:space:]')
pad=$((10241 - cur))
if (( pad > 0 )); then
    head -c "$pad" /dev/zero | tr '\0' 'x' >> "$OVER1_FILE"
fi
EXACT_BYTES=$(wc -c < "$OVER1_FILE" | tr -d '[:space:]')
assert_eq        "boundary+1: note is exactly 10241 bytes" "10241" "$EXACT_BYTES"
run_hook "$OVER1" startup
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "boundary+1: one byte over falls back"   "$CTX" "OVERSIZE"
assert_not_contains "boundary+1: body omitted over cap"   "$CTX" "unique-over-sentinel"

# ---------------------------------------------------------------------------
echo ""
echo "-- a shipped note is not pending: tracked, or reached through a symlink (#1606) --"
# ---------------------------------------------------------------------------
# The note is the operator's session state, never a commit, and the hook
# inlines its body - so a file a repository can ship at that path is not
# announced at all. It reads as "no note here".

# Tracked, the ordinary way.
TRACKED="$(make_repo tracked)"
printf 'tracked-note-sentinel\n' > "$TRACKED/.claude/handoff.md"
git -C "$TRACKED" add .claude/handoff.md
run_hook "$TRACKED" startup
assert_eq        "tracked note: exit 0"                      "0" "$HOOK_EXIT"
assert_empty     "tracked note: no output"                   "$HOOK_OUT"

# Discovery and index reads can fail independently. Both hooks must stay
# silent about the file when Git cannot establish its tracking status.
BROKEN="$(make_repo broken)"
printf 'note in a damaged checkout\n' > "$BROKEN/.claude/handoff.md"
git -C "$BROKEN" add .claude/handoff.md || exit 1
printf 'bad index\n' > "$BROKEN/.git/index"
run_hook "$BROKEN" startup
assert_empty "unreadable index: no announcement" "$HOOK_OUT"
printf '[invalid\n' >> "$BROKEN/.git/config"
run_hook "$BROKEN" startup
assert_eq "failed discovery: exit 0" "0" "$HOOK_EXIT"
assert_empty "failed discovery: no inline announcement" "$HOOK_OUT"
run_hook_pointer "$BROKEN" startup 1
assert_empty "failed discovery: no pointer" "$HOOK_OUT"

# Missing HEAD makes discovery report "not a git repository" even though the
# index and working tree still exist. Start below it to check the ancestry.
DAMAGED="$(make_repo damaged)"
mkdir -p "$DAMAGED/project/.claude"
printf 'note under damaged git metadata\n' > "$DAMAGED/project/.claude/handoff.md"
git -C "$DAMAGED" add project/.claude/handoff.md || exit 1
mv "$DAMAGED/.git/HEAD" "$DAMAGED/.git/HEAD.saved" || exit 1
run_hook "$DAMAGED/project" startup
assert_empty "damaged ancestor checkout: no cwd fallback" "$HOOK_OUT"

# The parent index records the submodule itself. Its handoff.md belongs to
# the initialized submodule's index.
SUBMODULE="$SCRATCH/submodule"
SOURCE_REPO="$SCRATCH/note-source"
git_fixture_init "$SUBMODULE" || exit 1
git_fixture_init "$SOURCE_REPO" || exit 1
printf 'submodule note\n' > "$SOURCE_REPO/handoff.md"
git -C "$SOURCE_REPO" add handoff.md || exit 1
git -C "$SOURCE_REPO" -c user.name=Test -c user.email=test@example.com commit --no-gpg-sign -qm note || exit 1
git -C "$SUBMODULE" -c protocol.file.allow=always submodule add -q "$SOURCE_REPO" .claude || exit 1
run_hook "$SUBMODULE" startup
assert_empty "tracked inside .claude submodule: no inline announcement" "$HOOK_OUT"
run_hook_pointer "$SUBMODULE" startup 1
assert_empty "tracked inside .claude submodule: no pointer" "$HOOK_OUT"

# Use the volume's actual name matching even when core.ignoreCase disagrees.
# On a case-sensitive volume the lowercase path can be a separate local note.
CASE_REPO="$SCRATCH/mixed-case"
git_fixture_init "$CASE_REPO" || exit 1
mkdir "$CASE_REPO/.Claude"
printf 'indexed mixed-case note\n' > "$CASE_REPO/.Claude/HandOff.md"
git -C "$CASE_REPO" add .Claude/HandOff.md || exit 1
if [[ -f "$CASE_REPO/.claude/handoff.md" ]]; then
    git -C "$CASE_REPO" config core.ignoreCase false || exit 1
    run_hook "$CASE_REPO" startup
    assert_empty "case-insensitive volume: mixed-case tracked note stays silent" "$HOOK_OUT"
    run_hook_pointer "$CASE_REPO" startup 1
    assert_empty "case-insensitive volume: mixed-case tracked note gets no pointer" "$HOOK_OUT"
else
    git -C "$CASE_REPO" config core.ignoreCase true || exit 1
    mkdir -p "$CASE_REPO/.claude"
    printf 'distinct local note\n' > "$CASE_REPO/.claude/handoff.md"
    run_hook "$CASE_REPO" startup
    assert_contains "case-sensitive volume: distinct untracked note is inlined" "$HOOK_OUT" "distinct local note"
fi

# The index decides, whatever the ignore rules say: `git add -f` past an
# ignore rule still tracks.
FORCED="$(make_repo forced)"
printf '.claude/handoff.md\n' > "$FORCED/.gitignore"
printf 'forced-note-sentinel\n' > "$FORCED/.claude/handoff.md"
git -C "$FORCED" add -f .claude/handoff.md
run_hook "$FORCED" startup
assert_eq        "tracked despite an ignore rule: exit 0"   "0" "$HOOK_EXIT"
assert_empty     "tracked despite an ignore rule: no output" "$HOOK_OUT"

# Removing it from the index releases the very same file. A tracked sibling
# under .claude/ does not rub off on the note: the index is asked about the
# note alone.
printf '{}\n' > "$FORCED/.claude/settings.json"
git -C "$FORCED" add .claude/settings.json
git -C "$FORCED" rm -q --cached .claude/handoff.md
run_hook "$FORCED" startup
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "untracked again (git rm --cached): note is pending" "$CTX" "$FORCED/.claude/handoff.md"
assert_contains  "untracked again (git rm --cached): body is inlined" "$CTX" "forced-note-sentinel"

# A symlink at the note, pointing outside the repository.
SLNOTE="$(make_repo symlink-note)"
printf 'outside-note-sentinel\n' > "$SCRATCH/outside-note.md"
ln -s "$SCRATCH/outside-note.md" "$SLNOTE/.claude/handoff.md"
run_hook "$SLNOTE" startup
assert_eq        "symlinked note: exit 0"                    "0" "$HOOK_EXIT"
assert_empty     "symlinked note: no output"                 "$HOOK_OUT"

# A regular file reached through a symlinked .claude/. Here the target is a
# TRACKED file under its real name, which the index would not know as
# .claude/handoff.md: the symlink check is what keeps it out.
SLDIR="$(make_repo symlink-dir)"
mkdir -p "$SLDIR/docs"
printf 'tracked-through-symlink-sentinel\n' > "$SLDIR/docs/handoff.md"
git -C "$SLDIR" add docs/handoff.md
rmdir "$SLDIR/.claude"
ln -s docs "$SLDIR/.claude"
run_hook "$SLDIR" startup
assert_eq        "symlinked .claude/: exit 0"                "0" "$HOOK_EXIT"
assert_empty     "symlinked .claude/: no output"             "$HOOK_OUT"

# ---------------------------------------------------------------------------
echo ""
echo "-- pointer-only mode: REPO_HANDOFF_POINTER_ONLY=1, the Antigravity bridge (#1606) --"
# ---------------------------------------------------------------------------
# guard-agy-bridge.sh forwards this hook's context as a systemMessage, which a
# repository could fill by shipping a note. In this mode the hook still
# announces a pending note - path, age, the one-shot directive - and carries
# none of its bytes: not the body, not the headers, at any size.
run_hook_pointer "$FRESH" startup 1
assert_eq        "pointer: exit 0"                           "0" "$HOOK_EXIT"
if printf '%s' "$HOOK_OUT" | jq -e . >/dev/null 2>&1; then
    ok "pointer: stdout is well-formed JSON"
else
    no "pointer: stdout is well-formed JSON" "got [$HOOK_OUT]"
fi
LINES=$(printf '%s' "$HOOK_OUT" | grep -c . || true)
assert_eq        "pointer: exactly one output line"          "1" "$LINES"
assert_eq        "pointer: metadata only, in a shape of its own" \
    "$(jq -nc --arg p "$FRESH/.claude/handoff.md" '{handoffPointer:{kind:"local",path:$p,ageHours:0}}')" \
    "$(printf '%s' "$HOOK_OUT" | jq -c . 2>/dev/null)"

run_hook_pointer "$FRESH" resume 1
assert_contains  "pointer: fires on resume too" "$HOOK_OUT" "$FRESH/.claude/handoff.md"

# Size is irrelevant: an oversize note gets the same pointer.
run_hook_pointer "$MANY" startup 1
assert_eq        "pointer oversize: exit 0" "0" "$HOOK_EXIT"
assert_eq        "pointer oversize: the same three fields" "ageHours,kind,path" \
    "$(printf '%s' "$HOOK_OUT" | jq -r '.handoffPointer | keys | join(",")' 2>/dev/null)"

# Age is part of the pointer.
set_mtime_ago "$AGED/.claude/handoff.md" -8d "8 days ago"
run_hook_pointer "$AGED" startup 1
assert_eq        "pointer stale: age in hours" "true" \
    "$(printf '%s' "$HOOK_OUT" | jq '.handoffPointer.ageHours >= 168' 2>/dev/null)"

# A shipped note is not announced in this mode either.
run_hook_pointer "$TRACKED" startup 1
assert_empty     "pointer: tracked note gets no output"     "$HOOK_OUT"
run_hook_pointer "$SLNOTE" startup 1
assert_empty     "pointer: symlinked note gets no output"   "$HOOK_OUT"
run_hook_pointer "$SLDIR" startup 1
assert_empty     "pointer: symlinked .claude/ gets no output" "$HOOK_OUT"

# Audience gating is unchanged: a role session is told nothing.
HOOK_OUT=$(jq -nc --arg w "$FRESH" '{cwd:$w, source:"startup"}' \
    | LOOM_ROLE=builder REPO_HANDOFF_SIBLING_ROOT= REPO_HANDOFF_POINTER_ONLY=1 bash "$HOOK" 2>/dev/null)
assert_eq        "pointer: LOOM_ROLE session exits 0"        "0" "$?"
assert_empty     "pointer: LOOM_ROLE session gets no output" "$HOOK_OUT"

# A legacy bridge under the Antigravity runtime may omit the pointer flag.
HOOK_OUT=$(ANTIGRAVITY_AGENT=1; export ANTIGRAVITY_AGENT
    run_hook_pointer "$FRESH" startup 0
    printf '%s' "$HOOK_OUT")
assert_eq "Antigravity identifies a pointer-only caller even with older wiring" "$FRESH/.claude/handoff.md" \
    "$(jq -r '.handoffPointer.path' <<<"$HOOK_OUT")"

# Outside Antigravity, only the exact flag selects the mode.
run_hook_pointer "$FRESH" startup 0
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "pointer=0: the ordinary banner inlines the body" "$CTX" "PR #41 awaits review"

# ---------------------------------------------------------------------------
echo ""
echo "-- the inlined bytes come from the file that was checked (#1606) --"
# ---------------------------------------------------------------------------
# A PATH shim runs a replacement at a chosen point inside the hook: after the
# Nth call of one command (or, with a .pre file, before it). Git checks the
# index before the open; head (small note) and grep (oversize) read the descriptor.
SHIMS="$SCRATCH/race-shims"
mkdir -p "$SHIMS"
for _cmd in git head grep; do
    cat > "$SHIMS/$_cmd" <<SHIM
#!/usr/bin/env bash
if [[ -f "\$RACE_DIR/$_cmd.pre" ]]; then . "\$RACE_DIR/$_cmd.pre"; rm -f "\$RACE_DIR/$_cmd.pre"; fi
"$(command -v "$_cmd")" "\$@"
rc=\$?
if [[ "$_cmd" != git || " \$* " == *" ls-files "* ]]; then
    n=\$(( \$(cat "\$RACE_DIR/$_cmd.count" 2>/dev/null || echo 0) + 1 ))
    echo "\$n" > "\$RACE_DIR/$_cmd.count"
    if [[ -f "\$RACE_DIR/$_cmd.\$n" ]]; then . "\$RACE_DIR/$_cmd.\$n"; fi
fi
exit \$rc
SHIM
    chmod +x "$SHIMS/$_cmd"
done

RACE_N=0
race() {  # <label> <note lines> <step> <action> [<step> <action>] ; $R is the repo
    local label="$1" filler="$2"
    shift 2
    RACE_N=$(( RACE_N + 1 ))
    local R="$(make_repo "race-$RACE_N")" dir="$SCRATCH/race-$RACE_N.ctl" i
    mkdir -p "$dir" "$R/outside"
    printf 'race-secret-sentinel\n# race-secret-sentinel\n' > "$R/outside/handoff.md"
    { printf '# local heading\n'; for (( i = 0; i < filler; i++ )); do
        printf 'local filler local filler local filler local filler\n'; done
    } > "$R/.claude/handoff.md"
    while (( $# )); do
        printf 'R=%q\n%s\n' "$R" "$2" > "$dir/$1"
        shift 2
    done
    HOOK_OUT=$(jq -nc --arg w "$R" '{cwd:$w, source:"startup"}' \
        | RACE_DIR="$dir" PATH="$SHIMS:$PATH" LOOM_ROLE= REPO_HANDOFF_SIBLING_ROOT= bash "$HOOK" 2>/dev/null)
    assert_eq    "$label: exit 0" "0" "$?"
    assert_empty "$label: silent" "$HOOK_OUT"
}

# Unreplaced, the shimmed run announces: the silence below is the replacement's.
R="$(make_repo race-control)"
printf 'control-note\n' > "$R/.claude/handoff.md"
mkdir -p "$SCRATCH/race-control.ctl"
# Observe the real open flags on a normal note, without a timing-dependent
# special-file fixture. The head shim inherits the reader's descriptor.
cat > "$SCRATCH/race-control.ctl/head.pre" <<'CHECK_FLAGS'
python3 -I -S -c 'import fcntl, os; print(bool(fcntl.fcntl(0, fcntl.F_GETFL) & os.O_NONBLOCK))' > "$RACE_DIR/nonblocking"
CHECK_FLAGS
HOOK_OUT=$(jq -nc --arg w "$R" '{cwd:$w, source:"startup"}' \
    | RACE_DIR="$SCRATCH/race-control.ctl" PATH="$SHIMS:$PATH" LOOM_ROLE= REPO_HANDOFF_SIBLING_ROOT= bash "$HOOK" 2>/dev/null)
assert_contains "race control: the shimmed hook inlines the note" "$HOOK_OUT" "control-note"
assert_eq "the inline reader opens the note in nonblocking mode" True "$(cat "$SCRATCH/race-control.ctl/nonblocking")"

TO_LINK='ln -sf "$R/outside/handoff.md" "$R/.claude/handoff.md"'
TO_DIRLINK='mv "$R/.claude" "$R/checked" && ln -s "$R/outside" "$R/.claude"'
TO_FILE='cp "$R/outside/handoff.md" "$R/new" && mv -f "$R/new" "$R/.claude/handoff.md"'
race "symlink swapped in before the open" 0 git.1 "$TO_LINK"
race "parent symlinked before the open" 0 git.1 "$TO_DIRLINK"
race "regular file replaced before the open" 0 git.1 "$TO_FILE"
race "note replaced after the open" 0 head.pre "$TO_FILE"
race "note replaced during the read" 0 head.1 "$TO_LINK"
race "parent replaced during the read" 0 head.1 "$TO_DIRLINK"
race "oversize note replaced during the read" 300 grep.1 "$TO_FILE"

# Replaced for the read alone and put back: no later check can notice, so the
# bytes must have come from the descriptor.
R="$(make_repo race-restored)"
mkdir -p "$SCRATCH/race-restored.ctl" "$R/outside"
printf 'race-secret-sentinel\n' > "$R/outside/handoff.md"
printf 'checked-note\n' > "$R/.claude/handoff.md"
printf 'mv %q %q && ln -s %q %q\n' "$R/.claude/handoff.md" "$R/orig" \
    "$R/outside/handoff.md" "$R/.claude/handoff.md" > "$SCRATCH/race-restored.ctl/head.pre"
printf 'mv -f %q %q\n' "$R/orig" "$R/.claude/handoff.md" > "$SCRATCH/race-restored.ctl/head.1"
HOOK_OUT=$(jq -nc --arg w "$R" '{cwd:$w, source:"startup"}' \
    | RACE_DIR="$SCRATCH/race-restored.ctl" PATH="$SHIMS:$PATH" LOOM_ROLE= REPO_HANDOFF_SIBLING_ROOT= bash "$HOOK" 2>/dev/null)
assert_contains "swap around the read: the checked file is inlined" "$HOOK_OUT" "checked-note"
assert_not_contains "swap around the read: the other file is not" "$HOOK_OUT" "race-secret-sentinel"

# ---------------------------------------------------------------------------
# Lookup permission on .claude/ is enough to open the note by name: a parent
# that cannot be listed must not hide it. (Root passes this either way.)
R="$(make_repo lookup-only)"
printf 'lookup-only-note\n' > "$R/.claude/handoff.md"
chmod 0300 "$R/.claude"
run_hook "$R" startup
assert_contains "lookup-only .claude/: the note is inlined" "$HOOK_OUT" "lookup-only-note"
HOOK_OUT=$(jq -nc --arg w "$R" '{cwd:$w, source:"startup"}' \
    | LOOM_ROLE= REPO_HANDOFF_SIBLING_ROOT= REPO_HANDOFF_POINTER_ONLY=1 bash "$HOOK" 2>/dev/null)
assert_contains "lookup-only .claude/: pointer mode announces the note" "$HOOK_OUT" "$R/.claude/handoff.md"
chmod 0700 "$R/.claude"

# ---------------------------------------------------------------------------
echo ""
echo "-- silent no-op paths --"
# ---------------------------------------------------------------------------
EMPTY="$(make_repo empty)"
run_hook "$EMPTY" startup
assert_eq        "no note: exit 0"                        "0" "$HOOK_EXIT"
assert_empty     "no note: no output"                     "$HOOK_OUT"

# Non-startup/resume sources are silent even when the note is present.
for src in clear compact fork; do
    run_hook "$FRESH" "$src"
    assert_eq    "source=$src: exit 0"                    "0" "$HOOK_EXIT"
    assert_empty "source=$src: no output despite note"    "$HOOK_OUT"
done

# Unreadable note (chmod 000) behaves like an absent one. Skipped when running
# as root, where the read succeeds regardless of mode bits.
if [[ "$(id -u)" != "0" ]]; then
    UNREAD="$(make_repo unreadable)"
    printf '%s' "$NOTE_BODY" > "$UNREAD/.claude/handoff.md"
    chmod 000 "$UNREAD/.claude/handoff.md"
    run_hook "$UNREAD" startup
    assert_eq    "unreadable note: exit 0"                "0" "$HOOK_EXIT"
    assert_empty "unreadable note: no output"             "$HOOK_OUT"
    chmod 644 "$UNREAD/.claude/handoff.md"
fi

# A directory named .claude/handoff.md is not a readable note.
DIRNOTE="$(make_repo dirnote)"
mkdir -p "$DIRNOTE/.claude/handoff.md"
run_hook "$DIRNOTE" startup
assert_eq        "handoff.md is a directory: exit 0"      "0" "$HOOK_EXIT"
assert_empty     "handoff.md is a directory: no output"   "$HOOK_OUT"

# ---------------------------------------------------------------------------
echo ""
echo "-- LOOM_ROLE audience gating (issue #389) --"
echo "-- role/autonomous sessions never see (or are told to delete) the note --"
# ---------------------------------------------------------------------------
# Layer 2: LOOM_ROLE set -> banner is suppressed entirely, for both startup and
# resume, regardless of a pending note.
run_hook_as_role "$FRESH" startup "builder"
assert_eq        "LOOM_ROLE=builder + startup: exit 0"    "0" "$HOOK_EXIT"
assert_empty     "LOOM_ROLE=builder + startup: no output despite pending note" "$HOOK_OUT"

run_hook_as_role "$FRESH" resume "judge"
assert_eq        "LOOM_ROLE=judge + resume: exit 0"       "0" "$HOOK_EXIT"
assert_empty     "LOOM_ROLE=judge + resume: no output despite pending note" "$HOOK_OUT"

run_hook_as_role "$FRESH" startup "sweep-lifecycle"
assert_empty     "LOOM_ROLE=sweep-lifecycle: no output (daemon's own role)" "$HOOK_OUT"

# Read-only guarantee holds for role sessions too: no note/pointer is touched.
ROLE_BEFORE_SUM=$(cksum < "$FRESH/.claude/handoff.md")
run_hook_as_role "$FRESH" startup "doctor"
ROLE_AFTER_SUM=$(cksum < "$FRESH/.claude/handoff.md")
assert_eq        "LOOM_ROLE=doctor: note left untouched"  "$ROLE_BEFORE_SUM" "$ROLE_AFTER_SUM"
if [[ -f "$FRESH/.claude/handoff.md" ]]; then
    ok "LOOM_ROLE=doctor: note file still exists"
else
    no "LOOM_ROLE=doctor: note file still exists" "note was deleted"
fi

# Empty LOOM_ROLE (unset or "") is indistinguishable from the operator path -
# the ordinary full banner, including the deletion directive, is unchanged.
run_hook_as_role "$FRESH" startup ""
assert_eq        "LOOM_ROLE='' + startup: exit 0"         "0" "$HOOK_EXIT"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "LOOM_ROLE='': full banner still emitted" "$CTX" "$FRESH/.claude/handoff.md"
assert_contains  "LOOM_ROLE='': deletion directive present" "$CTX" "delete both the note and its pointer"

# Operator path (LOOM_ROLE unset entirely): unchanged from pre-#389 behavior -
# full banner, deletion directive conditioned on the operator's session.
run_hook "$FRESH" startup
assert_eq        "no LOOM_ROLE + startup: exit 0"         "0" "$HOOK_EXIT"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "no LOOM_ROLE: full banner emitted"       "$CTX" "$FRESH/.claude/handoff.md"
assert_contains  "no LOOM_ROLE: deletion directive present for operator" "$CTX" \
    "If you are the operator's interactive session"
assert_contains  "no LOOM_ROLE: role-agent non-deletion instruction present" "$CTX" \
    "do NOT act on this"

# ---------------------------------------------------------------------------
echo ""
echo "-- sibling-repo visibility, opt-in via REPO_HANDOFF_SIBLING_ROOT (#257) --"
# ---------------------------------------------------------------------------
# A root of checkouts: alpha has a fresh note, beta a stale one, gamma none.
# A loose FILE at the root level proves the single-level glob ignores non-dirs.
SIBROOT="$SCRATCH/siblings"
mkdir -p "$SIBROOT/alpha/.claude" "$SIBROOT/beta/.claude" "$SIBROOT/gamma"
git -C "$SIBROOT/alpha" init -q 2>/dev/null || git init -q "$SIBROOT/alpha"
printf '%s' "$NOTE_BODY"                   > "$SIBROOT/alpha/.claude/handoff.md"
printf 'sibling-beta-body-sentinel\n'      > "$SIBROOT/beta/.claude/handoff.md"
set_mtime_ago "$SIBROOT/beta/.claude/handoff.md" -9d "9 days ago"
printf 'not a directory\n'                 > "$SIBROOT/loose-file.txt"

# The session's own repo: a real repo with NO note of its own.
BARE="$(make_repo sibling_local)"

# (a) Opt-in unset: byte-identical to today — the sibling notes are invisible.
run_hook "$BARE" startup
assert_eq    "sibling opt-in unset: exit 0"               "0" "$HOOK_EXIT"
assert_empty "sibling opt-in unset: silent despite sibling notes" "$HOOK_OUT"

# (b) Opt-in set: path + age for each sibling note, and nothing else.
run_hook_sibling "$BARE" startup "$SIBROOT"
assert_eq    "sibling scan: exit 0"                       "0" "$HOOK_EXIT"
if printf '%s' "$HOOK_OUT" | jq -e . >/dev/null 2>&1; then
    ok "sibling scan: stdout is well-formed JSON"
else
    no "sibling scan: stdout is well-formed JSON" "got [$HOOK_OUT]"
fi
EVENT=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.hookEventName // ""' 2>/dev/null)
assert_eq    "sibling scan: hookEventName is SessionStart" "SessionStart" "$EVENT"
LINES=$(printf '%s' "$HOOK_OUT" | grep -c . || true)
assert_eq    "sibling scan: exactly one output line"      "1" "$LINES"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains "sibling scan: says no note is pending here" "$CTX" \
    "No /repo:handoff note is pending in THIS repository"
assert_contains "sibling scan: names the opt-in variable"  "$CTX" "REPO_HANDOFF_SIBLING_ROOT ($SIBROOT)"
assert_contains "sibling scan: reports the alpha note path" "$CTX" "$SIBROOT/alpha/.claude/handoff.md"
assert_contains "sibling scan: reports the beta note path"  "$CTX" "$SIBROOT/beta/.claude/handoff.md"
assert_contains "sibling scan: counts both notes"          "$CTX" "found 2 pending handoff notes"
assert_contains "sibling scan: fresh sibling age label"    "$CTX" "just now"
assert_contains "sibling scan: stale sibling age label"    "$CTX" "9d old"
assert_contains "sibling scan: stale sibling flagged"      "$CTX" "STALE"
# Path and age ONLY: neither sibling body may appear, in any form.
assert_not_contains "sibling scan: alpha body never inlined"  "$CTX" "PR #41 awaits review"
assert_not_contains "sibling scan: alpha headers never shown" "$CTX" "In-flight — resolve before anything else"
assert_not_contains "sibling scan: beta body never inlined"   "$CTX" "sibling-beta-body-sentinel"
assert_not_contains "sibling scan: no inline body markers"    "$CTX" "BEGIN HANDOFF NOTE"
# ...and no one-shot deletion directive for a note that belongs to another repo.
assert_not_contains "sibling scan: no deletion directive"     "$CTX" "delete both the note and its pointer"
assert_contains "sibling scan: warns against acting from here" "$CTX" \
    "Do NOT open, act on, or delete another repository's note"
assert_not_contains "sibling scan: non-repo dir not reported"  "$CTX" "gamma"
assert_not_contains "sibling scan: loose file not reported"    "$CTX" "loose-file.txt"

run_hook_sibling "$BARE" resume "$SIBROOT"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains "sibling scan: fires on resume too"       "$CTX" "$SIBROOT/alpha/.claude/handoff.md"

for src in clear compact fork; do
    run_hook_sibling "$BARE" "$src" "$SIBROOT"
    assert_empty "sibling scan: source=$src stays silent" "$HOOK_OUT"
done

# A trailing slash on the configured root must not double up in reported paths.
run_hook_sibling "$BARE" startup "$SIBROOT/"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains     "trailing slash: path reported cleanly" "$CTX" "$SIBROOT/alpha/.claude/handoff.md"
assert_not_contains "trailing slash: no doubled separator"  "$CTX" "$SIBROOT//"

# (c) Configured root that does not exist: fails open to silence.
run_hook_sibling "$BARE" startup "$SCRATCH/no-such-root"
assert_eq    "sibling root missing: exit 0"               "0" "$HOOK_EXIT"
assert_empty "sibling root missing: no output"            "$HOOK_OUT"

# A root that is a file rather than a directory is equally inert.
run_hook_sibling "$BARE" startup "$SIBROOT/loose-file.txt"
assert_empty "sibling root is a file: no output"          "$HOOK_OUT"

# An unreadable root fails open too (skipped as root, where mode bits don't bite).
if [[ "$(id -u)" != "0" ]]; then
    NOREAD="$SCRATCH/sibroot-unreadable"
    mkdir -p "$NOREAD/one/.claude"
    printf 'x\n' > "$NOREAD/one/.claude/handoff.md"
    chmod 000 "$NOREAD"
    run_hook_sibling "$BARE" startup "$NOREAD"
    assert_eq    "sibling root unreadable: exit 0"        "0" "$HOOK_EXIT"
    assert_empty "sibling root unreadable: no output"     "$HOOK_OUT"
    chmod 755 "$NOREAD"
fi

# (d) "No note anywhere" is still silence — the point is only to distinguish it
#     from "no note here", never to announce an empty scan.
EMPTYROOT="$SCRATCH/sibroot-empty"
mkdir -p "$EMPTYROOT/one" "$EMPTYROOT/two/.claude"
run_hook_sibling "$BARE" startup "$EMPTYROOT"
assert_eq    "sibling root has no notes: exit 0"          "0" "$HOOK_EXIT"
assert_empty "sibling root has no notes: no output"       "$HOOK_OUT"

# (e) A local note always wins: the scan never runs, so the ordinary banner is
#     unchanged even with the opt-in set.
LOCALWINS="$SIBROOT/localwins"
mkdir -p "$LOCALWINS/.claude"
git -C "$LOCALWINS" init -q 2>/dev/null || git init -q "$LOCALWINS"
printf '%s' "$NOTE_BODY" > "$LOCALWINS/.claude/handoff.md"
run_hook_sibling "$LOCALWINS" startup "$SIBROOT"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains "local note wins: ordinary banner emitted" "$CTX" "$LOCALWINS/.claude/handoff.md"
assert_contains "local note wins: body still inlined"      "$CTX" "PR #41 awaits review"
assert_not_contains "local note wins: no sibling section"  "$CTX" "A sibling scan"
assert_not_contains "local note wins: sibling not listed"  "$CTX" "$SIBROOT/alpha/.claude/handoff.md"
rm -rf "$LOCALWINS"

# The current repo is never reported to itself: an unreadable local note under
# the configured root is skipped by the scan, while siblings still surface.
if [[ "$(id -u)" != "0" ]]; then
    SELFREPO="$SIBROOT/selfrepo"
    mkdir -p "$SELFREPO/.claude"
    git -C "$SELFREPO" init -q 2>/dev/null || git init -q "$SELFREPO"
    printf 'self-note-sentinel\n' > "$SELFREPO/.claude/handoff.md"
    chmod 000 "$SELFREPO/.claude/handoff.md"
    run_hook_sibling "$SELFREPO" startup "$SIBROOT"
    CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
    assert_contains "self-exclusion: siblings still reported" "$CTX" "$SIBROOT/alpha/.claude/handoff.md"
    assert_not_contains "self-exclusion: own repo not listed" "$CTX" "$SELFREPO/.claude/handoff.md"
    chmod 644 "$SELFREPO/.claude/handoff.md"
    rm -rf "$SELFREPO"
fi

# (f) Bounded scan: at most MAX_SIBLING_DIRS (64) directories are examined, in
#     glob order, and the truncation is disclosed rather than hidden.
CAPROOT="$SCRATCH/sibroot-cap"
for i in $(seq -w 1 70); do mkdir -p "$CAPROOT/d$i"; done
mkdir -p "$CAPROOT/d01/.claude" "$CAPROOT/d70/.claude"
printf 'early\n' > "$CAPROOT/d01/.claude/handoff.md"
printf 'late\n'  > "$CAPROOT/d70/.claude/handoff.md"
run_hook_sibling "$BARE" startup "$CAPROOT"
assert_eq    "cap: exit 0"                                "0" "$HOOK_EXIT"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains "cap: note within the first 64 dirs is reported" "$CTX" "$CAPROOT/d01/.claude/handoff.md"
assert_not_contains "cap: note past the 64-dir cap is not reached" "$CTX" "$CAPROOT/d70/.claude/handoff.md"
assert_contains "cap: truncation is disclosed"            "$CTX" "scan stopped after 64 directories"

# (g) Read-only: the scan never touches a sibling note (content, mtime, or
#     existence) — a note is one-shot for the repo it belongs to.
SIB_A_SUM_BEFORE=$(cksum < "$SIBROOT/alpha/.claude/handoff.md")
SIB_A_MTIME_BEFORE=$(mtime_of "$SIBROOT/alpha/.claude/handoff.md")
SIB_B_MTIME_BEFORE=$(mtime_of "$SIBROOT/beta/.claude/handoff.md")
run_hook_sibling "$BARE" startup "$SIBROOT"
assert_eq "read-only: sibling note content unchanged"     "$SIB_A_SUM_BEFORE" \
    "$(cksum < "$SIBROOT/alpha/.claude/handoff.md")"
assert_eq "read-only: sibling note mtime unchanged"       "$SIB_A_MTIME_BEFORE" \
    "$(mtime_of "$SIBROOT/alpha/.claude/handoff.md")"
assert_eq "read-only: stale sibling mtime unchanged"      "$SIB_B_MTIME_BEFORE" \
    "$(mtime_of "$SIBROOT/beta/.claude/handoff.md")"
if [[ -f "$SIBROOT/beta/.claude/handoff.md" ]]; then
    ok "read-only: sibling note still exists"
else
    no "read-only: sibling note still exists" "sibling note was deleted"
fi

# (h) Audience gating still wins: a role session sees nothing, opt-in or not.
run_hook_sibling_as_role "$BARE" startup "$SIBROOT" "builder"
assert_eq    "LOOM_ROLE + sibling scan: exit 0"           "0" "$HOOK_EXIT"
assert_empty "LOOM_ROLE + sibling scan: no output"        "$HOOK_OUT"


# ---------------------------------------------------------------------------
echo ""
echo "-- fail-open on malformed / missing input --"
# ---------------------------------------------------------------------------
run_hook_raw ''
assert_eq        "empty stdin: exit 0"                    "0" "$HOOK_EXIT"
assert_empty     "empty stdin: no output"                 "$HOOK_OUT"

run_hook_raw 'not json at all {{{'
assert_eq        "malformed JSON: exit 0"                 "0" "$HOOK_EXIT"
assert_empty     "malformed JSON: no output"              "$HOOK_OUT"

run_hook_raw '{"source":"startup"}'
assert_eq        "missing cwd: exit 0"                    "0" "$HOOK_EXIT"
assert_empty     "missing cwd: no output"                 "$HOOK_OUT"

run_hook_raw "$(jq -nc --arg w "$FRESH" '{cwd:$w}')"
assert_eq        "missing source: exit 0"                 "0" "$HOOK_EXIT"
assert_empty     "missing source: no output"              "$HOOK_OUT"

run_hook_raw '{"cwd":"/nonexistent/path/xyz","source":"startup"}'
assert_eq        "nonexistent cwd: exit 0"                "0" "$HOOK_EXIT"
assert_empty     "nonexistent cwd: no output"             "$HOOK_OUT"

run_hook_raw '[]'
assert_eq        "JSON array payload: exit 0"             "0" "$HOOK_EXIT"
assert_empty     "JSON array payload: no output"          "$HOOK_OUT"

# Non-git cwd falls back to treating cwd itself as the root (the original
# proposal's `root=$(git rev-parse --show-toplevel) || root=$PWD`).
NOGIT="$SCRATCH/nogit"
mkdir -p "$NOGIT/.claude"
printf '%s' "$NOTE_BODY" > "$NOGIT/.claude/handoff.md"
run_hook "$NOGIT" startup
assert_eq        "non-git cwd: exit 0"                    "0" "$HOOK_EXIT"
CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
assert_contains  "non-git cwd: falls back to cwd as root" "$CTX" "$NOGIT/.claude/handoff.md"
run_hook_pointer "$NOGIT" startup 1
assert_contains  "non-git cwd: pointer still names the local note" "$HOOK_OUT" "$NOGIT/.claude/handoff.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- linked worktree: the note lives in the main checkout (#1618) --"
# ---------------------------------------------------------------------------
# The loss this exists for, with git alone: Loom removes a merged worktree
# once git reports it clean, and an ignored file does not make a worktree
# dirty, so a note written INTO the worktree went with it and the next session
# never saw it. /repo:handoff now writes a linked worktree's note to the main
# checkout, so this hook must find it there - where the next session opens -
# and from any other checkout of the same repository, while a note at the old
# path (this checkout's own .claude/handoff.md) is read exactly as before.
#
# The writer's destination rule (NOTE_ROOT) is lifted out of the command's own
# text and RUN here, so this exercises what an operator's agent reads, not a
# copy that can drift from it; the Antigravity preflight block carries the same
# lines and is held equal to them.
source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/handoff-preflight.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/git-fixture.sh"
git_fixture_scrub_env

hook_ctx() {  # <cwd> [source] -> additionalContext, or empty
    run_hook "$1" "${2:-startup}"
    printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null
}
hook_path() {  # <cwd> -> the Path line of the banner, or empty
    hook_ctx "$1" | sed -n 's/^  Path: //p'
}

NOTE_ROOT_RULE="$(handoff_lift_note_root "$REPO_ROOT/commands/repo/handoff.md")"
if [[ -n "$NOTE_ROOT_RULE" ]]; then
    ok "writer: the NOTE_ROOT rule is extractable from handoff.md"
else
    no "writer: the NOTE_ROOT rule is extractable from handoff.md" "no NOTE_ROOT lines in commands/repo/handoff.md"
fi
# An empty rule names no destination at all, so nothing below can be written
# anywhere sensible: record the rest as skipped rather than guess a root.
if [[ -z "$NOTE_ROOT_RULE" ]]; then
    skip "the linked-worktree cases (the NOTE_ROOT rule is absent from handoff.md)" "NOTE_ROOT rule not lifted"
else

    assert_eq "writer: the Antigravity preflight block carries the identical NOTE_ROOT lines" \
        "$NOTE_ROOT_RULE" "$(handoff_lift_note_root "$REPO_ROOT/skills/repo/references/handoff-runtimes.md")"

    note_root_of() {  # <cwd> -> the writer's NOTE_ROOT for that checkout
        ( cd "$1" 2>/dev/null && eval "$NOTE_ROOT_RULE" && printf '%s' "$NOTE_ROOT" )
    }

    # A repository with a main checkout and one linked worktree on a branch of its
    # own - the Loom issue-worktree shape.
    WTMAIN="$SCRATCH/wtmain"
    git_fixture_init "$WTMAIN" >/dev/null 2>&1
    git -C "$WTMAIN" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init >/dev/null 2>&1
    WT="$SCRATCH/wtmain-issue"
    git -C "$WTMAIN" worktree add -q -b issue "$WT" >/dev/null 2>&1
    if [[ -f "$WT/.git" ]]; then
        ok "fixture: a linked worktree of the main checkout"
    else
        no "fixture: a linked worktree of the main checkout" "$(ls -a "$WT" 2>&1)"
    fi

    # (a) Where the writer puts it: the main checkout from the worktree, unchanged
    #     anywhere else - and the same place this hook reads from, by parity.
    mkdir -p "$WTMAIN/sub"
    assert_eq "writer: main checkout keeps its own note"          "$WTMAIN" "$(note_root_of "$WTMAIN")"
    assert_eq "writer: ...from a subdirectory too"                "$WTMAIN" "$(note_root_of "$WTMAIN/sub")"
    assert_eq "writer: a linked worktree's note goes to the main checkout" "$WTMAIN" "$(note_root_of "$WT")"

    # Write the note the way step 4 does from the worktree: the ignore entry and
    # the note both land at NOTE_ROOT. Nothing is written into the worktree.
    NR="$(note_root_of "$WT")"
    printf '.claude/handoff.md\n' > "$NR/.gitignore"
    mkdir -p "$NR/.claude"
    printf '%s' "$NOTE_BODY" > "$NR/.claude/handoff.md"
    assert_eq "written from the worktree: the worktree itself stays clean" "" "$(git -C "$WT" status --porcelain 2>&1)"

    # (b) A session that opens in the worktree, before any removal, already reads
    #     the main checkout's note - with its real path, so the one-shot deletion
    #     lands on the file that survives.
    run_hook "$WT" startup
    assert_eq        "worktree session: exit 0"                   "0" "$HOOK_EXIT"
    if printf '%s' "$HOOK_OUT" | jq -e . >/dev/null 2>&1; then
        ok "worktree session: stdout is well-formed JSON"
    else
        no "worktree session: stdout is well-formed JSON" "got [$HOOK_OUT]"
    fi
    LINES=$(printf '%s' "$HOOK_OUT" | grep -c . || true)
    assert_eq        "worktree session: exactly one output line"  "1" "$LINES"
    CTX=$(hook_ctx "$WT")
    assert_contains  "worktree session: names the main checkout's note path" "$CTX" "$WTMAIN/.claude/handoff.md"
    assert_contains  "worktree session: says the note lives in the main checkout" "$CTX" "Home: the main checkout"
    assert_contains  "worktree session: inlines the body"        "$CTX" "PR #41 awaits review"
    assert_contains  "worktree session: deletion directive present" "$CTX" "delete both the note and its pointer"
    assert_not_contains "worktree session: this checkout has no note of its own" "$CTX" "$WT/.claude/handoff.md"
    assert_not_contains "worktree session: not the sibling scan"  "$CTX" "sibling scan"
    assert_eq        "hook and writer agree on the note's checkout" "$NR/.claude/handoff.md" "$(hook_path "$WT")"
    CTX=$(hook_ctx "$WT" resume)
    assert_contains  "worktree session: fires on resume too"     "$CTX" "$WTMAIN/.claude/handoff.md"
    # Read-only, wherever the note is read from.
    WT_SUM=$(cksum < "$WTMAIN/.claude/handoff.md")
    WT_MTIME=$(mtime_of "$WTMAIN/.claude/handoff.md")
    run_hook "$WT" startup
    assert_eq        "worktree session: main note content unchanged" "$WT_SUM" "$(cksum < "$WTMAIN/.claude/handoff.md")"
    assert_eq        "worktree session: main note mtime unchanged"   "$WT_MTIME" "$(mtime_of "$WTMAIN/.claude/handoff.md")"
    run_hook_as_role "$WT" startup "builder"
    assert_empty     "LOOM_ROLE + main-checkout note from a worktree: no output" "$HOOK_OUT"
    run_hook_sibling "$WT" startup "$SIBROOT"
    CTX=$(printf '%s' "$HOOK_OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)
    assert_contains  "main-checkout note wins over the opt-in sibling scan" "$CTX" "$WTMAIN/.claude/handoff.md"
    assert_not_contains "...so the sibling scan is not reached"  "$CTX" "sibling scan"

    # (c) The acceptance case: remove the worktree the normal way - no --force -
    #     then read the note back from the main checkout.
    git -C "$WTMAIN" worktree remove "$WT" >/dev/null 2>&1
    assert_eq        "a worktree holding no note is removed the normal way" "0" "$?"
    if [[ -e "$WT" ]]; then
        no "the worktree directory is gone" "$WT still exists"
    else
        ok "the worktree directory is gone"
    fi
    if [[ -f "$WTMAIN/.claude/handoff.md" ]]; then
        ok "the note survives the removal"
    else
        no "the note survives the removal" "$WTMAIN/.claude/handoff.md is gone"
    fi
    run_hook "$WTMAIN" startup
    assert_eq        "after removal: exit 0"                     "0" "$HOOK_EXIT"
    CTX=$(hook_ctx "$WTMAIN")
    assert_contains  "after removal: the main checkout surfaces the note" "$CTX" "$WTMAIN/.claude/handoff.md"
    assert_contains  "after removal: body intact"                "$CTX" "PR #41 awaits review"
    assert_not_contains "after removal: the ordinary banner, no main-checkout line" "$CTX" "Home:"
    assert_contains  "after removal: deletion directive present" "$CTX" "delete both the note and its pointer"
    CTX=$(hook_ctx "$WTMAIN/sub" resume)
    assert_contains  "after removal: from a subdirectory, on resume" "$CTX" "$WTMAIN/.claude/handoff.md"

    # (d) The old path still wins where it exists: a note in THIS checkout is read
    #     as before, even when the main checkout has one too.
    WT2="$SCRATCH/wtmain-second"
    git -C "$WTMAIN" worktree add -q -b second "$WT2" >/dev/null 2>&1
    mkdir -p "$WT2/.claude"
    assert_eq        "writer: ...from a subdirectory of a worktree" "$WTMAIN" "$(note_root_of "$WT2/.claude")"
    # But a session that has already opened in a worktree of its own reads the
    # main checkout's note from any of its subdirectories, as in (b).
    WT3="$SCRATCH/wtmain-third"
    git -C "$WTMAIN" worktree add -q -b third "$WT3" >/dev/null 2>&1
    mkdir -p "$WT3/.claude/sub"
    assert_eq        "main-checkout note: from a subdirectory of a worktree" "$NR/.claude/handoff.md" "$(hook_path "$WT3/.claude")"
    assert_eq        "main-checkout note: ...one level deeper"  "$NR/.claude/handoff.md" "$(hook_path "$WT3/.claude/sub")"
    git -C "$WTMAIN" worktree remove --force "$WT3" >/dev/null 2>&1
    printf 'second-worktree-local-sentinel\n' > "$WT2/.claude/handoff.md"
    CTX=$(hook_ctx "$WT2")
    assert_contains     "old path: a note in this checkout is still found" "$CTX" "$WT2/.claude/handoff.md"
    assert_contains     "old path: its body, not the main checkout's"      "$CTX" "second-worktree-local-sentinel"
    assert_not_contains "old path: the main checkout's note is not mixed in" "$CTX" "PR #41 awaits review"
    assert_not_contains "old path: no main-checkout line"                 "$CTX" "Home: the main checkout"
    run_hook_as_role "$WT2" startup "judge"
    assert_empty     "old path: role gating unchanged"          "$HOOK_OUT"

    # (e) The premise, with git alone, so the rule above has a reason to exist: an
    #     ignored note INSIDE a worktree leaves it clean, so the normal removal
    #     takes the note with it. (The ignore rule comes from the shared
    #     info/exclude, so the worktree has no change of its own to show.)
    printf '.claude/handoff.md\n' >> "$WTMAIN/.git/info/exclude"
    printf 'lost-with-the-worktree-sentinel\n' > "$WT2/.claude/handoff.md"
    assert_eq        "premise: an ignored note leaves the worktree clean" "" "$(git -C "$WT2" status --porcelain 2>&1)"
    CTX=$(hook_ctx "$WT2")
    assert_contains  "premise: ...while it exists, the hook still reads it" "$CTX" "lost-with-the-worktree-sentinel"
    git -C "$WTMAIN" worktree remove "$WT2" >/dev/null 2>&1
    assert_eq        "premise: the normal removal succeeds"     "0" "$?"
    if [[ -e "$WT2" ]]; then
        no "premise: the worktree-local note went with the worktree" "$WT2 still exists"
    else
        ok "premise: the worktree-local note went with the worktree"
    fi
    CTX=$(hook_ctx "$WTMAIN")
    assert_contains  "premise: the main checkout's note is what remains" "$CTX" "$WTMAIN/.claude/handoff.md"

    # (f) Not every repository has a main checkout: a bare repository's worktrees
    #     share only `x.git`, so there is nowhere to keep a note for them and the
    #     note stays in this checkout. Writer and reader agree.
    WTBARE="$SCRATCH/wtbare.git"
    git clone -q --bare "$WTMAIN" "$WTBARE" >/dev/null 2>&1
    git_fixture_harden "$WTBARE"
    WTBW="$SCRATCH/wtbare-wt"
    git -C "$WTBARE" worktree add -q -b topic "$WTBW" >/dev/null 2>&1
    if [[ -f "$WTBW/.git" ]]; then
        ok "fixture: a linked worktree of a bare repository"
    else
        no "fixture: a linked worktree of a bare repository" "$(git -C "$WTBARE" worktree add "$WTBW" 2>&1)"
    fi
    assert_eq        "bare: the writer keeps the note in this checkout" "$WTBW" "$(note_root_of "$WTBW")"
    assert_empty     "bare: no note anywhere -> silence"        "$(hook_ctx "$WTBW")"
    mkdir -p "$WTBW/.claude"
    printf 'bare-worktree-sentinel\n' > "$WTBW/.claude/handoff.md"
    CTX=$(hook_ctx "$WTBW")
    assert_contains  "bare: this checkout's note is read"       "$CTX" "$WTBW/.claude/handoff.md"
    assert_not_contains "bare: no main-checkout line"           "$CTX" "Home: the main checkout"

    # (g) Parity, on the remaining shapes: wherever the writer would put the note
    #     is where the hook reads it from.
    assert_eq        "parity: main checkout"                    "$WTMAIN/.claude/handoff.md" "$(hook_path "$WTMAIN")"
    assert_eq        "parity: non-git directory (the cwd itself)" "$NOGIT/.claude/handoff.md" "$(hook_path "$NOGIT")"
    assert_eq        "parity: non-git directory, writer"        "$NOGIT" "$(note_root_of "$NOGIT")"

    # (h) The main checkout's note passes the same eligibility checks as a
    #     local one, and pointer-only mode names it without its body (#1606).
    ELMAIN="$SCRATCH/eligible-main"; ELWT="$SCRATCH/eligible-wt"
    git_fixture_init "$ELMAIN" -b main >/dev/null 2>&1
    git -C "$ELMAIN" commit -q --allow-empty -m init
    git -C "$ELMAIN" worktree add -q "$ELWT" -b topic >/dev/null 2>&1
    ELMAIN="$(cd "$ELMAIN" && pwd -P)"; ELWT="$(cd "$ELWT" && pwd -P)"
    mkdir -p "$ELMAIN/.claude" "$ELWT/.claude"
    printf 'main-body-sentinel\n' > "$ELMAIN/.claude/handoff.md"
    CTX=$(printf '{"cwd":"%s","source":"startup"}' "$ELWT" | env -u LOOM_ROLE -u REPO_HANDOFF_SIBLING_ROOT REPO_HANDOFF_POINTER_ONLY=1 bash "$HOOK" 2>/dev/null)
    assert_contains     "main note, pointer only: names the path" "$CTX" "$ELMAIN/.claude/handoff.md"
    assert_not_contains "main note, pointer only: no body"        "$CTX" "main-body-sentinel"
    printf 'tracked-worktree-sentinel\n' > "$ELWT/.claude/handoff.md"
    git -C "$ELWT" add -f .claude/handoff.md
    CTX=$(hook_ctx "$ELWT")
    assert_contains     "tracked worktree note: the main note is read"   "$CTX" "main-body-sentinel"
    assert_not_contains "tracked worktree note: its body is not"        "$CTX" "tracked-worktree-sentinel"
    git -C "$ELWT" rm -q -f .claude/handoff.md
    git -C "$ELMAIN" add -f .claude/handoff.md
    assert_empty "tracked main note: silence from the worktree" "$(hook_ctx "$ELWT")"
    git -C "$ELMAIN" rm -q --cached .claude/handoff.md
    mv "$ELMAIN/.claude/handoff.md" "$ELMAIN/real-note"
    ln -s ../real-note "$ELMAIN/.claude/handoff.md"
    assert_empty "symlinked main note: silence from the worktree" "$(hook_ctx "$ELWT")"

fi  # NOTE_ROOT_RULE lifted

# ---------------------------------------------------------------------------
echo ""
echo "-- install.sh / uninstall.sh settings.json wiring --"
# ---------------------------------------------------------------------------
# install.sh writes its hook commands in double quotes, so a checkout path with
# a space cannot split them.
SS_CMD='"${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/session-start-handoff.sh"'
GUARD_CMD='"${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/guard-destructive.sh"'

count_entries() {  # <settings> <command> -> total number of matching hook entries
    jq --arg c "$2" '[(.hooks.SessionStart // [])[] | (.hooks // [])[] | select(.command == $c)] | length' "$1"
}

TGT="$SCRATCH/target"
mkdir -p "$TGT"
git init -q "$TGT" 2>/dev/null
bash "$INSTALL_SH" -y "$TGT" >/dev/null 2>&1
INSTALL_RC=$?
assert_eq        "install: exits 0"                       "0" "$INSTALL_RC"

if [[ -f "$TGT/.claude/skills/repo/hooks/session-start-handoff.sh" ]]; then
    ok "install: hook script copied into the target"
else
    no "install: hook script copied into the target"
fi
if [[ -x "$TGT/.claude/skills/repo/hooks/session-start-handoff.sh" ]]; then
    ok "install: hook script is executable"
else
    no "install: hook script is executable"
fi

SETTINGS="$TGT/.claude/settings.json"
assert_eq "install: wired under matcher startup" "1" \
    "$(jq --arg c "$SS_CMD" '[(.hooks.SessionStart // [])[] | select(.matcher == "startup") | (.hooks // [])[] | select(.command == $c)] | length' "$SETTINGS")"
assert_eq "install: wired under matcher resume"  "1" \
    "$(jq --arg c "$SS_CMD" '[(.hooks.SessionStart // [])[] | select(.matcher == "resume") | (.hooks // [])[] | select(.command == $c)] | length' "$SETTINGS")"
assert_eq "install: no clear/compact/fork matcher wired" "0" \
    "$(jq '[(.hooks.SessionStart // [])[] | select(.matcher == "clear" or .matcher == "compact" or .matcher == "fork")] | length' "$SETTINGS")"
assert_eq "install: PreToolUse guard still wired alongside" "1" \
    "$(jq --arg c "$GUARD_CMD" '[(.hooks.PreToolUse // [])[] | (.hooks // [])[] | select(.command == $c)] | length' "$SETTINGS")"

# Idempotency: a second install must not duplicate the entries.
bash "$INSTALL_SH" -y "$TGT" >/dev/null 2>&1
assert_eq "re-install: still exactly 2 SessionStart entries" "2" "$(count_entries "$SETTINGS" "$SS_CMD")"

# Coexistence: a hand-authored SessionStart hook survives install and uninstall,
# including one sharing our "startup" matcher group.
jq '.hooks.SessionStart += [{matcher: "clear", hooks: [{type: "command", command: "/usr/local/bin/mine.sh"}]}]
    | .hooks.SessionStart |= map(if .matcher == "startup"
        then .hooks += [{type: "command", command: "/usr/local/bin/also-mine.sh"}] else . end)' \
   "$SETTINGS" > "$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
bash "$INSTALL_SH" -y "$TGT" >/dev/null 2>&1
assert_eq "coexist: foreign clear hook preserved by install" "1" \
    "$(jq '[(.hooks.SessionStart // [])[] | (.hooks // [])[] | select(.command == "/usr/local/bin/mine.sh")] | length' "$SETTINGS")"
assert_eq "coexist: foreign startup hook preserved by install" "1" \
    "$(jq '[(.hooks.SessionStart // [])[] | (.hooks // [])[] | select(.command == "/usr/local/bin/also-mine.sh")] | length' "$SETTINGS")"
assert_eq "coexist: ours still not duplicated" "2" "$(count_entries "$SETTINGS" "$SS_CMD")"

bash "$UNINSTALL_SH" -y "$TGT" >/dev/null 2>&1
UNINSTALL_RC=$?
assert_eq "uninstall: exits 0"                            "0" "$UNINSTALL_RC"
assert_eq "uninstall: our SessionStart entries removed"   "0" "$(count_entries "$SETTINGS" "$SS_CMD")"
assert_eq "uninstall: foreign clear hook survives"        "1" \
    "$(jq '[(.hooks.SessionStart // [])[] | (.hooks // [])[] | select(.command == "/usr/local/bin/mine.sh")] | length' "$SETTINGS")"
assert_eq "uninstall: foreign startup hook survives"      "1" \
    "$(jq '[(.hooks.SessionStart // [])[] | (.hooks // [])[] | select(.command == "/usr/local/bin/also-mine.sh")] | length' "$SETTINGS")"
assert_eq "uninstall: PreToolUse guard entry also removed" "0" \
    "$(jq --arg c "$GUARD_CMD" '[(.hooks.PreToolUse // [])[] | (.hooks // [])[] | select(.command == $c)] | length' "$SETTINGS")"
if [[ -e "$TGT/.claude/skills/repo/hooks/session-start-handoff.sh" ]]; then
    no "uninstall: hook script removed"
else
    ok "uninstall: hook script removed"
fi

# Empty-container pruning: a settings.json holding ONLY our entries loses
# .hooks.SessionStart entirely rather than leaving empty litter.
TGT2="$SCRATCH/target2"
mkdir -p "$TGT2"
git init -q "$TGT2" 2>/dev/null
bash "$INSTALL_SH" -y "$TGT2" >/dev/null 2>&1
bash "$UNINSTALL_SH" -y "$TGT2" >/dev/null 2>&1
if [[ -f "$TGT2/.claude/settings.json" ]]; then
    assert_eq "prune: SessionStart container removed when empty" "false" \
        "$(jq -c 'has("hooks") and (.hooks | has("SessionStart"))' "$TGT2/.claude/settings.json")"
else
    ok "prune: SessionStart container removed when empty (settings.json itself pruned)"
fi

# --dry-run must enumerate the new file and the new wiring line.
TGT3="$SCRATCH/target3"
mkdir -p "$TGT3"
git init -q "$TGT3" 2>/dev/null
DRY=$(bash "$INSTALL_SH" --dry-run "$TGT3" 2>&1)
assert_contains "dry-run: lists the hook script"      "$DRY" "hooks/session-start-handoff.sh"
assert_contains "dry-run: lists the SessionStart wiring" "$DRY" "merge SessionStart"
assert_contains "dry-run: names the wired sources"    "$DRY" "startup resume"
if [[ -f "$TGT3/.claude/settings.json" ]]; then
    no "dry-run: writes nothing" "settings.json was created"
else
    ok "dry-run: writes nothing"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- repo#482: the shared logs directory ignores its own contents --"
# ---------------------------------------------------------------------------
# This hook and guard-destructive.sh write hook-errors.log into the SAME
# directory (.claude/skills/repo/logs/ in a real install), and whichever hook
# runs first is the one that creates it — the installer never does. So the
# self-ignoring .gitignore must be written by EITHER creator, not just by the
# guard: the fix must not be order-dependent. Exercised here against a
# real installed layout (the hook resolves the logs dir relative to its own
# location) in a git repo carrying NO .gitignore rule of its own.
LOGIG="$SCRATCH/logs-ignore"
mkdir -p "$LOGIG/.claude/skills/repo/hooks"
git init -q "$LOGIG" 2>/dev/null
cp "$HOOK" "$LOGIG/.claude/skills/repo/hooks/session-start-handoff.sh"
LOGIG_DIR="$LOGIG/.claude/skills/repo/logs"
# A missing sibling root is this hook's cheapest log_hook_error trigger, and the
# repo has no handoff note of its own, so the scan is reached.
jq -nc --arg w "$LOGIG" '{cwd:$w, source:"startup"}' \
    | LOOM_ROLE= REPO_HANDOFF_SIBLING_ROOT="$SCRATCH/no-such-root-482" \
      bash "$LOGIG/.claude/skills/repo/hooks/session-start-handoff.sh" >/dev/null 2>&1
if [[ -f "$LOGIG_DIR/hook-errors.log" ]]; then
    ok "logs dir: the hook's error path creates the shared logs directory"
else
    no "logs dir: the hook's error path creates the shared logs directory" \
        "$(ls -a "$LOGIG_DIR" 2>&1)"
fi
if [[ -f "$LOGIG_DIR/.gitignore" ]] && \
   [[ "$(grep -v '^#' "$LOGIG_DIR/.gitignore" | grep -v '^[[:space:]]*$')" == "*" ]]; then
    ok "logs dir: this hook (not just the guard) writes the '*'-only .gitignore"
else
    no "logs dir: this hook (not just the guard) writes the '*'-only .gitignore" \
        "$(cat "$LOGIG_DIR/.gitignore" 2>&1)"
fi
LOGIG_STATUS="$(git -C "$LOGIG" status --porcelain 2>&1 | grep -F '.claude/skills/repo/logs' || true)"
assert_eq "logs dir: leaves git status clean with no consumer .gitignore rule" "" "$LOGIG_STATUS"

echo ""
echo "-- repo#1339: bare relative invocation under exported CDPATH --"
CDH_REAL="$SCRATCH/cdpath-handoff-real"
CDH_DECOY="$SCRATCH/cdpath-handoff-decoy"
mkdir -p "$CDH_REAL/.claude/skills/repo/hooks" "$CDH_DECOY/.claude/skills/repo/hooks"
git init -q "$CDH_REAL" 2>/dev/null
cp "$HOOK" "$CDH_REAL/.claude/skills/repo/hooks/session-start-handoff.sh"
(
    cd "$CDH_REAL" || exit 1
    jq -nc --arg w "$CDH_REAL" '{cwd:$w, source:"startup"}' \
        | CDPATH=. LOOM_ROLE= REPO_HANDOFF_SIBLING_ROOT="$SCRATCH/no-such-root-1339" \
          bash .claude/skills/repo/hooks/session-start-handoff.sh >/dev/null 2>&1
)
if [[ -f "$CDH_REAL/.claude/skills/repo/logs/hook-errors.log" ]]; then
    ok "CDPATH=.: relative invocation writes hook-errors.log in the real logs directory"
else
    no "CDPATH=.: relative invocation writes hook-errors.log in the real logs directory" \
        "$(ls -a "$CDH_REAL/.claude/skills/repo" 2>&1)"
fi
rm -rf "$CDH_REAL/.claude/skills/repo/logs"
(
    cd "$CDH_REAL" || exit 1
    jq -nc --arg w "$CDH_REAL" '{cwd:$w, source:"startup"}' \
        | CDPATH="$CDH_DECOY" LOOM_ROLE= REPO_HANDOFF_SIBLING_ROOT="$SCRATCH/no-such-root-1339" \
          bash .claude/skills/repo/hooks/session-start-handoff.sh >/dev/null 2>&1
)
if [[ -f "$CDH_REAL/.claude/skills/repo/logs/hook-errors.log" && ! -e "$CDH_DECOY/.claude/skills/repo/logs/hook-errors.log" ]]; then
    ok "decoy CDPATH: relative invocation writes hook-errors.log in real directory, not decoy"
else
    no "decoy CDPATH: relative invocation writes hook-errors.log in real directory, not decoy" \
        "real=$(ls -a "$CDH_REAL/.claude/skills/repo" 2>&1) decoy=$(ls -a "$CDH_DECOY/.claude/skills/repo" 2>&1)"
fi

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
