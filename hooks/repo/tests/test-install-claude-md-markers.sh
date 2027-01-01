#!/usr/bin/env bash
# Regression suite for marker-bounded CLAUDE.md surgery in install.sh /
# uninstall.sh (lib/claude-md-block.sh).
#
# Usage: ./hooks/repo/tests/test-install-claude-md-markers.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like test-guard-destructive.sh / test-session-start-handoff.sh next
# door: pure bash, no test framework, PASS/FAIL counters and a summary block.
#
# The bug under test (repo#38): all three call sites bounded the REPO-SKILLS
# block with awk whole-line equality, so a CLAUDE.md written as
#
#     <!-- END REPO-SKILLS --><!-- BEGIN LOOM ORCHESTRATION -->
#
# (no newline between two tools' blocks — what you get when two installers each
# append without a trailing newline) made the end marker never compare equal,
# leaving the skip flag set and silently dropping every byte to EOF. An upgrade
# deleted Loom's entire orchestration block, printed "✓ Updated", and exited 0.
#
# The contract asserted below:
#   - both adjacency orderings survive byte-identical, at all three call sites
#     (install update path, reconcile_orphaned_block, uninstall)
#   - the non-adjacent common case is unchanged
#   - an unresolvable marker layout is refused loudly, leaves CLAUDE.md
#     untouched, and exits non-zero from install.sh

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"
UNINSTALL_SH="$REPO_ROOT/uninstall.sh"
VERSION="$(cat "$REPO_ROOT/VERSION" 2>/dev/null || echo unknown)"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see commands/repo/tests/lib/assert.sh
# (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/assert.sh"

for f in "$INSTALL_SH" "$UNINSTALL_SH" "$REPO_ROOT/lib/claude-md-block.sh"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: required script not found at $f" >&2
        exit 1
    fi
done

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# ---------------------------------------------------------------------------
# Byte-exact file comparison. Deliberately file-to-file rather than
# string-to-file: `$(...)` strips trailing newlines, and whether the rewritten
# CLAUDE.md still ends in one is exactly the kind of byte the fix must preserve.
assert_bytes() {  # <label> <actual-file> <expected-file>
    if diff -u "$3" "$2" >/dev/null 2>&1; then
        ok "$1"
    else
        no "$1" "$(diff -u "$3" "$2" | head -25)"
    fi
}

# ---------------------------------------------------------------------------
# Fixture helpers
# ---------------------------------------------------------------------------

# Slurp a file for substring assertions. Note that `$(slurp f)` still drops
# trailing newlines — that is fine for assert_contains/assert_eq, where both
# sides are stripped alike, but never use it for byte-exactness (assert_bytes
# compares files directly for exactly that reason).
slurp() {  # <file>
    local c
    c="$(cat "$1"; printf 'X')"
    printf '%s' "${c%X}"
}

# Everything from the first occurrence of <needle> to EOF (needle included).
# Substring-based, not line-based, because in the adjacency fixtures the needle
# does not start its physical line. Redirect to a file and compare with
# assert_bytes; the sentinel keeps the trailing newline intact.
tail_from() {  # <file> <needle> -> stdout
    local c=""
    c="$(cat "$1"; printf 'X')"; c="${c%X}"
    printf '%s%s' "$2" "${c#*"$2"}"
}

# Everything from the start of the file through <needle> (needle included).
head_through() {  # <file> <needle> -> stdout
    local c=""
    c="$(cat "$1"; printf 'X')"; c="${c%X}"
    printf '%s%s' "${c%%"$2"*}" "$2"
}

new_target() {  # <name> -> prints the target path
    local t="$SCRATCH/$1"
    mkdir -p "$t"
    git init -q "$t" 2>/dev/null
    printf '%s' "$t"
}

assert_pointer_preview() {  # <target> <expected CLAUDE.md plan>
    local target="$1" output rc
    cp "$target/CLAUDE.md" "$SCRATCH/before-preview-claude-md"
    cp "$target/.gitignore" "$SCRATCH/before-preview-gitignore"
    output="$(bash "$INSTALL_SH" -y --dry-run "$target" 2>&1)"; rc=$?
    assert_eq "${target##*/}: preview exits 0" "0" "$rc"
    assert_contains "${target##*/}: preview reports pointer plan" "$output" "$target/CLAUDE.md ($2)"
    assert_bytes "${target##*/}: preview preserves CLAUDE.md" "$target/CLAUDE.md" "$SCRATCH/before-preview-claude-md"
    assert_bytes "${target##*/}: preview preserves .gitignore" "$target/.gitignore" "$SCRATCH/before-preview-gitignore"
}

# uninstall.sh bails early unless an install is present; these tests care only
# about the CLAUDE.md surgery, so fake the directory it looks for.
fake_installed() {  # <target>
    mkdir -p "$1/.claude/skills/repo"
}

# ===========================================================================
echo "install.sh / uninstall.sh CLAUDE.md marker suite"
echo "================================================"

# ---------------------------------------------------------------------------
echo ""
echo "-- install.sh update path: our END adjacent to another tool's BEGIN (repo#38) --"

T1="$(new_target adjacent-after)"
cat > "$T1/CLAUDE.md" <<'EOF'
Some intro content.

<!-- BEGIN REPO-SKILLS -->
OLD repo skills content line 1
removals. Managed by `install.sh` — edit outside the markers only.
<!-- END REPO-SKILLS --><!-- BEGIN LOOM ORCHESTRATION -->
This repository uses Loom for AI-powered development orchestration.
<!-- END LOOM ORCHESTRATION -->

Trailing prose that must survive.
EOF
cat > "$SCRATCH/expected-loom-tail" <<'EOF'
<!-- BEGIN LOOM ORCHESTRATION -->
This repository uses Loom for AI-powered development orchestration.
<!-- END LOOM ORCHESTRATION -->

Trailing prose that must survive.
EOF

OUT1="$(bash "$INSTALL_SH" -y "$T1" 2>&1)"; RC1=$?
BODY1="$(slurp "$T1/CLAUDE.md")"

assert_eq        "adjacent-after: install exits 0"                "0" "$RC1"
tail_from "$T1/CLAUDE.md" '<!-- BEGIN LOOM ORCHESTRATION -->' > "$SCRATCH/actual-loom-tail"
assert_bytes     "adjacent-after: Loom block + tail byte-identical" \
                 "$SCRATCH/actual-loom-tail" "$SCRATCH/expected-loom-tail"
