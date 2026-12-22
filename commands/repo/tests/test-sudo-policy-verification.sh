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
# markdown, so this suite reads each fence OUT OF THE DOCUMENT and runs it,
# the way test-sudo-rm-guard-contract.sh reads sudo.md's rm calls. Nothing is
# restated here that could drift from the doc: a fence that is deleted or
# renamed makes the extraction assertions fail instead of silently testing a
# copy.
#
# HOW sudo IS STUBBED. Nothing here touches a real /etc. A `sudo` shim on
# PATH runs the wrapped command unprivileged against a scratch tree and
# answers the operations that need root from FIXTURES — real output captured
# from sudo 1.9.16p2 in a disposable container by fixtures/sudo/capture.sh
# (sudo -l listings, visudo -c chain reports, cvtsudoers dumps). Where a flow
# needs the chain to follow the scratch tree (a file appears after the copy,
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
FIX="$SCRIPT_DIR/fixtures/sudo"

for f in "$SUDO_MD" "$HOST_MD" "$FIX/capture.sh" "$FIX/chain-dotted-legacy.txt" \
    "$FIX/listing-all.txt" "$FIX/listing-scoped.txt"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: required file not found at $f" >&2
        exit 1
    fi
done
for tool in awk sed od getconf mktemp; do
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
trap 'rm -rf "$SCRATCH"' EXIT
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
# Stand-in for sudo. Runs the wrapped command unprivileged and answers the
# operations that need root from fixture files. Every invocation is appended
# to $SHIM_LOG as one line of raw arguments.
LOG="${SHIM_LOG:?}"
printf '%s\n' "$*" >>"$LOG"
for a in "$@"; do
    case "$a" in
        /etc/*|/private/etc/*)
            echo "SHIM REFUSED: real system path in sudo args: $a" >&2
            exit 99 ;;
    esac
done
args=(); have_n=0; have_k=0
while [ $# -gt 0 ]; do
    case "$1" in
        -n) have_n=1 ;;
        -k) have_k=1 ;;
        --) shift; while [ $# -gt 0 ]; do args+=("$1"); shift; done; break ;;
        # sudo's own flags end at the command word; a later "-x" is the command's
        -l|-ll|-list|-v) [ ${#args[@]} -eq 0 ] && args+=("$1") ;;
        -*) [ ${#args[@]} -gt 0 ] && args+=("$1") ;;
        *)  args+=("$1") ;;
    esac
    shift
done
# a real sudo without a tty cannot ask for a password: under SHIM_STRICT_PROMPT
# any call that is not -n fails the way it would
if [ "$have_n" -eq 0 ] && [ "${SHIM_STRICT_PROMPT:-0}" = 1 ]; then
    echo "PROMPT $*" >>"$LOG"
    echo "sudo: a terminal is required to read the password; either use the -S option to read from standard input or configure an askpass helper" >&2
    exit 1
fi
[ ${#args[@]} -eq 0 ] && exit 0        # sudo -k / sudo -v with no command
cmd="${args[0]}"

case "$have_k:$cmd" in
    1:true) exit "${SHIM_TRUE_RC:-0}" ;;                      # the cold probe
esac
case "$cmd" in
    -v) exit "${SHIM_SUDO_V_RC:-0}" ;;
    true) exit "${SHIM_ACCESS_RC:-0}" ;;                      # the privilege sentinel
    -l|-ll)
        [ -n "${SHIM_LISTING:-}" ] && cat "$SHIM_LISTING"
        exit "${SHIM_LISTING_RC:-0}" ;;
    visudo)
        case " ${args[*]} " in
            *" -f "*|*" -cf "*|*" -c -f "*|*" -x "*) exit "${SHIM_CANDIDATE_RC:-0}" ;;
        esac
        [ -f "${SHIM_STATE:-/nonexistent}" ] && . "$SHIM_STATE"
        if [ "${BROKEN_CHAIN:-0}" = 1 ]; then
            sed "s#/etc/sudoers\.d#${SHIM_SUDOERS_DIR:?}#g" "$FIXTURES/chain-canonical-syntax-error.txt"
            exit 1
        fi
        if [ -n "${SHIM_CHAIN:-}" ]; then
            sed "s#/etc/sudoers\.d#${SHIM_SUDOERS_DIR:?}#g" "$SHIM_CHAIN"
        else
            # emulate the include rule on the scratch tree: a file whose name
            # has a '.' or ends in '~' is not read; an ignored directory still
            # leaves visudo -c exiting 0 for the main file
            echo "/etc/sudoers: parsed OK" | sed "s#/etc/sudoers\.d#${SHIM_SUDOERS_DIR:?}#g"
            [ "${SHIM_DIR_IGNORED:-0}" = 0 ] || exit "${SHIM_CHAIN_RC:-0}"
            for f in "${SHIM_SUDOERS_DIR:?}"/*; do
                b="${f##*/}"
                [ -f "$f" ] || continue
                case "$b" in *.*|*~) continue ;; esac
                echo "$f: parsed OK"
            done
        fi
        exit "${SHIM_CHAIN_RC:-0}" ;;
    cp) [ "${SHIM_CP_FAIL:-0}" = 0 ] || { echo "cp: cannot write: simulated failure" >&2; exit 1; } ;;
    rm)
        if [ "${SHIM_RM_FAIL:-0}" = 1 ]; then echo "rm: simulated failure" >&2; exit 1; fi
        case " ${args[*]} " in
            *" ${SHIM_SUDOERS_DIR:?}/"*)
                [ "${SHIM_BREAK_AFTER_RM:-0}" = 1 ] && echo "BROKEN_CHAIN=1" >"${SHIM_STATE:-/dev/null}" ;;
        esac ;;
