#!/usr/bin/env bash
# Test suite for /repo:handoff's step-0 reader preflight (repo#493).
#
# Usage: ./commands/repo/tests/test-handoff-preflight.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-followups-scrub-step.sh: pure bash,
# no test framework, PASS/FAIL/SKIP/TOTAL counters and a summary block.
# `pnpm test` delegates to this file via hooks/repo/tests/run.sh.
#
# WHY THIS FILE EXISTS (repo#493): /repo:handoff writes .claude/handoff.md; a
# SEPARATE artifact reads it — hooks/repo/session-start-handoff.sh, which
# install.sh copies to .claude/skills/repo/hooks/ and wires into
# .claude/settings.json. Until #493 handoff.md merely ASSERTED the reader
# existed ("installed by Repo Skills") and never checked. Where it did not,
# the note was written, the restart block printed, and the next session never
# told — a silent loss at the exact moment the operator has stopped watching,
# because they quit the CLI on this command's own instructions.
#
# The step is prose, so the ways it can silently rot are the ways prose rots:
#
#   - The preflight gets moved after followups or reset, turning a gate into a
#     postmortem. Filing and pruning are the expensive, partly-irreversible
#     stages; learning the note has no reader must happen BEFORE them, which
#     is why it is step 0 and not step 3.5.
#   - The script-existence check gets dropped as redundant with the wiring
#     check. It is the opposite of redundant. Where a consumer TRACKS
#     .claude/settings.json while GITIGNORING .claude/skills/, the wiring
#     propagates through git pull to every clone and the script it points at
#     travels with none of them: the repo reads as correctly configured to
#     anyone inspecting settings.json by eye, while Claude Code invokes a
#     missing command on every launch. A fresh clone of such a consumer
#     starts there before drifting at all. rjwalters/loom has exactly this
#     shape. How common the split is across consumers is NOT established, and
#     it needs to occur only once to lose a handoff -- do not restate it as a
#     frequency claim; #494 softened exactly that wording in handoff.md and
#     repo#499 caught this copy still carrying it.
#   - The two checks get collapsed into one "hook is broken" message. They
#     have different repairs; a merged message sends the operator to the
#     wrong one.
#   - The jq predicate drifts from install.sh's merge_settings_sessionstart_hook,
#     so writer and installer disagree on what "wired" means. Case 5 no longer
#     takes this on trust: it EXTRACTS both jq programs and compares them, the
#     one assertion the first revision of this file was missing (repo#494
#     review). Pinning the function name, install path and matcher list -- all
#     of which case 10 still does -- did not catch a predicate-shape change.
#   - The coexistence predicate gets dropped. merge_settings_sessionstart_hook
#     has TWO predicates: the idempotency test, and an early return that DEFERS
#     when a differently-pathed session-start-handoff.sh is already wired. A
#     preflight checking only the first FALSE-BLOCKS that repo -- it reports no
#     reader, sends the operator to install.sh, and install.sh defers again, so
#     the operator loops while a reader was present all along. That branch has
#     existed since the hook's first commit (#34).
#   - A partial wiring (startup but not resume) gets treated as acceptable.
#     install.sh treats it as incomplete and completes it; so must this.
#   - --force loses its obligation to tell the truth in the restart block,
#     leaving an operator with a note they believe will be announced.
#   - The preflight knows one wiring shape. `install.sh --link` wires
#     SessionStart as the channel's fail-closed dispatcher (hooks/dispatch.sh,
#     repo#880) — a command naming neither the installed script nor its path —
#     so 2a and 2b were both false on a HEALTHY linked install, and step 0
#     stopped before the note was written and sent the operator to a copy
#     reinstall, which switches a linked consumer to copy mode rather than
#     repairing it (repo#1417). The linked branch is 1b (which mode), 2L (the
#     wiring) and 3L (the payload); section 11 runs them as published against
#     linked settings and holds 2L's three defs equal to the installer's own
#     predicates — the same enforced-parity rule case 5 applies to 2a and 2b.
#
# WHERE THE RATIONALE LIVES (repo#499): step 0 had grown to 163 of
# handoff.md's 339 lines -- 48% of a command that install.sh copies into
# every consumer repo, so the prose was context paid on every /repo:handoff
# everywhere. #499 compressed it to a checklist plus a repair table and moved
# the justification HERE: this file is read when someone changes the step,
# which is exactly when the reasoning is needed, and it is not installed into
# consumers. handoff.md keeps the operative sentence of every rule -- the part
# an executor acts on -- and points here for the rest.
#
# That split is load-bearing in one direction. The assertions below pin
# handoff.md's behavioural sentences, because those guard the branches; they
# also pin the moved rationale in THIS header (via SELF_HEADER), so a
# compression that drops an explanation from both files still fails. What is
# deliberately unpinned is only the surrounding exposition. Moving a rule's
# behavioural sentence OUT of handoff.md silently unguards it -- keep each
# rule's operative sentence in the command, and only the "why" here.
#
# The contract under test:
#   1  handoff.md still exists, is user-invocable, and documents --force
#   2  a preflight step exists, is numbered 0, and precedes followups (1)
#      and reset (2)
#   3  it checks the script's existence AND executability
#   4  it checks the settings.json wiring for BOTH startup and resume, and
#      names a partial wiring a failure
#  4b  step 0 still points a reader at this file's header
#  4c  ...and the header block it points at still exists and still states
#      the split's contract (repo#503: the reverse direction of 4b)
#  4d  ...and it names an absolute spelling of our command a failure too:
#      the installer rewrites it instead of counting it as wired, and 2a
#      fails on it so the operator is sent there (repo#971)
#   5  it cross-references install.sh's merge_settings_sessionstart_hook AND
#      the jq programs in the two files are literally equal after
#      normalization -- enforced, not asserted in prose
#  5b  the coexistence branch is handled: a foreign-pathed hook is a
#      satisfied reader, not a blocking failure
#   6  it records WHY the script check cannot be replaced by the wiring check
#      (tracked settings.json + gitignored skills dir)
#   7  failures are reported per-half with distinct repairs, and the two
#      cases install.sh CANNOT repair (a missing foreign 2b script; a
#      malformed settings.json) are not sent to it
#  7b  the converse and the remainder (repo#498): the one case install.sh CAN
#      repair but the table sent to a by-hand fix (an ABSENT settings.json) is
#      routed to it, the jq-WRITE-failure terminal state is named, and the
#      stale-script repair row -- which had no check behind it -- is out of
#      the "Failing check" table
#   8  step 5 uses the note delivered in step 4, including under --force
#   9  the gitignore check and the REPO_HANDOFF_SIBLING_ROOT advisory are
#      present, and the advisory does not block
#  9c  the Antigravity branch gets the same check 4: its step-0 block prints
#      the ignore verdict and only the reader check decides the exit status,
#      because install.sh writes no such rule (repo#1602)
#  10  the artifacts handoff.md depends on still exist and still say what it
#      relies on (the hook, its two matchers, install.sh's wiring function)
#  11  a linked consumer is recognised from its receipt, 2L accepts only the
#      recorded channel's SessionStart dispatcher (or a foreign handoff hook,
#      per event, by the installer's matcher rule), the three defs equal the
#      installer's, and 3L tests the payload without running it (repo#1417)

set -uo pipefail

REPO_ROOT="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

HANDOFF="$REPO_ROOT/commands/repo/handoff.md"
RUNTIMES="$REPO_ROOT/skills/repo/references/handoff-runtimes.md"
HOOK="$REPO_ROOT/hooks/repo/session-start-handoff.sh"
INSTALL="$REPO_ROOT/install.sh"

echo "=== /repo:handoff step-0 reader preflight (repo#493) ==="
echo

# ---------------------------------------------------------------------------
# 1. The command still exists and advertises the new flag
# ---------------------------------------------------------------------------
echo "-- 1. command surface --"
if [[ ! -f "$HANDOFF" ]]; then
    no "handoff.md exists" "not found at $HANDOFF"
    echo; echo "Passed: $PASS"; echo "Failed: $FAIL"; exit 1
fi
ok "handoff.md exists"
BODY="$(cat "$HANDOFF")"

assert_contains "handoff.md is user-invocable" "$BODY" "user-invocable: true"
assert_contains "usage documents --force" "$BODY" "/repo:handoff --force"

# ---------------------------------------------------------------------------
# 2. Ordering: preflight is step 0, ahead of followups and reset
# ---------------------------------------------------------------------------
echo
echo "-- 2. ordering is load-bearing --"
assert_matches "a step 0 preflight heading exists" "$BODY" '^### 0\. Preflight'

line_of() {  # <ere> -> first matching line number, or empty
    grep -nE -- "$1" "$HANDOFF" 2>/dev/null | head -1 | cut -d: -f1
}
L_PRE="$(line_of '^### 0\. Preflight')"
L_FOLLOW="$(line_of '^### 1\. File follow-ups')"
L_RESET="$(line_of '^### 2\. Reset to baseline')"
L_NOTE="$(line_of '^### 4\. Write the handoff note')"

if [[ -n "$L_PRE" && -n "$L_FOLLOW" && "$L_PRE" -lt "$L_FOLLOW" ]]; then
    ok "preflight precedes followups (step 1)"
else
    no "preflight precedes followups (step 1)" "preflight@${L_PRE:-none} followups@${L_FOLLOW:-none}"
fi
if [[ -n "$L_PRE" && -n "$L_RESET" && "$L_PRE" -lt "$L_RESET" ]]; then
    ok "preflight precedes reset (step 2)"
else
    no "preflight precedes reset (step 2)" "preflight@${L_PRE:-none} reset@${L_RESET:-none}"
fi
if [[ -n "$L_PRE" && -n "$L_NOTE" && "$L_PRE" -lt "$L_NOTE" ]]; then
    ok "preflight precedes writing the note (step 4)"
else
    no "preflight precedes writing the note (step 4)" "preflight@${L_PRE:-none} note@${L_NOTE:-none}"
fi

