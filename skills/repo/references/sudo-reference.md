# Sudo policy helpers and transaction

These fences support `/repo:sudo` and the read-only posture check in
`/repo:host-optimize`. Follow the calling command for confirmation and
guard requirements.

## Read-only helpers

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

## Confirmed transaction

Use after the operator confirms the preview. Run this fence, the helpers,
and `repo_sudo_apply` with the confirmed inputs in one Bash call.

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
    local CANON LEGACY RETIRED MESSAGE
    # Bash 3.2 unwinds function locals before the EXIT trap. Keep the
    # trap state in the dedicated transaction shell.
    LOCK="$REPO_SUDO_DIR/.repo-sudo.lock"
    STAGE="" PRESERVE_STAGE=no
    CHANGED_CANON=no CHANGED_LEGACY=no
    umask 077
    if ! mkdir "$LOCK"; then
        echo "cannot acquire sudoers transaction lock: $LOCK" >&2
        return 1
    fi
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

## Host posture check

Run this fence with the read-only helpers in one Bash call. It inspects
both managed drop-in paths and reads the scope from the sudo policy listing.

```bash
# host-optimize sudo posture — needs the /repo:sudo helpers (sudo.md step 1) in this call. Read-only.
if repo_sudo_resolve; then
    repo_sudo_state_report canonical
    repo_sudo_state_report legacy
    repo_sudo_effect_report all
    repo_sudo_effect_report scoped
else
    echo "sudo posture: cannot resolve the login name" >&2
fi
```

- **info**: `all: verified` — passwordless sudo for everything — or
  `scoped: verified` — passwordless for launchctl, pkill, spctl and renice.
  Say which scope, and at which of the two paths the managed file lives.
- **warn**: `scoped: partial` — report the scoped commands that still require
  a password, are denied or could not be verified. If both scopes are
  `passwd` or `none`, report that the listing verifies neither blanket
  access nor the four scoped commands.
- **warn**: a managed file is `owned-all` or `owned-scoped` but marked
  `DOES NOT READ IT`, or its scope is not `verified` — the grant is on disk
  and not in effect (a dotted legacy name, an invalid chain, or a later rule
  taking it back).
- **unknown**: report it as unknown, never as a clean or a missing posture. A
  cold session on a machine with no passwordless rule can read neither
  `/etc/sudoers.d` nor the listing, and that is not evidence of absence.
  `broader`, `overridden` and `ambiguous` print the rule responsible —
  quote it in the finding.
