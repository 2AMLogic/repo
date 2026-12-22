#!/usr/bin/env bash
# capture.sh — regenerate the sudo fixtures in this directory from a REAL
# sudo, inside a disposable root container (repo#1465).
#
# The fixtures next to this file are captured sudo output, not hand-written:
# `sudo -l` listings, `visudo -c` chain reports and `cvtsudoers` dumps that
# commands/repo/tests/test-sudo-policy-verification.sh feeds to the
# interpretation code published in commands/repo/sudo.md. A parser that is
# only ever fed output its author typed from memory can agree with itself and
# still be wrong about sudo, so everything it is tested against is reproduced
# here from the real binaries.
#
# Two stages in one file, because the capture rewrites /etc/sudoers and
# /etc/sudoers.d, creates users and sets their passwords:
#
#   capture.sh                  The entry point, safe to start on a development
#                               host. It changes nothing there: it starts a
#                               disposable container (no network, removed on
#                               exit), mounts this directory read-only and
#                               runs the second stage inside it.
#   capture.sh --in-container   The capture. It refuses to run anywhere but in
#                               the container the entry point started.
#
#   bash commands/repo/tests/fixtures/sudo/capture.sh \
#     | tar -x -C commands/repo/tests/fixtures/sudo
#
# REPO_SUDO_CAPTURE_IMAGE picks the image (default, and the one used for the
# committed fixtures: kicad/kicad:10.0 — Debian 13 with sudo 1.9.16p2; see
# CAPTURE.txt for the recorded provenance). REPO_SUDO_CAPTURE_ENGINE picks the
# container CLI (default docker).
#
# The second stage runs from a file, never as `bash -s` on stdin: it starts
# processes that read stdin (runuser, sudo -S), which would consume the rest
# of a script piped in. It closes stdin first thing for the same reason.
#
# The script writes a tar stream of the fixtures to stdout and its own log to
# stderr, and exits non-zero if any reproduction assertion failed, so a future
# sudo that changes a pinned behaviour fails the recapture instead of
# silently replacing the fixtures with output the tests no longer describe.
#
# What is reproduced, and asserted:
#   1. the reporter's finding — a sudoers.d file whose name contains a '.' is
#      ignored by the include directory (not listed by `visudo -c`, absent
#      from `cvtsudoers`) although `visudo -cf` calls it "parsed OK", and a
#      syntax error inside it leaves `visudo -c` exiting 0;
#   2. the canonical name sudo does read — /etc/sudoers.d/repo-sudo-<hex>;
#   3. what `sudo -k -n -l` prints, with cold credentials, for each policy
#      shape the published interpreter distinguishes;
#   4. that a cached credential makes `sudo -n true` succeed under a
#      PASSWD-only policy — why an effect check cannot be `sudo -n true`.
#
# The `effect-*` fixtures record sudo's own verdict for a real command run
# inside this disposable container (`true`, `pkill --version`): evidence for
# how rule order resolves, nothing more. The published flow in sudo.md and
# its tests never execute a service-management command.

set -u

# ---- stage 1: the entry point — isolate first, change nothing here ---------
if [ "${1:-}" != --in-container ]; then
    if [ "$#" -ne 0 ]; then
        echo "usage: bash capture.sh | tar -x -C <fixtures directory>" >&2
        exit 2
    fi
    ENGINE="${REPO_SUDO_CAPTURE_ENGINE:-docker}"
    IMAGE="${REPO_SUDO_CAPTURE_IMAGE:-kicad/kicad:10.0}"
    if ! command -v "$ENGINE" >/dev/null 2>&1; then
        echo "capture.sh: $ENGINE not found. The capture rewrites sudoers and creates users, so it runs only in a disposable container; nothing was changed." >&2
        exit 2
    fi
    if [ -t 1 ]; then
        echo "capture.sh: stdout is a tar stream; pipe it into tar -x -C <fixtures directory>" >&2
        exit 2
    fi
    HERE="$(CDPATH= cd "$(dirname "$0")" && pwd)" || exit 2
    # A fixed, resolvable host name: sudo prints it in every listing and
    # warns on each call when it cannot resolve it.
    exec "$ENGINE" run --rm --network none --user 0 \
        --hostname testhost --add-host testhost:127.0.0.1 \
        -e REPO_SUDO_CAPTURE=disposable -v "$HERE:/capture:ro" \
        --entrypoint bash "$IMAGE" /capture/capture.sh --in-container
fi