# Everything below is scoped to the step-0 section so a stray mention
# elsewhere in the document cannot satisfy these assertions.
PRE_SECTION="$(awk '/^### 0\. Preflight/{f=1} /^### 1\. File follow-ups/{f=0} f' "$HANDOFF")"
# Flattened copy: several pins below match phrases that wrap across lines,
# and grep is line-oriented. Defined here beside PRE_SECTION because `set -u`
# aborts on a forward reference (caught when section 4b was added).
PRE_FLAT="$(printf '%s' "$PRE_SECTION" | tr '\n' ' ' | tr -s ' ')"

if [[ -n "$PRE_SECTION" ]]; then
    ok "step-0 section body is extractable"
else
    no "step-0 section body is extractable" "awk range produced nothing"
fi

# ---------------------------------------------------------------------------
# 3. Half 1 — the script itself
# ---------------------------------------------------------------------------
echo
echo "-- 3. half 1: the hook script --"
assert_contains "names the installed script path" "$PRE_SECTION" \
    ".claude/skills/repo/hooks/session-start-handoff.sh"
assert_matches "checks executability, not mere existence" "$PRE_SECTION" \
    'test -x|-x \.claude/skills'

# ---------------------------------------------------------------------------
# 4. Half 2 — the settings.json wiring, both matchers
# ---------------------------------------------------------------------------
echo
echo "-- 4. half 2: the SessionStart wiring --"
assert_contains "reads .claude/settings.json" "$PRE_SECTION" ".claude/settings.json"
assert_contains "checks hooks.SessionStart" "$PRE_SECTION" "SessionStart"
assert_contains "covers the startup matcher" "$PRE_SECTION" '"startup"'
assert_contains "covers the resume matcher" "$PRE_SECTION" '"resume"'
# NOT a bare '[Pp]artial' word-match — the #501 review named that the weakest
# pin in the file, and it is: the word survives any rewrite that inverts the
# rule around it. Demand the verdict too.
assert_matches "a partial wiring is a failure, not a pass" "$PRE_FLAT" \
    '[Pp]artial\*{0,2} wiring[^.]*is[[:space:]]*\*{0,2}a failure'

# ---------------------------------------------------------------------------
# 4b. The keystone: handoff.md must keep POINTING here
#
# repo#499 moved this step's rationale out of handoff.md and into this header.
# That split has exactly one load-bearing link -- the sentence in step 0 that
# sends a reader here before changing anything. The #501 review found that
# deleting it survived all 20 mutations: the only survivor new to that PR.
# Sever it and this header becomes orphaned prose that the next compression
# deletes as dead weight, taking the rationale with it and silently undoing
# repo#499's premise. Cheap to pin; expensive to lose.
# ---------------------------------------------------------------------------
echo
echo "-- 4b. the pointer that holds the doc/test split together --"
assert_contains "step 0 names this test file" "$PRE_SECTION" \
    "commands/repo/tests/test-handoff-preflight.sh"
assert_matches "step 0 tells the reader to read it BEFORE changing anything" \
    "$PRE_FLAT" 'read it before changing[[:space:]]*anything here'
assert_matches "step 0 says why: the pins are load-bearing" "$PRE_FLAT" \
    'pins[^.]*by mutation-verified[[:space:]]*regex|drops a pin[^.]*reopens the branch'

# ---------------------------------------------------------------------------
# 4c. ...and the block it points AT must still be here (repo#503)
#
# 4b pins the pointer; nothing pinned its target. Keep the pointer and delete
# this header's rationale block and every assertion stayed green, leaving
# handoff.md sending readers to an empty room. Worse, that block carries the
# split's own contract -- which half lives where, and what moving a sentence
# costs -- so a compression that deletes it removes the rule that governs the
# next compression. Pinned against the header ONLY (SELF_HEADER stops at
# `set -uo pipefail`), so the literals below cannot satisfy themselves, and
# flattened because every contract sentence wraps across comment lines.
# ---------------------------------------------------------------------------
echo
echo "-- 4c. the rationale block the pointer names --"
SELF_HEADER="$(sed -n '1,/^set -uo pipefail/p' "${BASH_SOURCE[0]}")"
SELF_FLAT="$(printf '%s' "$SELF_HEADER" | sed 's/^#[[:space:]]*//' | tr '\n' ' ' | tr -s ' ')"
# Anchored to a line start, so the contract list's mention of 4c cannot stand
# in for the block's own heading.
assert_matches "the header still opens a WHERE THE RATIONALE LIVES block" \
    "$SELF_HEADER" '^# WHERE THE RATIONALE LIVES \(repo#499\):'
assert_matches "the block says the justification moved HERE, not elsewhere" \
    "$SELF_FLAT" 'moved the justification HERE'
assert_matches "the block says handoff.md keeps every rule's operative sentence" \
    "$SELF_FLAT" 'handoff\.md keeps the operative sentence of every rule'
assert_matches "the block says moving a behavioural sentence out unguards it" \
    "$SELF_FLAT" "behavioural sentence OUT of handoff\\.md silently unguards it"
assert_matches "the block says operative sentences stay in the command" \
    "$SELF_FLAT" "keep each rule's operative sentence in the command, and only the \"why\" here"

# ---------------------------------------------------------------------------
# 5. The predicates are not re-invented -- and that is ENFORCED, not asserted
#
# The first revision of this file pinned the function name, the install path
# and the matcher list, and called the predicates undriftable. A review
# mutation that changed install.sh's predicate shape left all 35 cases green
# (repo#494). Prose cross-referencing is not enforcement; comparing the
# programs is. Both files carry the two jq programs as literal text, so
# extract and compare them.
# ---------------------------------------------------------------------------
echo
echo "-- 5. no drift from the installer (enforced) --"
assert_contains "cross-references install.sh's wiring function" "$PRE_SECTION" \
    "merge_settings_sessionstart_hook"

# Normalize a jq program to a drift-detecting canonical form: strip comments,
# collapse all whitespace, and neutralize the ONE intended difference -- the
# installer parameterizes the matcher list as $sources (fed from
# SESSIONSTART_SOURCES), while the doc inlines ["startup","resume"].
norm_jq() {  # reads stdin
    sed 's/#.*$//' \
      | tr '\n' ' ' \
      | sed -e 's/\$sources/MATCHERS/g' \
            -e 's/\["startup","resume"\]/MATCHERS/g' \
            -e 's/\[ *"startup" *, *"resume" *\]/MATCHERS/g' \
      | tr -s ' ' \
      | sed "s/'[^']*\$//" \
      | sed -e 's/^ *//' -e 's/ *$//'
}

# The idempotency predicate: the `(.hooks.SessionStart // []) as $ss |` form.
extract_idem() {  # <file>
    awk -v quote="'" '/\(\.hooks\.SessionStart \/\/ \[\]\) as \$ss \|/{f=1}
         f && index($0, quote){exit}
         f{print}' "$1"
}

# The coexistence predicate: the one carrying the test("...") regex.
extract_coex() {  # <file>
    grep -A2 -B2 'test("session-start-handoff' "$1" 2>/dev/null \
      | grep -E '\(\.hooks\.SessionStart|any\(|test\(|\.command'
}

IDEM_DOC="$(extract_idem "$HANDOFF" | norm_jq)"
IDEM_INS="$(extract_idem "$INSTALL" | norm_jq)"
if [[ -z "$IDEM_DOC" || -z "$IDEM_INS" ]]; then
    no "idempotency predicate extractable from both files" \
       "doc=[${IDEM_DOC:0:60}] install=[${IDEM_INS:0:60}]"
else
    ok "idempotency predicate extractable from both files"
    assert_eq "idempotency predicate is identical in handoff.md and install.sh" \
        "$IDEM_INS" "$IDEM_DOC"
fi

COEX_DOC="$(extract_coex "$HANDOFF" | norm_jq)"
COEX_INS="$(extract_coex "$INSTALL" | norm_jq)"
if [[ -z "$COEX_DOC" || -z "$COEX_INS" ]]; then
    no "coexistence predicate extractable from both files" \
       "doc=[${COEX_DOC:0:60}] install=[${COEX_INS:0:60}]"
else
    ok "coexistence predicate extractable from both files"
    assert_eq "coexistence predicate is identical in handoff.md and install.sh" \
        "$COEX_INS" "$COEX_DOC"
fi

# The regex escaping is the easiest thing to get wrong when hand-copying a jq
# program between a markdown fence and a bash single-quoted string.
assert_contains "the doc's coexistence regex is escaped exactly as install.sh's" \
    "$PRE_SECTION" 'test("session-start-handoff\\.sh")'

# ---------------------------------------------------------------------------
# 5b. Coexistence is a satisfied reader, not a blocking failure
# ---------------------------------------------------------------------------
echo
echo "-- 5b. the coexistence branch --"
assert_matches "step 0 knows install.sh has TWO predicates, not one" "$PRE_FLAT" \
    '\*{0,2}[Tt]wo\*{0,2} +predicates'
# Structural, not vocabulary: a rewrite that reverts to blocking on
# coexistence has to change these, whereas the word "defer" can survive
# anywhere in the section and prove nothing (repo#494 review, mutation M3).
assert_contains "both predicates are labelled, so neither can quietly vanish" \
    "$PRE_SECTION" "2a."
assert_contains "the coexistence predicate is labelled 2b" "$PRE_SECTION" "2b."
assert_matches "2b is declared mandatory, not an optional extra" "$PRE_FLAT" \
    '2b is not optional'
# NOT a bare 'satisfied reader' (repo#503): the phrase survives "A 2b match is
# NOT a satisfied reader", which is the false-block regression this section
# exists to stop. Demand the subject and the verdict together.
assert_matches "a foreign-pathed hook is a satisfied reader, not a failure" "$PRE_FLAT" \
    '2b match is a[[:space:]]*\*{0,2}satisfied reader'
assert_matches "the preflight continues past 2b rather than stopping" "$PRE_FLAT" \
    'report the foreign path as \*{0,2}information\*{0,2} and[[:space:]]*continue'
