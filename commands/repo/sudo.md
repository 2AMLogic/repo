---
name: "sudo"
description: "Opt-in passwordless sudo for a dev machine — install a visudo-validated /etc/sudoers.d drop-in (ALL or a scoped command list) so an agent over SSH isn't blocked on password prompts; always confirmed first, and verified against sudo's own policy listing"
domain: repo
type: command
user-invocable: true
disable-model-invocation: true
---

# /repo:sudo — Passwordless-sudo setup for dev machines

Install (or inspect, or remove) a `NOPASSWD:` **sudoers drop-in** for the
current user on **this machine**, so an agent driving the box over SSH isn't
stopped dead by a `sudo` password prompt it can't answer. A non-interactive SSH
session has no TTY to type a password into, so every root-level remediation —
`launchctl bootout`, killing a runaway root process, `spctl`, `renice` — stalls
until a human runs the command by hand. This command installs the standard fix
once, safely, so agent-driven remote sessions can finish end-to-end.

This is **machine-global, consequential setup**: the drop-in grants anyone
holding the user's SSH key effective root on this box. It is therefore in the
same **always-confirm-first** class as `/repo:followups` and
`/repo:update-tools` — it shows the **exact file contents** it will write and
**never applies silently**, even without `--ask`. There is nothing to opt into;
confirmation is the only mode. The reasonable trade this makes — passwordless
root for personal dev machines on a private tailnet — is a deliberate operator
choice, so the operator makes it explicitly every time a scope changes.

> **Touch ID is the better answer for *local, interactive* use** — enabling
> `pam_tid.so` in `/etc/pam.d/sudo` lets a Mac authorize `sudo` with a
> fingerprint. But Touch ID does **not** work over SSH (there is no local
> fingerprint reader on the remote end), which is exactly why a `NOPASSWD:`
> drop-in is the right tool for **agent sessions** and this command exists.

The **destructive-command guard still applies on top.** Passwordless sudo
removes the *password* gate, not the guard's `ask`/`block` gates on risky
commands (`rm -rf /`, force-push to `main`, cloud destruction, …). Granting
passwordless root does not weaken any of those checks.