assert_contains  "adjacent-after: content before the block survives" "$BODY1" "Some intro content."
assert_contains  "adjacent-after: block was refreshed"            "$BODY1" "Repo Skills](https://github.com/2AMLogic/repo) v$VERSION"
assert_not_contains "adjacent-after: stale block body is gone"    "$BODY1" "OLD repo skills content line 1"
assert_contains  "adjacent-after: adjacency preserved verbatim"   "$BODY1" '<!-- END REPO-SKILLS --><!-- BEGIN LOOM ORCHESTRATION -->'
assert_contains  "adjacent-after: reports the update"             "$OUT1" "Updated REPO-SKILLS block in CLAUDE.md"
assert_contains  "adjacent-after: reports a backup snapshot"      "$OUT1" "Backed up CLAUDE.md to "

# Re-running must be a no-op on the neighbour's block (idempotence).
BEFORE_RERUN="$(slurp "$T1/CLAUDE.md")"
bash "$INSTALL_SH" -y "$T1" >/dev/null 2>&1
assert_eq "adjacent-after: re-install is idempotent" "$BEFORE_RERUN" "$(slurp "$T1/CLAUDE.md")"

# ---------------------------------------------------------------------------
echo ""
echo "-- install.sh update path: another tool's END adjacent to our BEGIN --"

T2="$(new_target adjacent-before)"
cat > "$T2/CLAUDE.md" <<'EOF'
Preamble that must survive.

<!-- BEGIN LOOM ORCHESTRATION -->
This repository uses Loom for AI-powered development orchestration.
<!-- END LOOM ORCHESTRATION --><!-- BEGIN REPO-SKILLS -->
OLD repo skills content line 1
<!-- END REPO-SKILLS -->

Trailing prose that must survive.
EOF
# No trailing newline: head_through() stops at the marker itself.
printf '%s' 'Preamble that must survive.

<!-- BEGIN LOOM ORCHESTRATION -->
This repository uses Loom for AI-powered development orchestration.
<!-- END LOOM ORCHESTRATION -->' > "$SCRATCH/expected-loom-head"

OUT2="$(bash "$INSTALL_SH" -y "$T2" 2>&1)"; RC2=$?
BODY2="$(slurp "$T2/CLAUDE.md")"

assert_eq    "adjacent-before: install exits 0" "0" "$RC2"
head_through "$T2/CLAUDE.md" '<!-- END LOOM ORCHESTRATION -->' > "$SCRATCH/actual-loom-head"
assert_bytes "adjacent-before: preceding Loom block byte-identical" \
             "$SCRATCH/actual-loom-head" "$SCRATCH/expected-loom-head"
assert_contains     "adjacent-before: block was refreshed"     "$BODY2" "Repo Skills](https://github.com/2AMLogic/repo) v$VERSION"
assert_not_contains "adjacent-before: stale block body is gone" "$BODY2" "OLD repo skills content line 1"
assert_contains     "adjacent-before: trailing prose survives"  "$BODY2" "Trailing prose that must survive."
assert_contains     "adjacent-before: reports the update"       "$OUT2"  "Updated REPO-SKILLS block in CLAUDE.md"
assert_contains     "adjacent-before: adjacency preserved verbatim" "$BODY2" '<!-- END LOOM ORCHESTRATION --><!-- BEGIN REPO-SKILLS -->'

# ---------------------------------------------------------------------------
echo ""
echo "-- install.sh append path: no block yet, neighbour has no trailing newline --"

T3="$(new_target append-no-newline)"
printf '%s' 'Preamble.

<!-- BEGIN LOOM ORCHESTRATION -->
Loom content.
<!-- END LOOM ORCHESTRATION -->' > "$T3/CLAUDE.md"
BEFORE3="$(slurp "$T3/CLAUDE.md")"

OUT3="$(bash "$INSTALL_SH" -y "$T3" 2>&1)"; RC3=$?
BODY3="$(slurp "$T3/CLAUDE.md")"

assert_eq       "append: install exits 0" "0" "$RC3"
assert_contains "append: reports the append"     "$OUT3" "Appended REPO-SKILLS block to CLAUDE.md"
assert_eq       "append: existing content is a byte-identical prefix" \
                "$BEFORE3" "${BODY3:0:${#BEFORE3}}"
assert_contains "append: our BEGIN starts its own line" "$BODY3" "$(printf '\n<!-- BEGIN REPO-SKILLS -->')"
assert_not_contains "append: no adjacency created" "$BODY3" '<!-- END LOOM ORCHESTRATION --><!-- BEGIN REPO-SKILLS -->'

# A second install must take the update path and still leave Loom alone.
bash "$INSTALL_SH" -y "$T3" >/dev/null 2>&1
assert_eq "append: re-install keeps neighbour byte-identical" \
          "$BEFORE3" "$(head_through "$T3/CLAUDE.md" '<!-- END LOOM ORCHESTRATION -->')"

# ---------------------------------------------------------------------------
echo ""
echo "-- install.sh update path: non-adjacent common case unchanged --"

T4="$(new_target non-adjacent)"
cat > "$T4/CLAUDE.md" <<'EOF'
Project notes.

<!-- BEGIN REPO-SKILLS -->
OLD repo skills content line 1
<!-- END REPO-SKILLS -->

<!-- BEGIN LOOM ORCHESTRATION -->
Loom content.
<!-- END LOOM ORCHESTRATION -->
EOF
cat > "$SCRATCH/expected-nonadjacent-tail" <<'EOF'
<!-- BEGIN LOOM ORCHESTRATION -->
Loom content.
<!-- END LOOM ORCHESTRATION -->
EOF

OUT4="$(bash "$INSTALL_SH" -y "$T4" 2>&1)"; RC4=$?
BODY4="$(slurp "$T4/CLAUDE.md")"

assert_eq    "non-adjacent: install exits 0" "0" "$RC4"
tail_from "$T4/CLAUDE.md" '<!-- BEGIN LOOM ORCHESTRATION -->' > "$SCRATCH/actual-nonadjacent-tail"
assert_bytes "non-adjacent: neighbour block byte-identical" \
             "$SCRATCH/actual-nonadjacent-tail" "$SCRATCH/expected-nonadjacent-tail"
