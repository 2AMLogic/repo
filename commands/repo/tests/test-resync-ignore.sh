#!/usr/bin/env bash
# Test suite for the repo-owned pin list — `.claude/skills/repo/resync-ignore`,
# requirement C10 of INSTALLER-CONTRACT.md (repo#511).
#
# Usage: ./commands/repo/tests/test-resync-ignore.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-resync-installed.sh (whose fixture
# builders this mirrors): pure bash, no framework, PASS/FAIL/SKIP/TOTAL counters
# and a summary block. `pnpm test` delegates to this file via
# hooks/repo/tests/run.sh.
#
# WHY THIS FILE EXISTS. The mechanism under test exists because ONE consumer
# (2AMLogic/2am, private) lost the SAME customization four separate times over a
# few months — a subsection of the installed `.claude/commands/repo/scrub.md`
# wiring in a repo-local allowlist-drift check:
#
#   2am#463                      script written, subsection added to scrub.md
#   2am#593                      found unwired
#   2am#594                      subsection re-added
#   Repo Skills v0.10.0->v0.11.12  gone
#   2am#775 / #776               re-added, plus a regression test
#   v0.12.2 / v0.14.0 reinstalls gone again
#   2am#1596                     wiring moved out of scrub.md entirely
#
# Four regressions, zero of them caught by a test in THIS repo, because the
# thing that broke was an absence: install.sh rendered over every destination
# unconditionally and resync-installed.sh did the same on every refresh. So this
# suite's central assertion is not "the ignore file parses" — it is the
# end-to-end scenario above: a consumer's edit to an installed file, pinned,
# survives BOTH a reinstall and a resync byte-for-byte.
#
# Every case that asserts survival is paired with a POSITIVE CONTROL asserting
# the same edit is clobbered WITHOUT the pin. A survival test that passes
# because the writer never ran (a broken fixture, a silently-failing install)
# would otherwise be indistinguishable from the mechanism working.
#
# Every fixture lives under a scratch dir with HOME redirected, so nothing here
# can touch the developer's real repos or shell rc files.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
RESYNC_SRC="$REPO_ROOT/scripts/repo/resync-installed.sh"
IGNORE_LIB="$REPO_ROOT/lib/resync-ignore.sh"
IGNORE_REL=".claude/skills/repo/resync-ignore"
REPO_IGNORE_REL=".repo/resync-ignore"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see lib/assert.sh (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"
# Fixture hermeticity (repo#518): a Loom-dispatched session overrides
# core.hooksPath through GIT_CONFIG_* env pairs (loom-daemon's provenance
# hooks), which fixture repos inherit unless the override is scrubbed — see
# lib/git-fixture.sh.
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

for f in "$RESYNC_SRC" "$IGNORE_LIB" "$REPO_ROOT/install.sh"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: required file not found at $f" >&2
        exit 1
    fi
done

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT
FAKE_HOME="$SCRATCH/home"
mkdir -p "$FAKE_HOME"

# ---------------------------------------------------------------------------
# Fixture builders. The source fixture is a COPY of this repo's installable
# surfaces (not this repo itself) so a case can delete a lib or a command file
# to simulate upstream movement without ever writing to the working tree it
# runs from.
# ---------------------------------------------------------------------------
new_source() {  # <dir> — build a Repo Skills source clone at <dir>
    local dir="$1"
    mkdir -p "$dir/lib" "$dir/skills/repo" "$dir/commands/repo" "$dir/hooks/repo" "$dir/scripts/repo"
    cp "$REPO_ROOT/install.sh" "$REPO_ROOT/uninstall.sh" "$REPO_ROOT/VERSION" "$dir/"
    cp "$REPO_ROOT"/lib/*.sh "$dir/lib/"
    cp "$REPO_ROOT/skills/repo/SKILL.md" "$dir/skills/repo/"
    cp -R "$REPO_ROOT/skills/repo/references" "$dir/skills/repo/"
    cp "$REPO_ROOT"/commands/repo/*.md "$dir/commands/repo/"
    cp "$REPO_ROOT"/hooks/repo/*.sh "$dir/hooks/repo/"
    cp "$REPO_ROOT"/scripts/repo/*.sh "$REPO_ROOT"/scripts/repo/*.py "$dir/scripts/repo/"
    chmod +x "$dir/install.sh" "$dir/uninstall.sh" "$dir"/scripts/repo/*.sh "$dir"/scripts/repo/*.py
    git_fixture_init "$dir"
    git -C "$dir" add -A >/dev/null 2>&1
    git -C "$dir" -c user.email=t@example.com -c user.name=Test \
        commit -qm "fixture" >/dev/null 2>&1
}

new_target() { mkdir -p "$1"; git_fixture_init "$1"; }

IN_OUT=""; IN_RC=0
do_install() {  # <source> <target> [extra install.sh args...]
    local src="$1" tgt="$2"; shift 2
    IN_OUT="$( cd "$tgt" && HOME="$FAKE_HOME" bash "$src/install.sh" -y "$@" "$tgt" 2>&1 )"
    IN_RC=$?
}

# do_install, with every pin report failing to print: an exported `echo` fails on
# the lines honor_pin() prints and passes everything else through. That is what a
# full disk or a closed pipe does to the real one, made deterministic and without
# /dev/full, which macOS lacks. Each refused line goes to <log>, so a case can
# show that the failure it depends on did happen.
do_install_pin_report_fails() {  # <source> <target> <log> [extra install.sh args...]
    local src="$1" tgt="$2" log="$3"; shift 3
    : >"$log"
    IN_OUT="$(
        # shellcheck disable=SC2317  # called by install.sh, through export -f
        echo() {
            if [[ "$*" == *"Pinned (repo-owned"* || "$*" == *"if you want the shipped copy back."* ]]; then
                printf '%s\n' "$*" >>"$PIN_REPORT_LOG"
                return 1
            fi
            builtin echo "$@"
        }
        export -f echo
        cd "$tgt" && PIN_REPORT_LOG="$log" HOME="$FAKE_HOME" bash "$src/install.sh" -y "$@" "$tgt" 2>&1
    )"
    IN_RC=$?
}

RS_OUT=""; RS_RC=0
run_resync() {  # <target> [args...] — cwd = target, as a consumer would run it
    local tgt="$1"; shift
    RS_OUT="$( cd "$tgt" && HOME="$FAKE_HOME" bash "$RESYNC_SRC" "$@" 2>&1 )"
    RS_RC=$?
}

pin() {  # <target> <line>... — append entries to the target's pin list
    local tgt="$1"; shift
    mkdir -p "$tgt/.claude/skills/repo"
    printf '%s\n' "$@" >>"$tgt/$IGNORE_REL"
}

# The marker a consumer's local customization leaves behind. Deliberately shaped
# like the real one: a subsection appended to an installed command file.
#
# The sentinel string is nonsense on purpose. An earlier draft grepped for
# `scripts/scrub-allowlist-drift.sh` — the real consumer's script name — which
# also appears verbatim in scrub.md's own `[[local_check]]` example, so the
# "unpinned edit was clobbered" control passed against the PRISTINE file and
# proved nothing. A sentinel that cannot occur upstream is what makes the
# control a control.
LOCAL_SENTINEL='CONSUMER-OWNED-WIRING-d41f8b'
LOCAL_MARK="## Repo-local check (consumer-owned)

Run \`scripts/scrub-allowlist-drift.sh\` on every pass ($LOCAL_SENTINEL)."

customize() {  # <file> — append the consumer's local subsection
    printf '\n%s\n' "$LOCAL_MARK" >>"$1"
}
has_local_mark() { grep -qF "$LOCAL_SENTINEL" "$1" 2>/dev/null; }

tree_fingerprint() {  # <dir> — content+mode manifest, for "wrote nothing" proofs
    [[ -d "$1" ]] || { echo "ABSENT"; return; }
    ( cd "$1" && find . \( -type f -o -type l \) | LC_ALL=C sort | while IFS= read -r f; do
        if [[ -L "$f" ]]; then printf '%s SYMLINK %s\n' "$f" "$(readlink "$f")"
        else printf '%s %s\n' "$f" "$(cksum <"$f")"; fi
      done )
}

echo "resync-ignore (C10 repo-owned pins) test suite"
echo "=============================================="

SRC="$SCRATCH/source"
new_source "$SRC"

SCRUB_DST=".claude/commands/repo/scrub.md"
TIDY_DST=".claude/commands/repo/tidy.md"

# ---------------------------------------------------------------------------
echo ""
echo "1. Positive control — WITHOUT a pin, a local edit is clobbered"
# ---------------------------------------------------------------------------
# This is the pre-repo#511 behaviour, and it must stay true: the pin is the only
# thing that protects a file. If this case ever passes for the wrong reason (the
# writers stopped writing at all), every survival assertion below becomes
# vacuous — which is exactly why it runs first.
T1="$SCRATCH/t1"; new_target "$T1"
do_install "$SRC" "$T1" --no-codex
assert_eq "baseline install exits 0" "0" "$IN_RC"
# Fixture precondition: the sentinel must not occur upstream, or every
# has_local_mark() assertion in this file is vacuously true.
if grep -rqF "$LOCAL_SENTINEL" "$SRC" 2>/dev/null; then
    no "the local-edit sentinel does not occur in the pristine source (precondition)" \
       "pick a different LOCAL_SENTINEL — this one now appears upstream, which silently disarms every survival assertion below"
else
    ok "the local-edit sentinel does not occur in the pristine source (precondition)"
fi
customize "$T1/$SCRUB_DST"
if has_local_mark "$T1/$SCRUB_DST"; then ok "the fixture's local edit is in place"; else no "the fixture's local edit is in place"; fi

run_resync "$T1"
assert_eq "resync exits 0" "0" "$RS_RC"
if has_local_mark "$T1/$SCRUB_DST"; then
    no "an UNPINNED local edit is clobbered by resync (positive control)" \
       "the edit survived without a pin — either the resync did not run, or it stopped writing scrub.md at all, which would make every survival case below vacuous"
else
    ok "an UNPINNED local edit is clobbered by resync (positive control)"
fi

customize "$T1/$SCRUB_DST"
do_install "$SRC" "$T1" --no-codex
if has_local_mark "$T1/$SCRUB_DST"; then
    no "an UNPINNED local edit is clobbered by a reinstall (positive control)"
else
    ok "an UNPINNED local edit is clobbered by a reinstall (positive control)"
fi

# ---------------------------------------------------------------------------
echo ""
echo "2. The four-time regression, end to end — pinned, it survives both writers"
# ---------------------------------------------------------------------------
T2="$SCRATCH/t2"; new_target "$T2"
do_install "$SRC" "$T2" --no-codex
customize "$T2/$SCRUB_DST"
pin "$T2" "# our allowlist-drift wiring lives here (2am#1596)" "$SCRUB_DST"
PINNED_BYTES="$(cksum <"$T2/$SCRUB_DST")"

run_resync "$T2"
assert_eq "resync over a pinned file exits 0" "0" "$RS_RC"
assert_eq "the pinned file is byte-identical after a resync" "$PINNED_BYTES" "$(cksum <"$T2/$SCRUB_DST")"
assert_contains "the resync report names the file as pinned" "$RS_OUT" "pinned"
assert_contains "the pinned report line names the pin list" "$RS_OUT" "repo-owned via $IGNORE_REL"
assert_not_contains "a legacy-only pin does not name the .repo list" "$RS_OUT" "$REPO_IGNORE_REL"
assert_matches "the summary counts the pin" "$RS_OUT" '[0-9]+ pinned'

do_install "$SRC" "$T2" --no-codex
assert_eq "a reinstall over a pinned file exits 0" "0" "$IN_RC"
assert_eq "the pinned file is byte-identical after a reinstall" "$PINNED_BYTES" "$(cksum <"$T2/$SCRUB_DST")"
assert_contains "install.sh reports the pinned path as left alone" "$IN_OUT" "Pinned (repo-owned, left alone): $SCRUB_DST"
assert_not_contains "install.sh does not claim it installed the pinned file" "$IN_OUT" "Installed $SCRUB_DST"

# The full alternating cycle the consumer actually experienced: install, resync,
# install, resync. Four writer passes, one surviving customization.
run_resync "$T2"; do_install "$SRC" "$T2" --no-codex; run_resync "$T2"
assert_eq "the pin holds across an install/resync/install/resync cycle" \
    "$PINNED_BYTES" "$(cksum <"$T2/$SCRUB_DST")"
if has_local_mark "$T2/$SCRUB_DST"; then ok "the consumer's subsection is still present after four writer passes"; else no "the consumer's subsection is still present after four writer passes"; fi

# ---------------------------------------------------------------------------
echo ""
echo "2b. The pinned report names the pin list(s) that actually hold the pin (repo#1203)"
# ---------------------------------------------------------------------------
# Same class of bug as repo#1150 for the other two writers: the pin was honored
# but the report named the legacy list even when only .repo/resync-ignore existed.
T2B="$SCRATCH/t2b"; new_target "$T2B"
do_install "$SRC" "$T2B" --no-codex
customize "$T2B/$SCRUB_DST"
mkdir -p "$T2B/.repo"
printf '%s\n' "$SCRUB_DST" >"$T2B/$REPO_IGNORE_REL"
T2B_BYTES="$(cksum <"$T2B/$SCRUB_DST")"
run_resync "$T2B"
assert_eq "a repo-only pin list: resync exits 0" "0" "$RS_RC"
assert_eq "a repo-only pin list still pins the file" "$T2B_BYTES" "$(cksum <"$T2B/$SCRUB_DST")"
assert_contains "a repo-only pin is reported as repo-owned via .repo/resync-ignore" "$RS_OUT" \
    "repo-owned via $REPO_IGNORE_REL"
assert_not_contains "a repo-only pin does not name the nonexistent legacy list" "$RS_OUT" "$IGNORE_REL"

printf '%s\n' "$TIDY_DST" >"$T2B/$IGNORE_REL"
customize "$T2B/$TIDY_DST"
run_resync "$T2B"
assert_contains "both lists present: the report names the legacy list" "$RS_OUT" "$IGNORE_REL"
assert_contains "both lists present: the report names the .repo list" "$RS_OUT" "$REPO_IGNORE_REL"
assert_contains "both lists present: they are joined with a comma" "$RS_OUT" "$IGNORE_REL, $REPO_IGNORE_REL"
if has_local_mark "$T2B/$TIDY_DST" && has_local_mark "$T2B/$SCRUB_DST"; then
    ok "both lists present: entries from both lists stay pinned"
else
    no "both lists present: entries from both lists stay pinned"
fi

# ---------------------------------------------------------------------------
echo ""
echo "2c. A source clone that predates the shared formatter still names the real list(s)"
# ---------------------------------------------------------------------------
# resync_ignore_pin_lists_txt() (repo#1289) is younger than
# resync_ignore_pin_lists(): a consumer can run a current
# scripts/repo/resync-installed.sh against a `--source` clone that ships the
# list but not the formatter. Falling back to the legacy path there would
# reopen the #1203 misreport for a `.repo`-only consumer, so the script joins
# the old lib's list itself.
SRC_OLDFMT="$SCRATCH/source-oldfmt"; new_source "$SRC_OLDFMT"
sed '/^resync_ignore_pin_lists_txt()/,/^}/d' "$SRC_OLDFMT/lib/resync-ignore.sh" >"$SCRATCH/oldfmt-lib.sh"
mv "$SCRATCH/oldfmt-lib.sh" "$SRC_OLDFMT/lib/resync-ignore.sh"
assert_eq "fixture: the old clone's lib has no shared formatter" "0" \
    "$(grep -c '^resync_ignore_pin_lists_txt()' "$SRC_OLDFMT/lib/resync-ignore.sh")"
assert_contains "fixture: the old clone's lib still names the pin lists" \
    "$(cat "$SRC_OLDFMT/lib/resync-ignore.sh")" 'resync_ignore_pin_lists()'
T2C="$SCRATCH/t2c"; new_target "$T2C"
do_install "$SRC" "$T2C" --no-codex
customize "$T2C/$SCRUB_DST"
mkdir -p "$T2C/.repo"
printf '%s\n' "$SCRUB_DST" >"$T2C/$REPO_IGNORE_REL"
T2C_BYTES="$(cksum <"$T2C/$SCRUB_DST")"
run_resync "$T2C" --source "$SRC_OLDFMT"
assert_eq "a formatter-less source clone: resync exits 0" "0" "$RS_RC"
assert_eq "a formatter-less source clone: the pin still holds" "$T2C_BYTES" "$(cksum <"$T2C/$SCRUB_DST")"
assert_contains "a formatter-less source clone: a .repo-only pin is still reported via .repo/resync-ignore" "$RS_OUT" \
    "repo-owned via $REPO_IGNORE_REL"
assert_not_contains "a formatter-less source clone: the legacy list is not named for a .repo-only pin" "$RS_OUT" \
    "$IGNORE_REL"
printf '%s\n' "$TIDY_DST" >"$T2C/$IGNORE_REL"
run_resync "$T2C" --source "$SRC_OLDFMT"
assert_contains "a formatter-less source clone: both lists are still joined with a comma" "$RS_OUT" \
    "$IGNORE_REL, $REPO_IGNORE_REL"

# ---------------------------------------------------------------------------
echo ""
echo "3. A pin is scoped — unpinned siblings still get refreshed"
# ---------------------------------------------------------------------------
# The failure this guards: implementing the pin as an early `return` in the wrong
# place (or a global flag) turns the whole resync into a no-op, which "passes"
# every survival test above while silently freezing the consumer at one version.
customize "$T2/$TIDY_DST"
run_resync "$T2"
if has_local_mark "$T2/$TIDY_DST"; then
    no "an unpinned sibling in the same run is still refreshed" \
       "tidy.md kept its local edit — the pin is acting as a global off-switch, not a per-path pin"
else
    ok "an unpinned sibling in the same run is still refreshed"
fi
assert_eq "the pinned file was untouched by that same run" "$PINNED_BYTES" "$(cksum <"$T2/$SCRUB_DST")"

# ---------------------------------------------------------------------------
echo ""
echo "4. Format — comments, blanks, ./ prefix, directory subtrees"
# ---------------------------------------------------------------------------
T4="$SCRATCH/t4"; new_target "$T4"
do_install "$SRC" "$T4" --no-codex
customize "$T4/$SCRUB_DST"
customize "$T4/$TIDY_DST"
customize "$T4/.claude/skills/repo/scripts/repo-scrub-forks.sh"
{
    echo "# a comment line"
    echo ""
    echo "   ./$SCRUB_DST   "
    echo "$TIDY_DST   # trailing comment"
    echo ".claude/skills/repo/scripts/"
} >"$T4/$IGNORE_REL"

run_resync "$T4"
assert_eq "a run with comments/blanks in the pin list exits 0" "0" "$RS_RC"
if has_local_mark "$T4/$SCRUB_DST"; then ok "a './'-prefixed, whitespace-padded entry pins the file"; else no "a './'-prefixed, whitespace-padded entry pins the file"; fi
if has_local_mark "$T4/$TIDY_DST"; then ok "an entry with a trailing '# comment' pins the file"; else no "an entry with a trailing '# comment' pins the file"; fi
if has_local_mark "$T4/.claude/skills/repo/scripts/repo-scrub-forks.sh"; then
    ok "a trailing-slash entry pins the whole subtree"
else
    no "a trailing-slash entry pins the whole subtree"
fi
assert_not_contains "a comment line is never reported as a dead pin" "$RS_OUT" "pin had no effect: '# a comment"
assert_not_contains "a blank line is never reported as a dead pin" "$RS_OUT" "pin had no effect: ''"

# A directory pin must not be readable as a prefix without the slash: the same
# text minus the slash names no file, so it is a DEAD pin, not a subtree match.
T4B="$SCRATCH/t4b"; new_target "$T4B"
do_install "$SRC" "$T4B" --no-codex
customize "$T4B/.claude/skills/repo/scripts/repo-scrub-forks.sh"
echo ".claude/skills/repo/scripts" >"$T4B/$IGNORE_REL"
run_resync "$T4B"
if has_local_mark "$T4B/.claude/skills/repo/scripts/repo-scrub-forks.sh"; then
    no "a slashless directory-ish entry does NOT silently pin the subtree" \
       "an entry without a trailing slash matched as a prefix — a pin must be an exact path or an explicit directory, never an accidental substring"
else
    ok "a slashless directory-ish entry does NOT silently pin the subtree"
fi
assert_contains "the slashless entry is reported as a dead pin instead" "$RS_OUT" \
    "pin had no effect: '.claude/skills/repo/scripts'"

# ---------------------------------------------------------------------------
echo ""
echo "4b. A pin covers the file's mode too — neither writer chmods a pinned hook or helper (repo#1646)"
# ---------------------------------------------------------------------------
# Every survival check above compares bytes, and so does tree_fingerprint(). A
# writer that only chmods a file changes none of them: install.sh reported the
# guard and the four helper scripts as "left alone" and then ran `chmod +x` on
# each, so under umask 022 a pinned 0700 came back 0711 and a pinned 0644 came
# back 0755 — a mode change git records, on files the consumer declared theirs.
#
# The pins use both entry shapes and both lists: the guard by exact path in
# .repo/resync-ignore, the helpers through a directory entry in the skill-level
# list. The unpinned handoff hook is the positive control. Its execute bit is
# taken away before each writer, which must give it back: without that, a writer
# that had simply stopped setting modes would pass every pinned check here.
file_mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }
MODE_GUARD=".claude/skills/repo/hooks/guard-destructive.sh"
MODE_HELPER=".claude/skills/repo/scripts/repo-optimize-ci.py"
MODE_LINKED=".claude/skills/repo/scripts/repo-org-policy.py"
MODE_CONTROL=".claude/skills/repo/hooks/session-start-handoff.sh"
MODE_EXECUTABLES=(
    "$MODE_GUARD" "$MODE_CONTROL"
    .claude/skills/repo/hooks/guard-agy-bridge.sh
    .claude/skills/repo/hooks/agy-handoff.sh
    .claude/skills/repo/scripts/repo-scrub-forks.sh
    "$MODE_LINKED" "$MODE_HELPER"
    .claude/skills/repo/scripts/resync-installed.sh
)
# `chmod +x` adds only the bits the umask allows, so the modes a regression
# produces depend on it. Pin it for this case; restored below.
MODE_UMASK="$(umask)"; umask 022
T4M="$SCRATCH/t4m"; new_target "$T4M"
do_install "$SRC" "$T4M" --no-codex
assert_eq "baseline install exits 0" "0" "$IN_RC"
# Each of these is its own install_file() call, so each is checked on its own.
MODE_NOT_EXEC=""
for f in "${MODE_EXECUTABLES[@]}"; do
    [[ -f "$T4M/$f" && -x "$T4M/$f" ]] || MODE_NOT_EXEC+="$f "
done
assert_eq "a fresh install leaves every hook and helper executable" "" "$MODE_NOT_EXEC"

mkdir -p "$T4M/.repo" "$T4M/tools"
printf '%s\n' "$MODE_GUARD" >"$T4M/$REPO_IGNORE_REL"
pin "$T4M" ".claude/skills/repo/scripts/"
chmod 700 "$T4M/$MODE_GUARD"
chmod 644 "$T4M/$MODE_HELPER"
# A pinned path may be a link to a file kept elsewhere. `chmod` follows links,
# so a writer that sets the mode of this pin reaches outside the installed tree.
mv "$T4M/$MODE_LINKED" "$T4M/tools/org-policy.py"
chmod 644 "$T4M/tools/org-policy.py"
ln -s ../../../../tools/org-policy.py "$T4M/$MODE_LINKED"
assert_eq "fixture: the pinned link resolves to the consumer's file" \
    "$(cksum <"$T4M/tools/org-policy.py")" "$(cksum <"$T4M/$MODE_LINKED")"

chmod 644 "$T4M/$MODE_CONTROL"
run_resync "$T4M"
assert_eq "resync over mode-pinned files exits 0" "0" "$RS_RC"
assert_eq "resync leaves a pinned guard at 0700" "700" "$(file_mode "$T4M/$MODE_GUARD")"
assert_eq "resync leaves a pinned helper at 0644" "644" "$(file_mode "$T4M/$MODE_HELPER")"
assert_eq "resync leaves the target of a pinned link at 0644" "644" "$(file_mode "$T4M/tools/org-policy.py")"
assert_eq "resync restores the execute bit of an UNPINNED hook (positive control)" \
    "755" "$(file_mode "$T4M/$MODE_CONTROL")"

chmod 644 "$T4M/$MODE_CONTROL"
do_install "$SRC" "$T4M" --no-codex
assert_eq "a reinstall over mode-pinned files exits 0" "0" "$IN_RC"
assert_contains "install.sh reports the pinned guard as left alone" "$IN_OUT" \
    "Pinned (repo-owned, left alone): $MODE_GUARD"
assert_contains "install.sh reports the pinned helper as left alone" "$IN_OUT" \
    "Pinned (repo-owned, left alone): $MODE_HELPER"
assert_eq "a reinstall leaves a pinned guard at 0700" "700" "$(file_mode "$T4M/$MODE_GUARD")"
assert_eq "a reinstall leaves a pinned helper at 0644" "644" "$(file_mode "$T4M/$MODE_HELPER")"
assert_eq "a reinstall leaves the target of a pinned link at 0644" "644" "$(file_mode "$T4M/tools/org-policy.py")"
if [[ -L "$T4M/$MODE_LINKED" ]]; then ok "a reinstall leaves the pinned link a link"; else no "a reinstall leaves the pinned link a link"; fi
assert_eq "a reinstall restores the execute bit of an UNPINNED hook (positive control)" \
    "755" "$(file_mode "$T4M/$MODE_CONTROL")"
umask "$MODE_UMASK"

# ---------------------------------------------------------------------------
echo ""
echo "5. A dead pin is named, never silent — and never fatal"
# ---------------------------------------------------------------------------
# loom#6515's failure mode: the pin LOOKS installed and does nothing, so the
# file it was meant to protect is clobbered anyway and nobody learns why.
T5="$SCRATCH/t5"; new_target "$T5"
do_install "$SRC" "$T5" --no-codex
pin "$T5" ".claude/commands/repo/scrubb.md"
run_resync "$T5"
assert_eq "a dead pin does not fail the resync" "0" "$RS_RC"
assert_contains "the resync names the dead pin" "$RS_OUT" \
    "pin had no effect: '.claude/commands/repo/scrubb.md'"
do_install "$SRC" "$T5" --no-codex
assert_eq "a dead pin does not fail the install" "0" "$IN_RC"
assert_contains "install.sh names the dead pin too" "$IN_OUT" \
    "pin had no effect: '.claude/commands/repo/scrubb.md'"

# ---------------------------------------------------------------------------
echo ""
echo "6. A pinned path that no longer exists upstream is not an error"
# ---------------------------------------------------------------------------
# The curator's named edge case: pinning a file this tool used to ship must
# degrade to "pinned", not to a failure or a confusing "no counterpart in
# source" line about a file the consumer deliberately owns.
T6="$SCRATCH/t6"; new_target "$T6"
SRC6="$SCRATCH/source-retired"; new_source "$SRC6"
do_install "$SRC6" "$T6" --no-codex
customize "$T6/$SCRUB_DST"
pin "$T6" "$SCRUB_DST"
rm -f "$SRC6/commands/repo/scrub.md"   # retired upstream, still pinned locally
run_resync "$T6"
assert_eq "a pinned-but-retired path exits 0" "0" "$RS_RC"
assert_not_contains "it is not reported as a missing-source skip" "$RS_OUT" \
    "$SCRUB_DST  (no counterpart in source)"
if has_local_mark "$T6/$SCRUB_DST"; then ok "the consumer's copy of a retired file survives"; else no "the consumer's copy of a retired file survives"; fi

# ---------------------------------------------------------------------------
echo ""
echo "7. install.sh on a pinned path that was never installed"
# ---------------------------------------------------------------------------
# A pin means "mine" on the FIRST install too. Writing it "just this once"
# would make the pin mean something different depending on which writer ran —
# the exact ambiguity this list exists to remove — so the file stays absent and
# the installer says so out loud rather than leaving a silent hole.
T7="$SCRATCH/t7"; new_target "$T7"
pin "$T7" "$SCRUB_DST"
do_install "$SRC" "$T7" --no-codex
assert_eq "a first install with a pin exits 0" "0" "$IN_RC"
if [[ ! -e "$T7/$SCRUB_DST" ]]; then
    ok "a pinned path is not created by a first install"
else
    no "a pinned path is not created by a first install"
fi
assert_contains "the installer warns that the pinned path is absent" "$IN_OUT" \
    "Pinned (repo-owned) but absent: $SCRUB_DST"
if [[ -f "$T7/$TIDY_DST" ]]; then ok "the rest of the install proceeded normally"; else no "the rest of the install proceeded normally"; fi
assert_matches "the command count reports what was written, and the pin separately" "$IN_OUT" \
    'commands into \.claude/commands/repo/ \(1 pinned as repo-owned, left alone\)'

# ---------------------------------------------------------------------------
echo ""
echo "7b. The same first install with the Codex surface names each absent pinned skill (repo#1662)"
# ---------------------------------------------------------------------------
# The Codex router and the repo-<verb> skills are generated outside
# install_file(), and each had a pin branch of its own. The router's said "left
# alone" whether or not the file existed. A command skill's only raised the
# "N left alone" total, which cannot say WHICH skill the consumer now lacks.
# Both now make the check install_file() makes.
#
# One exact pin per target, in .repo/resync-ignore, so nothing here depends on
# overlapping entries or on a gitignore rule.
#
# `repo-help` is the positive control. It is unpinned, so the same run must
# create it: an install that skipped the whole Codex surface would also leave
# the pinned skill absent, and the absence checks alone would pass for nothing.
CODEX_SCRUB=".agents/skills/repo-scrub/SKILL.md"
CODEX_HELP=".agents/skills/repo-help/SKILL.md"
CODEX_ROUTER=".agents/skills/repo/SKILL.md"
T7C="$SCRATCH/t7c"; new_target "$T7C"
mkdir -p "$T7C/.repo"
printf '%s\n' "$CODEX_SCRUB" >"$T7C/$REPO_IGNORE_REL"
do_install "$SRC" "$T7C"
assert_eq "a first Codex install with a pinned command skill exits 0" "0" "$IN_RC"
if [[ ! -e "$T7C/$CODEX_SCRUB" && ! -L "$T7C/$CODEX_SCRUB" ]]; then
    ok "a pinned command skill is not created by a first install"
else
    no "a pinned command skill is not created by a first install"
fi
assert_eq "the installer warns, once, that the pinned command skill is absent" "1" \
    "$(grep -cF "Pinned (repo-owned) but absent: $CODEX_SCRUB" <<<"$IN_OUT")"
assert_contains "the warning names the pin list to edit" "$IN_OUT" \
    "remove the entry from $REPO_IGNORE_REL if you want the shipped copy back."
assert_not_contains "an absent command skill is not reported as left alone" "$IN_OUT" \
    "Pinned (repo-owned, left alone): $CODEX_SCRUB"
if [[ -f "$T7C/$CODEX_HELP" ]]; then
    ok "an unpinned command skill is still installed (positive control)"
else
    no "an unpinned command skill is still installed (positive control)"
fi
assert_matches "the skill total still counts the pin" "$IN_OUT" \
    'Installed [0-9]+ per-command Codex skills \(\.agents/skills/repo-\*/\) \(1 left alone: pinned or not ours\)'
assert_not_contains "a pin that was honored is not also called dead" "$IN_OUT" "pin had no effect"

# The router is written by its own branch, so it gets its own target. Before
# repo#1662 this run said "Pinned (repo-owned, left alone)" about a file that
# was not there.
T7R="$SCRATCH/t7r"; new_target "$T7R"
mkdir -p "$T7R/.repo"
printf '%s\n' "$CODEX_ROUTER" >"$T7R/$REPO_IGNORE_REL"
do_install "$SRC" "$T7R"
assert_eq "a first Codex install with a pinned router exits 0" "0" "$IN_RC"
if [[ ! -e "$T7R/$CODEX_ROUTER" && ! -L "$T7R/$CODEX_ROUTER" ]]; then
    ok "a pinned router is not created by a first install"
else
    no "a pinned router is not created by a first install"
fi
assert_eq "the installer warns, once, that the pinned router is absent" "1" \
    "$(grep -cF "Pinned (repo-owned) but absent: $CODEX_ROUTER" <<<"$IN_OUT")"
assert_not_contains "an absent router is not reported as left alone" "$IN_OUT" \
    "Pinned (repo-owned, left alone): $CODEX_ROUTER"
if [[ -f "$T7R/$CODEX_HELP" ]]; then
    ok "the command skills beside a pinned router are still installed (positive control)"
else
    no "the command skills beside a pinned router are still installed (positive control)"
fi

# ---------------------------------------------------------------------------
echo ""
echo "8. --dry-run: a pin is reported, and never counted as drift"
# ---------------------------------------------------------------------------
# A pinned file that diverges from upstream forever would otherwise make
# `--dry-run` exit 2 on every run in every repo that pins anything, which is
# how a fleet-wide "is anything stale?" driver gets muted.
T8="$SCRATCH/t8"; new_target "$T8"
do_install "$SRC" "$T8" --no-codex
customize "$T8/$SCRUB_DST"
pin "$T8" "$SCRUB_DST"
T8_BEFORE="$(tree_fingerprint "$T8/.claude")"
run_resync "$T8" --dry-run
assert_eq "--dry-run over a diverged pinned file exits 0 (in sync), not 2" "0" "$RS_RC"
assert_eq "--dry-run wrote nothing" "$T8_BEFORE" "$(tree_fingerprint "$T8/.claude")"
assert_contains "--dry-run still reports the pin" "$RS_OUT" "pinned"

# install.sh --dry-run must enumerate pins too — a preview that omits them
# understates what the real run will leave alone.
IN_DRY="$( cd "$T8" && HOME="$FAKE_HOME" bash "$SRC/install.sh" --dry-run "$T8" 2>&1 )"
assert_contains "install.sh --dry-run names the pin list" "$IN_DRY" "$IGNORE_REL"
assert_contains "install.sh --dry-run lists the pinned path" "$IN_DRY" "$SCRUB_DST"

# ---------------------------------------------------------------------------
echo ""
echo "9. The pin list itself is never rewritten, deleted, or called an orphan"
# ---------------------------------------------------------------------------
T9="$SCRATCH/t9"; new_target "$T9"
do_install "$SRC" "$T9" --no-codex
pin "$T9" "$SCRUB_DST"
IGN_BYTES="$(cksum <"$T9/$IGNORE_REL")"
run_resync "$T9"
do_install "$SRC" "$T9" --no-codex
if [[ -f "$T9/$IGNORE_REL" ]]; then ok "the pin list survives both writers"; else no "the pin list survives both writers"; fi
assert_eq "the pin list is byte-identical afterwards" "$IGN_BYTES" "$(cksum <"$T9/$IGNORE_REL")"
run_resync "$T9"
assert_not_contains "the pin list is not reported as an unrecognized leftover" "$RS_OUT" \
    "    $IGNORE_REL"

# ---------------------------------------------------------------------------
echo ""
echo "10. The Codex surface honors the same list"
# ---------------------------------------------------------------------------
# A pin honored on one installed surface and not the other is a pin half the
# time, which is the same class of bug as a pin honored by one writer only.
T10="$SCRATCH/t10"; new_target "$T10"
do_install "$SRC" "$T10"
CODEX_REF=".agents/skills/repo-scrub/SKILL.md"
if [[ -f "$T10/$CODEX_REF" ]]; then
    customize "$T10/$CODEX_REF"
    pin "$T10" "$CODEX_REF"
    run_resync "$T10"
    if has_local_mark "$T10/$CODEX_REF"; then ok "a pinned Codex reference survives a resync"; else no "a pinned Codex reference survives a resync"; fi
    do_install "$SRC" "$T10"
    if has_local_mark "$T10/$CODEX_REF"; then ok "a pinned Codex reference survives a reinstall"; else no "a pinned Codex reference survives a reinstall"; fi
    # C10 wants each honored pin NAMED in the run's per-file output. The bytes
    # survived before repo#1662 as well, but the only trace of the pin in the
    # output was a total: "1 left alone: pinned or not ours".
    assert_eq "the reinstall names the pinned Codex skill exactly once" "1" \
        "$(grep -cF "Pinned (repo-owned, left alone): $CODEX_REF" <<<"$IN_OUT")"
    assert_not_contains "a pinned Codex skill that exists is not reported as absent" "$IN_OUT" \
        "Pinned (repo-owned) but absent: $CODEX_REF"
    assert_contains "the skill total still counts it" "$IN_OUT" "(1 left alone: pinned or not ours)"
else
    skip "a pinned Codex reference survives a resync" "no Codex surface installed in this fixture"
    skip "a pinned Codex reference survives a reinstall" "no Codex surface installed in this fixture"
    skip "the reinstall names the pinned Codex skill exactly once" "no Codex surface installed in this fixture"
    skip "a pinned Codex skill that exists is not reported as absent" "no Codex surface installed in this fixture"
    skip "the skill total still counts it" "no Codex surface installed in this fixture"
fi

# A mixed install keeps three answers apart. Ownership is asked before the pin:
# a repo-<verb> skill with no marker is someone else's, so it gets the "no Repo
# Skills marker" warning and never a pin report. The total counts both kinds of
# skip, a pin that matches nothing is still a dead pin, and the one skill nobody
# claimed is written.
CODEX_TIDY=".agents/skills/repo-tidy/SKILL.md"
CODEX_TYPO=".agents/skills/repo-scrubb/SKILL.md"
T10M="$SCRATCH/t10m"; new_target "$T10M"
mkdir -p "$T10M/.repo" "$T10M/${CODEX_TIDY%/*}"
printf '%s\n' '---' 'name: repo-tidy' 'description: our own tidy skill' '---' '' 'Hand-authored.' \
    >"$T10M/$CODEX_TIDY"
T10M_HAND="$(cksum <"$T10M/$CODEX_TIDY")"
printf '%s\n' "$CODEX_REF" "$CODEX_TYPO" >"$T10M/$REPO_IGNORE_REL"
do_install "$SRC" "$T10M" --skills=scrub,tidy
assert_eq "a mixed Codex install exits 0" "0" "$IN_RC"
assert_eq "the hand-authored skill is byte-identical afterwards" "$T10M_HAND" "$(cksum <"$T10M/$CODEX_TIDY")"
assert_contains "the hand-authored skill gets the ownership warning" "$IN_OUT" \
    "$CODEX_TIDY exists but carries no Repo Skills marker; leaving it untouched"
assert_not_contains "the hand-authored skill is not reported as a pin" "$IN_OUT" \
    "Pinned (repo-owned, left alone): $CODEX_TIDY"
assert_eq "the pinned skill beside it is named once" "1" \
    "$(grep -cF "Pinned (repo-owned) but absent: $CODEX_REF" <<<"$IN_OUT")"
assert_contains "a pin that matches no skill is still reported as dead" "$IN_OUT" \
    "pin had no effect: '$CODEX_TYPO'"
assert_contains "the total counts one written and two left alone" "$IN_OUT" \
    "Installed 1 per-command Codex skills (.agents/skills/repo-*/) (2 left alone: pinned or not ours)"
if [[ -f "$T10M/$CODEX_HELP" ]]; then
    ok "the skill nobody claimed is written"
else
    no "the skill nobody claimed is written"
fi

# ---------------------------------------------------------------------------
echo ""
echo "10b. A pin report that cannot be printed never costs the pinned file (repo#1662)"
# ---------------------------------------------------------------------------
# honor_pin() is called as a condition, so its exit status IS the write decision,
# and bash ignores errexit inside it. If it ended on the status of its last
# message, one failed write to stdout would read as "not pinned", and the
# installer would render over the consumer's edit. All three callers are covered:
# install_file(), the Codex router and a per-command skill. Each is tried with an
# edited file, which must keep its bytes, and with an absent one, which must stay
# absent.
T10F="$SCRATCH/t10f"; new_target "$T10F"
T10F_LOG="$SCRATCH/t10f-pin-report.log"
do_install "$SRC" "$T10F" --skills=scrub
assert_eq "the baseline install exits 0" "0" "$IN_RC"
mkdir -p "$T10F/.repo"
printf '%s\n' "$SCRUB_DST" "$CODEX_ROUTER" "$CODEX_SCRUB" >"$T10F/$REPO_IGNORE_REL"
for rel in "$SCRUB_DST" "$CODEX_ROUTER" "$CODEX_SCRUB"; do
    customize "$T10F/$rel"
done
T10F_BEFORE="$(cd "$T10F" && cksum "$SCRUB_DST" "$CODEX_ROUTER" "$CODEX_SCRUB")"
do_install_pin_report_fails "$SRC" "$T10F" "$T10F_LOG" --skills=scrub
assert_eq "the reinstall runs to the end" "0" "$IN_RC"
for rel in "$SCRUB_DST" "$CODEX_ROUTER" "$CODEX_SCRUB"; do
    assert_eq "the report for the edited $rel did fail (precondition)" "1" \
        "$(grep -cF "Pinned (repo-owned, left alone): $rel" "$T10F_LOG")"
    if has_local_mark "$T10F/$rel"; then
        ok "the edited $rel survives its failed report"
    else
        no "the edited $rel survives its failed report"
    fi
done
assert_eq "all three edited files are byte-identical" "$T10F_BEFORE" \
    "$(cd "$T10F" && cksum "$SCRUB_DST" "$CODEX_ROUTER" "$CODEX_SCRUB")"

T10G="$SCRATCH/t10g"; new_target "$T10G"
mkdir -p "$T10G/.repo"
cp "$T10F/$REPO_IGNORE_REL" "$T10G/$REPO_IGNORE_REL"
do_install_pin_report_fails "$SRC" "$T10G" "$T10F_LOG" --skills=scrub
assert_eq "a first install runs to the end" "0" "$IN_RC"
assert_eq "the closing line of all three absent reports did fail (precondition)" "3" \
    "$(grep -cF "if you want the shipped copy back." "$T10F_LOG")"
for rel in "$SCRUB_DST" "$CODEX_ROUTER" "$CODEX_SCRUB"; do
    if [[ ! -e "$T10G/$rel" && ! -L "$T10G/$rel" ]]; then
        ok "the absent $rel stays absent after its failed report"
    else
        no "the absent $rel stays absent after its failed report"
    fi
done
if [[ -f "$T10G/$CODEX_HELP" ]]; then
    ok "an unpinned command skill is still installed (positive control)"
else
    no "an unpinned command skill is still installed (positive control)"
fi

# ---------------------------------------------------------------------------
echo ""
echo "11. A source clone too old to honor pins REFUSES, rather than clobbering"
# ---------------------------------------------------------------------------
# Every other optional lib in resync-installed.sh degrades toward "refresh what
# we can". This one must not: degrading would silently overwrite files the
# consumer declared theirs, which is strictly worse than doing nothing.
T11="$SCRATCH/t11"; new_target "$T11"
SRC11="$SCRATCH/source-old"; new_source "$SRC11"
do_install "$SRC11" "$T11" --no-codex
customize "$T11/$SCRUB_DST"
pin "$T11" "$SCRUB_DST"
rm -f "$SRC11/lib/resync-ignore.sh"
T11_BEFORE="$(tree_fingerprint "$T11/.claude")"
run_resync "$T11"
assert_eq "a pin list with no lib to honor it exits 1" "1" "$RS_RC"
assert_eq "nothing was written on that refusal" "$T11_BEFORE" "$(tree_fingerprint "$T11/.claude")"
assert_contains "the refusal names the missing lib" "$RS_OUT" "lib/resync-ignore.sh"

# ...and with NO pin list, the same old clone still resyncs normally: the refusal
# is scoped to "there are pins I cannot honor", not "this clone is too old".
T11B="$SCRATCH/t11b"; new_target "$T11B"
do_install "$SRC11" "$T11B" --no-codex 2>/dev/null
cp "$REPO_ROOT/lib/resync-ignore.sh" "$SRC11/lib/" 2>/dev/null
do_install "$SRC11" "$T11B" --no-codex
rm -f "$SRC11/lib/resync-ignore.sh"
run_resync "$T11B"
assert_eq "an old clone with no pin list resyncs normally" "0" "$RS_RC"

# The same refusal when the ONLY pin list is the .repo/ one (repo#1203): the
# guard used to look at the legacy location alone and silently overwrote.
T11R="$SCRATCH/t11r"; new_target "$T11R"
do_install "$SRC11" "$T11R" --no-codex 2>/dev/null
cp "$REPO_ROOT/lib/resync-ignore.sh" "$SRC11/lib/" 2>/dev/null
do_install "$SRC11" "$T11R" --no-codex
rm -f "$SRC11/lib/resync-ignore.sh"
customize "$T11R/$SCRUB_DST"
mkdir -p "$T11R/.repo"
printf '%s\n' "$SCRUB_DST" >"$T11R/$REPO_IGNORE_REL"
T11R_BEFORE="$(tree_fingerprint "$T11R/.claude")"
run_resync "$T11R"
assert_eq "a .repo-only pin list with no lib to honor it exits 1" "1" "$RS_RC"
assert_eq "nothing was written on the .repo-only refusal" "$T11R_BEFORE" "$(tree_fingerprint "$T11R/.claude")"
assert_contains "the .repo-only refusal names the missing lib" "$RS_OUT" "lib/resync-ignore.sh"
assert_contains "the .repo-only refusal names the offending pin list" "$RS_OUT" "$REPO_IGNORE_REL"
if has_local_mark "$T11R/$SCRUB_DST"; then ok "the .repo-pinned file survived the refusal"; else no "the .repo-pinned file survived the refusal"; fi

# ---------------------------------------------------------------------------
echo ""
echo "11b. Uninstall removes pinned paths — but names them first"
# ---------------------------------------------------------------------------
# A pin protects a file from a REFRESH, not from a deliberate uninstall. The
# requirement is honesty, not immunity: removing a consumer's own content inside
# a directory-wide `rm -rf` with no mention of it is how a pin turns into a
# false sense of safety.
T11C="$SCRATCH/t11c"; new_target "$T11C"
do_install "$SRC" "$T11C" --no-codex
customize "$T11C/$SCRUB_DST"
pin "$T11C" "$SCRUB_DST"
UN_OUT="$( cd "$T11C" && HOME="$FAKE_HOME" bash "$SRC/uninstall.sh" -y "$T11C" 2>&1 )"
UN_RC=$?
assert_eq "uninstall exits 0 with pins present" "0" "$UN_RC"
assert_contains "uninstall names the pin list before removing" "$UN_OUT" "$IGNORE_REL"
assert_contains "uninstall names the pinned path itself" "$UN_OUT" "$SCRUB_DST"
assert_contains "uninstall says a pin does not survive a deliberate uninstall" "$UN_OUT" \
    "not from a"

# ---------------------------------------------------------------------------
echo ""
echo "11c. A pin helper that cannot read .repo/resync-ignore REFUSES (repo#1377)"
# ---------------------------------------------------------------------------
# Section 11 covers a source clone with NO lib/resync-ignore.sh. A clone that
# ships the lib but predates the second pin-list location (v0.27.8 and earlier)
# passes that guard and fails worse: its resync_ignore_load() reads the legacy
# list only, so a path pinned solely in .repo/resync-ignore was reported
# `would sync` in a preview and overwritten in apply, with the pin declaration
# left in place. resync_ignore_pin_lists() arrived in the same commit as the
# loader's support for that list, so its absence is the capability boundary, and
# the refusal has to come before the first consumer write, as in #1203.
#
# The fixture below is the current lib with that capability removed, so the
# regression runs in a checkout without historical tags; the real v0.27.8 tree
# is exercised at the end of this section when its tag is available.

# <dir> — a source clone whose pin helper implements the v0.27.8 API: a working
# resync_ignore_load() over the legacy list, and nothing that knows the second
# location.
new_legacy_pin_source() {
    local dir="$1"
    new_source "$dir"
    sed -e '/^resync_ignore_pin_lists()/,/^}/d' \
        -e '/^resync_ignore_pin_lists_txt()/,/^}/d' \
        -e '/^RESYNC_IGNORE_REPO_REL=/d' \
        -e 's/^  for rel in "\$RESYNC_IGNORE_REL" "\$RESYNC_IGNORE_REPO_REL"; do$/  for rel in "$RESYNC_IGNORE_REL"; do/' \
        "$dir/lib/resync-ignore.sh" >"$SCRATCH/legacy-pin-lib.sh"
    mv "$SCRATCH/legacy-pin-lib.sh" "$dir/lib/resync-ignore.sh"
}

SRC_LEGACY="$SCRATCH/source-legacy-pin"; new_legacy_pin_source "$SRC_LEGACY"
assert_eq "fixture: the legacy-only helper still has a loader" "1" \
    "$(grep -c '^resync_ignore_load()' "$SRC_LEGACY/lib/resync-ignore.sh")"
assert_eq "fixture: the legacy-only helper has no two-list API" "0" \
    "$(grep -c '^resync_ignore_pin_lists' "$SRC_LEGACY/lib/resync-ignore.sh")"
T11D_CAP="$SCRATCH/t11d-capability"; new_target "$T11D_CAP"
pin "$T11D_CAP" "$TIDY_DST"
mkdir -p "$T11D_CAP/.repo"; printf '%s\n' "$SCRUB_DST" >"$T11D_CAP/$REPO_IGNORE_REL"
LEGACY_LOADED="$( source "$SRC_LEGACY/lib/resync-ignore.sh"; resync_ignore_load "$T11D_CAP"
                 printf '%s\n' ${RESYNC_IGNORE_ENTRIES[@]+"${RESYNC_IGNORE_ENTRIES[@]}"} )"