# ---- stage 2: the capture — only in the container stage 1 started ----------
if [ "$#" -ne 1 ] || [ "${REPO_SUDO_CAPTURE:-}" != disposable ]; then
    echo "capture.sh: --in-container is the second stage and is started by capture.sh itself. Run capture.sh with no arguments; nothing was changed." >&2
    exit 2
fi
if [ ! -e /.dockerenv ] && [ ! -e /run/.containerenv ]; then
    echo "capture.sh: this is not a container. The capture rewrites sudoers and creates users; nothing was changed." >&2
    exit 2
fi
if [ "$(id -u)" != 0 ]; then
    echo "capture.sh: the capture stage must run as root in its container" >&2
    exit 2
fi
for tool in sudo visudo cvtsudoers runuser useradd chpasswd tar od; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "capture.sh: required tool missing in this image: $tool" >&2
        exit 2
    fi
done
exec </dev/null

D=/etc/sudoers.d
HDR='# Installed by /repo:sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md'
SCOPED='/bin/launchctl, /usr/bin/pkill, /usr/sbin/spctl, /usr/bin/renice'
OUT="$(mktemp -d)" || exit 2
README_SRC=""
# Only what this run created is removed, by the names it was created under.
trap 'rm -rf "$OUT"; [ -z "$README_SRC" ] || rm -f "$README_SRC"' EXIT
LOG="$OUT/CAPTURE.txt"
FAILS=0

hex() { printf %s "$1" | od -An -v -tx1 | tr -d '[:space:]'; }
note() { printf '%s\n' "$*" >&2; printf '%s\n' "$*" >>"$LOG"; }

# expect <label> <detail-on-failure> <condition...> — assert a shell condition
expect() {
    local label="$1" detail="$2"; shift 2
    if "$@"; then
        note "PASS  $label"
    else
        note "FAIL  $label: $detail"
        FAILS=$((FAILS + 1))
    fi
}
rc_is() { [ "$(cat "$OUT/$1.rc")" = "$2" ]; }
has() { grep -qF -- "$2" "$OUT/$1.txt"; }
lacks() { ! has "$1" "$2"; }