assert_contains     "non-adjacent: reports the update"      "$OUT4"  "Updated REPO-SKILLS block in CLAUDE.md"
assert_contains     "non-adjacent: preamble survives"       "$BODY4" "Project notes."
assert_contains     "non-adjacent: block was refreshed"     "$BODY4" "Repo Skills](https://github.com/2AMLogic/repo) v$VERSION"
assert_not_contains "non-adjacent: stale block body is gone" "$BODY4" "OLD repo skills content line 1"
assert_contains     "non-adjacent: markers keep their own lines" "$BODY4" "$(printf '\n<!-- END REPO-SKILLS -->\n')"

# ---------------------------------------------------------------------------
echo ""
echo "-- uninstall.sh: adjacency and common case --"

T5="$(new_target uninstall-adjacent)"
fake_installed "$T5"
cat > "$T5/CLAUDE.md" <<'EOF'
Some intro content.

<!-- BEGIN REPO-SKILLS -->
Repo skills pointer body.
<!-- END REPO-SKILLS --><!-- BEGIN LOOM ORCHESTRATION -->
This repository uses Loom for AI-powered development orchestration.
<!-- END LOOM ORCHESTRATION -->

Trailing prose that must survive.
EOF
cat > "$SCRATCH/expected-uninstall-adjacent" <<'EOF'
Some intro content.

<!-- BEGIN LOOM ORCHESTRATION -->
This repository uses Loom for AI-powered development orchestration.
<!-- END LOOM ORCHESTRATION -->

Trailing prose that must survive.
EOF

OUT5="$(bash "$UNINSTALL_SH" -y "$T5" 2>&1)"; RC5=$?
assert_eq    "uninstall adjacent: exits 0" "0" "$RC5"
assert_bytes "uninstall adjacent: everything but our block survives byte-identical" \
             "$T5/CLAUDE.md" "$SCRATCH/expected-uninstall-adjacent"
assert_contains "uninstall adjacent: reports removal" "$OUT5" "Removed REPO-SKILLS block from CLAUDE.md"

T6="$(new_target uninstall-non-adjacent)"
fake_installed "$T6"
cat > "$T6/CLAUDE.md" <<'EOF'
Project notes.

<!-- BEGIN REPO-SKILLS -->
Repo skills pointer body.
<!-- END REPO-SKILLS -->

<!-- BEGIN LOOM ORCHESTRATION -->
Loom content.
<!-- END LOOM ORCHESTRATION -->
EOF
cat > "$SCRATCH/expected-uninstall-non-adjacent" <<'EOF'
Project notes.


<!-- BEGIN LOOM ORCHESTRATION -->
Loom content.
<!-- END LOOM ORCHESTRATION -->
EOF

bash "$UNINSTALL_SH" -y "$T6" >/dev/null 2>&1
assert_bytes "uninstall non-adjacent: whole-line removal (historical behavior)" \
             "$T6/CLAUDE.md" "$SCRATCH/expected-uninstall-non-adjacent"

# ---------------------------------------------------------------------------
echo ""
echo "-- install.sh reconcile_orphaned_block (gitignored destination) --"

T7="$(new_target reconcile-adjacent)"
printf '%s\n' '.claude/' > "$T7/.gitignore"
cat > "$T7/CLAUDE.md" <<'EOF'
Some intro content.

<!-- BEGIN REPO-SKILLS -->
Stale pointer body from an earlier install.
<!-- END REPO-SKILLS --><!-- BEGIN LOOM ORCHESTRATION -->
This repository uses Loom for AI-powered development orchestration.
<!-- END LOOM ORCHESTRATION -->

Trailing prose that must survive.
EOF

assert_pointer_preview "$T7" "pointer skipped — destination gitignored; existing REPO-SKILLS block is orphaned/stale — would offer removal"
OUT7="$(bash "$INSTALL_SH" -y "$T7" 2>&1)"; RC7=$?
assert_eq    "reconcile adjacent: install exits 0" "0" "$RC7"
assert_contains "reconcile adjacent: reports orphan removal" "$OUT7" "Removed orphaned REPO-SKILLS block from CLAUDE.md"
assert_bytes "reconcile adjacent: neighbour + tail survive byte-identical" \
             "$T7/CLAUDE.md" "$SCRATCH/expected-uninstall-adjacent"

T8="$(new_target reconcile-non-adjacent)"
printf '%s\n' '.claude/' > "$T8/.gitignore"
cat > "$T8/CLAUDE.md" <<'EOF'
Project notes.

<!-- BEGIN REPO-SKILLS -->
Stale pointer body from an earlier install.
<!-- END REPO-SKILLS -->

<!-- BEGIN LOOM ORCHESTRATION -->
Loom content.
<!-- END LOOM ORCHESTRATION -->
EOF

bash "$INSTALL_SH" -y "$T8" >/dev/null 2>&1
assert_bytes "reconcile non-adjacent: whole-line removal (historical behavior)" \
             "$T8/CLAUDE.md" "$SCRATCH/expected-uninstall-non-adjacent"

# ---------------------------------------------------------------------------
echo ""
echo "-- install.sh gitignore gate: the pointer block is skipped only when commands/ is ignored --"

# Mixed state (repo#51): commands/ tracked via a negation, skills/ still ignored.
# The pointer advertises the /repo:* commands, which ARE committed here, so the
# block MUST be written. An earlier OR'd probe (commands OR skills) wrongly
# skipped it because skills/ is ignored.
T12="$(new_target gitignore-mixed-commands-tracked)"
printf '%s\n' '.claude/*' '!.claude/commands/' > "$T12/.gitignore"
cat > "$T12/CLAUDE.md" <<'EOF'
Project notes.

<!-- BEGIN LOOM ORCHESTRATION -->
Loom content.
<!-- END LOOM ORCHESTRATION -->
EOF

# Sanity-check the fixture reproduces the reported split state before asserting
# on install behavior: commands/ negated back in, skills/ still ignored.
assert_eq       "gitignore mixed: commands/ is NOT ignored (negation resolved)" \
                "1" "$(git -C "$T12" check-ignore -q .claude/commands/repo/help.md; echo $?)"
assert_eq       "gitignore mixed: skills/ IS ignored" \
                "0" "$(git -C "$T12" check-ignore -q .claude/skills/repo; echo $?)"

assert_pointer_preview "$T12" "marker-bounded REPO-SKILLS block"
OUT12="$(bash "$INSTALL_SH" -y "$T12" 2>&1)"; RC12=$?
BODY12="$(slurp "$T12/CLAUDE.md")"
assert_eq       "gitignore mixed: install exits 0" "0" "$RC12"
assert_not_contains "gitignore mixed: does NOT skip the pointer block" \
                "$OUT12" "skipping the CLAUDE.md pointer block"