assert_eq "fixture: the legacy-only loader reads the legacy list and drops the .repo one" \
    "$TIDY_DST" "$LEGACY_LOADED"

# <target> [updater args...] — the updater the target INSTALLED, run the way a
# consumer runs it (cwd = target); output in RS_OUT, status in RS_RC.
run_installed_resync() {
    local tgt="$1"; shift
    RS_OUT="$( cd "$tgt" && HOME="$FAKE_HOME" bash "$tgt/.claude/skills/repo/scripts/resync-installed.sh" "$@" 2>&1 )"
    RS_RC=$?
}

# <label> <target> [updater args...] — fingerprint the consumer, run the
# installed updater, and assert the refusal left it untouched.
assert_pin_helper_refusal() {
    local label="$1" tgt="$2" before; shift 2
    before="$(tree_fingerprint "$tgt")"
    run_installed_resync "$tgt" "$@"
    assert_eq "$label: exits 1" "1" "$RS_RC"
    assert_contains "$label: names the pin list it cannot read" "$RS_OUT" "$REPO_IGNORE_REL"
    assert_contains "$label: says to update the source clone and retry" "$RS_OUT" "Update the source clone"
    assert_contains "$label: says nothing was written" "$RS_OUT" "Nothing was written"
    assert_eq "$label: the consumer tree is byte-for-byte intact" "$before" "$(tree_fingerprint "$tgt")"
    if has_local_mark "$tgt/$SCRUB_DST"; then ok "$label: the pinned customization survives"; else no "$label: the pinned customization survives"; fi
}

