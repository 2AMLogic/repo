#!/usr/bin/env bash
# Test suite for the /repo:sudo path, ownership and verification flow (repo#1465).
#
# Usage: ./commands/repo/tests/test-sudo-policy-verification.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# WHY THIS FILE EXISTS (repo#1465): /repo:sudo named its drop-in after the raw
# login (`/etc/sudoers.d/<user>-nopasswd`) and proved the grant with
# `sudo -n true`. For a dotted login (`first.last`) sudo silently ignores the
# file — it skips any sudoers.d file whose name contains a '.' — yet
# `visudo -cf` calls it "parsed OK", `visudo -c` exits 0 without listing it,
# and `sudo -n true` passes on a password cached moments earlier. The command
# reported a root-policy change as done while sudo never read the file.
#
# commands/repo/sudo.md now derives an injective, sudo-readable name, proves
# ownership from the file's exact content, and verifies the effect from
# sudo's own policy listing. That logic lives in bash fences inside the
# command and reference, so this suite extracts each published fence and runs
# it, the way test-sudo-rm-guard-contract.sh reads the transaction. Nothing is
# restated here that could drift from the doc: a fence that is deleted or
# renamed makes the extraction assertions fail instead of silently testing a
# copy.
#
# HOW sudo IS STUBBED. Nothing here touches a real /etc. A `sudo` shim on
# PATH runs the wrapped command unprivileged against a scratch tree and
# answers the operations that need root from FIXTURES — real output captured
# from sudo 1.9.16p2 in a disposable container by fixtures/sudo/capture.sh
# (sudo -l listings, visudo -c chain reports, cvtsudoers dumps). Where a flow
# needs the chain to follow the scratch tree (a file appears after the move,
# disappears after a removal), the shim emulates the one rule the fixtures
# pin — an include directory skips names containing '.' or ending in '~' —
# on the files it sees. The fence text has /etc/sudoers.d rewritten to that
# scratch tree, and the shim refuses outright if a real system path ever
# reaches it. An `id` shim supplies the login name, so dotted logins and the
# `first.last` / `first_last` collision pair are exercisable on any host.
#
# Structured like commands/repo/tests/test-sudo-rm-guard-contract.sh: pure
# bash (3.2 + BSD userland compatible — CI runs it on macOS too), PASS/FAIL/
# SKIP/TOTAL counters, `pnpm test` delegates here via hooks/repo/tests/run.sh.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
SUDO_MD="$REPO_ROOT/commands/repo/sudo.md"
HOST_MD="$REPO_ROOT/commands/repo/host-optimize.md"
SUDO_REF="$REPO_ROOT/skills/repo/references/sudo-reference.md"
FIX="$SCRIPT_DIR/fixtures/sudo"

for f in "$SUDO_MD" "$HOST_MD" "$SUDO_REF" "$FIX/capture.sh" "$FIX/chain-dotted-legacy.txt" \
    "$FIX/listing-all.txt" "$FIX/listing-scoped.txt"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: required file not found at $f" >&2
        exit 1
    fi
done
for tool in awk sed od getconf mktemp readlink; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "FATAL: $tool is required to run these tests" >&2
        exit 1
    fi
done

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see lib/assert.sh (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"

SCRATCH="$(mktemp -d)"
HOLD=""   # a stand-in lock holder (section 15); never left running behind the suite
trap '[ -z "$HOLD" ] || kill "$HOLD" 2>/dev/null; rm -rf "$SCRATCH"' EXIT
SD="$SCRATCH/sudoers.d"
SHIM_BIN="$SCRATCH/shims"
LOG="$SCRATCH/sudo.log"
STATE="$SCRATCH/shim.state"
mkdir -p "$SD" "$SHIM_BIN"

# ---------------------------------------------------------------------------
# Shims
# ---------------------------------------------------------------------------
cat > "$SHIM_BIN/sudo" <<'SHIM'
#!/usr/bin/env bash
noninteractive=0
flags=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        -k) flags+=("$1"); shift ;;
        -n) noninteractive=1; flags+=("$1"); shift ;;
        --) shift; break ;;
        *) break ;;
    esac
done
cmd="${1:-}"
if [ "$cmd" = /bin/bash ]; then
    script="${4:-}"
    case "$script" in
        *'REPO_SUDO_DIR="/etc/'*|*'REPO_SUDO_DIR="/private/etc/'*)
            echo "SHIM REFUSED: real sudoers path" >&2; exit 99 ;;
    esac
    if [[ "$script" == *'REPO_SUDO_TRANSACTION=yes'* ]]; then
        op=transaction
    else
        op=inspect
    fi
    printf '%s\n' "${flags[*]} sudo $op" | sed 's/^ //' >> "$SHIM_LOG"
else
    printf '%s\n' "${flags[*]} $*" | sed 's/^ //' >> "$SHIM_LOG"
fi
if [ "$noninteractive" -eq 0 ] && [ "${SHIM_STRICT_PROMPT:-0}" = 1 ]; then
    echo PROMPT >> "$SHIM_LOG"
    echo "sudo: a terminal is required to read the password" >&2
    exit 1
fi
case "$cmd" in
    /bin/bash)
        if [ "$op" = inspect ]; then
            [ "${SHIM_ACCESS_RC:-0}" = 0 ] || {
                [ "$noninteractive" = 0 ] && [ "${SHIM_AUTH_INSPECTION:-0}" = 1 ] || exit 1
            }
        elif [ "${SHIM_TRANSACTION_RC:-0}" != 0 ]; then
            echo 'sudo: not authorized to run the transaction' >&2
            exit 1
        fi
        export SHIM_PRIVILEGED="$op"
        # Use the suite's Bash for the nested shell, too.
        shift
        exec bash "$@" ;;
    -l)
        if [ "${2:-}" = -U ] && [ "${SHIM_PRIVILEGED:-}" != transaction ]; then exit 99; fi
        [ -z "${SHIM_LISTING:-}" ] || cat "$SHIM_LISTING"
        exit "${SHIM_LISTING_RC:-0}" ;;
    visudo)
        if [ "${SHIM_ONLY_MANAGED_AUTH:-0}" = 1 ] && [ -e "${SHIM_STATE}.narrowed" ]; then exit 1; fi
        export SHIM_VIA_SUDO=yes
        exec "$@" ;;
    *) echo "unexpected sudo operation: $*" >&2; exit 99 ;;
esac
SHIM
cat > "$SHIM_BIN/visudo" <<'SHIM'
#!/usr/bin/env bash
if [ "${SHIM_VIA_SUDO:-}" != yes ]; then
    [ "${SHIM_PRIVILEGED:-}" = transaction ] || exit 99
    printf 'visudo %s\n' "$*" >> "$SHIM_LOG"
fi
if [ -n "${SHIM_LOCK_COPY:-}" ] && [ -L "${SHIM_SUDOERS_DIR:?}/.repo-sudo.lock" ]; then
    readlink "$SHIM_SUDOERS_DIR/.repo-sudo.lock" > "$SHIM_LOCK_COPY"
fi
if [ "${1:-}" = -cf ]; then exit "${SHIM_CANDIDATE_RC:-0}"; fi
[ ! -f "$SHIM_STATE" ] || . "$SHIM_STATE"
if [ "${BROKEN_CHAIN:-0}" = 1 ] && [ ! -f "$SHIM_SUDOERS_DIR/${SHIM_ID_UN}-nopasswd" ]; then
    cat "$FIXTURES/chain-canonical-syntax-error.txt"
    exit 1
fi
if [ -n "${SHIM_CHAIN:-}" ]; then
    sed "s#/etc/sudoers\.d#${SHIM_SUDOERS_DIR:?}#g" "$SHIM_CHAIN"
else
    echo "/etc/sudoers: parsed OK"
    [ "${SHIM_DIR_IGNORED:-0}" = 0 ] || exit "${SHIM_CHAIN_RC:-0}"
    for f in "${SHIM_SUDOERS_DIR:?}"/*; do
        [ -f "$f" ] || continue
        case "${f##*/}" in *.*|*~) continue ;; esac
        echo "$f: parsed OK"
    done
fi
exit "${SHIM_CHAIN_RC:-0}"
SHIM
cat > "$SHIM_BIN/file-operation" <<'SHIM'
#!/usr/bin/env bash
cmd="${0##*/}"
if [ -n "${SHIM_PRIVILEGED:-}" ]; then
    if [ "$cmd" != cmp ]; then printf '%s %s\n' "$cmd" "$*" >> "$SHIM_LOG"; fi
    case "$*" in *' /etc/'*|*' /private/etc/'*) exit 99 ;; esac
    case "$cmd" in
        cmp) [ "${SHIM_UNREADABLE:-}" != "${2:-}" ] || exit 2 ;;
        cp) [ "${SHIM_BACKUP_FAIL:-}" != "${2:-}" ] || exit 1 ;;
        mv)
            if [[ "${2:-}" == */candidate ]]; then
                [ "${SHIM_MOVE_FAIL:-0}" = 0 ] || exit 1
                if [ "${SHIM_ONLY_MANAGED_AUTH:-0}" = 1 ]; then touch "${SHIM_STATE}.narrowed"; fi
            elif [[ "${2:-}" == */canonical || "${2:-}" == */legacy ]] && [ "${SHIM_RESTORE_FAIL:-0}" = 1 ]; then
                exit 1   # a saved file cannot be moved back over its path
            fi ;;
        rm)
            if [[ "${2:-}" == "$SHIM_SUDOERS_DIR"/.repo-sudo.cleanup.*/canonical ]]; then
                [ "${SHIM_CLEANUP_FAIL:-0}" = 0 ] || exit 1
            fi
            if [[ "${2:-}" == "$SHIM_SUDOERS_DIR/.repo-sudo.lock" ]]; then
                # SHIM_STOP kills the transaction (this shim's parent) the way
                # a SIGKILL or a power loss would: no trap, no cleanup.
                case "${SHIM_STOP:-}" in
                    before-release) kill -9 "$PPID"; exit 1 ;;
                    after-release) PATH="$SHIM_SYSTEM_PATH" rm "$@"; kill -9 "$PPID"; exit 0 ;;
                esac
            elif [[ "${2%/*}" == "$SHIM_SUDOERS_DIR" ]]; then
                [ "${SHIM_RM_FAIL:-0}" = 0 ] || exit 1
                [ "${SHIM_RM_FAIL_PATH:-}" != "${2:-}" ] || exit 1
                if [ "${SHIM_BREAK_AFTER_RM:-0}" = 1 ]; then echo 'BROKEN_CHAIN=1' > "$SHIM_STATE"; fi
            fi ;;
    esac
fi
PATH="$SHIM_SYSTEM_PATH" exec "$cmd" "$@"
SHIM
for op in cmp cp mv rm; do ln -s file-operation "$SHIM_BIN/$op"; done
# The transaction publishes its lock with ln. SHIM_STOP kills that process
# (this shim's parent) just before or just after the lock appears.
cat > "$SHIM_BIN/ln" <<'SHIM'
#!/usr/bin/env bash
if [ "${SHIM_STOP:-}" = before-lock ]; then kill -9 "$PPID"; exit 1; fi
PATH="$SHIM_SYSTEM_PATH" ln "$@"; rc=$?
if [ "${SHIM_STOP:-}" = after-lock ] && [ "$rc" -eq 0 ]; then kill -9 "$PPID"; fi
exit "$rc"
SHIM
cat > "$SHIM_BIN/id" <<'SHIM'
#!/usr/bin/env bash
if [ "$*" = "-un" ] && [ -n "${SHIM_ID_UN:-}" ]; then echo "$SHIM_ID_UN"; exit 0; fi
exec /usr/bin/id "$@"
SHIM
# The lock's record is read with readlink. SHIM_READLINK_FAIL makes that read fail.
cat > "$SHIM_BIN/readlink" <<'SHIM'
#!/usr/bin/env bash
[ "${SHIM_READLINK_FAIL:-0}" = 0 ] || exit 1
PATH="$SHIM_SYSTEM_PATH" exec readlink "$@"
SHIM
chmod +x "$SHIM_BIN/sudo" "$SHIM_BIN/id" "$SHIM_BIN/visudo" "$SHIM_BIN/file-operation" "$SHIM_BIN/ln" "$SHIM_BIN/readlink"

# ---------------------------------------------------------------------------
# Harness
# ---------------------------------------------------------------------------
ENV_SET=()          # extra NAME=VAL pairs for the next run
OUT=""; RC=0

reset_tree() { rm -rf "$SD"; mkdir -p "$SD"; rm -f "$STATE" "${STATE}.narrowed"; }
reset_env() { ENV_SET=(); }

# fence <md> <regex on the fence's first line>: the fence's text, with
# /etc/sudoers.d re-rooted on the scratch tree
fence() {
    awk -v first="$2" '
        /^[[:space:]]*```bash[[:space:]]*$/ { inf = 1; buf = ""; next }
        /^[[:space:]]*```[[:space:]]*$/ { if (inf) { if (buf ~ first) { print buf; exit }; inf = 0 }; next }
        inf { buf = buf $0 "\n" }
    ' "$1" | sed "s#/etc/sudoers\\.d#$SD#g"
}
F_HELPERS="$(fence "$SUDO_REF" '^ *# repo-sudo helpers ')"
F_STATE="$(fence "$SUDO_MD" '^ *# repo-sudo state ')"
F_STATUS="$(fence "$SUDO_MD" '^ *# repo-sudo status ')"
F_PREVIEW="$(fence "$SUDO_MD" '^ *# repo-sudo preview ')"
F_TRANSACTION="$(fence "$SUDO_REF" '^ *# repo-sudo transaction ')"
F_POSTURE="$(fence "$SUDO_REF" '^ *# host-optimize sudo posture ')"

# run_bash <bash text>: run it with the shims in front, record OUT and RC
run_bash() {
    : > "$LOG"
    OUT="$(cd "$SCRATCH" && env SHIM_LOG="$LOG" SHIM_STATE="$STATE" FIXTURES="$FIX" \
        SHIM_SUDOERS_DIR="$SD" SHIM_SYSTEM_PATH="$PATH" PATH="$SHIM_BIN:$PATH" \
        ${ENV_SET[@]+"${ENV_SET[@]}"} bash -c "$1" 2>&1)"
    RC=$?
}
# hf <bash text>: run the helpers fence, then the text (SUDO stays "sudo -n")
hf() { run_bash "$F_HELPERS
$1"; }
# listing <fixture-name>: answer the next `sudo -l` with a captured output
listing() { ENV_SET+=("SHIM_LISTING=$FIX/$1.txt" "SHIM_LISTING_RC=$(cat "$FIX/$1.rc")"); }
fx_rc() { cat "$FIX/$1.rc"; }
# log helpers
log_has() { grep -qF -- "$1" "$LOG"; }
log_matches() { grep -qE -- "$1" "$LOG"; }
log_line_of() { grep -nE -- "$1" "$LOG" | head -1 | cut -d: -f1; }
# any write, delete, candidate validation, cache invalidation or authentication
log_has_write() { grep -qE '^(cp|mv|rm|chmod|tee|install) |visudo -cf |^-v' "$LOG"; }
# tmp paths named in the log must not survive a fence
tmp_files_left() {
    local p
    for p in $(sed -n 's/.*visudo -cf //p' "$LOG"); do
        [ -e "$p" ] && echo "$p"
    done
    return 0
}
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }
file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# Independent renderings of managed content, so the assertions do not borrow
# the doc's own functions (a shared bug would then pass both sides).
HDR='# Installed by /repo:sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md'
SCOPED='/bin/launchctl, /usr/bin/pkill, /usr/sbin/spctl, /usr/bin/renice'
ALICE_HEX=616c696365            # alice       — the names real sudo lists in the
DOT_HEX=66697273742e6c617374    # first.last    captured chain reports
UNDER_HEX=66697273745f6c617374  # first_last
canonical_all() { printf '%s\n# repo-sudo-owner: %s\n%s ALL=(ALL) NOPASSWD: ALL\n' "$HDR" "$2" "$1"; }
canonical_scoped() { printf '%s\n# repo-sudo-owner: %s\n%s ALL=(ALL) NOPASSWD: %s\n' "$HDR" "$2" "$1" "$SCOPED"; }
legacy_all() { printf '%s\n%s ALL=(ALL) NOPASSWD: ALL\n' "$HDR" "$1"; }
# put <name> <content>: a file in the scratch sudoers.d, mode 0440 like the real thing
put() { rm -f "$SD/$1"; printf '%s\n' "$2" >"$SD/$1"; chmod 440 "$SD/$1"; }
content_of() { [ -f "$1" ] && cat "$1"; }
# count_files <glob>: how many entries in the scratch sudoers.d match
count_files() {
    local n=0 f
    for f in "$SD"/$1; do { [ -e "$f" ] || [ -L "$f" ]; } && n=$((n + 1)); done
    echo "$n"
}
state_of() {   # <login> <canonical|legacy>: the state of that path, via the helpers
    reset_env; ENV_SET+=("SHIM_ID_UN=$1")
    hf "repo_sudo_resolve && repo_sudo_classify $2"
    printf '%s\n' "$OUT"
}