# The repair table is the other place a revert would show: a 2b pass must not
# be reachable as a blocking row.
assert_matches "the repair table scopes the no-wiring row to 2a AND 2b failing" \
    "$PRE_FLAT" '2a and 2b both fail'
assert_matches "records the false-block / operator-loop consequence" "$PRE_SECTION" \
    '[Ff]alse block|loops?\b'
# repo#499 renumbered the "halves" as checks 1-4. Retargeted, not relaxed:
# the #501 review demonstrated that the old single alternation accepted a
# REVERSED rule ("which is always the installed path, never the foreign path
# when 2b matched") because the matched phrase survived the reversal. The
# pair below demands the redirect AND which path it redirects to.
assert_matches "check 3 follows the hook that will actually run" "$PRE_FLAT" \
    '[Cc]heck 3 follows the hook that will actually run'
assert_matches "check 3 names the foreign path as what it redirects to" "$PRE_FLAT" \
    'foreign[[:space:]]*path when 2b matched, not the installed path'

# ---------------------------------------------------------------------------
# 6. The rationale that makes half 1 non-redundant
# ---------------------------------------------------------------------------
echo
echo "-- 6. why settings.json alone is not enough --"
# SELF_HEADER is defined in 4c above (set -u forbids a forward reference).
# NOT 'TRACKS[[:space:]]*$' -- that alternative matched any line merely ENDING
# in the word, which a gutted header still does. Require the actual pairing.
assert_matches "the tracked-settings / gitignored-skills split is recorded" "$SELF_HEADER" \
    'GITIGNORING \.claude/skills'
assert_matches "the split names the tracked side too" "$SELF_HEADER" \
    'TRACKS[[:space:]]*#? *\.claude/settings\.json|\.claude/settings\.json while GITIGNORING'
assert_matches "the split's consequence is recorded, not just the fact" "$SELF_HEADER" \
    'reads as correctly configured|missing command on every launch'
# The frequency claim #494 softened must not creep back (repo#499).
assert_not_contains "no unsupported frequency claim about consumers" \
    "$SELF_HEADER" "consumers commonly TRACK"

# ---------------------------------------------------------------------------
# 7. Distinct repairs per failing half
# ---------------------------------------------------------------------------
echo
echo "-- 7. failure reporting --"
# NOT '[Ss]top|STOP' or a bare "install.sh" (repo#503): the section says
# "stop" and "install.sh" in a dozen places, so both pins survived rewriting
# the rule around them -- "on a blocking failure, continue", or every repair
# cell sent to "By hand". Demand the verdict: what happens on failure, and
# which rows install.sh is the repair FOR.
assert_matches "stops on failure" "$PRE_FLAT" \
    '[Oo]n a blocking failure,[[:space:]]*stop and report which check failed'
assert_matches "repair: re-run install.sh for a missing/non-executable script" "$PRE_FLAT" \
    'not executable \| `install\.sh` re-copies it'
assert_matches "repair: re-run install.sh when neither 2a nor 2b is wired" "$PRE_FLAT" \
    '2a and 2b both fail\) \| `install\.sh` merges it'
assert_matches "repair: 'install.sh' in the table means re-running the installer" "$PRE_FLAT" \
    '`install\.sh` in that table means re-running'
assert_contains "repair: /repo:update-tools for a stale script" "$PRE_SECTION" \
    "/repo:update-tools"
# install.sh copies ONLY to .claude/skills/repo/hooks/ and, on a 2b match,
# defers on the wiring -- so "re-run install.sh" is the WRONG repair when the
# foreign-pathed script 2b found is itself missing. Saying otherwise rebuilds
# the same operator loop one branch deeper (repo#494 follow-up).
assert_matches "a missing foreign (2b) script is not repaired by install.sh alone" \
    "$PRE_FLAT" 'is the wrong repair|[Bb]y hand: fix or delete that entry'
assert_matches "the table carries a row for a missing foreign script" "$PRE_FLAT" \
    '2b matched, but the \*foreign\* script'
# The third early return in merge_settings_sessionstart_hook: invalid JSON.
# jq -e fails identically for "malformed" and "not wired", and install.sh
# refuses to touch a malformed settings file -- so the table must not send the
# operator there for it.
assert_matches "malformed settings.json is separated from 'not wired'" "$PRE_FLAT" \
    'malformed .?\.claude/settings\.json'
assert_matches "install.sh is not offered as the repair for invalid JSON" "$PRE_FLAT" \
    'not valid JSON \| By hand'

# ---------------------------------------------------------------------------
# 7b. The residual states the table used to get wrong (repo#498)
#
# merge_settings_sessionstart_hook has three early returns AND a non-returning
# terminal state. Case 7 above covers two early returns. These are the rest:
#
#   - An ABSENT settings.json. `jq -e .` fails identically for "missing" and
#     "malformed", so a missing file was routed to the malformed row's by-hand
#     repair -- which is false: install.sh runs
#     `[[ -f "$settings" ]] || echo '{}' >"$settings"` BEFORE its invalid-JSON
#     guard, so a missing file is created, wired and scripted in one re-install.
#     Reachable on a fresh clone of any repo that tracks .claude/commands/ via
#     a `!` negation while gitignoring the rest of .claude/.
#   - The jq-WRITE failure: the fourth terminal state does not return early, it
#     warns "Failed to update ... left unchanged" and wires nothing. With 2a and
#     2b both failing, the table sends the operator to install.sh, which fails
#     the same way -- the operator loop of #494, one branch deeper. The table
#     must name it so a still-failing preflight after a repair is legible.
#   - A repair row with no check behind it: "Script present but stale vs.
#     source" sat under a "Failing check" heading, but step 0 only ever runs
#     `test -x` and nothing it runs can produce "stale".
# ---------------------------------------------------------------------------
echo
echo "-- 7b. the residual install.sh terminal states (repo#498) --"

# (1) Absent settings.json is disambiguated from malformed, and routed to
#     install.sh rather than to a by-hand fix.
assert_matches "step 0 probes for an ABSENT settings.json" "$PRE_SECTION" \
    '^test -f \.claude/settings\.json'
L_TESTF="$(grep -nE '^test -f \.claude/settings\.json' "$HANDOFF" | head -1 | cut -d: -f1)"
L_JQDOT="$(grep -nE '^jq -e \. \.claude/settings\.json' "$HANDOFF" | head -1 | cut -d: -f1)"
if [[ -n "$L_TESTF" && -n "$L_JQDOT" && "$L_TESTF" -lt "$L_JQDOT" ]]; then
    ok "the existence probe precedes the malformed-JSON probe"
else
    no "the existence probe precedes the malformed-JSON probe" \
       "test -f@${L_TESTF:-none} jq -e .@${L_JQDOT:-none}"
fi
assert_matches "the table carries a distinct row for a missing settings.json" \
    "$PRE_FLAT" 'No `\.claude/settings\.json` at all \| `install\.sh`'
assert_matches "a missing settings.json is repaired by install.sh, not by hand" \
    "$PRE_FLAT" '[Aa]bsent is fully repaired by'
# The reason it is repairable is an ORDERING fact inside the installer; record
# it, so a future edit cannot re-merge "missing" back into "malformed".
assert_matches "records that install.sh creates {} BEFORE its JSON guard" \
    "$PRE_FLAT" '\*before\* its invalid-JSON guard'

# (2) The jq-write failure branch is named, and not sold as install.sh-repairable.
assert_matches "the jq-write-failure terminal state is named" "$PRE_FLAT" \
    'Failed to update \.claude/settings\.json'
assert_matches "the jq-write-failure state is not sold as self-repairing" \
    "$PRE_FLAT" 'self-diagnosing but not self-repairing'

# (3) Staleness has no probe, so it is not a "Failing check" row.
assert_not_contains "staleness is no longer a 'Failing check' table row" \
    "$PRE_SECTION" "| Script present but stale vs. source |"
assert_matches "staleness is declared unchecked, with the reason" "$PRE_FLAT" \
    'does not check\*{0,2} whether the installed script is'
# Structural, not vocabulary: the /repo:update-tools mention must sit AFTER the
# repair table, not inside it. A row reinstated above would flip this.
L_TABLE_END="$(grep -nE '^\| `\.claude/settings\.json` is not valid JSON' "$HANDOFF" \
    | head -1 | cut -d: -f1)"
L_UPDTOOLS="$(grep -n '/repo:update-tools' "$HANDOFF" | head -1 | cut -d: -f1)"
if [[ -n "$L_TABLE_END" && -n "$L_UPDTOOLS" && "$L_UPDTOOLS" -gt "$L_TABLE_END" ]]; then
    ok "/repo:update-tools sits below the repair table, not in it"
else
    no "/repo:update-tools sits below the repair table, not in it" \
       "table end@${L_TABLE_END:-none} update-tools@${L_UPDTOOLS:-none}"
fi

# ---------------------------------------------------------------------------
# 8. Restart instructions distinguish the new note from any older file.
# ---------------------------------------------------------------------------
echo
echo "-- 8. restart instructions --"
assert_contains "--force is described in step 0" "$PRE_SECTION" '`--force`'
RESTART_SECTION="$(awk '/^### 5\. Emit the restart block/{f=1} /^## Principles/{f=0} f' "$HANDOFF")"
# The decision must precede the first restart example, including in the
# guide an Antigravity or Codex operator can read directly.
RESTART_INTRO="$(awk '/^```/{exit} {print}' <<<"$RESTART_SECTION" | tr '\n' ' ')"
assert_contains "a chat-only handoff ends before any restart block, even under --force" \
    "$RESTART_INTRO" 'If step 4 gave the note only in chat, even under `--force`, end with'
assert_contains "the operator can carry the chat note across sessions" \
    "$RESTART_INTRO" 'Copy the note above before quitting and paste it into your next session.'
assert_contains "the restart block requires a successful write of the new note" \
    "$RESTART_INTRO" 'Only print a restart block after step 4 writes the new note to disk.'