# The regression, through both ways a consumer selects a source and in both
# modes. A fresh consumer per case, fingerprinted again before the invocation.
for route in explicit sidecar; do
    for mode in preview apply; do
        T11D="$SCRATCH/t11d-$route-$mode"; new_target "$T11D"
        do_install "$SRC" "$T11D" --no-codex
        customize "$T11D/$SCRUB_DST"
        mkdir -p "$T11D/.repo"; printf '%s\n' "$SCRUB_DST" >"$T11D/$REPO_IGNORE_REL"
        args=()
        if [[ "$route" == sidecar ]]; then
            # Installed from a current clone whose sidecar has since been
            # pointed at an older one.
            printf '{\n  "source": "%s",\n  "installed_at": "2026-01-01T00:00:00Z"\n}\n' "$SRC_LEGACY" \
                >"$T11D/.claude/skills/repo/.install-local.json"
        else
            args=(--source "$SRC_LEGACY")
        fi
        [[ "$mode" == preview ]] && args+=(--dry-run)
        assert_pin_helper_refusal "$route source, $mode: a legacy-only pin helper" "$T11D" ${args[@]+"${args[@]}"}
    done
done

# ...and the refusal is scoped to the one list the helper cannot read. With no
# .repo/resync-ignore, or an empty one, the same clone still honors the legacy
# list and still refreshes what is unpinned.
for list_state in absent empty; do
    T11E="$SCRATCH/t11e-$list_state"; new_target "$T11E"
    do_install "$SRC" "$T11E" --no-codex
    customize "$T11E/$SCRUB_DST"; customize "$T11E/$TIDY_DST"
    pin "$T11E" "$SCRUB_DST"
    if [[ "$list_state" == empty ]]; then mkdir -p "$T11E/.repo"; : >"$T11E/$REPO_IGNORE_REL"; fi
    T11E_BYTES="$(cksum <"$T11E/$SCRUB_DST")"
    T11E_BEFORE="$(tree_fingerprint "$T11E")"
    run_installed_resync "$T11E" --source "$SRC_LEGACY" --dry-run
    assert_eq "a legacy-only helper, $list_state .repo list: preview is not refused, and still sees the unpinned drift" "2" "$RS_RC"
    assert_contains "a legacy-only helper, $list_state .repo list: preview would sync the unpinned sibling" "$RS_OUT" "would sync $TIDY_DST"
    assert_not_contains "a legacy-only helper, $list_state .repo list: preview does not treat the legacy pin as drift" "$RS_OUT" "would sync $SCRUB_DST"
    assert_eq "a legacy-only helper, $list_state .repo list: preview writes nothing" "$T11E_BEFORE" "$(tree_fingerprint "$T11E")"
    assert_contains "a legacy-only helper, $list_state .repo list: the legacy pin is still reported" "$RS_OUT" "repo-owned via $IGNORE_REL"
    assert_not_contains "a legacy-only helper, $list_state .repo list: the .repo list is not named" "$RS_OUT" "$REPO_IGNORE_REL"
    run_installed_resync "$T11E" --source "$SRC_LEGACY"
    assert_eq "a legacy-only helper, $list_state .repo list: apply exits 0" "0" "$RS_RC"
    assert_eq "a legacy-only helper, $list_state .repo list: the legacy pin still holds" "$T11E_BYTES" "$(cksum <"$T11E/$SCRUB_DST")"
    if has_local_mark "$T11E/$TIDY_DST"; then
        no "a legacy-only helper, $list_state .repo list: an unpinned sibling is still refreshed" \
           "tidy.md kept its local edit — the legacy pin list stopped working"
    else
        ok "a legacy-only helper, $list_state .repo list: an unpinned sibling is still refreshed"
    fi
