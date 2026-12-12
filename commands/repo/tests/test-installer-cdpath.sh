#!/usr/bin/env bash
# Installer-side CDPATH immunity (repo#926) — install.sh, uninstall.sh,
# scripts/repo/resync-installed.sh and scripts/version.sh each turn a relative
# operand into an absolute path with `cd "<dir>" && pwd`.
#
# Usage: ./commands/repo/tests/test-installer-cdpath.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# WHY THIS FILE EXISTS: bash consults CDPATH for a cd operand that begins with
# none of `/`, `.` or `..`. It enters the first same-named directory on that
# path AND echoes the directory it entered, so under an exported CDPATH each
# capture came back as the decoy's path, twice, joined by a newline:
# `install.sh proj` offered to install into <decoy>/proj,
# `resync-installed.sh --target proj` reported "No Repo Skills install found"
# for a repo that has one, and `scripts/version.sh` could not open its own
# VERSION file. The guard fixed the same class for its own lookups in repo#907
# (PR #912) and recorded that these call sites were not audited.
#
# Each case exports CDPATH to the script under test only — an env assignment on
# that one invocation, never the suite's own shell — pointing at a decoy that
# holds a same-named child of the directory the operator means, and asserts the
# script names the real one and never the decoy. Every mode exercised is
# non-mutating (`--dry-run`, uninstall.sh's nothing-installed exit, and
# `version.sh print`), so the suite fails on an unfixed tree without having
# written anything into either directory. A CONTROL case first proves the
# exported CDPATH really does redirect an unprotected cd under the running
# bash; without it the cases below could pass for a reason unrelated to the
# fix.
#
# Structured like the sibling suites: pure bash, no framework, PASS/FAIL/TOTAL
# counters and a summary block. `pnpm test` delegates to this file via
# hooks/repo/tests/run.sh, so it also runs in the macOS CI job (bash 3.2, BSD
# userland); accordingly this file sticks to bash 3.2 (no mapfile/associative
# arrays) and system awk/sed.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"
UNINSTALL_SH="$REPO_ROOT/uninstall.sh"
RESYNC_SH="$REPO_ROOT/scripts/repo/resync-installed.sh"
VERSION_SH="$REPO_ROOT/scripts/version.sh"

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

for script in "$INSTALL_SH" "$UNINSTALL_SH" "$RESYNC_SH" "$VERSION_SH"; do
    if [[ ! -f "$script" ]]; then
        echo "FATAL: script under test not found at $script" >&2
        exit 1
    fi
done

SCRATCH="$(mktemp -d)" || exit 1
SCRATCH="$(CDPATH= cd -- "$SCRATCH" && pwd -P)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

FAKE_HOME="$SCRATCH/home"
# The CDPATH value. cd takes the FIRST same-named directory on the path, so a
# single decoy holding a child of every name used below captures all of them.
DECOY="$SCRATCH/decoy"
# Where the scripts under test are run from: its children are the directories
# the operator means.
WORK="$SCRATCH/work"
mkdir -p "$FAKE_HOME" "$WORK"

# proj: an ordinary consumer repo — the target of the install.sh and resync
# cases. bare: never installed into, so uninstall.sh takes its
# nothing-to-remove exit there.
REAL_PROJ="$WORK/proj"
REAL_BARE="$WORK/bare"
mkdir -p "$DECOY/proj" "$DECOY/bare" "$REAL_BARE"
git_fixture_init "$REAL_PROJ"

# run <cwd> <bash args...> -> OUT (stdout+stderr), RC
# One invocation under test. stdin is closed so a confirmation can never block
# on a TTY; HOME is the scratch one and there is no global git config. The
# decoy is exported to that process alone as CDPATH.
OUT=""; RC=0
run() {
    local cwd="$1"; shift
    OUT="$(cd "$cwd" && HOME="$FAKE_HOME" GIT_CONFIG_GLOBAL=/dev/null CDPATH="$DECOY" bash "$@" 2>&1 </dev/null)"
    RC=$?
}