RUNTIME_RESTART_INTRO="$(awk '/^## Restart block /{f=1} f && /^\|/{exit} f' "$RUNTIMES" | tr '\n' ' ')"
assert_contains "the Antigravity and Codex restart rows require the new note on disk" \
    "$RUNTIME_RESTART_INTRO" 'Use these rows only after step 4 writes the new note to disk.'
assert_contains "step 5 handles a saved note after a forced reader failure" "$RESTART_SECTION" \
    'Under `--force` past a failed step-0 preflight'
assert_matches "step 5 says the note will NOT be announced" "$RESTART_SECTION" \
    'NOT be announced|not be announced'
# repo#1618: the note may live in the main checkout while the operator
# relaunches in a worktree, so the manual read names step 4's path rather than
# a relative one. Retargeted, not relaxed: the operator is still told to cat it.
assert_contains "step 5 tells the operator to read it by hand" "$RESTART_SECTION" \
    "read it yourself:  cat <note-path>"
assert_contains "the manual read names step 4's note path" "$RESTART_SECTION" \
    "# \$NOTE_ROOT/.claude/handoff.md, expanded"

# ---------------------------------------------------------------------------
# 9. The advisories
# ---------------------------------------------------------------------------
echo
echo "-- 9. advisories that must not block --"
assert_contains "checks .claude/handoff.md is gitignored" "$PRE_SECTION" \
    "git check-ignore"
assert_contains "mentions REPO_HANDOFF_SIBLING_ROOT" "$PRE_SECTION" \
    "REPO_HANDOFF_SIBLING_ROOT"
assert_matches "the advisories are explicitly non-blocking" "$PRE_SECTION" \
    'never block|advisory|non-blocking'
# NOT a bare '\-\-dry-run' (repo#503): the flag is named in the section either
# way, so the pin survived "Under --dry-run, skip every check". Demand the
# verdict -- the checks still run, for real.
assert_matches "--dry-run still runs the preflight" "$PRE_FLAT" \
    'Under `--dry-run`, run every check for real'
# The gitignore check auto-fixes (it is the archetypal safe fix, and step 4
# would have done it anyway) -- but --dry-run's contract is that the run
# writes nothing, so the auto-fix must be suppressed there (repo#494 review).
# An auto-fix the operator is never TOLD about is indistinguishable from the
# command quietly editing .gitignore behind their back. repo#499 dropped this
# sentence and the #501 review caught the loss -- it was unpinned before and
# after, so restoring it without a pin just loses it again.
assert_matches "the gitignore auto-fix is reported, not silent" "$PRE_FLAT" \
    'Say that it was[[:space:]]*added'
assert_matches "the gitignore check auto-fixes rather than blocks" "$PRE_FLAT" \
    'auto-fixes\*{0,2} rather than blocks'
assert_matches "--dry-run suppresses the gitignore auto-fix" "$PRE_FLAT" \
    'add nothing|apply no repair'
assert_not_contains "the gitignore row is no longer a blocking repair row" \
    "$PRE_SECTION" "| \`.claude/handoff.md\` not gitignored |"

# ---------------------------------------------------------------------------
# 9c. The Antigravity branch gets the same check 4 (repo#1602)
#
# Check 4 above is one line the agent runs and reads the exit status of, and
# the rule is "auto-fixes rather than blocks". The Antigravity reader preflight
# lives in handoff-runtimes.md as ONE bash block whose exit status step 0
# calls a blocking failure, and that block opened with
# `git check-ignore -q .claude/handoff.md || exit 1`. install.sh writes no
# such rule, so on every fresh install the block exited 1 before it reached
# its reader check and /repo:handoff stopped there: the only runtime where a
# missing rule blocked instead of auto-fixing. The verdict is now printed and
# only the reader check decides the exit status. These pins keep the prose
# honest; the block itself is run in hooks/repo/tests/test-guard-agy-bridge.sh
# (6d and 6e), on a fresh install with no pre-seeded .gitignore.
# ---------------------------------------------------------------------------
echo
echo "-- 9c. the Antigravity branch's check 4 (repo#1602) --"
if [[ -f "$RUNTIMES" ]]; then
    ok "handoff-runtimes.md exists"
    RT_BODY="$(cat "$RUNTIMES")"
    RT_FLAT="$(printf '%s' "$RT_BODY" | tr '\n' ' ' | tr -s ' ')"
    AGY_BLOCK="$(awk '/^```bash$/ { block = 1; next } block && /^```$/ { exit } block { print }' "$RUNTIMES")"
    if [[ -n "$AGY_BLOCK" ]]; then
        ok "the Antigravity preflight block is extractable"
    else
        no "the Antigravity preflight block is extractable" "no bash fence in $RUNTIMES"
    fi
    assert_not_contains "the Antigravity block no longer exits on an unignored note" \
        "$AGY_BLOCK" 'check-ignore -q .claude/handoff.md || exit'
    assert_contains "the Antigravity block prints a check-4 verdict" "$AGY_BLOCK" \
        'echo "check 4: .claude/handoff.md is not gitignored'
    # repo#1618 retargets the probe to the note's checkout, not relaxes it:
    # the full command is still demanded, `git -C` included.
    assert_contains "the Antigravity block tells a tracked note from an unignored one" "$AGY_BLOCK" \
        'git -C "$NOTE_ROOT" ls-files --error-unmatch .claude/handoff.md'
    assert_matches "only the reader check decides the block's exit status" "$RT_FLAT" \
        'only the reader check decides the block.s exit status'
    assert_matches "the Antigravity check 4 auto-fixes like the Claude Code one" "$RT_FLAT" \
        'check-4 verdict never blocks; it auto-fixes, exactly as check 4 does in the Claude Code path'
    assert_matches "the guide records that install.sh writes no such rule" "$RT_FLAT" \
        'install\.sh` writes no `\.claude/handoff\.md` rule'
    assert_matches "the repair names the entry to add" "$RT_FLAT" \
        'add a `\.claude/handoff\.md` line to `\$NOTE_ROOT/\.gitignore`'
    assert_matches "a repeated run adds no duplicate entry" "$RT_FLAT" \
        'only if that file does not already carry that line'
    assert_matches "the Antigravity repair is reported, not silent" "$RT_FLAT" \
        'say that it was added'
    assert_matches "--dry-run suppresses the Antigravity auto-fix" "$RT_FLAT" \
        'Under `--dry-run`, report the verdict and add nothing'
    assert_matches "a tracked note is not made safe by an ignore rule" "$RT_FLAT" \
        'TRACKED` means the note is already in the index, which no ignore rule can protect: do not add one, report it'
    assert_contains "a tracked note is left to the operator" "$RT_BODY" \
        '`git -C "$NOTE_ROOT" rm --cached .claude/handoff.md` to the operator'
    assert_matches "the guide rechecks the effective rule after the repair" "$RT_FLAT" \
        'Then rerun `git -C "\$NOTE_ROOT" check-ignore -q \.claude/handoff\.md`'
    assert_matches "an overriding rule is named and the disk write withheld" "$RT_FLAT" \
        'name the winning rule to the operator \(`git -C "\$NOTE_ROOT" check-ignore -v \.claude/handoff\.md`\) and do not write the note to disk'
    assert_matches "a tracked note is preserved at the write step" "$RT_FLAT" \
        'step 4 leaves the file as it is and gives the note in the conversation'
else
    no "handoff-runtimes.md exists" "not found at $RUNTIMES"
fi
# The write decision itself, shared by every runtime: a line in .gitignore is
# not proof (a later `!` rule can win, and a tracked file ignores no rule), so
# step 4 asks git immediately before writing and withholds both halves.
STEP4_FLAT="$(awk '/^### 4\. / { s = 1 } s && /^\*\*What goes in/ { exit } s' "$HANDOFF" | tr '\n' ' ' | tr -s ' ')"
assert_matches "step 4 checks the effective ignore rule just before writing" "$STEP4_FLAT" \
    '[Jj]ust before writing, run `git check-ignore -q` on it'
assert_matches "step 4 withholds the write for a tracked or overridden note" "$STEP4_FLAT" \
    'If it exits non-zero \(tracked, a `!` rule wins, or a destination the reader would skip\), write neither half: say why and give the note in chat'
assert_matches "step 4 writes through the publish block, on every runtime" "$STEP4_FLAT" \
    'write it with the publish block, never a file-write tool.*`\.claude/skills/repo/references/handoff-runtimes\.md`.*on every runtime'
assert_matches "step 4 adds the memory pointer only after publication" "$STEP4_FLAT" \
    'after publication succeeds: a pointer'
assert_matches "a note given in chat ends with the copy reminder, not the restart block" \
    "$(tr '\n' ' ' <"$HANDOFF")" 'If step 4 gave the note only in chat.*Only print a restart block after step 4 writes the new note to disk'