done

# The control on the other side of the boundary: a helper that reads both lists
# — the current one, and one that predates only the shared formatter (#1289) —
# reports the pin through .repo/resync-ignore and preserves its bytes in both
# modes. The capability check must not reach for the formatter.
for helper in current formatter-less; do
    if [[ "$helper" == current ]]; then two_list_src="$SRC"; else two_list_src="$SRC_OLDFMT"; fi
    T11F="$SCRATCH/t11f-$helper"; new_target "$T11F"
    do_install "$SRC" "$T11F" --no-codex
    customize "$T11F/$SCRUB_DST"
    mkdir -p "$T11F/.repo"; printf '%s\n' "$SCRUB_DST" >"$T11F/$REPO_IGNORE_REL"
    T11F_BYTES="$(cksum <"$T11F/$SCRUB_DST")"
    run_installed_resync "$T11F" --source "$two_list_src" --dry-run
    assert_eq "a $helper helper, preview: exits 0" "0" "$RS_RC"
    assert_contains "a $helper helper, preview: the pin is reported via .repo/resync-ignore" "$RS_OUT" \
        "repo-owned via $REPO_IGNORE_REL"
    assert_not_contains "a $helper helper, preview: the pinned file is not drift" "$RS_OUT" "would sync $SCRUB_DST"
    run_installed_resync "$T11F" --source "$two_list_src"
    assert_eq "a $helper helper, apply: exits 0" "0" "$RS_RC"
    assert_contains "a $helper helper, apply: the pin is reported via .repo/resync-ignore" "$RS_OUT" \
        "repo-owned via $REPO_IGNORE_REL"
    assert_eq "a $helper helper, apply: the pinned bytes are preserved" "$T11F_BYTES" "$(cksum <"$T11F/$SCRUB_DST")"