echo "sudo policy verification test suite"
echo "===================================="

# ---------------------------------------------------------------------------
echo ""
echo "1. Every fence the suite drives exists in the document and parses"
# ---------------------------------------------------------------------------
# Extraction is by a comment tag on each fence's first line. A renamed or
# deleted tag must fail HERE, loudly, rather than leave a later section
# asserting against an empty string.
for name in F_HELPERS F_STATE F_STATUS F_PREVIEW F_TRANSACTION F_POSTURE; do
    eval "text=\${$name}"
    if [[ -n "$text" ]]; then
        ok "$name is extracted from its markdown"
    else
        no "$name is extracted from its markdown" "no bash fence with its tag comment"
    fi
    if printf '%s\n' "$text" | bash -n 2>/dev/null; then
        ok "$name is valid bash"
    else
        no "$name is valid bash" "$(printf '%s\n' "$text" | bash -n 2>&1 | head -2)"
    fi
    if grep -Fq -- '/etc/sudoers.d' <<< "$text"; then
        no "$name has no live /etc/sudoers.d after re-rooting" "a real path survived the rewrite"
    else
        ok "$name has no live /etc/sudoers.d after re-rooting"
    fi
done
# write_commands <text>: how many lines call a command that writes or deletes
write_commands() { grep -cE '(^|[^[:alnum:]_])(rm|cp|mv|chmod|tee|install) ' <<< "${1}"; }
assert_eq "the write-command pattern counts an indented cp" "1" "$(write_commands '    cp source destination')"
assert_eq "…and an rm behind sudo, and one starting its line" "2" "$(write_commands 'sudo rm -f "$path"
rm -f "$path"')"
assert_eq "…and not a word that merely ends like one" "0" "$(write_commands 'confirm the removal; skip "$path"')"
assert_eq "the helpers fence defines no write or delete command" "0" "$(write_commands "$F_HELPERS")"
assert_eq "the status fence names no write or delete command" "0" "$(write_commands "$F_STATUS")"
assert_eq "the state fence names no write or delete command" "0" "$(write_commands "$F_STATE")"
assert_eq "the posture fence names no write or delete command" "0" "$(write_commands "$F_POSTURE")"
assert_contains "sudo.md documents the same header its fence writes" "$F_HELPERS" "REPO_SUDO_HEADER='$HDR'"
assert_contains "sudo.md documents the same scoped allowlist its fence verifies" "$F_HELPERS" "REPO_SUDO_SCOPED='$SCOPED'"

# ---------------------------------------------------------------------------
echo ""
echo "2. Paths: distinct, sudo-readable names; the grant keeps the exact login"
# ---------------------------------------------------------------------------
resolve_as() {   # <login>: login|hex|canonical|legacy
    reset_env; ENV_SET+=("SHIM_ID_UN=$1")
    hf 'repo_sudo_resolve && printf "%s|%s|%s|%s\n" "$USER_NAME" "$LOGIN_HEX" "$DROPIN" "$LEGACY_DROPIN"'
}
resolve_as alice
assert_eq "alice: login, hex, canonical path, legacy path" "alice|$ALICE_HEX|$SD/repo-sudo-$ALICE_HEX|$SD/alice-nopasswd" "$OUT"
assert_eq "alice: repo_sudo_resolve succeeds" "0" "$RC"
resolve_as first.last
assert_eq "first.last: login, hex, canonical path, legacy path" "first.last|$DOT_HEX|$SD/repo-sudo-$DOT_HEX|$SD/first.last-nopasswd" "$OUT"
resolve_as first_last
assert_eq "first_last: a different hex from first.last — no punctuation substitution" "first_last|$UNDER_HEX|$SD/repo-sudo-$UNDER_HEX|$SD/first_last-nopasswd" "$OUT"
# the hex names are the ones real sudo actually read in the captured output
assert_contains "the alice hex name is a name sudo reported in a captured listing" "$(cat "$FIX/listing-all-long.txt")" "/etc/sudoers.d/repo-sudo-$ALICE_HEX"
assert_contains "the first.last hex name is a name sudo listed in a captured chain" "$(cat "$FIX/chain-dotted-legacy.txt")" "repo-sudo-$DOT_HEX: parsed OK"
assert_eq "no canonical name contains the '.' that makes sudo skip a file" "" \
    "$(printf '%s%s%s' "$DOT_HEX" "$UNDER_HEX" "$ALICE_HEX" | tr -d '0-9a-f')"
# `od` replaces repeated lines with `*` unless told -v; two long logins made of
# one byte must still get two names
resolve_as "$(printf 'a%.0s' $(seq 1 33))"
A33="${OUT#*|}"; A33="${A33%%|*}"
resolve_as "$(printf 'a%.0s' $(seq 1 48))"
A48="${OUT#*|}"; A48="${A48%%|*}"
if [[ "$A33" == "$(printf '61%.0s' $(seq 1 33))" && "$A48" == "$(printf '61%.0s' $(seq 1 48))" ]]; then
    ok "33 and 48 identical bytes encode to 66 and 96 hex digits — injective, no od line suppression"
else
    no "33 and 48 identical bytes encode to 66 and 96 hex digits — injective, no od line suppression" "33 -> $A33 ; 48 -> $A48"
fi

reset_env; ENV_SET+=("SHIM_ID_UN=first.last")
hf 'repo_sudo_resolve && repo_sudo_body canonical all; echo ---; repo_sudo_body canonical scoped; echo ---; repo_sudo_body legacy scoped'
assert_eq "managed content for first.last: canonical ALL, canonical scoped, legacy scoped" \
    "$(canonical_all first.last "$DOT_HEX")
---
$(canonical_scoped first.last "$DOT_HEX")
---
$(legacy_all first.last | sed "s|NOPASSWD: ALL|NOPASSWD: $SCOPED|")" "$OUT"

reset_env; ENV_SET+=("SHIM_ID_UN=$(printf 'a%.0s' $(seq 1 200))")
hf 'repo_sudo_resolve && repo_sudo_name_fits "${DROPIN##*/}"'
assert_eq "a login too long for the filesystem is rejected before any write" "1" "$RC"
reset_env; ENV_SET+=("SHIM_ID_UN=alice")
hf 'repo_sudo_resolve && repo_sudo_name_fits "${DROPIN##*/}"'
assert_eq "an ordinary login name fits" "0" "$RC"

# ---------------------------------------------------------------------------
echo ""
echo "3. Ownership: a path is ours only when its content is exactly ours"
# ---------------------------------------------------------------------------
reset_tree
assert_eq "no file: absent" "absent" "$(state_of alice canonical)"
put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
assert_eq "canonical three-line ALL file: owned-all" "owned-all" "$(state_of alice canonical)"
put "repo-sudo-$ALICE_HEX" "$(canonical_scoped alice "$ALICE_HEX")"
assert_eq "canonical three-line scoped file: owned-scoped" "owned-scoped" "$(state_of alice canonical)"
put "repo-sudo-$ALICE_HEX" "$(legacy_all alice)"
assert_eq "a canonical path without the owner marker is not ours" "foreign" "$(state_of alice canonical)"
put "repo-sudo-$ALICE_HEX" "$(canonical_all alice 626f62)"
assert_eq "a canonical file whose owner marker names another login is not ours" "foreign" "$(state_of alice canonical)"
put "repo-sudo-$ALICE_HEX" "$(printf '%s\n# repo-sudo-owner: %s\nalice ALL=(ALL) NOPASSWD: /bin/launchctl, /bin/kill\n' "$HDR" "$ALICE_HEX")"
assert_eq "a hand-edited allowlist is not ours" "foreign" "$(state_of alice canonical)"
put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")
extra line"
assert_eq "extra content after the grant is not ours" "foreign" "$(state_of alice canonical)"
put "alice-nopasswd" "$(legacy_all alice)"
assert_eq "legacy two-line ALL file at the legacy path: owned-all" "owned-all" "$(state_of alice legacy)"
put "alice-nopasswd" "$(canonical_all alice "$ALICE_HEX")"
assert_eq "the canonical layout at the legacy path is not ours" "foreign" "$(state_of alice legacy)"
reset_tree; mkdir -p "$SD/other"; ln -s "$SD/other" "$SD/repo-sudo-$ALICE_HEX"
assert_eq "a symlink at the managed path is refused" "symlink" "$(state_of alice canonical)"
reset_tree; mkdir -p "$SD/repo-sudo-$ALICE_HEX"
assert_eq "a directory at the managed path is refused" "not-regular" "$(state_of alice canonical)"
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_UNREADABLE=$SD/repo-sudo-$ALICE_HEX")
hf 'repo_sudo_resolve && repo_sudo_classify canonical'
assert_eq "a file that exists but cannot be read is unreadable, not guessed" "unreadable" "$OUT"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_ACCESS_RC=1")
hf 'repo_sudo_resolve && repo_sudo_classify canonical'
assert_eq "without non-interactive root access the state is unknown — never absent" "unknown" "$OUT"
reset_tree; put "first.last-nopasswd" "$(legacy_all first.last)"
assert_eq "the inert dotted legacy file is still recognized as ours" "owned-all" "$(state_of first.last legacy)"

# Files earlier releases wrote on the legacy path. Each header is the output of
# a released writer line — section 13 derives them from that line and from the
# Codex renderer. Under one of them, with the exact grant, the file is ours and
# its state says which header it carries; nothing looser is.
LEGACY_OWNER=rjwalters
HDR_H1="# Installed by /repo:sudo (${LEGACY_OWNER}/repo) — see .claude/commands/repo/sudo.md"
HDR_H2='# Installed by -sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md'
HDR_H3="# Installed by -sudo (${LEGACY_OWNER}/repo) — see .claude/commands/repo/sudo.md"
earlier_all() { printf '%s\n%s ALL=(ALL) NOPASSWD: ALL\n' "$1" "$2"; }   # <header> <login>
earlier_scoped() { printf '%s\n%s ALL=(ALL) NOPASSWD: %s\n' "$1" "$2" "$SCOPED"; }
H=0
for header in "$HDR_H1" "$HDR_H2" "$HDR_H3"; do
    H=$((H + 1))
    reset_tree; put alice-nopasswd "$(earlier_all "$header" alice)"
    assert_eq "a legacy ALL file under earlier header $H: owned-all-h$H" "owned-all-h$H" "$(state_of alice legacy)"
    put alice-nopasswd "$(earlier_scoped "$header" alice)"
    assert_eq "a legacy scoped file under earlier header $H: owned-scoped-h$H" "owned-scoped-h$H" "$(state_of alice legacy)"
    put alice-nopasswd "$(earlier_all "$header" bob)"
    assert_eq "earlier header $H over another login's grant is not ours" "foreign" "$(state_of alice legacy)"
    put alice-nopasswd "$(printf '%s\nalice ALL=(ALL) NOPASSWD: /bin/launchctl, /bin/kill\n' "$header")"
    assert_eq "earlier header $H over an edited grant is not ours" "foreign" "$(state_of alice legacy)"
    reset_tree; put "repo-sudo-$ALICE_HEX" "$(earlier_all "$header" alice)"
    assert_eq "earlier header $H at the canonical path is not ours" "foreign" "$(state_of alice canonical)"
    reset_env; ENV_SET+=("SHIM_ID_UN=alice")
    hf "repo_sudo_resolve && repo_sudo_body legacy scoped-h$H"
    assert_eq "the content rendered for state scoped-h$H is that file, byte for byte" "$(earlier_scoped "$header" alice)" "$OUT"
done
reset_env; ENV_SET+=("SHIM_ID_UN=alice")
hf 'repo_sudo_resolve && repo_sudo_body legacy all-h4'
assert_eq "there is no fourth earlier header to render" "1" "$RC"
hf 'repo_sudo_resolve && repo_sudo_body canonical all-h1'
assert_eq "an earlier header never renders a canonical file" "1" "$RC"
# variants nobody can vouch for stay out of automatic removal
reset_tree; put alice-nopasswd "$(earlier_all '# Installed by $repo-sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md' alice)"
assert_eq "the rewritten name left unexpanded is a spelling no release wrote: foreign" "foreign" "$(state_of alice legacy)"
put alice-nopasswd "$(earlier_all '# Installed by myrepo-sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md' alice)"
assert_eq "the rewritten name expanded from some shell variable is not vouched for: foreign" "foreign" "$(state_of alice legacy)"
put alice-nopasswd "$(earlier_all "$HDR_H2" alice)
"
assert_eq "an earlier header with a trailing blank line is not ours" "foreign" "$(state_of alice legacy)"

# ---------------------------------------------------------------------------
echo ""
echo "4. Inclusion: only visudo -c listing the file counts, never its exit status"
# ---------------------------------------------------------------------------
# Each case replays a chain report captured from real visudo against the path
# named in the label.
chain() {   # <login> <fixture> <canonical|legacy>
    reset_env; ENV_SET+=("SHIM_ID_UN=$1" "SHIM_CHAIN=$FIX/$2.txt" "SHIM_CHAIN_RC=$(fx_rc "$2")")
    hf "repo_sudo_resolve && repo_sudo_chain \"\$(repo_sudo_path $3)\" && printf '%s\\n' \"\$REPO_CHAIN\""
}
chain first.last chain-dotted-legacy canonical
assert_eq "dotted legacy beside it: the canonical hex file is listed — included" "included" "$OUT"
chain first.last chain-dotted-legacy legacy
assert_eq "the reporter's case: the dotted legacy file is NOT listed although visudo -c exits 0" "ignored" "$OUT"
assert_eq "…and that captured chain did exit 0" "0" "$(fx_rc chain-dotted-legacy)"
assert_contains "…while visudo -cf on that file alone said it was fine" "$(cat "$FIX/candidate-dotted.txt")" "first.last-nopasswd: parsed OK"
assert_eq "…and cvtsudoers of that chain carries no rule for first.last: the file grants nothing" "0" \
    "$(grep -c '^first\.last ' "$FIX/cvtsudoers-ignored.txt")"