# The published publish block against the shipped reader: each destination is
# written through the block, then the hook is asked.
DEST_BLOCK="$(awk '/^## Publishing the note/ { s = 1 } s && /^```bash$/ { b = 1; next } b && /^```$/ { exit } b' "$RUNTIMES")"
if command -v python3 >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && [[ -n "$DEST_BLOCK" ]]; then
    DEST_TMP="$(mktemp -d)"
    dest_case() {  # <label> <eligible: yes|no> <setup, run in a fresh repository>
        local repo="$DEST_TMP/$TOTAL" got=no announced=no out
        git_fixture_init "$repo" -b main >/dev/null 2>&1
        repo="$(cd "$repo" && pwd -P)"
        mkdir -p "$repo/sub"
        echo '.claude/handoff.md' >>"$repo/.git/info/exclude"
        (cd "$repo" && eval "$3") >/dev/null 2>&1
        (cd "$repo/sub" && NOTE_ROOT="$repo" bash -c "$DEST_BLOCK") >/dev/null 2>&1 && got=yes
        assert_eq "publish: $1" "$2" "$got"
        out="$(jq -nc --arg w "$repo" '{cwd:$w, source:"startup"}' \
            | env -u LOOM_ROLE -u REPO_HANDOFF_SIBLING_ROOT -u ANTIGRAVITY_AGENT bash "$HOOK" 2>/dev/null)"
        [[ "$out" != *'<the handoff note>'* ]] || announced=yes
        assert_eq "the shipped reader agrees: $1" "$2" "$announced"
        assert_eq "publish leaves no staging directory: $1" "" \
            "$(find "$repo" -name '.handoff-staging.*' 2>/dev/null)"
    }
    dest_case "no note yet" yes ':'
    dest_case "an ordinary untracked note" yes 'mkdir .claude && echo old >.claude/handoff.md'
    dest_case "a symlink to an empty local file" no 'mkdir .claude && : >empty && ln -s ../empty .claude/handoff.md'
    dest_case "a symlinked .claude/" no 'mkdir real && ln -s real .claude'
    dest_case "a separately initialized .claude/ checkout" no 'git init -q .claude && echo old >.claude/handoff.md'
    dest_case "a tracked note" no 'mkdir .claude && echo old >.claude/handoff.md && git add -f .claude/handoff.md'
    dest_case "a directory at the note" no 'mkdir -p .claude/handoff.md'
    dest_case "a note git does not ignore" no ': >.git/info/exclude'
    # A case variant is another file only on a case-sensitive volume.
    mkdir "$DEST_TMP/probe" && : >"$DEST_TMP/probe/a"
    if [[ ! -e "$DEST_TMP/probe/A" ]]; then
        dest_case "a separate tracked case variant" yes \
            'mkdir .claude && echo other >.claude/Handoff.md && git add -f .claude/Handoff.md && echo old >.claude/handoff.md'
    else
        dest_case "a tracked case variant of the same file" no \
            'mkdir .claude && echo old >.claude/Handoff.md && git add -f .claude/Handoff.md'
    fi

    # The note's permissions (umask 022), for a new note and each replacement.
    mode_case() {  # <label> <expected mode> <existing mode, or none>
        local repo="$DEST_TMP/$TOTAL"
        git_fixture_init "$repo" -b main >/dev/null 2>&1
        echo '.claude/handoff.md' >"$repo/.gitignore"
        [[ "$3" == none ]] ||
            { mkdir "$repo/.claude" && echo old >"$repo/.claude/handoff.md" && chmod "$3" "$repo/.claude/handoff.md"; }
        (cd "$repo" && umask 022 && NOTE_ROOT="$repo" bash -c "$DEST_BLOCK") >/dev/null 2>&1
        assert_eq "publish mode: $1" "$2" \
            "$(python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o7777)[2:])' "$repo/.claude/handoff.md")"
    }
    mode_case "a new note is owner-only" 600 none
    mode_case "a 0600 note stays 0600" 600 600
    mode_case "a 0400 note stays 0400" 400 400
    mode_case "a 0644 note is narrowed to the owner" 600 644

    # A publish killed after the body is written, before the rename. The stub
    # kills its caller on the second ignore check, which follows the write.
    KILL_REPO="$DEST_TMP/killed"
    git_fixture_init "$KILL_REPO" -b main >/dev/null 2>&1
    echo '.claude/handoff.md' >"$KILL_REPO/.gitignore"
    mkdir "$DEST_TMP/stub"
    cat >"$DEST_TMP/stub/git" <<STUB
#!/usr/bin/env bash
if [[ "\$1" == check-ignore ]]; then
    echo x >>"$DEST_TMP/checks"
    [[ \$(grep -c x "$DEST_TMP/checks") -lt 2 ]] || { kill -9 "\$PPID"; exit 1; }
fi
exec "$(command -v git)" "\$@"
STUB
    chmod +x "$DEST_TMP/stub/git"
    (cd "$KILL_REPO" && PATH="$DEST_TMP/stub:$PATH" NOTE_ROOT="$KILL_REPO" bash -c "$DEST_BLOCK") >/dev/null 2>&1
    assert_eq "killed publish: the note's bytes are left behind" "1" \
        "$(grep -rlF '<the handoff note>' "$KILL_REPO/.claude" 2>/dev/null | wc -l | tr -d ' ')"
    assert_eq "killed publish: git add would stage nothing under .claude/" "" \
        "$(git -C "$KILL_REPO" add --dry-run -A -- .claude 2>&1)"
    rm -rf "$DEST_TMP"
else
    skip "destination check behaviour" "python3, jq or the published block missing"
fi
# The command's own Antigravity bullet calls a non-zero exit a blocking
# failure; it must also say the printed verdict is not one, or an agent
# reading only handoff.md stops on "not gitignored" exactly as before. The
# command must fit Antigravity's /skill preload cap
# (hooks/repo/tests/test-install-codex-skill.sh), so its detail lives in the guide.
assert_matches "step 0's Antigravity bullet says its check-4 line never blocks" "$PRE_SECTION" \
    'the repair\. Its check-4 line never blocks\.'

# ---------------------------------------------------------------------------
# 9d. The note's destination (repo#1618)
#
# /repo:handoff wrote .claude/handoff.md into the current checkout and had the
# repository ignore it. In a Loom issue worktree that lost the note: the
# post-merge cleanup removes a worktree git reports clean, an ignored file does
# not make it dirty, and the note went with the worktree before the next
# session opened. The note now goes to the main checkout when the session is
# in a linked worktree, and every git question about it is asked there. The
# rule is shell, published twice (handoff.md check 4 and the Antigravity
# preflight block), so its BEHAVIOUR is tested where the reader is:
# hooks/repo/tests/test-session-start-handoff.sh lifts it, runs it from a
# linked worktree, removes the worktree and reads the note back. What is
# pinned here is that the command still SAYS it, because prose is where a
# rewrite silently drops it:
#
#   - check 4 asks at NOTE_ROOT in both blocks -- for the ignore verdict AND
#     the tracked-note probe, since a rule that moves only the first reports
#     TRACKED from the wrong checkout
#   - step 4 writes under NOTE_ROOT, re-running check 4's rule (the step-0
#     shell is gone by then), checks the ignore rule there, and puts that
#     absolute path in the memory-index pointer: a relative pointer resolves
#     against a worktree that is about to be removed
#   - the two published copies are the same lines
# ---------------------------------------------------------------------------
echo
echo "-- 9d. the note's destination (repo#1618) --"
# shellcheck source=lib/handoff-preflight.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/handoff-preflight.sh"
NR_DOC="$(handoff_lift_note_root "$HANDOFF")"
NR_AGY="$(handoff_lift_note_root "$RUNTIMES")"
if [[ -n "$NR_DOC" ]]; then
    ok "handoff.md check 4 computes NOTE_ROOT"
else
    no "handoff.md check 4 computes NOTE_ROOT" "no NOTE_ROOT lines in $HANDOFF"
fi
assert_eq "the Antigravity preflight carries the same NOTE_ROOT lines" "$NR_DOC" "$NR_AGY"
assert_contains "check 4 asks for the ignore verdict at NOTE_ROOT" "$PRE_SECTION" \
    'git -C "$NOTE_ROOT" check-ignore -q .claude/handoff.md'
assert_contains "the Antigravity block asks for the ignore verdict at NOTE_ROOT" "$AGY_BLOCK" \
    'git -C "$NOTE_ROOT" check-ignore -q .claude/handoff.md'
assert_matches "step 0 says where the root moves: a linked worktree's note goes to the main checkout" "$PRE_FLAT" \
    'from a linked worktree the main checkout'
assert_contains "step 4 writes the note under NOTE_ROOT" "$STEP4_FLAT" \
    '1. `$NOTE_ROOT/.claude/handoff.md`'
assert_matches "step 4 re-runs check 4's rule rather than trusting a dead shell" "$STEP4_FLAT" \
    're-run check 4.s lines for `NOTE_ROOT`'
assert_matches "step 4's own check runs at NOTE_ROOT" "$STEP4_FLAT" \
    'run `git check-ignore -q` on it — in `\$NOTE_ROOT`'
assert_contains "the memory-index pointer carries the note's absolute path" "$STEP4_FLAT" \
    '- Handoff note at $NOTE_ROOT/.claude/handoff.md — READ FIRST, then delete note + this line.'
assert_not_contains "no relative pointer survives" "$STEP4_FLAT" \
    'Handoff note at .claude/handoff.md'