done

# The real historical tree, when this checkout has the tag: the same refusal
# against the helper v0.27.8 actually shipped. A shallow CI clone has no tags
# and takes the skip; the fixture above is what covers it there.
if git -C "$REPO_ROOT" cat-file -e 'v0.27.8^{commit}' 2>/dev/null; then
    SRC_V0278="$SCRATCH/source-v0.27.8"
    mkdir -p "$SRC_V0278"
    git -C "$REPO_ROOT" archive v0.27.8 install.sh VERSION lib skills commands/repo hooks/repo scripts/repo |
        tar -x -C "$SRC_V0278" || exit 1
    assert_eq "v0.27.8: its helper has a loader" "1" \
        "$(grep -c '^resync_ignore_load()' "$SRC_V0278/lib/resync-ignore.sh")"
    assert_eq "v0.27.8: its helper has no two-list API" "0" \
        "$(grep -c '^resync_ignore_pin_lists' "$SRC_V0278/lib/resync-ignore.sh")"
    for mode in preview apply; do
        T11G="$SCRATCH/t11g-v0.27.8-$mode"; new_target "$T11G"
        do_install "$SRC" "$T11G" --no-codex
        customize "$T11G/$SCRUB_DST"
        mkdir -p "$T11G/.repo"; printf '%s\n' "$SCRUB_DST" >"$T11G/$REPO_IGNORE_REL"
        args=(--source "$SRC_V0278"); [[ "$mode" == preview ]] && args+=(--dry-run)
        assert_pin_helper_refusal "v0.27.8 source, $mode" "$T11G" "${args[@]}"
    done