esac
# "root" can overwrite a 0440 file; this shim runs unprivileged, so make an
# existing target writable for its user first
case "$cmd" in
    cp|tee) t="${args[${#args[@]}-1]}"; [ -e "$t" ] && [ ! -w "$t" ] && chmod u+w "$t" ;;
esac
# reading an "unreadable" file fails, as root-only 0440 does for a plain user
if [ "$cmd" = cat ] && [ "${SHIM_UNREADABLE:-}" = "${args[1]:-}" ]; then
    echo "cat: ${args[1]}: Permission denied" >&2
    exit 1
fi
exec "${args[@]}"
SHIM
cat > "$SHIM_BIN/id" <<'SHIM'
#!/usr/bin/env bash
if [ "$*" = "-un" ] && [ -n "${SHIM_ID_UN:-}" ]; then echo "$SHIM_ID_UN"; exit 0; fi
exec /usr/bin/id "$@"
SHIM
chmod +x "$SHIM_BIN/sudo" "$SHIM_BIN/id"

# ---------------------------------------------------------------------------
# Harness
# ---------------------------------------------------------------------------
ENV_SET=()          # extra NAME=VAL pairs for the next run
OUT=""; RC=0

reset_tree() { rm -rf "$SD"; mkdir -p "$SD"; rm -f "$STATE"; }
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
F_HELPERS="$(fence "$SUDO_MD" '^ *# repo-sudo helpers ')"
F_STATE="$(fence "$SUDO_MD" '^ *# repo-sudo state ')"
F_STATUS="$(fence "$SUDO_MD" '^ *# repo-sudo status ')"
F_REMOVE_SHOW="$(fence "$SUDO_MD" '^ *# repo-sudo remove [(]1/2[)] ')"
F_REMOVE="$(fence "$SUDO_MD" '^ *# repo-sudo remove [(]2/2[)] ')"
F_INSTALL="$(fence "$SUDO_MD" '^ *# repo-sudo install ')"
F_POSTURE="$(fence "$HOST_MD" '^ *# host-optimize sudo posture ')"

