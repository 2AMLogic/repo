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
# WHY THIS FILE EXISTS (repo#249): repo#244 changed the rm-scope guard,
# sudo.md was not updated, and nothing noticed — that one-way drift is what
# repo#245 reported. repo#248 fixed the doc AND pinned the guard (two
# assert_deny cases in hooks/repo/tests/test-guard-destructive.sh), but pinned
# only the behaviour side. Until this file existed, the entire guard note could
# be deleted from sudo.md and the suite stayed green: the same drift, in the
# opposite direction. The repo already treats this class as worth a dedicated
# suite — test-readme-layout-block.sh (repo#211/#212) and
# test-skill-commands-table.sh (repo#246) both exist because a hand-maintained
# artifact drifted from reality with nothing checking it, and sudo.md's guard
# note is the same shape: hand-written prose asserting specific facts about
# guard behaviour.
#
# WHAT IS PINNED:
#   1  the guard note blocks exist and parse (a deleted note is loud, not silent)
#   2  both rule tags are named in the doc AND exist in guard-destructive.sh
#   3  the rm guard's trigger is config-only and defaults to `repo` — so the
#      write guard's zero-managed-worktree carve-out is not reintroduced here
#   4  a fully-resolved literal $DROPIN does not escape either (it just changes
#      which rule fires)
#   5  the per-call-site consequences and the operator remedy (a LITERAL path)
#   6  behaviour: the five rm shapes read out of sudo.md's own fences, the
#      literal out-of-repo target, the multi-line blocks as they really appear,
#      the write/rm asymmetry at zero managed worktrees, and the rmScope=off
#      opt-out (repo#1465 grew the count from four to five: a legacy file is
#      retired after its replacement is verified)
#   7  behaviour (repo#252): the note's "stays installed" claim about a denied
#      rollback, exercised instead of reasoned — sudo.md's real `rollback`
#      function is driven through the real hook AND through a gate that models
#      Claude Code's handling of the verdict, against a stand-in drop-in:
#      denied, the unverified grant survives; (the control that makes that
#      non-vacuous) the identical function with rmScope=off removes it, and
#      restores replaced content when there is any. Plus the two consequences
#      that only show up once it is run — the deny blocks the whole call, so
#      the function's own messages never appear, and stranding requires the
#      copy to have landed in an earlier, separate call.
#   8  the whole write flow AS THE DOC SAYS TO SEND IT (helpers fence + step 6
#      fence in ONE call) is denied before anything is written, with zero
#      managed worktrees and with one present alike; so is --remove's
#      deletion call.
#   9  every rm call sits where the rm-scope guard looks — at the start of its
#      own line, outside a `case` body. The guard does not scan case branches
#      or the head of an `if`/`while`, so an rm written there would slip past
#      the very guard this note promises (observed on the guard, section 9).
#
# REFLOW-PROOFING: every prose assertion runs against a FLATTENED copy of the
# note — blockquote markers stripped, lines folded to one, whitespace squeezed.
# The note is a hard-wrapped `>` blockquote, so a claim like "in this file, are
# denied inside a Loom-managed repo session" spans a line break in the source
# and a naive line-based grep would miss it. This matters in both directions:
# it is why section 1 asserts a deliberately break-spanning needle as a
# self-check on the flattener, and it is why re-wrapping the note cannot fail
# this suite. (Discovered the hard way during repo#249: a `sed`-based fault
# injection silently did not apply because the target phrase wrapped, and the
# suite stayed green for the wrong reason — a FALSE NEGATIVE, the worst
# possible outcome for a drift check.) The tolerance boundary is deliberate:
# re-wrapping at WORD boundaries cannot fail this suite, but a wrap that splits
# a backticked token (`worktree-write-confinement-\nunresolved-var`) does fail —
# that is not a reflow, it changes the rendered code span.
#
# SCOPE DECISION: this suite deliberately does NOT verify any `line ~NNN`
# citation in the note. repo#250 raised exactly that drift risk and repo#255
# resolved it by REMOVING the citations in favour of step/role references
# ("step 3's `--remove`", "this step's rollback") — which is what the prose
# assertions below key on. If a future edit reintroduces line numbers, pinning
# them is a separate concern from this suite's claims.
#
# Verified by fault injection in BOTH directions before landing (repo#246's
# rule: a check must be proven to fail, not trusted because it passes). Each row
# was applied to a scratch copy of commands/ + hooks/, run, then reverted —
# most recently for repo#1465, which rewrote the fences the behaviour sections
# drive and grew the rm count from four to five:
#
#   doc side   flip the WRAPPED "defaults to `repo`" claim to `off`      1 fail
#   doc side   delete the whole step 6 guard note blockquote          37 fails
#   doc side   rewrite the uninstall remedy to the `"$DROPIN"` form     1 fail
#   doc side   add a sixth `rm` to a fence ("all five" claim)           2 fails
#   doc side   move one rm into a `case` body (section 9)               1 fail
#   doc side   move one rm behind an `if` keyword (section 9)           3 fails
#   doc side   drop the `rm-scope-outside-repo` tag name from the note   1 fail
#   doc side   move `rollback()` into a fence of its own                5 fails
#   doc side   soften "Send the whole fence as ONE Bash call"           1 fail
#   guard side rm_scope_repo_enabled() forced false (guard narrowed)    25 fails
#   guard side rename the rm-scope-unresolved-var tag in the guard      13 fails
#   control    re-wrap the WHOLE note to 95 cols (pure reflow)           0 fails
#
# (The counts are for the repo#1465 shape of the fences and the note; the
# control was re-run too. Wrapping for that control must break on WORD
# boundaries only — a wrapper that also breaks on hyphens splits
# `guard-destructive.sh` mid-token and legitimately goes red, which is the
# documented tolerance boundary, not a flattener bug.)
#
# The "pure reflow" row is the point of the flattening: it must NOT go red.
# The "uninstall remedy" row is why both remedy sites are asserted separately —
# a single "appears somewhere" check stayed green through that injection.
# The "rm_scope_repo_enabled() forced false" row is also what proves section 8
# is not vacuously green: with the guard narrowed, the rollback is allowed
# through, the stand-in drop-in is deleted, and every "stays installed"
# assertion goes red — i.e. the section fails exactly when the note's claim
# stops being true, which is the only reason to have it.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
SUDO_MD="$REPO_ROOT/commands/repo/sudo.md"
GUARD="$REPO_ROOT/hooks/repo/guard-destructive.sh"