else
    skip "v0.27.8: its helper has a loader" "checkout lacks the v0.27.8 tag"
    skip "v0.27.8: its helper has no two-list API" "checkout lacks the v0.27.8 tag"
    for mode in preview apply; do
        for a in "exits 1" "names the pin list it cannot read" "says to update the source clone and retry" \
                 "says nothing was written" "the consumer tree is byte-for-byte intact" "the pinned customization survives"; do
            skip "v0.27.8 source, $mode: $a" "checkout lacks the v0.27.8 tag"
        done
    done
fi

# ---------------------------------------------------------------------------
echo ""
echo "12. One implementation, two writers"
# ---------------------------------------------------------------------------
# The regression that would reopen repo#511 without touching either writer's
# behaviour visibly: one of them growing its own copy of the parsing. Two
# readers of the same list eventually disagree, and the disagreement is
# invisible until it reaches a consumer.
INSTALL_TXT="$(cat "$REPO_ROOT/install.sh")"
RESYNC_TXT="$(cat "$RESYNC_SRC")"
assert_contains "install.sh sources the shared pin lib" "$INSTALL_TXT" \
    'source "$SOURCE_ROOT/lib/resync-ignore.sh"'
assert_contains "resync-installed.sh sources the shared pin lib" "$RESYNC_TXT" \
    'source "$SOURCE_ROOT/lib/resync-ignore.sh"'
