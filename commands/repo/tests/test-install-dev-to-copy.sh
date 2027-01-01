#!/usr/bin/env bash
# Regression suite for the dev -> copy install switch (repo#1436).
#
# Usage: ./commands/repo/tests/test-install-dev-to-copy.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like test-resync-installed.sh next door: pure bash, no framework,
# PASS/FAIL/TOTAL counters and a summary block. `pnpm test` delegates to this
# file via hooks/repo/tests/run.sh.
#
# WHAT IS UNDER TEST: `install.sh --dev` leaves each installed payload file as a
# symlink to its source. A later plain `install.sh` on the same consumer used to
# redirect the rendered output onto that path, which follows the link and
# truncates the SOURCE file before it is read: every command, both hooks, the
# helper scripts, SKILL.md and the reference guides in the source clone ended up
# 0 bytes, the run exited 1, and every consumer dev-linked to that clone was
# left with an empty guard hook that allows everything. Copy mode must replace
# a symlinked destination with a regular rendered file and only ever READ the
# source clone.
#
# THE SOURCE IS ALWAYS A SCRATCH COPY. A failing run of this suite empties the
# tree it installs from, so nothing here may run the installer from the checkout
# under test: new_source() copies the installable surfaces into the scratch
# directory and run_install() refuses any source outside it.
#
# Every fixture lives under a scratch dir with HOME redirected, so nothing here
# can touch the developer's real repos or shell rc files.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see lib/assert.sh (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"
# Fixture hermeticity (repo#518) — see lib/git-fixture.sh.
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

for f in "$REPO_ROOT/install.sh" "$REPO_ROOT/hooks/repo/guard-destructive.sh"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: required file not found at $f" >&2
        exit 1
    fi
done
if ! command -v jq >/dev/null 2>&1; then
    echo "FATAL: jq is required to run these tests" >&2
    exit 1
fi

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT
FAKE_HOME="$SCRATCH/home"
mkdir -p "$FAKE_HOME"

# The command the installed guard must keep denying (its catastrophic tier).
DENIED_CMD='gh repo delete example-owner/example-repo --yes'
# What install.sh prints, once per run, when copy mode meets a link.
SWITCH_NOTICE='Replacing symlinked payload files'

# ---------------------------------------------------------------------------
# Fixture builders.
# ---------------------------------------------------------------------------

