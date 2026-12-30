#!/usr/bin/env bash
# dispatch.sh - version-independent entry point for Repo Skills' hooks in a
# LINKED consumer (INSTALLER-CONTRACT.md L6, repo#880).
#
# Part of Repo Skills (https://github.com/2AMLogic/repo). It ships once per
# release at the top of the version tree — <link-root>/repo/versions/<version>/
# hooks/dispatch.sh — and `install.sh --link` wires THIS path, through the
# channel, into the consumer's .claude/settings.json for both PreToolUse (Bash)
# and SessionStart (startup, resume). Antigravity uses the same dispatcher
# through .agents/hooks.json. The wired commands name the channel and event.
#
# =============================================================================
# STABLE INTERFACE
# =============================================================================
# Usage:   dispatch.sh <PreToolUse|SessionStart>     (Claude payload on stdin)
#          dispatch.sh <agy:PreToolUse|agy:HandoffPointer> (Antigravity payload)
#          dispatch.sh agy:HandoffPointer --check      (preflight, no handoff)
#          dispatch.sh agy:HandoffPointer --check-channel (link-time host check)
# Exit:    the delegated hook's own status — 0 always for the hooks shipped
#          today, which fail open by their own contract — EXCEPT that a
#          missing, unexecutable or too-old channel is exit 2 with a
#          diagnostic on stderr. The installed Antigravity PreToolUse command
#          converts a dispatcher failure to its JSON deny response.
#
#   PreToolUse    -> ../skills/repo/hooks/guard-destructive.sh   (exec, stdin kept)
#   SessionStart  -> the min_version check below, then
#                    ../skills/repo/hooks/session-start-handoff.sh
#
# min_version (L6): the consumer records the oldest tool version it is known to
# work with in .repo/install-metadata.json when it is linked. At session start
# this script compares the channel's VERSION with it and stops (exit 2, clear
# message) when the channel is OLDER — the one direction a rollback can harm.
# A consumer without the file, or without the field, is not checked.
#
# FAIL CLOSED: the message always names the link root and the host-install
# command, because the operator looking at a blocked session has no other way
# to learn which machine-level step is missing. The root and channel are
# derived from THIS script's own location — the one thing a hook may derive
# from where it lives (L4): its location finds sibling payload, never the
# consumer. The consumer comes from CLAUDE_PROJECT_DIR, or from the payload's
# cwd, never from $0.
#
# Nothing here writes to disk. The hooks it delegates to own their logging.

EVENT="${1:-}"
AGY=false
# The pointer-specific entry lets current wiring refuse a rolled-back dispatcher
# which predates pointer-only SessionStart. Keep existing callers working.
[[ "$EVENT" == agy:HandoffPointer ]] && EVENT=agy:SessionStart
case "$EVENT" in
    agy:PreToolUse|agy:SessionStart)
        AGY=true
        EVENT="${EVENT#agy:}"
        ;;
esac
if [[ "$EVENT" != PreToolUse && "$EVENT" != SessionStart ]]; then
    echo "usage: dispatch.sh <PreToolUse|SessionStart>" >&2
    exit 2
fi

# HERE is the channel's hooks/ directory as invoked (logical path, so messages
# name the channel rather than the version tree behind it).
HERE="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || HERE=""
if [[ -z "$HERE" ]]; then
    echo "Repo Skills: cannot locate the channel's hooks directory (dispatch.sh invoked from a path that no longer resolves)." >&2
    echo "Re-install the host payload: install.sh --host --channel <channel>" >&2
    exit 2
fi
# HERE is <root>/repo/<channel>/hooks: the channel is one level up, the link
# root two further up (past the tool home <root>/repo).
TOOL_HOME="$(cd "$HERE/.." 2>/dev/null && pwd)" || TOOL_HOME=""
CHANNEL="$(basename "$TOOL_HOME")"
ROOT="$(cd "$TOOL_HOME/../.." 2>/dev/null && pwd)" || ROOT=""
printf -v HOST_CMD 'install.sh --host --root %q --channel %q' "$ROOT" "$CHANNEL"

fail_closed() {  # <what is wrong>
    echo "Repo Skills: $1." >&2
    echo "  channel:     $CHANNEL" >&2
    echo "  link root:   $ROOT" >&2
    echo "  host payload: $TOOL_HOME" >&2
    echo "Install or re-point it on this machine: $HOST_CMD" >&2
    exit 2
}

# version_older <have> <min> -> 0 when <have> is strictly older than <min>.
# Numeric, component by component. A version that is not purely dotted numbers
# (e.g. a pre-release suffix) is unparseable: it is never "older", so the
# min_version gate fails open rather than blocking on a string it cannot read.
version_older() {
    local IFS='.' i a b
    local -a have want
    [[ "$1" =~ ^[0-9]+(\.[0-9]+)*$ ]] || return 1
    [[ "$2" =~ ^[0-9]+(\.[0-9]+)*$ ]] || return 1
    read -ra have <<<"$1"
    read -ra want <<<"$2"
    for i in 0 1 2; do
        a="${have[$i]:-0}"
        b="${want[$i]:-0}"
        [[ "$a" =~ ^[0-9]+$ ]] || a=0
        [[ "$b" =~ ^[0-9]+$ ]] || b=0
        (( a < b )) && return 0
        (( a > b )) && return 1
    done
    return 1
}

