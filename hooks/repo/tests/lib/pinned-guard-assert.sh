#!/usr/bin/env bash
# pinned-guard-assert.sh -- assertions on the pinned loom-guard release as an
# agent reaches it: through the installed Repo Skills hook, with guards.engine
# "rust". Shared by hooks/repo/tests/test-guard-engine.sh and
# hooks/repo/tests/test-guard-engine-heredoc-confinement.sh (repo#1643).
#
# Sourced, never executed, after commands/repo/tests/lib/assert.sh: ok and no
# come from there. The sourcing suite sets, before its first assertion:
#   PIN_IGUARD   the installed hook (guard-destructive.sh)
#   PIN_BIN      the installed loom-guard binary, asked with --verdict
#   PIN_ERR_LOG  that install's hook-errors.log
#
# One PreToolUse payload is judged twice: by the installed hook (the answer an
# agent sees) and by the binary's --verdict (what it decided). Each must exit
# 0 before its output is read, so a process that fails silently is never
# counted as an allow, whatever the other one says.
#
# Portability: bash 3.2 clean (macOS stock).

pin_input() {  # <command> <cwd> -> the PreToolUse payload
    jq -cn --arg c "$1" --arg d "$2" '{tool_name:"Bash", tool_input:{command:$c}, cwd:$d}'
}

# The verdict as decision|rule|would|parse|unresolved, the five fields the
# suites pin, or nothing when the text is not exactly one verdict object.
pin_tuple() {  # <verdict json>
    jq -ers '
        select(length == 1) | .[0] | objects |
        [.decision, (.rule // "null"), (.would // "null"), .parse, ((.unresolved // []) | join(","))] |
        join("|")
    ' <<<"$1" 2>/dev/null
}

# A failed decoder can still print a matching prefix. Use the reason only on success.
pin_hook_reason() {  # <hook output> <decision> -> that decision's reason
    jq -ers --arg d "$2" '
        select(length == 1) | .[0].hookSpecificOutput |
        select(.hookEventName == "PreToolUse" and .permissionDecision == $d) |
        .permissionDecisionReason | strings
    ' <<<"$1" 2>/dev/null
}

# pin_read_pair <label> <command> <cwd>
#
# Run the installed hook and the verdict reader on one payload. Sets payload,
# hook_out and verdict_json in the caller, which declares them local; they
# count only when this returns 0, which takes both processes exiting 0.
pin_read_pair() {
    local hook_rc verdict_rc
    rm -f "$PIN_ERR_LOG"
    if ! payload="$(pin_input "$2" "$3")"; then
        no "$1" "could not encode the PreToolUse payload"
        return 1
    fi
    hook_out="$("$PIN_IGUARD" <<<"$payload")"
    hook_rc=$?
    verdict_json="$("$PIN_BIN" --verdict <<<"$payload")"
    verdict_rc=$?
    if [[ "$hook_rc" -ne 0 || "$verdict_rc" -ne 0 ]]; then
        no "$1" "installed hook exit=$hook_rc, verdict reader exit=$verdict_rc"
        return 1
    fi
}

# pin_expect <label> <command> <cwd> <verdict tuple> [<destination the caller must not be told>]
#
# The Rust binary answered. A denial must carry loom-guard's reason for the
# tuple's rule: the bash guard words its own denials differently, so a
# fallback cannot pass. An allow must be silent. hook-errors.log must stay
# empty for the same reason. The optional destination must appear in neither
# the hook's reason nor the verdict.
pin_expect() {
    local label="$1" cmd="$2" cwd="$3" expected="$4" quiet="${5:-}"
    local payload hook_out verdict_json tuple rule hook_reason=""
    pin_read_pair "$label" "$cmd" "$cwd" || return
    if ! tuple="$(pin_tuple "$verdict_json")" || [[ -z "$tuple" || "$tuple" != "$expected" ]]; then
        no "$label" "expected verdict [$expected], got [${verdict_json:-<no output>}]"
        return
    fi
    if [[ -s "$PIN_ERR_LOG" ]]; then
        no "$label" "hook-errors.log is not empty: $(cat "$PIN_ERR_LOG")"
        return
    fi
    case "$expected" in
        deny\|*)
            rule="${expected#*|}"
            rule="${rule%%|*}"
            if ! hook_reason="$(pin_hook_reason "$hook_out" deny)" \
                || [[ "$hook_reason" != "BLOCKED by loom-guard rule $rule (deny):"* ]]; then
                no "$label" "expected a loom-guard $rule denial, got hook output [${hook_out:-<silent>}]"
                return
            fi
            ;;
        allow\|*)
            if [[ -n "$hook_out" ]]; then
                no "$label" "expected a silent allow, got hook output [$hook_out]"
                return
            fi
            ;;
        *)
            no "$label" "no hook expectation is defined for the verdict [$expected]"
            return
            ;;
    esac
    if [[ -n "$quiet" && ( "$hook_reason" == *"$quiet"* || "$verdict_json" == *"$quiet"* ) ]]; then
        no "$label" "the caller is told the destination [$quiet]: reason [$hook_reason] verdict [$verdict_json]"
        return
    fi
    ok "$label"
}

# pin_read_fallback <label> <command> <cwd> <verdict tuple>
#
# The one case the bash guard answers through a Rust install: loom-guard
# allowed a command it could not parse (repo#1628). Returns 0, with payload,
# hook_out and verdict_json set as by pin_read_pair, once both processes
# exited 0, the verdict is that unparsed allow and the installed hook logged
# the parse failure. What the bash answer must be differs by suite, so each
# keeps that expectation and reports the pass itself.
pin_read_fallback() {
    local tuple
    pin_read_pair "$1" "$2" "$3" || return 1
    if ! tuple="$(pin_tuple "$verdict_json")" || [[ -z "$tuple" || "$tuple" != "$4" ]]; then
        no "$1" "expected verdict [$4], got [${verdict_json:-<no output>}]"
        return 1
    fi
    if ! grep -qF "could not parse the command" "$PIN_ERR_LOG" 2>/dev/null; then
        no "$1" "no parse failure in hook-errors.log"
        return 1
    fi
}