**Run this from a host session, not from inside a Loom-managed repo session.**
`/repo:sudo` configures *the machine*, not this repository's contents, and its
write step (step 6) is deliberately built around `mktemp` — a path this repo's
worktree-write-confinement guard can never resolve, so it is denied
**fail-closed** whenever a managed worktree exists here. That denial is
expected and must not be worked around: invoke `/repo:sudo` from a session
outside a Loom-managed checkout, or have the operator run step 6's commands
by hand in a plain shell/SSH login. Full explanation, and why the temp file
must stay `mktemp`-created, is in the guard note in
[step 6](#6-confirm-then-write--validate--verify--roll-back).

## Usage

```
/repo:sudo                 # Guided: explain the grant, confirm, install an ALL-scoped drop-in
/repo:sudo --scoped        # Confirm, then install a command-list-scoped drop-in
                             #   (launchctl, pkill, spctl, renice) instead of ALL
/repo:sudo --status        # Report both drop-in paths, whether sudo reads them, and what
                             #   passwordless policy is in effect — writes nothing, prompts for nothing
/repo:sudo --remove        # Confirm, then remove this command's drop-in files
```

## How it works

### The file name is part of the grant

Both macOS and Linux read `/etc/sudoers.d` automatically, so no OS branching
is needed for a file there to be picked up:

- **macOS** — `/etc/sudoers` (a symlink target of `/private/etc/sudoers`)
  ends `@includedir /private/etc/sudoers.d`, and `/etc/sudoers.d` is
  `/private/etc/sudoers.d`.
- **Linux** — nearly every distro ends `/etc/sudoers` with
  `#includedir /etc/sudoers.d`.

But sudo **silently skips a file in that directory whose name contains a `.`
or ends in `~`** (sudoers(5), `@includedir`) — and it skips the whole directory
when its ownership or mode is insecure, still exiting 0. A drop-in named after
a dotted login (`first.last-nopasswd`) therefore grants nothing, while every
check that only asks *sudoers syntax* calls it fine. So the name is chosen for
the include rule, not for readability:

```
/etc/sudoers.d/repo-sudo-<hex-login>       canonical: every new install
/etc/sudoers.d/<user>-nopasswd             legacy: what earlier versions wrote
```

`<hex-login>` is the lowercase hexadecimal encoding of the exact login bytes
(`od -An -v -tx1`; `first.last` → `66697273742e6c617374`). It contains no `.`,
it is injective — `first.last` and `first_last` get different names, where
replacing punctuation would have collided — and it is disjoint from every
legacy name. The `-v` matters: `od` otherwise replaces repeated output lines
with `*`, which would give two long logins made of the same byte one name. The
real login stays on the grant line. The legacy path is still discovered in every
mode: for a dot-free login such as `alice` it is a working grant that stays
valid; for a dotted login it is the inert file this command used to leave
behind, and `/repo:sudo` offers to repair it.

### Ownership: how `/repo:sudo` recognizes its own files

A managed file is exactly three lines (two for a legacy file): the
**discoverability header** first, an **owner marker** naming the login the
file belongs to, and the single grant.

```
# Installed by /repo:sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md
# repo-sudo-owner: <hex-login>
<user> ALL=(ALL) NOPASSWD: ALL
```

A path counts as *owned* only when its content matches one of the two grant
shapes below byte for byte. Anything else — a hand-edited allowlist, a
different header, a symlink, a directory — is **not ours**: it is reported and
left alone, never overwritten and never removed. A file that exists but cannot
be read is reported as *unreadable*, not guessed at.

Two scopes are supported:

- **ALL** (default) — blanket passwordless root:

  ```
  <user> ALL=(ALL) NOPASSWD: ALL
  ```

- **Scoped** (`--scoped`) — passwordless only for a small allowlist of
  service-management commands, so agents are unblocked on the operations that
  actually stall over SSH without granting blanket root:

  ```
  <user> ALL=(ALL) NOPASSWD: /bin/launchctl, /usr/bin/pkill, /usr/sbin/spctl, /usr/bin/renice
  ```

  Anything outside that list still prompts for a password. The allowlist is
  fixed: a file with an edited list no longer matches what this command
  generates, so it stops being recognized and reported as managed. If a
  machine needs more, that is a sudoers edit outside `/repo:sudo`.

### Verification: three checks, each one catching what the others cannot

1. **Candidate syntax** — `visudo -cf` validates the file in
   isolation *before* it is moved into `/etc/sudoers.d/`. A malformed drop-in
   never becomes live policy.
2. **Inclusion** — after the move, `visudo -c` must **list the new file**.
   Its exit status alone proves nothing: it is 0 with the file ignored (the
   dotted-name case, an insecure include directory) and 0 with a syntax error
   in a file sudo skips. Only the file's own line in the output shows that
   sudo read it.
3. **Effect** — the sudo policy listing shows the user's rules, and the grant must be
   *in effect* there: an explicit `NOPASSWD` entry for the requested scope,
   with no later entry taking it back. A failed check rolls the change back
   and exits non-zero (step 6).

The old effect check, `sudo -n true`, is not one of them. It succeeds on a
**cached** password typed minutes earlier, so it reports success for an inert
file, and under a scoped grant it fails for a working one.

### Reading the policy listing

`sudo -n -l` never prompts. It prints the rules that apply to the user on this
host, in policy order, and sudo gives the **last matching rule** the deciding
word. The interpreter in step 1 reads the listing exactly that way:

- an entry is `(run-as) [tags:] commands`; only entries that may run as root
  count, applying later run-as inclusions or exclusions. The tags are sticky within one entry (`NOPASSWD: /bin/launchctl,
  PASSWD: /usr/bin/pkill` means launchctl without a password, pkill with one);
- `ALL` covers everything; a plain path covers that command; anything with a
  glob, arguments or a digest *may* match, so after the grant it makes the
  result **ambiguous** rather than verified;
- a later entry that requires a password, or denies a command, **overrides**
  the grant (`overridden`); under `--scoped`, an effective `NOPASSWD: ALL`
  from anywhere is reported as **broader** than what was asked for;
- a listing that is refused (`sudo: a password is required` — normal with
  cold credentials when no `NOPASSWD` rule exists at all, or under
  `Defaults listpw=always`) is **unknown**, never a pass and never a failure.

The verdicts are `verified`, `broader`, `partial` (only some scoped commands
are passwordless), `passwd`, `denied`, `none`, `overridden`, `ambiguous` and
`unknown`. `sudo -n -ll` prints the same policy in a longer human-readable
form (`Options: !authenticate` is `NOPASSWD`) when you want to read it
yourself.

The tags describe the user's policy. Noninteractive inspection uses
`sudo -k -n` so it neither relies on nor refreshes cached credentials.
A refused read is reported as unknown. Confirmed application uses
`sudo -n -l -U "$USER_NAME"` from the root transaction to read the original
user's policy even after a grant has narrowed.

## Steps

### 1. Helpers (read-only)

Every step below is built on these functions. **Define them in every Bash call
that uses them** — paste this fence together with the step's own fence into one
call. They perform read-only inspection through `SUDO`,
which is `sudo -k -n` unless the operator chooses an authenticated preview.

```bash
# repo-sudo helpers (read-only) — define them in every Bash call that uses them
SUDO=(sudo -k -n)
REPO_SUDO_TRANSACTION=no
REPO_SUDO_HEADER='# Installed by /repo:sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md'
REPO_SUDO_DIR=/etc/sudoers.d
REPO_SUDO_SCOPED='/bin/launchctl, /usr/bin/pkill, /usr/sbin/spctl, /usr/bin/renice'
# Reads `sudo -l` output and prints "<verdict> <detail>" for -v scope.
# Listing order is policy order and the LAST matching entry decides, exactly
# as sudo evaluates a command, so an entry is judged by what comes after it.
REPO_SUDO_AWK='
function rootrunas(spec,    a, n, u, i, term, neg, applies) {
    split(spec, a, / *: */)
    n = split(a[1], u, / *, */)
    for (i = 1; i <= n; i++) {
        term = u[i]
        neg = (term ~ /^!/)
        sub(/^! */, "", term)
        if (term == "ALL" || term == "root" || term ~ /^#0+$/)
            applies = (neg ? 0 : 1)
        else if (term ~ /^[%+]/ || term ~ /^[A-Z][A-Z_0-9]*$/)
            applies = -1
    }
    if (applies && a[2] != "" && a[2] != "ALL") return -1
    return applies
}
function flush(    applies) {
    if (cur == "") return
    nentries++
    sub(/^[[:space:]]+/, "", cur)
    tag = "passwd"
    if (match(cur, /^\([^)]*\)[[:space:]]/)) {
        applies = rootrunas(substr(cur, 2, RLENGTH - 3))
        if (applies) consume(substr(cur, RLENGTH + 1), applies)
    }
    cur = ""
}
function consume(rest, applies,    n, p, i, cmd, neg, value, key, action) {
    # A comma escaped inside an argument is not a command separator.
    if (rest ~ /\\,/) { uncertain["*"] = ++order; uncertainLine["*"] = cur; return }
    n = split(rest, p, /,/)
    for (i = 1; i <= n; i++) {
        cmd = p[i]
        sub(/^[[:space:]]+/, "", cmd)
        sub(/[[:space:]]+$/, "", cmd)
        while (match(cmd, /^[A-Z][A-Z_]*:[[:space:]]+/)) {
            key = substr(cmd, 1, RLENGTH)
            sub(/:[[:space:]]*$/, "", key)
            if (key == "NOPASSWD") tag = "passwordless"
            else if (key == "PASSWD") tag = "passwd"
            cmd = substr(cmd, RLENGTH + 1)
        }
        neg = (cmd ~ /^!/)
        sub(/^! */, "", cmd)
        value = (neg ? "denied" : tag)
        action = applies
        if (cmd == "ALL") key = ""
        else if (cmd == "sudoedit" || cmd ~ /^\/[a-zA-Z0-9_\/.+-]*[a-zA-Z0-9_.+-]$/) key = cmd
        else if (match(cmd, /^\/[a-zA-Z0-9_\/.+-]*[a-zA-Z0-9_.+-][[:space:]]+/)) {
            key = substr(cmd, 1, RLENGTH)
            sub(/[[:space:]]+$/, "", key)
            action = -1
        } else key = "*"
        if (action < 0 || key == "*") {
            uncertain[key] = ++order
            uncertainLine[key] = cur
        } else {
            last[key] = ++order
            result[key] = value
            rule[key] = cur
        }
    }
}
function outcome(cmd,    key, risk) {
    key = (last[cmd] > last[""] ? cmd : "")
    risk = "*"
    if (uncertain[""] > uncertain[risk]) risk = ""
    if (uncertain[cmd] > uncertain[risk]) risk = cmd
    if (uncertain[risk] > last[key]) {
        detail = uncertainLine[risk]
        return "ambiguous"
    }
    detail = rule[key]
    return (last[key] ? result[key] : "none")
}
BEGIN { nprobe = split(allow, probe, /, /) }
/^[[:space:]]*\(/ { flush(); cur = $(0); next }
/^[[:space:]]*$/  { flush(); next }
cur != ""         { cur = cur " " $(0) }
END {
    flush()
    if (nentries == 0) { print "unknown no entry lines recognised"; exit }
    blanket = outcome("")
    blanketDetail = detail
    if (scope == "all") {
        if (blanket != "passwordless") { print blanket " " blanketDetail; exit }
        for (cmd in last) {
            if (cmd == "" || last[cmd] <= last[""]) continue
            verdict = outcome(cmd)
            if (verdict == "ambiguous") { print verdict " " detail; exit }
            if (verdict != "passwordless") { print "overridden " detail; exit }
        }
        for (cmd in uncertain) {
            if (cmd != "" && cmd != "*" && outcome(cmd) == "ambiguous") {
                print "ambiguous " detail; exit
            }
        }
        print "verified " blanketDetail
        exit
    }
    for (i = 1; i <= nprobe; i++) {
        verdict = outcome(probe[i])
        if (verdict == "passwordless") { allowed++; continue }
        if (missing == "") first = verdict
        else missing = missing ", "
        missing = missing probe[i] " (" verdict ")"
        if (verdict == "ambiguous") missing = missing " " detail
    }
    if (missing != "") print (allowed ? "partial" : first) " " missing
    else if (blanket == "passwordless") print "broader " blanketDetail
    else print "verified"
}'

repo_sudo_resolve() {   # sets USER_NAME, LOGIN_HEX, DROPIN (canonical), LEGACY_DROPIN
    USER_NAME="$(id -un)"
    LOGIN_HEX="$(printf %s "$USER_NAME" | od -An -v -tx1 | tr -d '[:space:]')"
    DROPIN="${REPO_SUDO_DIR}/repo-sudo-${LOGIN_HEX}"
    LEGACY_DROPIN="${REPO_SUDO_DIR}/${USER_NAME}-nopasswd"
    [ -n "$LOGIN_HEX" ]
}

repo_sudo_name_fits() {   # <basename>: the filesystem allows a name this long
    local max
    max="$(getconf NAME_MAX "$REPO_SUDO_DIR" 2>/dev/null || echo 255)"
    [ "$(LC_ALL=C printf '%s' "${1}" | wc -c)" -le "$max" ]
}

repo_sudo_grant() {   # <all|scoped>: the grant line for the exact login
    case "${1}" in
        all)    printf '%s ALL=(ALL) NOPASSWD: ALL\n' "$USER_NAME" ;;
        scoped) printf '%s ALL=(ALL) NOPASSWD: %s\n' "$USER_NAME" "$REPO_SUDO_SCOPED" ;;
        *)      return 1 ;;
    esac
}

repo_sudo_body() {   # <canonical|legacy> <all|scoped>: the exact content of a managed file
    printf '%s\n' "$REPO_SUDO_HEADER"
    if [ "${1}" = canonical ]; then printf '# repo-sudo-owner: %s\n' "$LOGIN_HEX"; fi
    repo_sudo_grant "${2}"
}

repo_sudo_path() {   # <canonical|legacy>: print that path
    if [ "${1}" = canonical ]; then echo "$DROPIN"; else echo "$LEGACY_DROPIN"; fi
}

# repo_sudo_classify <canonical|legacy> prints one of:
#   absent | owned-all | owned-scoped | foreign | symlink | not-regular |
#   unreadable | unknown
repo_sudo_definitions() {
    declare -p REPO_SUDO_HEADER REPO_SUDO_DIR REPO_SUDO_SCOPED REPO_SUDO_AWK \
        USER_NAME LOGIN_HEX DROPIN LEGACY_DROPIN
    declare -f repo_sudo_path repo_sudo_grant repo_sudo_body repo_sudo_classify_path \
        repo_sudo_classify repo_sudo_chain repo_sudo_effect repo_sudo_effect_report
}

repo_sudo_classify_path() {
    local path rc
    path="$(repo_sudo_path "${1}")"
    if [ ! -x "$REPO_SUDO_DIR" ]; then echo unknown; return; fi
    if [ -L "$path" ]; then echo symlink; return; fi
    if [ ! -e "$path" ]; then echo absent; return; fi
    if [ ! -f "$path" ]; then echo not-regular; return; fi
    cmp -s "$path" <(repo_sudo_body "${1}" all); rc=$?
    case "$rc" in
        0) echo owned-all; return ;;
        1) ;;
        *) echo unreadable; return ;;
    esac
    cmp -s "$path" <(repo_sudo_body "${1}" scoped); rc=$?
    case "$rc" in
        0) echo owned-scoped ;;
        1) echo foreign ;;
        *) echo unreadable ;;
    esac
}

repo_sudo_classify() {
    if [ "${REPO_SUDO_TRANSACTION:-}" = yes ]; then
        repo_sudo_classify_path "${1}"
    else
        "${SUDO[@]}" -- /bin/bash -p -c "$(repo_sudo_definitions)
repo_sudo_classify_path "\${1}"" repo-sudo "${1}" 2>/dev/null || echo unknown
    fi
}

# repo_sudo_chain <path> sets REPO_CHAIN to included | ignored | invalid |
# unknown and REPO_CHAIN_DETAIL to visudo's own words for that file. Exit
# status alone is not consulted: an ignored file leaves `visudo -c` exiting 0.
REPO_CHAIN=""; REPO_CHAIN_DETAIL=""
repo_sudo_chain() {
    local out rc mine
    REPO_CHAIN_DETAIL=""
    if [ "${REPO_SUDO_TRANSACTION:-}" = yes ]; then
        out="$(LC_ALL=C visudo -c 2>&1)"; rc=$?
    else
        out="$(LC_ALL=C "${SUDO[@]}" visudo -c 2>&1)"; rc=$?
    fi
    if [ "$rc" -ne 0 ] && grep -q '^sudo:' <<< "$out"; then
        REPO_CHAIN=unknown; REPO_CHAIN_DETAIL="$out"; return 0
    fi
    # macOS names the real directory, /private/etc/sudoers.d, in its @includedir
    mine="$(printf '%s\n' "$out" | awk -v p="${1}: " -v q="/private${1}: " \
        'index($(0), p) == 1 || index($(0), q) == 1')"
    if [ -n "$mine" ]; then REPO_CHAIN_DETAIL="$mine"; else REPO_CHAIN_DETAIL="$out"; fi
    if [ "$rc" -eq 0 ] && [ -n "$mine" ]; then REPO_CHAIN=included
    elif [ "$rc" -eq 0 ]; then REPO_CHAIN=ignored
    else REPO_CHAIN=invalid
    fi
}

# repo_sudo_effect <all|scoped> sets REPO_EFFECT to verified | broader | passwd
# | denied | none | overridden | ambiguous | unknown, and REPO_EFFECT_DETAIL to
# the rule responsible — all from the policy listing, never from a cached
# credential.
REPO_EFFECT=""; REPO_EFFECT_DETAIL=""
repo_sudo_effect() {
    local listing rc line
    REPO_EFFECT_DETAIL=""
    if [ "${REPO_SUDO_TRANSACTION:-}" = yes ]; then
        listing="$(LC_ALL=C sudo -n -l -U "$USER_NAME" 2>&1)"; rc=$?
    else
        listing="$(LC_ALL=C "${SUDO[@]}" -l 2>&1)"; rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        case "$listing" in
            *"may not run sudo"*|*"is not allowed to run sudo"*) REPO_EFFECT=none; return 0 ;;
        esac
        REPO_EFFECT_DETAIL="$(printf '%s\n' "$listing" | head -1)"
        [ -n "$REPO_EFFECT_DETAIL" ] || REPO_EFFECT_DETAIL="the listing was refused"
        REPO_EFFECT=unknown; return 0
    fi
    line="$(printf '%s\n' "$listing" | awk -v scope="${1}" -v allow="$REPO_SUDO_SCOPED" "$REPO_SUDO_AWK")"
    REPO_EFFECT="${line%% *}"
    REPO_EFFECT_DETAIL="${line#* }"
    [ "$line" != "${line#* }" ] || REPO_EFFECT_DETAIL=""
}

repo_sudo_effect_report() {   # <all|scoped>: the verdict, with the rule behind it
    repo_sudo_effect "${1}"
    printf '%-7s %s\n' "${1}:" "$REPO_EFFECT"
    case "$REPO_EFFECT" in verified|none) ;; *) [ -z "$REPO_EFFECT_DETAIL" ] || printf '        %s\n' "$REPO_EFFECT_DETAIL" ;; esac
}

# repo_sudo_state_report <canonical|legacy> [show]: the path, its state, and
# whether sudo reads it; "show" also prints the content of an owned file.
repo_sudo_state_report() {
    local path state
    path="$(repo_sudo_path "${1}")"
    state="$(repo_sudo_classify "${1}")"
    printf '%-10s %s\n' "${1}" "$path"
    printf '           file:  %s\n' "$state"
    case "$state" in owned-*) ;; *) return 0 ;; esac
    repo_sudo_chain "$path"
    case "$REPO_CHAIN" in
        included) printf '           sudo:  reads it (visudo -c lists it as parsed)\n' ;;
        ignored)  printf '           sudo:  DOES NOT READ IT (visudo -c passes without listing it)\n' ;;
        invalid)  printf '           sudo:  the chain it is in fails validation:\n%s\n' "$REPO_CHAIN_DETAIL" ;;
        unknown)  printf '           sudo:  unknown (visudo -c could not run):\n%s\n' "$REPO_CHAIN_DETAIL" ;;
    esac
    if [ "${2:-}" = show ]; then
        printf '           contents:\n'
        repo_sudo_body "${1}" "${state#owned-}" | sed 's/^/             /'
    fi
}
```

### 2. Resolve the target and read current state

Run step 1's fence and this one together in one call — every mode starts
here, and with step 3 it is the whole of `--status`.

```bash
# repo-sudo state — needs the helpers in this call. Read-only.
repo_sudo_resolve || { echo "cannot resolve the login name" >&2; exit 1; }
if ! repo_sudo_name_fits "${DROPIN##*/}"; then
    echo "the login name is too long for a file in $REPO_SUDO_DIR" >&2
    exit 1
fi
echo "/repo:sudo for $USER_NAME (repo-sudo-${LOGIN_HEX})"
repo_sudo_state_report canonical
repo_sudo_state_report legacy
```

Determine the **requested** scope from the flags: `--scoped` → scoped list;
otherwise → ALL. (`--status` and `--remove` don't request a scope.)

### 3. `--status` — report only, write nothing

Run step 1's fence and this one together, then **stop**. This mode never
writes, never prompts (every `sudo` is `sudo -k -n`), does not touch cached
credentials, and leaves the files' mtimes alone.

```bash
# repo-sudo status — needs the helpers in this call. Writes nothing, prompts for nothing.
repo_sudo_resolve || { echo "cannot resolve the login name" >&2; exit 1; }
repo_sudo_state_report canonical
repo_sudo_state_report legacy
echo "policy:   what a passwordless sudo may do right now, read from the policy listing (sudo -k -n -l)"
repo_sudo_effect_report all
repo_sudo_effect_report scoped
```

Report what the lines mean, in these terms:

- **absent** — no file at that path. **owned-all / owned-scoped** — a managed
  file; the `sudo:` line says whether sudo actually reads it.
- **DOES NOT READ IT** — the file is inert: its name is skipped or the include
  directory is insecure. It grants nothing, whatever `visudo -cf` says about
  it alone.
- **foreign** — the path holds something this command did not generate (a
  hand-edited grant, another tool's file). **symlink / not-regular** — not a
  regular file. Both are reported and left alone.
- **unreadable / unknown** — the file exists but cannot be read, or `sudo`
  needs a password to look: say so. `unknown` is the honest answer for a
  cold session on a machine with no passwordless rule yet; never present it
  as "nothing installed".
- **policy** — `verified` for a scope means that scope is passwordless in
  effect *now*; `broader` means the scoped commands work but an all-powerful
  `NOPASSWD: ALL` is also in effect; `passwd`, `denied`, `none`,
  `overridden` and `ambiguous` each print the rule responsible.

A `file:` line of `owned-*` with `DOES NOT READ IT` is the defect this
command exists to fix: a grant that looks installed and is not. Point the
operator at the install preview in step 4.

### 4. Preview the exact changes (install or remove)

Run the read-only helpers and this fence together. Set `MODE=remove` for
`--remove` and `SCOPE=scoped` for `--scoped`. Report both paths and the
specific changes listed. If inspection is unknown or unreadable, offer to run
the same preview with `INSPECT=authenticated` so the operator can authenticate
for inspection. Ask for confirmation of the actual changes only after that
preview succeeds. Status always uses the noninteractive reads in step 3.

```bash
# repo-sudo preview — run with the helpers, before confirmation
MODE="${MODE:-install}"
SCOPE="${SCOPE:-all}"
case "$MODE" in install|remove) ;; *) echo "MODE must be install or remove" >&2; exit 1 ;; esac
case "$SCOPE" in all|scoped) ;; *) echo "SCOPE must be all or scoped" >&2; exit 1 ;; esac
if [ "${INSPECT:-}" = authenticated ]; then SUDO=(sudo); fi
repo_sudo_resolve && repo_sudo_name_fits "${DROPIN##*/}" || exit 1
CANON="$(repo_sudo_classify canonical)"
LEGACY="$(repo_sudo_classify legacy)"
printf 'canonical: %s (%s)\nlegacy:    %s (%s)\n' "$DROPIN" "$CANON" "$LEGACY_DROPIN" "$LEGACY"
case "$CANON:$LEGACY" in
    *unknown*|*unreadable*) echo "refusing to plan changes without a readable inspection" >&2; exit 1 ;;
esac

if [ "$MODE" = install ]; then
    case "$CANON" in
        owned-*|absent) ;;
        *) echo "refusing to write: $DROPIN is $CANON" >&2; exit 1 ;;
    esac
    KEEP=""
    case "$CANON:$LEGACY" in
        "owned-$SCOPE:owned-"*) ;;
        "owned-$SCOPE:"*) KEEP="$DROPIN" ;;
        "absent:owned-$SCOPE") KEEP="$LEGACY_DROPIN" ;;
    esac
    if [ -n "$KEEP" ]; then
        repo_sudo_chain "$KEEP"
        repo_sudo_effect "$SCOPE"
        if [ "$REPO_CHAIN:$REPO_EFFECT" = included:verified ]; then
            printf 'already configured (%s) at %s\n' "$SCOPE" "$KEEP"
            exit 0
        fi
    fi
    if [ "$CANON" = "owned-$SCOPE" ]; then
        printf 'keep and verify %s\n' "$DROPIN"
    else
        printf 'write %s with these contents:\n' "$DROPIN"
        repo_sudo_body canonical "$SCOPE"
    fi
elif [ "${CANON#owned-}" = "$CANON" ] && [ "${LEGACY#owned-}" = "$LEGACY" ]; then
    echo "nothing managed by /repo:sudo to remove"
    exit 0
fi

for kind in canonical legacy; do
    if [ "$kind" = canonical ]; then
        [ "$MODE" = remove ] || continue
        state="$CANON"
    else
        state="$LEGACY"
    fi
    case "$state" in
        owned-*)
            printf 'remove %s with these contents:\n' "$(repo_sudo_path "$kind")"
            repo_sudo_body "$kind" "${state#owned-}" ;;
    esac
done
printf 'Confirmation token: %s:%s:%s:%s:%s\n' "$MODE" "$LOGIN_HEX" "$SCOPE" "$CANON" "$LEGACY"
```

### 5. Confirm the preview

Show the exact contents and paths from the preview and get an explicit **yes**
for the writes and deletions. The token binds the login, scope and both file
states to that preview. Keep it from the confirmed preview. If a file changes
or becomes unreadable before application, get a fresh preview and confirmation.
A same-scope grant at either path is a no-op when it is included and effective
and there is no legacy cleanup to confirm.

### 6. Confirm, then write / validate / verify / roll back

Send **one Bash call** containing this fence first, then step 1's helpers,
then a call to `repo_sudo_apply` with `MODE`, `SCOPE` and `CONFIRMED` set
from the confirmed preview. The complete
transaction runs in one root Bash process authorized by sudo before making
any policy changes. A scoped replacement or removal can revoke the grant
that authorized the process. The process still has authority to validate and
restore the files. If sudo denies the root Bash process, the transaction
cannot start. The effect check lists the original user's rules from that
process, and never executes a service command.

The transaction compares file states under a lock, copies and checks each
owned file it will touch, and stages the `0440` candidate in a private
`mktemp` directory on the same filesystem. It validates the candidate with
`visudo -cf` before renaming it into place. It checks that `visudo -c` lists
the canonical file before retiring any confirmed legacy file, then checks
the chain and the requested policy. Any failed check or confirmed deletion
exits nonzero and restores the prior files. Removal also re-validates and
reports the policy that remains.

> **Guard note.** The transaction's `rm -f "$path"` handles confirmed removal,
> legacy retirement, rollback of a new drop-in and staging cleanup.
> The repo-scoped rm guard (default `guards.rmScope=repo`) blocks an unresolved target
> (`rm-scope-unresolved-var`) even without managed worktrees. A literal
> per-user sudoers path is outside the repo and is denied by
> `rm-scope-outside-repo`. With a managed worktree, write confinement also
> rejects unresolved writes (`worktree-write-confinement-unresolved-var`),
> including the `mktemp` staging path and
> per-user destination. The gate blocks the whole Bash call before the
> first write. Keep the helpers and the complete transaction in that call.
> The guard contract is exercised in
> `commands/repo/tests/test-sudo-rm-guard-contract.sh`.
>
> On denial, stop and hand the confirmed transaction to the operator in a
> plain host shell outside these guards. If a rollback fails within the
> transaction, the output names the affected path and any saved copies.
> The operator should restore the reported backup or remove the newly
> created file by its literal path, then validate with `sudo visudo -c` in
> the host session. Keep the staging path unpredictable. A predictable
> file in a writable directory could be swapped between validation and
> installation.

```bash
# repo-sudo transaction — run with the helpers and the confirmed preview token
delete_file() {
    local path="${1}"
    rm -f "$path"
}

backup_file() {
    local kind="${1}" state="${2}" path
    path="$(repo_sudo_path "$kind")"
    case "$state" in owned-*) ;; *) return 0 ;; esac
    if cp -p "$path" "$STAGE/$kind" &&
        cmp -s "$STAGE/$kind" <(repo_sudo_body "$kind" "${state#owned-}"); then
        return 0
    fi
    printf 'could not back up %s; policy unchanged\n' "$path" >&2
    return 1
}

restore_file() {
    local path="${1}" backup="${2}"
    if [ -f "$backup" ]; then mv -f "$backup" "$path"
    else delete_file "$path"
    fi
}

rollback() {
    local bad=""
    if [ "$CHANGED_LEGACY" = yes ]; then
        restore_file "$LEGACY_DROPIN" "$STAGE/legacy" || bad="$LEGACY_DROPIN"
    fi
    if [ "$CHANGED_CANON" = yes ]; then
        restore_file "$DROPIN" "$STAGE/canonical" || bad="$bad $DROPIN"
    fi
    CHANGED_LEGACY=no
    CHANGED_CANON=no
    if ! LC_ALL=C visudo -c; then bad="$bad (sudoers chain)"; fi
    if [ -n "$bad" ]; then
        PRESERVE_STAGE=yes
        printf 'ROLLBACK FAILED (%s):%s; inspect saved files in %s\n' "${1}" "$bad" "$STAGE" >&2
    else
        printf 'verification failed (%s) — previous policy restored\n' "${1}" >&2
    fi
    return 1
}

cleanup() {
    if [ "$PRESERVE_STAGE" = yes ]; then return; fi
    if [ -n "$STAGE" ]; then
        delete_file "$STAGE/candidate"
        delete_file "$STAGE/canonical"
        delete_file "$STAGE/legacy"
        rmdir "$STAGE"
    fi
    rmdir "$LOCK"
}

transaction() {
    local CANON LEGACY
    local LOCK="$REPO_SUDO_DIR/.repo-sudo.lock" STAGE="" PRESERVE_STAGE=no
    local CHANGED_CANON=no CHANGED_LEGACY=no RETIRED MESSAGE
    umask 077
    if ! mkdir "$LOCK"; then
        echo "cannot acquire sudoers transaction lock: $LOCK" >&2
        return 1
    fi
    # Keep the locals in scope for the EXIT and signal traps.
    trap 'cleanup' EXIT
    trap 'if [ "$CHANGED_CANON:$CHANGED_LEGACY" != no:no ]; then rollback "interrupted"; fi; exit 1' HUP INT TERM
    CANON="$(repo_sudo_classify canonical)"
    LEGACY="$(repo_sudo_classify legacy)"
    if [ "$CONFIRMED" != "$MODE:$LOGIN_HEX:$SCOPE:$CANON:$LEGACY" ]; then
        echo "the confirmed preview no longer matches; inspect and confirm again" >&2
        exit 1
    fi
    case "$CANON:$LEGACY" in
        *unknown*|*unreadable*) echo "refusing to write without readable inspection" >&2; exit 1 ;;
    esac
    if [ "$MODE" = install ]; then
        case "$CANON" in
            owned-*|absent) ;;
            *) echo "refusing to write: $DROPIN is $CANON" >&2; exit 1 ;;
        esac
    elif [ "${CANON#owned-}" = "$CANON" ] && [ "${LEGACY#owned-}" = "$LEGACY" ]; then
        echo "nothing managed by /repo:sudo to remove"
        exit 0
    fi

    STAGE="$(mktemp -d "$LOCK/txn.XXXXXXXX")" || exit 1
    backup_file canonical "$CANON" && backup_file legacy "$LEGACY" || exit 1

    if [ "$MODE" = install ]; then
        if [ "$CANON" != "owned-$SCOPE" ]; then
            if ! repo_sudo_body canonical "$SCOPE" > "$STAGE/candidate" ||
                ! chmod 440 "$STAGE/candidate" || ! LC_ALL=C visudo -cf "$STAGE/candidate"; then
                echo "candidate sudoers failed validation — nothing installed" >&2
                exit 1
            fi
            CHANGED_CANON=yes
            mv -f "$STAGE/candidate" "$DROPIN" || { rollback "could not write $DROPIN"; exit 1; }
        fi
        repo_sudo_chain "$DROPIN"
        if [ "$REPO_CHAIN" != included ]; then
            rollback "sudo does not read $DROPIN: $REPO_CHAIN; $REPO_CHAIN_DETAIL"
            exit 1
        fi
    elif [ -f "$STAGE/canonical" ]; then
        CHANGED_CANON=yes
        delete_file "$DROPIN" || { rollback "could not remove $DROPIN"; exit 1; }
    fi

    if [ -f "$STAGE/legacy" ]; then
        CHANGED_LEGACY=yes
        delete_file "$LEGACY_DROPIN" || { rollback "could not remove $LEGACY_DROPIN"; exit 1; }
    elif [ "$LEGACY" != absent ]; then
        printf 'left in place (%s): %s\n' "$LEGACY" "$LEGACY_DROPIN"
    fi

    if [ "$MODE" = remove ]; then
        LC_ALL=C visudo -c || { rollback "the sudoers chain failed after removal"; exit 1; }
        CHANGED_CANON=no CHANGED_LEGACY=no
        [ ! -f "$STAGE/canonical" ] || printf 'removed: %s\n' "$DROPIN"
        [ ! -f "$STAGE/legacy" ] || printf 'removed: %s\n' "$LEGACY_DROPIN"
        echo "passwordless policy that remains, read from the policy listing:"
        repo_sudo_effect_report all
        repo_sudo_effect_report scoped
        exit 0
    fi

    repo_sudo_chain "$DROPIN"
    if [ "$REPO_CHAIN" != included ]; then
        rollback "the chain no longer lists $DROPIN: $REPO_CHAIN; $REPO_CHAIN_DETAIL"
        exit 1
    fi
    repo_sudo_effect "$SCOPE"
    if [ "$REPO_EFFECT" != verified ]; then
        rollback "passwordless $SCOPE is not in effect: $REPO_EFFECT ($REPO_EFFECT_DETAIL)"
        exit 1
    fi

    if [ "$CHANGED_CANON" = yes ]; then
        MESSAGE=installed
    else
        MESSAGE='already installed and verified'
    fi
    RETIRED="$CHANGED_LEGACY"
    CHANGED_CANON=no CHANGED_LEGACY=no
    printf '%s: %s (%s)\n' "$MESSAGE" "$DROPIN" "$SCOPE"
    [ "$RETIRED" = no ] || printf 'retired the legacy file %s\n' "$LEGACY_DROPIN"
    exit 0
}

repo_sudo_apply() {
    MODE="${MODE:-install}"
    SCOPE="${SCOPE:-all}"
    case "$MODE" in install|remove) ;; *) echo "MODE must be install or remove" >&2; exit 1 ;; esac
    case "$SCOPE" in all|scoped) ;; *) echo "SCOPE must be all or scoped" >&2; exit 1 ;; esac
    [ -n "${CONFIRMED:-}" ] || { echo "a confirmed preview token is required" >&2; exit 1; }
    repo_sudo_resolve && repo_sudo_name_fits "${DROPIN##*/}" || exit 1

    sudo -- /bin/bash -p -c "$(repo_sudo_definitions)
$(declare -p MODE SCOPE CONFIRMED)
$(declare -f delete_file backup_file restore_file rollback cleanup transaction)
REPO_SUDO_TRANSACTION=yes
transaction"
}
```

### 7. Verify and report

For an install, report
the path written, the scope (ALL vs. the scoped list, with the exact command
list for the scoped case), that `visudo -c` lists the file and that the
policy listing verifies the scope, and the removal command
(`/repo:sudo --remove`) for undoing it later. To show the operator the
resulting policy, run step 1's fence with `repo_sudo_effect_report all` and
`repo_sudo_effect_report scoped` (read-only).

If the fence exited non-zero, report its message verbatim — it says which
check failed and whether the rollback completed. Never report an install as
done on the strength of a written file alone.

## Safety Rules

1. **Always confirm before writing** — show the exact file contents (header +
   owner marker + grant line) and the target path, and act only on an
   explicit yes. There is no silent/auto-apply mode; confirmation is the only
   mode.
2. **Validate the candidate before it goes live, then verify and roll back on
   failure** — stage at `0440` in a private `mktemp` directory. Check with
   `visudo -cf` before publication, then verify inclusion and the original
   user's policy. Back up any owned file the transaction will touch.
3. **Idempotent** — re-running with the same scope detects an existing,
   verified drop-in (at either path) and no-ops; a scope *change*, a repair of
   an inert legacy file, or a legacy cleanup each prompts to confirm.
4. **Only ever touch this command's own drop-ins** — the canonical
   `/etc/sudoers.d/repo-sudo-<hex-login>` and the legacy
   `/etc/sudoers.d/<user>-nopasswd`, each only when its content matches what
   this command generates (header, owner marker, single grant) — never other
   files in `/etc/sudoers.d/`, never a symlink, never a file that cannot be
   read.
5. **Never claim a grant from its file alone** — a written file proves nothing
   until `visudo -c` lists it and the policy listing shows the scope in
   effect. `sudo -n true` is not proof: it passes on a cached password. Status
   and removal never claim that a password prompt is back — other policy may
   still grant passwordless sudo.
6. **The destructive-command guard still applies** — passwordless sudo removes
   the password gate, not the guard's `ask`/`block` gates on risky commands.
7. **Prefer the smallest grant that unblocks the work** — offer `--scoped`
   (launchctl / pkill / spctl / renice) when blanket `ALL` root isn't needed.
   Never run those commands as a probe: the policy listing is the check.
8. **Run it from a host session, and never weaken step 6 to satisfy a guard**
   — this is machine-global setup, so it belongs outside a Loom-managed repo
   session, where the operator can run the complete transaction. If that denial happens, hand the step
   to the operator; do not hardcode a predictable temp path, switch tools, or
   disable the guard to get the write through (see the guard note in step 6).