# An Antigravity SessionStart resolves the channel to its version tree once, so
# the VERSION read, the hook checks and the dispatch cannot straddle a channel
# activation. Diagnostics keep naming the channel.
TREE="$HERE/.."
if [[ "$AGY" == true && "$EVENT" == SessionStart ]]; then
    TREE="$(CDPATH= cd -P -- "$HERE/.." 2>/dev/null && pwd -P)" || {
        echo "Repo Skills: cannot resolve the channel's version tree from $HERE." >&2
        exit 2
    }
fi
HOOK_DIR="$TREE/skills/repo/hooks"
if [[ "$EVENT" == PreToolUse ]]; then
    HOOK="$HOOK_DIR/guard-destructive.sh"
    DESCRIPTION="the destructive-command guard"
else
    HOOK="$HOOK_DIR/session-start-handoff.sh"
    DESCRIPTION="the session-start handoff hook"
fi
if [[ ! -f "$HOOK" ]]; then
    fail_closed "$DESCRIPTION is missing from the channel"
fi
if [[ ! -x "$HOOK" ]]; then
    fail_closed "$DESCRIPTION in the channel is not executable"
fi
if [[ "$AGY" == true ]]; then
    HOOK="$HOOK_DIR/guard-agy-bridge.sh"
    [[ -f "$HOOK" && -x "$HOOK" ]] || fail_closed "the Antigravity bridge is missing or not executable"
    command -v jq >/dev/null 2>&1 || fail_closed "the Antigravity bridge requires jq"
fi
if [[ "$EVENT" == PreToolUse ]]; then
    exec "$HOOK"
fi

# SessionStart.
CHANNEL_VERSION="$(tr -d '[:space:]' 2>/dev/null <"$TREE/VERSION")" || CHANNEL_VERSION=""
if [[ "$AGY" == true ]]; then
    [[ -n "$CHANNEL_VERSION" ]] || fail_closed "the Antigravity channel is missing a readable VERSION"
    HOOK="$HOOK_DIR/agy-handoff.sh"
    [[ -x "$HOOK" ]] || fail_closed "the Antigravity handoff entry is missing or not executable"
    # The installer is validating the new channel, independently of any
    # consumer metadata from a previous link.
    [[ "${2:-}" == --check-channel ]] && exec "$HOOK" --check
fi

# Claude Code exports CLAUDE_PROJECT_DIR. Antigravity supplies a JSON cwd and
# runs the dispatcher from the consumer's .agents directory.
CONSUMER_ROOT="${CLAUDE_PROJECT_DIR:-}"
INPUT=""
STDIN_CONSUMED=false
if [[ "$AGY" == true ]]; then
    STDIN_CONSUMED=true
    INPUT="$(cat 2>/dev/null)" || INPUT=""
    payload_cwd="$(jq -r '.cwd | strings' <<<"$INPUT" 2>/dev/null)" || payload_cwd=""
    CONSUMER_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" \
        || CONSUMER_ROOT="$(git -C "${payload_cwd:-.}" rev-parse --show-toplevel 2>/dev/null)" \
        || CONSUMER_ROOT=""
elif [[ -z "$CONSUMER_ROOT" || ! -d "$CONSUMER_ROOT" ]]; then
    # CLAUDE_PROJECT_DIR is absent (another harness, or a manual run): the
    # payload has to be read to find the consumer, so buffer it and hand it on.
    STDIN_CONSUMED=true
    INPUT="$(cat 2>/dev/null)" || INPUT=""
    CONSUMER_ROOT=""
    payload_cwd="$(printf '%s' "$INPUT" | sed -n 's/.*"cwd"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)"
    if [[ -n "$payload_cwd" && -d "$payload_cwd" ]] && command -v git >/dev/null 2>&1; then
        CONSUMER_ROOT="$(git -C "$payload_cwd" rev-parse --show-toplevel 2>/dev/null)" || CONSUMER_ROOT=""
    fi
fi

MIN_VERSION=""
if [[ -n "$CONSUMER_ROOT" && -f "$CONSUMER_ROOT/.repo/install-metadata.json" ]]; then
    if command -v jq >/dev/null 2>&1; then
        MIN_VERSION="$(jq -r 'if (.min_version? | type) == "string" then .min_version else empty end' \
            "$CONSUMER_ROOT/.repo/install-metadata.json" 2>/dev/null)" || MIN_VERSION=""
    else
        MIN_VERSION="$(sed -n 's/.*"min_version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
            "$CONSUMER_ROOT/.repo/install-metadata.json" | head -n1)"
    fi
fi
if [[ -n "$MIN_VERSION" && -n "$CHANNEL_VERSION" ]] && version_older "$CHANNEL_VERSION" "$MIN_VERSION"; then
    echo "Repo Skills: the '$CHANNEL' channel on this machine is $CHANNEL_VERSION, older than the" >&2
    echo "minimum this repository is known to work with ($MIN_VERSION, recorded in" >&2
    echo ".repo/install-metadata.json). Session hooks are not started." >&2
    echo "  channel:      $CHANNEL_VERSION  at $TOOL_HOME" >&2
    echo "  minimum:      $MIN_VERSION" >&2
    echo "  link root:    $ROOT" >&2
    echo "Point the channel at a version >= $MIN_VERSION (or lower min_version deliberately):" >&2
    echo "  $HOST_CMD --activate <version>" >&2
    exit 2
fi

[[ "$AGY" == true && "${2:-}" == --check ]] && exec "$HOOK" --check

if [[ "$STDIN_CONSUMED" == true ]]; then
    # The payload was buffered above to locate the consumer: hand it on.
    printf '%s' "$INPUT" | "$HOOK"
    exit "${PIPESTATUS[1]}"
fi
exec "$HOOK"