assert_contains "gitignore mixed: reports the append"     "$OUT12" "Appended REPO-SKILLS block to CLAUDE.md"
assert_contains "gitignore mixed: REPO-SKILLS block IS written" \
                "$BODY12" "<!-- BEGIN REPO-SKILLS -->"

# Fully gitignored (`.claude/`): commands/ is machine-local, so a committed
# pointer would advertise uncommitted command files. The block MUST be skipped.
T13="$(new_target gitignore-fully-ignored)"
printf '%s\n' '.claude/' > "$T13/.gitignore"
cat > "$T13/CLAUDE.md" <<'EOF'
Project notes.

<!-- BEGIN LOOM ORCHESTRATION -->
Loom content.
<!-- END LOOM ORCHESTRATION -->
EOF
BEFORE13="$(slurp "$T13/CLAUDE.md")"

OUT13="$(bash "$INSTALL_SH" -y "$T13" 2>&1)"; RC13=$?
BODY13="$(slurp "$T13/CLAUDE.md")"
assert_eq       "gitignore fully: install exits 0" "0" "$RC13"
assert_contains "gitignore fully: skips the pointer block" \
                "$OUT13" "skipping the CLAUDE.md pointer block"
assert_not_contains "gitignore fully: no REPO-SKILLS block written" \
                "$BODY13" "<!-- BEGIN REPO-SKILLS -->"
assert_eq       "gitignore fully: CLAUDE.md untouched" "$BEFORE13" "$BODY13"

# A file-only rule leaves both parent directories visible.
file_only_target="$(new_target gitignore-command-file)"
printf '%s\n' '.claude/commands/repo/help.md' > "$file_only_target/.gitignore"
printf '%s\n' 'Project notes.' > "$file_only_target/CLAUDE.md"
assert_pointer_preview "$file_only_target" "skipped — install destination is gitignored"
file_only_output="$(bash "$INSTALL_SH" -y "$file_only_target" 2>&1)"; file_only_rc=$?
assert_eq "gitignore command file: install exits 0" "0" "$file_only_rc"
assert_contains "gitignore command file: install skips the pointer" "$file_only_output" "skipping the CLAUDE.md pointer block"
assert_eq "gitignore command file: install leaves the project notes alone" "Project notes." "$(slurp "$file_only_target/CLAUDE.md")"

# ---------------------------------------------------------------------------
echo ""
echo "-- guard: unresolvable marker layouts are refused, never guessed --"

T9="$(new_target guard-unterminated)"
cat > "$T9/CLAUDE.md" <<'EOF'
Project notes.

<!-- BEGIN REPO-SKILLS -->
Someone deleted the end marker by hand.

<!-- BEGIN LOOM ORCHESTRATION -->
Loom content.
<!-- END LOOM ORCHESTRATION -->
EOF
BEFORE9="$(slurp "$T9/CLAUDE.md")"

OUT9="$(bash "$INSTALL_SH" -y "$T9" 2>&1)"; RC9=$?
assert_eq       "guard unterminated: install exits non-zero" "1" "$RC9"
assert_contains "guard unterminated: warning names the file" "$OUT9" "$T9/CLAUDE.md"
assert_contains "guard unterminated: explains the refusal"   "$OUT9" "Refusing to update the REPO-SKILLS block"
assert_not_contains "guard unterminated: never claims success" "$OUT9" "Updated REPO-SKILLS block in CLAUDE.md"
assert_eq       "guard unterminated: CLAUDE.md untouched" "$BEFORE9" "$(slurp "$T9/CLAUDE.md")"

T10="$(new_target guard-duplicate)"
cat > "$T10/CLAUDE.md" <<'EOF'
Project notes.

<!-- BEGIN REPO-SKILLS -->
First block.
<!-- END REPO-SKILLS -->

<!-- BEGIN REPO-SKILLS -->
Second block from a botched merge.
<!-- END REPO-SKILLS -->
EOF
BEFORE10="$(slurp "$T10/CLAUDE.md")"

OUT10="$(bash "$INSTALL_SH" -y "$T10" 2>&1)"; RC10=$?
assert_eq       "guard duplicate: install exits non-zero" "1" "$RC10"
assert_contains "guard duplicate: reports the occurrence count" "$OUT10" "found 2 occurrences"
assert_eq       "guard duplicate: CLAUDE.md untouched" "$BEFORE10" "$(slurp "$T10/CLAUDE.md")"

T11="$(new_target guard-uninstall)"
fake_installed "$T11"
cat > "$T11/CLAUDE.md" <<'EOF'
Project notes.

<!-- BEGIN REPO-SKILLS -->
Someone deleted the end marker by hand.

<!-- BEGIN LOOM ORCHESTRATION -->
Loom content.
<!-- END LOOM ORCHESTRATION -->
EOF
BEFORE11="$(slurp "$T11/CLAUDE.md")"

OUT11="$(bash "$UNINSTALL_SH" -y "$T11" 2>&1)"; RC11=$?
assert_eq       "guard uninstall: exits 0 (removal skipped, not fatal)" "0" "$RC11"
assert_contains "guard uninstall: warning names the file" "$OUT11" "$T11/CLAUDE.md"
assert_not_contains "guard uninstall: never claims removal" "$OUT11" "Removed REPO-SKILLS block from CLAUDE.md"
assert_eq       "guard uninstall: CLAUDE.md untouched" "$BEFORE11" "$(slurp "$T11/CLAUDE.md")"

# A NUL byte (repo#1698). Bash cannot hold one, and the library used to read
# the file through `$(cat …)`, which drops them: an install wrote the file back
# a byte short and reported success. `slurp` drops the byte the same way, so
# every check here compares the files themselves.
TN="$(new_target guard-nul)"
printf 'Project notes.\n\n<!-- BEGIN REPO-SKILLS -->\nOLD body\n<!-- END REPO-SKILLS -->\n\nA\0B\n' > "$TN/CLAUDE.md"
cp "$TN/CLAUDE.md" "$SCRATCH/expected-guard-nul"

OUTN="$(bash "$INSTALL_SH" -y "$TN" 2>&1)"; RCN=$?
assert_eq          "guard NUL: install exits non-zero" "1" "$RCN"
assert_contains    "guard NUL: names the file and the byte" "$OUTN" "$TN/CLAUDE.md contains a NUL byte"
assert_not_contains "guard NUL: never claims success" "$OUTN" "Updated REPO-SKILLS block in CLAUDE.md"
assert_bytes       "guard NUL: CLAUDE.md byte-identical" "$TN/CLAUDE.md" "$SCRATCH/expected-guard-nul"