# Every case here is unconditional — nothing in this suite is environment- or
# version-gated — so SKIP (defined below via the shared helpers) stays 0. The
# column is kept because run.sh's delegated-suite plumbing parses the shared
# `Skipped:` summary line when present.

for f in "$SUDO_MD" "$GUARD"; do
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

# fence <regex on the fence's first line> -> that bash fence of sudo.md, as
# written (indented fences included). The behaviour sections drive the doc's
# real text, never a copy.
fence() {
    awk -v first="$1" '
        /^[[:space:]]*```bash[[:space:]]*$/ { inf = 1; buf = ""; next }
        /^[[:space:]]*```[[:space:]]*$/ { if (inf) { if (buf ~ first) { print buf; exit }; inf = 0 }; next }
        inf { buf = buf $0 "\n" }
    ' "$SUDO_MD"
}
F_HELPERS="$(fence '^ *# repo-sudo helpers ')"
F_INSTALL="$(fence '^ *# repo-sudo install ')"
F_REMOVE="$(fence '^ *# repo-sudo remove [(]2/2[)] ')"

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
echo "1. The guard note blocks exist and flatten correctly"
# ---------------------------------------------------------------------------
# Everything downstream reads these two blocks. If either goes missing the
# assertions must go RED — never vacuously pass against an empty haystack, which
# is exactly the "deleted note, green suite" failure this file exists for.

# Step 6's consolidated guard note: the blockquote opening with "Guard note —
# these two writes", up to the first line that leaves the blockquote.
NOTE_RAW="$(awk '
    /^>[[:space:]]*\*\*Guard note — these two writes/ { f = 1 }
    f { if ($0 !~ /^>/) exit; print }
' "$SUDO_MD")"
# Step 4's short pointer note.
STEP4_RAW="$(awk '
    /^>[[:space:]]*\*\*Guard note\*\*:/ { f = 1 }
    f { if ($0 !~ /^>/) exit; print }
' "$SUDO_MD")"

NOTE="$(flatten "$NOTE_RAW")"
STEP4="$(flatten "$STEP4_RAW")"

if [[ -n "$NOTE_RAW" ]]; then
    ok "step 6 carries a consolidated guard note blockquote"
else
    no "step 6 carries a consolidated guard note blockquote" \
        "no '> **Guard note — these two writes' blockquote in $SUDO_MD"
fi
if [[ -n "$STEP4_RAW" ]]; then
    ok "step 4 (--remove) carries its own guard note blockquote"
else
    no "step 4 (--remove) carries its own guard note blockquote" \
        "no '> **Guard note**:' blockquote in $SUDO_MD"
fi
for name in F_HELPERS F_INSTALL F_REMOVE; do
    eval "text=\${$name}"
    if [[ -n "$text" ]]; then
        ok "$name is extracted from sudo.md"
    else
        no "$name is extracted from sudo.md" "no bash fence with its tag comment"
    fi
done

# Self-check on the flattener itself: this needle spans a hard line break in the
# source AND crosses a blockquote marker, so it can only match after flattening.
# If flatten() ever stops stripping/folding, this fails and every prose
# assertion below is known to be untrustworthy rather than silently weakened.
assert_contains "flattened note joins across a hard-wrapped line + '>' marker" \
    "$NOTE" "in this file, are denied inside a Loom-managed repo session"

