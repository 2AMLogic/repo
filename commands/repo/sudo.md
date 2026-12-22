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

1. **Candidate syntax** — `sudo visudo -cf "$TMP"` validates the file in
   isolation *before* it is copied into `/etc/sudoers.d/`. A malformed drop-in
   never becomes live policy.
2. **Inclusion** — after the copy, `sudo visudo -c` must **list the new file**.
   Its exit status alone proves nothing: it is 0 with the file ignored (the
   dotted-name case, an insecure include directory) and 0 with a syntax error
   in a file sudo skips. Only the file's own line in the output shows that
   sudo read it.
3. **Effect** — `sudo -n -l` lists the user's policy, and the grant must be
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
  count, and the tags are sticky within one entry (`NOPASSWD: /bin/launchctl,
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

The verdicts are `verified`, `broader`, `passwd` (a matching rule wants a
password), `denied`, `none` (no rule matches), `overridden`, `ambiguous` and
`unknown`. `sudo -n -ll` prints the same policy in a longer human-readable
form (`Options: !authenticate` is `NOPASSWD`) when you want to read it
yourself.

A cached credential changes nothing here: the listing's tags describe the
policy, not the session, so warm credentials cannot turn a `PASSWD` rule into a
positive result — at most they let a listing be printed at all. It is
deliberately not `sudo -k -n -l`: `-k` throws away the operator's cached
credential, which is exactly what the rollback in step 6 relies on when the new
grant is narrower than the one it replaces, and the verdict never depended on
that cache — only the listing's availability does. The one place this command
still uses `sudo -k -n true` is a final cold probe of an **ALL** grant in step
6 — after inclusion and effect are already proven, and after the point where a
rollback would need the cached credential.

## Steps

### 1. Helpers (read-only)

Every step below is built on these functions. **Define them in every Bash call
that uses them** — paste this fence together with the step's own fence into one
call. They never write and never prompt: each one reaches root through `$SUDO`,
which is `sudo -n` unless a confirmed write flow sets it to plain `sudo`.

```bash
# repo-sudo helpers (read-only) — define them in every Bash call that uses them
SUDO="sudo -n"
REPO_SUDO_HEADER='# Installed by /repo:sudo (2AMLogic/repo) — see .claude/commands/repo/sudo.md'
REPO_SUDO_DIR=/etc/sudoers.d
REPO_SUDO_SCOPED='/bin/launchctl, /usr/bin/pkill, /usr/sbin/spctl, /usr/bin/renice'
# Reads `sudo -l` output and prints "<verdict> <detail>" for -v scope.
# Listing order is policy order and the LAST matching entry decides, exactly
# as sudo evaluates a command, so an entry is judged by what comes after it.
REPO_SUDO_AWK='
function rootrunas(spec,    n, a, i, u) {
    n = split(spec, a, / *: */)            # user part, optional " : group"
    n = split(a[1], u, / *, */)            # comma-separated user list
    for (i = 1; i <= n; i++)
        if (u[i] == "ALL" || u[i] == "root" || u[i] == "#0") return 1
    return 0
}
function classify(word) {
    if (word == "ALL") return "A"
    # anything but a plain path (a glob, arguments, quotes, a digest, braces)
    # may or may not match a command: treat it as unclassifiable
    if (word == "" || word ~ /[^A-Za-z0-9_\/.+-]/) return "U"
    return "P"
}
function flush(    runas, rest) {
    if (cur == "") return
    nentries++
    sub(/^[[:space:]]+/, "", cur)
    tag = "passwd"                         # tags stick to the rest of one entry only
    if (match(cur, /^\([^)]*\)[[:space:]]/) && rootrunas(substr(cur, 2, RLENGTH - 3)))
        consume(substr(cur, RLENGTH + 1))
    cur = ""
}
function consume(rest,    n, p, i, j, neg) {
    n = split(rest, p, /,/)
    for (i = 1; i <= n; i++) {
        sub(/^[[:space:]]+/, "", p[i]); sub(/[[:space:]]+$/, "", p[i])
        while (match(p[i], /^[A-Z][A-Z_]*:[[:space:]]/)) {    # NOPASSWD: / PASSWD: / NOEXEC: ...
            kw = substr(p[i], 1, RLENGTH - 1); sub(/: *$/, "", kw)
            if (kw == "NOPASSWD") tag = "nopasswd"
            else if (kw == "PASSWD") tag = "passwd"
            p[i] = substr(p[i], RLENGTH + 1)
        }
        neg = (p[i] ~ /^!/)
        sub(/^!/, "", p[i])
        cls = classify(p[i])
        if (cls == "A") {                                      # covers every command
            for (j = 0; j <= nprobe; j++) { last[j] = (neg ? "deny" : tag); risk[j] = 0 }
            narrow = ""; genline = cur
        } else if (cls == "P") {                               # one exact command
            if (neg || tag == "passwd") if (last[0] == "nopasswd" && narrow == "") narrow = cur
            for (j = 1; j <= nprobe; j++) if (probe[j] == p[i]) { last[j] = (neg ? "deny" : tag); risk[j] = 0 }
        } else {                                               # may or may not match
            if (neg || tag == "passwd") for (j = 0; j <= nprobe; j++)
                if (last[j] == "nopasswd") { risk[j] = 1; riskline[j] = cur }
        }
    }
}
function outcome(j) {
    if (last[j] == "") return "none"
    if (last[j] == "deny") return "denied"
    if (last[j] == "nopasswd") return (risk[j] ? "ambiguous" : "passwordless")
    return "passwd"
}
BEGIN { nprobe = (scope == "scoped") ? split(allow, probe, /, /) : 0 }
/^[[:space:]]*\(/ { flush(); cur = $(0); next }   # a new entry: "(runas) tags: commands"
/^[[:space:]]*$/  { flush(); next }               # a blank line ends the entry list
cur != ""         { cur = cur " " $(0) }          # sudo word-wraps long entries
END {
    flush()
    if (nentries == 0) { print "unknown no entry lines recognised"; exit }
    r0 = outcome(0)
    if (scope == "all") {
        if (r0 == "none") print "none"
        else if (r0 != "passwordless") print r0 " " genline
        else if (narrow != "") print "overridden " narrow
        else print "verified " genline
        exit
    }
    for (i = 1; i <= nprobe; i++) {
        r = outcome(i)
        if (r == "passwordless") continue
        if (r == "ambiguous") print r " " riskline[i]
        else print r " " probe[i]
        exit
    }
    if (r0 == "passwordless") print "broader " genline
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
repo_sudo_classify() {
    local path body
    path="$(repo_sudo_path "${1}")"
    if ! $SUDO true 2>/dev/null; then echo unknown; return 0; fi
    if $SUDO test -L "$path" 2>/dev/null; then echo symlink; return 0; fi
    if ! $SUDO test -e "$path" 2>/dev/null; then echo absent; return 0; fi
    if ! $SUDO test -f "$path" 2>/dev/null; then echo not-regular; return 0; fi
    body="$($SUDO cat "$path" 2>/dev/null)" || { echo unreadable; return 0; }
    [ -n "$body" ] || { echo unreadable; return 0; }
    case "$body" in
        "$(repo_sudo_body "${1}" all)")    echo owned-all ;;
        "$(repo_sudo_body "${1}" scoped)") echo owned-scoped ;;
        *)                                 echo foreign ;;
    esac
}