# run_bash <bash text>: run it with the shims in front, record OUT and RC
run_bash() {
    : > "$LOG"
    OUT="$(cd "$SCRATCH" && env SHIM_LOG="$LOG" SHIM_STATE="$STATE" FIXTURES="$FIX" \
        SHIM_SUDOERS_DIR="$SD" PATH="$SHIM_BIN:$PATH" \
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
log_has_write() { grep -qE '(^| )(cp|mv|rm|chmod|tee|install) |visudo -cf |^-k|^-v' "$LOG"; }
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
    for f in "$SD"/$1; do [ -e "$f" ] && n=$((n + 1)); done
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
for name in F_HELPERS F_STATE F_STATUS F_REMOVE_SHOW F_REMOVE F_INSTALL F_POSTURE; do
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
    if printf '%s' "$text" | grep -q '/etc/sudoers\.d'; then
        no "$name has no live /etc/sudoers.d after re-rooting" "a real path survived the rewrite"
    else
        ok "$name has no live /etc/sudoers.d after re-rooting"
    fi
done
assert_eq "the helpers fence defines no write or delete command" "0" \
    "$(printf '%s\n' "$F_HELPERS" | grep -cE '(^|[^[:alnum:]_]])(rm|cp|mv|chmod|tee|install) ')"
assert_eq "the status fence names no write or delete command" "0" \
    "$(printf '%s\n' "$F_STATUS" | grep -cE '(^|[^[:alnum:]_]])(rm|cp|mv|chmod|tee|install) ')"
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
chain alice chain-private-etc canonical
assert_eq "macOS /private/etc aliasing: the file is recognized as listed" "included" "$OUT"
chain alice chain-sudo-denied canonical
assert_eq "sudo itself refused to run visudo: unknown, not invalid" "unknown" "$OUT"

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
expect_effect "later PASSWD rule takes pkill out of ALL" listing-overridden overridden passwd
expect_effect "later PASSWD rule takes pkill out of a scoped grant" listing-scoped-narrowed passwd passwd
expect_effect "later rule with arguments: not verifiable, so ambiguous" listing-ambiguous-args passwd ambiguous
expect_effect "hand-edited NOPASSWD: ALL, !/bin/sh" listing-negated overridden broader
expect_effect "legacy ALL and canonical scoped both in effect" listing-both-paths verified broader
expect_effect "include listed first: the main file's later PASSWD rule wins" listing-include-first overridden passwd
expect_effect "PASSWD-only policy with a WARM credential" listing-passwd-only-warm passwd passwd
expect_effect "no privilege at all" listing-none none none
expect_effect "listing refused cold under a PASSWD-only policy" listing-passwd-cold unknown unknown
expect_effect "listing refused cold: inert dotted legacy file, PASSWD-only rule" listing-ignored-legacy-cold unknown unknown
expect_effect "listing refused under Defaults listpw=always although ALL is passwordless" listing-listpw-always unknown unknown
expect_effect "long (-ll) output is not the format the interpreter reads: unknown, never verified" listing-all-long unknown unknown

# the verdicts carry the rule responsible
reset_env; listing listing-overridden
hf 'repo_sudo_effect all && printf "%s\n" "$REPO_EFFECT_DETAIL"'
assert_contains "overridden names the later rule" "$OUT" "PASSWD: /usr/bin/pkill"
reset_env; listing listing-scoped-narrowed
hf 'repo_sudo_effect scoped && printf "%s\n" "$REPO_EFFECT_DETAIL"'
assert_eq "a narrowed scoped grant names the command that lost passwordless sudo" "/usr/bin/pkill" "$OUT"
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
assert_eq "it is a single sudo -n -l" "1" "$(grep -c '^-n -l$' "$LOG")"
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
if grep -qv '^-n ' "$LOG"; then
    no "every sudo in status is non-interactive" "$(grep -v '^-n ' "$LOG")"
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

# ---------------------------------------------------------------------------
echo ""
echo "7. Install: fresh, scoped, collision pair"
# ---------------------------------------------------------------------------
install() {   # [-- env set by caller]: helpers + install fence in one call
    run_bash "$F_HELPERS
$F_INSTALL"
}
reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-all
install
assert_eq "fresh ALL install exits 0" "0" "$RC"
assert_eq "the canonical file holds header, owner marker and the exact grant" "$(canonical_all alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
assert_eq "installed mode 0440" "440" "$(file_mode "$SD/repo-sudo-$ALICE_HEX")"
if [ "$(log_line_of '^visudo -cf ')" -lt "$(log_line_of '^cp ')" ]; then
    ok "the candidate is validated before it is copied"
else
    no "the candidate is validated before it is copied" "$(cat "$LOG")"
fi
if [ "$(log_line_of '^cp ')" -lt "$(log_line_of '^visudo -c$')" ]; then
    ok "the full-chain inclusion check runs after the copy"
else
    no "the full-chain inclusion check runs after the copy" "$(cat "$LOG")"
fi
if [ "$(log_line_of '^-n -l$')" -lt "$(log_line_of '^-k -n true$')" ]; then
    ok "for ALL the cold probe runs after the effect check"
else
    no "for ALL the cold probe runs after the effect check" "$(cat "$LOG")"
fi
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
if log_has "-k" || log_has "launchctl" || log_has "pkill" || log_has "spctl" || log_has "renice"; then
    no "a scoped install runs no command probe" "$(cat "$LOG")"
else
    ok "a scoped install runs no command probe — only the listing proves it"
fi

reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=scoped"); listing listing-scoped
install
assert_eq "a same-scope rerun exits 0" "0" "$RC"
if log_matches '^(cp|visudo -cf) '; then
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
run_bash "$F_HELPERS
$F_REMOVE"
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
if [ "$(log_line_of '^visudo -c$')" -lt "$(log_line_of '^rm -f ')" ]; then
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
if log_matches '^(cp|visudo -cf) '; then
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
    assert_contains "$1: says it refuses" "$OUT" "refusing to write"
    if log_matches '^(cp|visudo -cf) '; then no "$1: writes nothing" "$(cat "$LOG")"; else ok "$1: writes nothing"; fi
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

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_TRUE_RC=1"); listing listing-all
install
assert_eq "a cold probe that fails after a verified ALL grant rolls back" "1" "$RC"
assert_eq "…removing the file" "" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"

reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_scoped alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
install
assert_eq "a scope change to ALL that is not in effect exits non-zero" "1" "$RC"
assert_eq "the previous scoped grant is restored exactly" "$(canonical_scoped alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"
assert_eq "…at mode 0440" "440" "$(file_mode "$SD/repo-sudo-$ALICE_HEX")"
assert_contains "…and the message says so" "$OUT" "previous policy restored"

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
if log_matches '^cp '; then no "a failed candidate is never copied" "$(cat "$LOG")"; else ok "a failed candidate is never copied"; fi
assert_eq "the scratch file is cleaned up" "" "$(tmp_files_left)"

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SCOPE=bogus"); listing listing-all
install
assert_eq "an unknown SCOPE is refused before anything is written" "1" "$RC"
assert_contains "…by name" "$OUT" "SCOPE must be all or scoped"
if log_matches '^cp '; then no "an unknown SCOPE writes nothing" "$(cat "$LOG")"; else ok "an unknown SCOPE writes nothing"; fi

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_SUDO_V_RC=1"); listing listing-all
install
assert_eq "an authentication that cannot happen exits non-zero before any change" "1" "$RC"
if log_matches '^cp '; then no "no authentication, no write" "$(cat "$LOG")"; else ok "no authentication, no write"; fi

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_CP_FAIL=1"); listing listing-all
install
assert_eq "a failed copy exits non-zero" "1" "$RC"
assert_contains "…through the rollback path" "$OUT" "could not write"
assert_eq "the scratch file is still cleaned up" "" "$(tmp_files_left)"

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_RM_FAIL=1"); listing listing-passwd-only-warm
install
assert_eq "a failed effect check whose rollback also fails exits non-zero" "1" "$RC"
assert_contains "…and reports the rollback failure" "$OUT" "ROLLBACK FAILED"
assert_eq "…truthfully: the file is still there" "$(canonical_all alice "$ALICE_HEX")" "$(content_of "$SD/repo-sudo-$ALICE_HEX")"

# ---------------------------------------------------------------------------
echo ""
echo "10. Removal: only verified managed files, and it says what remains"
# ---------------------------------------------------------------------------
reset_tree; put "repo-sudo-$ALICE_HEX" "$(canonical_all alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice" "SHIM_STRICT_PROMPT=1")
run_bash "$F_HELPERS
$F_REMOVE_SHOW"
assert_contains "remove (1/2) shows the owned file" "$OUT" "owned-all"
assert_contains "…with its contents" "$OUT" "alice ALL=(ALL) NOPASSWD: ALL"
if log_has PROMPT || grep -qv '^-n ' "$LOG"; then
    no "remove (1/2) is read-only and non-interactive" "$(cat "$LOG")"