# cap <name> <cmd...>   — run as root, capture merged output + exit status
cap() {
    local name="$1"; shift
    "$@" >"$OUT/$name.txt" 2>&1
    printf '%s\n' "$?" >"$OUT/$name.rc"
}
# cap_as <user> <name> <shell-snippet>  — run as <user> via sh -c
cap_as() {
    local user="$1" name="$2" snippet="$3"
    runuser -u "$user" -- env HOME="/home/$user" sh -c "$snippet" \
        >"$OUT/$name.txt" 2>&1
    printf '%s\n' "$?" >"$OUT/$name.rc"
}
# pol <main-sudoers-body>  — Ubuntu-like /etc/sudoers: Defaults, the body,
# then @includedir LAST, which is where real distros put it.
[ -f "$D/README" ] && { README_SRC="$(mktemp)"; cp "$D/README" "$README_SRC"; }
pol() {
    rm -f "$D"/*
    # the stock README ships 0444 in some images, which `visudo -c` reports as
    # bad permissions; 0440 is what a real distro installs it as
    if [ -n "$README_SRC" ]; then cp "$README_SRC" "$D/README"; chmod 440 "$D/README"; fi
    {
        printf 'Defaults\tenv_reset\n'
        printf 'Defaults\tmail_badpass\n'
        printf 'Defaults\tsecure_path="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"\n'
        printf '%s\n' "$1"
        printf '@includedir %s\n' "$D"
    } >/etc/sudoers
    chmod 440 /etc/sudoers
}
# drop <name> <grant-line>  — the legacy two-line drop-in: header + grant
drop() { printf '%s\n%s\n' "$HDR" "$2" >"$D/$1"; chmod 440 "$D/$1"; }
# drop3 <path> <login> <grant-commands>  — the canonical three-line layout:
# header, owner marker, grant
drop3() {
    printf '%s\n# repo-sudo-owner: %s\n%s ALL=(ALL) NOPASSWD: %s\n' \
        "$HDR" "$(hex "$2")" "$2" "$3" >"$1"
    chmod 440 "$1"
}
ALICE=repo-sudo-$(hex alice)
DOTTED=repo-sudo-$(hex first.last)
ADMIN='alice ALL=(ALL : ALL) ALL'
COLD='sudo -k -n -l'
WARM='echo alice-pass | sudo -S -v >/dev/null 2>&1; sudo -n -l'

for u in alice first.last first_last bob; do
    getent passwd "$u" >/dev/null || useradd -m -s /bin/bash "$u"
done
printf 'alice:alice-pass\nbob:bob-pass\nfirst.last:fl-pass\n' | chpasswd

{
    echo "Captured by commands/repo/tests/fixtures/sudo/capture.sh"
    echo "date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "os: $(sed -n 's/^PRETTY_NAME="\(.*\)"$/\1/p' /etc/os-release)"
    echo "sudo: $(sudo --version | sed -n 1p)"
    echo "kernel: $(uname -srm)"
    echo "layout: /etc/sudoers ends with '@includedir /etc/sudoers.d'"
} >>"$LOG"

# ---------------------------------------------------------------------------
note "== 1/2. the reporter's checks: dotted legacy vs canonical name =="
# ---------------------------------------------------------------------------
pol "$ADMIN"
drop alice-nopasswd 'alice ALL=(ALL) NOPASSWD: ALL'
drop first.last-nopasswd 'first.last ALL=(ALL) NOPASSWD: ALL'
drop3 "$D/$DOTTED" first.last ALL

cap chain-dotted-legacy visudo -c
cap candidate-dotted visudo -cf "$D/first.last-nopasswd"
expect "visudo -c exits 0 with a dotted drop-in present" "$OUT/chain-dotted-legacy.txt" \
    rc_is chain-dotted-legacy 0
expect "visudo -c lists the dot-free legacy file" "$OUT/chain-dotted-legacy.txt" \
    has chain-dotted-legacy "$D/alice-nopasswd: parsed OK"
expect "visudo -c does NOT list the dotted file" "$OUT/chain-dotted-legacy.txt" \
    lacks chain-dotted-legacy "$D/first.last-nopasswd"
expect "visudo -c lists the canonical repo-sudo-<hex> file" "$OUT/chain-dotted-legacy.txt" \
    has chain-dotted-legacy "$D/$DOTTED: parsed OK"
expect "visudo -cf on the ignored dotted file alone says parsed OK" "$OUT/candidate-dotted.txt" \
    has candidate-dotted "first.last-nopasswd: parsed OK"

# the effective policy: with only the dotted file for first.last, its rule is
# in no file sudo reads, so cvtsudoers does not carry it
rm -f "$D/$DOTTED"
cap cvtsudoers-ignored cvtsudoers -f sudoers /etc/sudoers
expect "cvtsudoers (dotted only) carries alice's rule" "$OUT/cvtsudoers-ignored.txt" \
    has cvtsudoers-ignored 'alice ALL = (ALL) NOPASSWD: ALL'
expect "cvtsudoers (dotted only) drops first.last's ignored rule" "$OUT/cvtsudoers-ignored.txt" \
    lacks cvtsudoers-ignored 'first.last'
drop3 "$D/$DOTTED" first.last ALL
cap cvtsudoers-canonical cvtsudoers -f sudoers /etc/sudoers
expect "cvtsudoers carries first.last's rule once the canonical file exists" "$OUT/cvtsudoers-canonical.txt" \
    has cvtsudoers-canonical 'first.last ALL = (ALL) NOPASSWD: ALL'

# a syntax error inside the ignored file is invisible to the chain check ...
printf 'this is not sudoers\n' >"$D/first.last-nopasswd"; chmod 440 "$D/first.last-nopasswd"
cap chain-dotted-syntax-error visudo -c
expect "visudo -c still exits 0 when the ignored dotted file is garbage" "$OUT/chain-dotted-syntax-error.txt" \
    rc_is chain-dotted-syntax-error 0
# ... the same garbage in a file sudo reads fails the chain check.
rm -f "$D/first.last-nopasswd"
printf 'this is not sudoers\n' >"$D/$DOTTED"; chmod 440 "$D/$DOTTED"
cap chain-canonical-syntax-error visudo -c
expect "visudo -c exits 1 on a syntax error in a file it reads" "$(cat "$OUT/chain-canonical-syntax-error.rc")" \
    rc_is chain-canonical-syntax-error 1

# ownership / mode problems on the managed file fail the chain check
drop3 "$D/$DOTTED" first.last ALL
chmod 644 "$D/$DOTTED"
cap chain-wrong-mode visudo -c
expect "visudo -c fails a 0644 managed file (bad permissions)" "$OUT/chain-wrong-mode.txt" \
    rc_is chain-wrong-mode 1
expect "0644 managed file: visudo names the problem" "$OUT/chain-wrong-mode.txt" \
    has chain-wrong-mode 'bad permissions'
chmod 440 "$D/$DOTTED"; chown first.last "$D/$DOTTED"
cap chain-wrong-owner visudo -c
expect "visudo -c fails a user-owned managed file (wrong owner)" "$OUT/chain-wrong-owner.txt" \
    rc_is chain-wrong-owner 1
expect "user-owned managed file: visudo names the problem" "$OUT/chain-wrong-owner.txt" \
    has chain-wrong-owner 'wrong owner'
chown root:root "$D/$DOTTED"

# an insecure include directory (here: owned by a non-root user) makes sudo
# skip every file in it, and `visudo -c` still exits 0
chown first.last "$D"
cap chain-insecure-dir visudo -c
expect "non-root-owned include dir: visudo -c exits 0" "$OUT/chain-insecure-dir.txt" \
    rc_is chain-insecure-dir 0
expect "non-root-owned include dir: no drop-in is listed" "$OUT/chain-insecure-dir.txt" \
    lacks chain-insecure-dir 'repo-sudo'
chown root:root "$D"

pol "$ADMIN"
cap chain-without-file visudo -c
expect "a clean chain without the managed file exits 0" "$OUT/chain-without-file.txt" \
    rc_is chain-without-file 0
expect "a clean chain without the managed file does not list it" "$OUT/chain-without-file.txt" \
    lacks chain-without-file 'repo-sudo'

# macOS layout: /etc is a symlink to /private/etc, and its sudoers names the
# real path in @includedir, so visudo reports /private/etc/sudoers.d/<file>.
# The tree created here is a SEPARATE directory, not an alias of /etc: the
# capture shows how visudo names a file under such an include and says nothing
# about which file that is. The suite settles identity on a scratch tree
# (test-sudo-policy-verification.sh, section 4). The tree is taken down file by
# file: an image that already has a /private keeps it untouched, and the
# recapture fails instead.
if [ -e /private ] || [ -L /private ]; then
    note "FAIL  /private exists in this image: the /private/etc layout is not captured over it"
    FAILS=$((FAILS + 1))
else
    mkdir /private /private/etc /private/etc/sudoers.d
    drop3 "/private/etc/sudoers.d/$ALICE" alice ALL
    printf '@includedir /private/etc/sudoers.d\n' >/private/etc/sudoers
    chmod 440 /private/etc/sudoers
    cap chain-private-etc visudo -c -f /private/etc/sudoers
    expect "an include named /private/etc/... is reported under that path" "$OUT/chain-private-etc.txt" \
        has chain-private-etc "/private/etc/sudoers.d/$ALICE: parsed OK"
    rm -f "/private/etc/sudoers.d/$ALICE" /private/etc/sudoers
    rmdir /private/etc/sudoers.d /private/etc /private
fi

# ---------------------------------------------------------------------------
note "== 2/2. policy listings with cold credentials =="
# ---------------------------------------------------------------------------
# Two capture shapes, because sudo word-wraps its listing to the terminal
# width and falls back to 80 columns when stdout is a file, but disables
# wrapping when stdout is a pipe (what `$(sudo -n -l)` sees). The plain names
# are the wrapped file form; the -pipe names are the unwrapped form.
pol "$ADMIN"; drop3 "$D/$ALICE" alice ALL
cap_as alice listing-all "$COLD"
cap_as alice listing-all-pipe 'sudo -k -n -l 2>&1 | cat'
cap_as alice listing-all-long 'sudo -k -n -ll'
expect "ALL grant lists as (ALL) NOPASSWD: ALL" "$OUT/listing-all.txt" \
    has listing-all '(ALL) NOPASSWD: ALL'
expect "listing carries the 'User ... may run the following commands' header" "$OUT/listing-all.txt" \
    has listing-all 'User alice may run the following commands'
expect "listing carries a Matching Defaults block when Defaults apply" "$OUT/listing-all.txt" \
    has listing-all 'Matching Defaults entries for alice'
expect "ALL grant: the unwrapped pipe form carries the same entry" "$OUT/listing-all-pipe.txt" \
    has listing-all-pipe '(ALL) NOPASSWD: ALL'

pol "$ADMIN"; drop3 "$D/$ALICE" alice "$SCOPED"
cap_as alice listing-scoped "$COLD"
cap_as alice listing-scoped-pipe 'sudo -k -n -l 2>&1 | cat'
cap_as alice listing-scoped-long 'sudo -k -n -ll'
expect "scoped grant lists its four commands (file form: wrapped at 80 columns)" "$OUT/listing-scoped.txt" \
    has listing-scoped 'spctl,'
expect "scoped grant lists its four commands on one line when stdout is a pipe" "$OUT/listing-scoped-pipe.txt" \
    has listing-scoped-pipe "(ALL) NOPASSWD: $SCOPED"

# Listing order is policy order and the last matching rule wins. With
# @includedir FIRST in /etc/sudoers (not the distro layout, which puts it
# last) a rule in the main file comes after the drop-in and takes pkill back
# behind a password although the drop-in grants ALL.
printf '@includedir %s\nalice ALL=(ALL) PASSWD: /usr/bin/pkill\n' "$D" >/etc/sudoers
chmod 440 /etc/sudoers
drop3 "$D/$ALICE" alice ALL
cap_as alice listing-include-first "$COLD"
cap_as alice effect-include-first-pkill 'sudo -k -n /usr/bin/pkill --version >/dev/null 2>&1; echo "rc=$?"'
cap_as alice effect-include-first-true 'sudo -k -n true; echo "rc=$?"'
expect "include-first layout: the listing shows the ALL entry before the PASSWD one" "$OUT/listing-include-first.txt" \
    has listing-include-first 'PASSWD: /usr/bin/pkill'
expect "include-first layout: the later PASSWD rule wins for pkill" "$OUT/effect-include-first-pkill.txt" \
    has effect-include-first-pkill 'rc=1'
expect "include-first layout: every other command stays passwordless" "$OUT/effect-include-first-true.txt" \
    has effect-include-first-true 'rc=0'

# unrelated NOPASSWD rules: an expanded Cmnd_Alias, a non-root runas match
pol "Cmnd_Alias SRVCMDS = /bin/systemctl, /usr/bin/journalctl
$ADMIN
alice ALL=(root) NOPASSWD: SRVCMDS
alice ALL=(bob) NOPASSWD: ALL"
drop3 "$D/$ALICE" alice "$SCOPED"
cap_as alice listing-scoped-unrelated "$COLD"
expect "a Cmnd_Alias is expanded in the short listing" "$OUT/listing-scoped-unrelated.txt" \
    has listing-scoped-unrelated '(root) NOPASSWD: /bin/systemctl, /usr/bin/journalctl'

# sticky tags within one entry
pol 'alice ALL=(ALL) NOPASSWD: /bin/launchctl, PASSWD: /usr/bin/pkill'
drop3 "$D/$ALICE" alice "$SCOPED"
cap_as alice listing-mixed-tags "$COLD"
expect "tags are sticky inside one entry and printed when they change" "$OUT/listing-mixed-tags.txt" \
    has listing-mixed-tags '(ALL) NOPASSWD: /bin/launchctl, PASSWD: /usr/bin/pkill'

# a later rule re-enabling the password for one command: last match wins
pol "$ADMIN"
drop3 "$D/$ALICE" alice ALL; drop zz-later 'alice ALL=(ALL) PASSWD: /usr/bin/pkill'
cap_as alice listing-overridden "$COLD"
cap_as alice effect-overridden-pkill 'sudo -k -n /usr/bin/pkill --version >/dev/null 2>&1; echo "rc=$?"'
cap_as alice effect-overridden-true 'sudo -k -n true; echo "rc=$?"'
rm -f "$D/zz-later"
drop3 "$D/$ALICE" alice "$SCOPED"; drop zz-later 'alice ALL=(ALL) PASSWD: /usr/bin/pkill'
cap_as alice listing-scoped-narrowed "$COLD"
cap_as alice effect-scoped-narrowed-true 'sudo -k -n true; echo "rc=$?"'
rm -f "$D/zz-later"
drop zz-later 'alice ALL=(ALL) PASSWD: /usr/bin/pkill -9'
cap_as alice listing-ambiguous-args "$COLD"
rm -f "$D/zz-later"

# a hand-edited managed file that carves an exception out of ALL
printf '%s\n# repo-sudo-owner: %s\nalice ALL=(ALL) NOPASSWD: ALL, !/bin/sh\n' "$HDR" "$(hex alice)" >"$D/$ALICE"
chmod 440 "$D/$ALICE"
cap_as alice listing-negated "$COLD"

# the legacy file (dot-free login) and the canonical file both in effect
drop alice-nopasswd 'alice ALL=(ALL) NOPASSWD: ALL'
drop3 "$D/$ALICE" alice "$SCOPED"
cap_as alice listing-both-paths "$COLD"
cap_as alice listing-both-paths-long 'sudo -k -n -ll'

# PASSWD-only policy: cold listing is refused; a cached credential admits it
pol "$ADMIN"
cap_as alice listing-passwd-cold "$COLD"
cap_as alice listing-passwd-only-warm "$WARM"
cap_as alice effect-warm-passwd-only 'echo alice-pass | sudo -S -v >/dev/null 2>&1; sudo -n true; echo "rc=$?"'
# no privileges at all: with the default listpw=any a user without a single
# NOPASSWD entry cannot even get the listing without a password, so this one
# is captured under listpw=never to show the text sudo uses for it
pol 'Defaults	listpw = never'
cap_as bob listing-none "$COLD"
# an ignored dotted legacy file plus a PASSWD-only rule, cold
pol 'first.last ALL=(ALL : ALL) ALL'
drop first.last-nopasswd 'first.last ALL=(ALL) NOPASSWD: ALL'
cap_as first.last listing-ignored-legacy-cold "$COLD"
cap_as first.last effect-ignored-legacy-warm \
    'echo fl-pass | sudo -S -v >/dev/null 2>&1; sudo -k; sudo -n true; echo "rc=$?"'

# listpw=always: the listing needs a password although ALL is passwordless
pol 'Defaults	listpw = always'
drop3 "$D/$ALICE" alice ALL
cap_as alice listing-listpw-always "$COLD"
cap_as alice effect-listpw-always-true 'sudo -k -n true; echo "rc=$?"'

# unprivileged `sudo -n visudo -c` with cold credentials
cap_as bob chain-sudo-denied 'sudo -k -n visudo -c'

# ---- assertions on the listings -------------------------------------------
expect "PASSWD-only policy: cold listing is refused" "$OUT/listing-passwd-cold.txt" \
    rc_is listing-passwd-cold 1
expect "PASSWD-only policy: cold listing says a password is required" "$OUT/listing-passwd-cold.txt" \
    has listing-passwd-cold 'a password is required'
expect "PASSWD-only policy: warm listing shows the rule without NOPASSWD" "$OUT/listing-passwd-only-warm.txt" \
    has listing-passwd-only-warm '(ALL : ALL) ALL'
expect "PASSWD-only policy with a cached credential: sudo -n true succeeds" "$OUT/effect-warm-passwd-only.txt" \
    has effect-warm-passwd-only 'rc=0'
expect "no privileges: listing says so" "$OUT/listing-none.txt" \
    has listing-none 'may not run sudo'
expect "no privileges: listing exit status" "$(cat "$OUT/listing-none.rc")" \
    rc_is listing-none 1
expect "a later PASSWD rule takes pkill back out of an earlier NOPASSWD: ALL" "$OUT/effect-overridden-pkill.txt" \
    has effect-overridden-pkill 'rc=1'
expect "...while every other command stays passwordless under the same ALL" "$OUT/effect-overridden-true.txt" \
    has effect-overridden-true 'rc=0'
expect "scoped policy leaves other commands behind a password" "$OUT/effect-scoped-narrowed-true.txt" \
    has effect-scoped-narrowed-true 'rc=1'
expect "listpw=always: cold listing refused" "$OUT/listing-listpw-always.txt" \
    rc_is listing-listpw-always 1
expect "listpw=always: sudo -k -n true succeeds although the listing is refused" "$OUT/effect-listpw-always-true.txt" \
    has effect-listpw-always-true 'rc=0'
expect "ignored legacy + PASSWD-only: cold listing is refused" "$OUT/listing-ignored-legacy-cold.txt" \
    rc_is listing-ignored-legacy-cold 1
expect "ignored legacy: sudo needs a password right after a login" "$OUT/effect-ignored-legacy-warm.txt" \
    has effect-ignored-legacy-warm 'rc=1'
expect "unprivileged cold 'sudo -n visudo -c' is refused" "$OUT/chain-sudo-denied.txt" \
    rc_is chain-sudo-denied 1
expect "unprivileged cold 'sudo -n visudo -c' says a password is required" "$OUT/chain-sudo-denied.txt" \
    has chain-sudo-denied 'a password is required'

# ---- emit -----------------------------------------------------------------
printf 'assertions failed: %s\n' "$FAILS" >>"$LOG"
(cd "$OUT" && tar -cf - .)
echo "capture.sh done, $FAILS failed assertion(s)" >&2
[ "$FAILS" -eq 0 ]