# repo_sudo_chain <path> sets REPO_CHAIN to included | ignored | invalid |
# unknown and REPO_CHAIN_DETAIL to visudo's own words for that file. Exit
# status alone is not consulted: an ignored file leaves `visudo -c` exiting 0.
REPO_CHAIN=""; REPO_CHAIN_DETAIL=""
repo_sudo_chain() {
    local out rc mine
    REPO_CHAIN_DETAIL=""
    out="$($SUDO visudo -c 2>&1)"; rc=$?
    if [ "$rc" -ne 0 ] && printf '%s\n' "$out" | grep -q '^sudo:'; then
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
    listing="$(sudo -n -l 2>&1)"; rc=$?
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
        $SUDO cat "$path" 2>/dev/null | sed 's/^/             /'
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
writes, never prompts (every `sudo` is `sudo -n`), does not touch cached
credentials, and leaves the files' mtimes alone.

```bash
# repo-sudo status — needs the helpers in this call. Writes nothing, prompts for nothing.
repo_sudo_resolve || { echo "cannot resolve the login name" >&2; exit 1; }
repo_sudo_state_report canonical
repo_sudo_state_report legacy
echo "policy:   what a passwordless sudo may do right now, read from the policy listing (sudo -n -l)"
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
operator at step 5's repair.

### 4. `--remove` — delete this command's drop-in files (confirm first)

Only ever remove **this command's own** files — the paths whose state is
`owned-all` or `owned-scoped` — never other files in `/etc/sudoers.d/`.

> **Guard note**: `sudo rm -f "$path"` below is denied inside a
> Loom-managed repo session under default `guards.rmScope=repo` — see the
> consolidated guard note in [step 6](#6-confirm-then-write--validate--verify--roll-back)
> for the full explanation and the manual remedy.

1. Show what would go. Run step 1's fence with this one and report the
   output; if nothing is `owned-*`, say so and stop (idempotent — nothing
   to remove). If a path is `unknown`, the session cannot read it without a
   prompt: say so rather than calling it absent.

   ```bash
   # repo-sudo remove (1/2) — show what would be deleted. Needs the helpers in this call. Read-only.
   repo_sudo_resolve || { echo "cannot resolve the login name" >&2; exit 1; }
   repo_sudo_state_report canonical show
   repo_sudo_state_report legacy show
   ```

2. List each owned file with its contents and get an explicit **yes**.
3. Delete exactly those files, re-validate, and report what policy remains —
   all in one call, with step 1's fence in front. It authenticates once up
   front (`sudo -v`) so the re-validation still runs after the only
   passwordless grant is gone. It classifies again before deleting: a file
   that is no longer verifiably ours is left in place.

   ```bash
   # repo-sudo remove (2/2) — delete the owned files confirmed above. Needs the helpers in this call.
   SUDO="sudo"
   repo_sudo_resolve || { echo "cannot resolve the login name" >&2; exit 1; }
   sudo -v || { echo "sudo could not authenticate — nothing was removed" >&2; exit 1; }
   REMOVED=""
   for kind in canonical legacy; do
       path="$(repo_sudo_path "$kind")"
       state="$(repo_sudo_classify "$kind")"
       if [ "$state" = owned-all ] || [ "$state" = owned-scoped ]; then
           sudo rm -f "$path" && REMOVED="${REMOVED} $path"
       elif [ "$state" != absent ]; then
           echo "left in place ($state): $path" >&2
       fi
   done
   if [ -z "$REMOVED" ]; then
       echo "nothing managed by /repo:sudo to remove"
       exit 0
   fi
   echo "removed:$REMOVED"
   if ! sudo visudo -c; then
       echo "the sudoers chain no longer validates — run sudo visudo -c yourself now" >&2
       exit 1
   fi
   echo "passwordless policy that remains, read from the policy listing:"
   repo_sudo_effect_report all
   repo_sudo_effect_report scoped
   ```

4. Report the outcome from the lines that follow. Do **not** claim that `sudo`
   now prompts for a password: other policy — an admin group rule, another
   drop-in — may still grant passwordless sudo, and the listing says exactly
   what does.

### 5. Idempotency check (install modes)

Before writing anything, compare the state from step 2 (with `SUDO="sudo -n"`,
step 1's helpers) against the **requested** scope. "Verified" below means the
file is `owned-<scope>` **and** listed by `visudo -c` **and** `repo_sudo_effect`
leaves `REPO_EFFECT` set to `verified`.

| Canonical file | Legacy file | What this is | What to do |
|---|---|---|---|
| owned, same scope, verified | absent or not ours | already configured | **No-op.** Report "already configured (`<scope>`) at `<path>`" and stop — no prompt, no write. |
| absent | owned, same scope, verified | already configured at the legacy path | **No-op** — the legacy grant is still read by sudo (a dot-free login). Say where it lives. |
| absent | owned, but **not** read by sudo | an inert legacy file | Offer the repair (below). |
| owned, other scope | any | a real change of the grant | Say so explicitly ("currently `ALL`; you asked for `scoped`") and confirm in step 6. |
| absent | owned, other scope | a change from a legacy grant | Confirm in step 6; it installs the canonical file and retires the legacy one. |
| owned | owned | both paths exist | Report both. Removing the legacy file needs its own confirmation; step 6 does it. |
| absent | absent or not ours | fresh install | Step 6. It never touches the legacy path unless that file is owned. |
| foreign, symlink, not-regular, unreadable | — | not ours at the canonical path | **Stop.** `/repo:sudo` never replaces a file it cannot verify as its own. |
| unknown | — | cannot inspect without a prompt | Say so. Step 6 authenticates first and checks again. |

The **repair** — an owned legacy file that sudo does not read (the dotted
login), or one being changed — needs an explicit confirmation: show the
contents that will be written to the canonical path, say that the legacy file
will be removed once the replacement is verified, and get a **yes**. A failed
repair leaves the previous policy untouched (step 6 rolls back).

### 6. Confirm, then write / validate / verify / roll back

Always show the **exact file contents** — `repo_sudo_body canonical <scope>`
prints them — name the target path, state whether a legacy file will be
retired, and get an explicit **yes** before touching anything, even without
`--ask`. Never write silently.

The candidate file is always built at `0440` in an `mktemp` file and
syntax-checked **in isolation** with `sudo visudo -cf "$TMP"` *before* it is
copied into `/etc/sudoers.d/` — only a syntactically valid file ever goes
live. There is no separate "enable" step for a sudoers.d file: the
`@includedir` / `#includedir` directive picks it up on the very next `sudo`
parse, so a broken file that reaches the directory is *already* live policy —
and because sudo fails closed on a syntax error, the rollback `sudo rm` could
be denied by the very file it is trying to remove. Validating `$TMP` first
makes that failure mode impossible. What the isolated check cannot see —
whether sudo *reads* the file once it lands, and whether the grant is actually
in effect — is what the two checks after the copy are for:

1. **Inclusion.** `repo_sudo_chain "$DROPIN"` must leave `REPO_CHAIN` set to
   `included`.
2. **Legacy retire.** Only now, with the replacement verified as parsed, is an
   owned legacy file removed; the chain is checked again.
3. **Effect.** `repo_sudo_effect "$SCOPE"` must leave `REPO_EFFECT` set to
   `verified` (plus a cold `sudo -k -n true` for ALL).

Any other result runs `rollback`: the content this call replaced or removed is
put back, a file this call created is deleted, and the chain is re-validated
— then the fence exits non-zero.

> **Guard note — these two writes, and all five `rm` calls in this file, are
> denied inside a Loom-managed repo session, by design.**
>
> **The two writes below.** The worktree-write-confinement guard
> (`hooks/repo/guard-destructive.sh`, tag
> `worktree-write-confinement-unresolved-var`) fails **closed** on any Bash
> write whose target is an unexpanded shell variable, because it cannot tell
> where the write will land. Both writes below are exactly that shape:
>
> - `repo_sudo_body canonical "$SCOPE" > "$TMP"` — `$TMP` holds `$(mktemp)`, a
>   command substitution the guard's same-command variable resolution can
>   never substitute (it only resolves a *literal* assigned value, and only
>   for an **unquoted** `$NAME` token — a double-quoted `"$VAR"` target is
>   left unresolved even when its value is a plain literal).
> - `sudo cp "$TMP" "$DROPIN"` — `$DROPIN` is per-user by construction
>   (`/etc/sudoers.d/repo-sudo-$(id -un | od -An -v -tx1)`), so it cannot be
>   spelled literally in this file at all.
>
> The write deny is keyed to whether **any** managed worktree exists in the
> repository, not to whether the current session is inside one, so it fires
> from the main checkout too. With zero managed worktrees the write guard
> fails open and these two writes run unchanged.
>
> **All five `rm` calls in this file** — step 4's (`--remove`)
> `sudo rm -f "$path"` (uninstall), this step's first `rm -f "$TMP"`
> (candidate-validation-failure cleanup) and second `rm -f "$TMP"`
> (post-install cleanup), this step's `sudo rm -f "$LEGACY_DROPIN"`
> (legacy retire) and this step's `sudo rm -f "$DROPIN"`
> (post-install rollback). A separate guard, the repo-scoped `rm`
> guard (same `hooks/repo/guard-destructive.sh`, tag
> `rm-scope-unresolved-var`), fails **closed** on all five for the same
> underlying reason as the write guard above: `$DROPIN`, `$LEGACY_DROPIN`,
> `$path` and `$TMP` are each the **entire** rm target with no literal path
> preceding them, so the guard cannot tell where the delete resolves and
> refuses to guess.
>
> **This guard's trigger is broader than the write guard's, and the
> zero-managed-worktree escape hatch above does NOT apply to it.** Unlike
> write confinement, `rm_scope_repo_enabled()` checks **config only**
> (`guards.rmScope` / `LOOM_RM_SCOPE` / `REPO_RM_SCOPE`) and **defaults to
> `repo`** — there is no "only when a managed worktree exists in this repo"
> condition. So running `/repo:sudo` exactly as recommended at the top of
> this file — from a host session outside any Loom-managed checkout — avoids
> the write denials above but does **not** avoid these `rm` denials.
>
> Narrowing the rule so `$DROPIN` resolves doesn't help either: fully
> resolved, `$DROPIN` is `/etc/sudoers.d/repo-sudo-<hex-login>`, which is
> outside the repo under *any* resolution and would still be denied — just by
> the ordinary out-of-repo `rm-scope-outside-repo` rule instead. Recovering the
> variable only changes which rule fires, not the outcome. (Making it
> succeed would require an `/etc/sudoers.d` allowlist entry, which is just a
> narrower version of exempting this one command — the shape the guard
> exists to prevent.)
>
> **What this means per call site, and the manual remedy for each:**
>
> - **Uninstall (`--remove`, step 4)**: denied under default
>   `guards.rmScope=repo`, so `--remove` cannot complete automatically.
>   Manual remedy: from a host session (or any shell outside this guard) run
>   `sudo rm -f /etc/sudoers.d/repo-sudo-<hex-login>`, then `sudo visudo -c` to
>   confirm the removal didn't break anything. Remove a legacy
>   `/etc/sudoers.d/<user>-nopasswd` file the same way, by its literal name.
> - **This step's validation-failure cleanup and post-install cleanup** (both
>   `rm -f "$TMP"` — the first immediately after the `visudo -cf` candidate
>   check, the second immediately after the `sudo cp` into
>   `/etc/sudoers.d/`): denied the same way, but low-stakes — `$TMP` is a
>   `mktemp`-created scratch file in the OS temp directory that the OS
>   reclaims eventually regardless. A denial here leaves harmless clutter,
>   not a functional problem.
> - **This step's rollback — the serious case.** The fence verifies in the
>   same call that writes: inclusion right after the copy, the chain again
>   after retiring a legacy file, then the effect. When one of those checks
>   fails, `sudo rm -f "$DROPIN"` (or the `sudo tee` that puts replaced
>   content back) undoes the change. **Send the whole fence as ONE Bash
>   call.** A guard deny then blocks that call *before* the `sudo cp`, so
>   nothing is installed and there is nothing to strand. Stranding needs the
>   `cp` to have landed in an **earlier, separate** call — and if the guard
>   denies this rollback, **the drop-in stays
>   installed** — and it stays installed *silently*, because the deny blocks
>   the whole Bash call: nothing in the verification tail runs, not the
>   re-check, not the `rm`, and not the fence's own `exit 1`.
>   The operator sees the guard's denial, never this step's "verification
>   failed" message, while the grant stays live. This is
>   **exercised, not inferred**: section 8 of
>   `commands/repo/tests/test-sudo-rm-guard-contract.sh` drives this exact
>   tail through the real hook against a stand-in drop-in and asserts the
>   file survives the denial — with the identical tail under
>   `guards.rmScope=off` removing it as the control. The triggers themselves
>   are reproduced too, none of them by breaking sudo:
>   `commands/repo/tests/test-sudo-policy-verification.sh` feeds the tail a
>   chain that does not list the file and a listing in which a later rule
>   takes the grant back.
>   Manual remedy: run `sudo visudo -c` yourself to see the failure, then
>   `sudo rm -f /etc/sudoers.d/repo-sudo-<hex-login>` by hand to remove the
>   stranded file, then re-run `sudo visudo -c` to confirm it now passes
>   clean.
>
> **Do not "fix" the write side by hardcoding a predictable temp path.**
> `mktemp`'s atomic `O_EXCL` creation is load-bearing here: the candidate is
> `chmod 440`'d and then `sudo cp`'d into `/etc/sudoers.d/` **as root**. A
> guessable name in a world-writable `/tmp` lets an attacker pre-create (and
> therefore own) the path, redirect it through a symlink, or swap its
> contents between `visudo -cf` and the `cp` — turning a guard-friendliness
> tweak into a root-policy TOCTOU hole. A guard denial is strictly the safer
> failure, and the same reasoning applies to the `rm` side: an unresolvable
> delete target fails closed rather than guessing.
>
> **What to do when any of the above is denied**: stop and run the step from
> a host session — a plain shell/SSH login, or any Claude session outside a
> Loom-managed checkout — where these guards are not installed, or have the
> operator run it by hand using the manual remedy above. Never route around
> it by switching tools, weakening the temp path, or disabling
> `guards.worktreeIsolation` / `guards.rmScope` (or their `REPO_*`/`LOOM_*`
> env equivalents) to push the write or delete through; those escape hatches
> are the operator's call, not the agent's.
>
> **Inside a Loom-managed checkout even the read-only fences are denied** —
> `--status` and the helper definitions included: once a managed worktree
> exists the write guard cannot finish classifying a command with this many
> redirections and fails closed on it too. That is one more reason to run
> every step, `--status` included, from a host session.