# ---------------------------------------------------------------------------
# 9b. Both spellings of the installed command (repo#789, repo#971)
# ---------------------------------------------------------------------------
echo
echo "-- 9b. variable vs absolute spelling --"
# Behavioral: drive the real installer against a seeded settings.json.
# repo#789 made the absolute spelling ours, so it is never "foreign".
# repo#971 narrowed "wired" to the variable spelling: an absolute command is
# shell text (a checkout named `Budget $5` loses the `$5`), so the installer
# rewrites it instead of reporting it as already wired — and 2a, which must
# stay identical to that predicate, fails on it so the operator is sent there.
if command -v jq >/dev/null 2>&1; then
    T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
    T_REPO="$T/Budget \$5"; mkdir -p "$T_REPO/.claude"; git_fixture_init "$T_REPO" -b main >/dev/null 2>&1
    T_REPO="$(cd "$T_REPO" && pwd)"
    REL=".claude/skills/repo/hooks/session-start-handoff.sh"
    VAR_CMD="\${CLAUDE_PROJECT_DIR}/$REL"
    CANON="\"$VAR_CMD\""  # what the installer rewrites an absolute entry to
    seed() {  # <startup-cmd> <resume-cmd>
        jq -n --arg a "$1" --arg b "$2" '{hooks:{SessionStart:[
          {matcher:"startup",hooks:[{type:"command",command:$a}]},
          {matcher:"resume",hooks:[{type:"command",command:$b}]}]}}' >"$T_REPO/.claude/settings.json"
    }
    S="$T_REPO/.claude/settings.json"
    ABS_CMD="$T_REPO/$REL"

    # The doc's own 2a program, as written in its fence. It inlines the matcher
    # list, so it runs as is once the closing `' .claude/settings.json` is dropped.
    DOC_2A="$(awk '/^# 2b\./{exit}
                   /^jq -e --arg c "\$HOOK" --arg abs "\$ABS" '"'"'$/{f=1; next}
                   f && /^    '"'"' \.claude\/settings\.json/{exit} f' "$HANDOFF")"
    if [[ -n "$DOC_2A" ]]; then
        ok "the doc's 2a program is extractable"
    else
        no "the doc's 2a program is extractable" "missing 2a jq invocation with HOOK and ABS arguments"
    fi
    wired_per_doc() { jq -e --arg c "$VAR_CMD" --arg abs "$ABS_CMD" "$DOC_2A" "$S" >/dev/null 2>&1; }

    seed "$ABS_CMD" "$ABS_CMD"
    if wired_per_doc; then
        no "2a fails on an absolute wiring, so the preflight sends the operator to install.sh" "2a matched"
    else
        ok "2a fails on an absolute wiring, so the preflight sends the operator to install.sh"
    fi
    OUT="$(cd "$T_REPO" && "$INSTALL" --yes "$T_REPO" 2>&1)"
    assert_not_contains "absolute-spelling wiring is not deferred to as foreign" \
        "$OUT" "A handoff SessionStart hook is already wired"
    assert_not_contains "absolute-spelling wiring is not reported as already wired" \
        "$OUT" "already wired in .claude/settings.json (no change)"
    assert_eq "absolute-spelling wiring is rewritten to the quoted variable spelling on both matchers" \
        "$(jq -nc --arg c "$CANON" '[$c, $c]')" \
        "$(jq -c '[.hooks.SessionStart[] | select(.matcher == "startup" or .matcher == "resume") | .hooks[0].command]' "$S")"
    if wired_per_doc; then
        ok "2a passes once the installer has rewritten the absolute wiring"
    else
        no "2a passes once the installer has rewritten the absolute wiring" "2a did not match"
    fi
    BEFORE="$(jq -c .hooks.SessionStart "$S")"
    OUT="$(cd "$T_REPO" && "$INSTALL" --yes "$T_REPO" 2>&1)"
    assert_contains "absolute-spelling wiring, once rewritten: install reports it as already wired" \
        "$OUT" "already wired in .claude/settings.json (no change)"
    assert_eq "absolute-spelling wiring, once rewritten: install leaves settings.json unchanged" \
        "$BEFORE" "$(jq -c .hooks.SessionStart "$S")"

    seed "$ABS_CMD" "$VAR_CMD"
    OUT="$(cd "$T_REPO" && "$INSTALL" --yes "$T_REPO" 2>&1)"
    assert_not_contains "mixed spellings: not deferred to as foreign" \
        "$OUT" "A handoff SessionStart hook is already wired"
    assert_not_contains "mixed spellings: not reported as already wired" \
        "$OUT" "already wired in .claude/settings.json (no change)"
    assert_eq "mixed spellings: both matchers use the quoted variable spelling" \
        "$(jq -nc --arg c "$CANON" '[$c, $c]')" \
        "$(jq -c '[.hooks.SessionStart[] | select(.matcher == "startup" or .matcher == "resume") | .hooks[0].command]' "$S")"

    seed "$CANON" "$CANON"
    jq --arg abs "\"$ABS_CMD\"" '.hooks.SessionStart[0].hooks += [{type:"command",command:$abs}]' \
        "$S" >"$S.new" && mv "$S.new" "$S"
    wired_per_doc
    assert_eq "2a requests repair when a variable command has an absolute sibling" "1" "$?"
    (cd "$T_REPO" && "$INSTALL" --yes "$T_REPO" >/dev/null 2>&1)
    wired_per_doc
    assert_eq "2a passes after the installer rewrites the absolute sibling" "0" "$?"

    seed "$ABS_CMD" "/elsewhere/$REL"
    (cd "$T_REPO" && "$INSTALL" --yes "$T_REPO" >/dev/null 2>&1)
    assert_eq "a genuinely foreign path is still treated as foreign (nothing appended)" \
        "2" "$(jq '[.hooks.SessionStart[].hooks[]] | length' "$S")"
    assert_eq "the foreign entry survives untouched" \
        "/elsewhere/$REL" "$(jq -r '.hooks.SessionStart[1].hooks[0].command' "$S")"
fi

# ---------------------------------------------------------------------------
# 11. Linked consumers — the reader is the channel dispatcher (repo#1417)
#
# `install.sh --link` wires SessionStart as the channel's fail-closed
# dispatcher: d='<link-root>/repo/<channel>/hooks/dispatch.sh'; if [ -x "$d" ];
# then exec "$d" SessionStart; else ...; exit 2; fi. That command names
# neither the installed script nor its path, so 2a and 2b were both false on a
# HEALTHY linked install. The linked branch is 1b (which mode), 2L (the wiring)
# and 3L (the payload), run below as published, plus the three comparisons
# that keep 2L's defs equal to the installer's predicates.
#
# The fixtures here build the dispatcher command in linked_cmd's own format
# (install.sh: `@sh` of the path, then the fail-closed wrapper). The commands
# the installer actually writes are run through the same lifted checks in
# test-linked-install.sh.
# ---------------------------------------------------------------------------
echo
echo "-- 11. linked-mode branch (repo#1417) --"
source "$(dirname "${BASH_SOURCE[0]}")/lib/handoff-preflight.sh"
DOC_1B="$(handoff_lift_1b "$HANDOFF")"
DOC_2L="$(handoff_lift_2l "$HANDOFF")"
DOC_3L="$(handoff_lift_3l "$HANDOFF")"
DOC_2A_L="$(handoff_lift_2a "$HANDOFF")"
DOC_2B="$(handoff_lift_2b "$HANDOFF")"
if [[ -n "$DOC_1B" ]]; then ok "the 1b mode block is extractable"; else no "the 1b mode block is extractable" "no LINKED=false ... fi block"; fi
if [[ -n "$DOC_2L" ]]; then ok "the 2L program is extractable"; else no "the 2L program is extractable" "no jq -e -r --arg d \"\$D\" --arg re invocation"; fi
if [[ -n "$DOC_3L" ]]; then ok "the 3L line is extractable"; else no "the 3L line is extractable" "no test -x \"\$D\" && line"; fi
if [[ -n "$DOC_2B" ]]; then ok "the 2b program is extractable"; else no "the 2b program is extractable" "no jq -e --arg c \"\$HOOK\" --arg abs \"\$ABS\" invocation after # 2b."; fi

assert_matches "step 0 asks the install receipt which mode this is" "$PRE_SECTION" '^LINKED=false'
assert_contains "the receipt is .repo/install-metadata.json, keyed on mode linked" "$PRE_SECTION" ".repo/install-metadata.json"
assert_contains "the linked wiring predicate is labelled 2L" "$PRE_SECTION" "2L."
assert_matches "2L replaces 2a and 2b" "$PRE_FLAT" '2L\.?[^.]*replaces 2a and 2b'
assert_contains "the linked reader check is labelled 3L" "$PRE_SECTION" "3L."
assert_contains "2L takes the dispatcher path derived from the receipt" "$PRE_SECTION" '--arg d "$D"'
assert_contains "2L requires the dispatcher's SessionStart event" "$DOC_2L" 'exec \"$d\" SessionStart; else '
assert_contains "2L compares the shell-quoted dispatcher path the installer writes" "$DOC_2L" '($d | @sh)'
assert_contains "2L also accepts the older double-quoted spelling" "$DOC_2L" 'startswith("d=\"" + $d + "\"" + $invoke)'
assert_contains "1b builds the dispatcher path from link_root and channel" "$DOC_1B" '/repo/$LC/hooks/dispatch.sh'
assert_contains "1b reads the root and channel from the receipt" "$DOC_1B" 'if (.link_root | type) == "string"'
assert_contains "1b refuses a relative root or an empty channel" "$DOC_1B" 'test "${LR#/}" != "$LR" && test -n "$LC"'
assert_contains "2L passes the foreign regex as the installer does" "$PRE_SECTION" "--arg re 'session-start-handoff\.sh'"

assert_matches "a linked consumer runs 2L and 3L and skips 2a, 2b and the first line of 3" "$PRE_FLAT" \
    'run 2L and 3L[^.]*skip[^.]*2a, 2b and the first line of 3'
assert_matches "the reason is recorded: a healthy linked install fails the copy checks" "$PRE_FLAT" \
    'healthy linked install 2a and that `test -x` fail'
assert_matches "a receipt naming no usable root or channel is itself the failure" "$PRE_FLAT" \
    'names no usable link root or channel'
assert_matches "a plain copy install is named as a mode switch, not a linked repair" "$PRE_FLAT" \
    'switches[^.]*to copy mode'
assert_matches "a mere mention of dispatch.sh is not a reader" "$PRE_FLAT" 'merely mentions `dispatch\.sh`'
assert_matches "a PreToolUse dispatcher is not a reader" "$PRE_FLAT" '`PreToolUse` dispatcher'
assert_matches "a dispatcher for another channel is not a reader" "$PRE_FLAT" 'another channel'
assert_matches "the foreign matcher is the installer's rule, not copy mode's exact match" "$PRE_FLAT" \
    "installer's matcher rule"
assert_matches "3L never runs a reader" "$PRE_FLAT" '3L never runs a reader'
assert_matches "...because a healthy reader consumes the note" "$PRE_FLAT" 'consumes the note'
assert_matches "the linked repair table offers the host payload command" "$PRE_FLAT" 'install\.sh --host --root'
assert_matches "...and a re-link with the recorded root and channel" "$PRE_FLAT" 'install\.sh --link'
assert_matches "the host repair row scopes the host command to the dispatcher or the handoff script it delegates to" "$PRE_FLAT" \
    'dispatcher, or the handoff script it delegates to, is missing or not executable \| Host payload: `install\.sh --host --root'