# ---------------------------------------------------------------------------
echo ""
echo "2. Both rule tags are named in the doc AND exist in the guard"
# ---------------------------------------------------------------------------
# The tags are the doc's most checkable claim: they name specific deny sites in
# guard-destructive.sh. Asserting them in BOTH places is what makes this a
# cross-check rather than a restatement of the prose.

assert_contains "note names the rm-scope-unresolved-var tag" \
    "$NOTE" 'tag `rm-scope-unresolved-var`'
assert_contains "note names the rm-scope-outside-repo rule" \
    "$NOTE" '`rm-scope-outside-repo`'
assert_contains "note names the write guard's worktree-write-confinement-unresolved-var tag" \
    "$NOTE" 'tag `worktree-write-confinement-unresolved-var`'
assert_contains "note attributes both tags to hooks/repo/guard-destructive.sh" \
    "$NOTE" '`hooks/repo/guard-destructive.sh`'

assert_guard_defines "guard-destructive.sh really denies with rm-scope-unresolved-var" \
    'deny .*"rm-scope-unresolved-var"'
assert_guard_defines "guard-destructive.sh really denies with rm-scope-outside-repo" \
    'deny .*"rm-scope-outside-repo"'
assert_guard_defines "guard-destructive.sh really denies with worktree-write-confinement-unresolved-var" \
    'deny .*"worktree-write-confinement-unresolved-var"'

# ---------------------------------------------------------------------------
echo ""
echo "3. The rm guard's trigger is config-only and defaults to repo"
# ---------------------------------------------------------------------------
# This is the claim that most needs pinning. The write guard has a real
# zero-managed-worktree carve-out; the rm guard does not. A future edit that
# "tidies" the note by extending the carve-out to both guards would tell an
# operator the rm denials go away outside a Loom checkout — they don't.

assert_contains "note names rm_scope_repo_enabled() as the trigger" \
    "$NOTE" '`rm_scope_repo_enabled()`'
assert_contains "note states the rm trigger checks config only" \
    "$NOTE" 'checks **config only**'
assert_contains "note names the guards.rmScope config knob" \
    "$NOTE" '`guards.rmScope`'
assert_contains "note names the LOOM_RM_SCOPE env knob" \
    "$NOTE" '`LOOM_RM_SCOPE`'
assert_contains "note names the REPO_RM_SCOPE env knob" \
    "$NOTE" '`REPO_RM_SCOPE`'
assert_contains "note states the rm trigger defaults to repo" \
    "$NOTE" 'defaults to `repo`'
assert_contains "note states the zero-managed-worktree escape hatch does NOT apply to rm" \
    "$NOTE" 'zero-managed-worktree escape hatch above does NOT apply to it'
assert_contains "note states a host session avoids the write denials but not the rm denials" \
    "$NOTE" 'avoids the write denials above but does **not** avoid these `rm` denials'
# The contrast side: the write guard's trigger IS worktree-conditional, and the
# note says so. Without this, "config only" reads as a claim about both guards.
assert_contains "note states the write deny is keyed to any managed worktree existing" \
    "$NOTE" 'keyed to whether **any** managed worktree exists in the repository'
assert_contains "note states the write guard fails open with zero managed worktrees" \
    "$NOTE" 'With zero managed worktrees the write guard fails open'

assert_guard_defines "guard-destructive.sh really defines rm_scope_repo_enabled()" \
    '^rm_scope_repo_enabled\(\)'

# ---------------------------------------------------------------------------
echo ""
echo "4. A resolved literal \$DROPIN does not escape — it changes which rule fires"
# ---------------------------------------------------------------------------
# The tempting "fix" for these denials is to make the guard resolve $DROPIN.
# The note explains why that is not a fix; if the explanation is dropped, the
# next reader re-derives the wrong conclusion.

assert_contains "note gives the resolved literal path" \
    "$NOTE" '`/etc/sudoers.d/repo-sudo-<hex-login>`'
assert_contains "note states the resolved path is outside the repo under any resolution" \
    "$NOTE" 'outside the repo under *any* resolution and would still be denied'
assert_contains "note states resolution only changes which rule fires" \
    "$NOTE" 'only changes which rule fires, not the outcome'
assert_contains "note rejects an /etc/sudoers.d allowlist entry as the remedy" \
    "$NOTE" 'would require an `/etc/sudoers.d` allowlist entry'

# ---------------------------------------------------------------------------
echo ""
echo "5. Per-call-site consequences and the operator remedy"
# ---------------------------------------------------------------------------
# The consequences are the operator-visible half: --remove silently cannot
# finish, and a failed rollback strands a live sudoers drop-in. Both must stay
# stated, and the remedy must use a LITERAL path (a remedy spelled "$DROPIN"
# would be denied by the same guard it is meant to route around).

assert_contains "note states --remove cannot complete automatically" \
    "$NOTE" '`--remove` cannot complete automatically'
assert_contains "note states a denied rollback leaves the drop-in installed" \
    "$NOTE" 'the drop-in stays installed'
