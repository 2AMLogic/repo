#!/usr/bin/env bash
# Compare loom-guard with the bash guard over the bash guard's own fixtures
# (repo#1628). Its output is the evidence for, or against, making the Rust
# engine the default; docs/guard-shadow-comparison.md records one run.
#
# Usage: scripts/guard-shadow-corpus.sh <loom-guard binary> <new output dir> [suite...]
#
# The suites run unchanged against a throwaway copy of this repository, where
# guard-destructive.sh carries a recorder: it returns the configured hook output
# to the suite, captures the Bash baseline, then asks loom-guard about the
# same payload, in the same environment and while the fixture still exists,
# under two policies:
#   shipped   the release's own rule modes
#   enforced  every rule at its own action (REPO_GUARD_MODE_<ID>=ask|deny),
#             the strictest policy a wrapper could switch on from outside
# A fixture that breaks the guard on purpose sets GUARD_SHADOW_FAULT=1 on that
# call, which leaves it out of the counts. A startup file alone does not.
# The recorder sits in the hook's own file, not in a stand-in for it, because
# the suites also read functions out of that file.
# Nothing here is installed into a consumer repository.
set -euo pipefail

[[ $# -ge 2 ]] || { echo "usage: $0 <loom-guard> <new output dir> [suite...]" >&2; exit 2; }
BIN="$(cd "$(dirname -- "$1")" && pwd)/$(basename -- "$1")"
[[ -f "$BIN" && -x "$BIN" ]] || { echo "not executable: $1" >&2; exit 2; }
# Claim a fresh output directory atomically, including concurrent invocations.
mkdir -p "$(dirname -- "$2")"
mkdir "$2" || { echo "could not create new output directory: $2" >&2; exit 2; }
mkdir "$2/records" "$2/suites"
OUT="$(cd "$2" && pwd)"
shift 2
ROOT="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ $# -gt 0 ]]; then
    SUITES=("$@")
else
    SUITES=(
        test-guard-destructive.sh
        test-guard-destructive-force-scope.sh
        test-guard-destructive-primary-checkout.sh
        test-guard-destructive-filesink-heredoc.sh
        test-guard-destructive-reason-assert.sh
        test-guard-engine-heredoc-confinement.sh
    )
fi

# The pinned release's rules that ship in log mode, as <env suffix>=<action>
# (src/rules.rs). The catastrophic tier already enforces. Re-read the table
# when the pin moves: a rule missing here stays in log mode under "enforced".
SHIPPED=""
ENFORCE=""
for _r in \
    CATASTROPHIC_GH_REPO_ARCHIVE=deny CATASTROPHIC_CURL_PIPE_SHELL=deny CATASTROPHIC_FORK_BOMB=deny \
    CATASTROPHIC_AWS_S3_RM_RECURSIVE=deny CATASTROPHIC_AWS_S3_RB=deny CATASTROPHIC_CFN_DELETE_STACK=deny \
    CATASTROPHIC_DOCKER_SYSTEM_PRUNE=deny RM_PROTECTED_PATH=deny RM_SCOPE_OUTSIDE_REPO=deny \
    RM_SCOPE_UNRESOLVED_VAR=deny FORCE_OP_ALL=ask FORCE_OP_PROTECTED=ask FORCE_OP_DETACHED=ask \
    ASK_GIT_CLEAN=ask ASK_GIT_CHECKOUT_DOT=ask ASK_GIT_RESTORE_DOT=ask GIT_READ_TREE=deny \
    STASH_SCOPE_MAIN_CHECKOUT=ask STASH_SCOPE_WORKTREE_COLLISION=ask STASH_SCOPE_UNKNOWN_CWD=ask \
    STASH_SCOPE_WORKTREE_CREATE=deny PRIMARY_CHECKOUT_MUTATION_COMMIT=deny \
    PRIMARY_CHECKOUT_MUTATION_SWITCH=deny PRIMARY_CHECKOUT_MUTATION_CHECKOUT=deny \
    PRIMARY_CHECKOUT_MUTATION_GH_PR_CHECKOUT=deny WORKTREE_WRITE_CONFINEMENT=deny \
    WORKTREE_WRITE_CONFINEMENT_PEER=deny WORKTREE_WRITE_CONFINEMENT_UNRESOLVED_VAR=deny \
    WORKTREE_WRITE_CONFINEMENT_OPAQUE_HEREDOC=deny ASK_GH_RELEASE_DELETE=ask ASK_AWS_IAM_DELETE=ask \
    ASK_KUBECTL_DELETE=ask ASK_KUBECTL_ROLLOUT_RESTART=ask ASK_KUBECTL_DRAIN=ask ASK_SKY_DOWN=ask \
    ASK_SKY_STOP=ask ASK_SYSTEMCTL=ask ASK_PRINTENV_SECRET=ask ASK_AWS_CREDENTIALS_READ=ask \
    ASK_SSH_KEY_READ=ask CLOUD_CLI_AWS=ask CLOUD_CLI_AWS_S3=ask CLOUD_CLI_DOCKER=ask \
    CLOUD_DELETE_ASK=ask LIFECYCLE=deny SQL_DDL=deny SQL_DELETE_NO_WHERE=deny \
    REVERSIBLE_GH_PR_CLOSE=ask REVERSIBLE_GH_ISSUE_CLOSE=ask REVERSIBLE_GH_LABEL_DELETE=ask \
    GH_COMMENT_BODY_LITERAL_AT=deny GH_EDIT_BODY_LITERAL_AT=deny GH_API_RAWFIELD_BODY_LITERAL_AT=deny \
    LOOM_GH_PR_MERGE_REDIRECT=deny CARGO_CLEAN_SCOPE_OUTSIDE_REPO=deny; do
    SHIPPED="$SHIPPED REPO_GUARD_MODE_${_r%=*}=log"
    ENFORCE="$ENFORCE REPO_GUARD_MODE_$_r"
done

if [[ -n "$(printf '%s\n' "${SUITES[@]}" | sort | uniq -d)" ]]; then
    echo "each suite must be selected once" >&2
    exit 2
fi
for suite in "${SUITES[@]}"; do
    [[ "$suite" != */* && -f "$ROOT/hooks/repo/tests/$suite" ]] || { echo "missing suite: $suite" >&2; exit 1; }
done

# Use the output directory for the checkout. Place it outside TMPDIR to
# exercise the distinction between primary-checkout and scratch writes.
COPY="$(mktemp -d "$OUT/checkout.XXXXXXXX")"
trap 'rm -rf "$COPY"' EXIT
(cd "$ROOT" && git ls-files -z | tar -cf - --null -T -) | tar -xf - -C "$COPY"
for suite in "${SUITES[@]}"; do cp "$ROOT/hooks/repo/tests/$suite" "$COPY/hooks/repo/tests/$suite"; done
git -C "$COPY" init -q
git -C "$COPY" add -A
git -C "$COPY" -c user.email=shadow@example.com -c user.name=shadow commit -q -m copy

HOOKS="$COPY/hooks/repo"
HOOK="$HOOKS/guard-destructive.sh"
{
    head -n 1 "$ROOT/hooks/repo/guard-destructive.sh"
    # Only when executed, not when a suite sources the file, and only once.
    # shellcheck disable=SC2016  # expanded in the instrumented hook
    printf 'if [[ -z "${_SHADOW_INNER:-}" && "${BASH_SOURCE[0]:-}" == "$0" ]]; then\n'
    printf '_sbin=%q _srec=%q _sship=%q _senf=%q\n' "$BIN" "$OUT/records" "$SHIPPED" "$ENFORCE"
    cat <<'RECORDER'
dir=$(command -p mktemp -d "$_srec/${_SHADOW_SUITE:?}/r.XXXXXXXX") || {
    : >"$_srec/$_SHADOW_SUITE/recorder-failed"
    exit 1
}
command -p cat >"$dir/input" || exit 1
rc=0
_SHADOW_RECORD="$dir" _SHADOW_INNER=1 "${BASH:-bash}" "$0" "$@" <"$dir/input" >"$dir/bash" || rc=$?
command -p cat "$dir/bash"
# The instrumented hook flags a Rust/shadow selection at dispatch. Otherwise
# the response already came from Bash, so it can be reused without replaying
# side effects (some suites assert log counts and inject process failures).
bash_rc=$rc
if [[ -f "$dir/selected-rust" ]]; then
    bash_rc=0
    _SHADOW_INNER=1 REPO_GUARD_ENGINE=bash REPO_GUARD_DECISION_LOG=0 \
        "${BASH:-bash}" "$0" "$@" <"$dir/input" >"$dir/bash" 2>"$dir/bash.stderr" || bash_rc=$?
fi
shipped_rc=0
# shellcheck disable=SC2086
command -p env $_sship "$_sbin" --verdict <"$dir/input" >"$dir/shipped" 2>/dev/null || shipped_rc=$?
enforced_rc=0
# shellcheck disable=SC2086  # one assignment per word
command -p env $_senf "$_sbin" --verdict <"$dir/input" >"$dir/enforced" 2>/dev/null || enforced_rc=$?
printf '%s %s %s %s\n' "$bash_rc" "$shipped_rc" "$enforced_rc" "${GUARD_SHADOW_FAULT:+injected}" >"$dir/status"
exit "$rc"
fi
RECORDER
    # Only the throwaway hook sees this probe. Refuse to measure if the
    # dispatch site changes: a missing probe would mislabel Rust as Bash.
    # shellcheck disable=SC2016  # match the source line literally
    dispatch='if [[ "$GUARD_ENGINE" == rust || "$GUARD_ENGINE" == shadow ]]; then'
    [[ $(grep -Fxc "$dispatch" "$ROOT/hooks/repo/guard-destructive.sh") == 1 ]] || exit 1
    awk -v dispatch="$dispatch" 'NR > 1 { print }
        $0 == dispatch { print "    if [[ -n \"${_SHADOW_RECORD:-}\" ]]; then : >\"$_SHADOW_RECORD/selected-rust\"; fi" }
    ' "$ROOT/hooks/repo/guard-destructive.sh"
} >"$HOOK"

# Use the same four independent partitions of the largest suite as CI. Keep
# a status and a record directory per partition so partial runs cannot pass.
run_suite() (
    local suite="$1" job="$2" rc=0 name
    shift 2
    # The suites supply their own configuration. Ambient overrides can change
    # both the baseline and fixture assertions (e.g. LOOM_GUARD_STASH_SCOPE).
    for name in ${!LOOM_GUARD_@} ${!REPO_GUARD_@}; do unset "$name"; done
    unset REPO_FORCE_SCOPE LOOM_FORCE_SCOPE REPO_RM_SCOPE LOOM_RM_SCOPE \
        LOOM_WORKTREE_ROOT LOOM_WORKTREE_PATH LOOM_WORKSPACE LOOM_SWEEP_ID LOOM_ROLE \
        CLAUDE_PROJECT_DIR BASH_ENV GUARD_SHADOW_FAULT
    mkdir "$OUT/records/$job"
    echo "running $job" >&2
    _SHADOW_SUITE="$job" "${BASH:-bash}" "$HOOKS/tests/$suite" "$@" >"$OUT/suites/$job.log" 2>&1 || rc=$?
    echo "$rc" >"$OUT/suites/$job.status"
    echo "$job exited $rc" >&2
)

jobs=()
for suite in "${SUITES[@]}"; do
    if [[ "$suite" == test-guard-destructive.sh ]]; then
        for part in 1 2 3 4; do
            job="$suite.part-$part"
            jobs+=("$job")
            run_suite "$suite" "$job" --part "$part" &
        done
    else
        jobs+=("$suite")
        run_suite "$suite" "$suite"
    fi
done
wait
python3 "$ROOT/scripts/guard-shadow-summary.py" "$OUT" "${jobs[@]}" | tee "$OUT/summary.txt"