TN2="$(new_target guard-nul-uninstall)"
fake_installed "$TN2"
printf 'Project notes.\n\n<!-- BEGIN REPO-SKILLS -->\nOLD body\0\n<!-- END REPO-SKILLS -->\n\nOutro.\n' > "$TN2/CLAUDE.md"
cp "$TN2/CLAUDE.md" "$SCRATCH/expected-guard-nul-uninstall"

OUTN2="$(bash "$UNINSTALL_SH" -y "$TN2" 2>&1)"; RCN2=$?
assert_eq          "guard NUL uninstall: exits 0 (removal skipped, not fatal)" "0" "$RCN2"
assert_contains    "guard NUL uninstall: warning names the file and the byte" "$OUTN2" "CLAUDE.md contains a NUL byte"
assert_not_contains "guard NUL uninstall: never claims removal" "$OUTN2" "Removed REPO-SKILLS block from CLAUDE.md"
assert_bytes       "guard NUL uninstall: CLAUDE.md byte-identical" "$TN2/CLAUDE.md" "$SCRATCH/expected-guard-nul-uninstall"

# ---------------------------------------------------------------------------
echo ""
echo "-- install.sh update path: CLAUDE.md is a symlink to AGENTS.md (2AMLogic/2am#4508) --"

TS="$(new_target symlinked)"
cat > "$TS/AGENTS.md" <<'EOF'
Agent instructions.

<!-- BEGIN REPO-SKILLS -->
OLD repo skills content
<!-- END REPO-SKILLS -->

Trailing prose.
EOF
ln -s AGENTS.md "$TS/CLAUDE.md"
OUTS="$(bash "$INSTALL_SH" -y "$TS" 2>&1)"; RCS=$?
assert_eq       "symlinked: install exits 0" "0" "$RCS"
if [[ -L "$TS/CLAUDE.md" && "$(readlink "$TS/CLAUDE.md")" == "AGENTS.md" ]]; then
    ok "symlinked: CLAUDE.md is still a symlink to AGENTS.md"
else
    no "symlinked: CLAUDE.md is still a symlink to AGENTS.md" "$(ls -l "$TS/CLAUDE.md")"
fi
BODYS="$(slurp "$TS/AGENTS.md")"
assert_contains "symlinked: the block was refreshed in the link target" "$BODYS" "Repo Skills](https://github.com/2AMLogic/repo) v$VERSION"
assert_not_contains "symlinked: stale block body is gone from the target" "$BODYS" "OLD repo skills content"
assert_contains "symlinked: content outside the block survives" "$BODYS" "Trailing prose."

# ---------------------------------------------------------------------------
echo ""
echo "-- claude_md_block_rewrite: link chains it refuses, and the file mode it keeps --"

# Run the rewrite in a subshell so the library's globals stay out of this
# script. Prints "<rc>|<error>" so a test can check both.
lib_rewrite() {  # <file> [block-file]
    (
        # shellcheck source=/dev/null
        source "$REPO_ROOT/lib/claude-md-block.sh"
        claude_md_block_rewrite "$1" "<!-- BEGIN REPO-SKILLS -->" "<!-- END REPO-SKILLS -->" ${2:+"$2"}
        printf '%s|%s' "$?" "$CLAUDE_MD_BLOCK_ERROR"
    )
}
mode_of() {  # <file> -> its permission string, e.g. -rw-r--r--
    # `ls -l` rather than `stat`, whose flags differ between BSD and GNU.
    # shellcheck disable=SC2012
    ls -lL "$1" | awk '{print substr($1, 1, 10)}'
}
BLOCKFILE="$SCRATCH/lib-block.md"
printf '<!-- BEGIN REPO-SKILLS -->\nNEW body\n<!-- END REPO-SKILLS -->\n' > "$BLOCKFILE"
make_marked() {  # <file>
    printf 'Intro.\n\n<!-- BEGIN REPO-SKILLS -->\nOLD body\n<!-- END REPO-SKILLS -->\n\nOutro.\n' > "$1"
}

# A two-link loop is refused, and nothing is written.
TL="$(new_target link-loop)"
ln -s b.md "$TL/a.md"
ln -s a.md "$TL/b.md"
ln -s a.md "$TL/CLAUDE.md"
RL="$(lib_rewrite "$TL/CLAUDE.md" "$BLOCKFILE")"
assert_eq       "link loop: rewrite refuses (rc 1)" "1" "${RL%%|*}"
assert_contains "link loop: error names the chain" "${RL#*|}" "symlink chain too deep (or looping)"
if [[ -L "$TL/CLAUDE.md" && -L "$TL/a.md" && -L "$TL/b.md" ]]; then
    ok "link loop: every link is left as it was"
else
    no "link loop: every link is left as it was" "$(ls -l "$TL")"
fi

# Eight hops resolve; a ninth is refused with the target untouched.
TD="$(new_target link-depth)"
make_marked "$TD/REAL.md"
ln -s REAL.md "$TD/h1"
for i in 2 3 4 5 6 7 8 9; do ln -s "h$((i - 1))" "$TD/h$i"; done
BEFORED="$(slurp "$TD/REAL.md")"
RD9="$(lib_rewrite "$TD/h9" "$BLOCKFILE")"
assert_eq       "9 hops: rewrite refuses (rc 1)" "1" "${RD9%%|*}"
assert_contains "9 hops: error names the chain" "${RD9#*|}" "symlink chain too deep (or looping)"
assert_eq       "9 hops: target is byte-for-byte untouched" "$BEFORED" "$(slurp "$TD/REAL.md")"
RD8="$(lib_rewrite "$TD/h8" "$BLOCKFILE")"
assert_eq       "8 hops: rewrite succeeds" "0|" "$RD8"
assert_contains "8 hops: the target got the new block" "$(slurp "$TD/REAL.md")" "NEW body"
if [[ -L "$TD/h8" && -L "$TD/h1" ]]; then
    ok "8 hops: the chain is still links"
else
    no "8 hops: the chain is still links" "$(ls -l "$TD")"
fi