assert_contains "note flags the rollback as the serious case" \
    "$NOTE" 'the serious case'
assert_contains "note characterises the \$TMP cleanup denials as low-stakes" \
    "$NOTE" 'low-stakes'
# BOTH remedy sites are asserted separately, on purpose: a single "does the
# literal path appear anywhere" check stayed green when one of the two remedies
# is rewritten to `sudo rm -f "$DROPIN"` (verified by fault injection — that is
# exactly what happened on the first attempt).
assert_contains "uninstall remedy uses a literal path, not \$DROPIN" \
    "$NOTE" 'run `sudo rm -f /etc/sudoers.d/repo-sudo-<hex-login>`, then `sudo visudo -c` to confirm the removal'
assert_contains "rollback remedy uses a literal path, not \$DROPIN" \
    "$NOTE" 'then `sudo rm -f /etc/sudoers.d/repo-sudo-<hex-login>` by hand to remove the stranded file'
assert_contains "note forbids disabling the guards to push the delete through" \
    "$NOTE" 'disabling `guards.worktreeIsolation` / `guards.rmScope`'
assert_contains "note forbids hardcoding a predictable temp path" \
    "$NOTE" 'Do not "fix" the write side by hardcoding a predictable temp path'
assert_contains "note says the read-only fences are denied in a managed checkout too" \
    "$NOTE" 'even the read-only fences are denied'

# Step 4's note must both state the denial and point at step 6 — a bare "see
# below" (or a broken anchor) is how the consolidated note gets orphaned.
assert_contains "step 4 note states the denial under default guards.rmScope=repo" \
    "$STEP4" 'default `guards.rmScope=repo`'
assert_contains "step 4 note cross-references step 6's consolidated note" \
    "$STEP4" '(#6-confirm-then-write--validate--verify--roll-back)'

# ---------------------------------------------------------------------------
echo ""
echo "6. Behaviour: the five rm calls read out of sudo.md's own fences"
# ---------------------------------------------------------------------------
# Read the rm invocations from the document rather than restating them, so
# adding a sixth rm (or rewording one) is caught instead of silently uncovered.
# The count is itself the check on the note's "all five `rm` calls" claim.

FENCES="$(awk '
    /^[[:space:]]*```bash[[:space:]]*$/ { f = 1; next }
    /^[[:space:]]*```[[:space:]]*$/     { f = 0; next }
    f { print }
' "$SUDO_MD")"

RM_LINES=()
while IFS= read -r _line; do
    [[ -n "$_line" ]] && RM_LINES+=("$_line")
done < <(printf '%s\n' "$FENCES" | sed -e 's/^[[:space:]]*//' | grep -E '^(sudo[[:space:]]+)?rm[[:space:]]')

assert_eq "sudo.md's bash fences contain exactly 5 rm calls (the note's claim)" \
    "5" "${#RM_LINES[@]}"