assert_contains "…until the canonical file exists: then cvtsudoers carries the rule" "$(cat "$FIX/cvtsudoers-canonical.txt")" "first.last ALL = (ALL) NOPASSWD: ALL"
chain first.last chain-dotted-syntax-error legacy
assert_eq "a syntax error inside the ignored dotted file still reads as ignored (visudo -c exits 0)" "ignored" "$OUT"
chain first.last chain-canonical-syntax-error canonical
assert_eq "a syntax error in a file sudo reads: invalid" "invalid" "$OUT"
reset_env; ENV_SET+=("SHIM_ID_UN=first.last" "SHIM_CHAIN=$FIX/chain-canonical-syntax-error.txt" "SHIM_CHAIN_RC=1")
hf 'repo_sudo_resolve && repo_sudo_chain "$DROPIN" && printf "%s\n" "$REPO_CHAIN_DETAIL"'
assert_contains "invalid chain detail quotes visudo" "$OUT" "syntax error"
chain first.last chain-wrong-mode canonical
assert_eq "a 0644 managed file: invalid" "invalid" "$OUT"
chain first.last chain-wrong-owner canonical
assert_eq "a user-owned managed file: invalid" "invalid" "$OUT"
chain first.last chain-insecure-dir canonical
assert_eq "an insecure include directory: visudo -c exits 0 and the file is simply not read" "ignored" "$OUT"
chain alice chain-without-file canonical
assert_eq "a clean chain that does not mention the file: ignored" "ignored" "$OUT"
chain alice chain-sudo-denied canonical
assert_eq "sudo itself refused to run visudo: unknown, not invalid" "unknown" "$OUT"

# Another spelling of the directory. visudo names a file the way its
# @includedir spells the directory: macOS lists /private/etc/sudoers.d/<file>
# for /etc/sudoers.d/<file>, and the captured report shows that naming. Such a
# line is proof about the path asked about only where the two are one file.
# The capture made /private/etc a SEPARATE tree in its container, so its
# report is replayed here against both layouts: the directory under a second
# name, and a different directory holding a file of the same name.
reset_tree
chain alice chain-private-etc canonical
assert_eq "the captured report as it stands names a file that is not the one asked about: ignored" "ignored" "$OUT"
put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
ln -s "$SD" "$SCRATCH/alias.d"
mkdir -p "$SCRATCH/elsewhere.d"
canonical_all alice "$ALICE_HEX" > "$SCRATCH/elsewhere.d/repo-sudo-$ALICE_HEX"
listed_under() {   # <directory>: the captured report with its include directory spelled that way
    sed "s#/private/etc/sudoers\\.d#$1#" "$FIX/chain-private-etc.txt" > "$SCRATCH/chain-listed.txt"
    reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_CHAIN=$SCRATCH/chain-listed.txt" "SHIM_CHAIN_RC=$(fx_rc chain-private-etc)")
}
listed_under "$SCRATCH/alias.d"
hf 'repo_sudo_resolve && repo_sudo_chain "$DROPIN" && printf "%s|%s\n" "$REPO_CHAIN" "$REPO_CHAIN_DETAIL"'
assert_eq "a real alias of the directory: the listed file is this file — included" \
    "included|$SCRATCH/alias.d/repo-sudo-$ALICE_HEX: parsed OK" "$OUT"
if log_has_write || log_has PROMPT || grep -qv '^-k -n ' "$LOG"; then
    no "settling which file is listed is read-only and non-interactive" "$(cat "$LOG")"
else
    ok "settling which file is listed is read-only and non-interactive"
fi
listed_under "$SCRATCH/elsewhere.d"
hf 'repo_sudo_resolve && repo_sudo_chain "$DROPIN" && printf "%s\n" "$REPO_CHAIN"'
assert_eq "two distinct files with one name: the listing is not about this file — ignored" "ignored" "$OUT"
listed_under "$SCRATCH/missing.d"
hf 'repo_sudo_resolve && repo_sudo_chain "$DROPIN" && printf "%s\n" "$REPO_CHAIN"'
assert_eq "a listed path that does not exist is not this file — ignored" "ignored" "$OUT"
listed_under "$SCRATCH/alias.d"; ENV_SET+=("SHIM_ACCESS_RC=1")
hf 'repo_sudo_resolve && repo_sudo_chain "$DROPIN" && printf "%s|%s\n" "$REPO_CHAIN" "$REPO_CHAIN_DETAIL"'
assert_eq "an alias whose identity cannot be read is unknown — neither listed nor ignored" \
    "unknown|cannot read whether $SCRATCH/alias.d/repo-sudo-$ALICE_HEX, which visudo lists, is $SD/repo-sudo-$ALICE_HEX" "$OUT"

# ---------------------------------------------------------------------------
echo ""
echo "5. Effect: the policy listing decides — cold, warm, overridden, ambiguous"
# ---------------------------------------------------------------------------
# Verdicts over the captured `sudo -l` outputs, cold unless the name says
# otherwise. Both scopes are read from one listing.
effect() {   # <fixture-name>
    reset_env; listing "$1"
    hf 'repo_sudo_effect all; a=$REPO_EFFECT; repo_sudo_effect scoped; printf "%s|%s\n" "$a" "$REPO_EFFECT"'
}
expect_effect() {   # <label> <fixture> <all> <scoped>
    effect "$2"
    assert_eq "$1 — ALL reads $3" "$3" "$(printf '%s\n' "$OUT" | cut -d'|' -f1)"
    assert_eq "$1 — scoped reads $4" "$4" "$(printf '%s\n' "$OUT" | cut -d'|' -f2)"
}
expect_effect "ALL grant on an admin host (listing wrapped at 80 columns)" listing-all verified broader
expect_effect "ALL grant, unwrapped pipe form" listing-all-pipe verified broader
expect_effect "scoped grant on an admin host" listing-scoped passwd verified
expect_effect "scoped grant, unwrapped pipe form" listing-scoped-pipe passwd verified
expect_effect "scoped grant beside unrelated NOPASSWD rules and an expanded alias" listing-scoped-unrelated passwd verified
expect_effect "sticky tags in an earlier entry" listing-mixed-tags none verified
expect_effect "later PASSWD rule takes pkill out of ALL" listing-overridden overridden partial
expect_effect "later PASSWD rule takes pkill out of a scoped grant" listing-scoped-narrowed passwd partial
expect_effect "later rule with arguments: not verifiable, so ambiguous" listing-ambiguous-args passwd partial
expect_effect "hand-edited NOPASSWD: ALL, !/bin/sh" listing-negated overridden broader
expect_effect "legacy ALL and canonical scoped both in effect" listing-both-paths verified broader
expect_effect "include listed first: the main file's later PASSWD rule wins" listing-include-first overridden partial
expect_effect "PASSWD-only policy with a WARM credential" listing-passwd-only-warm passwd passwd
expect_effect "no privilege at all" listing-none none none
expect_effect "listing refused cold under a PASSWD-only policy" listing-passwd-cold unknown unknown
expect_effect "listing refused cold: inert dotted legacy file, PASSWD-only rule" listing-ignored-legacy-cold unknown unknown
expect_effect "listing refused under Defaults listpw=always although ALL is passwordless" listing-listpw-always unknown unknown
expect_effect "long (-ll) output is not the format the interpreter reads: unknown, never verified" listing-all-long unknown unknown

POLICY="$SCRATCH/synthetic-listing.txt"
printf '%s\n' '    (ALL) NOPASSWD: ALL' '    (root) PASSWD: /usr/bin/true' \
    '    (root) NOPASSWD: /usr/bin/true' > "$POLICY"
reset_env; ENV_SET+=("SHIM_LISTING=$POLICY")
hf 'repo_sudo_effect all; printf "%s\n" "$REPO_EFFECT"'
assert_eq "a later exact passwordless rule restores universal access" "verified" "$OUT"
printf '%s\n' '    (ALL, !root) NOPASSWD: ALL' > "$POLICY"
hf 'repo_sudo_effect all; printf "%s\n" "$REPO_EFFECT"'
assert_eq "a run-as exclusion of root precludes verification" "none" "$OUT"
printf '%s\n' '    (ALL, !#0, root) NOPASSWD: ALL' > "$POLICY"
hf 'repo_sudo_effect all; printf "%s\n" "$REPO_EFFECT"'
assert_eq "a later run-as inclusion restores root applicability" "verified" "$OUT"
printf '%s\n' '    (root : wheel) NOPASSWD: ALL' > "$POLICY"
hf 'repo_sudo_effect all; printf "%s\n" "$REPO_EFFECT"'
assert_eq "uncertain root group applicability is reported as ambiguous" "ambiguous" "$OUT"

# Path identity. sudo matches a rule to a command by file name, canonical
# directory and file identity (match_command.c), so another spelling of the
# same file is the same command and a different file of that name is not. A
# scratch tree stands in for a merged /usr, where /bin is a link to /usr/bin;
# the allowlist is re-rooted on it, so nothing depends on this host's layout
# and nothing is written outside the scratch directory.
ROOT="$SCRATCH/root"
mkdir -p "$ROOT/usr/bin" "$ROOT/usr/sbin" "$ROOT/opt" "$ROOT/alt"
ln -s usr/bin "$ROOT/bin"
for tool in launchctl pkill renice true; do : > "$ROOT/usr/bin/$tool"; done
: > "$ROOT/usr/sbin/spctl"
ln -s ../usr/bin/pkill "$ROOT/opt/pkill"   # the same file, reached through another directory
: > "$ROOT/alt/pkill"                      # another file with the same name
ROOT_SCOPED="$ROOT/bin/launchctl, $ROOT/usr/bin/pkill, $ROOT/usr/sbin/spctl, $ROOT/usr/bin/renice"
ROOT_GRANT="    (ALL) NOPASSWD: $ROOT_SCOPED"
identity() {   # <scope> <listing line>...: "<verdict> <detail>" for that listing
    local scope="$1"; shift
    printf '%s\n' "$@" > "$POLICY"
    reset_env; ENV_SET+=("SHIM_LISTING=$POLICY")
    hf "REPO_SUDO_SCOPED='$ROOT_SCOPED'
repo_sudo_effect $scope; printf '%s %s\\n' \"\$REPO_EFFECT\" \"\$REPO_EFFECT_DETAIL\""
}
if [[ "$ROOT" =~ ^/[a-zA-Z0-9_/.+-]+$ ]]; then
    identity scoped "$ROOT_GRANT" "    (ALL) PASSWD: $ROOT/bin/pkill"
    assert_eq "a later restriction under another spelling of the command takes it out of the scope" \
        "partial $ROOT/usr/bin/pkill (passwd)" "$OUT"
    assert_eq "…read from one listing call" "1" "$(grep -c '^-k -n -l$' "$LOG")"
    if log_has_write; then
        no "settling path identity writes nothing" "$(cat "$LOG")"
    else
        ok "settling path identity writes nothing"
    fi
    identity scoped "$ROOT_GRANT" "    (ALL) PASSWD: $ROOT/usr/bin/pkill" "    (ALL) NOPASSWD: $ROOT/bin/pkill"
    assert_eq "a later restoration under another spelling puts the command back in the scope" "verified " "$OUT"
    identity all '    (ALL) NOPASSWD: ALL' "    (ALL) PASSWD: $ROOT/usr/bin/true" "    (ALL) NOPASSWD: $ROOT/bin/true"
    assert_eq "ALL: a later restoration under another spelling is not read as overridden" \
        "verified (ALL) NOPASSWD: ALL" "$OUT"
    identity all '    (ALL) NOPASSWD: ALL' "    (ALL) NOPASSWD: $ROOT/usr/bin/true" "    (ALL) PASSWD: $ROOT/bin/true"
    assert_eq "ALL: a later restriction under another spelling overrides the earlier exact rule" \
        "overridden (ALL) PASSWD: $ROOT/bin/true" "$OUT"
    identity scoped "$ROOT_GRANT" "    (ALL) PASSWD: $ROOT/alt/pkill"
    assert_eq "a different file with the same name is a different command" "verified " "$OUT"
    identity scoped "$ROOT_GRANT" "    (ALL) PASSWD: $ROOT/opt/pkill"
    assert_eq "one file reached through another directory is not settled: ambiguous" \
        "partial $ROOT/usr/bin/pkill (ambiguous) (ALL) PASSWD: $ROOT/opt/pkill" "$OUT"
    identity scoped "$ROOT_GRANT" "    (ALL) PASSWD: $ROOT/missing/pkill"
    assert_eq "a spelling whose directory does not resolve is not settled: ambiguous" \
        "partial $ROOT/usr/bin/pkill (ambiguous) (ALL) PASSWD: $ROOT/missing/pkill" "$OUT"
    identity scoped "$ROOT_GRANT" "    (ALL) PASSWD: $ROOT/opt/pkill" "    (ALL) NOPASSWD: $ROOT/usr/bin/pkill"
    assert_eq "an exact rule after the unsettled one decides again" "verified " "$OUT"
    # the interpreter on its own, with no identity supplied, must not guess
    printf '%s\n' "$ROOT_GRANT" "    (ALL) PASSWD: $ROOT/bin/pkill" > "$POLICY"
    hf "awk -v scope=scoped -v allow='$ROOT_SCOPED' \"\$REPO_SUDO_AWK\" '$POLICY'"
    assert_eq "without identity the interpreter reads another spelling as ambiguous, never as verified" \
        "partial $ROOT/usr/bin/pkill (ambiguous) (ALL) PASSWD: $ROOT/bin/pkill" "$OUT"
    printf '%s\n' '    (ALL) NOPASSWD: ALL' "    (ALL) PASSWD: $ROOT/usr/bin/true" "    (ALL) NOPASSWD: $ROOT/bin/true" > "$POLICY"
    hf "awk -v scope=all -v allow='$ROOT_SCOPED' \"\$REPO_SUDO_AWK\" '$POLICY'"
    assert_eq "…and an unsettled restoration under ALL as ambiguous, never as verified or overridden" \
        "ambiguous (ALL) NOPASSWD: $ROOT/bin/true" "$OUT"

    # the root transaction settles identity too: a scoped install whose
    # listing takes pkill back under the other spelling is rolled back
    reset_tree
    printf '%s\n' "$ROOT_GRANT" "    (ALL) PASSWD: $ROOT/bin/pkill" > "$POLICY"
    reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped" "SHIM_LISTING=$POLICY")
    run_bash "$F_HELPERS
REPO_SUDO_SCOPED='$ROOT_SCOPED'
MODE=install
$F_PREVIEW"
    TOKEN="$(sed -n 's/^Confirmation token: //p' <<< "$OUT")"
    run_bash "$F_TRANSACTION
$F_HELPERS
REPO_SUDO_SCOPED='$ROOT_SCOPED'
MODE=install CONFIRMED='$TOKEN' repo_sudo_apply"
    assert_eq "an install whose scope a later alternate spelling narrows exits non-zero" "1" "$RC"
    assert_contains "…naming the command, settled inside the root transaction" "$OUT" \
        "the policy listing reads partial for passwordless scoped, not verified ($ROOT/usr/bin/pkill (passwd))"
    assert_eq "…and the unverified drop-in is removed again" "0" "$(count_files "repo-sudo-$ALICE_HEX")"
else
    skip "path identity over a scratch tree" "the scratch path $ROOT cannot be written as a sudoers command"
fi

# the verdicts carry the rule responsible
reset_env; listing listing-overridden
hf 'repo_sudo_effect all && printf "%s\n" "$REPO_EFFECT_DETAIL"'
assert_contains "overridden names the later rule" "$OUT" "PASSWD: /usr/bin/pkill"
reset_env; listing listing-scoped-narrowed
hf 'repo_sudo_effect scoped && printf "%s\n" "$REPO_EFFECT_DETAIL"'
assert_eq "a narrowed scoped grant names the command that lost passwordless sudo" "/usr/bin/pkill (passwd)" "$OUT"
reset_env; listing listing-both-paths
hf 'repo_sudo_effect scoped && printf "%s\n" "$REPO_EFFECT_DETAIL"'
assert_contains "broader names the NOPASSWD: ALL entry" "$OUT" "(ALL) NOPASSWD: ALL"
reset_env; listing listing-passwd-cold
hf 'repo_sudo_effect all && printf "%s\n" "$REPO_EFFECT_DETAIL"'
assert_contains "unknown quotes why the listing was unavailable" "$OUT" "a password is required"