# The rewrite keeps the target's mode: a bare mktemp file is 0600, and the
# rename used to carry that onto the link target and onto a plain CLAUDE.md.
TM="$(new_target mode-kept)"
make_marked "$TM/AGENTS.md"
chmod 644 "$TM/AGENTS.md"
ln -s AGENTS.md "$TM/CLAUDE.md"
RM1="$(lib_rewrite "$TM/CLAUDE.md" "$BLOCKFILE")"
assert_eq "mode: rewrite through the link succeeds" "0|" "$RM1"
assert_eq "mode: link target keeps 0644" "-rw-r--r--" "$(mode_of "$TM/AGENTS.md")"
make_marked "$TM/PLAIN.md"
chmod 664 "$TM/PLAIN.md"
RM2="$(lib_rewrite "$TM/PLAIN.md")"
assert_eq "mode: removal from a plain file succeeds" "0|" "$RM2"
assert_eq "mode: plain file keeps 0664" "-rw-rw-r--" "$(mode_of "$TM/PLAIN.md")"
LEFT="$(find "$TM" -name '.*.md.*' -print)"
assert_eq "mode: no temporary file is left next to the target" "" "$LEFT"

# ---------------------------------------------------------------------------
echo ""
echo "-- claude_md_block_rewrite: a file it cannot hold intact is refused, never written short (repo#1698) --"

# The NUL byte is refused wherever it sits, and the file is left byte-identical.
TLN="$(new_target lib-nul)"
printf 'A\0B\n\n<!-- BEGIN REPO-SKILLS -->\nOLD body\n<!-- END REPO-SKILLS -->\n' > "$TLN/before.md"
printf '<!-- BEGIN REPO-SKILLS -->\nOLD\0body\n<!-- END REPO-SKILLS -->\n' > "$TLN/inside.md"
printf '<!-- BEGIN REPO-SKILLS -->\nOLD body\n<!-- END REPO-SKILLS -->\nA\0B\n' > "$TLN/after.md"
for where in before inside after; do
    cp "$TLN/$where.md" "$SCRATCH/expected-lib-nul-$where"
    RWN="$(lib_rewrite "$TLN/$where.md" "$BLOCKFILE")"
    assert_eq       "lib NUL $where: rewrite refuses (rc 1)" "1" "${RWN%%|*}"
    assert_contains "lib NUL $where: error names the byte" "${RWN#*|}" "contains a NUL byte"
    assert_bytes    "lib NUL $where: the file is byte-identical" "$TLN/$where.md" "$SCRATCH/expected-lib-nul-$where"
done

# The replacement block is read the same way: a NUL there is an error, not an
# empty body that quietly removes the block instead of replacing it.
NULBLOCK="$SCRATCH/nul-block.md"
printf '<!-- BEGIN REPO-SKILLS -->\nNEW\0body\n<!-- END REPO-SKILLS -->\n' > "$NULBLOCK"
make_marked "$TLN/block.md"
cp "$TLN/block.md" "$SCRATCH/expected-lib-nul-block"
RWB="$(lib_rewrite "$TLN/block.md" "$NULBLOCK")"
assert_eq       "lib NUL block file: rewrite refuses (rc 1)" "1" "${RWB%%|*}"
assert_contains "lib NUL block file: error names the block file" "${RWB#*|}" "nul-block.md contains a NUL byte"
assert_bytes    "lib NUL block file: the target is byte-identical" "$TLN/block.md" "$SCRATCH/expected-lib-nul-block"

# The file is read once, with the `read` builtin, and the rewrite slices that
# text. A second read through `cat` used to lose the notes around the block
# whenever it failed. With a `cat` that refuses everything on PATH, both the
# replacement and the removal still go through byte for byte.
FAKEBIN="$SCRATCH/no-cat"
mkdir -p "$FAKEBIN"
printf '#!/usr/bin/env bash\necho "cat: refusing $*" >&2\nexit 1\n' > "$FAKEBIN/cat"
chmod +x "$FAKEBIN/cat"
make_marked "$TLN/replace.md"
printf 'Intro.\n\n<!-- BEGIN REPO-SKILLS -->\nNEW body\n<!-- END REPO-SKILLS -->\n\nOutro.\n' > "$SCRATCH/expected-lib-replace"
RWR="$(PATH="$FAKEBIN:$PATH" lib_rewrite "$TLN/replace.md" "$BLOCKFILE")"
assert_eq    "no cat: replacement through a failing cat succeeds" "0|" "$RWR"
assert_bytes "no cat: notes on both sides of the block survive" "$TLN/replace.md" "$SCRATCH/expected-lib-replace"
make_marked "$TLN/remove.md"
printf 'Intro.\n\n\nOutro.\n' > "$SCRATCH/expected-lib-remove"
RWM="$(PATH="$FAKEBIN:$PATH" lib_rewrite "$TLN/remove.md")"
assert_eq    "no cat: removal through a failing cat succeeds" "0|" "$RWM"
assert_bytes "no cat: notes on both sides of the block survive" "$TLN/remove.md" "$SCRATCH/expected-lib-remove"

# The count runs over the whole text now and still counts occurrences rather
# than matching lines: two END markers sharing a line are two, as before.
TDA="$(new_target lib-adjacent-count)"
printf '<!-- BEGIN REPO-SKILLS --><!-- END REPO-SKILLS --><!-- END REPO-SKILLS -->\n' > "$TDA/one.md"
RDA="$(lib_rewrite "$TDA/one.md" "$BLOCKFILE")"
assert_eq       "adjacent count: two END markers on one line are refused" "1" "${RDA%%|*}"
assert_contains "adjacent count: the count is two, not one matching line" "${RDA#*|}" "found 2 occurrences"

# Bytes that are not valid UTF-8 are still bytes. In a UTF-8 locale bash 5.2's
# `read` drops one of two \x01 after an incomplete sequence, so the intact file
# was refused as a short read.
printf 'a\303\001\001b\n<!-- BEGIN REPO-SKILLS -->\nOLD body\n<!-- END REPO-SKILLS -->\nc\303\001\001d\n' > "$TLN/bytes.md"
printf 'a\303\001\001b\n<!-- BEGIN REPO-SKILLS -->\nNEW body\n<!-- END REPO-SKILLS -->\nc\303\001\001d\n' > "$SCRATCH/expected-lib-bytes"
RWU="$(LC_ALL=en_US.UTF-8 lib_rewrite "$TLN/bytes.md" "$BLOCKFILE" 2>/dev/null)"
assert_eq    "invalid UTF-8: the rewrite goes through" "0|" "$RWU"
assert_bytes "invalid UTF-8: every byte around the block survives" "$TLN/bytes.md" "$SCRATCH/expected-lib-bytes"