else
    ok "remove (1/2) is read-only and non-interactive"
fi
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-passwd-only-warm
run_bash "$F_HELPERS
$F_REMOVE"
assert_eq "remove (2/2) exits 0" "0" "$RC"
assert_eq "the owned file is gone" "0" "$(count_files '*')"
assert_contains "the chain is re-validated" "$OUT" "parsed OK"
assert_contains "what remains is read from the listing, not asserted" "$OUT" "policy that remains"
assert_contains "…here: a PASSWD rule" "$OUT" "passwd"

reset_tree; put "alice-nopasswd" "not ours"; put "repo-sudo-$ALICE_HEX" "$(canonical_scoped alice "$ALICE_HEX")"
reset_env; ENV_SET+=("SHIM_ID_UN=alice"); listing listing-scoped
run_bash "$F_HELPERS
$F_REMOVE"
assert_eq "removal with a foreign legacy file exits 0" "0" "$RC"
assert_eq "the foreign file is left in place" "not ours" "$(content_of "$SD/alice-nopasswd")"
assert_contains "…and said so" "$OUT" "left in place"
assert_eq "the owned canonical file is removed" "0" "$(count_files "repo-sudo-$ALICE_HEX")"

reset_tree; reset_env; ENV_SET+=("SHIM_ID_UN=alice")
run_bash "$F_HELPERS
$F_REMOVE"
assert_eq "nothing to remove exits 0" "0" "$RC"
assert_contains "…and says so" "$OUT" "nothing managed by /repo:sudo to remove"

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
if log_has_write || log_has PROMPT || grep -qv '^-n ' "$LOG"; then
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
assert_contains "host-optimize still delegates remediation to /repo:sudo" "$(cat "$HOST_MD")" 'delegated to `/repo:sudo`'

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
