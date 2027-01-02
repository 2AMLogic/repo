#!/usr/bin/env bash
# Test suite for scripts/repo/resync-installed.sh — the consumer-side resync
# required by INSTALLER-CONTRACT.md C7 (repo#156).
#
# Usage: ./commands/repo/tests/test-resync-installed.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-repo-scrub-forks.sh: pure bash, no
# framework, PASS/FAIL/TOTAL counters and a summary block. `pnpm test` delegates
# to this file via hooks/repo/tests/run.sh.
#
# WHY THIS FILE EXISTS: the three properties C7 names are exactly the three that
# are invisible until they bite a consumer, so each gets direct coverage here:
#   1. --dry-run really changes nothing (asserted by fingerprinting the whole
#      installed tree before and after, not by trusting the report);
#   2. it NEVER uninstalls (a consumer-local file with no source counterpart
#      survives and is named in the report);
#   3. it is idempotent (a second run reports zero writes).
# Plus the failure modes that would otherwise be silent: a target that was never
# installed, an unresolvable source clone, a --dev (symlinked) install, and the
# C5/C6 split that keeps the per-machine `last_resync` stamp OUT of the tracked
# metadata file.
#
# Every fixture lives under a scratch dir with HOME redirected, so nothing here
# can touch the developer's real repos or shell rc files.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
RESYNC_SRC="$REPO_ROOT/scripts/repo/resync-installed.sh"
CONTRACT="$REPO_ROOT/INSTALLER-CONTRACT.md"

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
# assert_file and listing_diff are specific to this suite (not part of the
# shared set).
assert_file() { if [[ -f "$2" ]]; then ok "$1"; else no "$1" "no such file: $2"; fi; }
# assert_bytes <label> <actual-file> <expected-file> — byte-exact comparison:
# `$(cat …)` strips trailing newlines and NUL bytes alike.
assert_bytes() { if cmp -s "$2" "$3"; then ok "$1"; else no "$1" "$(diff -u "$3" "$2" 2>&1 | head -25)"; fi; }
# listing_diff <names-a> <names-b> — the names A holds that B lacks, blank
# lines dropped, sorted: the one-sided remainder of a failed set comparison.
listing_diff() {
    comm -23 <(printf '%s\n' "$1" | grep -v '^$' | LC_ALL=C sort -u) \
             <(printf '%s\n' "$2" | grep -v '^$' | LC_ALL=C sort -u)
}

if [[ ! -f "$RESYNC_SRC" ]]; then
    echo "FATAL: resync-installed.sh not found at $RESYNC_SRC" >&2
    exit 1
fi

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# ---------------------------------------------------------------------------
# Fixture builders.
#
# The source fixture is a COPY of this repo's installable surfaces (not this
# repo itself) so tests can bump VERSION and edit command files to simulate
# upstream movement without ever writing to the working tree they run from.
# ---------------------------------------------------------------------------
FAKE_HOME="$SCRATCH/home"
mkdir -p "$FAKE_HOME"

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

new_target() {  # <dir> — an empty git repo to install into
    mkdir -p "$1"
    git_fixture_init "$1"
}

do_install() {  # <source> <target> [extra install.sh args...]
    local src="$1" tgt="$2"; shift 2
    ( cd "$tgt" && HOME="$FAKE_HOME" bash "$src/install.sh" -y "$@" "$tgt" ) >/dev/null 2>&1
}

# run_resync <target> [args...] — runs with cwd = target, captures stdout+stderr
RS_OUT=""; RS_RC=0
run_resync() {
    local tgt="$1"; shift
    RS_OUT="$( cd "$tgt" && HOME="$FAKE_HOME" bash "$RESYNC_SRC" "$@" 2>&1 )"
    RS_RC=$?
}

# tree_fingerprint <dir> — a stable content+mode manifest of every file under
# <dir>, used to prove --dry-run wrote nothing at all (rather than trusting the
# script's own report of what it would have done).
tree_fingerprint() {
    ( cd "$1" && find . -type f -o -type l | LC_ALL=C sort | while IFS= read -r f; do
        if [[ -L "$f" ]]; then
            printf '%s SYMLINK %s\n' "$f" "$(readlink "$f")"
        else
            printf '%s %s %s\n' "$f" "$(cksum <"$f")" "$([[ -x "$f" ]] && echo x || echo -)"
        fi
      done )
}

echo "resync-installed.sh test suite"
echo "=============================="

# ---------------------------------------------------------------------------
echo ""
echo "-- packaging: install.sh ships the script --"
SRC="$SCRATCH/src"; TGT="$SCRATCH/tgt"
new_source "$SRC"
new_target "$TGT"
do_install "$SRC" "$TGT"

INSTALLED="$TGT/.claude/skills/repo/scripts/resync-installed.sh"
assert_file "install.sh installs resync-installed.sh into the skill scripts dir" "$INSTALLED"
if [[ -x "$INSTALLED" ]]; then ok "the installed copy is executable"; else no "the installed copy is executable"; fi

INSTALL_SH="$(cat "$REPO_ROOT/install.sh")"
assert_contains "install.sh copies scripts/repo/resync-installed.sh" \
    "$INSTALL_SH" "scripts/repo/resync-installed.sh"
assert_contains "install.sh --dry-run enumerates the resync script" \
    "$INSTALL_SH" '.claude/skills/repo/scripts/resync-installed.sh"'

DRY_INSTALL="$( cd "$TGT" && HOME="$FAKE_HOME" bash "$SRC/install.sh" --dry-run "$TGT" 2>&1 )"
assert_contains "install.sh --dry-run lists the resync script as a planned write" \
    "$DRY_INSTALL" "scripts/resync-installed.sh"

# repo#298: SKILL.md/README.md/scrub.md all document repo-scrub-forks.sh as
# installed to .claude/skills/repo/scripts/, so install.sh must actually copy
# it there (and the resync plan must know about it) — same shape as the
# resync-installed.sh assertions above.
SCRUB_INSTALLED="$TGT/.claude/skills/repo/scripts/repo-scrub-forks.sh"
assert_file "install.sh installs repo-scrub-forks.sh into the skill scripts dir" "$SCRUB_INSTALLED"
if [[ -x "$SCRUB_INSTALLED" ]]; then ok "the installed repo-scrub-forks.sh copy is executable"; else no "the installed repo-scrub-forks.sh copy is executable"; fi

assert_contains "install.sh copies scripts/repo/repo-scrub-forks.sh" \
    "$INSTALL_SH" "scripts/repo/repo-scrub-forks.sh"
assert_contains "install.sh --dry-run enumerates repo-scrub-forks.sh" \
    "$INSTALL_SH" '.claude/skills/repo/scripts/repo-scrub-forks.sh"'
assert_contains "install.sh --dry-run lists repo-scrub-forks.sh as a planned write" \
    "$DRY_INSTALL" "scripts/repo-scrub-forks.sh"

RESYNC_SRC_BODY="$(cat "$RESYNC_SRC")"
assert_contains "resync-installed.sh's plan includes repo-scrub-forks.sh" \
    "$RESYNC_SRC_BODY" 'plan "scripts/repo/repo-scrub-forks.sh"'

# repo#505: optimize-ci.md invokes repo-optimize-ci.py from the installed
# scripts dir, so it must ship there and stay in the resync plan — same shape.
OC_INSTALLED="$TGT/.claude/skills/repo/scripts/repo-optimize-ci.py"
assert_file "install.sh installs repo-optimize-ci.py into the skill scripts dir" "$OC_INSTALLED"
if [[ -x "$OC_INSTALLED" ]]; then ok "the installed repo-optimize-ci.py copy is executable"; else no "the installed repo-optimize-ci.py copy is executable"; fi
assert_contains "install.sh --dry-run lists repo-optimize-ci.py as a planned write" \
    "$DRY_INSTALL" "scripts/repo-optimize-ci.py"
assert_contains "resync-installed.sh's plan includes repo-optimize-ci.py" \
    "$RESYNC_SRC_BODY" 'plan "scripts/repo/repo-optimize-ci.py"'

# ---------------------------------------------------------------------------
echo ""
echo "-- a fresh install is already in sync --"
run_resync "$TGT" --dry-run
assert_eq "dry-run on a fresh install exits 0" "0" "$RS_RC"
assert_contains "dry-run on a fresh install reports in-sync" "$RS_OUT" "Already in sync"
assert_not_contains "dry-run on a fresh install syncs nothing" "$RS_OUT" "would sync"

run_resync "$TGT"
assert_eq "apply on a fresh install exits 0" "0" "$RS_RC"
assert_contains "apply on a fresh install reports in-sync" "$RS_OUT" "Already in sync"

# ---------------------------------------------------------------------------
echo ""
echo "-- --dry-run detects drift and writes NOTHING --"
printf '\nlocal drift\n' >>"$TGT/.claude/commands/repo/help.md"
rm -f "$TGT/.claude/skills/repo/hooks/guard-destructive.sh"

BEFORE="$(tree_fingerprint "$TGT")"
run_resync "$TGT" --dry-run
AFTER="$(tree_fingerprint "$TGT")"

assert_eq "dry-run with drift exits 2" "2" "$RS_RC"
assert_contains "dry-run names the drifted command file" "$RS_OUT" "would sync .claude/commands/repo/help.md"
assert_contains "dry-run names the missing hook as an addition" "$RS_OUT" "would add .claude/skills/repo/hooks/guard-destructive.sh"
assert_contains "dry-run says nothing was written" "$RS_OUT" "nothing written"
assert_eq "dry-run left the installed tree byte-identical" "$BEFORE" "$AFTER"

# ---------------------------------------------------------------------------
echo ""
echo "-- apply restores drift, then is idempotent --"
run_resync "$TGT"
assert_eq "apply with drift exits 0" "0" "$RS_RC"
assert_contains "apply reports the resynced file" "$RS_OUT" "synced    .claude/commands/repo/help.md"
assert_contains "apply reports the re-added hook" "$RS_OUT" "added     .claude/skills/repo/hooks/guard-destructive.sh"

if cmp -s "$SRC/commands/repo/help.md" "$TGT/.claude/commands/repo/help.md"; then
    ok "the drifted command file now matches the source"
else
    no "the drifted command file now matches the source"