# ---------------------------------------------------------------------------
echo ""
echo "-- claude_md_block_rewrite: a save made during the rewrite is never overwritten --"

# The text written back comes from one early read, so a note saved after it
# would vanish in the rename. Saving from a `cp` shim, as the last staging step
# runs, makes the interleaving independent of machine speed and file size.
TCS="$(new_target concurrent-save)"
EDITBIN="$SCRATCH/editor-cp"
mkdir -p "$EDITBIN"
cat > "$EDITBIN/cp" <<'SH'
#!/usr/bin/env bash
"$REAL_CP" "$@" || exit 1
if [[ "$1" == -p ]]; then printf 'later note\n' >> "$EDITED_FILE" || exit 1; fi
SH
chmod +x "$EDITBIN/cp"
REAL_CP="$(command -v cp)"
make_marked "$SCRATCH/expected-concurrent"
printf 'later note\n' >> "$SCRATCH/expected-concurrent"
make_marked "$TCS/plain.md"
make_marked "$TCS/removed.md"
make_marked "$TCS/AGENTS.md"
ln -s AGENTS.md "$TCS/linked.md"
for spec in "plain:plain:$BLOCKFILE" "removed:removed:" "linked:AGENTS:$BLOCKFILE"; do
    name="${spec%%:*}"; real="${spec#*:}"; blk="${real#*:}"; real="$TCS/${real%%:*}.md"
    RCSV="$(REAL_CP="$REAL_CP" EDITED_FILE="$real" PATH="$EDITBIN:$PATH" \
            lib_rewrite "$TCS/$name.md" "$blk")"
    assert_eq       "concurrent save, $name: rewrite refuses (rc 1)" "1" "${RCSV%%|*}"
    assert_contains "concurrent save, $name: error names the conflict" "${RCSV#*|}" "changed while it was being rewritten"
    assert_bytes    "concurrent save, $name: the note and the old block survive" "$real" "$SCRATCH/expected-concurrent"
done
if [[ -L "$TCS/linked.md" ]]; then
    ok "concurrent save, linked: the link is still a link"
else
    no "concurrent save, linked: the link is still a link" "$(ls -l "$TCS")"
fi
LEFTC="$(find "$TCS" -name '.*.md.*' -print)"
assert_eq "concurrent save: no temporary file is left next to the target" "" "$LEFTC"

# ---------------------------------------------------------------------------
echo ""
echo "-- nocasematch: a marker in the wrong case is not a marker --"

# Pattern substitution honors nocasematch and the slicing does not. Counting a
# lower-case marker that the slicing then cannot find wrote the notes twice.
TNC="$(new_target nocasematch)"
printf 'Intro\n<!-- BEGIN REPO-SKILLS -->\nOLD body\n<!-- end repo-skills -->\nOutro\n' > "$TNC/end.md"
printf 'Intro\n<!-- begin repo-skills -->\nOLD body\n<!-- END REPO-SKILLS -->\nOutro\n' > "$TNC/begin.md"
for which in begin end; do
    cp "$TNC/$which.md" "$SCRATCH/expected-nocase-$which"
    RNC="$(shopt -s nocasematch; lib_rewrite "$TNC/$which.md" "$BLOCKFILE")"
    assert_eq       "nocasematch $which: rewrite refuses (rc 1)" "1" "${RNC%%|*}"
    assert_contains "nocasematch $which: no exact marker is counted" "${RNC#*|}" "found 0 occurrences"
    assert_bytes    "nocasematch $which: the file is byte-identical" "$TNC/$which.md" "$SCRATCH/expected-nocase-$which"
done

# A lower-case marker in the notes is plain text, and the caller's option is
# still set after the rewrite.
printf 'Ends with <!-- end repo-skills -->\n<!-- BEGIN REPO-SKILLS -->\nOLD body\n<!-- END REPO-SKILLS -->\nOutro\n' > "$TNC/prose.md"
printf 'Ends with <!-- end repo-skills -->\n<!-- BEGIN REPO-SKILLS -->\nNEW body\n<!-- END REPO-SKILLS -->\nOutro\n' > "$SCRATCH/expected-nocase-prose"
RNP="$(shopt -s nocasematch
       # shellcheck source=/dev/null
       source "$REPO_ROOT/lib/claude-md-block.sh"
       claude_md_block_rewrite "$TNC/prose.md" "<!-- BEGIN REPO-SKILLS -->" "<!-- END REPO-SKILLS -->" "$BLOCKFILE"
       rc=$?
       if shopt -q nocasematch; then printf '%s|on' "$rc"; else printf '%s|off' "$rc"; fi)"
assert_eq    "nocasematch prose: rewrite succeeds and leaves the option on" "0|on" "$RNP"
assert_bytes "nocasematch prose: the lower-case marker is kept as text" "$TNC/prose.md" "$SCRATCH/expected-nocase-prose"

# The same malformed layout through the two scripts that own a marker block.
cp "$TNC/end.md" "$TNC/CLAUDE.md"
OUTNC="$(bash -O nocasematch "$INSTALL_SH" -y "$TNC" 2>&1)"; RCNC=$?
assert_eq       "nocasematch: install exits non-zero" "1" "$RCNC"
assert_contains "nocasematch: install reports the missing end marker" "$OUTNC" "found 0 occurrences of '<!-- END REPO-SKILLS -->'"
assert_bytes    "nocasematch: install leaves CLAUDE.md byte-identical" "$TNC/CLAUDE.md" "$SCRATCH/expected-nocase-end"
fake_installed "$TNC"
OUTNU="$(bash -O nocasematch "$UNINSTALL_SH" -y "$TNC" 2>&1)"
assert_not_contains "nocasematch: uninstall never claims removal" "$OUTNU" "Removed REPO-SKILLS block from CLAUDE.md"
assert_bytes    "nocasematch: uninstall leaves CLAUDE.md byte-identical" "$TNC/CLAUDE.md" "$SCRATCH/expected-nocase-end"

# ---------------------------------------------------------------------------
echo ""
echo "-- claude_md_block_rewrite: a marker count that fails is refused, never read as zero --"