echo "installer-side CDPATH immunity test suite"
echo "=========================================="

# ---------------------------------------------------------------------------
echo ""
echo "-- control: the exported CDPATH redirects an unprotected cd --"
# If this ever fails, the cases below pass for a reason unrelated to the fix (a
# bash that stopped consulting CDPATH, or a misbuilt decoy) — say so here rather
# than let them pass vacuously.
run "$WORK" -c 'cd proj && pwd'
assert_contains "CONTROL: an unprotected cd lands in the CDPATH decoy" "$OUT" "$DECOY/proj"
assert_not_contains "CONTROL: an unprotected cd never reaches the real directory" "$OUT" "$REAL_PROJ"

# ---------------------------------------------------------------------------
echo ""
echo "-- install.sh --dry-run <relative-target> --"
# -y so the not-a-git-repository confirmation the decoy triggers on an unfixed
# tree cannot block: --dry-run exits before anything is written either way.
run "$WORK" "$INSTALL_SH" --dry-run -y proj
assert_eq "install.sh --dry-run exits 0" "0" "$RC"
assert_contains "install.sh --dry-run plans its writes under the real target" \
    "$OUT" "$REAL_PROJ/.claude/skills/repo/SKILL.md"
assert_not_contains "install.sh --dry-run never names the CDPATH decoy" "$OUT" "$DECOY"

# ---------------------------------------------------------------------------
echo ""
echo "-- scripts/repo/resync-installed.sh --dry-run --target <relative-target> --"
# resync refreshes an existing install, so the real target gets one first — by
# ABSOLUTE path, which no CDPATH can redirect.
run "$WORK" "$INSTALL_SH" -y "$REAL_PROJ"
assert_eq "fixture: install.sh -y <absolute-target> exits 0" "0" "$RC"
run "$WORK" "$RESYNC_SH" --dry-run --target proj
assert_eq "resync-installed.sh --dry-run exits 0" "0" "$RC"
assert_contains "resync-installed.sh --dry-run reports on the real target" "$OUT" "$REAL_PROJ"
assert_not_contains "resync-installed.sh --dry-run never names the CDPATH decoy" "$OUT" "$DECOY"

# ---------------------------------------------------------------------------
echo ""
echo "-- uninstall.sh <relative-target> --"
# uninstall.sh has no --dry-run. A target with nothing installed is its
# non-mutating exit, and neither `bare` here has an install, so nothing can be
# removed whichever of the two the script resolves to.
run "$WORK" "$UNINSTALL_SH" bare
assert_eq "uninstall.sh on a target with no install exits 0" "0" "$RC"
assert_contains "uninstall.sh names the real target as the one with no install" \
    "$OUT" "No Repo Skills install found in $REAL_BARE"
assert_not_contains "uninstall.sh never names the CDPATH decoy" "$OUT" "$DECOY"

# ---------------------------------------------------------------------------
echo ""
echo "-- scripts/version.sh, run as scripts/version.sh --"
# ROOT comes from "$(dirname "$0")/..", so with $0 the relative
# scripts/version.sh the operand is scripts/.. — a bare name like any other,
# resolved through the decoy's own scripts/ directory. The REAL script is
# copied to that path in a scratch tree with its own VERSION, so `print` is
# exercised exactly as a developer types it and never reads the real repo's.
VS_ROOT="$SCRATCH/version-tree"
VS_VER="7.7.7"
mkdir -p "$VS_ROOT/scripts" "$DECOY/scripts"
cp "$VERSION_SH" "$VS_ROOT/scripts/version.sh"
chmod +x "$VS_ROOT/scripts/version.sh"
printf '%s\n' "$VS_VER" > "$VS_ROOT/VERSION"
run "$VS_ROOT" scripts/version.sh print
assert_eq "scripts/version.sh print exits 0" "0" "$RC"
assert_eq "scripts/version.sh print reports its own tree's VERSION" "$VS_VER" "$OUT"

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