assert_matches "the wiring repair row sends a 2L failure to a re-link with the recorded root and channel" "$PRE_FLAT" \
    '2L fails[^|]*\| Re-link with the recorded root and channel: `install\.sh --link --root'
assert_contains "the operator is told to report the link root and channel with either repair" "$PRE_FLAT" \
    "Report the link root and channel by name with either repair"

# 11b. No drift from the linked installer (enforced, as in case 5)
LINKED_LIB="$REPO_ROOT/lib/linked-install.sh"
norm_l() { tr '\n' ' ' | tr -s ' ' | sed -e 's/^ *//' -e 's/ *$//'; }
if [[ -f "$LINKED_LIB" ]]; then
    ok "lib/linked-install.sh exists"
    # managed ≡ the installer's linked_dispatch ($l → $d) plus the event.
    INS_MANAGED="$(awk '/^LINKED_HOOK_JQ=/{sub(/^LINKED_HOOK_JQ=/, ""); f=1} f && /^  def is_ours/{exit} f{print}' \
        "$LINKED_LIB" | norm_l)"
    INS_MANAGED="${INS_MANAGED#\'}"
    INS_MANAGED="${INS_MANAGED//linked_dispatch(\$l)/managed(\$d)}"
    INS_MANAGED="${INS_MANAGED//\$l/\$d}"
    DOC_MANAGED="$(handoff_lift_def "$HANDOFF" managed | norm_l)"
    if [[ -n "$INS_MANAGED" && -n "$DOC_MANAGED" ]]; then
        ok "managed predicate extractable from both files"
        assert_eq "the doc's managed predicate is the installer's linked_dispatch plus the SessionStart event" \
            "$INS_MANAGED" "${DOC_MANAGED//SessionStart; else /}"
        assert_contains "...and the event is the only difference" "$DOC_MANAGED" 'SessionStart; else '
    else
        no "managed predicate extractable from both files" "installer=[${INS_MANAGED:0:80}] doc=[${DOC_MANAGED:0:80}]"
    fi
    # covers and foreign ≡ the defs of the same names in linked_hook_additions,
    # the one place the installer decides which dispatchers a link wires: its
    # --dry-run lists that decision and the real run merges it (repo#1642).
    INS_ADDITIONS="$(sed -n '/^linked_hook_additions()/,/^}/p' "$INSTALL")"
    INS_COVERS="$(handoff_lift_def <(printf '%s\n' "$INS_ADDITIONS") covers | norm_l)"
    DOC_COVERS="$(handoff_lift_def "$HANDOFF" covers | norm_l)"
    if [[ -n "$INS_COVERS" && -n "$DOC_COVERS" ]]; then
        ok "matcher predicate extractable from both files"
        assert_eq "the doc's per-event matcher is the installer's covers" \
            "$INS_COVERS" "$DOC_COVERS"
    else
        no "matcher predicate extractable from both files" "installer=[${INS_COVERS:0:80}] doc=[${DOC_COVERS:0:80}]"
    fi
    INS_FOREIGN="$(handoff_lift_def <(printf '%s\n' "$INS_ADDITIONS") foreign | norm_l)"
    DOC_FOREIGN="$(handoff_lift_def "$HANDOFF" foreign | norm_l)"
    if [[ -n "$INS_FOREIGN" && -n "$DOC_FOREIGN" ]]; then
        ok "foreign predicate extractable from both files"
        assert_eq "the doc's foreign predicate is the installer's" "$INS_FOREIGN" "$DOC_FOREIGN"
    else
        no "foreign predicate extractable from both files" "installer=[${INS_FOREIGN:0:80}] doc=[${DOC_FOREIGN:0:80}]"
    fi
    assert_contains "...and the installer's decision is those two predicates, per wanted matcher" "$INS_ADDITIONS" \
        'covers($want.matcher) and (kept($want.key) | foreign($want.re))'
else
    no "lib/linked-install.sh exists" "not found at $LINKED_LIB"
fi

# 11c. Behaviour: the published 1b, 2a, 2b and 2L against linked and copy settings
if command -v jq >/dev/null 2>&1 && [[ -n "$DOC_1B" && -n "$DOC_2L" && -n "$DOC_3L" ]]; then
    TL="$(mktemp -d)"; trap 'rm -rf "$TL" "${T:-}"' EXIT
    L="$TL/consumer"; mkdir -p "$L/.claude" "$L/.repo"
    receipt() {  # <link_root> <channel>
        jq -n --arg r "$1" --arg c "$2" \
            '{mode:"linked", link_root:$r, channel:$c, layout_version:1, min_version:"0.0.0"}' \
            >"$L/.repo/install-metadata.json"
    }
    group() {  # <matcher> <command>... — one SessionStart group
        jq -nc --arg m "$1" --args '{matcher:$m, hooks:[$ARGS.positional[] | {type:"command", command:.}]}' "${@:2}"
    }
    settings() { jq -nc --args '{hooks:{SessionStart:[$ARGS.positional[] | fromjson]}}' "$@" >"$L/.claude/settings.json"; }
    dispatcher() {  # <dispatch-path> <event> [double] — linked_cmd's format
        local q
        if [[ "${3:-}" == double ]]; then q="\"$1\""; else q="$(jq -nr --arg p "$1" '$p | @sh')"; fi
        printf 'd=%s; if [ -x "$d" ]; then exec "$d" %s; else printf "%%s\\n" %s >&2; exit 2; fi' \
            "$q" "$2" "$(jq -nr --arg m "fails closed" '$m | @sh')"
    }
    TAB=$'\t'
    mode_of() { (cd "$L" && bash -c "$DOC_1B"$'\n''printf "%s\t%s\n" "$LINKED" "$D"'); }
    two_l() { jq -e -r --arg d "$1" --arg re 'session-start-handoff\.sh' "$DOC_2L" "$L/.claude/settings.json"; }
    COPY_HOOK='${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/session-start-handoff.sh'
    two_a() { jq -e --arg c "$COPY_HOOK" --arg abs "$L/.claude/skills/repo/hooks/session-start-handoff.sh" "$DOC_2A_L" "$L/.claude/settings.json"; }
    two_b() { jq -e --arg c "$COPY_HOOK" --arg abs "$L/.claude/skills/repo/hooks/session-start-handoff.sh" "$DOC_2B" "$L/.claude/settings.json"; }

    R="$TL/root"; DS="$R/repo/stable/hooks/dispatch.sh"; DC="$R/repo/canary/hooks/dispatch.sh"
    receipt "$R" stable
    assert_eq "1b: a linked receipt sets LINKED and derives D from root and channel" "true${TAB}$DS" "$(mode_of)"
    settings "$(group startup "$(dispatcher "$DS" SessionStart)")" "$(group resume "$(dispatcher "$DS" SessionStart)")"
    out="$(two_l "$DS")"; rc=$?
    assert_eq "2L: a healthy linked install has a reader on both matchers" "0" "$rc"
    assert_eq "2L: lists the managed dispatcher once per matcher, then the verdict" \
        "startup${TAB}managed${TAB}$DS
resume${TAB}managed${TAB}$DS
true" "$out"
    two_a >/dev/null 2>&1
    assert_eq "the reported defect: copy-mode 2a is false on a healthy linked install" "1" "$?"
    two_b >/dev/null 2>&1
    assert_eq "the reported defect: copy-mode 2b is false on a healthy linked install" "1" "$?"

    # Custom root and channel, and a root that needs shell quoting.
    RQ="$TL/Team \"A\" and O'Brien"; DQ="$RQ/repo/canary/hooks/dispatch.sh"
    receipt "$RQ" canary
    assert_eq "1b: a custom root and channel" "true${TAB}$DQ" "$(mode_of)"
    settings "$(group startup "$(dispatcher "$DQ" SessionStart)")" "$(group resume "$(dispatcher "$DQ" SessionStart)")"
    two_l "$DQ" >/dev/null 2>&1
    assert_eq "2L: accepts a shell-quoted root on a custom channel" "0" "$?"
    settings "$(group startup "$(dispatcher "$DQ" SessionStart double)")" "$(group resume "$(dispatcher "$DQ" SessionStart double)")"
    two_l "$DQ" >/dev/null 2>&1
    assert_eq "2L: accepts the older double-quoted spelling" "0" "$?"

    # Negatives: each leaves a matcher without a reader.
    receipt "$R" stable
    settings "$(group startup "$(dispatcher "$DS" SessionStart)")"
    out="$(two_l "$DS")"; rc=$?
    assert_eq "2L: one matcher wired and the other not is rejected" "1" "$rc"
    assert_eq "2L: ...naming the one reader it found" "startup${TAB}managed${TAB}$DS
false" "$out"
    settings "$(group startup "$(dispatcher "$DS" PreToolUse)")" "$(group resume "$(dispatcher "$DS" PreToolUse)")"
    two_l "$DS" >/dev/null 2>&1
    assert_eq "2L: a PreToolUse dispatcher under SessionStart is not a reader" "1" "$?"
    settings "$(group startup "echo $DS")" "$(group resume "echo $DS")"
    two_l "$DS" >/dev/null 2>&1
    assert_eq "2L: a command that merely mentions dispatch.sh is not a reader" "1" "$?"
    settings "$(group startup "$(dispatcher "$DC" SessionStart)")" "$(group resume "$(dispatcher "$DC" SessionStart)")"
    two_l "$DS" >/dev/null 2>&1
    assert_eq "2L: a dispatcher for another channel than the receipt's is not a reader" "1" "$?"
    # The copy-mode command under a link resolves through the skills link, so
    # the installer defers to it as to any other handoff hook: a foreign reader.
    COPY_CMD="\"\${CLAUDE_PROJECT_DIR}/.claude/skills/repo/hooks/session-start-handoff.sh\""
    settings "$(group startup "$COPY_CMD")" "$(group resume "$COPY_CMD")"
    out="$(two_l "$DS")"; rc=$?
    assert_eq "2L: copy-mode wiring in a linked consumer is a foreign reader, never the managed dispatcher" \
        "startup${TAB}foreign${TAB}$COPY_CMD