# the evidence behind the two verdicts that matter most
assert_eq "captured: sudo -n true SUCCEEDS with a cached password under a PASSWD-only policy" "rc=0" "$(cat "$FIX/effect-warm-passwd-only.txt")"
assert_eq "captured: under listpw=always the listing is refused while sudo -k -n true succeeds" "rc=0" "$(cat "$FIX/effect-listpw-always-true.txt")"
assert_eq "captured: last match wins — the later PASSWD rule really asks for a password" "rc=1" "$(cat "$FIX/effect-include-first-pkill.txt")"
assert_eq "captured: the inert dotted legacy file leaves sudo asking for a password right after a login" "1" "$(sed -n 's/^rc=//p' "$FIX/effect-ignored-legacy-warm.txt")"

# the effect check is the listing and nothing else
reset_env; listing listing-all
hf 'repo_sudo_effect all'
assert_eq "it is a single sudo -k -n -l" "1" "$(grep -c '^-k -n -l$' "$LOG")"
if log_has_write || log_matches '^(true|-k -n true)$'; then
    no "no cold probe, no command and no write is run for a verdict" "$(cat "$LOG")"
else
    ok "no cold probe, no command and no write is run for a verdict"
fi

# ---------------------------------------------------------------------------
echo ""
echo "6. Status: read-only, never prompts, tells an inert file from a working one"
# ---------------------------------------------------------------------------
status() {   # [-- env set by caller]: helpers + status fence in one call
    run_bash "$F_HELPERS
$F_STATUS"
}
reset_tree
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1")
run_bash "$F_HELPERS
$F_STATE"
assert_eq "the state fence exits 0 on an empty tree" "0" "$RC"
assert_contains "…and reports both paths" "$OUT" "canonical  $SD/repo-sudo-$ALICE_HEX
           file:  absent
legacy     $SD/alice-nopasswd"
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
BEFORE="$(mtime "$SD/repo-sudo-$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1"); listing listing-all
status
assert_eq "status exits 0" "0" "$RC"
assert_contains "the canonical file is owned-all" "$OUT" "owned-all"
assert_contains "…and visudo -c lists it" "$OUT" "reads it"
assert_contains "the ALL scope is verified" "$OUT" "all:    verified"
assert_contains "scoped is reported broader, with the granting rule" "$OUT" "broader"
assert_contains "…with the rule behind the broader verdict" "$OUT" "(ALL) NOPASSWD: ALL"
if log_has PROMPT; then
    no "status never needs a prompt" "$(grep PROMPT "$LOG")"
else
    ok "status never needs a prompt"
fi
if grep -qv '^-k -n ' "$LOG"; then
    no "every sudo in status is non-interactive" "$(grep -v '^-k -n ' "$LOG")"
else
    ok "every sudo in status is non-interactive"
fi
if log_has_write; then
    no "status issues no write, delete, cache-invalidating or authenticating call" "$(cat "$LOG")"
else
    ok "status issues no write, delete, cache-invalidating or authenticating call"
fi
assert_eq "status leaves the file's mtime alone" "$BEFORE" "$(mtime "$SD/repo-sudo-$ALICE_HEX")"

reset_tree; put "first.last-nopasswd" "$(legacy_all first.last)"
reset_env; ENV_SET+=("SHIM_ID_UN=first.last" "SHIM_STRICT_PROMPT=1"); listing listing-ignored-legacy-cold
status
assert_contains "the dotted legacy file is reported owned" "$OUT" "owned-all"
assert_contains "…and marked as not read by sudo" "$OUT" "DOES NOT READ IT"
assert_contains "…with cold credentials the effect is unknown" "$OUT" "unknown"
assert_not_contains "an inert file is never reported as verified" "$OUT" "verified"

reset_tree; put "repo-sudo-$ALICE_HEX" "someone else's file"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1")
status
assert_contains "a foreign file is reported as foreign" "$OUT" "foreign"
assert_eq "…and left untouched" "someone else's file" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"

reset_tree; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_ACCESS_RC=1" "SHIM_STRICT_PROMPT=1")
status
assert_contains "without access the files are unknown" "$OUT" "unknown"
assert_not_contains "…never absent" "$OUT" "absent"

reset_tree; put "alice-nopasswd" "$(legacy_all alice)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1"); listing listing-all
status
assert_contains "a working legacy grant is reported as owned" "$OUT" "owned-all"
assert_contains "…at the legacy path, and read by sudo" "$OUT" "alice-nopasswd
           file:  owned-all
           sudo:  reads it"

# A NOPASSWD: ALL rule with an exception. The four scoped commands are
# passwordless and the rule grants more than those four, but not everything:
# only "all: verified" is unrestricted access. Status and the posture check
# (section 11) print the same policy lines for it and read them from one
# definition, so the two commands cannot describe that grant differently.
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1"); listing listing-negated
status
EXCEPTED='all:    overridden
        (ALL) NOPASSWD: ALL, !/bin/sh
scoped: broader
        (ALL) NOPASSWD: ALL, !/bin/sh'
assert_contains "status reports a broad grant with its exception: ALL overridden, scoped broader" "$OUT" "$EXCEPTED"
assert_not_contains "…and never verified blanket access" "$OUT" "all:    verified"
STATUS_POLICY="$(sed -n '/^all: /,$p' <<< "$OUT")"
# prose <file>: the document folded onto one line, so a reflowed paragraph still matches
prose() { tr '\n' ' ' < "$1" | tr -s '[:space:]' ' '; }
REF_PROSE="$(prose "$SUDO_REF")"
SUDO_PROSE="$(prose "$SUDO_MD")"
assert_contains "the reference reserves unrestricted access for all: verified" "$REF_PROSE" \
    '`all: verified` — unrestricted passwordless sudo. No other verdict on either line supports that claim.'
assert_contains "…and defines broader beside an exception as a grant in effect that is not unrestricted" "$REF_PROSE" \
    'Beside `all: overridden` or `all: ambiguous` it is a broad grant with an exception'
assert_contains "status reads the policy lines from that definition" "$SUDO_PROSE" \
    'read both lines as "Policy verdicts" in step 1'"'"'s reference defines them. Only `all: verified` is unrestricted passwordless sudo.'
assert_contains "the posture check reads them from the same definition" "$REF_PROSE" \
    'Read the `all:` and `scoped:` lines as "Policy verdicts" above defines them'
assert_contains "…and grades that listing as a broad grant with an exception" "$REF_PROSE" \
    '**warn**: `all: overridden`, or `scoped: broader` without `all: verified` — a broad grant with an exception.'
assert_not_contains "status does not call a broader grant all-powerful" "$SUDO_PROSE" "all-powerful"
assert_not_contains "the posture check does not call every scope short of verified a grant that is not in effect" \
    "$REF_PROSE" 'or its scope is not `verified`'

# ---------------------------------------------------------------------------
echo ""
echo "7. Install: fresh, scoped, collision pair"
# ---------------------------------------------------------------------------
preview() {
    run_bash "$F_HELPERS
MODE=$1
$F_PREVIEW"
}
apply_preview() {
    local token
    preview "$1"
    [ "$RC" -eq 0 ] || return 0
    token="$(sed -n 's/^Confirmation token: //p' <<< "$OUT")"
    [ -n "$token" ] || return 0
    run_bash "$F_TRANSACTION
$F_HELPERS
MODE=$1 CONFIRMED='$token' repo_sudo_apply"
}
install() { apply_preview install; }
remove() { apply_preview remove; }
reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
install
assert_eq "fresh ALL install exits 0" "0" "$RC"
assert_eq "the canonical file holds header, owner marker and the exact grant" "$(canonical_all alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
assert_eq "installed mode 0440" "440" "$(file_mode "$SD/repo-sudo-$ALICE_HEX")"
if [ "$(log_line_of '^visudo -cf ')" -lt "$(log_line_of '^mv ')" ]; then
    ok "the candidate is validated before it is moved"
else
    no "the candidate is validated before it is moved" "$(cat "$LOG")"
fi
if [ "$(log_line_of '^mv ')" -lt "$(log_line_of '^visudo -c$')" ]; then
    ok "the full-chain inclusion check runs after the move"
else
    no "the full-chain inclusion check runs after the move" "$(cat "$LOG")"
fi
assert_eq "verification queries the confirmed login inside the authorized process" "1" \
    "$(grep -c '^-n -l -U alice$' "$LOG")"
if [ -n "$(tmp_files_left)" ]; then
    no "the mktemp candidate is removed" "$(tmp_files_left)"
else
    ok "the mktemp candidate is removed"
fi
assert_contains "the fence reports the installed path" "$OUT" "installed: $SD/repo-sudo-$ALICE_HEX"
assert_eq "no legacy file is created" "absent" "$(state_of alice legacy)"

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped"); listing listing-scoped
install
assert_eq "fresh scoped install exits 0" "0" "$RC"
assert_eq "the scoped file holds the unchanged allowlist" "$(canonical_scoped alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
if log_matches '(^| )(launchctl|pkill|spctl|renice|true)( |$)'; then
    no "a scoped install runs no command probe" "$(cat "$LOG")"
else
    ok "a scoped install runs no command probe — only the listing proves it"
fi

reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped"); listing listing-scoped
install
assert_eq "a same-scope rerun exits 0" "0" "$RC"
if log_matches '^(mv|visudo -cf) '; then
    no "a same-scope rerun writes nothing" "$(cat "$LOG")"
else
    ok "a same-scope rerun writes nothing"
fi

reset_tree
reset_env; ENV_SET+=("SHIM_ID_UN=first.last"); listing listing-all
install
assert_eq "first.last installs ALL" "0" "$RC"
reset_env; ENV_SET+=("SHIM_ID_UN=first_last" "SCOPE=scoped"); listing listing-scoped
install
assert_eq "first_last installs scoped beside it" "0" "$RC"
assert_eq "two distinct files exist" "2" "$(count_files '*')"
assert_eq "first.last's file" "$(canonical_all first.last "$DOT_HEX")" "$(content_of "$SD/repo-sudo-$DOT_HEX")"
assert_eq "first_last's file" "$(canonical_scoped first_last "$UNDER_HEX")" "$(content_of "$SD/repo-sudo-$UNDER_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=first.last"); listing listing-all
remove
assert_eq "first.last removes its own grant" "0" "$RC"
assert_eq "removing first.last leaves first_last's file untouched" "$(canonical_scoped first_last "$UNDER_HEX")" "$(content_of "$SD/repo-sudo-$UNDER_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=first_last"); listing listing-scoped
run_bash "$F_HELPERS
$F_STATUS"
assert_contains "…and first_last's rule is still in effect" "$OUT" "scoped: verified"
assert_eq "…while first.last's file is gone" "0" "$(count_files "repo-sudo-$DOT_HEX")"

# ---------------------------------------------------------------------------
echo ""
echo "8. Install: legacy repair, both paths, refusals"
# ---------------------------------------------------------------------------
# the reporter's machine: an inert dotted legacy file, the same scope requested
reset_tree; put "first.last-nopasswd" "$(legacy_all first.last)"
reset_env; ENV_SET+=("SHIM_ID_UN=first.last"); listing listing-all
install
assert_eq "repairing an inert same-scope legacy file exits 0" "0" "$RC"
assert_eq "the canonical file is written" "$(canonical_all first.last "$DOT_HEX")" "$(content_of "$SD/repo-sudo-$DOT_HEX")"
assert_eq "the owned legacy file is retired" "0" "$(count_files 'first.last-nopasswd')"
if [ "$(log_line_of '^visudo -c$')" -lt "$(log_line_of '^rm -f .*first.last-nopasswd$')" ]; then
    ok "the legacy file is removed only after the chain lists its replacement"
else
    no "the legacy file is removed only after the chain lists its replacement" "$(cat "$LOG")"
fi

reset_tree; put "first.last-nopasswd" "first.last ALL=(ALL) NOPASSWD: /bin/kill"
reset_env; ENV_SET+=("SHIM_ID_UN=first.last"); listing listing-all
install
assert_eq "an install beside a foreign legacy file exits 0" "0" "$RC"
assert_eq "the foreign legacy file survives" "first.last ALL=(ALL) NOPASSWD: /bin/kill" "$(content_of "$SD/first.last-nopasswd")"

reset_tree; put "alice-nopasswd" "$(legacy_all alice)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped"); listing listing-scoped
install
assert_eq "a scope change from a legacy grant exits 0" "0" "$RC"
assert_eq "the canonical scoped file is in place" "$(canonical_scoped alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
assert_eq "the legacy ALL file is retired" "0" "$(count_files 'alice-nopasswd')"
assert_contains "the fence says the legacy file was retired" "$OUT" "retired the legacy file"

reset_tree; put "alice-nopasswd" "$(legacy_all alice)"; put "repo-sudo-$ALICE_HEX" "$(canonical_scoped alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped"); listing listing-scoped
install
assert_eq "retiring a legacy file beside a verified canonical one exits 0" "0" "$RC"
if log_matches "^mv .* $SD/repo-sudo-$ALICE_HEX$|^visudo -cf "; then
    no "no rewrite when the canonical file already carries the scope" "$(cat "$LOG")"
else
    ok "no rewrite when the canonical file already carries the scope"
fi
assert_eq "the legacy file is retired" "0" "$(count_files 'alice-nopasswd')"

# refusals: nothing this command cannot verify as its own is ever replaced
refusal() {   # <label> [content [extra env]]
    reset_tree
    if [ -n "${2:-}" ]; then put "repo-sudo-$ALICE_HEX" "$2"; fi
    reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
    if [ -n "${3:-}" ]; then ENV_SET+=("$3"); fi
    install
    assert_eq "$1: exits non-zero" "1" "$RC"
    assert_contains "$1: says it refuses" "$OUT" "refusing to"
    if log_matches '^(mv|visudo -cf) '; then no "$1: writes nothing" "$(cat "$LOG")"; else ok "$1: writes nothing"; fi
    if [ -n "${2:-}" ]; then
        assert_eq "$1: the file is preserved" "$2" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
    fi
}
refusal "a foreign file at the canonical path" "someone else's file"
refusal "a legacy layout at the canonical path" "$(legacy_all alice)"
refusal "a file that cannot be read" "$(canonical_all alice "$ALICE_HEX")" "SHIM_UNREADABLE=$SD/repo-sudo-$ALICE_HEX"
refusal "a session that cannot inspect the directory" "" "SHIM_ACCESS_RC=1"
reset_tree; mkdir -p "$SD/other"; ln -s "$SD/other" "$SD/repo-sudo-$ALICE_HEX"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
install
assert_eq "a symlink at the canonical path: exits non-zero" "1" "$RC"
assert_eq "…and the symlink is preserved" "other" "$(basename "$(readlink "$SD/repo-sudo-$ALICE_HEX")")"

# ---------------------------------------------------------------------------
echo ""
echo "9. Install: a failed check rolls back; a failed rollback is reported"
# ---------------------------------------------------------------------------
reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_DIR_IGNORED=1"); listing listing-all
install
assert_eq "a file sudo does not list fails the install" "1" "$RC"
assert_contains "…naming the inclusion failure" "$OUT" "sudo does not read"
assert_eq "…and is removed again" "" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
assert_contains "…after the chain is re-validated" "$OUT" "parsed OK"

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
install
assert_eq "a listing without the NOPASSWD rule fails the install" "1" "$RC"
assert_contains "…reporting passwd as the reason" "$OUT" "passwd"
assert_eq "…and the fresh file is removed" "" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"

reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_scoped alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
install
assert_eq "a scope change to ALL that is not in effect exits non-zero" "1" "$RC"
assert_eq "the previous scoped grant is restored exactly" "$(canonical_scoped alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
assert_eq "…at mode 0440" "440" "$(file_mode "$SD/repo-sudo-$ALICE_HEX")"
assert_contains "…and the message says so" "$OUT" "previous policy restored"

# A scoped install on a host where another rule grants NOPASSWD: ALL. The four
# commands are passwordless, so the failure is not that the scope is "not in
# effect": the listing reads broader than what was confirmed.
reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped"); listing listing-all
install
assert_eq "a scoped install the listing reads as broader exits non-zero" "1" "$RC"
assert_contains "…saying what the listing reads, with the rule behind it" "$OUT" \
    "the policy listing reads broader for passwordless scoped, not verified ((ALL) NOPASSWD: ALL)"
assert_not_contains "…never that passwordless scoped access is not in effect" "$OUT" "not in effect"
assert_eq "…and the unverified drop-in is removed again" "0" "$(count_files "repo-sudo-$ALICE_HEX")"

reset_tree; put "alice-nopasswd" "$(legacy_all alice)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_BREAK_AFTER_RM=1"); listing listing-scoped
install
assert_eq "a chain that breaks when the legacy file is retired exits non-zero" "1" "$RC"
assert_eq "the legacy grant is put back" "$(legacy_all alice)" "$(content_of "$SD/alice-nopasswd")"
assert_eq "…and the new canonical file is removed" "" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_CANDIDATE_RC=1"); listing listing-all
install
assert_eq "a candidate that fails visudo -cf exits non-zero" "1" "$RC"
assert_contains "…and says nothing was installed" "$OUT" "nothing installed"
if log_matches '^mv -f [^ ]*/candidate '; then no "a failed candidate is never copied" "$(cat "$LOG")"; else ok "a failed candidate is never copied"; fi
assert_eq "the scratch file is cleaned up" "" "$(tmp_files_left)"

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=bogus"); listing listing-all
install
assert_eq "an unknown SCOPE is refused before anything is written" "1" "$RC"
assert_contains "…by name" "$OUT" "SCOPE must be all or scoped"
if log_matches '^mv '; then no "an unknown SCOPE writes nothing" "$(cat "$LOG")"; else ok "an unknown SCOPE writes nothing"; fi

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_TRANSACTION_RC=1"); listing listing-all
install
assert_eq "an authentication that cannot happen exits non-zero before any change" "1" "$RC"
if log_matches '^mv '; then no "no authentication, no write" "$(cat "$LOG")"; else ok "no authentication, no write"; fi

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_MOVE_FAIL=1"); listing listing-all
install
assert_eq "a failed candidate move exits non-zero" "1" "$RC"
assert_contains "…through the rollback path" "$OUT" "could not write"
assert_eq "the scratch file is still cleaned up" "" "$(tmp_files_left)"

reset_tree
BOB_HEX=626f62
put "repo-sudo-$BOB_HEX" "$(canonical_all bob "$BOB_HEX")"
put bob-nopasswd "$(legacy_all bob)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_RM_FAIL=1"); listing listing-passwd-only-warm
install
assert_eq "a failed effect check whose rollback also fails exits non-zero" "1" "$RC"
assert_contains "…and reports the rollback failure" "$OUT" "ROLLBACK FAILED"
assert_eq "…truthfully: the file is still there" "$(canonical_all alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
assert_contains "…with the step that undoes it by hand" "$OUT" "remove $SD/repo-sudo-$ALICE_HEX (this run created it)"
assert_eq "…and the transaction lock released" "0" "$(count_files '.repo-sudo.lock')"

SAVED="$(printf '%s\n' "$SD"/.repo-sudo.txn.*)"
# Bob encounters Alice's journal through the normal preview, even though his
# own grant already verifies. Completing its instructions restores the tree.
reset_env; ENV_SET+=("SHIM_ID_UN=bob"); listing listing-all
install
assert_eq "the next login is stopped for the unfinished install" "1" "$RC"
assert_contains "the journal remembers the newly created grant" "$OUT" "remove $SD/repo-sudo-$ALICE_HEX (this run created it)"
assert_not_contains "no recovery step touches Bob's files" "$OUT" "remove $SD/repo-sudo-$BOB_HEX"
assert_contains "validate before retiring the stage" "$OUT" "run visudo -c"
rm -f "$SD/repo-sudo-$ALICE_HEX"
rm -rf "$SAVED"
assert_eq "the original absence is restored" "0" "$(count_files "repo-sudo-$ALICE_HEX")"
assert_eq "Bob's canonical policy survives" "$(canonical_all bob "$BOB_HEX")" "$(content_of "$SD/repo-sudo-$BOB_HEX")"
assert_eq "Bob's legacy policy survives" "$(legacy_all bob)" "$(content_of "$SD/bob-nopasswd")"

# A rollback that cannot put the previous grant back: the saved copy is kept,
# the lock is not, and the documented recovery ends with a transaction that
# can start again.
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_scoped alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_RESTORE_FAIL=1"); listing listing-passwd-only-warm
install
assert_eq "a rollback that cannot restore the previous grant exits non-zero" "1" "$RC"
assert_contains "…and is reported as failed" "$OUT" "ROLLBACK FAILED"
assert_eq "one directory of saved files survives" "1" "$(count_files '.repo-sudo.txn.*')"
SAVED="$(printf '%s\n' "$SD"/.repo-sudo.txn.*)"
assert_contains "the report names that directory" "$OUT" "saved files are in $SAVED"
assert_contains "…and which saved file goes back to which path" "$OUT" \
    "restore $SAVED/canonical to $SD/repo-sudo-$ALICE_HEX"
assert_contains "…and that the directory is removed last" "$OUT" "remove $SAVED"
assert_eq "the saved copy is the previous grant, byte for byte" "0" \
    "$(cmp -s "$SAVED/canonical" <(canonical_scoped alice "$ALICE_HEX"); echo "$?")"
assert_eq "the failed transaction released its lock" "0" "$(count_files '.repo-sudo.lock')"
# before the recovery: no new change, and the saved copy is not touched
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
remove
assert_eq "a transaction before the recovery is refused" "1" "$RC"
assert_contains "…pointing at the saved files" "$OUT" "an earlier transaction did not finish and its saved files are still in $SAVED"
if log_matches '^(mv|rm -f [^ ]*repo-sudo-) '; then
    no "…without changing policy" "$(cat "$LOG")"
else
    ok "…without changing policy"
fi
assert_eq "…leaving the drop-in in place" "1" "$(count_files "repo-sudo-$ALICE_HEX")"
assert_eq "…the saved copy intact" "0" \
    "$(cmp -s "$SAVED/canonical" <(canonical_scoped alice "$ALICE_HEX"); echo "$?")"
assert_eq "…and its own lock released" "0" "$(count_files '.repo-sudo.lock')"
# the documented recovery, as the operator runs it: restore the reported
# backup to its path, validate, remove the reported directory. (An
# unprivileged test user cannot overwrite a 0440 file in place, so the copy
# goes to a cleared path; root's cp -p needs no such step.)
rm -f "$SD/repo-sudo-$ALICE_HEX"
cp -p "$SAVED/canonical" "$SD/repo-sudo-$ALICE_HEX"
rm -rf "$SAVED"
assert_eq "the recovery puts the previous grant back exactly" "0" \
    "$(cmp -s "$SD/repo-sudo-$ALICE_HEX" <(canonical_scoped alice "$ALICE_HEX"); echo "$?")"
assert_eq "…at mode 0440" "440" "$(file_mode "$SD/repo-sudo-$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
install
assert_eq "a new transaction starts after the recovery" "0" "$RC"
assert_contains "…and completes" "$OUT" "installed: $SD/repo-sudo-$ALICE_HEX (all)"
assert_eq "…leaving no lock" "0" "$(count_files '.repo-sudo.lock')"
assert_eq "…and no saved files" "0" "$(count_files '.repo-sudo.txn.*')"

# A verified removal can outlive its cleanup. Retrying the very same removal
# would normally find no grant and return at preview time.
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_CLEANUP_FAIL=1"); listing listing-passwd-only-warm
remove
assert_eq "a cleanup error after verified removal exits nonzero" "1" "$RC"
assert_contains "the caller learns which phase failed" "$OUT" "staging cleanup failed at"
assert_eq "the removal remains in force" "0" "$(count_files "repo-sudo-$ALICE_HEX")"
assert_eq "the remaining backup is marked disposable" "1" "$(count_files '.repo-sudo.cleanup.*/canonical')"
assert_eq "recovery will never classify it as pending rollback" "0" "$(count_files '.repo-sudo.txn.*')"
assert_eq "the cleanup failure released the lock" "0" "$(count_files '.repo-sudo.lock')"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
remove
assert_eq "confirmed retry completes cleanup" "0" "$RC"
assert_contains "the retry reports that policy was preserved" "$OUT" "Finished staging cleanup"
assert_not_contains "the retry offers no restore step" "$OUT" "restore "
assert_eq "no disposable stage remains" "0" "$(count_files '.repo-sudo.cleanup.*')"
assert_eq "the verified removal still holds" "0" "$(count_files "repo-sudo-$ALICE_HEX")"

# A different request during a cleanup retry must preserve the verified scope.
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped" "SHIM_CLEANUP_FAIL=1"); listing listing-scoped
install
assert_eq "cleanup after a verified scope change also reports failure" "1" "$RC"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-scoped
run_bash "$F_TRANSACTION
$F_HELPERS
MODE=remove CONFIRMED='remove:$ALICE_HEX:all:owned-scoped:absent' repo_sudo_apply"
assert_eq "a normal change token cannot authorize staging cleanup" "1" "$RC"
assert_eq "the unconfirmed cleanup preserves its stage" "1" "$(count_files '.repo-sudo.cleanup.*')"
remove
assert_eq "only the cleanup preview was applied" "0" "$RC"
assert_contains "the operator must preview removal separately" "$OUT" "Preview any new change separately"
assert_eq "verified scoped policy survives cleanup byte for byte" "0" \
    "$(cmp -s "$SD/repo-sudo-$ALICE_HEX" <(canonical_scoped alice "$ALICE_HEX"); echo "$?")"
assert_eq "the cleanup retry leaves no staging or lock directories" "0" "$(count_files '.repo-sudo.*')"

reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped" "SHIM_ONLY_MANAGED_AUTH=1"); listing listing-passwd-only-warm
install
assert_eq "narrowing the only ALL grant rolls back after a failed policy check" "1" "$RC"
assert_eq "rollback restores the ALL grant byte for byte" "0" "$(cmp -s "$SD/repo-sudo-$ALICE_HEX" <(canonical_all alice "$ALICE_HEX"); echo "$?")"
assert_contains "the built-in verifier and rollback keep their original authorization" "$OUT" "previous policy restored"
assert_eq "only one root transaction was authorized" "1" "$(grep -c '^sudo transaction$' "$LOG")"
listing listing-scoped
install
assert_eq "narrowing the only ALL grant succeeds when the scope verifies" "0" "$RC"
assert_eq "the scoped replacement is exact" "0" "$(cmp -s "$SD/repo-sudo-$ALICE_HEX" <(canonical_scoped alice "$ALICE_HEX"); echo "$?")"

for name in "repo-sudo-$ALICE_HEX" alice-nopasswd; do
    reset_tree
    put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
    put alice-nopasswd "$(legacy_all alice)"
    reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped" "SHIM_BACKUP_FAIL=$SD/$name"); listing listing-scoped
    install
    assert_eq "failed $name backup aborts before updating policy" "1" "$RC"
    assert_contains "failed backup names the affected path" "$OUT" "could not back up $SD/$name"
    assert_eq "canonical grant is byte-for-byte unchanged" "0" "$(cmp -s "$SD/repo-sudo-$ALICE_HEX" <(canonical_all alice "$ALICE_HEX"); echo "$?")"
    assert_eq "legacy grant is byte-for-byte unchanged" "0" "$(cmp -s "$SD/alice-nopasswd" <(legacy_all alice); echo "$?")"
done
reset_tree
canonical_all alice "$ALICE_HEX" > "$SD/repo-sudo-$ALICE_HEX"
printf '\n' >> "$SD/repo-sudo-$ALICE_HEX"
assert_eq "an extra trailing newline is not owned" "foreign" "$(state_of alice canonical)"
printf '%s' "$(canonical_all alice "$ALICE_HEX")" > "$SD/repo-sudo-$ALICE_HEX"
assert_eq "a missing newline is not owned" "foreign" "$(state_of alice canonical)"

reset_tree; put first.last-nopasswd "$(legacy_all first.last)"
reset_env; ENV_SET+=("SHIM_ID_UN=first.last" "SHIM_RM_FAIL_PATH=$SD/first.last-nopasswd"); listing listing-all
install
assert_eq "a failed legacy retirement aborts repair" "1" "$RC"
assert_contains "the repair names the failed deletion" "$OUT" "could not remove $SD/first.last-nopasswd"
assert_eq "the unverified new grant was rolled back" "0" "$(count_files "repo-sudo-$DOT_HEX")"
assert_eq "the legacy file remains exact" "0" "$(cmp -s "$SD/first.last-nopasswd" <(legacy_all first.last); echo "$?")"

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_ACCESS_RC=1" "SHIM_AUTH_INSPECTION=1"); listing listing-all
preview install
assert_eq "unknown inspection cannot produce a mutation plan" "1" "$RC"
assert_not_contains "no confirmation token is printed for unknown files" "$OUT" "Confirmation token:"
ENV_SET+=("INSPECT=authenticated")
preview install
assert_eq "authenticated inspection produces a plan without writing policy" "0" "$RC"
assert_contains "the plan includes both observed absence states" "$OUT" "install:$ALICE_HEX:all:absent:absent"
TOKEN="$(sed -n 's/^Confirmation token: //p' <<< "$OUT")"
put alice-nopasswd "$(legacy_all alice)"
run_bash "$F_TRANSACTION
$F_HELPERS
CONFIRMED='$TOKEN' repo_sudo_apply"
assert_eq "a newly discovered owned legacy file requires fresh confirmation" "1" "$RC"
assert_contains "the stale preview is reported" "$OUT" "preview no longer matches"
assert_eq "no canonical file was written" "0" "$(count_files "repo-sudo-$ALICE_HEX")"
assert_eq "the previously unknown legacy file is preserved" "1" "$(count_files alice-nopasswd)"

# the root transaction reads inclusion by the same rule: a same-named file
# listed under another directory is not the file it just wrote
reset_tree
listed_under "$SCRATCH/elsewhere.d"; listing listing-all
install
assert_eq "an install listed only as another directory's same-named file fails" "1" "$RC"
assert_contains "…as a file sudo does not read" "$OUT" "sudo does not read $SD/repo-sudo-$ALICE_HEX: ignored"
assert_eq "…and is rolled back" "0" "$(count_files "repo-sudo-$ALICE_HEX")"
reset_tree
listed_under "$SCRATCH/alias.d"; listing listing-all
install
assert_eq "an install listed under a real alias of the directory verifies" "0" "$RC"
assert_contains "…and is reported installed" "$OUT" "installed: $SD/repo-sudo-$ALICE_HEX (all)"

# ---------------------------------------------------------------------------
echo ""
echo "10. Removal: only verified managed files, and it says what remains"
# ---------------------------------------------------------------------------
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1")
preview remove
assert_contains "remove (1/2) shows the owned file" "$OUT" "owned-all"
assert_contains "…with its contents" "$OUT" "alice ALL=(ALL) NOPASSWD: ALL"
if log_has PROMPT || grep -qv '^-k -n ' "$LOG"; then
    no "remove (1/2) is read-only and non-interactive" "$(cat "$LOG")"