fi
assert_file "the deleted hook was restored" "$TGT/.claude/skills/repo/hooks/guard-destructive.sh"
if [[ -x "$TGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then
    ok "the restored hook is executable"
else
    no "the restored hook is executable"
fi

run_resync "$TGT"
assert_eq "the second apply exits 0" "0" "$RS_RC"
assert_contains "the second apply is a no-op" "$RS_OUT" "Already in sync"
assert_not_contains "the second apply syncs nothing" "$RS_OUT" "synced    ."

run_resync "$TGT" --dry-run
assert_eq "dry-run after apply exits 0 (in sync)" "0" "$RS_RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- a deleted or edited reference guide is restored on both surfaces (repo#1305) --"
# skills/repo/references/*.md ships to the Claude and the Codex surface, and
# command bodies point at those paths, so a consumer that lost a guide or
# edited one must get the shipped file back. Compared against the SOURCE, not
# against a second install: a plan that omitted the directory would leave the
# drifted files exactly as they are, and only a content comparison notices.
RFTGT="$SCRATCH/tgt-references"
new_target "$RFTGT"
do_install "$SRC" "$RFTGT"
REF_NAMES=()
for _ref in "$REPO_ROOT"/skills/repo/references/*.md; do REF_NAMES+=("${_ref##*/}"); done
if [[ ${#REF_NAMES[@]} -ge 2 ]]; then
    ok "the source ships at least two reference guides (fixture precondition)"
else
    no "the source ships at least two reference guides (fixture precondition)"
fi
REF_MISSING="${REF_NAMES[0]:-}"
REF_MODIFIED="${REF_NAMES[1]:-}"
for _rf_rel in .claude/skills/repo/references .agents/skills/repo/references; do
    printf '\nlocal drift\n' >>"$RFTGT/$_rf_rel/$REF_MODIFIED"
    rm -f "$RFTGT/$_rf_rel/$REF_MISSING"
done
run_resync "$RFTGT" --dry-run
assert_eq "dry-run with a deleted and an edited guide exits 2" "2" "$RS_RC"
assert_contains "dry-run names the deleted guide as an addition" \
    "$RS_OUT" "would add .claude/skills/repo/references/$REF_MISSING"
assert_contains "dry-run names the edited guide as a sync" \
    "$RS_OUT" "would sync .claude/skills/repo/references/$REF_MODIFIED"
assert_contains "dry-run names the deleted Codex-side guide as an addition" \
    "$RS_OUT" "would add .agents/skills/repo/references/$REF_MISSING"
assert_contains "dry-run names the edited Codex-side guide as a sync" \
    "$RS_OUT" "would sync .agents/skills/repo/references/$REF_MODIFIED"
run_resync "$RFTGT"
assert_eq "apply with a deleted and an edited guide exits 0" "0" "$RS_RC"
# Both directories hold exactly the shipped set again, each file with the
# shipped bytes; an assertion that fails names the guides still missing, not
# shipped, or differing from the source.
for _rf_rel in .claude/skills/repo/references .agents/skills/repo/references; do
    _rf_listing="$(ls -1A "$RFTGT/$_rf_rel" 2>/dev/null)"
    _rf_absent="$(listing_diff "$(printf '%s\n' "${REF_NAMES[@]}")" "$_rf_listing")"
    _rf_extra="$(listing_diff "$_rf_listing" "$(printf '%s\n' "${REF_NAMES[@]}")")"
    if [[ -z "$_rf_absent" && -z "$_rf_extra" ]]; then
        ok "resync restores exactly the shipped guide set under $_rf_rel"
    else
        no "resync restores exactly the shipped guide set under $_rf_rel" \
            "still missing:"$'\n'"$_rf_absent"$'\n'"not shipped:"$'\n'"$_rf_extra"
    fi
    _rf_differs=""
    for _ref_name in "${REF_NAMES[@]}"; do
        cmp -s "$REPO_ROOT/skills/repo/references/$_ref_name" "$RFTGT/$_rf_rel/$_ref_name" \
            || _rf_differs+="$_ref_name"$'\n'
    done
    if [[ -z "$_rf_differs" ]]; then
        ok "every guide under $_rf_rel is byte-identical to its shipped source after resync"
    else
        no "every guide under $_rf_rel is byte-identical to its shipped source after resync" \
            "${_rf_differs%$'\n'}"
    fi
done
run_resync "$RFTGT" --dry-run
assert_eq "dry-run after the repair is in sync" "0" "$RS_RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- it NEVER uninstalls --"
mkdir -p "$TGT/.claude/commands/repo"
echo "consumer-local command" >"$TGT/.claude/commands/repo/local-only.md"
echo "consumer notes" >"$TGT/.claude/skills/repo/notes.md"
printf '{"guards":{"sqlDdl":false}}\n' >"$TGT/.claude/skills/repo/config.json"

run_resync "$TGT"
assert_eq "apply with consumer-local files exits 0" "0" "$RS_RC"
assert_file "a consumer-local command file survives resync" "$TGT/.claude/commands/repo/local-only.md"
assert_file "a consumer-local skill file survives resync" "$TGT/.claude/skills/repo/notes.md"
assert_file "the consumer's config.json survives resync" "$TGT/.claude/skills/repo/config.json"
assert_contains "the report names what it left alone" "$RS_OUT" "left alone"
assert_contains "the left-alone list names the consumer command" "$RS_OUT" "local-only.md"
assert_not_contains "config.json is not reported as an orphan" "$RS_OUT" "config.json"

# Every removal in this script targets a temp file it created itself or
# the staged marker from an otherwise empty stale managed skill directory.
# $block_file/$scratch/$CLAUDE_MD_BLOCK_BACKUP (repo#407) are sync_claude_md_block()'s
# own mktemp-created staging files for the CLAUDE.md version-token restamp.
RESYNC_BODY="$(grep -nE '(^|[^[:alnum:]_])(rm|unlink)[[:space:]]' "$RESYNC_SRC" \
    | grep -v '^[0-9]*:#' | grep -v 'rm -f "\$tmp"' | grep -v 'rm -rf "\$SCRATCH"' \
    | grep -v 'rm -f "\$block_file"' | grep -v 'rm -f "\$CLAUDE_MD_BLOCK_BACKUP"' \
    | grep -v 'rm -f -- "\$backup/SKILL.md"')"
assert_eq "no rm/unlink targets anything but staging files" "" "$RESYNC_BODY"

# Stale skill cleanup (repo#676, repo#1458) must use a nonrecursive rmdir
# after staging the managed marker, so an entry that arrives late survives.
assert_eq "exactly one rmdir of the stale skill directory" "1" \
    "$(grep -cF 'rmdir -- "$dir"' "$RESYNC_SRC")"
STALE_LOOP="$(sed -n '/^  for _d in /,/remove_stale_skill_dir "\$_d"/p' "$RESYNC_SRC")"
assert_contains "the stale removal only walks repo-<verb> dirs under the Codex skills root" \
    "$STALE_LOOP" '"$TARGET/$CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX"*/'
assert_contains "the stale removal skips any dir without our managed marker" \
    "$STALE_LOOP" 'codex_skill_is_managed "$_d/SKILL.md" --include-pinned || continue'
# shellcheck disable=SC2016
assert_contains "the stale removal inspects all entries before removing a skill" \
    "$STALE_LOOP" 'stale_skill_dir_local_entries "$_d"'

# ---------------------------------------------------------------------------
echo ""
echo "-- an unfiltered install picks up NEW upstream commands --"
cat >"$SRC/commands/repo/brandnew.md" <<'EOF'
---
name: "brandnew"
description: "A command added upstream after the install"
domain: repo
type: command
user-invocable: true
---
# /repo:brandnew
EOF
run_resync "$TGT" --dry-run
assert_eq "dry-run sees the new upstream command as drift" "2" "$RS_RC"
assert_contains "dry-run names the new upstream command" "$RS_OUT" "would add .claude/commands/repo/brandnew.md"
run_resync "$TGT"
assert_file "apply installs the new upstream command" "$TGT/.claude/commands/repo/brandnew.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- a --skills= (filtered) install is NOT widened --"
FTGT="$SCRATCH/tgt-filtered"
new_target "$FTGT"
do_install "$SRC" "$FTGT" "--skills=reset"
FMETA="$FTGT/.claude/skills/repo/install-metadata.json"
assert_contains "a filtered install records filtered:true" "$(cat "$FMETA")" '"filtered": true'
run_resync "$FTGT" --dry-run
assert_eq "dry-run on a filtered install is in sync" "0" "$RS_RC"
run_resync "$FTGT"
if [[ ! -e "$FTGT/.claude/commands/repo/brandnew.md" ]]; then
    ok "resync does not add commands the operator filtered out"
else
    no "resync does not add commands the operator filtered out"
fi
assert_file "the filtered install keeps the commands it did install" "$FTGT/.claude/commands/repo/reset.md"
assert_contains "an unfiltered install records filtered:false" \
    "$(cat "$TGT/.claude/skills/repo/install-metadata.json")" '"filtered": false'

# ---------------------------------------------------------------------------
echo ""
echo "-- repo#1458: a stale Codex skill dir that holds local files is kept, not dropped --"
SL_TGT="$SCRATCH/stale-local"
new_target "$SL_TGT"
do_install "$SRC" "$SL_TGT" "--skills=reset,tidy,scrub,audit"
do_install "$SRC" "$SL_TGT" "--skills=reset"
SL_POP="$SL_TGT/.agents/skills/repo-tidy"
SL_DOT="$SL_TGT/.agents/skills/repo-audit"
SL_POP_REL=".agents/skills/repo-tidy/"
SL_DOT_REL=".agents/skills/repo-audit/"
SL_PURE_REL=".agents/skills/repo-scrub/"
SL_PURE_DIR="$SL_TGT/.agents/skills/repo-scrub"
SL_KEPT_POP="kept      $SL_POP_REL"
SL_KEPT_DOT="kept      $SL_DOT_REL"
mkdir -p "$SL_POP/notes"
printf 'nested note\n' >"$SL_POP/notes/note.md"
printf 'dot\n' >"$SL_POP/.local-note"
printf 'hidden only\n' >"$SL_DOT/.hidden-note"
assert_contains "stale skill with local files: the stale skill carries the managed marker" \
    "$(cat "$SL_POP/SKILL.md")" "<!-- repo-skills:codex-managed -->"
SL_TREE_BEFORE="$(tree_fingerprint "$SL_TGT")"
SL_POP_BEFORE="$(tree_fingerprint "$SL_POP")"
SL_DOT_BEFORE="$(tree_fingerprint "$SL_DOT")"

run_resync "$SL_TGT" --dry-run
assert_eq "stale skill with local files: preview exits 2 (the bare stale dir still drifts)" "2" "$RS_RC"
assert_contains "stale skill with local files: preview names the populated dir as kept" "$RS_OUT" "$SL_KEPT_POP"
assert_contains "stale skill with local files: preview names the hidden-only dir as kept" "$RS_OUT" "$SL_KEPT_DOT"
assert_not_contains "stale skill with local files: preview offers no drop of the populated dir" "$RS_OUT" "would drop $SL_POP_REL"
assert_not_contains "stale skill with local files: preview offers no drop of the hidden-only dir" "$RS_OUT" "would drop $SL_DOT_REL"
assert_contains "stale skill with local files: preview still offers to drop the bare stale dir" "$RS_OUT" "would drop $SL_PURE_REL"
assert_eq "stale skill with local files: preview wrote nothing" "$SL_TREE_BEFORE" "$(tree_fingerprint "$SL_TGT")"

run_resync "$SL_TGT"
assert_eq "stale skill with local files: apply exits 0" "0" "$RS_RC"
assert_contains "stale skill with local files: apply names the populated dir as kept" "$RS_OUT" "$SL_KEPT_POP"
assert_contains "stale skill with local files: apply names the hidden-only dir as kept" "$RS_OUT" "$SL_KEPT_DOT"
assert_contains "stale skill with local files: apply removed the bare stale dir" "$RS_OUT" "removed   $SL_PURE_REL"
if [[ -e "$SL_PURE_DIR" ]]; then
    no "stale skill with local files: the bare stale dir is gone after apply" "$SL_PURE_REL still exists"
else
    ok "stale skill with local files: the bare stale dir is gone after apply"
fi
assert_eq "stale skill with local files: the populated dir is byte-for-byte intact" "$SL_POP_BEFORE" "$(tree_fingerprint "$SL_POP")"
assert_eq "stale skill with local files: the hidden-only dir is byte-for-byte intact" "$SL_DOT_BEFORE" "$(tree_fingerprint "$SL_DOT")"
assert_file "stale skill with local files: the stale SKILL.md survives beside local files" "$SL_POP/SKILL.md"
assert_file "stale skill with local files: the local dotfile survives" "$SL_POP/.local-note"
assert_file "stale skill with local files: the nested note survives" "$SL_POP/notes/note.md"

run_resync "$SL_TGT"
assert_eq "stale skill with local files: second apply exits 0" "0" "$RS_RC"
assert_contains "stale skill with local files: second run reports in sync" "$RS_OUT" "Already in sync"
assert_not_contains "stale skill with local files: second run has no pending removal" "$RS_OUT" "would drop"
assert_not_contains "stale skill with local files: second run removed nothing" "$RS_OUT" "removed   "
assert_contains "stale skill with local files: second run still names the kept dir" "$RS_OUT" "$SL_KEPT_POP"
assert_eq "stale skill with local files: second run leaves the populated dir intact" "$SL_POP_BEFORE" "$(tree_fingerprint "$SL_POP")"

# Reinstall and narrow again for the review regressions. The late-entry shim
# writes a consumer file after the marker has been moved out of the directory.
echo ""
echo "-- repo#1458: case variants, unreadable directories and late consumer files --"
do_install "$SRC" "$SL_TGT" "--skills=reset,branches,deps,scrub"
do_install "$SRC" "$SL_TGT" "--skills=reset"
SL_CASE="$SL_TGT/.agents/skills/repo-branches"
SL_DENIED="$SL_TGT/.agents/skills/repo-deps"
SL_LATE="$SL_TGT/.agents/skills/repo-scrub"
SL_CASE_REL=".agents/skills/repo-branches/"
SL_DENIED_REL=".agents/skills/repo-deps/"
SL_LATE_REL=".agents/skills/repo-scrub/"
SL_CASE_DISTINCT=false
if [[ ! -e "$SL_CASE/skill.md" ]]; then
    SL_CASE_DISTINCT=true
    printf 'consumer lowercase skill\n' >"$SL_CASE/skill.md"
    SL_CASE_BEFORE="$(tree_fingerprint "$SL_CASE")"
else
    skip "case-variant skill beside SKILL.md" "case-insensitive filesystem"
fi
printf 'unlistable local note\n' >"$SL_DENIED/note.md"
SL_DENIED_BEFORE="$(tree_fingerprint "$SL_DENIED")"
SL_DENIED_UNREADABLE=false
chmod 300 "$SL_DENIED"
if [[ ! -r "$SL_DENIED" ]]; then
    SL_DENIED_UNREADABLE=true
else
    skip "unreadable stale skill directory" "process can list the directory despite chmod"
fi
SL_LATE_MARKER="$(cksum <"$SL_LATE/SKILL.md")"

RS_OUT="$(cd "$SL_TGT" && HOME="$FAKE_HOME" bash -O nocasematch "$RESYNC_SRC" --dry-run 2>&1)"
RS_RC=$?
assert_eq "stale skill edge cases: preview exits 2 for the bare stale directory" "2" "$RS_RC"
if [[ "$SL_CASE_DISTINCT" == true ]]; then
    assert_contains "nocasematch preview keeps a separate lowercase skill" "$RS_OUT" "kept      $SL_CASE_REL"
    assert_not_contains "nocasematch preview does not offer to drop the lowercase skill" "$RS_OUT" "would drop $SL_CASE_REL"
    assert_eq "nocasematch preview preserves both case variants" "$SL_CASE_BEFORE" "$(tree_fingerprint "$SL_CASE")"
fi
if [[ "$SL_DENIED_UNREADABLE" == true ]]; then
    assert_contains "preview explains why the unlistable directory is kept" "$RS_OUT" "$SL_DENIED_REL  (verb not in this install; could not inspect directory contents)"
    assert_not_contains "preview does not offer to drop the unlistable dir" "$RS_OUT" "would drop $SL_DENIED_REL"
fi
assert_contains "preview still offers to drop the bare stale directory" "$RS_OUT" "would drop $SL_LATE_REL"

SL_BIN="$SCRATCH/stale-rmdir-bin"
mkdir -p "$SL_BIN"
SL_REAL_RMDIR="$(command -v rmdir)"
cat >"$SL_BIN/rmdir" <<'SHIM'
#!/usr/bin/env bash
if [[ "${!#}" == "$SL_LATE" ]]; then
    printf 'late local note\n' >"$SL_LATE/.late"
fi
exec "$SL_REAL_RMDIR" "$@"
SHIM
chmod +x "$SL_BIN/rmdir"
RS_OUT="$(cd "$SL_TGT" && HOME="$FAKE_HOME" PATH="$SL_BIN:$PATH" SL_LATE="$SL_LATE" SL_REAL_RMDIR="$SL_REAL_RMDIR" bash -O nocasematch "$RESYNC_SRC" 2>&1)"
RS_RC=$?
assert_eq "late consumer entry prevents stale removal and reports failure" "1" "$RS_RC"
if [[ "$SL_CASE_DISTINCT" == true ]]; then
    assert_contains "nocasematch apply keeps the lowercase skill's directory" "$RS_OUT" "kept      $SL_CASE_REL"
    assert_eq "nocasematch apply preserves both case variants" "$SL_CASE_BEFORE" "$(tree_fingerprint "$SL_CASE")"
fi
if [[ "$SL_DENIED_UNREADABLE" == true ]]; then
    assert_contains "apply explains why the unlistable directory is kept" "$RS_OUT" "$SL_DENIED_REL  (verb not in this install; could not inspect directory contents)"
fi
chmod 700 "$SL_DENIED" 2>/dev/null || true
assert_eq "apply preserves the unlistable directory's files" "$SL_DENIED_BEFORE" "$(tree_fingerprint "$SL_DENIED")"
assert_contains "apply reports the failed stale removal" "$RS_OUT" "$SL_LATE_REL (stale skill removal failed)"
assert_not_contains "apply does not report the late-entry directory removed" "$RS_OUT" "removed   $SL_LATE_REL"
assert_eq "the late consumer file survives the removal attempt" "late local note" "$(cat "$SL_LATE/.late" 2>/dev/null)"
if [[ -f "$SL_LATE/SKILL.md" ]]; then
    assert_eq "failed rmdir restores the exact managed marker" "$SL_LATE_MARKER" "$(cksum <"$SL_LATE/SKILL.md")"
else
    no "failed rmdir restores the exact managed marker" "missing SKILL.md"
fi
run_resync "$SL_TGT"
assert_eq "retry with the late consumer file exits 0" "0" "$RS_RC"
assert_contains "retry reports the late-entry directory as kept" "$RS_OUT" "kept      $SL_LATE_REL"
assert_not_contains "retry has no remaining removals" "$RS_OUT" "removed   "

echo ""
echo "-- repo#1345: unreadable or unparseable Claude metadata refuses resync --"
UR_NOJQ_BIN="$SCRATCH/ur-nojq-bin"
mkdir -p "$UR_NOJQ_BIN"
for _ur_tool in bash sh git cat sed awk grep head tail tr sort uniq paste cmp chmod mkdir mktemp mv rm rmdir cp dirname basename date find cut wc env id readlink ls ln stat diff comm xargs tee touch uname pwd sha256sum shasum openssl; do
    _ur_path="$(command -v "$_ur_tool" 2>/dev/null || true)"
    [[ -n "$_ur_path" && -x "$_ur_path" ]] && ln -s "$_ur_path" "$UR_NOJQ_BIN/$_ur_tool"
done

ur_run_installed() {
    local tgt="$1"; shift
    RS_OUT="$( cd "$tgt" && HOME="$FAKE_HOME" bash "$tgt/.claude/skills/repo/scripts/resync-installed.sh" "$@" 2>&1 )"
    RS_RC=$?
}

ur_list_commands() {
    ( cd "$1/.claude/commands/repo" && ls -1 | LC_ALL=C sort )
}

if [[ "$(id -u)" -eq 0 ]]; then
    skip "unreadable Claude metadata refuses resync (chmod 000)" "running as root"
    skip "unreadable Codex metadata does not fail resync (chmod 000)" "running as root"
else
    UR_TGT="$SCRATCH/tgt-unreadable-meta"
    new_target "$UR_TGT"
    do_install "$SRC" "$UR_TGT" --skills=help --no-guard
    UR_META="$UR_TGT/.claude/skills/repo/install-metadata.json"
    UR_CMETA="$UR_TGT/.agents/skills/repo/install-metadata.json"
    sed 's/"layout_version": *[0-9][0-9]*/"layout_version": 1/' "$UR_META" >"$UR_META.new" && mv "$UR_META.new" "$UR_META"
    cp "$UR_META" "$SCRATCH/ur-claude-before.json"
    cp "$UR_CMETA" "$SCRATCH/ur-codex-before.json"
    assert_eq "unreadable meta fixture starts with only help.md" "help.md" "$(ur_list_commands "$UR_TGT")"

    chmod 000 "$UR_META"
    ur_run_installed "$UR_TGT" --quiet
    assert_eq "unreadable Claude metadata: installed resync --quiet exits 1" "1" "$RS_RC"
    assert_contains "unreadable Claude metadata: error names the unreadable file" \
        "$RS_OUT" ".claude/skills/repo/install-metadata.json"
    assert_eq "unreadable Claude metadata: command dir still holds only help.md" \
        "help.md" "$(ur_list_commands "$UR_TGT")"
    if [[ ! -e "$UR_TGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then
        ok "unreadable Claude metadata: guard-destructive.sh was not added"
    else
        no "unreadable Claude metadata: guard-destructive.sh was not added"
    fi
    cmp -s "$SCRATCH/ur-codex-before.json" "$UR_CMETA"
    assert_eq "unreadable Claude metadata: Codex metadata stays byte-identical" "0" "$?"
    assert_contains "unreadable Claude metadata: Codex metadata keeps filtered:true" "$(cat "$UR_CMETA")" '"filtered": true'
    assert_contains "unreadable Claude metadata: Codex metadata keeps guardHook:disabled" "$(cat "$UR_CMETA")" '"guardHook": "disabled"'
    assert_contains "unreadable Claude metadata: Codex metadata keeps guardHookInstalled:false" "$(cat "$UR_CMETA")" '"guardHookInstalled": false'

    RS_OUT="$( cd "$UR_TGT" && HOME="$FAKE_HOME" PATH="$UR_NOJQ_BIN" bash "$UR_TGT/.claude/skills/repo/scripts/resync-installed.sh" --quiet 2>&1 )"
    RS_RC=$?
    assert_eq "unreadable Claude metadata without jq: exits 1" "1" "$RS_RC"
    assert_contains "unreadable Claude metadata without jq: error names the unreadable file" \
        "$RS_OUT" ".claude/skills/repo/install-metadata.json"
    assert_eq "unreadable Claude metadata without jq: command dir still holds only help.md" \
        "help.md" "$(ur_list_commands "$UR_TGT")"
    if [[ ! -e "$UR_TGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then
        ok "unreadable Claude metadata without jq: guard-destructive.sh was not added"
    else
        no "unreadable Claude metadata without jq: guard-destructive.sh was not added"
    fi
    cmp -s "$SCRATCH/ur-codex-before.json" "$UR_CMETA"
    assert_eq "unreadable Claude metadata without jq: Codex metadata stays byte-identical" "0" "$?"

    chmod 644 "$UR_META"
    cmp -s "$SCRATCH/ur-claude-before.json" "$UR_META"
    assert_eq "unreadable Claude metadata: Claude metadata itself stayed byte-identical" "0" "$?"
    ur_run_installed "$UR_TGT" --quiet
    assert_eq "restored Claude metadata: installed resync exits 0" "0" "$RS_RC"
    assert_contains "restored Claude metadata: layout warning still fires" "$RS_OUT" "Layout version differs"
    assert_eq "restored Claude metadata: command dir stays filtered to help.md" \
        "help.md" "$(ur_list_commands "$UR_TGT")"
    if [[ ! -e "$UR_TGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then
        ok "restored Claude metadata: guard-destructive.sh stays absent"
    else
        no "restored Claude metadata: guard-destructive.sh stays absent"
    fi

    UR_CODEX_TGT="$SCRATCH/tgt-unreadable-codex"
    new_target "$UR_CODEX_TGT"
    do_install "$SRC" "$UR_CODEX_TGT"
    chmod 000 "$UR_CODEX_TGT/.agents/skills/repo/install-metadata.json"
    ur_run_installed "$UR_CODEX_TGT" --quiet
    assert_eq "readable Claude + unreadable Codex metadata: resync still exits 0" "0" "$RS_RC"
    chmod 644 "$UR_CODEX_TGT/.agents/skills/repo/install-metadata.json" 2>/dev/null || true
fi

UR_BAD_TGT="$SCRATCH/tgt-invalid-meta"
new_target "$UR_BAD_TGT"
do_install "$SRC" "$UR_BAD_TGT" --skills=help --no-guard
UR_BAD_META="$UR_BAD_TGT/.claude/skills/repo/install-metadata.json"
UR_BAD_CMETA="$UR_BAD_TGT/.agents/skills/repo/install-metadata.json"
cp "$UR_BAD_CMETA" "$SCRATCH/ur-bad-codex-before.json"

if command -v jq >/dev/null 2>&1; then
    for _ur_case in syntax empty array; do
        case "$_ur_case" in
            syntax) printf '{not valid json\n' >"$UR_BAD_META" ;;
            empty)  : >"$UR_BAD_META" ;;
            array)  printf '[]\n' >"$UR_BAD_META" ;;
        esac
        ur_run_installed "$UR_BAD_TGT" --quiet
        assert_eq "invalid Claude metadata ($_ur_case): installed resync --quiet exits 1" "1" "$RS_RC"
        assert_contains "invalid Claude metadata ($_ur_case): error names the metadata file" \
            "$RS_OUT" ".claude/skills/repo/install-metadata.json"
        assert_eq "invalid Claude metadata ($_ur_case): command dir still holds only help.md" \
            "help.md" "$(ur_list_commands "$UR_BAD_TGT")"
        if [[ ! -e "$UR_BAD_TGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then
            ok "invalid Claude metadata ($_ur_case): guard-destructive.sh was not added"
        else
            no "invalid Claude metadata ($_ur_case): guard-destructive.sh was not added"
        fi
        cmp -s "$SCRATCH/ur-bad-codex-before.json" "$UR_BAD_CMETA"
        assert_eq "invalid Claude metadata ($_ur_case): Codex metadata stays byte-identical" "0" "$?"
    done
else
    skip "syntactically invalid Claude metadata refuses resync" "jq not on PATH"
fi

: >"$UR_BAD_META"
RS_OUT="$( cd "$UR_BAD_TGT" && HOME="$FAKE_HOME" PATH="$UR_NOJQ_BIN" bash "$UR_BAD_TGT/.claude/skills/repo/scripts/resync-installed.sh" --quiet 2>&1 )"
RS_RC=$?
assert_eq "empty Claude metadata without jq: exits 1" "1" "$RS_RC"
assert_contains "empty Claude metadata without jq: error names the metadata file" \
    "$RS_OUT" ".claude/skills/repo/install-metadata.json"
cmp -s "$SCRATCH/ur-bad-codex-before.json" "$UR_BAD_CMETA"
assert_eq "empty Claude metadata without jq: Codex metadata stays byte-identical" "0" "$?"

UR_LEG_TGT="$SCRATCH/tgt-legacy-fields"
new_target "$UR_LEG_TGT"
do_install "$SRC" "$UR_LEG_TGT"
UR_LEG_META="$UR_LEG_TGT/.claude/skills/repo/install-metadata.json"
grep -v -E '"(filtered|guardHookInstalled|guardHook)"' "$UR_LEG_META" >"$UR_LEG_META.new" && mv "$UR_LEG_META.new" "$UR_LEG_META"
rm -f "$UR_LEG_TGT/.claude/commands/repo/brandnew.md" "$UR_LEG_TGT/.claude/skills/repo/hooks/guard-destructive.sh"
ur_run_installed "$UR_LEG_TGT" --quiet
assert_eq "legacy metadata lacking filtered and guardHook*: resync exits 0" "0" "$RS_RC"
assert_file "legacy metadata lacking filtered: defaults to unfiltered commands" \
    "$UR_LEG_TGT/.claude/commands/repo/brandnew.md"
assert_file "legacy metadata lacking guardHook*: defaults to refreshing guard" \
    "$UR_LEG_TGT/.claude/skills/repo/hooks/guard-destructive.sh"

RS_OUT="$( cd "$UR_LEG_TGT" && HOME="$FAKE_HOME" PATH="$UR_NOJQ_BIN" bash "$UR_LEG_TGT/.claude/skills/repo/scripts/resync-installed.sh" --quiet 2>&1 )"
RS_RC=$?
assert_eq "readable metadata without jq: resync exits 0" "0" "$RS_RC"

# ---------------------------------------------------------------------------
echo ""
echo "-- a deferred guard install (guardHookInstalled:false) is NOT re-added (repo#490) --"
GTGT="$SCRATCH/tgt-deferred-guard"
new_target "$GTGT"
mkdir -p "$GTGT/.claude"
cat >"$GTGT/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          { "type": "command", "command": "${CLAUDE_PROJECT_DIR}/.loom/hooks/guard-destructive.sh" }
        ]
      }
    ]
  }
}
EOF
do_install "$SRC" "$GTGT"
GMETA="$GTGT/.claude/skills/repo/install-metadata.json"
assert_contains "a deferred install records guardHookInstalled:false" \
    "$(cat "$GMETA")" '"guardHookInstalled": false'
if [[ ! -e "$GTGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then
    ok "the deferred install never wrote guard-destructive.sh"
else
    no "the deferred install never wrote guard-destructive.sh"
fi

run_resync "$GTGT" --dry-run
assert_eq "dry-run on a deferred-guard install is in sync" "0" "$RS_RC"
assert_not_contains "dry-run does not propose adding guard-destructive.sh back" \
    "$RS_OUT" "guard-destructive.sh"
run_resync "$GTGT"
if [[ ! -e "$GTGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then
    ok "apply resync still does not create guard-destructive.sh"
else
    no "apply resync still does not create guard-destructive.sh"
fi
assert_contains "resync's re-stamped metadata still records guardHookInstalled:false" \
    "$(cat "$GMETA")" '"guardHookInstalled": false'

PATH="$UR_NOJQ_BIN" run_resync "$GTGT"
assert_eq "resync without jq succeeds with a deferred guard" "0" "$RS_RC"
assert_eq "resync without jq keeps guardHookInstalled false" "false" "$(jq .guardHookInstalled "$GMETA")"
[[ ! -e "$GTGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]
assert_eq "resync without jq leaves the deferred guard absent" "0" "$?"

# An unfiltered, non-deferred install (TGT, established above) must record
# guardHookInstalled:true and keep refreshing a hand-deleted guard script — the
# deferral is selective, not a blanket "resync never touches this file".
assert_contains "a normal install records guardHookInstalled:true" \
    "$(cat "$TGT/.claude/skills/repo/install-metadata.json")" '"guardHookInstalled": true'
rm -f "$TGT/.claude/skills/repo/hooks/guard-destructive.sh"
run_resync "$TGT"
assert_file "resync restores a guard recorded as installed" \
    "$TGT/.claude/skills/repo/hooks/guard-destructive.sh"

# ---------------------------------------------------------------------------
echo ""
echo "-- release tag is recorded only when the source HEAD sits on one (repo#669) --"
TTGT="$SCRATCH/tgt-tag"
new_target "$TTGT"
TMETA="$TTGT/.claude/skills/repo/install-metadata.json"
TCMETA="$TTGT/.agents/skills/repo/install-metadata.json"
do_install "$SRC" "$TTGT"
assert_not_contains "an install from an untagged commit records no tag" "$(cat "$TMETA")" '"tag"'

git -C "$SRC" -c user.email=t@example.com -c user.name=Test tag -a v97.0.0 -m "Release v97.0.0" HEAD
run_resync "$TTGT"
assert_eq "resync from a tagged source exits 0" "0" "$RS_RC"
assert_contains "resync records the exact-match tag" "$(cat "$TMETA")" '"tag": "v97.0.0"'
assert_contains "resync records the tag in the Codex metadata too" "$(cat "$TCMETA")" '"tag": "v97.0.0"'
TAGGED_INSTALL="$SCRATCH/tgt-tag-install"
new_target "$TAGGED_INSTALL"
do_install "$SRC" "$TAGGED_INSTALL"
assert_contains "install.sh records the exact-match tag" \
    "$(cat "$TAGGED_INSTALL/.claude/skills/repo/install-metadata.json")" '"tag": "v97.0.0"'

git -C "$SRC" tag -d v97.0.0 >/dev/null
run_resync "$TTGT"
assert_not_contains "resync drops the tag key once HEAD is no longer tagged" "$(cat "$TMETA")" '"tag"'

# ---------------------------------------------------------------------------
echo ""
echo "-- an explicit guard opt-out (guardHook:disabled) survives resync (repo#557) --"
OTGT="$SCRATCH/tgt-guard-optout"
new_target "$OTGT"
do_install "$SRC" "$OTGT" --no-guard
OMETA="$OTGT/.claude/skills/repo/install-metadata.json"
OCMETA="$OTGT/.agents/skills/repo/install-metadata.json"
assert_contains "--no-guard records guardHook:disabled" "$(cat "$OMETA")" '"guardHook": "disabled"'
assert_contains "--no-guard records it in the Codex metadata too" "$(cat "$OCMETA")" '"guardHook": "disabled"'

FP_O="$(tree_fingerprint "$OTGT")"
run_resync "$OTGT" --dry-run
assert_eq "dry-run on an opted-out install is in sync" "0" "$RS_RC"
assert_not_contains "dry-run does not propose adding guard-destructive.sh" \
    "$RS_OUT" ".claude/skills/repo/hooks/guard-destructive.sh"
assert_contains "dry-run reports the guard opt-out" "$RS_OUT" "Destructive-command guard disabled"
assert_eq "dry-run on an opted-out install writes nothing" "$FP_O" "$(tree_fingerprint "$OTGT")"

# Bump the source so the apply run really re-stamps both metadata files.
echo "98.0.0" >"$SRC/VERSION"
run_resync "$OTGT"
assert_eq "apply resync on an opted-out install exits 0" "0" "$RS_RC"
if [[ ! -e "$OTGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then
    ok "resync does not restore a guard the operator opted out of"
else
    no "resync does not restore a guard the operator opted out of"
fi
assert_contains "Claude metadata was re-stamped" "$(cat "$OMETA")" '"version": "98.0.0"'
assert_contains "re-stamped Claude metadata keeps guardHook:disabled" "$(cat "$OMETA")" '"guardHook": "disabled"'
assert_contains "Codex metadata was re-stamped" "$(cat "$OCMETA")" '"version": "98.0.0"'
assert_contains "re-stamped Codex metadata keeps guardHook:disabled" "$(cat "$OCMETA")" '"guardHook": "disabled"'

# The policy overrides a stale/contradictory outcome field: even if
# guardHookInstalled were hand-edited to true, the opt-out wins.
sed 's/"guardHookInstalled": false/"guardHookInstalled": true/' "$OMETA" >"$OMETA.new" && mv "$OMETA.new" "$OMETA"
run_resync "$OTGT"
if [[ ! -e "$OTGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then
    ok "guardHook:disabled wins over guardHookInstalled:true"
else
    no "guardHook:disabled wins over guardHookInstalled:true"
fi

# Legacy metadata: no guardHook field and no guardHookInstalled field at all
# (pre-repo#490). Must keep the historical default — refresh the guard — and
# must not invent an opt-out on re-stamp.
LTGT="$SCRATCH/tgt-guard-legacy"
new_target "$LTGT"
do_install "$SRC" "$LTGT"
LMETA="$LTGT/.claude/skills/repo/install-metadata.json"
grep -v '"guardHookInstalled"' "$LMETA" >"$LMETA.new" && mv "$LMETA.new" "$LMETA"
rm -f "$LTGT/.claude/skills/repo/hooks/guard-destructive.sh"
run_resync "$LTGT"
assert_file "legacy metadata (no policy field) still gets the guard refreshed" \
    "$LTGT/.claude/skills/repo/hooks/guard-destructive.sh"
assert_not_contains "legacy re-stamp does not invent a guardHook policy" "$(cat "$LMETA")" '"guardHook"'

# ---------------------------------------------------------------------------
echo ""
echo "-- version stamping keeps the C5/C6 split --"
echo "99.9.9" >"$SRC/VERSION"
ORIGINAL_INSTALL="$(jq -r .installed_at "$TGT/.claude/skills/repo/.install-local.json")"
run_resync "$TGT"
assert_eq "apply after a source version bump exits 0" "0" "$RS_RC"
META="$(cat "$TGT/.claude/skills/repo/install-metadata.json")"
SIDE="$(cat "$TGT/.claude/skills/repo/.install-local.json")"
assert_contains "tracked metadata is re-stamped to the source version" "$META" '"version": "99.9.9"'
assert_not_contains "tracked metadata carries NO machine-local resync stamp (C5)" "$META" "last_resync"
assert_not_contains "tracked metadata carries no source path (C5)" "$META" '"source"'
assert_contains "the gitignored sidecar records last_resync (C6)" "$SIDE" "last_resync"
assert_contains "the sidecar still records the source path" "$SIDE" '"source"'
assert_contains "the sidecar preserves the original install timestamp" "$SIDE" "\"installed_at\": \"$ORIGINAL_INSTALL\""

# A dry run must never stamp anything either.
echo "99.9.10" >"$SRC/VERSION"
run_resync "$TGT" --dry-run
assert_contains "a dry run does not re-stamp the version" \
    "$(cat "$TGT/.claude/skills/repo/install-metadata.json")" '"version": "99.9.9"'

# ---------------------------------------------------------------------------
echo ""
echo "-- resync migrates the legacy inline install timestamp to the sidecar --"
DATE_SRC="$SCRATCH/date-src"; DATE_TGT="$SCRATCH/date-tgt"
new_source "$DATE_SRC"
new_target "$DATE_TGT"
do_install "$DATE_SRC" "$DATE_TGT" --skills=help --no-codex
DATE_META="$DATE_TGT/.claude/skills/repo/install-metadata.json"
DATE_SIDE="$DATE_TGT/.claude/skills/repo/.install-local.json"
INLINE_TIME="2026-07-17T14:23:45Z"
jq -c --arg src "$DATE_SRC" --arg stamp "$INLINE_TIME" '. + {source: $src, installed_at: $stamp}' \
    "$DATE_META" >"$DATE_META.new" && mv "$DATE_META.new" "$DATE_META"
rm -f "$DATE_SIDE"
printf '{{INSTALL_DATE}}\n' >"$DATE_SRC/commands/repo/help.md"

BEFORE="$(tree_fingerprint "$DATE_TGT")"
run_resync "$DATE_TGT" --dry-run
assert_eq "legacy preview sees the new template" "2" "$RS_RC"
assert_eq "legacy preview writes nothing" "$BEFORE" "$(tree_fingerprint "$DATE_TGT")"

for pass in first second; do
    run_resync "$DATE_TGT"
    assert_eq "legacy $pass apply succeeds" "0" "$RS_RC"
    assert_eq "legacy $pass apply preserves the full timestamp" "$INLINE_TIME" "$(jq -r .installed_at "$DATE_SIDE")"
    assert_eq "legacy $pass apply removes both inline fields" "false" \
        "$(jq 'has("installed_at") or has("source")' "$DATE_META")"
    assert_eq "legacy $pass apply renders only the install date" "2026-07-17" "$(cat "$DATE_TGT/.claude/commands/repo/help.md")"
done
assert_contains "the migrated date causes no drift on the second apply" "$RS_OUT" "Already in sync"

jq -c '.installed_at = "2025-01-02T03:04:05Z"' "$DATE_META" >"$DATE_META.new" && mv "$DATE_META.new" "$DATE_META"
PATH="$UR_NOJQ_BIN" run_resync "$DATE_TGT"
assert_eq "resync with conflicting timestamps succeeds" "0" "$RS_RC"
assert_eq "the sidecar timestamp wins over the inline value" "$INLINE_TIME" "$(jq -r .installed_at "$DATE_SIDE")"
assert_eq "rendering also uses the sidecar date" "2026-07-17" "$(cat "$DATE_TGT/.claude/commands/repo/help.md")"
assert_eq "resync without jq keeps filtered true" "true" "$(jq .filtered "$DATE_META")"
assert_eq "resync without jq preserves the selected commands" '["help"]' "$(jq -c .commands "$DATE_META")"
assert_eq "resync without jq installs no extra commands" "help.md" "$(ur_list_commands "$DATE_TGT")"
assert_contains "resync without jq reports no drift" "$RS_OUT" "Already in sync"

# ---------------------------------------------------------------------------
echo ""
echo "-- --quiet --"
printf '\nmore drift\n' >>"$TGT/.claude/commands/repo/help.md"
run_resync "$TGT" --quiet
assert_eq "--quiet apply exits 0" "0" "$RS_RC"
assert_eq "--quiet prints exactly one line" "1" "$(printf '%s\n' "$RS_OUT" | grep -c .)"
assert_contains "--quiet still prints the summary" "$RS_OUT" "synced"
# The summary counts legitimately mention "unchanged"; what --quiet must suppress
# is the per-file lines, i.e. any installed path.
assert_not_contains "--quiet prints no per-file paths" "$RS_OUT" ".claude/"

run_resync "$TGT" --quiet --dry-run
assert_eq "--quiet --dry-run on an in-sync tree exits 0" "0" "$RS_RC"
assert_eq "--quiet --dry-run prints exactly one line" "1" "$(printf '%s\n' "$RS_OUT" | grep -c .)"

# ---------------------------------------------------------------------------
echo ""
echo "-- loud failures instead of partial installs --"
BARE="$SCRATCH/never-installed"
new_target "$BARE"
run_resync "$BARE" --dry-run
assert_eq "a never-installed target exits 1" "1" "$RS_RC"
assert_contains "a never-installed target says so" "$RS_OUT" "No Repo Skills install found"
assert_contains "a never-installed target points at install.sh" "$RS_OUT" "install.sh"
if [[ ! -e "$BARE/.claude" ]]; then
    ok "a never-installed target is not partially populated"
else
    no "a never-installed target is not partially populated"
fi

NOSRC="$SCRATCH/tgt-nosource"
new_target "$NOSRC"
do_install "$SRC" "$NOSRC"
rm -f "$NOSRC/.claude/skills/repo/.install-local.json"
run_resync "$NOSRC" --dry-run
assert_eq "an unresolvable source exits 1" "1" "$RS_RC"
assert_contains "an unresolvable source explains the repo#96 recovery" "$RS_OUT" "regenerate the sidecar"
run_resync "$NOSRC" --dry-run --source "$SRC"
assert_eq "--source overrides the missing sidecar" "0" "$RS_RC"

MOVED="$SCRATCH/tgt-movedsource"
new_target "$MOVED"
do_install "$SRC" "$MOVED"
MOVED_SIDECAR="$MOVED/.claude/skills/repo/.install-local.json"
printf '{\n  "source": "%s",\n  "installed_at": "2026-01-01T00:00:00Z"\n}\n' \
    "$SCRATCH/gone" >"$MOVED_SIDECAR"
run_resync "$MOVED" --dry-run
assert_eq "a source clone that no longer exists exits 1" "1" "$RS_RC"
assert_contains "a vanished source clone says so" "$RS_OUT" "no longer exists on disk"

NOTSRC="$SCRATCH/not-a-source"
mkdir -p "$NOTSRC"
run_resync "$TGT" --dry-run --source "$NOTSRC"
assert_eq "a --source that isn't a Repo Skills clone exits 1" "1" "$RS_RC"
assert_contains "a bogus --source says what it expected" "$RS_OUT" "does not look like a Repo Skills clone"

run_resync "$TGT" /some/positional
assert_eq "a positional argument is rejected" "1" "$RS_RC"
assert_contains "the positional rejection names --target" "$RS_OUT" "--target"

run_resync "$TGT" --nope
assert_eq "an unknown option is rejected" "1" "$RS_RC"

run_resync "$TGT" --help
assert_eq "--help exits 0" "0" "$RS_RC"
assert_contains "--help documents --dry-run" "$RS_OUT" "--dry-run"
assert_contains "--help documents --quiet" "$RS_OUT" "--quiet"

# ---------------------------------------------------------------------------
echo ""
echo "-- a --dev (symlinked) install is left alone --"
DTGT="$SCRATCH/tgt-dev"
new_target "$DTGT"
do_install "$SRC" "$DTGT" "--dev"
# The version/resync stamps ARE rewritten on a dev install (a resync did happen);
# what must not change is any copied surface — every one of them is a symlink
# into the source clone and replacing one would silently break live editing.
dev_fingerprint() { tree_fingerprint "$1" | grep -v 'install-metadata\|install-local'; }
DEV_BEFORE="$(dev_fingerprint "$DTGT")"
run_resync "$DTGT"
DEV_AFTER="$(dev_fingerprint "$DTGT")"
assert_eq "resync on a dev install exits 0" "0" "$RS_RC"
assert_contains "resync reports the dev install" "$RS_OUT" "dev install"
assert_contains "resync skips symlinked destinations" "$RS_OUT" "symlinked (dev-mode install)"
if [[ -L "$DTGT/.claude/skills/repo/SKILL.md" ]]; then
    ok "the dev symlink is still a symlink after resync"
else
    no "the dev symlink is still a symlink after resync"
fi
assert_eq "resync left every dev-install surface byte-identical" "$DEV_BEFORE" "$DEV_AFTER"

# ---------------------------------------------------------------------------
# repo#1460: the plan marks every hook and helper executable (install.sh runs
# chmod +x on each), so a copied file whose bytes match but whose execute bit
# is gone is drift, not "unchanged" — a resync that reports success while
# leaving a SessionStart hook nobody can run has not refreshed the install.
echo ""
echo "-- a copied hook that lost its execute bit is drift, and is repaired (#1460) --"
ESRC="$SCRATCH/src-exec"; ETGT="$SCRATCH/tgt-exec"
new_source "$ESRC"
new_target "$ETGT"
do_install "$ESRC" "$ETGT"
EHOOK="$ETGT/.claude/skills/repo/hooks/session-start-handoff.sh"
ERESYNC="$ETGT/.claude/skills/repo/scripts/resync-installed.sh"
ESKILL="$ETGT/.claude/skills/repo/SKILL.md"

file_mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }
# tree_fingerprint minus the two stamps a clean apply always rewrites.
exec_fingerprint() { tree_fingerprint "$1" | grep -v 'install-metadata\|install-local'; }

assert_file "exec repair: the SessionStart hook is installed" "$EHOOK"
if [[ -x "$EHOOK" ]]; then ok "exec repair: the installed hook starts executable"; else no "exec repair: the installed hook starts executable"; fi
cp "$EHOOK" "$SCRATCH/exec-hook-content"
chmod 644 "$EHOOK"
assert_eq "exec repair: the hook under test starts at mode 644" "644" "$(file_mode "$EHOOK")"

EX_BEFORE="$(tree_fingerprint "$ETGT")"
run_resync "$ETGT" --dry-run
assert_eq "exec repair: dry-run on a hook with no execute bit exits 2" "2" "$RS_RC"
assert_contains "exec repair: dry-run names the hook as drift" \
    "$RS_OUT" "would sync .claude/skills/repo/hooks/session-start-handoff.sh"
assert_contains "exec repair: dry-run says why it would sync" "$RS_OUT" "execute bit missing"
assert_not_contains "exec repair: dry-run does not report the hook as unchanged" \
    "$RS_OUT" "unchanged .claude/skills/repo/hooks/session-start-handoff.sh"
assert_eq "exec repair: dry-run left the whole tree (modes included) untouched" \
    "$EX_BEFORE" "$(tree_fingerprint "$ETGT")"
assert_eq "exec repair: dry-run left the hook's mode alone" "644" "$(file_mode "$EHOOK")"

run_resync "$ETGT"
assert_eq "exec repair: apply exits 0" "0" "$RS_RC"
assert_contains "exec repair: apply reports the repaired hook" \
    "$RS_OUT" "synced    .claude/skills/repo/hooks/session-start-handoff.sh"
assert_contains "exec repair: apply says what it restored" "$RS_OUT" "execute bit restored"
if [[ -x "$EHOOK" ]]; then ok "exec repair: apply restored the hook's execute bit"; else no "exec repair: apply restored the hook's execute bit"; fi
cmp -s "$SCRATCH/exec-hook-content" "$EHOOK"
assert_eq "exec repair: apply preserved the hook's contents" "0" "$?"
assert_contains "exec repair: apply counts the repair as the one synced file" "$RS_OUT" "1 synced, 0 added"

run_resync "$ETGT" --dry-run
assert_eq "exec repair: a second dry-run exits 0 (in sync)" "0" "$RS_RC"
assert_contains "exec repair: a second dry-run reports the hook unchanged" \
    "$RS_OUT" "unchanged .claude/skills/repo/hooks/session-start-handoff.sh"

# Only the plan's own requirement is enforced: SKILL.md is planned non-executable,
# so an execute bit it happens to carry is not drift.
chmod 755 "$ESKILL"
run_resync "$ETGT" --dry-run
assert_eq "exec repair: an execute bit on a non-executable planned file is not drift" "0" "$RS_RC"
chmod 644 "$ESKILL"

# The updater's own installed copy carries the same requirement, and the repair
# is safe while that copy is the script running.
cp "$ERESYNC" "$SCRATCH/exec-resync-content"
chmod 644 "$ERESYNC"
EX_BEFORE="$(tree_fingerprint "$ETGT")"
ur_run_installed "$ETGT" --dry-run
assert_eq "exec repair (self): the installed updater's dry-run exits 2" "2" "$RS_RC"
assert_contains "exec repair (self): dry-run names the installed updater" \
    "$RS_OUT" "would sync .claude/skills/repo/scripts/resync-installed.sh"
assert_eq "exec repair (self): dry-run left the whole tree untouched" \
    "$EX_BEFORE" "$(tree_fingerprint "$ETGT")"
ur_run_installed "$ETGT"
assert_eq "exec repair (self): apply exits 0" "0" "$RS_RC"
if [[ -x "$ERESYNC" ]]; then ok "exec repair (self): apply restored the updater's execute bit"; else no "exec repair (self): apply restored the updater's execute bit"; fi
cmp -s "$SCRATCH/exec-resync-content" "$ERESYNC"
assert_eq "exec repair (self): apply preserved the updater's contents" "0" "$?"

# The unmanaged backup shares the hook's inode before the repair. Apply must
# preserve the existing read/write permissions and leave the backup alone.
ELOCAL="${EHOOK%/*}/handoff-backup.sh"
chmod 640 "$EHOOK"
ln "$EHOOK" "$ELOCAL"
RS_OUT="$( umask 0027 && cd "$ETGT" && HOME="$FAKE_HOME" bash "$RESYNC_SRC" 2>&1 )"
RS_RC=$?
assert_eq "exec repair (hard link): apply exits 0" "0" "$RS_RC"
assert_contains "exec repair (hard link): apply reports the repair" "$RS_OUT" "execute bit restored"
assert_eq "exec repair (hard link): hook gains execute permissions only" "750" "$(file_mode "$EHOOK")"
assert_eq "exec repair (hard link): backup keeps its mode" "640" "$(file_mode "$ELOCAL")"
cmp -s "$SCRATCH/exec-hook-content" "$EHOOK"
assert_eq "exec repair (hard link): hook keeps its contents" "0" "$?"
cmp -s "$SCRATCH/exec-hook-content" "$ELOCAL"
assert_eq "exec repair (hard link): backup keeps its contents" "0" "$?"
rm -f "$ELOCAL"

# A pinned copy is the consumer's, mode included (C10): the pin check runs ahead
# of the repair, so neither the preview nor the apply offers to touch it.
printf '%s\n' ".claude/skills/repo/hooks/session-start-handoff.sh" >"$ETGT/.claude/skills/repo/resync-ignore"
chmod 644 "$EHOOK"
EX_BEFORE="$(tree_fingerprint "$ETGT")"
EX_BEFORE_NOSTAMP="$(exec_fingerprint "$ETGT")"
run_resync "$ETGT" --dry-run
assert_eq "exec repair (pinned): dry-run exits 0 — the local mode is the consumer's" "0" "$RS_RC"
assert_contains "exec repair (pinned): dry-run reports the hook pinned" \
    "$RS_OUT" "pinned    .claude/skills/repo/hooks/session-start-handoff.sh"
assert_not_contains "exec repair (pinned): dry-run offers no sync for the hook" \
    "$RS_OUT" "would sync .claude/skills/repo/hooks/session-start-handoff.sh"
assert_eq "exec repair (pinned): dry-run left the whole tree untouched" \
    "$EX_BEFORE" "$(tree_fingerprint "$ETGT")"
run_resync "$ETGT"
assert_eq "exec repair (pinned): apply exits 0" "0" "$RS_RC"
assert_eq "exec repair (pinned): apply left the hook's mode alone" "644" "$(file_mode "$EHOOK")"
cmp -s "$SCRATCH/exec-hook-content" "$EHOOK"
assert_eq "exec repair (pinned): apply preserved the hook's contents" "0" "$?"
assert_eq "exec repair (pinned): apply wrote nothing but the stamps" \
    "$EX_BEFORE_NOSTAMP" "$(exec_fingerprint "$ETGT")"
rm -f "$ETGT/.claude/skills/repo/resync-ignore"

# Simulate a chmod error during the hook repair. The wrapper refuses chmod
# for the hook (including its staged copy) and delegates other calls.
EX_FAIL_BIN="$SCRATCH/exec-fail-bin"
mkdir -p "$EX_FAIL_BIN"
# The generated wrapper expands its own positional arguments.
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' \
    'case "$2" in */hooks/session-start-handoff.sh|*/hooks/.resync-installed.*) exit 1 ;; esac' \
    "exec '$(command -v chmod)' \"\$@\"" >"$EX_FAIL_BIN/chmod"
chmod +x "$EX_FAIL_BIN/chmod"
EX_BEFORE="$(tree_fingerprint "$ETGT")"
RS_OUT="$( cd "$ETGT" && HOME="$FAKE_HOME" PATH="$EX_FAIL_BIN:$PATH" bash "$RESYNC_SRC" 2>&1 )"
RS_RC=$?
assert_eq "exec repair (failure): apply exits 1 when the chmod fails" "1" "$RS_RC"
assert_contains "exec repair (failure): the hook is reported FAILED" \
    "$RS_OUT" "FAILED    .claude/skills/repo/hooks/session-start-handoff.sh"
assert_contains "exec repair (failure): the summary counts the failure" "$RS_OUT" "1 FAILED"
assert_contains "exec repair (failure): the run is reported as partial" "$RS_OUT" "PARTIAL resync"
assert_eq "exec repair (failure): the tree is exactly as it was" \
    "$EX_BEFORE" "$(tree_fingerprint "$ETGT")"

# With no explicit classes, chmod +x can succeed under umask 0111 without
# granting execute access. Exercise a mode repair, a replacement, and an add.
EHELPER="${ERESYNC%/*}/repo-scrub-forks.sh"
EMISSING="${ERESYNC%/*}/repo-optimize-ci.py"
printf '\n# consumer edit\n' >>"$EHELPER"
rm -f "$EMISSING"
EX_BEFORE="$(tree_fingerprint "$ETGT")"
RS_OUT="$( umask 0111 && cd "$ETGT" && HOME="$FAKE_HOME" bash "$RESYNC_SRC" 2>&1 )"
RS_RC=$?
assert_eq "exec repair (umask): apply exits 1 when the files remain unrunnable" "1" "$RS_RC"
assert_contains "exec repair (umask): the hook is reported FAILED" \
    "$RS_OUT" "FAILED    .claude/skills/repo/hooks/session-start-handoff.sh"
assert_contains "exec repair (umask): the replacement is reported FAILED" \
    "$RS_OUT" "FAILED    .claude/skills/repo/scripts/repo-scrub-forks.sh"
assert_contains "exec repair (umask): the addition is reported FAILED" \
    "$RS_OUT" "FAILED    .claude/skills/repo/scripts/repo-optimize-ci.py"
assert_contains "exec repair (umask): the summary counts all the failures" "$RS_OUT" "3 FAILED"
assert_not_contains "exec repair (umask): apply claims no successful repair" "$RS_OUT" "execute bit restored"
assert_eq "exec repair (umask): installed files and stamps are untouched" \
    "$EX_BEFORE" "$(tree_fingerprint "$ETGT")"

# ---------------------------------------------------------------------------
echo ""
echo "-- it refreshes itself (deferred self-update) --"
printf '\n# upstream tweak\n' >>"$SRC/scripts/repo/resync-installed.sh"
run_resync "$TGT"
assert_eq "self-update apply exits 0" "0" "$RS_RC"
if cmp -s "$SRC/scripts/repo/resync-installed.sh" "$TGT/.claude/skills/repo/scripts/resync-installed.sh"; then
    ok "the installed resync script refreshed itself"
else
    no "the installed resync script refreshed itself"
fi
if [[ -x "$TGT/.claude/skills/repo/scripts/resync-installed.sh" ]]; then
    ok "the refreshed copy is still executable"
else
    no "the refreshed copy is still executable"
fi
RS_SELF_INDEX="$(printf '%s\n' "$RS_OUT" | grep -n 'scripts/resync-installed.sh' | head -n1 | cut -d: -f1)"
RS_LAST_FILE_INDEX="$(printf '%s\n' "$RS_OUT" | grep -nE '^  (synced|added|unchanged|skipped)' | tail -n1 | cut -d: -f1)"
assert_eq "the self-copy is the last file in the plan" "$RS_SELF_INDEX" "$RS_LAST_FILE_INDEX"

# The installed copy must be runnable in its own right — it is what a consumer
# (and 2am/scripts/fleet-resync.sh) actually invokes.
INSTALLED_OUT="$( cd "$TGT" && HOME="$FAKE_HOME" \
    bash "$TGT/.claude/skills/repo/scripts/resync-installed.sh" --dry-run --quiet 2>&1 )"
INSTALLED_RC=$?
assert_eq "the INSTALLED copy runs and reports in-sync" "0" "$INSTALLED_RC"
assert_contains "the installed copy prints a summary" "$INSTALLED_OUT" "in sync"

# ---------------------------------------------------------------------------
# repo#407: the REPO-SKILLS block's "v<version>" token in CLAUDE.md must track
# the resynced version — a resync used to leave install-metadata.json current
# while this line kept reading whatever version was installed originally.
echo ""
echo "-- CLAUDE.md's REPO-SKILLS block: version-token restamp (repo#407) --"
CSRC="$SCRATCH/claude-md-src"; CTGT="$SCRATCH/claude-md-tgt"
new_source "$CSRC"
new_target "$CTGT"
echo "1.0.0" >"$CSRC/VERSION"
do_install "$CSRC" "$CTGT"

assert_contains "a fresh install's CLAUDE.md block reports the install version" \
    "$(cat "$CTGT/CLAUDE.md")" "Repo Skills](https://github.com/2AMLogic/repo) v1.0.0 installed"

run_resync "$CTGT" --dry-run
assert_eq "dry-run on a freshly-installed CLAUDE.md block is in sync" "0" "$RS_RC"
assert_contains "dry-run reports CLAUDE.md as unchanged, not silently omitted (out of scope no longer means invisible)" \
    "$RS_OUT" "unchanged CLAUDE.md"

echo "2.0.0" >"$CSRC/VERSION"
CLAUDE_MD_BEFORE="$(cat "$CTGT/CLAUDE.md")"
run_resync "$CTGT" --dry-run
assert_eq "dry-run detects the stale CLAUDE.md version token as drift" "2" "$RS_RC"
assert_contains "dry-run names CLAUDE.md as would-sync" "$RS_OUT" "would sync CLAUDE.md"
assert_eq "dry-run leaves CLAUDE.md byte-identical" "$CLAUDE_MD_BEFORE" "$(cat "$CTGT/CLAUDE.md")"

run_resync "$CTGT"
assert_eq "apply after a version bump exits 0" "0" "$RS_RC"
assert_contains "apply reports CLAUDE.md as synced" "$RS_OUT" "synced    CLAUDE.md"
assert_contains "CLAUDE.md's block now reads the new version" \
    "$(cat "$CTGT/CLAUDE.md")" "Repo Skills](https://github.com/2AMLogic/repo) v2.0.0 installed"
assert_not_contains "a resync from N to M leaves no vN text in CLAUDE.md" \
    "$(cat "$CTGT/CLAUDE.md")" "v1.0.0"

run_resync "$CTGT"
assert_eq "the second apply is idempotent" "0" "$RS_RC"
assert_contains "the second apply reports CLAUDE.md unchanged" "$RS_OUT" "unchanged CLAUDE.md"

# Edge case (a): CLAUDE.md has no REPO-SKILLS block at all (never installed, or
# removed by the consumer) — resync must not add one.
NOBLOCK_TGT="$SCRATCH/claude-md-noblock"
new_target "$NOBLOCK_TGT"
do_install "$CSRC" "$NOBLOCK_TGT"
awk '/<!-- BEGIN REPO-SKILLS -->/{skip=1} /<!-- END REPO-SKILLS -->/{skip=0; next} !skip' \
    "$NOBLOCK_TGT/CLAUDE.md" >"$NOBLOCK_TGT/CLAUDE.md.stripped"
mv "$NOBLOCK_TGT/CLAUDE.md.stripped" "$NOBLOCK_TGT/CLAUDE.md"
echo "3.0.0" >"$CSRC/VERSION"
run_resync "$NOBLOCK_TGT"
assert_eq "apply with no REPO-SKILLS block exits 0" "0" "$RS_RC"
assert_not_contains "resync does not add a REPO-SKILLS block that was never there" \
    "$RS_OUT" "CLAUDE.md"
assert_not_contains "CLAUDE.md itself stays blockless" \
    "$(cat "$NOBLOCK_TGT/CLAUDE.md")" "BEGIN REPO-SKILLS"

# Edge case (b): the marker layout cannot be resolved unambiguously (repo#38's
# failure mode) — refuse safely and report a FAILURE, exactly like install.sh's
# own refusal, rather than guessing.
BADMARKER_TGT="$SCRATCH/claude-md-badmarker"
new_target "$BADMARKER_TGT"
do_install "$CSRC" "$BADMARKER_TGT"
printf '\n<!-- BEGIN REPO-SKILLS -->\nduplicate\n<!-- END REPO-SKILLS -->\n' >>"$BADMARKER_TGT/CLAUDE.md"
BADMARKER_BEFORE="$(cat "$BADMARKER_TGT/CLAUDE.md")"
echo "4.0.0" >"$CSRC/VERSION"
run_resync "$BADMARKER_TGT" --dry-run
assert_eq "an unresolvable marker layout fails the whole run (loud, not partial)" "1" "$RS_RC"
assert_contains "the failure names CLAUDE.md" "$RS_OUT" "CLAUDE.md"
assert_contains "the failure explains the ambiguity rather than guessing" "$RS_OUT" "expected exactly 1"
assert_eq "CLAUDE.md is left byte-identical on refusal" "$BADMARKER_BEFORE" "$(cat "$BADMARKER_TGT/CLAUDE.md")"

# Edge case (b2): a NUL byte in CLAUDE.md (repo#1698). Bash cannot hold the
# file intact, so resync refuses the restamp rather than write it back a byte
# short. The version token is stale, so the only reason nothing changes is the
# refusal — in preview and in apply alike.
NUL_TGT="$SCRATCH/claude-md-nul"
new_target "$NUL_TGT"
do_install "$CSRC" "$NUL_TGT"
printf 'consumer note\0\n' >>"$NUL_TGT/CLAUDE.md"
cp "$NUL_TGT/CLAUDE.md" "$SCRATCH/claude-md-nul-expected"
echo "6.0.0" >"$CSRC/VERSION"
run_resync "$NUL_TGT" --dry-run
assert_eq "a NUL byte in CLAUDE.md fails the preview (loud, not partial)" "1" "$RS_RC"
assert_contains "the refused preview names CLAUDE.md" "$RS_OUT" "CLAUDE.md"
assert_contains "the refused preview names the NUL byte rather than guessing" "$RS_OUT" "contains a NUL byte"
assert_not_contains "the refused preview never offers to sync CLAUDE.md" "$RS_OUT" "would sync CLAUDE.md"
assert_bytes "CLAUDE.md is byte-identical after the refused preview" "$NUL_TGT/CLAUDE.md" "$SCRATCH/claude-md-nul-expected"
run_resync "$NUL_TGT"
assert_eq "a NUL byte in CLAUDE.md fails apply" "1" "$RS_RC"
assert_contains "the refused apply names the NUL byte" "$RS_OUT" "contains a NUL byte"
assert_not_contains "the refused apply never claims a sync" "$RS_OUT" "synced    CLAUDE.md"
assert_bytes "CLAUDE.md is byte-identical after the refused apply" "$NUL_TGT/CLAUDE.md" "$SCRATCH/claude-md-nul-expected"

# Edge case (c): the commands destination is gitignored — mirrors install.sh's
# own skip (a committed pointer to uncommitted command files is not wanted),
# even when the block predates the .gitignore rule that now hides it.
GITIGNORED_TGT="$SCRATCH/claude-md-gitignored"
new_target "$GITIGNORED_TGT"
do_install "$CSRC" "$GITIGNORED_TGT"
echo ".claude/commands/" >"$GITIGNORED_TGT/.gitignore"
GITIGNORED_BEFORE="$(cat "$GITIGNORED_TGT/CLAUDE.md")"
echo "5.0.0" >"$CSRC/VERSION"
run_resync "$GITIGNORED_TGT"
assert_eq "apply with a gitignored commands destination still exits 0" "0" "$RS_RC"
assert_contains "CLAUDE.md's restamp is skipped, not silently dropped" "$RS_OUT" "skipped   CLAUDE.md"
assert_eq "CLAUDE.md is untouched when its dest is gitignored" "$GITIGNORED_BEFORE" "$(cat "$GITIGNORED_TGT/CLAUDE.md")"

# ---------------------------------------------------------------------------
echo ""
echo "-- uninstall.sh still owns removal --"
UN="$(cat "$REPO_ROOT/uninstall.sh")"
assert_contains "uninstall.sh enumerates the resync script" "$UN" "resync-installed.sh"

# ---------------------------------------------------------------------------
echo ""
echo "-- linked worktree resolves the source from the primary's sidecar --"
WSRC="$SCRATCH/wt-src"; WPRIM="$SCRATCH/wt-primary"; WLINK="$SCRATCH/wt-linked"
new_source "$WSRC"
new_target "$WPRIM"
do_install "$WSRC" "$WPRIM"
git -C "$WPRIM" add -f .claude >/dev/null 2>&1
git -C "$WPRIM" -c user.email=t@example.com -c user.name=Test commit -qm "install" >/dev/null 2>&1
git -C "$WPRIM" worktree add -q "$WLINK" -b wt-branch >/dev/null 2>&1
rm -f "$WLINK/.claude/skills/repo/.install-local.json"
run_resync "$WLINK" --dry-run
assert_eq "linked worktree with no sidecar and no --source exits 0" "0" "$RS_RC"
assert_contains "origin names the primary checkout's sidecar" "$RS_OUT" "sidecar in primary checkout"

rm -f "$WPRIM/.claude/skills/repo/.install-local.json"
run_resync "$WLINK" --dry-run
assert_eq "primary without a sidecar still errors" "1" "$RS_RC"
assert_contains "error mentions the primary-checkout lookup" "$RS_OUT" "primary checkout"

# ---------------------------------------------------------------------------
# #859: the first update from a pre-owner-move install. That install's own
# resync script renders the CLAUDE.md block with the old owner, then loads
# lib/claude-md-block.sh from the updated source on the same run — so the
# shared rewrite path has to correct the link, or it takes a second update.
# This must run the INSTALLED script, not the source one run_resync uses.
# The old slug is assembled from parts: this suite is scanned by
# test-no-stale-owner-slug.sh like every other shipped file.
echo ""
echo "-- first update from a pre-owner-move install refreshes the CLAUDE.md link (#859) --"
OLD_SLUG="rjwalters""/repo"; NEW_SLUG="2AMLogic/repo"
OLD_LINK="[Repo Skills](https://github.com/${OLD_SLUG})"
NEW_LINK="[Repo Skills](https://github.com/${NEW_SLUG})"
LSRC="$SCRATCH/legacy-src"; LTGT2="$SCRATCH/legacy-tgt"; LNOBLOCK="$SCRATCH/legacy-noblock"
new_source "$LSRC"
LEGACY_FILES=(install.sh scripts/repo/resync-installed.sh skills/repo/SKILL.md commands/repo/followups.md)
for f in "${LEGACY_FILES[@]}"; do
    sed "s,${NEW_SLUG},${OLD_SLUG},g" "$REPO_ROOT/$f" >"$LSRC/$f"
done
chmod +x "$LSRC/install.sh" "$LSRC/scripts/repo/resync-installed.sh"
git -C "$LSRC" add -A >/dev/null 2>&1
git -C "$LSRC" -c user.email=t@example.com -c user.name=Test commit -qm "legacy owner" >/dev/null 2>&1

new_target "$LTGT2"
do_install "$LSRC" "$LTGT2"
new_target "$LNOBLOCK"
do_install "$LSRC" "$LNOBLOCK"
assert_contains "the legacy fixture really installs the old owner into the block" \
    "$(cat "$LTGT2/CLAUDE.md")" "$OLD_LINK"

# Consumer-authored text outside the markers, with a historical old-owner link
# before and after the block; and a consumer with no block at all.
HIST="See $OLD_LINK for history."
{ echo "$HIST"; echo; cat "$LTGT2/CLAUDE.md"; echo; echo "Footer: https://github.com/${OLD_SLUG}/issues/1"; } >"$LTGT2/CLAUDE.md.new"
mv "$LTGT2/CLAUDE.md.new" "$LTGT2/CLAUDE.md"
sed '/BEGIN REPO-SKILLS/,/END REPO-SKILLS/d' "$LNOBLOCK/CLAUDE.md" >"$LNOBLOCK/CLAUDE.md.new"
mv "$LNOBLOCK/CLAUDE.md.new" "$LNOBLOCK/CLAUDE.md"
echo "$HIST" >>"$LNOBLOCK/CLAUDE.md"

outside_block() { sed '/BEGIN REPO-SKILLS/,/END REPO-SKILLS/d' "$1"; }
OUTSIDE_BEFORE="$(outside_block "$LTGT2/CLAUDE.md")"
NOBLOCK_BEFORE="$(cat "$LNOBLOCK/CLAUDE.md")"

# Advance the source to the current owner (what the move released).
for f in "${LEGACY_FILES[@]}"; do cp "$REPO_ROOT/$f" "$LSRC/$f"; done
git -C "$LSRC" add -A >/dev/null 2>&1
git -C "$LSRC" -c user.email=t@example.com -c user.name=Test commit -qm "current owner" >/dev/null 2>&1

INSTALLED_RESYNC=".claude/skills/repo/scripts/resync-installed.sh"
( cd "$LTGT2" && HOME="$FAKE_HOME" bash "$LTGT2/$INSTALLED_RESYNC" >/dev/null 2>&1 ); L_RC=$?
assert_eq "one installed-script update from the legacy install exits 0" "0" "$L_RC"
assert_contains "the managed block now names the current owner" "$(cat "$LTGT2/CLAUDE.md")" "$NEW_LINK"
assert_not_contains "the managed block no longer links the old owner" \
    "$(sed -n '/BEGIN REPO-SKILLS/,/END REPO-SKILLS/p' "$LTGT2/CLAUDE.md")" "$OLD_SLUG"
# (the skill legitimately keeps ${OLD_SLUG}#NN issue references; the contract link is the owner link)
assert_contains "the installed skill's contract link names the current owner" \
    "$(cat "$LTGT2/.claude/skills/repo/SKILL.md")" "https://github.com/${NEW_SLUG}/blob/main/INSTALLER-CONTRACT.md"
assert_not_contains "the installed skill's contract link no longer names the old owner" \
    "$(cat "$LTGT2/.claude/skills/repo/SKILL.md")" "https://github.com/${OLD_SLUG}/blob/"
assert_not_contains "the installed command fallback no longer names the old owner" \
    "$(cat "$LTGT2/.claude/commands/repo/followups.md")" "$OLD_SLUG"
assert_eq "text outside the markers survives byte-for-byte (historical links kept)" \
    "$OUTSIDE_BEFORE" "$(outside_block "$LTGT2/CLAUDE.md")"
( cd "$LTGT2" && HOME="$FAKE_HOME" bash "$LTGT2/$INSTALLED_RESYNC" --dry-run >/dev/null 2>&1 ); L_RC=$?
assert_eq "the next dry-run on the fixture exits 0" "0" "$L_RC"

# A real pre-#765 install also carries the /repo:remote payload. Its updater
# skips those files on the first apply (their source counterpart is gone) and
# cannot be changed after the fact, so the retirement is offered by the NEXT
# run. Model that leftover and require the dry-run to offer ONLY the retirement:
# no link, skill, command or managed-block work (#859 review).
AUTH_REMOTE_MD="$SCRIPT_DIR/fixtures/retired-remote.cmd"
AUTH_REMOTE_SH="$SCRIPT_DIR/fixtures/retired-repo-remote.sh.txt"
mkdir -p "$LTGT2/.claude/commands/repo" "$LTGT2/.claude/skills/repo/scripts"
cp "$AUTH_REMOTE_SH" "$LTGT2/.claude/skills/repo/scripts/repo-remote.sh"
cp "$AUTH_REMOTE_MD" "$LTGT2/.claude/commands/repo/remote.md"
L_OUT="$( cd "$LTGT2" && HOME="$FAKE_HOME" bash "$LTGT2/$INSTALLED_RESYNC" --dry-run 2>&1 )"; L_RC=$?
assert_eq "next dry-run with the retired payload still present exits 2 (pending retirement)" "2" "$L_RC"
assert_contains "dry-run offers to drop the retired script" "$L_OUT" "repo-remote.sh"
assert_not_contains "dry-run offers no content sync (link or block)" "$L_OUT" "would sync"
assert_not_contains "dry-run offers no CLAUDE.md change" "$L_OUT" "would sync CLAUDE.md"
( cd "$LTGT2" && HOME="$FAKE_HOME" bash "$LTGT2/$INSTALLED_RESYNC" >/dev/null 2>&1 )
( cd "$LTGT2" && HOME="$FAKE_HOME" bash "$LTGT2/$INSTALLED_RESYNC" --dry-run >/dev/null 2>&1 ); L_RC=$?
assert_eq "once the retirement has run, the dry-run exits 0" "0" "$L_RC"

( cd "$LNOBLOCK" && HOME="$FAKE_HOME" bash "$LNOBLOCK/$INSTALLED_RESYNC" >/dev/null 2>&1 ); L_RC=$?
assert_eq "update of a consumer without the block exits 0" "0" "$L_RC"
assert_eq "a consumer without the block keeps it absent, CLAUDE.md untouched" \
    "$NOBLOCK_BEFORE" "$(cat "$LNOBLOCK/CLAUDE.md")"

# ---------------------------------------------------------------------------
echo ""
echo "-- the contract document backs the script --"
assert_file "INSTALLER-CONTRACT.md exists at the repo root" "$CONTRACT"
if [[ -f "$CONTRACT" ]]; then
    CT="$(cat "$CONTRACT")"
    assert_contains "the contract names the resync script path" "$CT" "resync-installed.sh"
    assert_contains "the contract requires --dry-run" "$CT" '`--dry-run`'
    assert_contains "the contract requires --quiet" "$CT" '`--quiet`'
    assert_contains "the contract forbids uninstalling" "$CT" "**MUST NOT** uninstall"
    assert_contains "the contract says why" "$CT" "refresh that can delete"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- retired files (repo#765, repo#890: /repo:remote removed safely) --"
RSRC="$SCRATCH/ret-src"; RTGT="$SCRATCH/ret-tgt"
new_source "$RSRC"; new_target "$RTGT"
do_install "$RSRC" "$RTGT"
# shellcheck source=../../../lib/codex-skill.sh
CODEX_MARK="$(source "$REPO_ROOT/lib/codex-skill.sh" >/dev/null 2>&1; printf '%s' "$CODEX_MANAGED_MARKER")"
seed_retired() {  # <target> — plant authentic shipped payloads an old install left behind
    local t="$1"
    mkdir -p "$t/.agents/skills/repo/references" "$t/.agents/skills/repo-remote"
    cp "$AUTH_REMOTE_MD" "$t/.claude/commands/repo/remote.md"
    cp "$AUTH_REMOTE_SH" "$t/.claude/skills/repo/scripts/repo-remote.sh"
    cp "$AUTH_REMOTE_MD" "$t/.agents/skills/repo/references/remote.md"
    printf -- '---\nname: repo-remote\n---\n%s\n' "$CODEX_MARK" >"$t/.agents/skills/repo-remote/SKILL.md"
}
# Helpers for preview-vs-apply disposition comparison (#890).
extract_retired_paths() {  # <resync-output> -> sorted retired paths from would drop / removed lines
    printf '%s\n' "$1" | awk '/\(retired\)$/ {
        sub(/^[[:space:]]+(would drop|removed)[[:space:]]+/, "")
        sub(/[[:space:]]+\(retired\)$/, "")
        print
    }' | LC_ALL=C sort
}
extract_left_alone_paths() {  # <resync-output> -> sorted paths listed under "left alone"
    printf '%s\n' "$1" | awk '
        /left alone \(no source counterpart/ { in_block=1; next }
        in_block && /^    [^ ]/ { sub(/^    /, ""); print; next }
        in_block { in_block=0 }
    ' | LC_ALL=C sort
}
extract_retired_count() {  # <resync-output> -> N from "N retired", or "0"
    local c
    c="$(printf '%s\n' "$1" | sed -nE 's/.* ([0-9]+) retired.*/\1/p' | tail -n1)"
    printf '%s' "${c:-0}"
}
if [[ -n "$CODEX_MARK" ]]; then ok "found the Codex managed marker"; else no "found the Codex managed marker"; fi
seed_retired "$RTGT"

BEFORE="$(tree_fingerprint "$RTGT")"
run_resync "$RTGT" --dry-run
AFTER="$(tree_fingerprint "$RTGT")"
DRY_RET_PATHS="$(extract_retired_paths "$RS_OUT")"
DRY_RET_COUNT="$(extract_retired_count "$RS_OUT")"
DRY_LEFT_ALONE="$(extract_left_alone_paths "$RS_OUT")"
assert_eq "dry-run with retired files present exits 2 (drift)" "2" "$RS_RC"
assert_contains "dry-run reports would drop" "$RS_OUT" "would drop"
assert_contains "dry-run names the retired command" "$RS_OUT" ".claude/commands/repo/remote.md"
assert_eq "dry-run deleted nothing" "$BEFORE" "$AFTER"
assert_eq "dry-run does not double-list retired paths under left alone" "" "$DRY_LEFT_ALONE"
assert_eq "dry-run reports all 4 authentic retired paths" "4" "$DRY_RET_COUNT"

run_resync "$RTGT"
APPLY_RET_PATHS="$(extract_retired_paths "$RS_OUT")"
APPLY_RET_COUNT="$(extract_retired_count "$RS_OUT")"
assert_eq "apply exits 0" "0" "$RS_RC"
assert_eq "preview and apply agree on exact retired path set" "$DRY_RET_PATHS" "$APPLY_RET_PATHS"
assert_eq "preview and apply agree on exact retirement count" "$DRY_RET_COUNT" "$APPLY_RET_COUNT"
for f in .claude/commands/repo/remote.md .claude/skills/repo/scripts/repo-remote.sh \
         .agents/skills/repo/references/remote.md .agents/skills/repo-remote; do
    if [[ -e "$RTGT/$f" ]]; then no "resync removed $f"; else ok "resync removed $f"; fi
done
run_resync "$RTGT"
assert_eq "second apply exits 0" "0" "$RS_RC"
assert_contains "second apply reports in sync" "$RS_OUT" "Already in sync"

# A consumer that never had the files: no error, nothing reported.
run_resync "$RTGT" --dry-run
assert_eq "no retired files present: dry-run exits 0" "0" "$RS_RC"
assert_not_contains "no retired files present: nothing reported" "$RS_OUT" "retired"

# An unmarked (user-authored) repo-remote Codex skill is left alone.
mkdir -p "$RTGT/.agents/skills/repo-remote"
echo "my own skill" >"$RTGT/.agents/skills/repo-remote/SKILL.md"
run_resync "$RTGT"
assert_file "an unmarked repo-remote skill survives resync" "$RTGT/.agents/skills/repo-remote/SKILL.md"

# A pinned retired path (authentic payload) is the consumer's and stays.
cp "$AUTH_REMOTE_MD" "$RTGT/.claude/commands/repo/remote.md"
echo ".claude/commands/repo/remote.md" >"$RTGT/.claude/skills/repo/resync-ignore"
run_resync "$RTGT"
assert_file "a pinned retired path survives resync" "$RTGT/.claude/commands/repo/remote.md"
assert_not_contains "a pinned retired path does not trigger a dead-pin warning" "$RS_OUT" "pin had no effect"

# Reinstall (install.sh) retires the same paths; its dry-run only lists them.
ITGT="$SCRATCH/ret-reinstall"; new_target "$ITGT"
do_install "$RSRC" "$ITGT"
seed_retired "$ITGT"
DRY="$( cd "$ITGT" && HOME="$FAKE_HOME" bash "$RSRC/install.sh" -y --dry-run "$ITGT" 2>&1 )"
assert_contains "install --dry-run lists the retired script for removal" "$DRY" "Would remove"
assert_file "install --dry-run removed nothing" "$ITGT/.claude/skills/repo/scripts/repo-remote.sh"
do_install "$RSRC" "$ITGT"
for f in .claude/commands/repo/remote.md .claude/skills/repo/scripts/repo-remote.sh \
         .agents/skills/repo/references/remote.md .agents/skills/repo-remote; do
    if [[ -e "$ITGT/$f" ]]; then no "reinstall removed $f"; else ok "reinstall removed $f"; fi
done

# Inject a refusal for a retired file and an entry inside a managed skill.
# A whole-directory deletion can lose the marker before reporting failure.
RETIRE_BIN="$SCRATCH/retirement-refusal-bin"
mkdir -p "$RETIRE_BIN"
RETIRE_REAL_RM="$(command -v rm)"
RETIRE_REAL_RMDIR="$(command -v rmdir)"
RETIRE_REAL_MV="$(command -v mv)"
export RETIRE_REAL_RM RETIRE_REAL_RMDIR RETIRE_REAL_MV
cat >"$RETIRE_BIN/rm" <<'SHIM'
#!/usr/bin/env bash
for path in "$@"; do
  if [[ "$path" == ./* && "$(pwd -P)" == "$RETIRE_BLOCKED_DIR" ]]; then
    path="$RETIRE_BLOCKED_DIR/${path#./}"
  fi
  if [[ "$path" == "$RETIRE_BLOCKED_DIR" ]]; then
    "$RETIRE_REAL_RM" -f -- "$path/SKILL.md"
    if [[ "$RETIRE_RMDIR_LATE" == true ]]; then
      printf 'late entry\n' >"$path/.late"
      exec "$RETIRE_REAL_RMDIR" -- "$path"
    fi
  fi
  if [[ "$path" == "$RETIRE_BLOCKED_FILE" || "$path" == "$RETIRE_BLOCKED_CHILD" || "$path" == "$RETIRE_BLOCKED_DIR" ]]; then
    printf 'fixture: refusing removal of %s\n' "$path" >&2
    exit 1
  fi
done
exec "$RETIRE_REAL_RM" "$@"
SHIM
cat >"$RETIRE_BIN/rmdir" <<'SHIM'
#!/usr/bin/env bash
for path in "$@"; do
  if [[ "$path" == "$RETIRE_BLOCKED_DIR" && "$RETIRE_RMDIR_LATE" == true ]]; then
    printf 'late entry\n' >"$path/.late"
  fi
done
exec "$RETIRE_REAL_RMDIR" "$@"
SHIM
cat >"$RETIRE_BIN/mv" <<'SHIM'
#!/usr/bin/env bash
destination="${!#}"
if [[ "$destination" == ./ && "$(pwd -P)" == "$RETIRE_BLOCKED_DIR" ]]; then
  destination="$RETIRE_BLOCKED_DIR/"
fi
if [[ "$RETIRE_RESTORE_DENIED" == true && "$destination" == "$RETIRE_BLOCKED_DIR/" ]]; then
  printf 'fixture: refusing to restore the ownership marker\n' >&2
  exit 1
fi
exec "$RETIRE_REAL_MV" "$@"
SHIM
chmod +x "$RETIRE_BIN/rm" "$RETIRE_BIN/rmdir" "$RETIRE_BIN/mv"
for writer in resync reinstall; do
    FTGT="$SCRATCH/retirement-refusal-$writer"
    new_target "$FTGT"
    do_install "$RSRC" "$FTGT"
    RETIRE_BLOCKED_FILE="$FTGT/.claude/skills/repo/scripts/repo-remote.sh"
    RETIRE_BLOCKED_DIR="$FTGT/.agents/skills/repo-remote"
    RETIRE_BLOCKED_CHILD="$RETIRE_BLOCKED_DIR/.locked"
    export RETIRE_BLOCKED_FILE RETIRE_BLOCKED_DIR RETIRE_BLOCKED_CHILD
    mkdir -p "$RETIRE_BLOCKED_DIR"
    printf 'old\n' >"$RETIRE_BLOCKED_CHILD"
    cp "$AUTH_REMOTE_SH" "$RETIRE_BLOCKED_FILE"
    printf -- '---\nname: repo-remote\n---\n%s\n' "$CODEX_MARK" >"$RETIRE_BLOCKED_DIR/SKILL.md"
    OTHER_RETIRED="$FTGT/.claude/commands/repo/remote.md"
    cp "$AUTH_REMOTE_MD" "$OTHER_RETIRED"

    # Mark the prior version so an accidental re-stamp is observable.
    META="$FTGT/.claude/skills/repo/install-metadata.json"
    CODEX_META="$FTGT/.agents/skills/repo/install-metadata.json"
    for metadata in "$META" "$CODEX_META"; do
        jq '.version = "0.0.1"' "$metadata" >"$metadata.prior"
        mv "$metadata.prior" "$metadata"
    done
    if [[ "$writer" == resync ]]; then
        PATH="$RETIRE_BIN:$PATH" run_resync "$FTGT"
        assert_eq "failed retirements make resync exit 1" "1" "$RS_RC"
        assert_contains "resync counts only the removed path" "$RS_OUT" "1 retired, 2 FAILED"
        assert_contains "resync names the failed file" "$RS_OUT" ".claude/skills/repo/scripts/repo-remote.sh (retirement failed)"
        assert_contains "resync names the failed directory" "$RS_OUT" ".agents/skills/repo-remote/ (retirement failed)"
    else
        INSTALL_RC=0
        PATH="$RETIRE_BIN:$PATH" do_install "$RSRC" "$FTGT" || INSTALL_RC=$?
        assert_eq "failed retirements make reinstall exit 1" "1" "$INSTALL_RC"
    fi
    assert_file "$writer retains the failed file" "$RETIRE_BLOCKED_FILE"
    assert_file "$writer retains ownership for retry" "$RETIRE_BLOCKED_DIR/SKILL.md"
    assert_file "$writer retains the failed directory entry" "$RETIRE_BLOCKED_CHILD"
    if [[ -e "$OTHER_RETIRED" ]]; then
        no "$writer removes the other retired file"
    else
        ok "$writer removes the other retired file"
    fi
    assert_eq "$writer keeps the prior Claude version" "0.0.1" "$(jq -r .version "$META")"
    assert_eq "$writer keeps the prior Codex version" "0.0.1" "$(jq -r .version "$CODEX_META")"
    if [[ "$writer" == resync ]]; then
        run_resync "$FTGT"
        assert_eq "resync succeeds after the refusal clears" "0" "$RS_RC"
    else
        if do_install "$RSRC" "$FTGT"; then ok "reinstall succeeds after the refusal clears";
        else no "reinstall succeeds after the refusal clears"; fi
    fi
    if [[ -e "$RETIRE_BLOCKED_FILE" || -e "$RETIRE_BLOCKED_DIR" ]]; then
        no "$writer retry clears both remaining paths"
    else
        ok "$writer retry clears both remaining paths"
    fi

    # Let ordinary children go, then make the real rmdir fail because an entry appeared.
    mkdir -p "$RETIRE_BLOCKED_DIR"
    printf 'old\n' >"$RETIRE_BLOCKED_DIR/ordinary"
    printf -- '---\nname: repo-remote\n---\n%s\n' "$CODEX_MARK" >"$RETIRE_BLOCKED_DIR/SKILL.md"
    MARKER_BEFORE="$(cksum <"$RETIRE_BLOCKED_DIR/SKILL.md")"
    if [[ "$writer" == resync ]]; then
        RETIRE_RMDIR_LATE=true PATH="$RETIRE_BIN:$PATH" run_resync "$FTGT"
        assert_eq "failed final rmdir makes resync exit 1" "1" "$RS_RC"
    else
        INSTALL_RC=0
        RETIRE_RMDIR_LATE=true PATH="$RETIRE_BIN:$PATH" do_install "$RSRC" "$FTGT" || INSTALL_RC=$?
        assert_eq "failed final rmdir makes reinstall exit 1" "1" "$INSTALL_RC"
    fi
    assert_file "$writer reached the final directory removal" "$RETIRE_BLOCKED_DIR/.late"
    if [[ -e "$RETIRE_BLOCKED_DIR/ordinary" ]]; then no "$writer already removed the ordinary child"; else ok "$writer already removed the ordinary child"; fi
    if [[ -f "$RETIRE_BLOCKED_DIR/SKILL.md" ]]; then
        assert_eq "$writer restored the exact marker for retry" "$MARKER_BEFORE" "$(cksum <"$RETIRE_BLOCKED_DIR/SKILL.md")"
    else
        no "$writer restored the exact marker for retry"
    fi
    if [[ "$writer" == resync ]]; then
        run_resync "$FTGT"
        assert_eq "resync succeeds after final removal is possible" "0" "$RS_RC"
    else
        if do_install "$RSRC" "$FTGT"; then ok "reinstall succeeds after final removal is possible";
        else no "reinstall succeeds after final removal is possible"; fi
    fi
    if [[ -e "$RETIRE_BLOCKED_DIR" ]]; then no "$writer retry removes the retired directory"; else ok "$writer retry removes the retired directory"; fi

    # An unsuccessful marker restore leaves a durable, target-bound refusal.
    mkdir -p "$RETIRE_BLOCKED_DIR"
    printf -- '---\nname: repo-remote\n---\n%s\n' "$CODEX_MARK" >"$RETIRE_BLOCKED_DIR/SKILL.md"
    MARKER_BEFORE="$(cksum <"$RETIRE_BLOCKED_DIR/SKILL.md")"
    pending="$FTGT/.agents/skills/.repo-skills-retirement.repo-remote"
    if [[ "$writer" == resync ]]; then
        RETIRE_RESTORE_DENIED=true RETIRE_RMDIR_LATE=true PATH="$RETIRE_BIN:$PATH" run_resync "$FTGT"
        assert_eq "failed marker restore makes resync exit 1" "1" "$RS_RC"
    else
        INSTALL_RC=0
        RETIRE_RESTORE_DENIED=true RETIRE_RMDIR_LATE=true PATH="$RETIRE_BIN:$PATH" do_install "$RSRC" "$FTGT" || INSTALL_RC=$?
        assert_eq "failed marker restore makes reinstall exit 1" "1" "$INSTALL_RC"
    fi
    rm -f "$RETIRE_BLOCKED_DIR/.late"
    assert_eq "$writer retained the exact pending target" '.agents/skills/repo-remote' "$(cat "$pending/target" 2>/dev/null)"
    if [[ -f "$pending/SKILL.md" ]]; then
        assert_eq "$writer retained the exact pending marker" "$MARKER_BEFORE" "$(cksum <"$pending/SKILL.md")"
    else
        no "$writer retained the exact pending marker"
    fi
    if [[ "$writer" == resync ]]; then
        run_resync "$FTGT"
        assert_eq "resync explicitly fails while recovery is pending" "1" "$RS_RC"
        assert_contains "resync identifies the pending retirement" "$RS_OUT" 'Pending retirement for .agents/skills/repo-remote'
    else
        INSTALL_RC=0
        INSTALL_OUT="$(cd "$FTGT" && HOME="$FAKE_HOME" bash "$RSRC/install.sh" -y "$FTGT" 2>&1)" || INSTALL_RC=$?
        assert_eq "reinstall explicitly fails while recovery is pending" "1" "$INSTALL_RC"
        assert_contains "reinstall identifies the pending retirement" "$INSTALL_OUT" 'Pending retirement for .agents/skills/repo-remote'
    fi
    assert_file "$writer leaves the pending marker available for recovery" "$pending/SKILL.md"
done

# The #676 Codex migrations also see these paths. Their directory cleanup
# must preserve the two repo-owned files while still migrating a sibling.
PTGT="$SCRATCH/ret-codex-pins"; new_target "$PTGT"
do_install "$RSRC" "$PTGT"
PIN_REF=.agents/skills/repo/references/remote.md
PIN_SKILL=.agents/skills/repo-remote/SKILL.md
SIBLING=.agents/skills/repo/references/tidy.md
for writer in resync reinstall; do
    seed_retired "$PTGT"
    echo legacy >"$PTGT/$SIBLING"
    printf '%s\n' "$PIN_REF" "$PIN_SKILL" >"$PTGT/.claude/skills/repo/resync-ignore"
    if [[ "$writer" == resync ]]; then
        run_resync "$PTGT" --dry-run
        assert_eq "Codex pins: dry-run sees unpinned retirement drift" "2" "$RS_RC"
        assert_file "Codex pins: dry-run preserves pinned reference" "$PTGT/$PIN_REF"
        assert_file "Codex pins: dry-run preserves pinned skill" "$PTGT/$PIN_SKILL"
        assert_file "Codex pins: dry-run preserves unpinned sibling" "$PTGT/$SIBLING"
        run_resync "$PTGT"
        assert_eq "Codex pins: resync exits 0" "0" "$RS_RC"
        assert_contains "Codex pins: resync reports both pins" "$RS_OUT" "2 pinned"
    else
        do_install "$RSRC" "$PTGT"
    fi
    assert_file "$writer preserves pinned retired Codex reference" "$PTGT/$PIN_REF"
    assert_file "$writer preserves pinned retired Codex skill" "$PTGT/$PIN_SKILL"
    if [[ -e "$PTGT/$SIBLING" ]]; then
        no "$writer still migrates the unpinned legacy reference"
    else
        ok "$writer still migrates the unpinned legacy reference"
    fi
done

# Regression: a customized legacy Codex reference pinned in EITHER pin-list
# location (.claude/skills/repo/resync-ignore or .repo/resync-ignore) must
# survive both resync and reinstall (dry-run and apply), while an unpinned
# sibling still migrates. Also verify codex_skill_is_managed honors pins from
# either list when --include-pinned is not passed.
PIN_LEGACY_REF=.agents/skills/repo/references/tidy.md
UNPIN_LEGACY_REF=.agents/skills/repo/references/help.md
PIN_LEGACY_BODY="custom local tidy reference"
for pin_list in .claude/skills/repo/resync-ignore .repo/resync-ignore; do
    pin_tag="${pin_list//\//-}"
    for writer in resync reinstall; do
        LTGT="$SCRATCH/codex-legacy-pin-$pin_tag-$writer"; new_target "$LTGT"
        do_install "$RSRC" "$LTGT"
        mkdir -p "$LTGT/.agents/skills/repo/references" "$(dirname "$LTGT/$pin_list")"
        printf '%s\n' "$PIN_LEGACY_BODY" >"$LTGT/$PIN_LEGACY_REF"
        printf 'unpinned legacy help\n' >"$LTGT/$UNPIN_LEGACY_REF"
        printf '%s\n' "$PIN_LEGACY_REF" >"$LTGT/$pin_list"
        if [[ "$writer" == resync ]]; then
            run_resync "$LTGT" --dry-run
            assert_eq "legacy ref pin ($pin_list/$writer): dry-run sees unpinned sibling drift" "2" "$RS_RC"
            assert_contains "legacy ref pin ($pin_list/$writer): dry-run reports 1 pinned" "$RS_OUT" "1 pinned"
            assert_not_contains "legacy ref pin ($pin_list/$writer): dry-run records a live pin" "$RS_OUT" "pin had no effect"
            assert_eq "legacy ref pin ($pin_list/$writer): dry-run excludes pinned ref and parent from removals" "" \
                "$(grep -Ei '(would drop|removed)[[:space:]]+[^ ]*/references/(tidy\.md)?([[:space:]]|$)' <<<"$RS_OUT")"
            assert_eq "legacy ref pin ($pin_list/$writer): dry-run preserves customized bytes" \
                "$PIN_LEGACY_BODY" "$(cat "$LTGT/$PIN_LEGACY_REF" 2>/dev/null || true)"
            run_resync "$LTGT"
            assert_eq "legacy ref pin ($pin_list/$writer): apply exits 0" "0" "$RS_RC"
            assert_contains "legacy ref pin ($pin_list/$writer): apply reports 1 pinned" "$RS_OUT" "1 pinned"
            assert_not_contains "legacy ref pin ($pin_list/$writer): apply records a live pin" "$RS_OUT" "pin had no effect"
        else
            IN_DRY_RC=0
            IN_DRY_OUT="$(cd "$LTGT" && HOME="$FAKE_HOME" bash "$RSRC/install.sh" --dry-run "$LTGT" 2>&1)" || IN_DRY_RC=$?
            assert_eq "legacy ref pin ($pin_list/$writer): dry-run exits 0" "0" "$IN_DRY_RC"
            assert_eq "legacy ref pin ($pin_list/$writer): dry-run excludes pinned ref and parent from removals" "" \
                "$(grep -Ei 'removes[[:space:]]+[^ ]*/references/(tidy\.md)?([[:space:]]|$)' <<<"$IN_DRY_OUT")"
            assert_eq "legacy ref pin ($pin_list/$writer): dry-run preserves customized bytes" \
                "$PIN_LEGACY_BODY" "$(cat "$LTGT/$PIN_LEGACY_REF" 2>/dev/null || true)"
            IN_APP_RC=0
            IN_APP_OUT="$(cd "$LTGT" && HOME="$FAKE_HOME" bash "$RSRC/install.sh" -y "$LTGT" 2>&1)" || IN_APP_RC=$?
            assert_eq "legacy ref pin ($pin_list/$writer): apply exits 0" "0" "$IN_APP_RC"
            assert_not_contains "legacy ref pin ($pin_list/$writer): apply records a live pin" "$IN_APP_OUT" "pin had no effect"
        fi
        assert_file "legacy ref pin ($pin_list/$writer): customized reference survives" "$LTGT/$PIN_LEGACY_REF"
        assert_eq "legacy ref pin ($pin_list/$writer): customized bytes intact" \
            "$PIN_LEGACY_BODY" "$(cat "$LTGT/$PIN_LEGACY_REF" 2>/dev/null || true)"
        if [[ -e "$LTGT/$UNPIN_LEGACY_REF" ]]; then
            no "legacy ref pin ($pin_list/$writer): unpinned sibling migrated"
        else
            ok "legacy ref pin ($pin_list/$writer): unpinned sibling migrated"
        fi
    done

    # Also verify codex_skill_is_managed and directory-pin protection directly
    # with each pin-list location.
    MTGT="$SCRATCH/codex-managed-pin-$pin_tag"; new_target "$MTGT"
    do_install "$RSRC" "$MTGT"
    mkdir -p "$MTGT/.agents/skills/repo/references" "$(dirname "$MTGT/$pin_list")"
    printf '%s\n' ".agents/skills/repo-help/SKILL.md" ".agents/skills/repo/references/" >"$MTGT/$pin_list"
    if ( source "$RSRC/lib/resync-ignore.sh"; source "$RSRC/lib/codex-skill.sh"
         resync_ignore_load "$MTGT"
         ! codex_skill_is_managed "$MTGT/.agents/skills/repo-help/SKILL.md" \
         && codex_skill_is_managed "$MTGT/.agents/skills/repo-help/SKILL.md" --include-pinned ); then
        ok "codex_skill_is_managed honors pinned command skill from $pin_list"
    else
        no "codex_skill_is_managed honors pinned command skill from $pin_list"
    fi
    run_resync "$MTGT"
    assert_eq "pinned references dir ($pin_list): resync exits 0" "0" "$RS_RC"
    if [[ -d "$MTGT/.agents/skills/repo/references" ]]; then
        ok "pinned references dir ($pin_list): directory preserved by resync"
    else
        no "pinned references dir ($pin_list): directory preserved by resync"
    fi
done

# --dev install: a retired symlink pointing to its historical source destination
# goes (leaving any target file untouched); a foreign or non-historical symlink
# is preserved (#890).
DSRC="$SCRATCH/dev-src"; DTGT="$SCRATCH/dev-tgt"
new_source "$DSRC"; new_target "$DTGT"
do_install "$DSRC" "$DTGT" --dev --skills=help
cp "$AUTH_REMOTE_MD" "$DSRC/commands/repo/remote.md"
ln -sf "$DSRC/commands/repo/remote.md" "$DTGT/.claude/commands/repo/remote.md"
ln -sf "$DSRC/scripts/repo/repo-remote.sh" "$DTGT/.claude/skills/repo/scripts/repo-remote.sh"
run_resync "$DTGT" --dry-run
DEV_DRY_RET="$(extract_retired_paths "$RS_OUT")"
assert_eq "dev install: dry-run exits 2 for historical dev symlinks" "2" "$RS_RC"
assert_contains "dev install: dry-run offers to drop live historical symlink" "$DEV_DRY_RET" ".claude/commands/repo/remote.md"
assert_contains "dev install: dry-run offers to drop dangling historical symlink" "$DEV_DRY_RET" ".claude/skills/repo/scripts/repo-remote.sh"
assert_eq "dev install: dry-run does not double-list retired symlink under left alone" "" "$(extract_left_alone_paths "$RS_OUT")"
run_resync "$DTGT"
assert_eq "dev install: apply matches dry-run retired path set" "$DEV_DRY_RET" "$(extract_retired_paths "$RS_OUT")"
if [[ -e "$DTGT/.claude/commands/repo/remote.md" || -L "$DTGT/.claude/commands/repo/remote.md" ]]; then
    no "dev install: historical live symlink removed"; else ok "dev install: historical live symlink removed"; fi
if [[ -e "$DTGT/.claude/skills/repo/scripts/repo-remote.sh" || -L "$DTGT/.claude/skills/repo/scripts/repo-remote.sh" ]]; then
    no "dev install: historical dangling symlink removed"; else ok "dev install: historical dangling symlink removed"; fi
assert_file "dev install: the symlink target in the source clone is untouched" "$DSRC/commands/repo/remote.md"
rm -f "$DSRC/commands/repo/remote.md"

# Ambiguous/foreign symlinks at retired paths must NOT be removed.
ln -sf "$DSRC/VERSION" "$DTGT/.claude/commands/repo/remote.md"
ln -sf "../help.md" "$DTGT/.claude/skills/repo/scripts/repo-remote.sh"
run_resync "$DTGT" --dry-run
assert_eq "dev install: foreign symlinks cause no retirement drift" "0" "$RS_RC"
run_resync "$DTGT"
if [[ -L "$DTGT/.claude/commands/repo/remote.md" && "$(readlink "$DTGT/.claude/commands/repo/remote.md")" == "$DSRC/VERSION" ]]; then
    ok "dev install: non-historical absolute symlink preserved"
else
    no "dev install: non-historical absolute symlink preserved"
fi
if [[ -L "$DTGT/.claude/skills/repo/scripts/repo-remote.sh" && "$(readlink "$DTGT/.claude/skills/repo/scripts/repo-remote.sh")" == "../help.md" ]]; then
    ok "dev install: relative symlink preserved"
else
    no "dev install: relative symlink preserved"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- #890: locally authored files at retired names are preserved --"
LOCAL_CMD_BODY="# Local /repo:remote command authored by this repository"
LOCAL_SH_BODY="#!/usr/bin/env bash
echo local-repo-remote-helper"
LOCAL_REF_BODY="# Local notes at .agents/skills/repo/references/remote.md"
LOCAL_SKILL_BODY="---
name: repo-remote
description: Locally authored skill
---
Local skill body."

# Case A: Fresh --no-codex install with all 4 locally authored files.
NC_TGT="$SCRATCH/local-nocodex"; new_target "$NC_TGT"
do_install "$RSRC" "$NC_TGT" --no-codex
mkdir -p "$NC_TGT/.agents/skills/repo/references" "$NC_TGT/.agents/skills/repo-remote"
printf '%s\n' "$LOCAL_CMD_BODY" >"$NC_TGT/.claude/commands/repo/remote.md"
printf '%s\n' "$LOCAL_SH_BODY" >"$NC_TGT/.claude/skills/repo/scripts/repo-remote.sh"
printf '%s\n' "$LOCAL_REF_BODY" >"$NC_TGT/.agents/skills/repo/references/remote.md"
printf '%s\n' "$LOCAL_SKILL_BODY" >"$NC_TGT/.agents/skills/repo-remote/SKILL.md"

BEFORE="$(tree_fingerprint "$NC_TGT")"
run_resync "$NC_TGT" --dry-run
AFTER="$(tree_fingerprint "$NC_TGT")"
assert_eq "fresh --no-codex local files: dry-run exits 0 (no retirement drift)" "0" "$RS_RC"
assert_eq "fresh --no-codex local files: dry-run changes nothing" "$BEFORE" "$AFTER"
assert_not_contains "fresh --no-codex local files: dry-run emits no would drop" "$RS_OUT" "would drop"
assert_eq "fresh --no-codex local files: dry-run retired count is 0" "0" "$(extract_retired_count "$RS_OUT")"
NC_LEFT="$(extract_left_alone_paths "$RS_OUT")"
assert_contains "fresh --no-codex local files: local command appears under left alone" "$NC_LEFT" ".claude/commands/repo/remote.md"
assert_contains "fresh --no-codex local files: local helper appears under left alone" "$NC_LEFT" ".claude/skills/repo/scripts/repo-remote.sh"

run_resync "$NC_TGT"
assert_eq "fresh --no-codex local files: apply exits 0" "0" "$RS_RC"
assert_eq "fresh --no-codex local files: apply retired count is 0" "0" "$(extract_retired_count "$RS_OUT")"
assert_eq "fresh --no-codex local files: command content preserved byte-for-byte" "$LOCAL_CMD_BODY" "$(cat "$NC_TGT/.claude/commands/repo/remote.md")"
assert_eq "fresh --no-codex local files: helper content preserved byte-for-byte" "$LOCAL_SH_BODY" "$(cat "$NC_TGT/.claude/skills/repo/scripts/repo-remote.sh")"
assert_eq "fresh --no-codex local files: Codex reference preserved byte-for-byte" "$LOCAL_REF_BODY" "$(cat "$NC_TGT/.agents/skills/repo/references/remote.md")"
assert_eq "fresh --no-codex local files: unmarked Codex skill preserved byte-for-byte" "$LOCAL_SKILL_BODY" "$(cat "$NC_TGT/.agents/skills/repo-remote/SKILL.md")"

NC_IN_DRY="$(cd "$NC_TGT" && HOME="$FAKE_HOME" bash "$RSRC/install.sh" -y --no-codex --dry-run "$NC_TGT" 2>&1)"
assert_not_contains "fresh --no-codex reinstall --dry-run lists no retirement" "$NC_IN_DRY" "Would remove"
do_install "$RSRC" "$NC_TGT" --no-codex
assert_eq "fresh --no-codex reinstall: command content preserved byte-for-byte" "$LOCAL_CMD_BODY" "$(cat "$NC_TGT/.claude/commands/repo/remote.md")"
assert_eq "fresh --no-codex reinstall: helper content preserved byte-for-byte" "$LOCAL_SH_BODY" "$(cat "$NC_TGT/.claude/skills/repo/scripts/repo-remote.sh")"
assert_eq "fresh --no-codex reinstall: Codex reference preserved byte-for-byte" "$LOCAL_REF_BODY" "$(cat "$NC_TGT/.agents/skills/repo/references/remote.md")"
assert_eq "fresh --no-codex reinstall: unmarked Codex skill preserved byte-for-byte" "$LOCAL_SKILL_BODY" "$(cat "$NC_TGT/.agents/skills/repo-remote/SKILL.md")"

# Case B: Fresh --no-codex --skills=help install with local Claude files.
FH_TGT="$SCRATCH/local-skills-help"; new_target "$FH_TGT"
do_install "$RSRC" "$FH_TGT" --no-codex --skills=help
printf '%s\n' "$LOCAL_CMD_BODY" >"$FH_TGT/.claude/commands/repo/remote.md"
printf '%s\n' "$LOCAL_SH_BODY" >"$FH_TGT/.claude/skills/repo/scripts/repo-remote.sh"
BEFORE="$(tree_fingerprint "$FH_TGT")"
run_resync "$FH_TGT" --dry-run
assert_eq "fresh --skills=help local files: dry-run exits 0" "0" "$RS_RC"
assert_eq "fresh --skills=help local files: dry-run writes nothing" "$BEFORE" "$(tree_fingerprint "$FH_TGT")"
assert_not_contains "fresh --skills=help local files: dry-run never says would drop" "$RS_OUT" "would drop"
FH_LEFT="$(extract_left_alone_paths "$RS_OUT")"
assert_contains "fresh --skills=help local files: command listed under left alone" "$FH_LEFT" ".claude/commands/repo/remote.md"
assert_contains "fresh --skills=help local files: helper listed under left alone" "$FH_LEFT" ".claude/skills/repo/scripts/repo-remote.sh"
run_resync "$FH_TGT"
assert_eq "fresh --skills=help local files: apply exits 0" "0" "$RS_RC"
assert_eq "fresh --skills=help local files: apply retired count is 0" "0" "$(extract_retired_count "$RS_OUT")"
assert_eq "fresh --skills=help local files: command preserved byte-for-byte" "$LOCAL_CMD_BODY" "$(cat "$FH_TGT/.claude/commands/repo/remote.md")"
assert_eq "fresh --skills=help local files: helper preserved byte-for-byte" "$LOCAL_SH_BODY" "$(cat "$FH_TGT/.claude/skills/repo/scripts/repo-remote.sh")"
do_install "$RSRC" "$FH_TGT" --no-codex --skills=help
assert_eq "fresh --skills=help reinstall: command preserved byte-for-byte" "$LOCAL_CMD_BODY" "$(cat "$FH_TGT/.claude/commands/repo/remote.md")"
assert_eq "fresh --skills=help reinstall: helper preserved byte-for-byte" "$LOCAL_SH_BODY" "$(cat "$FH_TGT/.claude/skills/repo/scripts/repo-remote.sh")"

# Case C: Fresh install with a managed Codex umbrella + locally authored
# .agents/skills/repo/references/remote.md (both alone and with a legacy sibling).
UM_TGT="$SCRATCH/local-managed-umbrella"; new_target "$UM_TGT"
do_install "$RSRC" "$UM_TGT"
mkdir -p "$UM_TGT/.agents/skills/repo/references"
printf '%s\n' "$LOCAL_REF_BODY" >"$UM_TGT/.agents/skills/repo/references/remote.md"

BEFORE="$(tree_fingerprint "$UM_TGT")"
run_resync "$UM_TGT" --dry-run
assert_eq "managed umbrella + local references/remote.md: dry-run exits 0" "0" "$RS_RC"
assert_eq "managed umbrella + local references/remote.md: dry-run writes nothing" "$BEFORE" "$(tree_fingerprint "$UM_TGT")"
assert_not_contains "managed umbrella + local references/remote.md: dry-run emits no would drop" "$RS_OUT" "would drop"
run_resync "$UM_TGT"
assert_eq "managed umbrella + local references/remote.md: apply exits 0" "0" "$RS_RC"
assert_eq "managed umbrella + local references/remote.md: content preserved byte-for-byte after resync" "$LOCAL_REF_BODY" "$(cat "$UM_TGT/.agents/skills/repo/references/remote.md")"

UM_IN_DRY="$(cd "$UM_TGT" && HOME="$FAKE_HOME" bash "$RSRC/install.sh" -y --dry-run "$UM_TGT" 2>&1)"
assert_not_contains "managed umbrella + local references/remote.md: install --dry-run emits no Would remove" "$UM_IN_DRY" "Would remove"
assert_not_contains "managed umbrella + local references/remote.md: install --dry-run does not claim to drop references/" "$UM_IN_DRY" "removes $UM_TGT/.agents/skills/repo/references/"
do_install "$RSRC" "$UM_TGT"
assert_eq "managed umbrella + local references/remote.md: content preserved byte-for-byte after reinstall" "$LOCAL_REF_BODY" "$(cat "$UM_TGT/.agents/skills/repo/references/remote.md")"

# With a legacy sibling beside the locally authored references/remote.md,
# codex_migrate_references removes the sibling while keeping local remote.md.
echo "legacy sibling" >"$UM_TGT/.agents/skills/repo/references/tidy.md"
BEFORE="$(tree_fingerprint "$UM_TGT")"
run_resync "$UM_TGT" --dry-run
assert_eq "local reference + sibling: dry-run detects migration drift" "2" "$RS_RC"
assert_eq "local reference + sibling: dry-run writes nothing" "$BEFORE" "$(tree_fingerprint "$UM_TGT")"
assert_contains "local reference + sibling: dry-run drops legacy sibling" "$RS_OUT" "would drop .agents/skills/repo/references/tidy.md"
assert_not_contains "local reference + sibling: dry-run does not drop local remote.md" "$RS_OUT" "would drop .agents/skills/repo/references/remote.md"
assert_eq "local reference + sibling: only the local reference is listed under left alone" \
    ".agents/skills/repo/references/remote.md" "$(extract_left_alone_paths "$RS_OUT")"
run_resync "$UM_TGT" --quiet --dry-run
assert_eq "local reference + sibling: quiet preview exits 2" "2" "$RS_RC"
assert_contains "local reference + sibling: quiet preview reports drift" "$RS_OUT" "Drift found"
assert_contains "local reference + sibling: quiet preview counts one removal" "$RS_OUT" "1 removed"
run_resync "$UM_TGT"
assert_eq "local reference + sibling: apply succeeds" "0" "$RS_RC"
assert_contains "local reference + sibling: apply counts one removal" "$RS_OUT" "1 removed"
if [[ -e "$UM_TGT/.agents/skills/repo/references/tidy.md" ]]; then
    no "local reference + sibling: resync removes legacy sibling"
else
    ok "local reference + sibling: resync removes legacy sibling"
fi
assert_eq "local reference + sibling: resync keeps local remote.md byte-for-byte" "$LOCAL_REF_BODY" "$(cat "$UM_TGT/.agents/skills/repo/references/remote.md")"
run_resync "$UM_TGT" --quiet --dry-run
assert_eq "local reference + sibling: preview after migration is clean" "0" "$RS_RC"

echo "legacy sibling" >"$UM_TGT/.agents/skills/repo/references/tidy.md"
do_install "$RSRC" "$UM_TGT"
if [[ -e "$UM_TGT/.agents/skills/repo/references/tidy.md" ]]; then
    no "local reference + sibling: reinstall removes legacy sibling"
else
    ok "local reference + sibling: reinstall removes legacy sibling"
fi
assert_eq "local reference + sibling: reinstall keeps local remote.md byte-for-byte" "$LOCAL_REF_BODY" "$(cat "$UM_TGT/.agents/skills/repo/references/remote.md")"

# Case C2 (repo#1657): local notes beside the guides. The migration removes
# only the fixed pre-#676 command names, so a file the old installer never
# wrote has no source counterpart and stays (C7). The hidden file and the
# symlink are here because the migration visits both.
MX_REL=".agents/skills/repo/references"
MX_TGT="$SCRATCH/local-reference-notes"; new_target "$MX_TGT"
do_install "$RSRC" "$MX_TGT"
printf '%s\n' "team notes" >"$MX_TGT/$MX_REL/team.md"
printf '%s\n' "hidden notes" >"$MX_TGT/$MX_REL/.local.md"
ln -s team.md "$MX_TGT/$MX_REL/my-notes.md"
mx_notes() {  # <target> [name...] -> the local notes as they stand on disk
    local tgt="$1" f
    shift
    [[ $# -gt 0 ]] || set -- team.md .local.md my-notes.md
    for f in "$@"; do
        if [[ -L "$tgt/$MX_REL/$f" ]]; then
            printf '%s SYMLINK %s\n' "$f" "$(readlink "$tgt/$MX_REL/$f")"
        elif [[ -f "$tgt/$MX_REL/$f" ]]; then
            printf '%s %s\n' "$f" "$(cat "$tgt/$MX_REL/$f")"
        else
            printf '%s MISSING\n' "$f"
        fi
    done
}
mx_dropped() {  # <resync-output> -> sorted paths on "would drop" / "removed" lines
    printf '%s\n' "$1" | awk '$1 == "removed" { print $2 } $1 == "would" && $2 == "drop" { print $3 }' | LC_ALL=C sort
}
mx_lines() {  # <text> <fixed-string> -> the lines holding it
    grep -F -- "$2" <<<"$1" || true
}
mx_guides() {  # <source> <target> -> how many of the source's guides the target holds
    local g n=0
    for g in "$1"/skills/repo/references/*.md; do
        [[ ! -f "$2/$MX_REL/${g##*/}" ]] || n=$((n + 1))
    done
    printf '%s' "$n"
}
MX_NOTES="$(mx_notes "$MX_TGT")"
MX_GUIDES="$(mx_guides "$RSRC" "$MX_TGT")"

run_resync "$MX_TGT" --dry-run
assert_eq "local notes: resync preview reports no drift" "0" "$RS_RC"
assert_eq "local notes: resync preview drops nothing" "" "$(mx_dropped "$RS_OUT")"
MX_IN_DRY="$(cd "$MX_TGT" && HOME="$FAKE_HOME" bash "$RSRC/install.sh" -y --dry-run "$MX_TGT" 2>&1)"
assert_eq "local notes: install preview removes nothing" "" "$(mx_lines "$MX_IN_DRY" "migration: removes")"

echo "legacy copy" >"$MX_TGT/$MX_REL/tidy.md"
BEFORE="$(tree_fingerprint "$MX_TGT")"
run_resync "$MX_TGT" --dry-run
assert_eq "local notes + legacy copy: resync preview detects migration drift" "2" "$RS_RC"
assert_eq "local notes + legacy copy: resync preview drops only the legacy copy" "$MX_REL/tidy.md" "$(mx_dropped "$RS_OUT")"
assert_eq "local notes + legacy copy: resync preview lists the visible notes under left alone" \
    "$MX_REL/my-notes.md
$MX_REL/team.md" "$(extract_left_alone_paths "$RS_OUT")"
assert_contains "local notes + legacy copy: resync preview counts one removal" "$RS_OUT" ", 1 removed"
assert_eq "local notes + legacy copy: resync preview writes nothing" "$BEFORE" "$(tree_fingerprint "$MX_TGT")"
MX_IN_DRY="$(cd "$MX_TGT" && HOME="$FAKE_HOME" bash "$RSRC/install.sh" -y --dry-run "$MX_TGT" 2>&1)"
MX_IN_REMOVES="$(mx_lines "$MX_IN_DRY" "migration: removes")"
assert_eq "local notes + legacy copy: install preview removes one path" "1" "$(grep -c . <<<"$MX_IN_REMOVES")"
assert_contains "local notes + legacy copy: install preview removes the legacy copy" "$MX_IN_REMOVES" "/$MX_REL/tidy.md "
assert_eq "local notes + legacy copy: install preview writes nothing" "$BEFORE" "$(tree_fingerprint "$MX_TGT")"

run_resync "$MX_TGT"
assert_eq "local notes + legacy copy: resync succeeds" "0" "$RS_RC"
assert_eq "local notes + legacy copy: resync removes only the legacy copy" "$MX_REL/tidy.md" "$(mx_dropped "$RS_OUT")"
assert_contains "local notes + legacy copy: resync counts one removal" "$RS_OUT" ", 1 removed"
assert_eq "local notes + legacy copy: resync keeps the notes and the symlink" \
    "$MX_NOTES
tidy.md MISSING" "$(mx_notes "$MX_TGT"; mx_notes "$MX_TGT" tidy.md)"
assert_eq "local notes + legacy copy: resync keeps every guide" "$MX_GUIDES" "$(mx_guides "$RSRC" "$MX_TGT")"
run_resync "$MX_TGT" --quiet --dry-run
assert_eq "local notes + legacy copy: preview after migration is clean" "0" "$RS_RC"

echo "legacy copy" >"$MX_TGT/$MX_REL/tidy.md"
MX_IN="$(cd "$MX_TGT" && HOME="$FAKE_HOME" bash "$RSRC/install.sh" -y "$MX_TGT" 2>&1)"
MX_IN_REMOVES="$(mx_lines "$MX_IN" "Removed legacy ")"
assert_eq "local notes + legacy copy: reinstall removes one path" "1" "$(grep -c . <<<"$MX_IN_REMOVES")"
assert_contains "local notes + legacy copy: reinstall removes the legacy copy" "$MX_IN_REMOVES" "Removed legacy $MX_REL/tidy.md "
assert_eq "local notes + legacy copy: reinstall keeps the notes and the symlink" \
    "$MX_NOTES
tidy.md MISSING" "$(mx_notes "$MX_TGT"; mx_notes "$MX_TGT" tidy.md)"
assert_eq "local notes + legacy copy: reinstall keeps every guide" "$MX_GUIDES" "$(mx_guides "$RSRC" "$MX_TGT")"

# Released updaters from v0.26.1 on still reach the migration through the two
# wrappers, which print the removed paths and nothing else. They set
# SOURCE_ROOT before they call, so it is set here too.
echo "legacy copy" >"$MX_TGT/$MX_REL/tidy.md"
# shellcheck disable=SC2016
MX_OLD="$(SOURCE_ROOT="$RSRC" bash -c 'source "$SOURCE_ROOT/lib/codex-skill.sh" && codex_migrate_references "$1" "" true' _ "$MX_TGT" 2>&1)"
assert_eq "local notes + legacy copy: older entry point previews only the legacy copy" "$MX_REL/tidy.md" "$MX_OLD"
# shellcheck disable=SC2016
MX_OLD="$(SOURCE_ROOT="$RSRC" bash -c 'source "$SOURCE_ROOT/lib/codex-skill.sh" && codex_migrate_references_preserving_local "$1"' _ "$MX_TGT" 2>&1)"
assert_eq "local notes + legacy copy: older entry point removes only the legacy copy" "$MX_REL/tidy.md" "$MX_OLD"
assert_eq "local notes + legacy copy: older entry point keeps the notes and the symlink" \
    "$MX_NOTES
tidy.md MISSING" "$(mx_notes "$MX_TGT"; mx_notes "$MX_TGT" tidy.md)"
assert_eq "local notes + legacy copy: older entry point keeps every guide" "$MX_GUIDES" "$(mx_guides "$RSRC" "$MX_TGT")"

# The legacy names are history, so nothing added later may widen them. Give the
# source a `team` command and a guide that takes a legacy name. Help.md differs
# from a legacy name only in case, and nocasematch must not make it match.
MX_SRC="$SCRATCH/notes-src"; new_source "$MX_SRC"
cat >"$MX_SRC/commands/repo/team.md" <<'EOF'
---
name: "team"
description: "A command added after the flat copies were retired"
domain: repo
type: command
user-invocable: true
---
# /repo:team
EOF
printf '%s\n' "# A current guide that takes a legacy command name" >"$MX_SRC/skills/repo/references/tidy.md"
MX_NEW="$SCRATCH/notes-new-command"; new_target "$MX_NEW"
do_install "$MX_SRC" "$MX_NEW"
assert_file "later command and guide: the new command installs as its own skill" "$MX_NEW/.agents/skills/repo-team/SKILL.md"
printf '%s\n' "team notes" >"$MX_NEW/$MX_REL/team.md"
printf '%s\n' "case variant notes" >"$MX_NEW/$MX_REL/Help.md"
MX_NEW_NOTES="$(mx_notes "$MX_NEW" team.md Help.md tidy.md)"
assert_contains "later command and guide: the guide is installed under the legacy name" \
    "$MX_NEW_NOTES" "tidy.md # A current guide that takes a legacy command name"
BEFORE="$(tree_fingerprint "$MX_NEW")"
RS_OUT="$(cd "$MX_NEW" && HOME="$FAKE_HOME" bash -O nocasematch "$RESYNC_SRC" --dry-run 2>&1)"
RS_RC=$?
assert_eq "later command and guide: nocasematch preview reports no drift" "0" "$RS_RC"
assert_eq "later command and guide: nocasematch preview drops nothing" "" "$(mx_dropped "$RS_OUT")"
assert_eq "later command and guide: nocasematch preview writes nothing" "$BEFORE" "$(tree_fingerprint "$MX_NEW")"
RS_OUT="$(cd "$MX_NEW" && HOME="$FAKE_HOME" bash -O nocasematch "$RESYNC_SRC" 2>&1)"
RS_RC=$?
assert_eq "later command and guide: nocasematch resync succeeds" "0" "$RS_RC"
assert_eq "later command and guide: resync keeps the notes and the guide" "$MX_NEW_NOTES" "$(mx_notes "$MX_NEW" team.md Help.md tidy.md)"
MX_IN="$(cd "$MX_NEW" && HOME="$FAKE_HOME" bash "$MX_SRC/install.sh" -y "$MX_NEW" 2>&1)"
assert_eq "later command and guide: reinstall removes nothing" "" "$(mx_lines "$MX_IN" "Removed legacy ")"
assert_eq "later command and guide: reinstall keeps the notes and the guide" "$MX_NEW_NOTES" "$(mx_notes "$MX_NEW" team.md Help.md tidy.md)"

# Case D: Replacement at an old installed path (one replaced local file beside
# three authentic retired paths).
RP_TGT="$SCRATCH/local-replacement"; new_target "$RP_TGT"
do_install "$RSRC" "$RP_TGT"
seed_retired "$RP_TGT"
printf '%s\n' "$LOCAL_CMD_BODY" >"$RP_TGT/.claude/commands/repo/remote.md"

BEFORE="$(tree_fingerprint "$RP_TGT")"
run_resync "$RP_TGT" --dry-run
RP_DRY_PATHS="$(extract_retired_paths "$RS_OUT")"
RP_DRY_COUNT="$(extract_retired_count "$RS_OUT")"
RP_DRY_LEFT="$(extract_left_alone_paths "$RS_OUT")"
assert_eq "replacement at old path: dry-run exits 2 for the 3 authentic paths" "2" "$RS_RC"
assert_eq "replacement at old path: dry-run writes nothing" "$BEFORE" "$(tree_fingerprint "$RP_TGT")"
assert_eq "replacement at old path: dry-run retired count is 3" "3" "$RP_DRY_COUNT"
assert_not_contains "replacement at old path: dry-run does not drop replaced remote.md" "$RP_DRY_PATHS" ".claude/commands/repo/remote.md"
assert_eq "replacement at old path: dry-run lists only replaced remote.md under left alone" ".claude/commands/repo/remote.md" "$RP_DRY_LEFT"

run_resync "$RP_TGT"
assert_eq "replacement at old path: apply exits 0" "0" "$RS_RC"
assert_eq "replacement at old path: apply matches dry-run retired path set" "$RP_DRY_PATHS" "$(extract_retired_paths "$RS_OUT")"
assert_eq "replacement at old path: apply matches dry-run retired count" "$RP_DRY_COUNT" "$(extract_retired_count "$RS_OUT")"
assert_eq "replacement at old path: replaced remote.md preserved byte-for-byte" "$LOCAL_CMD_BODY" "$(cat "$RP_TGT/.claude/commands/repo/remote.md")"
for f in .claude/skills/repo/scripts/repo-remote.sh .agents/skills/repo/references/remote.md .agents/skills/repo-remote; do
    if [[ -e "$RP_TGT/$f" ]]; then no "replacement at old path: removed authentic $f"; else ok "replacement at old path: removed authentic $f"; fi
done
run_resync "$RP_TGT" --dry-run
assert_eq "replacement at old path: next dry-run exits 0" "0" "$RS_RC"
assert_eq "replacement at old path: next dry-run retired count is 0" "0" "$(extract_retired_count "$RS_OUT")"

# Case E: Installer's explicit Codex opt-out (--no-codex) on a previously
# managed target must NOT retire or migrate Codex paths (even authentic ones).
OPTOUT_TGT="$SCRATCH/codex-optout-managed"; new_target "$OPTOUT_TGT"
do_install "$RSRC" "$OPTOUT_TGT"
seed_retired "$OPTOUT_TGT"
REF_CKSUM_BEFORE="$(cksum <"$OPTOUT_TGT/.agents/skills/repo/references/remote.md")"
SKILL_CKSUM_BEFORE="$(cksum <"$OPTOUT_TGT/.agents/skills/repo-remote/SKILL.md")"

OPTOUT_DRY="$(cd "$OPTOUT_TGT" && HOME="$FAKE_HOME" bash "$RSRC/install.sh" -y --no-codex --dry-run "$OPTOUT_TGT" 2>&1)"
assert_contains "explicit --no-codex on managed target: dry-run lists authentic Claude command" "$OPTOUT_DRY" ".claude/commands/repo/remote.md"
assert_contains "explicit --no-codex on managed target: dry-run lists authentic Claude helper" "$OPTOUT_DRY" ".claude/skills/repo/scripts/repo-remote.sh"
assert_not_contains "explicit --no-codex on managed target: dry-run skips Codex reference" "$OPTOUT_DRY" ".agents/skills/repo/references/remote.md"
assert_not_contains "explicit --no-codex on managed target: dry-run skips Codex skill dir" "$OPTOUT_DRY" ".agents/skills/repo-remote"

do_install "$RSRC" "$OPTOUT_TGT" --no-codex
if [[ -e "$OPTOUT_TGT/.claude/commands/repo/remote.md" || -e "$OPTOUT_TGT/.claude/skills/repo/scripts/repo-remote.sh" ]]; then
    no "explicit --no-codex on managed target: retires authentic Claude files"
else
    ok "explicit --no-codex on managed target: retires authentic Claude files"
fi
assert_file "explicit --no-codex on managed target: preserves Codex reference" "$OPTOUT_TGT/.agents/skills/repo/references/remote.md"
assert_file "explicit --no-codex on managed target: preserves Codex skill" "$OPTOUT_TGT/.agents/skills/repo-remote/SKILL.md"
assert_eq "explicit --no-codex on managed target: Codex reference unchanged byte-for-byte" "$REF_CKSUM_BEFORE" "$(cksum <"$OPTOUT_TGT/.agents/skills/repo/references/remote.md")"
assert_eq "explicit --no-codex on managed target: Codex skill unchanged byte-for-byte" "$SKILL_CKSUM_BEFORE" "$(cksum <"$OPTOUT_TGT/.agents/skills/repo-remote/SKILL.md")"

# Case F: Foreign (unmarked) Codex umbrella — neither install.sh nor resync
# touches Codex retirement paths.
FOR_TGT="$SCRATCH/codex-foreign-umbrella"; new_target "$FOR_TGT"
do_install "$RSRC" "$FOR_TGT"
seed_retired "$FOR_TGT"
printf -- '---\nname: repo\ndescription: Foreign umbrella\n---\nHand-authored\n' >"$FOR_TGT/.agents/skills/repo/SKILL.md"
run_resync "$FOR_TGT"
assert_file "foreign umbrella: resync leaves Codex reference untouched" "$FOR_TGT/.agents/skills/repo/references/remote.md"
assert_file "foreign umbrella: resync leaves Codex skill untouched" "$FOR_TGT/.agents/skills/repo-remote/SKILL.md"
do_install "$RSRC" "$FOR_TGT"
assert_file "foreign umbrella: reinstall leaves Codex reference untouched" "$FOR_TGT/.agents/skills/repo/references/remote.md"
assert_file "foreign umbrella: reinstall leaves Codex skill untouched" "$FOR_TGT/.agents/skills/repo-remote/SKILL.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- #890: first run of a previously installed updater --"
printf '%s\n\n' "$LOCAL_REF_BODY" >"$SCRATCH/expected-reference"
for tag in v0.26.1 v0.27.3 v0.27.4; do
    if ! git -C "$REPO_ROOT" cat-file -e "$tag^{commit}" 2>/dev/null; then
        skip "$tag first installed update" "checkout lacks $tag"
        continue
    fi
    old_src="$SCRATCH/first-source-$tag"; mkdir -p "$old_src"
    git -C "$REPO_ROOT" archive "$tag" install.sh VERSION lib skills commands/repo hooks/repo scripts/repo | tar -x -C "$old_src"
    tgt="$SCRATCH/first-update-$tag"; new_target "$tgt"
    do_install "$old_src" "$tgt" --skills=help
    references="$tgt/.agents/skills/repo/references"
    mkdir -p "$references"
    cp "$SCRATCH/expected-reference" "$references/remote.md"
    cp "$old_src/commands/repo/tidy.md" "$references/tidy.md"
    ( cd "$tgt" && HOME="$FAKE_HOME" bash "$tgt/$INSTALLED_RESYNC" --source "$RSRC" >/dev/null 2>&1 )
    assert_eq "$tag first installed update exits 0" "0" "$?"
    if cmp -s "$SCRATCH/expected-reference" "$references/remote.md"; then
        ok "$tag first installed update preserves the exact local reference"
    else
        no "$tag first installed update preserves the exact local reference"
    fi
    if [[ -e "$references/tidy.md" ]]; then
        no "$tag first installed update removes the legacy sibling"
    else
        ok "$tag first installed update removes the legacy sibling"
    fi
done

echo "-- #890: current installed updater with older cleanup libraries --"
for tag in v0.27.5 v0.26.1; do
    if ! git -C "$REPO_ROOT" cat-file -e "$tag^{commit}" 2>/dev/null; then
        skip "current updater with $tag source" "checkout lacks $tag"
        continue
    fi
    old_src="$SCRATCH/downgrade-source-$tag"; mkdir -p "$old_src"
    git -C "$REPO_ROOT" archive "$tag" install.sh VERSION lib skills commands/repo hooks/repo scripts/repo | tar -x -C "$old_src"
    tgt="$SCRATCH/downgrade-target-$tag"; new_target "$tgt"
    if [[ "$tag" == v0.27.5 ]]; then
        do_install "$RSRC" "$tgt" --skills=help --no-codex
        printf '%s\n' "$LOCAL_CMD_BODY" >"$tgt/.claude/commands/repo/remote.md"
        printf '%s\n' "$LOCAL_SH_BODY" >"$tgt/.claude/skills/repo/scripts/repo-remote.sh"
    else
        do_install "$RSRC" "$tgt" --skills=help
    fi
    mkdir -p "$tgt/.agents/skills/repo/references"
    cp "$SCRATCH/expected-reference" "$tgt/.agents/skills/repo/references/remote.md"
    before="$(tree_fingerprint "$tgt")"
    for mode in preview apply; do
        args=(--source "$old_src")
        [[ "$mode" != preview ]] || args+=(--dry-run)
        out="$(cd "$tgt" && HOME="$FAKE_HOME" bash "$tgt/$INSTALLED_RESYNC" "${args[@]}" 2>&1)"
        assert_eq "$tag source: $mode refuses unsafe cleanup" "1" "$?"
        assert_contains "$tag source: $mode explains how to retry" "$out" "Update the source clone"
        assert_eq "$tag source: $mode preserves all local bytes, metadata and updater" "$before" "$(tree_fingerprint "$tgt")"
    done
done

echo "-- #890: real pre-upgrade releases (v0.26.1 and v0.25.11) --"
if git -C "$REPO_ROOT" cat-file -e 'v0.26.1^{commit}' 2>/dev/null && \
   git -C "$REPO_ROOT" cat-file -e 'v0.25.11^{commit}' 2>/dev/null; then
    SRC_V261="$SCRATCH/src-v0261"; mkdir -p "$SRC_V261"
    git -C "$REPO_ROOT" archive v0.26.1 | tar -x -C "$SRC_V261"
    chmod +x "$SRC_V261/install.sh" "$SRC_V261/uninstall.sh" "$SRC_V261"/scripts/repo/*.sh 2>/dev/null || true

    SRC_V2511="$SCRATCH/src-v02511"; mkdir -p "$SRC_V2511"
    git -C "$REPO_ROOT" archive v0.25.11 | tar -x -C "$SRC_V2511"
    chmod +x "$SRC_V2511/install.sh" "$SRC_V2511/uninstall.sh" "$SRC_V2511"/scripts/repo/*.sh 2>/dev/null || true

    # 1. Consumer's installed-updater sequence from v0.26.1:
    #    Run 1 (v0.26.1's installed resync) advances metadata + drops remote from
    #    commands while leaving both Claude files; Run 2 (new installed resync)
    #    still recognizes and retires both authentic Claude files.
    V26_UPD="$SCRATCH/v261-installed-updater"; new_target "$V26_UPD"
    do_install "$SRC_V261" "$V26_UPD"
    assert_file "v0.26.1 full install ships remote.md" "$V26_UPD/.claude/commands/repo/remote.md"
    assert_file "v0.26.1 full install ships repo-remote.sh" "$V26_UPD/.claude/skills/repo/scripts/repo-remote.sh"
    assert_file "v0.26.1 full install ships marked repo-remote skill" "$V26_UPD/.agents/skills/repo-remote/SKILL.md"

    ( cd "$V26_UPD" && HOME="$FAKE_HOME" bash "$V26_UPD/$INSTALLED_RESYNC" --source "$RSRC" >/dev/null 2>&1 )
    assert_eq "v0.26.1 updater run 1 exits 0" "0" "$?"
    assert_file "v0.26.1 updater run 1 leaves remote.md on disk" "$V26_UPD/.claude/commands/repo/remote.md"
    assert_file "v0.26.1 updater run 1 leaves repo-remote.sh on disk" "$V26_UPD/.claude/skills/repo/scripts/repo-remote.sh"
    assert_not_contains "v0.26.1 updater run 1 drops remote from metadata commands" \
        "$(cat "$V26_UPD/.claude/skills/repo/install-metadata.json")" '"remote"'

    V26_DRY_OUT="$( cd "$V26_UPD" && HOME="$FAKE_HOME" bash "$V26_UPD/$INSTALLED_RESYNC" --dry-run --source "$RSRC" 2>&1 )"; V26_DRY_RC=$?
    V26_DRY_PATHS="$(extract_retired_paths "$V26_DRY_OUT")"
    V26_DRY_COUNT="$(extract_retired_count "$V26_DRY_OUT")"
    assert_eq "v0.26.1 updater run 2 dry-run exits 2" "2" "$V26_DRY_RC"
    assert_eq "v0.26.1 updater run 2 dry-run retires 2 Claude files" "2" "$V26_DRY_COUNT"
    assert_eq "v0.26.1 updater run 2 dry-run has no left-alone duplicates" "" "$(extract_left_alone_paths "$V26_DRY_OUT")"

    V26_APP_OUT="$( cd "$V26_UPD" && HOME="$FAKE_HOME" bash "$V26_UPD/$INSTALLED_RESYNC" --source "$RSRC" 2>&1 )"; V26_APP_RC=$?
    assert_eq "v0.26.1 updater run 2 apply exits 0" "0" "$V26_APP_RC"
    assert_eq "v0.26.1 updater run 2 apply matches dry-run path set" "$V26_DRY_PATHS" "$(extract_retired_paths "$V26_APP_OUT")"
    assert_eq "v0.26.1 updater run 2 apply matches dry-run count" "$V26_DRY_COUNT" "$(extract_retired_count "$V26_APP_OUT")"
    if [[ -e "$V26_UPD/.claude/commands/repo/remote.md" || -e "$V26_UPD/.claude/skills/repo/scripts/repo-remote.sh" ]]; then
        no "v0.26.1 updater run 2 removed both authentic Claude files"
    else
        ok "v0.26.1 updater run 2 removed both authentic Claude files"
    fi
    ( cd "$V26_UPD" && HOME="$FAKE_HOME" bash "$V26_UPD/$INSTALLED_RESYNC" --dry-run --source "$RSRC" >/dev/null 2>&1 )
    assert_eq "v0.26.1 updater run 3 dry-run exits 0 (clean)" "0" "$?"

    # The old updater uses the shared marker predicate to authorize stale
    # directory removal, before the new updater can report or honor the pin.
    V26_PIN="$SCRATCH/v261-pinned-skill"; new_target "$V26_PIN"
    do_install "$SRC_V261" "$V26_PIN"
    printf '\nconsumer customization\n\n' >>"$V26_PIN/$PIN_SKILL"
    cp "$V26_PIN/$PIN_SKILL" "$SCRATCH/expected-skill"
    printf '%s\n' "$PIN_SKILL" >"$V26_PIN/.claude/skills/repo/resync-ignore"
    for mode in preview apply; do
        args=(--source "$RSRC")
        expected_rc=0
        if [[ "$mode" == preview ]]; then args+=(--dry-run); expected_rc=2; fi
        out="$(cd "$V26_PIN" && HOME="$FAKE_HOME" bash "$V26_PIN/$INSTALLED_RESYNC" "${args[@]}" 2>&1)"
        assert_eq "v0.26.1 pinned skill: first $mode exit status" "$expected_rc" "$?"
        assert_not_contains "v0.26.1 pinned skill: first $mode excludes its stale directory" "$out" ".agents/skills/repo-remote/  (verb not in this install)"
        if cmp -s "$SCRATCH/expected-skill" "$V26_PIN/$PIN_SKILL"; then
            ok "v0.26.1 pinned skill: first $mode preserves the customized bytes"
        else
            no "v0.26.1 pinned skill: first $mode preserves the customized bytes"
        fi
    done

    # 2. Distinct v0.26.1 full targets: direct reinstall and direct current resync.
    V26_IN="$SCRATCH/v261-reinstall"; new_target "$V26_IN"
    do_install "$SRC_V261" "$V26_IN"
    do_install "$RSRC" "$V26_IN"
    for f in .claude/commands/repo/remote.md .claude/skills/repo/scripts/repo-remote.sh .agents/skills/repo-remote; do
        if [[ -e "$V26_IN/$f" ]]; then no "v0.26.1 reinstall removed $f"; else ok "v0.26.1 reinstall removed $f"; fi
    done

    V26_RS="$SCRATCH/v261-resync"; new_target "$V26_RS"
    do_install "$SRC_V261" "$V26_RS"
    run_resync "$V26_RS" --dry-run --source "$RSRC"
    V26_RS_DRY_PATHS="$(extract_retired_paths "$RS_OUT")"
    V26_RS_DRY_COUNT="$(extract_retired_count "$RS_OUT")"
    assert_eq "v0.26.1 resync dry-run exits 2" "2" "$RS_RC"
    assert_eq "v0.26.1 resync dry-run retires 3 paths" "3" "$V26_RS_DRY_COUNT"
    run_resync "$V26_RS" --source "$RSRC"
    assert_eq "v0.26.1 resync apply exits 0" "0" "$RS_RC"
    assert_eq "v0.26.1 resync apply matches dry-run path set" "$V26_RS_DRY_PATHS" "$(extract_retired_paths "$RS_OUT")"
    assert_eq "v0.26.1 resync apply matches dry-run count" "$V26_RS_DRY_COUNT" "$(extract_retired_count "$RS_OUT")"
    run_resync "$V26_RS" --dry-run --source "$RSRC"
    assert_eq "v0.26.1 resync next dry-run exits 0" "0" "$RS_RC"

    # 3. Filtered v0.26.1 --skills=help install (shipped repo-remote.sh even though
    #    metadata listed only help): both resync and reinstall retire it cleanly.
    V26_FILT_RS="$SCRATCH/v261-filt-resync"; new_target "$V26_FILT_RS"
    do_install "$SRC_V261" "$V26_FILT_RS" --skills=help
    assert_file "v0.26.1 --skills=help shipped repo-remote.sh" "$V26_FILT_RS/.claude/skills/repo/scripts/repo-remote.sh"
    if [[ -e "$V26_FILT_RS/.claude/commands/repo/remote.md" ]]; then
        no "v0.26.1 --skills=help did not ship remote.md"
    else
        ok "v0.26.1 --skills=help did not ship remote.md"
    fi
    run_resync "$V26_FILT_RS" --dry-run --source "$RSRC"
    assert_eq "v0.26.1 --skills=help resync dry-run retires 1 path" "1" "$(extract_retired_count "$RS_OUT")"
    run_resync "$V26_FILT_RS" --source "$RSRC"
    assert_eq "v0.26.1 --skills=help resync apply retires 1 path" "1" "$(extract_retired_count "$RS_OUT")"
    if [[ -e "$V26_FILT_RS/.claude/skills/repo/scripts/repo-remote.sh" ]]; then
        no "v0.26.1 --skills=help resync removed repo-remote.sh"
    else
        ok "v0.26.1 --skills=help resync removed repo-remote.sh"
    fi

    V26_FILT_IN="$SCRATCH/v261-filt-reinstall"; new_target "$V26_FILT_IN"
    do_install "$SRC_V261" "$V26_FILT_IN" --skills=help
    do_install "$RSRC" "$V26_FILT_IN" --skills=help
    if [[ -e "$V26_FILT_IN/.claude/skills/repo/scripts/repo-remote.sh" ]]; then
        no "v0.26.1 --skills=help reinstall removed repo-remote.sh"
    else
        ok "v0.26.1 --skills=help reinstall removed repo-remote.sh"
    fi

    # Upgrade a filter that actually selected the retired verb. Pins keep local
    # bytes but the selection in both metadata copies and the router must shrink.
    for disposition in retired pinned; do
        tgt="$SCRATCH/v261-selected-$disposition"; new_target "$tgt"
        do_install "$SRC_V261" "$tgt" --skills=help,remote
        cmd_rel=.claude/commands/repo/remote.md
        skill_rel=.agents/skills/repo-remote/SKILL.md
        if [[ "$disposition" == pinned ]]; then
            printf '%s\n' "$cmd_rel" "$skill_rel" >"$tgt/.claude/skills/repo/resync-ignore"
            for rel in "$cmd_rel" "$skill_rel"; do
                printf '\ncustom procedure\n\n' >>"$tgt/$rel"
                cp "$tgt/$rel" "$SCRATCH/expected-${rel##*/}"
            done
        fi
        updater="$tgt/$INSTALLED_RESYNC"
        (cd "$tgt" && HOME="$FAKE_HOME" bash "$updater" --source "$RSRC" >/dev/null 2>&1)
        assert_eq "selected remote ($disposition): first installed update succeeds" 0 "$?"
        for mode in preview apply; do
            args=(--source "$RSRC"); expected_rc=0
            if [[ "$mode" == preview ]]; then args+=(--dry-run); expected_rc=2; fi
            out="$(cd "$tgt" && HOME="$FAKE_HOME" bash "$updater" "${args[@]}" 2>&1)"
            assert_eq "selected remote ($disposition): $mode status" "$expected_rc" "$?"
            expected_action=pinned
            if [[ "$disposition" == retired ]]; then
                expected_action=removed
                [[ "$mode" == preview ]] && expected_action="would drop"
            fi
            for rel in "$cmd_rel" ".agents/skills/repo-remote/"; do
                actions="$(grep -F " $rel" <<<"$out" | sed -E 's/^[[:space:]]*//; s/[[:space:]]+\..*$//')"
                assert_eq "selected remote ($disposition): $mode gives $rel one disposition" "$expected_action" "$actions"
            done
        done
        for meta in .claude/skills/repo .agents/skills/repo; do
            assert_eq "selected remote ($disposition): $meta records only help" '["help"]' "$(jq -c .commands "$tgt/$meta/install-metadata.json")"
        done
        assert_not_contains "selected remote ($disposition): umbrella drops retired skill" "$(cat "$tgt/.agents/skills/repo/SKILL.md")" '$repo-remote'
        for rel in "$cmd_rel" "$skill_rel"; do
            if [[ "$disposition" == pinned ]]; then
                cmp -s "$SCRATCH/expected-${rel##*/}" "$tgt/$rel"
            else
                [[ ! -e "$tgt/$rel" ]]
            fi
            assert_eq "selected remote ($disposition): $rel $disposition as expected" 0 "$?"
        done
        (cd "$tgt" && HOME="$FAKE_HOME" bash "$updater" --dry-run --source "$RSRC" >/dev/null 2>&1)
        assert_eq "selected remote ($disposition): next preview is clean" 0 "$?"
    done

    # Exercise each migration writer with a pinned sibling beside a shipped
    # remote (formerly whole-directory deletion) and a local one (per-file).
    refs_rel=.agents/skills/repo/references
    for writer in updater reinstall; do
        for remote in shipped local; do
            tgt="$SCRATCH/v2511-pin-$writer-$remote"; new_target "$tgt"
            do_install "$SRC_V2511" "$tgt" --skills=help,tidy,remote
            printf '\ncustom tidy procedure\n\n' >>"$tgt/$refs_rel/tidy.md"
            cp "$tgt/$refs_rel/tidy.md" "$SCRATCH/expected-tidy"
            echo "$refs_rel/tidy.md" >"$tgt/.claude/skills/repo/resync-ignore"
            if [[ "$remote" == local ]]; then echo "$LOCAL_REF_BODY" >"$tgt/$refs_rel/remote.md"; fi
            if [[ "$writer" == updater ]]; then
                writer_args=("$tgt/$INSTALLED_RESYNC" --source "$RSRC")
                (cd "$tgt" && HOME="$FAKE_HOME" bash "${writer_args[@]}" >/dev/null 2>&1)
                assert_eq "legacy pin ($writer/$remote): first installed update succeeds" 0 "$?"
            else
                writer_args=("$RSRC/install.sh" -y '--skills=help,tidy' "$tgt")
            fi
            for mode in preview apply; do
                args=("${writer_args[@]}"); expected_rc=0
                if [[ "$mode" == preview ]]; then
                    args+=(--dry-run)
                    [[ "$writer" == updater ]] && expected_rc=2
                fi
                out="$(cd "$tgt" && HOME="$FAKE_HOME" bash "${args[@]}" 2>&1)"
                assert_eq "legacy pin ($writer/$remote): $mode status" "$expected_rc" "$?"
                assert_contains "legacy pin ($writer/$remote): $mode names the pin" "$out" "$refs_rel/tidy.md"
                assert_not_contains "legacy pin ($writer/$remote): $mode records a live pin" "$out" 'pin had no effect'
                assert_eq "legacy pin ($writer/$remote): $mode excludes the pin and its parent from removals" "" \
                    "$(grep -Ei '(would drop|removed|removes)[[:space:]]+[^ ]*/references/(tidy\.md)?([[:space:]]|$)' <<<"$out")"
                cmp -s "$SCRATCH/expected-tidy" "$tgt/$refs_rel/tidy.md"
                assert_eq "legacy pin ($writer/$remote): $mode preserves customized bytes" 0 "$?"
            done
            [[ ! -e "$tgt/$refs_rel/help.md" ]]
            assert_eq "legacy pin ($writer/$remote): unpinned sibling migrates" 0 "$?"
            if [[ "$remote" == local ]]; then
                assert_eq "legacy pin ($writer): local remote survives" "$LOCAL_REF_BODY" "$(cat "$tgt/$refs_rel/remote.md")"
            else
                [[ ! -e "$tgt/$refs_rel/remote.md" ]]
                assert_eq "legacy pin ($writer): shipped remote retires" 0 "$?"
            fi
        done
    done

    # 4. v0.25.11 (a release that actually shipped .agents/skills/repo/references/remote.md):
    #    both resync (preview matching apply) and reinstall retire all 4 paths cleanly.
    V25_RS="$SCRATCH/v2511-resync"; new_target "$V25_RS"
    do_install "$SRC_V2511" "$V25_RS"
    assert_file "v0.25.11 shipped umbrella references/remote.md" "$V25_RS/.agents/skills/repo/references/remote.md"
    run_resync "$V25_RS" --dry-run --source "$RSRC"
    V25_DRY_PATHS="$(extract_retired_paths "$RS_OUT")"
    V25_DRY_COUNT="$(extract_retired_count "$RS_OUT")"
    assert_eq "v0.25.11 resync dry-run exits 2" "2" "$RS_RC"
    assert_eq "v0.25.11 resync dry-run retires 4 paths" "4" "$V25_DRY_COUNT"
    assert_contains "v0.25.11 resync dry-run includes references/remote.md" "$V25_DRY_PATHS" ".agents/skills/repo/references/remote.md"
    run_resync "$V25_RS" --source "$RSRC"
    assert_eq "v0.25.11 resync apply exits 0" "0" "$RS_RC"
    assert_eq "v0.25.11 resync apply matches dry-run path set" "$V25_DRY_PATHS" "$(extract_retired_paths "$RS_OUT")"
    assert_eq "v0.25.11 resync apply matches dry-run count" "$V25_DRY_COUNT" "$(extract_retired_count "$RS_OUT")"
    for f in .claude/commands/repo/remote.md .claude/skills/repo/scripts/repo-remote.sh \
             .agents/skills/repo/references/remote.md .agents/skills/repo-remote; do
        if [[ -e "$V25_RS/$f" ]]; then no "v0.25.11 resync removed $f"; else ok "v0.25.11 resync removed $f"; fi
    done
    run_resync "$V25_RS" --dry-run --source "$RSRC"
    assert_eq "v0.25.11 resync next dry-run exits 0" "0" "$RS_RC"

    V25_IN="$SCRATCH/v2511-reinstall"; new_target "$V25_IN"
    do_install "$SRC_V2511" "$V25_IN"
    do_install "$RSRC" "$V25_IN"
    for f in .claude/commands/repo/remote.md .claude/skills/repo/scripts/repo-remote.sh \
             .agents/skills/repo/references/remote.md .agents/skills/repo-remote; do
        if [[ -e "$V25_IN/$f" ]]; then no "v0.25.11 reinstall removed $f"; else ok "v0.25.11 reinstall removed $f"; fi
    done
else
    skip "real v0.26.1 / v0.25.11 upgrade matrix" "shallow checkout lacks v0.26.1/v0.25.11 tags"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- repo#1306: a layout_version mismatch keeps warning until install.sh is re-run --"
LAY_SRC="$SCRATCH/lay-src"; LAY_TGT="$SCRATCH/lay-tgt"
new_source "$LAY_SRC"; new_target "$LAY_TGT"
do_install "$LAY_SRC" "$LAY_TGT"
SRC_LAYOUT="$(sed -n 's/^REPO_SKILLS_LAYOUT_VERSION=\([0-9][0-9]*\).*/\1/p' "$LAY_SRC/lib/metadata.sh")"
OLD_LAYOUT=$((SRC_LAYOUT - 1))
LAY_META="$LAY_TGT/.claude/skills/repo/install-metadata.json"
LAY_CODEX_META="$LAY_TGT/.agents/skills/repo/install-metadata.json"
layout_of() { sed -n 's/.*"layout_version": *\([0-9][0-9]*\).*/\1/p' "$1"; }
for m in "$LAY_META" "$LAY_CODEX_META"; do
    [[ -f "$m" ]] && sed "s/\"layout_version\": *[0-9][0-9]*/\"layout_version\": $OLD_LAYOUT/" "$m" >"$m.new" && mv "$m.new" "$m"
done
echo "9.9.9" >"$LAY_SRC/VERSION"
git -C "$LAY_SRC" -c user.email=t@example.com -c user.name=Test commit -qam "bump" >/dev/null 2>&1

# Fail the Claude rewrite's temp allocation and the Codex rewrite's sed.
# Neither failure may publish even part of the new release metadata.
LAY_BIN="$SCRATCH/lay-bin"
mkdir -p "$LAY_BIN"
LAY_MKTEMP="$(command -v mktemp)"
LAY_SED="$(command -v sed)"
export LAY_MKTEMP LAY_SED
cat >"$LAY_BIN/mktemp" <<'EOF'
#!/bin/sh
case "$1" in */.claude/skills/repo/.install-metadata.*.XXXXXX) exit 1 ;; esac
exec "$LAY_MKTEMP" "$@"
EOF
cat >"$LAY_BIN/sed" <<'EOF'
#!/bin/sh
case "${2:-}" in */.agents/skills/repo/.install-metadata.*) exit 1 ;; esac
exec "$LAY_SED" "$@"
EOF
chmod +x "$LAY_BIN/mktemp" "$LAY_BIN/sed"
LAY_FAIL_TGT="$SCRATCH/lay-fail-tgt"
cp -R "$LAY_TGT" "$LAY_FAIL_TGT"
PATH="$LAY_BIN:$PATH" run_resync "$LAY_FAIL_TGT" --source "$LAY_SRC"
assert_eq "layout staging failure: content resync still exits 0" "0" "$RS_RC"
for surface in .claude .agents; do
    meta_rel="$surface/skills/repo/install-metadata.json"
    assert_contains "layout staging failure: warns for $surface" "$RS_OUT" \
        "Could not preserve layout_version in $meta_rel"
    cmp -s "$LAY_TGT/$meta_rel" "$LAY_FAIL_TGT/$meta_rel"
    assert_eq "layout staging failure: $surface metadata stays byte-identical" 0 "$?"
done
run_resync "$LAY_FAIL_TGT" --source "$LAY_SRC"
assert_contains "layout staging failure: the next resync still warns" "$RS_OUT" "Layout version differs"

printf '\nlocal drift\n' >>"$LAY_TGT/.claude/commands/repo/help.md"
run_resync "$LAY_TGT" --source "$LAY_SRC"
assert_eq "layout mismatch: first resync still exits 0" "0" "$RS_RC"
assert_contains "layout mismatch: first resync warns" "$RS_OUT" "Layout version differs"
assert_contains "layout mismatch: warning says the stamp was left unchanged" "$RS_OUT" "intentionally left"
assert_contains "layout mismatch: contents still refreshed" "$RS_OUT" "synced    .claude/commands/repo/help.md"
assert_eq "layout mismatch: installed layout_version is kept" "$OLD_LAYOUT" "$(layout_of "$LAY_META")"
assert_contains "layout mismatch: version is still restamped" "$(cat "$LAY_META")" '"version": "9.9.9"'
assert_eq "layout mismatch: Codex layout_version is kept" "$OLD_LAYOUT" "$(layout_of "$LAY_CODEX_META")"
assert_contains "layout mismatch: Codex version is still restamped" "$(cat "$LAY_CODEX_META")" '"version": "9.9.9"'

run_resync "$LAY_TGT" --source "$LAY_SRC"
assert_eq "layout mismatch: second resync exits 0" "0" "$RS_RC"
assert_contains "layout mismatch: second resync warns again" "$RS_OUT" "Layout version differs"
assert_eq "layout mismatch: layout_version still kept after two resyncs" "$OLD_LAYOUT" "$(layout_of "$LAY_META")"

do_install "$LAY_SRC" "$LAY_TGT" --no-codex
assert_eq "Claude-only reinstall updates Claude" "$SRC_LAYOUT" "$(layout_of "$LAY_META")"
assert_eq "Claude-only reinstall leaves Codex behind" "$OLD_LAYOUT" "$(layout_of "$LAY_CODEX_META")"
for pass in 1 2; do
    run_resync "$LAY_TGT" --source "$LAY_SRC"
    assert_eq "Claude-only reinstall: resync $pass exits 0" "0" "$RS_RC"
    assert_contains "Claude-only reinstall: resync $pass warns for Codex" "$RS_OUT" "Layout version differs (.agents/skills/repo/install-metadata.json"
    assert_eq "Claude-only reinstall: resync $pass keeps Claude current" "$SRC_LAYOUT" "$(layout_of "$LAY_META")"
    assert_eq "Claude-only reinstall: resync $pass keeps the old Codex layout" "$OLD_LAYOUT" "$(layout_of "$LAY_CODEX_META")"
done

do_install "$LAY_SRC" "$LAY_TGT"
assert_eq "re-running install.sh stamps the source layout" "$SRC_LAYOUT" "$(layout_of "$LAY_META")"
assert_eq "re-running install.sh stamps the Codex layout" "$SRC_LAYOUT" "$(layout_of "$LAY_CODEX_META")"
run_resync "$LAY_TGT" --source "$LAY_SRC"
assert_not_contains "after install.sh the next resync is silent about layout" "$RS_OUT" "Layout version differs"
assert_eq "after install.sh the source layout stays stamped" "$SRC_LAYOUT" "$(layout_of "$LAY_META")"

# Fail only the layout lookup so the whole-file preflight can validate the metadata.
LAY_READ_BIN="$SCRATCH/lay-read-bin"
mkdir -p "$LAY_READ_BIN"
LAY_READER="$(command -v jq || command -v sed)"
export LAY_READER
cat >"$LAY_READ_BIN/${LAY_READER##*/}" <<'EOF'
#!/bin/sh
# jq takes the key as an argument. sed embeds the quoted key in its expression.
layout_query=false
for arg do
    case "$arg" in
        layout_version|s/*'"layout_version"'*) layout_query=true ;;
    esac
done
[ "$layout_query" = true ] || exec "$LAY_READER" "$@"
for arg do
    [ "$arg" != "${UNREADABLE_META:-}" ] || exit 1
    case "$arg" in
        "${PARTIAL_READ_DIR:-}"/.install-metadata.*.*) "$LAY_READER" "$@"; exit 1 ;;
    esac
done
exec "$LAY_READER" "$@"
EOF
chmod +x "$LAY_READ_BIN/${LAY_READER##*/}"
echo "9.9.10" >"$LAY_SRC/VERSION"
for surface in .claude .agents; do
    lay_read_tgt="$SCRATCH/lay-read-${surface#.}"
    cp -R "$LAY_TGT" "$lay_read_tgt"
    rel="$surface/skills/repo/install-metadata.json"
    sibling=.claude
    [[ "$surface" == .claude ]] && sibling=.agents
    # Only the unreadable copy is behind. Its sibling cannot supply its layout.
    old_meta="$SCRATCH/old-${surface#.}.json"
    sed "s/\"layout_version\": $SRC_LAYOUT/\"layout_version\": $OLD_LAYOUT/" "$LAY_TGT/$rel" >"$old_meta"
    cp "$old_meta" "$lay_read_tgt/$rel"
    UNREADABLE_META="$lay_read_tgt/$rel" PATH="$LAY_READ_BIN:$PATH" run_resync "$lay_read_tgt" --source "$LAY_SRC"
    assert_eq "unreadable $surface layout: content resync exits 0" 0 "$RS_RC"
    assert_contains "unreadable $surface layout: warns for the skipped file" "$RS_OUT" \
        "Could not determine layout_version for $rel"
    cmp -s "$old_meta" "$lay_read_tgt/$rel"
    assert_eq "unreadable $surface layout: installed bytes preserved" 0 "$?"
    assert_contains "unreadable $surface layout: readable sibling refreshed" \
        "$(cat "$lay_read_tgt/$sibling/skills/repo/install-metadata.json")" '"version": "9.9.10"'
    run_resync "$lay_read_tgt" --source "$LAY_SRC"
    assert_contains "readable again: warns about the original $surface layout" "$RS_OUT" \
        "Layout version differs ($rel records $OLD_LAYOUT,"
    assert_eq "readable again: old $surface layout retained" "$OLD_LAYOUT" "$(layout_of "$lay_read_tgt/$rel")"
done

# A readable legacy Codex stamp can borrow the Claude layout only when it is known.
legacy_tgt="$SCRATCH/lay-legacy"
cp -R "$LAY_TGT" "$legacy_tgt"
legacy_claude="$legacy_tgt/.claude/skills/repo/install-metadata.json"
legacy_codex="$legacy_tgt/.agents/skills/repo/install-metadata.json"
cp "$SCRATCH/old-claude.json" "$legacy_claude"
sed '/"layout_version":/d' "$LAY_CODEX_META" >"$legacy_codex"
cp "$legacy_codex" "$SCRATCH/legacy-codex.json"
UNREADABLE_META="$legacy_claude" PATH="$LAY_READ_BIN:$PATH" run_resync "$legacy_tgt" --source "$LAY_SRC"
cmp -s "$SCRATCH/legacy-codex.json" "$legacy_codex"
assert_eq "legacy Codex stamp waits for a readable Claude layout" 0 "$?"
# A parser can emit the expected number before reporting a failed staged read.
PARTIAL_READ_DIR="${legacy_codex%/*}" PATH="$LAY_READ_BIN:$PATH" run_resync "$legacy_tgt" --source "$LAY_SRC"
cmp -s "$SCRATCH/legacy-codex.json" "$legacy_codex"
assert_eq "failed staged verification preserves the installed bytes" 0 "$?"
run_resync "$legacy_tgt" --source "$LAY_SRC"
assert_eq "legacy Codex stamp inherits the readable Claude layout" "$OLD_LAYOUT" "$(layout_of "$legacy_codex")"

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