resume${TAB}foreign${TAB}$COPY_CMD
true" "$out"
    settings "$(group startup "$(dispatcher "" SessionStart)")" "$(group resume "$(dispatcher "" SessionStart)")"
    two_l "" >/dev/null 2>&1
    assert_eq "2L: an empty D never matches, even a d='' command" "1" "$?"
    jq -n '{hooks:{SessionStart:"invalid"}}' >"$L/.claude/settings.json"
    two_l "$DS" >/dev/null 2>&1
    assert_eq "2L: a malformed SessionStart value fails rather than erroring open" "1" "$?"

    # Coexistence, per event, by the installer's matcher rule.
    FOREIGN='"${CLAUDE_PROJECT_DIR}/.claude/hooks/session-start-handoff.sh"'
    settings "$(group startup "$(dispatcher "$DS" SessionStart)")" "$(group resume "$FOREIGN")"
    out="$(two_l "$DS")"; rc=$?
    assert_eq "2L: a dispatcher and a foreign hook split across the two matchers pass" "0" "$rc"
    assert_eq "2L: ...each matcher naming the reader that covers it" \
        "startup${TAB}managed${TAB}$DS
resume${TAB}foreign${TAB}$FOREIGN
true" "$out"
    settings "$(group 'startup|resume' "$FOREIGN")"
    out="$(two_l "$DS")"; rc=$?
    assert_eq "2L: a foreign hook under a pattern covering both matchers passes, no dispatcher" "0" "$rc"
    assert_eq "2L: ...and is listed for each matcher it covers" \
        "startup${TAB}foreign${TAB}$FOREIGN
resume${TAB}foreign${TAB}$FOREIGN
true" "$out"
    settings "$(group '' "$FOREIGN")"
    two_l "$DS" >/dev/null 2>&1
    assert_eq "2L: an empty matcher, like the installer's, covers every event" "0" "$?"
    settings "$(group clear "$FOREIGN")" "$(group compact "$FOREIGN")"
    two_l "$DS" >/dev/null 2>&1
    assert_eq "2L: a foreign hook under other matchers only leaves both without a reader" "1" "$?"
    settings "$(group startup "$FOREIGN")"
    two_l "$DS" >/dev/null 2>&1
    assert_eq "2L: a foreign hook on one matcher only is a partial wiring" "1" "$?"
    settings "$(group startup "$(dispatcher "$DS" SessionStart)" "$FOREIGN")" "$(group resume "$(dispatcher "$DS" SessionStart)")"
    two_l "$DS" >/dev/null 2>&1
    assert_eq "2L: a foreign hook beside the dispatcher under one matcher still passes" "0" "$?"

    # 1b on everything that is not a usable linked receipt: copy mode, D empty.
    copy_mode() { jq -n --arg r "$1" --arg c "$2" --arg m "$3" '{mode:$m, link_root:$r, channel:$c}' >"$L/.repo/install-metadata.json"; mode_of; }
    assert_eq "1b: a copy-mode receipt is copy mode" "false${TAB}" "$(copy_mode "$R" stable copy)"
    assert_eq "1b: a linked receipt with no channel is linked with D empty" "true${TAB}" "$(copy_mode "$R" "" linked)"
    assert_eq "1b: a linked receipt with a relative root is linked with D empty" "true${TAB}" "$(copy_mode "relative/root" stable linked)"
    assert_eq "1b: a linked receipt whose root is not a string is linked with D empty" "true${TAB}" "$(jq -n '{mode:"linked", link_root:5, channel:"stable"}' >"$L/.repo/install-metadata.json"; mode_of)"
    printf '{' >"$L/.repo/install-metadata.json"
    assert_eq "1b: a malformed receipt is not read as linked" "false${TAB}" "$(mode_of)"
    rm "$L/.repo/install-metadata.json"
    assert_eq "1b: no receipt at all is copy mode" "false${TAB}" "$(mode_of)"

    # 3L: the payload, tested with test -x and never run.
    CH="$R/repo/stable"; mkdir -p "$CH/hooks" "$CH/skills/repo/hooks"
    printf '#!/bin/sh\nexit 0\n' >"$CH/hooks/dispatch.sh"; printf '#!/bin/sh\nexit 0\n' >"$CH/skills/repo/hooks/session-start-handoff.sh"
    chmod +x "$CH/hooks/dispatch.sh" "$CH/skills/repo/hooks/session-start-handoff.sh"
    three_l() { D="$1" bash -c "$DOC_3L"; }
    three_l "$DS"
    assert_eq "3L: an executable dispatcher and handoff script pass" "0" "$?"
    chmod -x "$CH/skills/repo/hooks/session-start-handoff.sh"
    three_l "$DS"
    assert_eq "3L: an unexecutable handoff script blocks" "1" "$?"
    chmod +x "$CH/skills/repo/hooks/session-start-handoff.sh"; chmod -x "$CH/hooks/dispatch.sh"
    three_l "$DS"
    assert_eq "3L: an unexecutable dispatcher blocks" "1" "$?"
    chmod +x "$CH/hooks/dispatch.sh"; mv "$CH/hooks/dispatch.sh" "$CH/hooks/dispatch.sh.off"
    three_l "$DS"
    assert_eq "3L: a missing dispatcher blocks" "1" "$?"
    mv "$CH/hooks/dispatch.sh.off" "$CH/hooks/dispatch.sh"
    # A foreign reader resolves by the check-3 rule: expand ${CLAUDE_PROJECT_DIR}
    # to the repo root, THEN test -x — applied here to the command 2L listed.
    foreign_ok() { local p="${2//\$\{CLAUDE_PROJECT_DIR\}/$1}"; p="${p//\"/}"; test -x "$p"; }
    mkdir -p "$L/.claude/hooks"; printf '#!/bin/sh\nexit 0\n' >"$L/.claude/hooks/session-start-handoff.sh"; chmod +x "$L/.claude/hooks/session-start-handoff.sh"
    foreign_ok "$L" "$FOREIGN"
    assert_eq "3L: a foreign reader that is present and executable passes" "0" "$?"
    chmod -x "$L/.claude/hooks/session-start-handoff.sh"
    foreign_ok "$L" "$FOREIGN"
    assert_eq "3L: a foreign reader that is not executable blocks, dispatcher or not" "1" "$?"
else
    skip "linked-mode behaviour (jq and the published 1b/2L/3L are required)" "jq or a lifted block missing"
fi
assert_contains "doc defines the absolute spelling" "$PRE_SECTION" 'ABS="$(git rev-parse --show-toplevel)'
assert_contains "2a accepts only the variable spelling" "$PRE_SECTION" 'any(.[]; is_ours($c))'
assert_contains "2b excludes both spellings" "$PRE_SECTION" '((is_ours($c) or is_ours($abs)) | not)'
assert_matches "check 3 expands CLAUDE_PROJECT_DIR before test -x" "$PRE_FLAT" \
    'Expand `\$\{CLAUDE_PROJECT_DIR\}`[[:space:]]*to the repo root'
assert_contains "install.sh's idempotency test accepts only the variable spelling" \
    "$(cat "$INSTALL")" 'any(.[]; is_ours($c))'
assert_contains "install.sh coexistence excludes both spellings" \
    "$(cat "$INSTALL")" '((is_ours($c) or is_ours($abs)) | not)'
# The predicate both files share (asserted identical in case 5) must not count
# the absolute spelling as wired; 2b still must, so it is never "foreign".
assert_contains "the shared idempotency predicate requires every owned absolute command to be migrated" \
    "$IDEM_INS" 'all(.[]; is_ours($abs) | not)'
assert_contains "the shared coexistence predicate still excludes the absolute spelling" \
    "$COEX_DOC" 'is_ours($c) or is_ours($abs)) | not'
assert_matches "an absolute wiring is a failure, as the installer treats it as not wired" "$PRE_FLAT" \
    '\*{0,2}absolute\*{0,2} wiring[^.]*is[[:space:]]*\*{0,2}a failure'
assert_contains "the installer rewrites an expanded entry to the quoted variable spelling" "$PRE_SECTION" \
    'rewrites an expanded entry to `"${CLAUDE_PROJECT_DIR}/<rel>"`'
assert_matches "repair: install.sh rewrites an absolute wiring" "$PRE_FLAT" \
    'Absolute spelling of our command[^|]*\| `install\.sh` rewrites it'

# ---------------------------------------------------------------------------
# 10. What handoff.md now depends on still exists and still says so
# ---------------------------------------------------------------------------
echo
echo "-- 10. the depended-on artifacts --"
if [[ -f "$HOOK" ]]; then
    ok "session-start-handoff.sh exists in the source tree"
    HOOK_BODY="$(cat "$HOOK")"
    assert_matches "the hook still gates on startup and resume" "$HOOK_BODY" \
        'startup\|resume'
else
    no "session-start-handoff.sh exists in the source tree" "not found at $HOOK"
fi
if [[ -f "$INSTALL" ]]; then
    ok "install.sh exists"
    INSTALL_BODY="$(cat "$INSTALL")"
    assert_contains "install.sh still defines merge_settings_sessionstart_hook" \
        "$INSTALL_BODY" "merge_settings_sessionstart_hook()"
    assert_contains "install.sh still installs to the path step 0 checks" \
        "$INSTALL_BODY" ".claude/skills/repo/hooks/session-start-handoff.sh"
    assert_matches "install.sh still wires exactly startup and resume" \
        "$INSTALL_BODY" 'SESSIONSTART_SOURCES=\(startup resume\)'
else
    no "install.sh exists" "not found at $INSTALL"
fi

echo
echo "==============================="
echo "Passed: $PASS"
echo "Failed: $FAIL"
[[ "$SKIP" -gt 0 ]] && echo "Skipped: $SKIP"
echo "Total:  $TOTAL"
echo "==============================="
[[ "$FAIL" -eq 0 ]] || exit 1
exit 0