# The counter runs in a subshell, which can die (out of memory, no process left
# to fork) before it prints. Nothing printed used to compare equal to zero, so
# the order check passed on reversed markers and the rewrite wrote the text
# between them twice. Each case fails one of the three counts; `order-silent`
# prints nothing but reports success.
TCF="$(new_target count-fails)"
REVERSED="$SCRATCH/expected-count-fails"
printf 'Intro\n<!-- END REPO-SKILLS -->\nMIDDLE NOTE\n<!-- BEGIN REPO-SKILLS -->\nOutro\n' > "$REVERSED"
rewrite_with_failing_count() {  # <begin|end|order|order-silent> <file> [block-file]
    (
        # shellcheck source=/dev/null
        source "$REPO_ROOT/lib/claude-md-block.sh"
        eval "real$(declare -f _claude_md_count)"
        FAILING="$1"
        # shellcheck disable=SC2317  # called by the sourced library
        _claude_md_count() {
            local which=order
            if [[ "$2" == *BEGIN* ]]; then which=begin
            elif [[ "$1" == *"<!-- BEGIN REPO-SKILLS -->"* ]]; then which=end; fi
            [[ "$FAILING" == "$which-silent" ]] && return 0
            [[ "$FAILING" == "$which" ]] && return 1
            real_claude_md_count "$@"
        }
        claude_md_block_rewrite "$2" "<!-- BEGIN REPO-SKILLS -->" "<!-- END REPO-SKILLS -->" "${3:-}"
        printf '%s|%s' "$?" "$CLAUDE_MD_BLOCK_ERROR"
    )
}
for which in begin end order order-silent; do
    for op in replace remove; do
        cp "$REVERSED" "$TCF/$which-$op.md"
        blk=""; [[ "$op" == replace ]] && blk="$BLOCKFILE"
        RCF="$(rewrite_with_failing_count "$which" "$TCF/$which-$op.md" "$blk")"
        assert_eq    "failed $which count, $op: rewrite refuses (rc 1)" "1" "${RCF%%|*}"
        assert_bytes "failed $which count, $op: the file is byte-identical" "$TCF/$which-$op.md" "$REVERSED"
        [[ "$which" == order-silent ]] && continue
        assert_contains "failed $which count, $op: error says the count failed" "${RCF#*|}" "could not count the markers"
    done
done
# With no count failing, the same wrapper reports the real problem, so the cases
# above are refused for the failure and not by the wrapper itself.
cp "$REVERSED" "$TCF/none.md"
RCF="$(rewrite_with_failing_count none "$TCF/none.md" "$BLOCKFILE")"
assert_contains "no failed count: reversed markers are named as such" "$RCF" "markers are out of order"

# ---------------------------------------------------------------------------
echo ""
echo "-- claude_md_block_rewrite: legacy Repo Skills link in the block body (#870) --"

# A pre-move consumer script renders the replacement block with the old owner
# in its Repo Skills link; the library rewrites that link to the current owner
# inside the markers only. The substitution's pattern opens with `[`, so its
# quoting is load-bearing: unquoted, bash reads it as a bracket expression and
# silently matches nothing. This fixture lives here (not only in the Linux-only
# resync suite) because this suite runs on the macOS bash-3.2 CI job, which is
# the measurement that the quoting holds on 3.2.
#
# The legacy owner is assembled from parts, as the library does, so the
# stale-owner-slug guard does not flag this test.
LEGACY_OWNER="rj""walters"
LEGACY_LINK="[Repo Skills](https://github.com/${LEGACY_OWNER}/repo)"
CURRENT_LINK="[Repo Skills](https://github.com/2AMLogic/repo)"

TLG="$(new_target legacy-link)"
LEGACY_BLOCK="$SCRATCH/legacy-block.md"
printf '<!-- BEGIN REPO-SKILLS -->\nInstalled by %s v0.0.0.\n<!-- END REPO-SKILLS -->\n' \
    "$LEGACY_LINK" > "$LEGACY_BLOCK"
printf 'Intro naming %s historically.\n\n<!-- BEGIN REPO-SKILLS -->\nOLD body\n<!-- END REPO-SKILLS -->\n\nOutro.\n' \
    "$LEGACY_LINK" > "$TLG/CLAUDE.md"
RLG="$(lib_rewrite "$TLG/CLAUDE.md" "$LEGACY_BLOCK")"
assert_eq "legacy link: rewrite succeeds" "0|" "$RLG"
BODYLG="$(slurp "$TLG/CLAUDE.md")"
BLOCKLG="$(tail_from "$TLG/CLAUDE.md" "<!-- BEGIN REPO-SKILLS -->")"
BLOCKLG="${BLOCKLG%%"<!-- END REPO-SKILLS -->"*}"
OUTSIDELG="${BODYLG%%"<!-- BEGIN REPO-SKILLS -->"*}"
assert_contains     "legacy link: block carries the current link" "$BLOCKLG" "Installed by $CURRENT_LINK v0.0.0."
assert_not_contains "legacy link: no legacy link left inside the markers" "$BLOCKLG" "$LEGACY_LINK"
assert_not_contains "legacy link: stale block body is gone" "$BODYLG" "OLD body"
assert_contains     "legacy link: legacy link outside the markers is verbatim" \
    "$OUTSIDELG" "Intro naming $LEGACY_LINK historically."
assert_contains     "legacy link: content after the block survives" "$BODYLG" "Outro."

# Idempotent: a block already carrying the current link is written unchanged,
# and a second pass leaves the file byte-identical.
CURRENT_BLOCK="$SCRATCH/current-block.md"
printf '<!-- BEGIN REPO-SKILLS -->\nInstalled by %s v0.0.0.\n<!-- END REPO-SKILLS -->\n' \
    "$CURRENT_LINK" > "$CURRENT_BLOCK"
RLG2="$(lib_rewrite "$TLG/CLAUDE.md" "$CURRENT_BLOCK")"
assert_eq "legacy link: rewrite with the current link succeeds" "0|" "$RLG2"
assert_eq "legacy link: current-link block matches the corrected legacy one" \
    "$BODYLG" "$(slurp "$TLG/CLAUDE.md")"
cp "$TLG/CLAUDE.md" "$SCRATCH/legacy-link-before.md"
RLG3="$(lib_rewrite "$TLG/CLAUDE.md" "$CURRENT_BLOCK")"
assert_eq    "legacy link: second current-link pass succeeds" "0|" "$RLG3"
assert_bytes "legacy link: second pass is byte-identical" \
    "$TLG/CLAUDE.md" "$SCRATCH/legacy-link-before.md"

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