else
    ok "remove (1/2) is read-only and non-interactive"
fi
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
remove
assert_eq "remove (2/2) exits 0" "0" "$RC"
assert_eq "the owned file is gone" "0" "$(count_files '*')"
assert_contains "the chain is re-validated" "$OUT" "parsed OK"
assert_contains "what remains is read from the listing, not asserted" "$OUT" "policy that remains"
assert_contains "…here: a PASSWD rule" "$OUT" "passwd"

reset_tree; put "alice-nopasswd" "not ours"; put "repo-sudo-$ALICE_HEX" "$(canonical_scoped alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-scoped
remove
assert_eq "removal with a foreign legacy file exits 0" "0" "$RC"
assert_eq "the foreign file is left in place" "not ours" "$(content_of "$SD/alice-nopasswd")"
assert_contains "…and said so" "$OUT" "left in place"
assert_eq "the owned canonical file is removed" "0" "$(count_files "repo-sudo-$ALICE_HEX")"

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice")
remove
assert_eq "nothing to remove exits 0" "0" "$RC"
assert_contains "…and says so" "$OUT" "nothing managed by /repo:sudo to remove"

put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
put alice-nopasswd "$(legacy_all alice)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_RM_FAIL_PATH=$SD/alice-nopasswd")
remove
assert_eq "failed second deletion returns nonzero" "1" "$RC"
assert_contains "removal reports the exact failed path" "$OUT" "could not remove $SD/alice-nopasswd"
assert_eq "partial removal restores the first file" "1" "$(count_files "repo-sudo-$ALICE_HEX")"
assert_eq "partial removal preserves the second file" "1" "$(count_files alice-nopasswd)"

# ---------------------------------------------------------------------------
echo ""
echo "11. /repo:host-optimize posture check: both paths, scope-aware, read-only"
# ---------------------------------------------------------------------------
posture() {   # [-- env set by caller]
    run_bash "$F_HELPERS
$F_POSTURE"
}
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1"); listing listing-all
posture
assert_eq "the posture check exits 0" "0" "$RC"
assert_contains "it recognizes the canonical path" "$OUT" "repo-sudo-$ALICE_HEX"
assert_contains "and reports ALL as verified" "$OUT" "all:    verified"
if log_has_write || log_has PROMPT || grep -qv '^-k -n ' "$LOG"; then
    no "the posture check is read-only and non-interactive" "$(cat "$LOG")"
else
    ok "the posture check is read-only and non-interactive"
fi
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_scoped alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1"); listing listing-scoped
posture
assert_contains "a scoped grant is reported as scoped verified" "$OUT" "scoped: verified"
assert_contains "…and not as ALL" "$OUT" "all:    passwd"
reset_tree; put "alice-nopasswd" "$(legacy_all alice)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1"); listing listing-all
posture
assert_contains "it recognizes the legacy path" "$OUT" "alice-nopasswd"
assert_contains "…as a working grant" "$OUT" "reads it"
reset_tree; put "first.last-nopasswd" "$(legacy_all first.last)"
reset_env; ENV_SET+=("SHIM_ID_UN=first.last" "SHIM_STRICT_PROMPT=1"); listing listing-ignored-legacy-cold
posture
assert_contains "an inert dotted legacy file is flagged as not read" "$OUT" "DOES NOT READ IT"
assert_not_contains "…and never reported as a working grant" "$OUT" "verified"
reset_tree
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1"); listing listing-passwd-cold
posture
assert_contains "a cold session without a passwordless rule reports unknown" "$OUT" "unknown"
assert_not_contains "the posture fence has no command probe of its own" "$F_POSTURE" "sudo -n true"
assert_contains "…it reuses the /repo:sudo helpers for the same semantics" "$F_POSTURE" "repo_sudo_effect_report"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1"); listing listing-scoped-narrowed
posture
assert_contains "posture reports partial scoped access" "$OUT" "scoped: partial"
assert_contains "posture identifies the incomplete command" "$OUT" "/usr/bin/pkill (passwd)"
assert_contains "host-optimize still delegates remediation to /repo:sudo" "$(cat "$HOST_MD")" 'delegated to `/repo:sudo`'
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1"); listing listing-negated
posture
assert_contains "posture reports a broad grant with its exception: ALL overridden, scoped broader" "$OUT" "$EXCEPTED"
assert_eq "…in the same policy lines as status prints for that listing" "$STATUS_POLICY" "$(sed -n '/^all: /,$p' <<< "$OUT")"

# ---------------------------------------------------------------------------
echo ""
echo "12. Fixture capture: the entry point isolates itself before it changes anything"
# ---------------------------------------------------------------------------
# fixtures/sudo/capture.sh rewrites sudoers and creates users — inside a
# disposable container. Started on a host it must do neither: every tool it
# would change a machine with is a logging stand-in here, and so is the
# container engine, so the suite sees exactly what a direct start reaches.
CAP_BIN="$SCRATCH/capture-bin"
CAP_LOG="$SCRATCH/capture.log"
mkdir -p "$CAP_BIN"
for tool in engine useradd chpasswd visudo sudo runuser cvtsudoers; do
    printf '#!/usr/bin/env bash\nprintf "%%s %%s\\n" "%s" "$*" >> "$CAP_LOG"\n' "$tool" > "$CAP_BIN/$tool"
    chmod +x "$CAP_BIN/$tool"
done
capture() {   # [args]: run capture.sh with the stand-ins in front; record OUT and RC
    : > "$CAP_LOG"
    OUT="$(cd "$SCRATCH" && env -u REPO_SUDO_CAPTURE -u REPO_SUDO_CAPTURE_IMAGE CAP_LOG="$CAP_LOG" \
        PATH="$CAP_BIN:$PATH" REPO_SUDO_CAPTURE_ENGINE=engine \
        ${ENV_SET[@]+"${ENV_SET[@]}"} bash "$FIX/capture.sh" "$@" 2>&1 </dev/null)"
    RC=$?
}
reset_env
capture
assert_eq "a direct start hands the capture to a container and exits with its status" "0" "$RC"
assert_eq "…as its only action: one engine call, no account or sudoers tool" "1" "$(wc -l < "$CAP_LOG" | tr -d ' ')"
assert_contains "…a container removed on exit, without network, as its own root" "$(cat "$CAP_LOG")" \
    "engine run --rm --network none --user 0 "
assert_contains "…with the fixtures directory mounted read-only" "$(cat "$CAP_LOG")" " -v $FIX:/capture:ro "
assert_contains "…running the capture stage there" "$(cat "$CAP_LOG")" " /capture/capture.sh --in-container"
reset_env; ENV_SET+=("REPO_SUDO_CAPTURE_ENGINE=$SCRATCH/no-such-engine")
capture
assert_eq "without a container engine the entry point stops" "2" "$RC"
assert_contains "…saying nothing was changed" "$OUT" "nothing was changed"
assert_eq "…having run nothing" "" "$(cat "$CAP_LOG")"
if [ "$(/usr/bin/id -u)" = 0 ]; then
    # As root a regression in the refusals below would rewrite this machine.
    skip "the capture stage refuses a direct start" "not exercised as root"
else
    reset_env
    capture --in-container
    assert_eq "the capture stage started directly is refused" "2" "$RC"
    assert_contains "…and points at the entry point" "$OUT" "Run capture.sh with no arguments"
    assert_eq "…before any account or sudoers tool runs" "" "$(cat "$CAP_LOG")"
    reset_env; ENV_SET+=("REPO_SUDO_CAPTURE=disposable")
    capture --in-container
    assert_eq "the entry point's marker alone does not start the capture outside its root container" "2" "$RC"
    assert_eq "…and nothing runs" "" "$(cat "$CAP_LOG")"
fi
CAPTURE_SRC="$(cat "$FIX/capture.sh")"
assert_not_contains "the capture removes no directory tree it did not create" "$CAPTURE_SRC" 'rm -rf /private'
GATE_LINE="$(grep -n 'this is not a container' "$FIX/capture.sh" | head -1 | cut -d: -f1)"
FIRST_CHANGE="$(grep -nE '^(for u in |printf .*\| chpasswd|pol\(\) \{)' "$FIX/capture.sh" | head -1 | cut -d: -f1)"
if [[ -n "$GATE_LINE" && -n "$FIRST_CHANGE" && "$GATE_LINE" -lt "$FIRST_CHANGE" ]]; then
    ok "the container check precedes the first account or sudoers change in the script"
else
    no "the container check precedes the first account or sudoers change in the script" "gate at line ${GATE_LINE:-?}, first change at line ${FIRST_CHANGE:-?}"
fi

# ---------------------------------------------------------------------------
echo ""
echo "13. Files an earlier release wrote: derived headers, status, removal, repair"
# ---------------------------------------------------------------------------
# Provenance of the three earlier headers. Before repo#1465 the command wrote
# its header with `echo "# Installed by /repo:sudo (<slug>) — …"`, using the
# former owner through v0.26.9. The Codex form those releases installed was the
# body with /repo:<verb> rewritten to $repo-<verb>: inside those double quotes,
# with no shell variable `repo`, the line wrote "-sudo".
# The released writer line is run here as each surface ran it, so the list the
# classifier accepts is derived, not restated. The renderer now writes
# /repo-<verb> (#1143), so the released rewrite is pinned here.
released_codex_form() { sed -E 's#/repo:([a-z][a-z0-9]*(-[a-z0-9]+)*)#$repo-\1#g' "$1"; }
codex_form() {   # <command.md>: the Codex skill the installer renders from it
    ( . "$REPO_ROOT/lib/render.sh" && . "$REPO_ROOT/lib/codex-skill.sh" && codex_command_skill_render "$1" )
}
mkdir -p "$SCRATCH/released"
DERIVED=""
for slug in 2AMLogic/repo "${LEGACY_OWNER}/repo"; do
    printf '%s\n' '---' 'name: "sudo"' 'description: "the header line earlier releases shipped"' '---' '' \
        '```bash' "echo \"# Installed by /repo:sudo ($slug) — see .claude/commands/repo/sudo.md\"" '```' \
        > "$SCRATCH/released/sudo.md"
    AS_CLAUDE="$(env -u repo bash -c "$(grep '^echo ' "$SCRATCH/released/sudo.md")")"
    AS_CODEX="$(env -u repo bash -c "$(released_codex_form "$SCRATCH/released/sudo.md" | grep '^echo ')")"
    DERIVED="$DERIVED$AS_CLAUDE
$AS_CODEX
"
done
assert_eq "the released writer line, as Claude Code and as Codex ran it, for both repository slugs" \
    "$HDR
$HDR_H2
$HDR_H1
$HDR_H3" "${DERIVED%
}"
reset_env; ENV_SET+=("SHIM_ID_UN=alice")
hf 'printf "%s\n" "$REPO_SUDO_LEGACY_HEADERS"'
assert_eq "the reference lists exactly the three earlier outputs, and no other" "$HDR_H1
$HDR_H2
$HDR_H3" "$OUT"

# The header the command shows is the header it writes, on both surfaces. The
# Codex renderer rewrites the command name wherever the command's own body
# spells it, so the body shows no header line and no shell line that names the
# command; the reference, which is installed unrewritten, shows the one header.
CODEX_SUDO="$(codex_form "$SUDO_MD")"
assert_contains "the Codex form does rewrite the command name in prose" "$CODEX_SUDO" '/repo-sudo --status'
assert_eq "the Codex form of the command shows no header line of its own" "0" "$(grep -c 'Installed by' <<< "$CODEX_SUDO")"
CODEX_FENCES="$(awk '
    /^[[:space:]]*```bash[[:space:]]*$/ { f = 1; next }
    /^[[:space:]]*```[[:space:]]*$/     { f = 0; next }
    f { print }
' <<< "$CODEX_SUDO")"
assert_contains "the Codex form still carries the command's shell fences" "$CODEX_FENCES" "# repo-sudo preview"
assert_not_contains "no shell line of the Codex form holds a rewritten command name for the shell to expand" "$CODEX_FENCES" '$repo-'
assert_eq "…nor does any shell line of the Codex form of host-optimize" "0" "$(codex_form "$HOST_MD" | awk '
    /^[[:space:]]*```bash[[:space:]]*$/ { f = 1; next }
    /^[[:space:]]*```[[:space:]]*$/     { f = 0; next }
    f && /\$repo-/ { n++ }
    END { print n + 0 }')"
assert_eq "the reference shows the header exactly as the writer emits it" "1" "$(grep -cxF -- "$HDR" "$SUDO_REF")"
assert_eq "…and installs to the Codex surface with that line unchanged" "1" \
    "$( ( . "$REPO_ROOT/lib/render.sh" && render < "$SUDO_REF" ) | grep -cxF -- "$HDR")"
assert_contains "sudo.md points at that display instead of repeating the header" "$(cat "$SUDO_MD")" '"Managed file contents"'

# The reviewer's case: the previous Codex command's file, on the per-user
# legacy path, with the original grant.
reset_tree; put alice-nopasswd "$(earlier_all "$HDR_H2" alice)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1"); listing listing-all
status
assert_contains "status reports the earlier Codex file as managed, naming its header" "$OUT" "alice-nopasswd
           file:  owned-all-h2
           sudo:  reads it"
preview remove
assert_eq "the removal preview of that file exits 0" "0" "$RC"
assert_contains "…and shows it as owned" "$OUT" "legacy:    $SD/alice-nopasswd (owned-all-h2)"
assert_contains "…with the bytes that are on disk, not today's header" "$OUT" "remove $SD/alice-nopasswd with these contents:
$(earlier_all "$HDR_H2" alice)"
assert_not_contains "…and does not say there is nothing to remove" "$OUT" "nothing managed"
assert_contains "…binding the header to the confirmation" "$OUT" "Confirmation token: remove:$ALICE_HEX:all:absent:owned-all-h2"
if log_has PROMPT || log_has_write || grep -qv '^-k -n ' "$LOG"; then
    no "that preview is read-only and non-interactive" "$(cat "$LOG")"
else
    ok "that preview is read-only and non-interactive"
fi
TOKEN_H2="$(sed -n 's/^Confirmation token: //p' <<< "$OUT")"
# the same grant under another earlier header is a different confirmed state
put alice-nopasswd "$(earlier_all "$HDR_H1" alice)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
run_bash "$F_TRANSACTION
$F_HELPERS
MODE=remove CONFIRMED='$TOKEN_H2' repo_sudo_apply"
assert_eq "a file that changed header after the preview needs a fresh confirmation" "1" "$RC"
assert_contains "…and the stale preview is reported" "$OUT" "preview no longer matches"
assert_eq "…leaving the file as it is" "$(earlier_all "$HDR_H1" alice)" "$(content_of "$SD/alice-nopasswd")"
put alice-nopasswd "$(earlier_all "$HDR_H2" alice)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
remove
assert_eq "the confirmed removal of the earlier Codex file exits 0" "0" "$RC"
assert_contains "…reports the path removed" "$OUT" "removed: $SD/alice-nopasswd"
assert_eq "…and the file is gone" "0" "$(count_files '*')"

for H in 1 2 3; do
    eval "header=\$HDR_H$H"
    reset_tree; put alice-nopasswd "$(earlier_scoped "$header" alice)"
    reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_BREAK_AFTER_RM=1"); listing listing-scoped
    remove
    assert_eq "earlier header $H: a removal that breaks the chain exits non-zero" "1" "$RC"
    assert_eq "…and the saved copy puts that file back byte for byte" "0" \
        "$(cmp -s "$SD/alice-nopasswd" <(earlier_scoped "$header" alice); echo "$?")"
    reset_tree; put alice-nopasswd "$(earlier_scoped "$header" alice)"
    reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-scoped
    remove
    assert_eq "earlier header $H: the scoped legacy file is removed" "0:0" "$RC:$(count_files '*')"