Send step 1's fence and this one together, as **one** Bash call. `SCOPE`
selects the grant (`scoped` for `--scoped`); the fence derives everything
else from the current state and refuses anything it was not confirmed for.

```bash
# repo-sudo install — SCOPE is "all" (default) or "scoped". Needs the helpers in this call.
# ONE Bash call: a guard deny then lands before anything is written.
SUDO="sudo"
SCOPE="${SCOPE:-all}"
case "$SCOPE" in all|scoped) ;; *) echo "SCOPE must be all or scoped, not \"$SCOPE\"" >&2; exit 1 ;; esac
repo_sudo_resolve || { echo "cannot resolve the login name" >&2; exit 1; }
repo_sudo_name_fits "${DROPIN##*/}" || { echo "login name too long for $REPO_SUDO_DIR" >&2; exit 1; }
# Authenticate once, up front: the cached credential is what lets the
# rollback run when the new grant is narrower than the one it replaces.
sudo -v || { echo "sudo could not authenticate — nothing was changed" >&2; exit 1; }
CANON="$(repo_sudo_classify canonical)"
LEGACY="$(repo_sudo_classify legacy)"
case "$CANON" in
    owned-all|owned-scoped|absent) ;;
    *) echo "refusing to write: $DROPIN is $CANON, not a file /repo:sudo can verify as its own" >&2
       exit 1 ;;
esac

# Rollback puts the previous policy back exactly: what this call replaced or
# removed is held in PREV and LEG_PREV; what it created is removed. It is
# defined before the first write so every later failure can use it.
rollback() {   # <what failed>
    local bad=""
    if [ -n "$LEG_PREV" ]; then
        printf '%s\n' "$LEG_PREV" | sudo tee "$LEGACY_DROPIN" >/dev/null \
            && sudo chmod 440 "$LEGACY_DROPIN" || bad="$bad $LEGACY_DROPIN"
    fi
    if [ -n "$PREV" ]; then
        printf '%s\n' "$PREV" | sudo tee "$DROPIN" >/dev/null \
            && sudo chmod 440 "$DROPIN" || bad="$bad $DROPIN"
    elif [ -n "$WROTE" ]; then
        sudo rm -f "$DROPIN" || bad="$bad $DROPIN"
    fi
    if [ -n "$bad" ]; then
        echo "ROLLBACK FAILED —$bad may still hold the new grant; restore or remove it by hand" >&2
    else
        echo "verification failed (${1}) — previous policy restored, no change made" >&2
    fi
    sudo visudo -c || echo "the chain does not validate after the rollback — run sudo visudo -c yourself now" >&2
}

WROTE=""        # this call created or overwrote $DROPIN
PREV=""         # the content this call replaced
LEG_PREV=""     # the content this call removed from the legacy path
if [ "$CANON" != "owned-$SCOPE" ]; then
    case "$CANON" in owned-*) PREV="$($SUDO cat "$DROPIN")" ;; esac
    TMP="$(mktemp)"
    repo_sudo_body canonical "$SCOPE" > "$TMP"
    chmod 440 "$TMP"
    # Validate the candidate BEFORE it can affect live policy: a malformed
    # drop-in never becomes active and we never depend on a possibly-broken
    # sudo to undo it.
    if ! sudo visudo -cf "$TMP"; then
        rm -f "$TMP"
        echo "candidate sudoers failed validation — nothing installed" >&2
        exit 1
    fi
    # Only a validated file reaches /etc/sudoers.d/. A failed copy is rolled
    # back like a failed check: the target may hold a partial write.
    WROTE=yes
    COPIED=no
    if sudo cp "$TMP" "$DROPIN" && sudo chmod 440 "$DROPIN"; then COPIED=yes; fi
    rm -f "$TMP"
    if [ "$COPIED" != yes ]; then
        rollback "could not write $DROPIN"
        exit 1
    fi
fi

# 1. sudo must read the file: `visudo -c` has to list it.
repo_sudo_chain "$DROPIN"
if [ "$REPO_CHAIN" != included ]; then
    rollback "sudo does not read $DROPIN: $REPO_CHAIN; $REPO_CHAIN_DETAIL"
    exit 1
fi
# 2. Retire an owned legacy file only now that its replacement is verified as
#    parsed. Anything else at that path is never touched.
if [ "$LEGACY" = owned-all ] || [ "$LEGACY" = owned-scoped ]; then
    LEG_PREV="$($SUDO cat "$LEGACY_DROPIN")"
    LEG_REMOVED=no
    sudo rm -f "$LEGACY_DROPIN" && LEG_REMOVED=yes
    if [ "$LEG_REMOVED" != yes ]; then
        LEG_PREV=""
        echo "could not remove $LEGACY_DROPIN — the old grant stays in effect beside the new one" >&2
    else
        repo_sudo_chain "$DROPIN"
        if [ "$REPO_CHAIN" != included ]; then
            rollback "the chain broke when $LEGACY_DROPIN was removed"
            exit 1
        fi
    fi
fi
# 3. The effect: the requested scope must be passwordless in the policy
#    listing, with no later rule taking it back.
repo_sudo_effect "$SCOPE"
if [ "$REPO_EFFECT" != verified ]; then
    rollback "passwordless $SCOPE is not in effect: $REPO_EFFECT ($REPO_EFFECT_DETAIL)"
    exit 1
fi
if [ "$SCOPE" = all ]; then
    # A cold command adds confidence for ALL. It proves nothing about which
    # file grants it, so it runs only after inclusion and effect are proven —
    # and after the point where a rollback would need the cached credential.
    if ! PROBE="$(sudo -k -n true 2>&1)"; then
        rollback "a cold passwordless command failed: $PROBE"
        exit 1
    fi
fi

if [ -n "$WROTE" ]; then
    echo "installed: $DROPIN ($SCOPE)"
else
    echo "already installed and verified: $DROPIN ($SCOPE)"
fi
sudo ls -l "$DROPIN"
[ -z "$LEG_PREV" ] || echo "retired the legacy file $LEGACY_DROPIN"
```

### 7. Verify and report

The fence ends by printing the installed path and its `ls -l` line. Report:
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
   failure** — the candidate is built at `0440` in an `mktemp` file (the
   unpredictable, `O_EXCL`-created path is a security property of this flow,
   not an incidental detail — see the guard note in step 6) and syntax-checked
   in isolation with `sudo visudo -cf "$TMP"` **before** it is copied into
   `/etc/sudoers.d/`, so a malformed drop-in never becomes active policy (a
   sudoers.d file is live the instant it lands, and sudo fails closed on a
   syntax error — validating pre-install is what keeps the rollback reliable).
   After the copy, `sudo visudo -c` must **list** the file and `sudo -n -l`
   must show the scope in effect; on any other result the previous content is
   restored or the new file removed, and the command exits non-zero. A broken
   sudoers file can lock the user out of root, so an unvalidated file is never
   installed or left behind.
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
   session, where the worktree-write-confinement guard denies step 6's
   `$TMP`/`$DROPIN` writes fail-closed. If that denial happens, hand the step
   to the operator; do not hardcode a predictable temp path, switch tools, or
   disable the guard to get the write through (see the guard note in step 6).