assert_contains "install.sh consults the shared predicate" "$INSTALL_TXT" \
    "resync_ignore_is_pinned"
assert_contains "resync-installed.sh consults the shared predicate" "$RESYNC_TXT" \
    "resync_ignore_is_pinned"
# Neither writer may re-parse the file itself — the lib is the only reader.
for f in "$REPO_ROOT/install.sh" "$RESYNC_SRC"; do
    label="$(basename "$f")"
    if [[ "$(grep -c "read -r line.*resync-ignore\|< *\"\$IGNORE_FILE\"" "$f")" == "0" ]]; then
        ok "$label does not re-parse the pin list itself"
    else
        no "$label does not re-parse the pin list itself" \
           "a second parser of the same list will eventually disagree with lib/resync-ignore.sh"
    fi
done
assert_contains "the pin path is declared once, in the lib" "$(cat "$IGNORE_LIB")" \
    'RESYNC_IGNORE_REL=".claude/skills/repo/resync-ignore"'
# The pin-list NAMES have one implementation too (repo#1289): every writer
# renders them through the lib's shared formatter, and none joins the
# newline-separated resync_ignore_pin_lists() output itself.
for f in "$REPO_ROOT/install.sh" "$REPO_ROOT/uninstall.sh" "$RESYNC_SRC"; do
    label="$(basename "$f")"
    assert_contains "$label names the pin list(s) through the shared formatter" "$(cat "$f")" \
        "resync_ignore_pin_lists_txt"
    assert_eq "$label does not join the pin list itself" "0" \
        "$(grep -c "resync_ignore_pin_lists.*tr '\\\\n'" "$f")"
done

# ---------------------------------------------------------------------------
echo ""
echo "13. The contract documents C10, and the docs point somewhere real"
# ---------------------------------------------------------------------------
CONTRACT_TXT="$(cat "$REPO_ROOT/INSTALLER-CONTRACT.md")"
assert_contains "the contract has a C10 section" "$CONTRACT_TXT" "### C10"
assert_contains "C10 publishes a spot-check" "$CONTRACT_TXT" "resync-ignore"
assert_contains "C10 requires BOTH writers to honor the list" "$CONTRACT_TXT" \
    "every writer of the installed surface"
assert_contains "C10 has a conformance-table row" "$CONTRACT_TXT" "| C10 "
SKILL_TXT="$(cat "$REPO_ROOT/skills/repo/SKILL.md")"
assert_contains "SKILL.md documents the pin list for consumers" "$SKILL_TXT" \
    ".claude/skills/repo/resync-ignore"

# ---------------------------------------------------------------------------
echo ""
echo "14. Two pin-list locations — every diagnostic names the real file(s),"
echo "    and a path pinned in both lists is listed once"
# ---------------------------------------------------------------------------
# #884 added `.repo/resync-ignore`, read as ONE list with the legacy
# `.claude/skills/repo/resync-ignore`. The copy-mode --dry-run heading, the
# "pinned but absent" hint and uninstall's warning each spelled out the legacy
# path regardless of where the pins came from, and the loader kept a path
# pinned in both files twice (#1150).
REPO_IGNORE_REL=".repo/resync-ignore"
DEAD_DST=".claude/commands/repo/nowhere.md"

pin_repo() {  # <target> <line>... — append entries to the target's .repo pin list
    local tgt="$1"; shift
    mkdir -p "$tgt/.repo"
    printf '%s\n' "$@" >>"$tgt/$REPO_IGNORE_REL"
}

DRY_OUT=""; DRY_RC=0
dry_run_install() {  # <target> — copy-mode --dry-run output in DRY_OUT, status in DRY_RC
    DRY_OUT="$( cd "$1" && HOME="$FAKE_HOME" bash "$SRC/install.sh" --dry-run "$1" 2>&1 </dev/null )"
    DRY_RC=$?
}

UN_OUT=""
uninstall_declined() {  # <target> — uninstall.sh output, answering n at the prompt, in UN_OUT
    UN_OUT="$( cd "$1" && HOME="$FAKE_HOME" bash "$SRC/uninstall.sh" "$1" 2>&1 <<<"n" )"
}

dry_run_pin_block() {  # <dry-run output> — the paths under the pin heading, in order
    awk '/^Pinned as repo-owned in/{ f = 1; next } f && /^  \./ { print; next } f { exit }' <<<"$1"
}

for case_name in legacy repo both; do
    legacy_pins=(); repo_pins=()
    expected_lists="$IGNORE_REL"             # the file(s) every diagnostic must name, ", "-joined
    expected_entries=("$SCRUB_DST" "$DEAD_DST")
    live_pins=("$SCRUB_DST")
    absent_rel=""                            # the other location, which must NOT be named
    case "$case_name" in
        legacy) legacy_pins=("$SCRUB_DST" "$DEAD_DST"); absent_rel="$REPO_IGNORE_REL" ;;
        repo)   repo_pins=("$SCRUB_DST" "$DEAD_DST"); expected_lists="$REPO_IGNORE_REL"; absent_rel="$IGNORE_REL" ;;
        both)   legacy_pins=("$SCRUB_DST" "$DEAD_DST")
                repo_pins=("$SCRUB_DST" "$DEAD_DST" "$TIDY_DST")
                expected_lists="$IGNORE_REL, $REPO_IGNORE_REL"
                expected_entries=("$SCRUB_DST" "$DEAD_DST" "$TIDY_DST")
                live_pins=("$SCRUB_DST" "$TIDY_DST") ;;
    esac

    # First install into a pinned consumer: the "pinned but absent" hint.
    TA="$SCRATCH/t14-$case_name-first"; new_target "$TA"
    [[ "${#legacy_pins[@]}" -gt 0 ]] && pin "$TA" "${legacy_pins[@]}"
    [[ "${#repo_pins[@]}" -gt 0 ]] && pin_repo "$TA" "${repo_pins[@]}"
    LOADED="$( source "$IGNORE_LIB"; resync_ignore_load "$TA"
               printf '%s\n' ${RESYNC_IGNORE_ENTRIES[@]+"${RESYNC_IGNORE_ENTRIES[@]}"} )"
    assert_eq "$case_name: the loader holds each parsed entry once, legacy file first" \
        "$(printf '%s\n' "${expected_entries[@]}")" "$LOADED"
    do_install "$SRC" "$TA" --no-codex
    assert_eq "$case_name: a first install with pins exits 0" "0" "$IN_RC"
    assert_contains "$case_name: the pinned-but-absent hint names the real list(s)" "$IN_OUT" \
        "remove the entry from $expected_lists if you want the shipped copy back."
    assert_eq "$case_name: a pin that matches nothing is reported once" "1" \
        "$(grep -cF "pin had no effect: '$DEAD_DST'" <<<"$IN_OUT")"
    if [[ -n "$absent_rel" ]]; then
        assert_not_contains "$case_name: the hint does not name a list that does not exist" "$IN_OUT" "$absent_rel"
    fi

    # An installed consumer: the --dry-run heading and uninstall's warning.
    TB="$SCRATCH/t14-$case_name-installed"; new_target "$TB"
    do_install "$SRC" "$TB" --no-codex
    for p in "${live_pins[@]}"; do customize "$TB/$p"; done
    [[ "${#legacy_pins[@]}" -gt 0 ]] && pin "$TB" "${legacy_pins[@]}"
    [[ "${#repo_pins[@]}" -gt 0 ]] && pin_repo "$TB" "${repo_pins[@]}"
    dry_run_install "$TB"
    assert_eq "$case_name: --dry-run exits 0" "0" "$DRY_RC"
    assert_contains "$case_name: the --dry-run heading names the real list(s)" "$DRY_OUT" \
        "Pinned as repo-owned in $expected_lists — NOT written (C10):"
    assert_eq "$case_name: --dry-run lists each pin once, first-seen order" \
        "$(printf '  %s\n' "${expected_entries[@]}")" "$(dry_run_pin_block "$DRY_OUT")"
    uninstall_declined "$TB"
    assert_contains "$case_name: uninstall names the real list(s) before removing" "$UN_OUT" \
        "This repo declares paths repo-owned in $expected_lists. Uninstall removes"
    assert_contains "$case_name: answering n cancels the uninstall" "$UN_OUT" "Uninstall cancelled"
    for p in "${expected_entries[@]}"; do
        assert_eq "$case_name: uninstall lists $p once" "1" "$(grep -cF "⚠   $p" <<<"$UN_OUT")"
    done
    if [[ -n "$absent_rel" ]]; then
        assert_not_contains "$case_name: --dry-run does not name a list that does not exist" "$DRY_OUT" "$absent_rel"
        assert_not_contains "$case_name: uninstall does not name a list that does not exist" "$UN_OUT" "$absent_rel"
    fi
    do_install "$SRC" "$TB" --no-codex
    assert_eq "$case_name: a reinstall over the pins exits 0" "0" "$IN_RC"
    for p in "${live_pins[@]}"; do
        if has_local_mark "$TB/$p"; then ok "$case_name: the pin still protects $p"; else no "$case_name: the pin still protects $p"; fi
    done
done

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