if [[ ${#RM_LINES[@]} -eq 0 ]]; then
    no "each documented rm call is denied by the real guard" \
        "no rm invocations extracted from sudo.md's bash fences — extraction is stale"
else
    for _rm in "${RM_LINES[@]}"; do
        assert_deny_tag "documented rm denies (rm-scope-unresolved-var): $_rm" \
            "rm-scope-unresolved-var" "$REPO_ROOT" "$_rm"
    done
fi

# The note does not just count the rm calls, it names each target. The five it
# names must be the five the fences hold — a target renamed in a fence without
# the note following is the drift this suite exists for.
rm_shape() {   # <rm line> -> "<sudo >\"$VAR\"": the part the note spells out
    printf '%s\n' "$1" | sed -E 's/^(sudo[[:space:]]+)?rm[[:space:]]+-f[[:space:]]+("\$[A-Za-z_]+").*/\1\2/'
}
FENCE_TARGETS="$(for _rm in "${RM_LINES[@]}"; do rm_shape "$_rm"; done | sort)"
NOTE_PARA="${NOTE#*All five \`rm\` calls in this file}"
NOTE_PARA="${NOTE_PARA%%A separate guard*}"
NOTE_TARGETS="$(printf '%s\n' "$NOTE_PARA" \
    | grep -oE '`(sudo rm -f|rm -f) "\$[A-Za-z_]+"`' \
    | sed -E 's/^`(sudo )?rm -f ("\$[A-Za-z_]+")`$/\1\2/' | sort)"
assert_eq "the five rm targets the note names are the five the fences hold" \
    "$FENCE_TARGETS" "$NOTE_TARGETS"
assert_contains "note claims all five rm calls are denied" "$NOTE" 'all five `rm` calls in this file'

# ---------------------------------------------------------------------------
echo ""
echo "7. Behaviour: literal target, multi-line forms, asymmetry, opt-out"
# ---------------------------------------------------------------------------

# 7a. The fully-resolved literal target the note says would "still be denied,
# just by the ordinary out-of-repo rule". Asserting the TAG is what proves the
# note's claim about WHICH rule fires, not merely that something denied.
assert_deny_tag "literal /etc/sudoers.d/repo-sudo-<hex> denies (rm-scope-outside-repo)" \
    "rm-scope-outside-repo" "$REPO_ROOT" 'sudo rm -f /etc/sudoers.d/repo-sudo-616c696365'
assert_deny_tag "literal legacy /etc/sudoers.d/<user>-nopasswd denies (rm-scope-outside-repo)" \
    "rm-scope-outside-repo" "$REPO_ROOT" 'sudo rm -f /etc/sudoers.d/alice-nopasswd'

# 7b. The blocks as they REALLY appear — multi-line, not bare one-liners.
# Same-command resolution does not rescue them: the surrounding commands do
# not make $DROPIN or $TMP resolvable. test-guard-destructive.sh's repo#248
# pair covers the one-line shapes only, so these are the forms that would be
# missed if the guard's multi-line segmentation regressed.
ROLLBACK_FN="$(printf '%s\n' "$F_INSTALL" | awk '
    /^rollback\(\) \{/ { f = 1 }
    f { print; if ($0 ~ /^\}/) exit }
')"
if [[ -n "$ROLLBACK_FN" ]]; then
    assert_deny_tag "the rollback function's definition denies (rm-scope-unresolved-var)" \
        "rm-scope-unresolved-var" "$REPO_ROOT" "$ROLLBACK_FN"
else
    no "the rollback function's definition denies (rm-scope-unresolved-var)" \
        "could not extract the 'rollback() { ... }' definition from the step 6 fence"
fi

VALIDATE_BLOCK="$(printf '%s\n' "$F_INSTALL" | awk '
    /^[[:space:]]*if ! sudo visudo -cf "\$TMP"; then$/ { f = 1 }
    f { print; if ($0 ~ /^[[:space:]]*fi$/) exit }
')"
if [[ -n "$VALIDATE_BLOCK" ]]; then
    assert_deny_tag "multi-line validation-failure cleanup block denies (rm-scope-unresolved-var)" \
        "rm-scope-unresolved-var" "$REPO_ROOT" "$VALIDATE_BLOCK"
else
    no "multi-line validation-failure cleanup block denies (rm-scope-unresolved-var)" \
        "could not extract the 'if ! sudo visudo -cf \"\$TMP\"; then ... fi' block from $SUDO_MD"
fi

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
echo "8. Behaviour: a denied rollback really does strand the drop-in (repo#252)"
# ---------------------------------------------------------------------------
# The note's most consequential claim — "the drop-in stays installed" when the
# rollback is denied — was reasoned from how sudoers.d and the guard work and
# never exercised (repo#252). It is the one claim an operator ACTS on, since it
# tells them a live root grant is sitting in /etc/sudoers.d/ and must be removed
# by hand, so "nobody has run this" is the wrong state for it to be in.
#
# WHAT IS REPRODUCED HERE, AND WHAT IS NOT. The note's claim is conditional:
# *given* that a post-write check fails, a denied rollback leaves the new
# drop-in installed. This section reproduces the consequent end to end and
# takes the antecedent as given (a shimmed `visudo -c` that exits non-zero,
# which is what `repo_sudo_chain` is looking at when it reports anything but
# `included`). It deliberately does NOT try to produce the real divergence on
# a host: that means installing a real drop-in, i.e. risking `sudo` on the
# machine — the exact hazard repo#252 says not to trigger. (That the
# antecedent is real is shown elsewhere, against captured visudo output:
# commands/repo/tests/test-sudo-policy-verification.sh drives this same
# rollback through a chain that does not list the file, and through a policy
# listing in which a later rule takes the grant back.) Nothing here reads,
# writes, or removes anything under /etc; the `sudo` shim below refuses
# outright if it is handed a real system path, so that constraint is
# enforced, not just intended.
#
# HOW IT IS EXERCISED. `gate_run` models what Claude Code actually does with the
# hook's verdict: on `deny` the tool call is blocked and the command NEVER runs;
# otherwise it runs. Every case drives the SAME text — sudo.md's real
# `rollback` function, extracted above byte-for-byte, followed by its caller's
# `exit 1` — against the SAME freshly-installed stand-in, with the state the
# fence would hold at that point supplied through the execution environment.
# The only variable is the guard's verdict:
#
#   default `guards.rmScope=repo`  -> deny  -> nothing runs -> file SURVIVES
#   `REPO_RM_SCOPE=off` (opt-out)  -> allow -> it runs      -> fresh: DELETED
#                                                             replaced: OLD CONTENT BACK
#
# The second case is what makes the first non-vacuous: the identical text does
# remove the file when it is allowed to run, so "the file is still there" in
# the first case is caused by the denial and by nothing else.
#
# WHY BOTH CASES RUN IN THE ZERO-WORKTREE REPO. The rollback also *writes* — a
# scope change that failed is put back with `sudo tee` — so at a cwd with a
# managed worktree the write guard would deny the control call too, and the
# control would prove nothing. With zero managed worktrees the write guard
# fails open (section 7c) and `REPO_RM_SCOPE=off` switches the rm rule off:
# the guard's verdict is then the only difference between the two runs, and in
# the default posture the denial is unambiguously the rm rule's.
SHIM_BIN="$SCRATCH/shims"
mkdir -p "$SHIM_BIN"
cat > "$SHIM_BIN/sudo" <<'SHIM'
#!/usr/bin/env bash
# Test shim: runs the wrapped command UNPRIVILEGED. The tripwire comes first —
# this harness must never touch real host policy, so a real system path is a
# hard refusal rather than something to escalate.
for _a in "$@"; do
    case "$_a" in
        /etc/*|/private/etc/*)
            echo "TEST SHIM REFUSED: real system path in sudo args: $_a" >&2
            exit 99
            ;;
    esac
done
# root can overwrite a 0440 file; this shim cannot, so lend the stand-in's
# owner write permission first
if [ "${1:-}" = tee ] && [ -e "${2:-}" ] && [ ! -w "${2:-}" ]; then
    chmod u+w "$2"
fi
exec "$@"
SHIM
cat > "$SHIM_BIN/visudo" <<'SHIM'
#!/usr/bin/env bash
# Test shim: stands in for the post-write full-chain check FAILING, which is
# the precondition of the rollback under test. Reads and writes nothing.
echo "visudo: simulated full-chain failure (test shim)" >&2
exit 1
SHIM
chmod +x "$SHIM_BIN/sudo" "$SHIM_BIN/visudo"

DROPIN_STANDIN="$SCRATCH/fake-sudoers.d/repo-sudo-616c696365"
mkdir -p "$(dirname "$DROPIN_STANDIN")"
NEW_CONTENT='# Installed by /repo:sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md
# repo-sudo-owner: 616c696365
alice ALL=(ALL) NOPASSWD: ALL'
OLD_CONTENT='# Installed by /repo:sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md
# repo-sudo-owner: 616c696365
alice ALL=(ALL) NOPASSWD: /usr/bin/pkill'
install_standin() {
    # rm first: the stand-in is left at 0440 like a real drop-in, so a second
    # `>` redirect onto a surviving file would fail with "Permission denied"
    # and quietly reuse the previous run's file.
    rm -f "$DROPIN_STANDIN"
    printf '%s\n' "$NEW_CONTENT" > "$DROPIN_STANDIN"
    chmod 440 "$DROPIN_STANDIN"
}

# gate_run <cwd> <command> [ENV=VAL ...]
# Guard verdict first, then the consequence — deny blocks the call outright.
# Sets GATE_EXECUTED (0/1), GATE_STATUS (the command's status; 1 for a blocked
# call, as Claude Code reports a blocked tool call as an error) and GATE_OUTPUT
# (merged stdout+stderr; empty when blocked, since nothing ran).
#
# GATE_EXEC_ENV (array of NAME=VAL) is applied to the EXECUTED command only,
# never to the guard's view of it: it models shell state the call inherits
# from an earlier, separate call, which the guard cannot see in the command
# text it classifies.
GATE_EXECUTED=0
GATE_STATUS=0
GATE_OUTPUT=""
GATE_EXEC_ENV=()
gate_run() {
    local cwd="$1" cmd="$2"; shift 2
    guard_run "$cwd" "$cmd" "$@"
    if [[ "$GUARD_DECISION" == "deny" ]]; then
        GATE_EXECUTED=0
        GATE_STATUS=1
        GATE_OUTPUT=""
        return 0
    fi
    GATE_EXECUTED=1
    GATE_OUTPUT="$(cd "$cwd" && env ${GATE_EXEC_ENV[@]+"${GATE_EXEC_ENV[@]}"} \
        PATH="$SHIM_BIN:$PATH" bash -c "$cmd" 2>&1)"
    GATE_STATUS=$?
}

# The real rollback, byte-for-byte, with the fence's state supplied by the
# EXECUTION environment (GATE_EXEC_ENV), not bound in the command text.
#
# Why not bind it in the same command string (the earlier form of this case):
# since repo#581 the guard ports Loom's rm_scope_literal_same_command_resolve,
# which resolves `NAME=<absolute literal>; rm "$NAME"` and judges the resolved
# path exactly like a literal `rm` target. A same-command binding to this
# scratch stand-in (an in-scope /tmp path) is therefore — correctly — judged
# like `sudo rm -f /tmp/.../alice-nopasswd`, which rmScope=repo has always
# allowed; the binding would test the stand-in's location, not the rollback.
# The note's real situation is the rollback running in a call that does NOT
# bind DROPIN in its own text (sudo.md's binding is
# `DROPIN="${REPO_SUDO_DIR}/repo-sudo-${LOGIN_HEX}"`, which is not a literal
# and is never resolved; and the real /etc path is outside the repo under any
# resolution — both pinned below in 8e). Supplying the state through the
# execution environment reproduces exactly that: the guard classifies the
# unchanged text, and the executed `rm` can only ever name this stand-in.
if [[ -z "$ROLLBACK_FN" ]]; then
    no "denied rollback strands the stand-in drop-in" \
        "could not extract the rollback function from $SUDO_MD to drive this case"
    no "allowed rollback (rmScope=off control) removes the stand-in drop-in" \
        "the control case cannot run either"
    no "allowed rollback restores replaced content" "the control case cannot run either"
else
    ROLLBACK_CALL="${ROLLBACK_FN}
rollback \"verification failed\"
exit 1"
    GATE_EXEC_ENV=("DROPIN=$DROPIN_STANDIN" "LEGACY_DROPIN=$SCRATCH/fake-sudoers.d/none"
        "WROTE=yes" "PREV=" "LEG_PREV=")

    # 8a. Default posture, fresh install: the guard denies, so nothing runs and
    # the drop-in is still installed afterwards. This IS the note's claim.
    install_standin
    gate_run "$NOWT_REPO" "$ROLLBACK_CALL"
    assert_eq "denied rollback: guard verdict is deny" "deny" "$GUARD_DECISION"
    case "$GUARD_TAG" in
        rm-scope-unresolved-var | rm-scope-outside-repo)
            ok "denied rollback: denial comes from an rm-scope rule ($GUARD_TAG)" ;;
        *)
            no "denied rollback: denial comes from an rm-scope rule" \
                "got tag [${GUARD_TAG:-<none>}], want rm-scope-unresolved-var or rm-scope-outside-repo" ;;
    esac
    assert_eq "denied rollback: nothing of the call executes" "0" "$GATE_EXECUTED"
    if [[ -f "$DROPIN_STANDIN" ]]; then
        ok "denied rollback: the drop-in stays installed (file still present)"
        assert_eq "denied rollback: the stranded drop-in is byte-for-byte unchanged" \
            "$NEW_CONTENT" "$(cat "$DROPIN_STANDIN")"
    else
        no "denied rollback: the drop-in stays installed (file still present)" \
            "stand-in is GONE after a denied call — the note's 'stays installed' claim would be wrong"
        no "denied rollback: the stranded drop-in is byte-for-byte unchanged" \
            "stand-in is GONE, nothing to compare"
    fi
    # The deny blocks the WHOLE call, so the re-check, the rm, the function's
    # messages and the caller's `exit 1` all never happen.
    if [[ "$GATE_OUTPUT" == *"verification failed"* || "$GATE_OUTPUT" == *"ROLLBACK"* ]]; then
        no "denied rollback: the function's own messages never appear" \
            "got output [$GATE_OUTPUT] — a blocked call should produce none of its output"
    else
        ok "denied rollback: the function's own messages never appear"
    fi

    # 8b. Control — same text, same file, guard opted out. If this does not go
    # green, 8a proves nothing: it would mean the rollback cannot delete the
    # file under any verdict.
    install_standin
    gate_run "$NOWT_REPO" "$ROLLBACK_CALL" REPO_RM_SCOPE=off
    assert_eq "rmScope=off control: guard verdict is allow" "allow" "$GUARD_DECISION"
    assert_eq "rmScope=off control: the rollback executes" "1" "$GATE_EXECUTED"
    if [[ -f "$DROPIN_STANDIN" ]]; then
        no "rmScope=off control: the same rollback DOES delete the drop-in" \
            "stand-in survived an ALLOWED run — the deny in 8a is not what saved it, and 8a is vacuous"
    else
        ok "rmScope=off control: the same rollback DOES delete the drop-in"
    fi
    assert_eq "rmScope=off control: the call exits non-zero as documented" "1" "$GATE_STATUS"
    assert_contains "rmScope=off control: the rollback emits its failure message" \
        "$GATE_OUTPUT" "verification failed"

    # 8b'. A scope change that failed verification: denied, the NEW (unverified)
    # grant stays in place of the old one; allowed, the previous content is put
    # back exactly.
    install_standin
    GATE_EXEC_ENV=("DROPIN=$DROPIN_STANDIN" "LEGACY_DROPIN=$SCRATCH/fake-sudoers.d/none"
        "WROTE=yes" "PREV=$OLD_CONTENT" "LEG_PREV=")
    gate_run "$NOWT_REPO" "$ROLLBACK_CALL"
    assert_eq "denied restore: the unverified replacement stays" "deny" "$GUARD_DECISION"
    assert_eq "…byte-for-byte as written by the failed change" "$NEW_CONTENT" "$(cat "$DROPIN_STANDIN")"
    gate_run "$NOWT_REPO" "$ROLLBACK_CALL" REPO_RM_SCOPE=off
    assert_eq "rmScope=off control: the previous grant is restored exactly" "$OLD_CONTENT" "$(cat "$DROPIN_STANDIN")"
    assert_eq "…at mode 0440" "440" "$(stat -c %a "$DROPIN_STANDIN" 2>/dev/null || stat -f %Lp "$DROPIN_STANDIN")"
fi

# 8c. The stranding state needs the copy to have happened in an EARLIER,
# SEPARATE call. That is exactly what the doc forbids: step 6 says to send the
# helper fence and the install fence together as ONE Bash call, and the same rm
# rule then denies that call — before the `sudo cp`, which 8a showed means it
# does not run — so nothing is installed and there is nothing to strand. Both
# surfaces of the asymmetry are covered: zero managed worktrees (the write
# guard fails open, so the deny is unambiguously the rm rule) and a worktree
# present. Classified only, never executed: the fence's own $DROPIN resolves
# to a real /etc/sudoers.d path, so running it is off the table.
INSTALL_CALL="$F_HELPERS
$F_INSTALL"
REMOVE_CALL="$F_HELPERS
$F_REMOVE"
assert_deny_tag "step 6 as the doc says to send it (helpers + fence, ONE call) denies before the cp at zero worktrees (rm-scope-unresolved-var)" \
    "rm-scope-unresolved-var" "$NOWT_REPO" "$INSTALL_CALL"
assert_deny_tag "…and with a managed worktree present" \
    "rm-scope-unresolved-var" "$WT_REPO" "$INSTALL_CALL"
assert_deny_tag "step 4's deletion call (helpers + fence, ONE call) denies before the rm at zero worktrees (rm-scope-unresolved-var)" \
    "rm-scope-unresolved-var" "$NOWT_REPO" "$REMOVE_CALL"

# 8e. Same-command binding boundary (repo#581). Classified only, never
# executed. The literal resolver must not rescue the REAL rollback: sudo.md's
# own `${LOGIN_HEX}` binding is not a literal (stays rm-scope-unresolved-var),
# and a literal /etc/sudoers.d binding resolves to a path that is outside the
# repo, so the ordinary out-of-repo rule fires — section 4's "only changes
# which rule fires, not the outcome". The in-scope stand-in binding is the one
# shape the resolver admits, and it is pinned as such so a future change to
# that allowance is a visible decision here rather than a silent drift in 8a.
if [[ -n "$ROLLBACK_FN" ]]; then
    assert_deny_tag "rollback with sudo.md's own DROPIN binding still denies (rm-scope-unresolved-var)" \
        "rm-scope-unresolved-var" "$REPO_ROOT" \
        "REPO_SUDO_DIR=/etc/sudoers.d
DROPIN=\"\${REPO_SUDO_DIR}/repo-sudo-\${LOGIN_HEX}\"
$ROLLBACK_CALL"
    assert_deny_tag "rollback with a literal /etc/sudoers.d DROPIN binding denies (rm-scope-outside-repo)" \
        "rm-scope-outside-repo" "$REPO_ROOT" \
        "DROPIN=\"/etc/sudoers.d/repo-sudo-616c696365\"
$ROLLBACK_CALL"
    assert_decision "rollback with an in-scope /tmp stand-in binding is judged like the literal (allow, #581)" \
        "allow" "$NOWT_REPO" \
        "DROPIN=\"$DROPIN_STANDIN\"
$ROLLBACK_CALL"
else
    no "same-command binding boundary for the rollback" \
        "could not extract the rollback function from $SUDO_MD"
fi

# 8d. The prose side of what 8a/8c just established. The note must say the deny
# blocks the whole call (not merely the rm), must cite the suite that exercises
# it, and must keep the "earlier, separate call" precondition and the ONE-call
# instruction — otherwise a reader re-derives the old, wrong "the command
# reports failure and exits non-zero" reading, or splits the fence and strands
# a file. It must also stay honest about the triggers: repo#1465 reproduces
# them against captured sudo output, so the note no longer marks them
# "unreproduced" — it names where they are reproduced instead.
assert_contains "note states the deny blocks the whole Bash call" \
    "$NOTE" 'the deny blocks the whole Bash call'
assert_contains "note states the fence's own exit 1 does not run either" \
    "$NOTE" "not the fence's own \`exit 1\`"
assert_contains "note cites the suite that exercises the stranding claim" \
    "$NOTE" '`commands/repo/tests/test-sudo-rm-guard-contract.sh`'
assert_contains "note states stranding needs an earlier, separate call" \
    "$NOTE" 'earlier, separate** call'
assert_contains "note instructs sending the whole fence as ONE Bash call" \
    "$NOTE" 'Send the whole fence as ONE Bash call'
assert_contains "note names the suite that reproduces the rollback triggers" \
    "$NOTE" '`commands/repo/tests/test-sudo-policy-verification.sh`'
assert_not_contains "note no longer marks the trigger unreproduced" \
    "$NOTE" 'That trigger is the unreproduced part'

# ---------------------------------------------------------------------------
echo ""
echo "9. Every rm call sits where the rm-scope guard looks"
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