done

# install beside an earlier-release legacy file
reset_tree; put alice-nopasswd "$(earlier_all "$HDR_H1" alice)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
install
assert_eq "a working same-scope grant under an earlier header is already configured" "0" "$RC"
assert_contains "…at the legacy path" "$OUT" "already configured (all) at $SD/alice-nopasswd"
if log_matches '^(mv|visudo -cf|rm -f) '; then
    no "…and nothing is written or removed" "$(cat "$LOG")"
else
    ok "…and nothing is written or removed"
fi
reset_tree; put first.last-nopasswd "$(earlier_all "$HDR_H3" first.last)"
reset_env; ENV_SET+=("SHIM_ID_UN=first.last"); listing listing-all
install
assert_eq "repairing an inert dotted legacy file under an earlier header exits 0" "0" "$RC"
assert_eq "…the canonical file carries today's header" "$(canonical_all first.last "$DOT_HEX")" "$(content_of "$SD/repo-sudo-$DOT_HEX")"
assert_eq "…and the earlier file is retired" "0" "$(count_files 'first.last-nopasswd')"
reset_tree; put alice-nopasswd "$(earlier_all "$HDR_H2" alice)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped"); listing listing-scoped
install
assert_eq "a scope change from an earlier-release ALL grant exits 0" "0" "$RC"
assert_eq "…the scoped canonical file is in place" "$(canonical_scoped alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
assert_eq "…and the broader legacy grant is retired" "0" "$(count_files alice-nopasswd)"

# a spelling no release wrote is reported and never removed
UNVOUCHED="$(earlier_all '# Installed by $repo-sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md' alice)"
reset_tree; put alice-nopasswd "$UNVOUCHED"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
remove
assert_eq "removal beside an unvouched legacy file exits 0" "0" "$RC"
assert_contains "…reports it as foreign" "$OUT" "legacy:    $SD/alice-nopasswd (foreign)"
assert_eq "…and leaves it byte for byte" "$UNVOUCHED" "$(content_of "$SD/alice-nopasswd")"

# ---------------------------------------------------------------------------
echo ""
echo "14. A login whose canonical name does not fit: the legacy file stays reachable"
# ---------------------------------------------------------------------------
# repo-sudo-<hex> is 10 bytes plus two per login byte; <login>-nopasswd is the
# login plus 9. The shortest login whose canonical name exceeds NAME_MAX still
# has a legacy name that fits. The limit belongs to creating the canonical
# file: status and a confirmed removal work on the path that can exist.
NAME_MAX_HERE="$(getconf NAME_MAX "$SD" 2>/dev/null || echo 255)"
LONG_LEN=$(( (NAME_MAX_HERE - 10) / 2 + 1 ))
if [[ "$NAME_MAX_HERE" =~ ^[0-9]+$ ]] && [ "$((LONG_LEN + 9))" -le "$NAME_MAX_HERE" ] && [ "$LONG_LEN" -ge 1 ]; then
    LONG="$(printf 'a%.0s' $(seq 1 "$LONG_LEN"))"
    reset_env; ENV_SET+=("SHIM_ID_UN=$LONG")
    hf 'repo_sudo_resolve; repo_sudo_name_fits "${DROPIN##*/}"; a=$?; repo_sudo_name_fits "${LEGACY_DROPIN##*/}"; echo "$a:$?"'
    assert_eq "a $LONG_LEN-byte login: the canonical name does not fit, the legacy name does" "1:0" "$OUT"

    reset_tree; put "$LONG-nopasswd" "$(legacy_all "$LONG")"
    reset_env; ENV_SET+=("SHIM_ID_UN=$LONG" "SHIM_STRICT_PROMPT=1")
    run_bash "$F_HELPERS
$F_STATE"
    assert_eq "the state step exits 0 for that login" "0" "$RC"
    assert_contains "…says why nothing can be installed" "$OUT" "the canonical name is too long"
    assert_contains "…and still reports the legacy file" "$OUT" "legacy     $SD/$LONG-nopasswd
           file:  owned-all"
    reset_env; ENV_SET+=("SHIM_ID_UN=$LONG" "SHIM_STRICT_PROMPT=1"); listing listing-all
    status
    assert_eq "status exits 0 for that login" "0" "$RC"
    assert_contains "…and reports the legacy grant as read by sudo" "$OUT" "file:  owned-all
           sudo:  reads it"
    assert_contains "…with its effect" "$OUT" "all:    verified"

    preview remove
    assert_eq "the removal preview exits 0 for that login" "0" "$RC"
    assert_contains "…and shows the legacy file to remove" "$OUT" "remove $SD/$LONG-nopasswd with these contents:"
    reset_env; ENV_SET+=("SHIM_ID_UN=$LONG"); listing listing-passwd-only-warm
    remove
    assert_eq "the confirmed removal exits 0" "0" "$RC"
    assert_contains "…reports the path removed" "$OUT" "removed: $SD/$LONG-nopasswd"
    assert_eq "…and the legacy file is gone" "0" "$(count_files '*')"

    reset_tree; put "$LONG-nopasswd" "$(legacy_all "$LONG")"
    reset_env; ENV_SET+=("SHIM_ID_UN=$LONG"); listing listing-all
    install
    assert_eq "a same-scope install beside the working legacy grant is already configured" "0" "$RC"
    assert_contains "…at the legacy path" "$OUT" "already configured (all) at $SD/$LONG-nopasswd"
    reset_env; ENV_SET+=("SHIM_ID_UN=$LONG" "SCOPE=scoped"); listing listing-all
    preview install
    assert_eq "an install that would create the canonical file is refused in the preview" "1" "$RC"
    assert_contains "…by name" "$OUT" "refusing to write: the canonical name is too long"
    assert_not_contains "…with no confirmation token" "$OUT" "Confirmation token:"
    run_bash "$F_TRANSACTION
$F_HELPERS
MODE=install CONFIRMED='install:forged:scoped:absent:owned-all' repo_sudo_apply"
    assert_eq "…and in the transaction entry point, whatever token it is handed" "1" "$RC"
    assert_contains "…by name there too" "$OUT" "refusing to write: the canonical name is too long"
    if log_has 'sudo transaction'; then
        no "…before any root transaction starts" "$(cat "$LOG")"
    else
        ok "…before any root transaction starts"
    fi
    assert_eq "the legacy grant is untouched by the refusals" "$(legacy_all "$LONG")" "$(content_of "$SD/$LONG-nopasswd")"
else
    skip "the legacy-only login" "NAME_MAX here ($NAME_MAX_HERE) leaves no login whose legacy name alone fits"
fi

# ---------------------------------------------------------------------------
echo ""
echo "15. An unclean stop: the lock names its owner and the report ends in a recovery"
# ---------------------------------------------------------------------------
# A transaction that is killed runs no cleanup: its lock stays, and so may its
# saved files. The lock is a symbolic link whose target is the owner's record
# (lock_stamp: the process and when it started), so it is published and
# released in one step each and never exists without that record. A later
# transaction never removes a lock it did not take; it says whether the owner
# still runs, and for an abandoned lock prints the whole recovery, saved files
# first and the lock last.
LOCKD="$SD/.repo-sudo.lock"
set_lock() { rm -rf "$LOCKD"; ln -s "$1" "$LOCKD"; }   # <record>: a lock as take_lock publishes it
lock_record() { readlink "$LOCKD" 2>/dev/null; }
stamp_of() {   # <pid>: that process's owner record, from the published function
    run_bash "$F_TRANSACTION
lock_stamp $1"
    printf '%s\n' "$OUT"
}
# a handled transaction writes its own record and removes it again
reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_LOCK_COPY=$SCRATCH/owner.seen"); listing listing-all
rm -f "$SCRATCH/owner.seen"
install
assert_eq "an install exits 0" "0" "$RC"
OWNER_SEEN="$(cat "$SCRATCH/owner.seen" 2>/dev/null)"
if [[ "${OWNER_SEEN%% *}" =~ ^[0-9]+$ ]]; then
    ok "while it runs, the lock holds the transaction's own process record"
else
    no "while it runs, the lock holds the transaction's own process record" "saw [$OWNER_SEEN]"
fi
assert_eq "…and a handled exit leaves no lock" "0" "$(count_files '.repo-sudo.lock')"

# a transaction that is still running
sleep 60 &
HOLD=$!
set_lock "$(TZ=JST-9 stamp_of "$HOLD")"
HELD="$(lock_record)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "TZ=PST8"); listing listing-passwd-only-warm
remove
assert_eq "a transaction that finds a running holder exits non-zero" "1" "$RC"
UTC_START="$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$HOLD" 2>/dev/null | sed 's/^ *//; s/ *$//; s/  */ /g')"
if [ -n "$UTC_START" ]; then
    assert_eq "a holder in Japan records its start in UTC" "$HOLD UTC $UTC_START" "$HELD"
    assert_contains "a Pacific-time reader identifies the same live process" "$OUT" "another sudoers transaction is running (process $HOLD) and holds $LOCKD"
else
    assert_contains "without ps start times, ownership of the live lock is uncertain" "$OUT" "Ownership of $LOCKD is uncertain"
fi
assert_not_contains "…and offering no recovery for a live lock" "$OUT" "remove $LOCKD"
assert_eq "…leaving that lock and its record alone" "$HELD" "$(lock_record)"
assert_eq "…and the policy unchanged" "$(canonical_all alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"

# Even with a disposable stage present, neither preview nor apply should
# direct the operator to clean up while the PID is live and ownership unclear.
CLEANUP="$SD/.repo-sudo.cleanup.waiting1"
mkdir "$CLEANUP"
preview remove
assert_contains "the lock takes precedence over pending cleanup in the preview" "$OUT" "Unfinished transaction at $LOCKD"
assert_not_contains "the preview withholds staging cleanup instructions" "$OUT" "Finish deleting"
assert_uncertain_lock() {
    local why="$1" record
    record="$(lock_record)"
    remove
    assert_eq "$why blocks removal" "1" "$RC"
    assert_contains "$why reports uncertain ownership of a live PID" "$OUT" "process $HOLD is running. Ownership of $LOCKD is uncertain"
    assert_not_contains "$why offers no staging recovery" "$OUT" "$CLEANUP"
    assert_not_contains "$why offers no lock removal" "$OUT" "remove $LOCKD"
    assert_eq "$why preserves the owner record" "$record" "$(lock_record)"
}
# Hide ps start times first from the reader, then from the writer too.
cat > "$SHIM_BIN/ps" <<'SHIM'
#!/bin/sh
exit 1
SHIM
chmod +x "$SHIM_BIN/ps"
assert_uncertain_lock "an unavailable current start time"
set_lock "$(stamp_of "$HOLD")"
assert_eq "a writer without ps start times still records its PID" "$HOLD" "$(lock_record)"
assert_uncertain_lock "two unavailable start times"
rm -f "$SHIM_BIN/ps"
assert_uncertain_lock "an unavailable recorded start time"
set_lock "$HOLD Thu Jan 1 00:00:00 1970"
assert_uncertain_lock "an older lock with an unmarked local start time"
set_lock "$HOLD UTC ?"
assert_uncertain_lock "a malformed start time"
set_lock "$HELD"
# A lock whose record cannot be read may be a live one: removal is never offered.
ENV_SET+=("SHIM_READLINK_FAIL=1")
remove
assert_eq "a lock whose record cannot be read blocks removal" "1" "$RC"
assert_contains "…as uncertain ownership" "$OUT" "cannot read the owner record of the lock $LOCKD. Ownership is uncertain"
assert_not_contains "…with no instruction to remove that lock" "$OUT" "remove $LOCKD"
assert_not_contains "…in either wording" "$OUT" "and remove it"
assert_eq "…and the lock is left alone" "$HELD" "$(lock_record)"
assert_eq "the policy survived all inconclusive inspections" "$(canonical_all alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
rmdir "$CLEANUP"

# the same lock once its owner has been killed, with the saved files and the
# half-applied change a transaction leaves when it is stopped mid-way: the
# scoped grant was saved, the ALL grant already written over it
STOPPED="$HOLD"
kill "$HOLD" 2>/dev/null; wait "$HOLD" 2>/dev/null; HOLD=""
SAVED="$SD/.repo-sudo.txn.stopped1"
mkdir "$SAVED"
canonical_scoped alice "$ALICE_HEX" > "$SAVED/canonical"; chmod 440 "$SAVED/canonical"
printf '%s\n' alice "install:$ALICE_HEX:all:owned-scoped:owned-all" > "$SAVED/record"
legacy_all alice > "$SAVED/legacy"; chmod 440 "$SAVED/legacy"
put "repo-sudo-$BOB_HEX" "$(canonical_scoped bob "$BOB_HEX")"
put bob-nopasswd "$(legacy_all bob)"
reset_env; ENV_SET+=("SHIM_ID_UN=bob"); listing listing-passwd-only-warm
remove
assert_eq "a transaction that finds an abandoned lock exits non-zero" "1" "$RC"
assert_contains "…saying whose it was and that the owner is gone" "$OUT" "the lock $LOCKD was left by process $STOPPED, which is no longer running; nothing changed"
assert_contains "…naming the saved files" "$OUT" "an earlier transaction did not finish and its saved files are still in $SAVED"
assert_contains "…which saved file goes back to which path" "$OUT" "restore $SAVED/canonical to $SD/repo-sudo-$ALICE_HEX"
assert_contains "recover Alice's retired legacy file when Bob encounters the lock" "$OUT" "restore $SAVED/legacy to $SD/alice-nopasswd"
assert_not_contains "the abandoned lock never directs a restore to Bob" "$OUT" "to $SD/repo-sudo-$BOB_HEX"
assert_not_contains "the legacy destination also belongs to Alice" "$OUT" "to $SD/bob-nopasswd"
assert_contains "…the validation" "$OUT" "run visudo -c and fix what it reports"
assert_contains "…the saved directory to remove" "$OUT" "remove $SAVED"
assert_contains "…and the lock to remove last" "$OUT" "Last, as root: remove $LOCKD, then run this again"
if [ "$(grep -n "remove $SAVED" <<< "$OUT" | head -1 | cut -d: -f1)" -lt "$(grep -n "remove $LOCKD" <<< "$OUT" | head -1 | cut -d: -f1)" ]; then
    ok "the saved files come before the lock in the recovery"
else
    no "the saved files come before the lock in the recovery" "$OUT"
fi
assert_eq "the abandoned lock is not removed by the transaction that found it" "$HELD" "$(lock_record)"
assert_eq "…the saved copy is intact" "0" "$(cmp -s "$SAVED/canonical" <(canonical_scoped alice "$ALICE_HEX"); echo "$?")"
assert_eq "…and the policy is unchanged" "$(canonical_all alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
if log_matches '^(mv|rm -f [^ ]*repo-sudo-) '; then
    no "…with no policy write or removal attempted" "$(cat "$LOG")"
else
    ok "…with no policy write or removal attempted"
