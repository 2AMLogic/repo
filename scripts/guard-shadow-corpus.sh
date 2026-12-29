#!/usr/bin/env bash
# Compare loom-guard with the bash guard over the bash guard's own fixtures
# (repo#1628). Its output is the evidence for, or against, making the Rust
# engine the default; docs/guard-shadow-comparison.md records one run.
#
# Usage: scripts/guard-shadow-corpus.sh <loom-guard binary> <new output dir> [suite...]
#
# The suites run unchanged against a throwaway copy of this repository, where
# guard-destructive.sh carries a recorder above its own code: it runs the bash
# guard and hands its output back byte for byte, then asks loom-guard about the
# same payload, in the same environment and while the fixture still exists,
# under two policies:
#   shipped   the release's own rule modes
#   enforced  every rule at its own action (REPO_GUARD_MODE_<ID>=ask|deny),
#             the strictest policy a wrapper could switch on from outside
# The recorder sits in the hook's own file, not in a stand-in for it, because
# the suites also read functions out of that file.
# Nothing here is installed into a consumer repository.
set -euo pipefail

[[ $# -ge 2 ]] || { echo "usage: $0 <loom-guard> <new output dir> [suite...]" >&2; exit 2; }
BIN="$(cd "$(dirname -- "$1")" && pwd)/$(basename -- "$1")"
[[ -x "$BIN" ]] || { echo "not executable: $1" >&2; exit 2; }
[[ ! -e "$2" ]] || { echo "output dir exists: $2" >&2; exit 2; }
mkdir -p "$2/records" "$2/suites"
OUT="$(cd "$2" && pwd)"
shift 2
ROOT="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

SUITES=("$@")
[[ ${#SUITES[@]} -gt 0 ]] || SUITES=(
    test-guard-destructive.sh
    test-guard-destructive-force-scope.sh
    test-guard-destructive-primary-checkout.sh
    test-guard-destructive-filesink-heredoc.sh
    test-guard-destructive-reason-assert.sh
    test-guard-engine-heredoc-confinement.sh
)

# The pinned release's rules that ship in log mode, as <env suffix>=<action>
# (src/rules.rs). The catastrophic tier already enforces. Re-read the table
# when the pin moves: a rule missing here stays in log mode under "enforced".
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
    ENFORCE="$ENFORCE REPO_GUARD_MODE_$_r"
done

COPY="$(mktemp -d)"
trap 'rm -rf "$COPY"' EXIT
(cd "$ROOT" && tar -cf - --exclude=./.git --exclude=./.loom --exclude=./node_modules .) | tar -xf - -C "$COPY"
git -C "$COPY" init -q
git -C "$COPY" add -A
git -C "$COPY" -c user.email=shadow@example.com -c user.name=shadow commit -q -m copy

HOOKS="$COPY/hooks/repo"
HOOK="$HOOKS/guard-destructive.sh"
JQ="$(command -v jq)"
{
    head -n 1 "$ROOT/hooks/repo/guard-destructive.sh"
    # Only when executed, not when a suite sources the file, and only once.
    printf 'if [[ -z "${_SHADOW_INNER:-}" && "${BASH_SOURCE[0]:-}" == "$0" ]]; then\n'
    printf '_sbin=%q _srec=%q _sjq=%q _senf=%q\n' "$BIN" "$OUT/records" "$JQ" "$ENFORCE"
    cat <<'RECORDER'
dir="$(command -p mktemp -d "$_srec/r.XXXXXXXX" 2>/dev/null)" || dir=""
if [[ -n "$dir" ]]; then
    command -p cat >"$dir/input"
    rc=0
    _SHADOW_INNER=1 "${BASH:-bash}" "$0" "$@" <"$dir/input" >"$dir/bash" || rc=$?
    command -p cat "$dir/bash"
    "$_sbin" --verdict <"$dir/input" >"$dir/shipped" 2>/dev/null || true
    # shellcheck disable=SC2086  # one assignment per word
    command -p env $_senf "$_sbin" --verdict <"$dir/input" >"$dir/enforced" 2>/dev/null || true
    "$_sjq" -cn --rawfile i "$dir/input" --rawfile b "$dir/bash" --rawfile s "$dir/shipped" \
        --rawfile e "$dir/enforced" --arg inject "${BASH_ENV:-}" '
        def j: try fromjson catch null;
        ($i|j) as $in | ($b|j) as $bo | ($s|j) as $so | ($e|j) as $eo |
        { command: ($in.tool_input.command? // null),
          injected: ($inject != ""),
          bash: ($bo.hookSpecificOutput.permissionDecision? // "allow"),
          bash_reason: (($bo.hookSpecificOutput.permissionDecisionReason? // "")[0:160]),
          shipped: ($so.decision? // "none"),
          enforced: ($eo.decision? // "none"), rule: ($eo.rule? // null),
          parse: ($eo.parse? // "none") }' >"$dir/record.json" 2>/dev/null || true
    exit "$rc"
fi
fi
RECORDER
    tail -n +2 "$ROOT/hooks/repo/guard-destructive.sh"
} >"$HOOK"

run_suite() {
    local rc=0
    echo "running $1" >&2
    "${BASH:-bash}" "$HOOKS/tests/$1" >"$OUT/suites/$1.log" 2>&1 || rc=$?
    echo "$1 exit $rc" >>"$OUT/suites/status"
    echo "  $1 exited $rc" >&2
}

# Two at a time at most: the first suite, by far the largest, runs beside the
# rest. A failing suite is reported and the comparison goes on; its log says
# whether the failure is the recorder's or the suite's own.
run_suite "${SUITES[0]}" &
for ((n = 1; n < ${#SUITES[@]}; n++)); do run_suite "${SUITES[n]}"; done
wait

find "$OUT/records" -name record.json -exec cat {} + >"$OUT/records.jsonl"

"$JQ" -rs '
    def rank: {"allow": 0, "ask": 1, "deny": 2, "none": 0}[.];
    [ .[] | select(.command != null) ] as $all |
    [ $all[] | select(.injected | not) ] as $r |
    [ $r[] | select(.bash != "allow") ] as $gated |
    def weaker(p): [ $gated[] | select((.[p]|rank) < (.bash|rank)) ];
    def stricter(p): [ $r[] | select((.[p]|rank) > (.bash|rank)) ];
    "evaluations: \($all|length) (\($all|length - ($r|length)) under fault injection, left out below)",
    "distinct commands: \([$r[].command]|unique|length)",
    "bash answered ask or deny: \($gated|length)",
    (("shipped", "enforced") as $p |
      "\($p): weaker than bash \(weaker($p)|length) (\([weaker($p)[].command]|unique|length) distinct commands), stricter than bash \(stricter($p)|length)")
' "$OUT/records.jsonl" | tee "$OUT/summary.txt"
cat "$OUT/suites/status" | tee -a "$OUT/summary.txt"

"$JQ" -rs '
    def rank: {"allow": 0, "ask": 1, "deny": 2, "none": 0}[.];
    [ .[] | select(.command != null and (.injected | not) and (.enforced|rank) < (.bash|rank)) ]
    | unique_by([.command, .bash]) | .[] | tojson
' "$OUT/records.jsonl" >"$OUT/weaker-enforced.jsonl"