new_source() {  # <dir> — build a Repo Skills source clone at <dir>
    local dir="$1"
    mkdir -p "$dir/lib" "$dir/skills/repo" "$dir/commands/repo" "$dir/hooks/repo" "$dir/scripts/repo"
    cp "$REPO_ROOT/install.sh" "$REPO_ROOT/uninstall.sh" "$REPO_ROOT/VERSION" "$dir/"
    cp "$REPO_ROOT"/lib/*.sh "$dir/lib/"
    cp "$REPO_ROOT/skills/repo/SKILL.md" "$dir/skills/repo/"
    cp -R "$REPO_ROOT/skills/repo/references" "$dir/skills/repo/"
    cp "$REPO_ROOT"/commands/repo/*.md "$dir/commands/repo/"
    cp "$REPO_ROOT"/hooks/repo/*.sh "$dir/hooks/repo/"
    cp "$REPO_ROOT"/scripts/repo/*.sh "$REPO_ROOT"/scripts/repo/*.py "$dir/scripts/repo/"
    chmod +x "$dir/install.sh" "$dir/uninstall.sh" "$dir"/scripts/repo/*.sh "$dir"/scripts/repo/*.py
    git_fixture_init "$dir"
    git -C "$dir" add -A >/dev/null 2>&1
    git -C "$dir" -c user.email=t@example.com -c user.name=Test \
        commit -qm "fixture" >/dev/null 2>&1
}

new_target() {  # <dir> — an empty git repo to install into
    mkdir -p "$1"
    git_fixture_init "$1"
}

# run_install <source> <target> [extra install.sh args...] — runs with cwd =
# target, captures stdout+stderr. Refuses a source outside the scratch tree: see
# the header for why the checkout under test must never be installed from here.
INSTALL_OUT=""; INSTALL_RC=0
run_install() {
    local src="$1" tgt="$2"; shift 2
    if [[ "$src" != "$SCRATCH"/* || "$src" -ef "$REPO_ROOT" ]]; then
        echo "FATAL: refusing to run the installer from $src — not a scratch copy" >&2
        exit 1
    fi
    INSTALL_OUT="$( cd "$tgt" && umask 027 && HOME="$FAKE_HOME" bash "$src/install.sh" -y "$@" "$tgt" 2>&1 </dev/null )"
    INSTALL_RC=$?
}

# tree_fingerprint <dir> — a stable content+mode manifest of every file and
# symlink under <dir>, `.git` excluded (the installer reads the source's HEAD,
# and git is free to refresh its index while doing so).
tree_fingerprint() {
    ( cd "$1" && find . -name .git -prune -o \( -type f -o -type l \) -print | LC_ALL=C sort \
        | while IFS= read -r f; do
            if [[ -L "$f" ]]; then
                printf '%s SYMLINK %s\n' "$f" "$(readlink "$f")"
            else
                printf '%s %s %s\n' "$f" "$(cksum <"$f")" "$([[ -x "$f" ]] && echo x || echo -)"
            fi
          done )
}

# The installed payload of a consumer: everything under .claude/, minus the
# machine-local sidecar (it carries the install timestamp) and the guard's own
# runtime log directory (guard_verdict below makes the guard write one).
payload_fingerprint() {  # <target>
    tree_fingerprint "$1/.claude" | grep -v -e '/\.install-local\.json ' -e '^\./skills/repo/logs/'
}

# empty_files <dir> — every 0-byte regular file under <dir>, `.git` excluded.
empty_files() {
    ( cd "$1" && find . -name .git -prune -o -type f -size 0 -print | LC_ALL=C sort )
}

# symlinks_under <dir> — every symlink under <dir>, as relative paths.
symlinks_under() {
    ( cd "$1" && find . -type l | LC_ALL=C sort )
}

# guard_verdict <target> — what the consumer's INSTALLED guard decides for
# DENIED_CMD: deny | ask | allow, or `missing` when no guard file is there.
# An empty guard script prints nothing and exits 0, which Claude Code reads as
# allow — the silent failure this suite exists to catch.
guard_verdict() {
    local hook="$1/.claude/skills/repo/hooks/guard-destructive.sh" input out
    if [[ ! -e "$hook" ]]; then echo missing; return; fi
    input="$(jq -n --arg c "$DENIED_CMD" --arg w "$1" '{tool_input:{command:$c}, cwd:$w}')"
    out="$(printf '%s' "$input" | env -u LOOM_SWEEP_ID -u LOOM_WORKTREE_PATH -u LOOM_WORKSPACE \
        HOME="$FAKE_HOME" bash "$hook" 2>/dev/null)"
    if [[ -z "$out" ]]; then echo allow; return; fi
    jq -r '.hookSpecificOutput.permissionDecision // "allow"' <<<"$out" 2>/dev/null
}

echo "install.sh dev -> copy switch test suite"
echo "========================================"

# ---------------------------------------------------------------------------
echo ""
echo "-- control: --dev leaves every payload file a symlink into the source copy --"
SRC="$SCRATCH/src"; TGT="$SCRATCH/tgt"; PEER="$SCRATCH/peer"
new_source "$SRC"
new_target "$TGT"
new_target "$PEER"

run_install "$SRC" "$TGT" --dev
assert_eq "the dev install exits 0" "0" "$INSTALL_RC"
run_install "$SRC" "$PEER" --dev
assert_eq "a second consumer dev-installs from the same source" "0" "$INSTALL_RC"

# 1 SKILL.md + 4 hooks + 4 helper scripts, plus every command and reference guide.
N_COMMANDS="$(ls "$SRC"/commands/repo/*.md | wc -l | tr -d ' ')"
N_REFS="$(ls "$SRC"/skills/repo/references/*.md | wc -l | tr -d ' ')"
N_PAYLOAD=$((N_COMMANDS + N_REFS + 9))
DEV_LINKS="$(symlinks_under "$TGT/.claude")"
assert_eq "every payload file of the dev install is a symlink" \
    "$N_PAYLOAD" "$(printf '%s\n' "$DEV_LINKS" | grep -c .)"
assert_eq "a dev link resolves into the scratch source copy" \
    "$SRC/hooks/repo/guard-destructive.sh" "$(readlink "$TGT/.claude/skills/repo/hooks/guard-destructive.sh")"
assert_contains "the dev install records \"dev\": true" \
    "$(cat "$TGT/.claude/skills/repo/install-metadata.json")" '"dev": true'
assert_eq "the dev-installed guard denies the destructive command" "deny" "$(guard_verdict "$TGT")"

# Dev mode exists so that edits in the source clone are live — and an edit that
# is not committed yet is exactly what a write-through destroys for good.
printf '\n<!-- uncommitted source edit -->\n' >>"$SRC/commands/repo/help.md"
SRC_BEFORE="$(tree_fingerprint "$SRC")"
assert_eq "no source file is empty before the switch" "" "$(empty_files "$SRC")"

# ---------------------------------------------------------------------------
echo ""
echo "-- a copy install over the dev install only reads the source (repo#1436) --"
run_install "$SRC" "$TGT"
assert_eq "the copy install over a dev install exits 0" "0" "$INSTALL_RC"
assert_not_contains "it does not fail rendering an emptied SKILL.md" "$INSTALL_OUT" "has no 'description'"
assert_contains "it says the links are being replaced" "$INSTALL_OUT" "$SWITCH_NOTICE"
assert_eq "no source file was emptied" "" "$(empty_files "$SRC")"
assert_eq "the source copy is byte-identical after the switch" "$SRC_BEFORE" "$(tree_fingerprint "$SRC")"
assert_contains "the uncommitted source edit survives" \
    "$(cat "$SRC/commands/repo/help.md")" "<!-- uncommitted source edit -->"

assert_eq "no symlink is left in the consumer" "" "$(symlinks_under "$TGT/.claude")"
NOT_REGULAR=""
while IFS= read -r rel; do
    [[ -n "$rel" ]] || continue
    if [[ -L "$TGT/.claude/$rel" || ! -f "$TGT/.claude/$rel" || ! -s "$TGT/.claude/$rel" ]]; then
        NOT_REGULAR+="$rel"$'\n'
    fi
done <<<"$DEV_LINKS"
assert_eq "each former dev link is now a regular, non-empty file" "" "$NOT_REGULAR"
assert_contains "the copy is rendered from the source as it stands (the edit is in it)" \
    "$(cat "$TGT/.claude/commands/repo/help.md")" "<!-- uncommitted source edit -->"

# The switch must end where a plain copy install ends: same files, same
# contents, same exec bits, same tracked metadata.
REF="$SCRATCH/ref"
new_target "$REF"
run_install "$SRC" "$REF"
assert_eq "control: a fresh copy install from the same source exits 0" "0" "$INSTALL_RC"
assert_eq "the switched consumer's payload equals a fresh copy install's" \
    "$(payload_fingerprint "$REF")" "$(payload_fingerprint "$TGT")"
assert_contains "the metadata reads \"dev\": false" \
    "$(cat "$TGT/.claude/skills/repo/install-metadata.json")" '"dev": false'

COPIED_SKILL="$TGT/.claude/skills/repo/SKILL.md"
COPIED_HOOK="$TGT/.claude/skills/repo/hooks/guard-destructive.sh"
assert_eq "the rendered skill honors umask 027" "640" \
    "$(stat -c '%a' "$COPIED_SKILL" 2>/dev/null || stat -f '%Lp' "$COPIED_SKILL")"
assert_eq "the rendered guard honors umask 027 and is executable" "750" \
    "$(stat -c '%a' "$COPIED_HOOK" 2>/dev/null || stat -f '%Lp' "$COPIED_HOOK")"

if [[ -x "$TGT/.claude/skills/repo/hooks/guard-destructive.sh" ]]; then
    ok "the installed guard is executable"
else
    no "the installed guard is executable"
fi
assert_eq "the installed guard still denies the destructive command" "deny" "$(guard_verdict "$TGT")"

# The copies are the consumer's own now: a later source edit is no longer live.
printf '\n<!-- later source edit -->\n' >>"$SRC/commands/repo/help.md"
assert_not_contains "a later source edit does not reach the copied consumer" \
    "$(cat "$TGT/.claude/commands/repo/help.md")" "<!-- later source edit -->"

# ---------------------------------------------------------------------------
echo ""
echo "-- a consumer still dev-linked to that source is unaffected --"
assert_eq "the peer consumer's dev links are all still links" \
    "$N_PAYLOAD" "$(symlinks_under "$PEER/.claude" | grep -c .)"
assert_eq "the peer consumer's guard still denies the destructive command" "deny" "$(guard_verdict "$PEER")"
assert_contains "the peer consumer still sees live source edits" \
    "$(cat "$PEER/.claude/commands/repo/help.md")" "<!-- later source edit -->"

# ---------------------------------------------------------------------------
echo ""
echo "-- re-running the copy install stays a plain copy install --"
SRC_BEFORE="$(tree_fingerprint "$SRC")"
run_install "$SRC" "$TGT"
assert_eq "a second copy install exits 0" "0" "$INSTALL_RC"
assert_eq "the source copy is byte-identical after it" "$SRC_BEFORE" "$(tree_fingerprint "$SRC")"
assert_not_contains "nothing is reported as a replaced link the second time" "$INSTALL_OUT" "$SWITCH_NOTICE"

# ---------------------------------------------------------------------------
echo ""
echo "-- a failed copy install preserves the original dev skill and cleans up --"
BROKEN="$SCRATCH/src-broken"
FAILED_TARGET="$SCRATCH/failed switch"
new_source "$BROKEN"
new_target "$FAILED_TARGET"
run_install "$SRC" "$FAILED_TARGET" --dev
assert_eq "control: a dev install from the working source exits 0" "0" "$INSTALL_RC"
DEV_SKILL="$FAILED_TARGET/.claude/skills/repo/SKILL.md"
DEV_SKILL_DIR_BEFORE="$(tree_fingerprint "${DEV_SKILL%/*}")"

BROKEN_SKILL="$BROKEN/skills/repo/SKILL.md"
mv "$BROKEN_SKILL" "$BROKEN_SKILL.saved"
run_install "$BROKEN" "$FAILED_TARGET"
assert_eq "a copy install with a missing skill source exits 1" "1" "$INSTALL_RC"
assert_eq "a render failure leaves the skill symlink and no staging file" \
    "$DEV_SKILL_DIR_BEFORE" "$(tree_fingerprint "${DEV_SKILL%/*}")"
if cmp -s "$DEV_SKILL" "$SRC/skills/repo/SKILL.md"; then
    ok "the original skill is still readable after a render failure"
else
    no "the original skill is still readable after a render failure"
fi

mv "$BROKEN_SKILL.saved" "$BROKEN_SKILL"
run_install "$SRC" "$FAILED_TARGET" --dev
assert_eq "control: the dev skill is in place before the validation test" \
    "$SRC/skills/repo/SKILL.md" "$(readlink "$DEV_SKILL")"
DEV_SKILL_DIR_BEFORE="$(tree_fingerprint "${DEV_SKILL%/*}")"
# REPO_NAME is substituted after REPO_OWNER, leaving the injected token for
# validation to catch in the staged copy.
git -C "$FAILED_TARGET" remote add origin 'https://example.test/owner/{{REPO_OWNER}}.git'
printf '\n{{REPO_NAME}}\n' >>"$BROKEN_SKILL"
run_install "$BROKEN" "$FAILED_TARGET"
assert_eq "a copy install with a leaked placeholder exits 1" "1" "$INSTALL_RC"
assert_contains "the installer reports a placeholder in the skill" \
    "$INSTALL_OUT" "Unsubstituted template placeholder(s) in .claude/skills/repo/SKILL.md"
assert_eq "a validation failure leaves the skill symlink and no staging file" \
    "$DEV_SKILL_DIR_BEFORE" "$(tree_fingerprint "${DEV_SKILL%/*}")"
if cmp -s "$DEV_SKILL" "$SRC/skills/repo/SKILL.md"; then
    ok "the original skill is still readable after a validation failure"
else
    no "the original skill is still readable after a validation failure"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- destination links to missing files and directories are replaced --"
# The link's target does not exist, but its directory does: a redirect onto the
# link would CREATE the file there, outside the consumer.
# Its own source copy, so this case stands or falls without the ones above.
SRC2="$SCRATCH/src-dangle"
OUTSIDE="$SCRATCH/outside"
DANGLE="$SCRATCH/dangle"
new_source "$SRC2"
mkdir -p "$OUTSIDE"
new_target "$DANGLE"
mkdir -p "$DANGLE/.claude/commands/repo"
ln -s "$OUTSIDE/help.md" "$DANGLE/.claude/commands/repo/help.md"
ln -s "$OUTSIDE" "$DANGLE/.claude/commands/repo/scrub.md"
run_install "$SRC2" "$DANGLE"
assert_eq "the copy install over a dangling link and a directory link exits 0" "0" "$INSTALL_RC"
assert_eq "nothing was written at the link's target" "" "$(ls -A "$OUTSIDE")"
DANGLE_DST="$DANGLE/.claude/commands/repo/help.md"
if [[ -f "$DANGLE_DST" && ! -L "$DANGLE_DST" && -s "$DANGLE_DST" ]]; then
    ok "the dangling link is now a regular, non-empty file"
else
    no "the dangling link is now a regular, non-empty file"
fi
DIR_LINK_DST="$DANGLE/.claude/commands/repo/scrub.md"
if [[ -f "$DIR_LINK_DST" && ! -L "$DIR_LINK_DST" && -s "$DIR_LINK_DST" ]]; then
    ok "the directory link is now a regular, non-empty file"
else
    no "the directory link is now a regular, non-empty file"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- a link at a Codex reference guide is replaced, not written through (repo#1660) --"
# The Codex copy of the shared guides used to be a bare redirect, which follows
# a link at the destination: a consumer that pointed a guide at its own notes
# lost them on an otherwise successful install. The Codex loop now writes
# through the same install_file() as the Claude surface, in both modes (--dev
# renders the Codex guides like SKILL.md; it never links them).
# Its own source copy, so this case stands or falls without the ones above.
SRC3="$SCRATCH/src-codex"
NOTES="$SCRATCH/codex-notes.md"
CODEX_REFS=".agents/skills/repo/references"
GUIDE="guard-config.md"
FIRST_GUIDE="$(basename "$(printf '%s\n' "$REPO_ROOT"/skills/repo/references/*.md | head -n 1)")"
new_source "$SRC3"
for mode_label in copy dev; do
    CDX="$SCRATCH/codex-$mode_label"
    new_target "$CDX"
    printf 'LOCAL NOTES\n' >"$NOTES"
    mkdir -p "$CDX/$CODEX_REFS"
    ln -s "$NOTES" "$CDX/$CODEX_REFS/$GUIDE"
    if [[ "$mode_label" == dev ]]; then
        run_install "$SRC3" "$CDX" --dev
    else
        run_install "$SRC3" "$CDX"
    fi
    assert_eq "the $mode_label install over a linked Codex guide exits 0" "0" "$INSTALL_RC"
    if cmp -s "$NOTES" - <<<"LOCAL NOTES"; then
        ok "the notes the Codex guide pointed at are intact ($mode_label)"
    else
        no "the notes the Codex guide pointed at are intact ($mode_label)"
    fi
    if [[ -f "$CDX/$CODEX_REFS/$GUIDE" && ! -L "$CDX/$CODEX_REFS/$GUIDE" ]]; then
        ok "the Codex guide is a regular rendered file now ($mode_label)"
    else
        no "the Codex guide is a regular rendered file now ($mode_label)"
    fi
    assert_eq "the rendered Codex guide honors umask 027 ($mode_label)" "640" \
        "$(stat -c '%a' "$CDX/$CODEX_REFS/$GUIDE" 2>/dev/null || stat -f '%Lp' "$CDX/$CODEX_REFS/$GUIDE")"
    assert_eq "the rendered Codex guide equals the Claude surface's rendering ($mode_label)" \
        "$(cat "$SCRATCH/codex-copy/.claude/skills/repo/references/$GUIDE")" "$(cat "$CDX/$CODEX_REFS/$GUIDE")"
    assert_contains "the replaced link is reported ($mode_label)" "$INSTALL_OUT" "$SWITCH_NOTICE"
    assert_contains "every Codex guide counts as written ($mode_label)" \
        "$INSTALL_OUT" "Installed $N_REFS reference guides into $CODEX_REFS/"
    assert_contains "the Codex metadata records the install's own mode ($mode_label)" \
        "$(cat "$CDX/.agents/skills/repo/install-metadata.json")" "\"dev\": $([[ "$mode_label" == dev ]] && echo true || echo false)"
done

# A symlinked references directory leads into some other tree: copy mode
# refuses to write through it, as it does for the Claude surface. The writer
# checks parents before pins, so the pinned guides are reported first and only
# an install with a guide to write is refused.
LINKED_REFS="$SCRATCH/codex-linked-refs"
OUTSIDE="$SCRATCH/codex-outside"
new_target "$LINKED_REFS"
mkdir -p "$LINKED_REFS/.agents/skills/repo" "$OUTSIDE"
ln -s "$OUTSIDE" "$LINKED_REFS/$CODEX_REFS"
run_install "$SRC3" "$LINKED_REFS"
assert_eq "the copy install over a symlinked references directory exits 1" "1" "$INSTALL_RC"
assert_contains "it refuses to write through the directory link" \
    "$INSTALL_OUT" "refusing to write $CODEX_REFS/$FIRST_GUIDE: $CODEX_REFS is a symlink"
assert_eq "nothing was written through the directory link" "" "$(ls -A "$OUTSIDE")"
assert_eq "the directory link itself is left alone" "$OUTSIDE" "$(readlink "$LINKED_REFS/$CODEX_REFS")"

PIN_ONE="$SCRATCH/codex-pin-one"
OUTSIDE_ONE="$SCRATCH/codex-outside-one"
new_target "$PIN_ONE"
mkdir -p "$PIN_ONE/.agents/skills/repo" "$PIN_ONE/.repo" "$OUTSIDE_ONE"
ln -s "$OUTSIDE_ONE" "$PIN_ONE/$CODEX_REFS"
printf '%s\n' "$CODEX_REFS/$FIRST_GUIDE" >"$PIN_ONE/.repo/resync-ignore"
run_install "$SRC3" "$PIN_ONE"
assert_eq "one pinned guide does not make the directory link writable: exits 1" "1" "$INSTALL_RC"
assert_contains "the pinned guide is reported before the refusal" \
    "$INSTALL_OUT" "Pinned (repo-owned, left alone): $CODEX_REFS/$FIRST_GUIDE"
assert_contains "the refusal still names the first guide that would be written" \
    "$INSTALL_OUT" "refusing to write $CODEX_REFS/"
assert_eq "nothing was written through the directory link (one pin)" "" "$(ls -A "$OUTSIDE_ONE")"

PIN_ALL="$SCRATCH/codex-pin-all"
OUTSIDE_ALL="$SCRATCH/codex-outside-all"
new_target "$PIN_ALL"
mkdir -p "$PIN_ALL/.agents/skills/repo" "$PIN_ALL/.repo" "$OUTSIDE_ALL"
ln -s "$OUTSIDE_ALL" "$PIN_ALL/$CODEX_REFS"
for _g in "$SRC3"/skills/repo/references/*.md; do
    printf '%s\n' "$CODEX_REFS/$(basename "$_g")"
done >"$PIN_ALL/.repo/resync-ignore"
run_install "$SRC3" "$PIN_ALL"
assert_eq "a fully pinned references directory needs no write: exits 0" "0" "$INSTALL_RC"
assert_eq "every pinned guide is reported" "$N_REFS" \
    "$(printf '%s\n' "$INSTALL_OUT" | grep -c "Pinned (repo-owned, left alone): $CODEX_REFS/")"
assert_contains "no guide is counted as written through the directory link" \
    "$INSTALL_OUT" "Installed 0 reference guides into $CODEX_REFS/"
assert_eq "nothing was written through the directory link (all pinned)" "" "$(ls -A "$OUTSIDE_ALL")"

# A link ABOVE the skill directory is the consumer's own layout, not a linked
# install: every other Codex file is written through it, so the guides must be
# too. Refusing there stopped the install between SKILL.md and the metadata.
for link_rel in .agents .agents/skills; do
    for pinned in no yes; do
        case_label="$link_rel linked, references pinned: $pinned"
        ABOVE="$SCRATCH/codex-above-${link_rel//\//-}-$pinned"
        new_target "$ABOVE"
        mkdir -p "$ABOVE/shared-agents" "$(dirname "$ABOVE/$link_rel")"
        ln -s "$ABOVE/shared-agents" "$ABOVE/$link_rel"
        want_guides="$N_REFS"
        if [[ "$pinned" == yes ]]; then
            mkdir -p "$ABOVE/.repo"
            printf '%s\n' "$CODEX_REFS/" >"$ABOVE/.repo/resync-ignore"
            want_guides=0
        fi
        # Twice: the first run creates the files the second one writes over.
        for run in first second; do
            run_install "$SRC3" "$ABOVE"
            assert_eq "the $run install exits 0 ($case_label)" "0" "$INSTALL_RC"
            assert_contains "the $run install writes $want_guides guides ($case_label)" \
                "$INSTALL_OUT" "Installed $want_guides reference guides into $CODEX_REFS/"
        done
        assert_eq "the guides on disk match the count ($case_label)" "$want_guides" \
            "$(ls "$ABOVE/$CODEX_REFS" | wc -l | tr -d ' ')"
        assert_eq "the link is left alone ($case_label)" "$ABOVE/shared-agents" "$(readlink "$ABOVE/$link_rel")"
        if [[ -f "$ABOVE/.agents/skills/repo/install-metadata.json" && -f "$ABOVE/.agents/skills/repo-help/SKILL.md" ]]; then
            ok "the rest of the Codex surface is installed ($case_label)"
        else
            no "the rest of the Codex surface is installed ($case_label)"
        fi
    done
done

# An ordinary pin on the Codex surface: the helper handles it, and the pinned
# guide is not counted as written.
PIN_ORD="$SCRATCH/codex-pin-ordinary"
new_target "$PIN_ORD"
mkdir -p "$PIN_ORD/$CODEX_REFS" "$PIN_ORD/.repo"
printf 'LOCAL FORK\n' >"$PIN_ORD/$CODEX_REFS/$FIRST_GUIDE"
printf '%s\n' "$CODEX_REFS/$FIRST_GUIDE" >"$PIN_ORD/.repo/resync-ignore"
run_install "$SRC3" "$PIN_ORD"
assert_eq "the copy install with an ordinarily pinned Codex guide exits 0" "0" "$INSTALL_RC"
assert_contains "the pinned Codex guide is left alone" \
    "$INSTALL_OUT" "Pinned (repo-owned, left alone): $CODEX_REFS/$FIRST_GUIDE"
assert_eq "the pinned Codex guide is not counted as written" \
    "Installed $((N_REFS - 1)) reference guides into $CODEX_REFS/" \
    "$(printf '%s\n' "$INSTALL_OUT" | grep -o "Installed [0-9]* reference guides into $CODEX_REFS/")"
assert_eq "the local fork of the pinned guide survives" "LOCAL FORK" "$(cat "$PIN_ORD/$CODEX_REFS/$FIRST_GUIDE")"
assert_eq "every other guide was written" "$N_REFS" "$(ls "$PIN_ORD/$CODEX_REFS" | wc -l | tr -d ' ')"

# ---------------------------------------------------------------------------
echo ""
echo "-- --dev over the copy install links again (the switch works both ways) --"
run_install "$SRC" "$TGT" --dev
assert_eq "a dev install over the copy install exits 0" "0" "$INSTALL_RC"
assert_eq "every payload file is a symlink again" \
    "$N_PAYLOAD" "$(symlinks_under "$TGT/.claude" | grep -c .)"
assert_eq "no source file was emptied by the round trip" "" "$(empty_files "$SRC")"

# ---------------------------------------------------------------------------
echo ""
echo "========================================="
echo "  Total:  $TOTAL"
printf "  ${GREEN}Passed${NC}: %s\n" "$PASS"
printf "  ${RED}Failed${NC}: %s\n" "$FAIL"
echo "========================================="

if [[ $FAIL -gt 0 ]]; then
    printf "\n${RED}TESTS FAILED${NC}\n"
    exit 1
fi
printf "\n${GREEN}ALL TESTS PASSED${NC}\n"
exit 0