fi
# the recovery as printed, run the way the operator runs it (an unprivileged
# test user clears the 0440 path first; root's cp -p needs no such step)
rm -f "$SD/repo-sudo-$ALICE_HEX"
cp -p "$SAVED/canonical" "$SD/repo-sudo-$ALICE_HEX"
cp -p "$SAVED/legacy" "$SD/alice-nopasswd"
assert_eq "Alice's legacy grant is restored" "$(legacy_all alice)" "$(content_of "$SD/alice-nopasswd")"
assert_eq "Bob retains his scoped grant" "$(canonical_scoped bob "$BOB_HEX")" "$(content_of "$SD/repo-sudo-$BOB_HEX")"
assert_eq "Bob retains his legacy grant" "$(legacy_all bob)" "$(content_of "$SD/bob-nopasswd")"
rm -rf "$SAVED"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-scoped
install
assert_eq "with the saved files handled and the lock still there, nothing changes yet" "1" "$RC"
assert_contains "…and the report is down to the lock" "$OUT" "Last, as root: remove $LOCKD, then run this again"
assert_not_contains "…with no saved files left to restore" "$OUT" "saved files are still in"
assert_eq "…and the restored grant is still the one in place" "$(canonical_scoped alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
rm -rf "$LOCKD"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
install
assert_eq "a new transaction starts after the recovery" "0" "$RC"
assert_contains "…and completes" "$OUT" "installed: $SD/repo-sudo-$ALICE_HEX (all)"
assert_eq "…in one root transaction" "1" "$(grep -c '^sudo transaction$' "$LOG")"
assert_eq "…leaving no lock" "0" "$(count_files '.repo-sudo.lock')"
assert_eq "…and no saved files" "0" "$(count_files '.repo-sudo.txn.*')"

# a process number that is running again as some other process is not the owner
sleep 60 &
HOLD=$!
set_lock "$HOLD UTC Thu Jan 1 00:00:00 1970"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
remove
REPORT="$OUT"; REUSED="$HOLD"
kill "$HOLD" 2>/dev/null; wait "$HOLD" 2>/dev/null; HOLD=""
if [ -n "$UTC_START" ]; then
    assert_contains "a reused process number with another start time is reported as abandoned" "$REPORT" \
        "the lock $LOCKD was left by process $REUSED, which is no longer running"
else
    skip "a reused process number with another start time" "ps here reports no start time to compare"
fi
assert_eq "…and that lock is left in place too" "1" "$(count_files '.repo-sudo.lock')"
rm -rf "$LOCKD"

# Publication and release are one step each. SHIM_STOP kills the transaction
# the way SIGKILL or a power loss would — no trap, no cleanup — on either side
# of each step. What is left is no lock, or a lock that already names its dead
# process: never a lock without an owner, which a later run could not tell
# from a transaction that is still starting. Every case ends in a transaction
# that completes.
stop_at() {   # <SHIM_STOP point> <install|remove> <listing fixture>
    reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STOP=$1"); listing "$3"
    "$2"
}
dead_owner() {   # the process a leftover lock names, once it is certain that it has exited
    local record holder
    record="$(lock_record)"; holder="${record%% *}"
    [[ "$holder" =~ ^[1-9][0-9]*$ ]] && ! kill -0 "$holder" 2>/dev/null && printf '%s\n' "$holder"
}
reset_tree
stop_at before-lock install listing-all
assert_eq "a transaction killed before it publishes its lock dies of that signal" "137" "$RC"
assert_eq "…leaving no lock" "0" "$(count_files '.repo-sudo.lock')"
assert_eq "…and no policy" "0" "$(count_files "repo-sudo-$ALICE_HEX")"

stop_at after-lock install listing-all
assert_eq "a transaction killed in the instant its lock appears dies of that signal" "137" "$RC"
STOPPED="$(dead_owner)"
if [ -n "$STOPPED" ]; then
    ok "…and the lock it leaves already names that process"
else
    no "…and the lock it leaves already names that process" "lock record [$(lock_record)]"
fi
assert_eq "…with no policy written yet" "0" "$(count_files "repo-sudo-$ALICE_HEX")"
for attempt in first second; do
    reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
    install
    assert_eq "the $attempt transaction after that stop exits non-zero" "1" "$RC"
    assert_contains "…naming the dead owner ($attempt)" "$OUT" \
        "the lock $LOCKD was left by process $STOPPED, which is no longer running; nothing changed"
    assert_contains "…and ending in the one recovery step ($attempt)" "$OUT" "Last, as root: remove $LOCKD, then run this again"
    assert_not_contains "…not in a wait for an owner that will never appear ($attempt)" "$OUT" "retry"
done
rm -f "$LOCKD"   # the recovery as printed
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
install
assert_eq "the transaction after that recovery completes" "0" "$RC"
assert_contains "…with the install" "$OUT" "installed: $SD/repo-sudo-$ALICE_HEX (all)"
assert_eq "…and releases its own lock" "0" "$(count_files '.repo-sudo.lock')"

stop_at before-release remove listing-passwd-only-warm
assert_eq "a transaction killed before it releases its lock dies of that signal" "137" "$RC"
assert_eq "…after its verified removal" "0" "$(count_files "repo-sudo-$ALICE_HEX")"
assert_eq "…and after its staging cleanup" "0:0" "$(count_files '.repo-sudo.txn.*'):$(count_files '.repo-sudo.cleanup.*')"
STOPPED="$(dead_owner)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
install
assert_eq "the transaction that finds that lock exits non-zero" "1" "$RC"
assert_contains "…naming its dead owner" "$OUT" \
    "the lock $LOCKD was left by process ${STOPPED:-<no owner recorded>}, which is no longer running; nothing changed"
assert_contains "…with the lock as the only thing left to remove" "$OUT" "Last, as root: remove $LOCKD, then run this again"
assert_not_contains "…and no saved files to restore" "$OUT" "saved files are still in"
rm -f "$LOCKD"   # the recovery as printed

stop_at after-release install listing-all
assert_eq "a transaction killed in the instant its lock is released dies of that signal" "137" "$RC"
assert_eq "…leaving no lock" "0" "$(count_files '.repo-sudo.lock')"
assert_eq "…and its verified install in place" "$(canonical_all alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
remove
assert_eq "the next transaction needs no recovery" "0" "$RC"
assert_contains "…and completes" "$OUT" "removed: $SD/repo-sudo-$ALICE_HEX"
assert_eq "…leaving no lock either" "0" "$(count_files '.repo-sudo.lock')"

# A transaction that cannot read back the lock it published does not start.
# What it leaves names its own, now exited, process, so the usual recovery
# applies as soon as the record can be read again.
reset_tree
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_READLINK_FAIL=1"); listing listing-all
install
assert_eq "a transaction that cannot read back its lock changes nothing" "1:0" "$RC:$(count_files "repo-sudo-$ALICE_HEX")"
assert_contains "…and reports uncertain ownership, not a removal" "$OUT" "cannot read the owner record of the lock $LOCKD. Ownership is uncertain"
STOPPED="$(dead_owner)"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
install
assert_contains "once the record can be read, that lock names its exited owner" "$OUT" \
    "the lock $LOCKD was left by process ${STOPPED:-<no owner recorded>}, which is no longer running; nothing changed"
rm -f "$LOCKD"   # the recovery as printed
install
assert_eq "…and the transaction after the recovery completes" "0" "$RC"
assert_eq "…leaving no lock" "0" "$(count_files '.repo-sudo.lock')"

# An entry at the lock path that carries no owner record — the empty directory
# an earlier revision of this transaction could leave, a stray file — is not a
# lock that any transaction takes or leaves, so waiting cannot clear it. The
# report is a recovery step, the same one however often it is read, and the
# transaction after that step completes.
for entry in "an empty directory" "a directory holding an owner file" "a regular file" "a link without a process number"; do
    reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
    case "$entry" in
        "an empty directory") mkdir "$LOCKD" ;;
        "a directory holding an owner file") mkdir "$LOCKD"; printf '%s\n' "$$" > "$LOCKD/owner" ;;
        "a regular file") : > "$LOCKD" ;;
        *) ln -s "not a record" "$LOCKD" ;;
    esac
    BEFORE="$(ls -A "$LOCKD" 2>/dev/null)"
    for attempt in first second; do
        reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
        remove
        assert_eq "$entry at the lock path stops the $attempt transaction" "1" "$RC"
        assert_contains "…as an entry no transaction holds ($entry, $attempt)" "$OUT" \
            "$LOCKD carries no owner record, so no transaction holds it"
        assert_contains "…with the step that clears it ($entry, $attempt)" "$OUT" \
            "As root: inspect $LOCKD and remove it, then run this again"
        assert_not_contains "…and no open-ended retry ($entry, $attempt)" "$OUT" "retry"
    done
    assert_eq "$entry is left as it was found, with nothing written into it" "1:$BEFORE" \
        "$(count_files '.repo-sudo.lock'):$(ls -A "$LOCKD" 2>/dev/null)"
    assert_eq "…and the policy is unchanged ($entry)" "$(canonical_all alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
    rm -rf "$LOCKD"   # the step as printed
    reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
    remove
    assert_eq "the transaction after that step completes ($entry)" "0" "$RC"
    assert_contains "…with the confirmed removal ($entry)" "$OUT" "removed: $SD/repo-sudo-$ALICE_HEX"
    assert_eq "…and leaves no lock ($entry)" "0" "$(count_files '.repo-sudo.lock')"
done

# The same recovery instructions without the lock. Do not infer an owner or
# issue a deletion instruction for an older stage without a complete record.
# The tree is the half-applied change again: Alice's ALL grant written over
# the scoped one that was saved, her legacy file retired, Bob's files beside.
reset_tree
put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
put "repo-sudo-$BOB_HEX" "$(canonical_scoped bob "$BOB_HEX")"
put bob-nopasswd "$(legacy_all bob)"
mkdir "$SAVED"
canonical_scoped alice "$ALICE_HEX" > "$SAVED/canonical"
legacy_all alice > "$SAVED/legacy"
reset_env; ENV_SET+=("SHIM_ID_UN=bob"); listing listing-passwd-only-warm
for record in missing truncated mismatched; do
    case "$record" in
        truncated) printf 'alice\n' > "$SAVED/record" ;;
        mismatched) printf '%s\n' bob "install:$ALICE_HEX:all:owned-scoped:owned-all" > "$SAVED/record" ;;
    esac
    remove
    assert_eq "$record record blocks changes" "1" "$RC"
    assert_contains "$record record preserves the stage for inspection" "$OUT" "Preserve $SAVED"
    assert_not_contains "$record record cannot produce a restore destination" "$OUT" "restore $SAVED/"
    assert_not_contains "$record record cannot discard backups" "$OUT" "remove $SAVED"
done
printf '%s\n' alice "install:$ALICE_HEX:all:owned-scoped:owned-all" > "$SAVED/record"
legacy_all bob > "$SAVED/legacy"
remove
assert_eq "a backup for the wrong login blocks recovery" "1" "$RC"
assert_contains "preserve the mismatched backup for inspection" "$OUT" "Preserve $SAVED"
assert_not_contains "an invalid backup suppresses even a partial restore plan" "$OUT" "restore $SAVED/"
legacy_all alice > "$SAVED/legacy"
remove
assert_eq "saved files alone still refuse a new transaction" "1" "$RC"
assert_contains "…with the canonical step" "$OUT" "restore $SAVED/canonical to $SD/repo-sudo-$ALICE_HEX"
assert_contains "…with the legacy step" "$OUT" "restore $SAVED/legacy to $SD/alice-nopasswd"
assert_not_contains "…and no lock to remove, because this transaction released its own" "$OUT" "remove $LOCKD"
assert_eq "…which is gone" "0" "$(count_files '.repo-sudo.lock')"
rm -rf "$SAVED"

# ---------------------------------------------------------------------------
echo ""
echo "16. A login sudoers would not read as one literal account is never installed"
# ---------------------------------------------------------------------------
# The grant writes the login unquoted (repo#1548). A user named ALL would grant
# every account, and the listing check would still read "verified".
hex_of() { printf %s "$1" | od -An -v -tx1 | tr -d '[:space:]'; }
# apply_token <login> <scope>: the published transaction with the token a preview
# of an empty tree would print, so the refusal does not depend on the preview
apply_token() {
    reset_env; ENV_SET+=("SHIM_ID_UN=$1" "SCOPE=$2"); listing "listing-$2"
    run_bash "$F_TRANSACTION
$F_HELPERS
MODE=install CONFIRMED='install:$(hex_of "$1"):$2:absent:absent' repo_sudo_apply"
}

for login in alice first.last first_last mary-jane bob@example.com 'host$' all ALLISON; do
    for scope in all scoped; do
        reset_tree; apply_token "$login" "$scope"
        assert_eq "'$login' installs $scope" "0" "$RC"
        assert_contains "'$login' is written literally ($scope)" \
            "$(content_of "$SD/repo-sudo-$(hex_of "$login")")" "$login ALL=(ALL) NOPASSWD:"
    done
    reset_env; ENV_SET+=("SHIM_ID_UN=$login"); listing listing-scoped
    status
    assert_not_contains "'$login' gets no login note" "$OUT" "one literal account"
done

# more than one account, a group, a netgroup, a uid, the keyword, or another name
for login in ALL alice,bob %wheel %:domain +admins '#1000' '!alice' 'alice!' 'DOMAIN\user' \
    'a=b' 'a(b' 'a)b' 'a:b' 'a#b' 'a"b' 'a%b' 'a+b' 'alice bob' ' alice' 'alice '; do
    for scope in all scoped; do
        reset_tree; apply_token "$login" "$scope"
        assert_eq "'$login' ($scope): the transaction is refused" "1" "$RC"
        assert_contains "'$login' ($scope): the refusal names the login and the outcome" "$OUT" \
            "does not read the login '$login' as one literal account; no policy changed"
        assert_eq "'$login' ($scope): no file, stage or lock exists" "0:0" \
            "$(count_files '*'):$(count_files '.repo-sudo.*')"
        if log_matches 'sudo transaction$|^(cp|mv|rm|chmod) |visudo -cf '; then
            no "'$login' ($scope): refused before the root transaction and its lock" "$(cat "$LOG")"
        else
            ok "'$login' ($scope): refused before the root transaction and its lock"
        fi
    done
    reset_env; ENV_SET+=("SHIM_ID_UN=$login"); listing listing-all
    preview install
    assert_eq "'$login': the install preview is refused" "1" "$RC"
    assert_contains "'$login': …by name" "$OUT" "does not read the login '$login' as one literal account"
    assert_not_contains "'$login': …and offers no token" "$OUT" "Confirmation token"
done

# A rule an earlier version installed for such a login stays visible and removable.
for login in ALL alice,bob; do
    hex="$(hex_of "$login")"
    reset_tree; put "repo-sudo-$hex" "$(canonical_all "$login" "$hex")"
    put "$login-nopasswd" "$(legacy_all "$login")"
    reset_env; ENV_SET+=("SHIM_ID_UN=$login"); listing listing-all
    preview install
    assert_eq "'$login' already installed: the install preview is still refused" "1" "$RC"
    assert_not_contains "…and is not reported as already configured" "$OUT" "already configured"
    for name in F_STATE F_STATUS F_POSTURE; do
        eval "text=\${$name}"
        run_bash "$F_HELPERS
$text"
        assert_eq "'$login' $name still runs" "0" "$RC"
        assert_contains "'$login' $name says the login is not one account" "$OUT" \
            "note: sudoers does not read the login '$login' as one literal account"
        assert_contains "'$login' $name still reports the installed file" "$OUT" "owned-all"
    done
    remove
    assert_eq "'$login': removal succeeds" "0" "$RC"
    assert_eq "'$login': both managed files are gone" "0" "$(count_files '*')"
done

# Finishing a staging cleanup writes no grant, so it is not refused either.
reset_tree; mkdir "$SD/.repo-sudo.cleanup.abcdefgh"
reset_env; ENV_SET+=("SHIM_ID_UN=ALL")
install
assert_eq "a refused login can still finish a staging cleanup" "0" "$RC"
assert_eq "…which removes the stage" "0" "$(count_files '.repo-sudo.*')"
assert_contains "the reference documents what an install refuses" "$(prose "$SUDO_REF")" \
    'The refusal applies to install only.'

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
