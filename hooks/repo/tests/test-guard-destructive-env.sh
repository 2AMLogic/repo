#!/usr/bin/env bash
# Exercise the guard harness with the settings a dispatched session can export.
set -euo pipefail

TESTS_DIR="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export REPO_GUARD_CARGO_CLEAN=1 LOOM_GUARD_CARGO_CLEAN=1
export REPO_GUARD_STASH_SCOPE=1 LOOM_GUARD_STASH_SCOPE=1
export REPO_GUARD_DECISION_LOG=1 LOOM_SWEEP_ID=test
export LOOM_GUARD_OVERRIDE=./guard-probe
export LOOM_GUARD_PERF_STRICT=1 LOOM_GUARD_PERF_MAX_MS=321

# shellcheck source=lib/guard-destructive-harness.sh
. "$TESTS_DIR/lib/guard-destructive-harness.sh"
# shellcheck source=../../../commands/repo/tests/lib/assert.sh
. "$TESTS_DIR/../../../commands/repo/tests/lib/assert.sh"

# Report only the variables under test, as seen by the selected guard.
cd "$TEST_REPO"
cat > guard-probe <<'PROBE'
#!/usr/bin/env bash
cat >/dev/null
printf '%s %s %s %s\n' \
    "${REPO_GUARD_CARGO_CLEAN-unset}" "${LOOM_GUARD_CARGO_CLEAN-unset}" \
    "${REPO_GUARD_STASH_SCOPE-unset}" "${LOOM_GUARD_STASH_SCOPE-unset}"
PROBE
chmod +x guard-probe

baseline=$(run_guard 'git status')
overridden=$(run_guard_env LOOM_GUARD_CARGO_CLEAN=0 'cargo clean')
cd "$TESTS_DIR"

assert_eq "selected guard inherits neither prefix of the Cargo and stash settings" \
    "unset unset unset unset" "$baseline"
assert_eq "a per-case override reaches the selected guard" \
    "unset 0 unset unset" "$overridden"
assert_eq "decision logging and agent markers are cleared" \
    "unset unset" "${REPO_GUARD_DECISION_LOG-unset} ${LOOM_SWEEP_ID-unset}"
assert_eq "performance controls survive the reset" \
    "1 321" "${LOOM_GUARD_PERF_STRICT-unset} ${LOOM_GUARD_PERF_MAX_MS-unset}"

print_summary
