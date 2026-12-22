#!/usr/bin/env bash
# Regression suite for the .gitignore side of uninstall.sh
# (lib/gitignore-rules.sh, repo#1438).
#
# Usage: ./hooks/repo/tests/test-uninstall-gitignore-rules.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like test-install-claude-md-markers.sh next door: pure bash, no
# test framework, PASS/FAIL counters and a summary block.
#
# The bug under test (repo#1438): uninstall.sh removed the tool's entries from
# .claude/settings.json and CLAUDE.md and left every rule install.sh had added
# to .gitignore. After a copy install that is two stale rules; after a --dev
# install it is `.claude/`, which goes on hiding the consumer's OWN files under
# that directory from `git status`.
#
# The contract asserted below:
#   - copy and --dev round trips preserve the consumer's rules, including the
#     newline install.sh supplies when appending to an unterminated last line
#   - a rule is the installer's only when the installer's own `# Repo Skills …`
#     comment sits directly above it; the same rule without that comment is the
#     consumer's and survives
#   - the uninstall preview names each rule it is about to remove
#   - everything outside an installer block keeps its bytes: line endings, a
#     missing final newline, the file's mode, a symlinked .gitignore
#   - lib/gitignore-rules.sh knows every rule install.sh writes

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"
UNINSTALL_SH="$REPO_ROOT/uninstall.sh"
RULES_LIB="$REPO_ROOT/lib/gitignore-rules.sh"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see commands/repo/tests/lib/assert.sh
# (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/assert.sh"

for f in "$INSTALL_SH" "$UNINSTALL_SH" "$RULES_LIB" \
         "$REPO_ROOT/lib/codex-skill.sh" "$REPO_ROOT/lib/guard-engine.sh"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: required script not found at $f" >&2
        exit 1
    fi
done

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

# uninstall.sh looks for shell-wrapper blocks in the operator's rc files; a
# scratch HOME keeps the real ones out of every run here.
FAKE_HOME="$SCRATCH/home"
mkdir -p "$FAKE_HOME"

# shellcheck source=../../../lib/gitignore-rules.sh
source "$RULES_LIB"

# ---------------------------------------------------------------------------
# Fixture helpers
# ---------------------------------------------------------------------------

# Byte-exact file comparison, file-to-file: `$(...)` strips trailing newlines,
# and whether the rewritten .gitignore still ends in one is under test.
assert_bytes() {  # <label> <actual-file> <expected-file>
    if cmp -s "$3" "$2"; then
        ok "$1"
    else
        no "$1" "$(diff -u "$3" "$2" 2>&1 | head -25)"
    fi
}

new_target() {  # <name> -> prints the target path
    local t="$SCRATCH/$1"
    mkdir -p "$t"
    git init -q "$t" 2>/dev/null
    printf '%s' "$t"
}

install_into() {  # <target> [install.sh flags...] -> output on stdout, sets nothing
    local t="$1"; shift
    HOME="$FAKE_HOME" bash "$INSTALL_SH" -y "$@" "$t" 2>&1
}

uninstall_from() {  # <target> -> output on stdout
    HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$1" 2>&1
}

# The six blocks, exactly as install.sh appends them to a file that already has
# content: a blank separator, the comment, the rule.
C_SIDECAR='# Repo Skills machine-local install metadata (absolute source path + timestamp)'
C_CODEX_SIDECAR='# Repo Skills Codex-side machine-local install metadata (never committed)'
C_GUARD_BIN='# Repo Skills loom-guard binary (--guard-engine=rust; downloaded, never committed)'
C_DEV='# Repo Skills dev-mode symlinks (machine-local, do not commit)'
C_DEV_CODEX='# Repo Skills dev-mode Codex surface (machine-local, do not commit)'
C_DEV_CODEX_CMDS='# Repo Skills dev-mode per-command Codex skills (machine-local, do not commit)'

R_SIDECAR='.claude/skills/repo/.install-local.json'
R_CODEX_SIDECAR='.agents/skills/repo/.install-local.json'
R_GUARD_BIN='.claude/skills/repo/bin/'
R_DEV='.claude/'
R_DEV_CODEX='.agents/skills/repo/'
R_DEV_CODEX_CMDS='.agents/skills/repo-*/'

all_six_blocks() {  # -> stdout
    printf '\n%s\n%s\n' "$C_SIDECAR" "$R_SIDECAR"
    printf '\n%s\n%s\n' "$C_CODEX_SIDECAR" "$R_CODEX_SIDECAR"
    printf '\n%s\n%s\n' "$C_GUARD_BIN" "$R_GUARD_BIN"
    printf '\n%s\n%s\n' "$C_DEV" "$R_DEV"
    printf '\n%s\n%s\n' "$C_DEV_CODEX" "$R_DEV_CODEX"
    printf '\n%s\n%s\n' "$C_DEV_CODEX_CMDS" "$R_DEV_CODEX_CMDS"
}

# Run the removal on a fixture and record its status and what it reports.
remove_in() {  # <file> -> sets RM_RC, RM_COUNT
    gitignore_rules_remove "$1"
    RM_RC=$?
    RM_COUNT=$GITIGNORE_RULES_FOUND_COUNT
}

FIX="$SCRATCH/fixtures"
mkdir -p "$FIX"

# ===========================================================================
echo "uninstall.sh .gitignore rule suite"
echo "=================================="

# ---------------------------------------------------------------------------
echo ""
echo "-- lib: every installer block goes, the consumer's lines stay --"

printf 'node_modules/\n*.log\n' > "$FIX/six-expected"
{ printf 'node_modules/\n*.log\n'; all_six_blocks; } > "$FIX/six"

LISTED="$(gitignore_rules_installed "$FIX/six")"
assert_eq "all six: the scan lists every installer rule, in file order" \
          "$(printf '%s\n' "$R_SIDECAR" "$R_CODEX_SIDECAR" "$R_GUARD_BIN" "$R_DEV" "$R_DEV_CODEX" "$R_DEV_CODEX_CMDS")" \
          "$LISTED"
{ printf 'node_modules/\n*.log\n'; all_six_blocks; } > "$FIX/six-unscanned"
assert_bytes "all six: listing the rules changes nothing" "$FIX/six" "$FIX/six-unscanned"

remove_in "$FIX/six"
assert_eq    "all six: removal succeeds"          "0" "$RM_RC"
assert_eq    "all six: six rules reported removed" "6" "$RM_COUNT"
assert_bytes "all six: the file is byte-identical to the consumer's original" \
             "$FIX/six" "$FIX/six-expected"

# A file the installer created holds no separator before its first block.
{ printf '%s\n%s\n' "$C_SIDECAR" "$R_SIDECAR"; printf '\n%s\n%s\n' "$C_CODEX_SIDECAR" "$R_CODEX_SIDECAR"; } > "$FIX/created"
remove_in "$FIX/created"
assert_eq "installer-created file: both rules removed" "2" "$RM_COUNT"
if [[ -f "$FIX/created" && ! -s "$FIX/created" ]]; then
    ok "installer-created file: left in place, empty"
else
    no "installer-created file: left in place, empty" "$(ls -l "$FIX/created" 2>&1; cat "$FIX/created" 2>&1)"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- lib: a rule without the installer's comment is the consumer's --"

cat > "$FIX/own" <<'EOF'
# my editor state
.claude/
.agents/skills/repo/
.claude/skills/repo/.install-local.json
.agents/skills/repo-*/
EOF
cp "$FIX/own" "$FIX/own-expected"
remove_in "$FIX/own"
assert_eq    "own rules: nothing to remove is not an error" "0" "$RM_RC"
assert_eq    "own rules: no rule reported removed"          "0" "$RM_COUNT"
assert_bytes "own rules: the file is untouched"             "$FIX/own" "$FIX/own-expected"
assert_eq    "own rules: the scan lists nothing"            "" "$(gitignore_rules_installed "$FIX/own")"

# The consumer's own rule and the installer's block for the same path, side by
# side: only the block that carries the comment goes.
{ printf '.claude/\n'; printf '\n%s\n%s\n' "$C_DEV" "$R_DEV"; } > "$FIX/both"
printf '.claude/\n' > "$FIX/both-expected"
remove_in "$FIX/both"
assert_eq    "own + installer rule for the same path: one removed" "1" "$RM_COUNT"
assert_bytes "own + installer rule for the same path: the consumer's stays" \
             "$FIX/both" "$FIX/both-expected"

# The comment alone does not make the next line ours: it has to be that
# comment's own rule, directly below it.
{
    printf '%s\n%s\n' "$C_DEV" '.claude/*'            # a different rule under our comment
    printf '%s\n\n%s\n' "$C_DEV_CODEX" "$R_DEV_CODEX" # a blank line between comment and rule
    printf '%s\n%s\n' "$C_SIDECAR" "$R_DEV"           # another block's rule under this comment
    printf '%s\n' "$C_DEV_CODEX_CMDS"                 # the comment as the last line
} > "$FIX/unpaired"
cp "$FIX/unpaired" "$FIX/unpaired-expected"
remove_in "$FIX/unpaired"
assert_eq    "comment without its own rule directly below: nothing removed" "0" "$RM_COUNT"
assert_bytes "comment without its own rule directly below: file untouched" \
             "$FIX/unpaired" "$FIX/unpaired-expected"

# ---------------------------------------------------------------------------
echo ""
echo "-- lib: bytes outside an installer block survive --"

# Consumer lines after the block, the last one with no trailing newline.
{ printf 'foo\n'; printf '\n%s\n%s\n' "$C_DEV" "$R_DEV"; printf 'bar\nbaz'; } > "$FIX/tail"
printf 'foo\nbar\nbaz' > "$FIX/tail-expected"
remove_in "$FIX/tail"
assert_bytes "lines after the block survive, and a missing final newline stays missing" \
             "$FIX/tail" "$FIX/tail-expected"

# The block is last and its rule line lost its trailing newline.
{ printf 'foo\n'; printf '\n%s\n%s' "$C_DEV" "$R_DEV"; } > "$FIX/nonl"
printf 'foo\n' > "$FIX/nonl-expected"
remove_in "$FIX/nonl"
assert_eq    "block at EOF with no final newline: removed" "1" "$RM_COUNT"
assert_bytes "block at EOF with no final newline: the line above keeps its newline" \
             "$FIX/nonl" "$FIX/nonl-expected"

# A consumer blank line above the installer's separator is the consumer's.
{ printf 'foo\n\n'; printf '\n%s\n%s\n' "$C_DEV" "$R_DEV"; } > "$FIX/blank"
printf 'foo\n\n' > "$FIX/blank-expected"
remove_in "$FIX/blank"
assert_bytes "only the installer's one separator line is removed" \
             "$FIX/blank" "$FIX/blank-expected"

# CRLF endings (a checkout with core.autocrlf): recognised, and kept elsewhere.
printf 'foo\r\n\r\n%s\r\n%s\r\nbar\r\n' "$C_SIDECAR" "$R_SIDECAR" > "$FIX/crlf"
printf 'foo\r\nbar\r\n' > "$FIX/crlf-expected"
remove_in "$FIX/crlf"
assert_eq    "CRLF file: the block is recognised" "1" "$RM_COUNT"
assert_bytes "CRLF file: the other lines keep their CRLF endings" \
             "$FIX/crlf" "$FIX/crlf-expected"

# Removing a copy-mode block on the first line can leave just the BOM.
printf '\357\273\277%s\r\n%s\r\n' "$C_SIDECAR" "$R_SIDECAR" > "$FIX/bom-sidecar"
printf '\357\273\277' > "$FIX/bom-only"
remove_in "$FIX/bom-sidecar"
assert_bytes "BOM on first copy-mode comment: only the BOM remains" "$FIX/bom-sidecar" "$FIX/bom-only"

# Only offset zero denotes a BOM. An identical byte sequence on a later
# comment belongs to the consumer, even if the rule below matches ours.
printf '\357\273\277*.log\n\357\273\277%s\n%s\n' "$C_DEV" "$R_DEV" > "$FIX/bom-expected"
cp "$FIX/bom-expected" "$FIX/bom"
printf '\n%s\n%s\n' "$C_SIDECAR" "$R_SIDECAR" >> "$FIX/bom"
remove_in "$FIX/bom"
assert_bytes "BOM on consumer content and BOM bytes inside the file both survive" \
             "$FIX/bom" "$FIX/bom-expected"

# A NUL after a complete installer block also prevents a partial rewrite,
# even when there is no encoding marker at the start of the file.
{ all_six_blocks; printf 'consumer\0tail'; } > "$FIX/nul-at-end"
cp "$FIX/nul-at-end" "$FIX/nul-at-end-expected"
remove_in "$FIX/nul-at-end"
assert_eq "embedded NUL: no rules reported removed" "0" "$RM_COUNT"
assert_bytes "embedded NUL: the whole file stays intact" "$FIX/nul-at-end" "$FIX/nul-at-end-expected"

# The rewrite goes through a temporary file; the result keeps the file's mode.
{ printf 'foo\n'; printf '\n%s\n%s\n' "$C_DEV" "$R_DEV"; } > "$FIX/mode"
chmod 644 "$FIX/mode"
MODE_BEFORE="$(ls -l "$FIX/mode" | cut -c1-10)"
remove_in "$FIX/mode"
assert_eq "the rewritten file keeps its mode" "$MODE_BEFORE" "$(ls -l "$FIX/mode" | cut -c1-10)"
assert_eq "the rewrite leaves no temporary file behind" "" \
          "$(find "$FIX" -name 'mode.*' 2>/dev/null)"

# A symlinked .gitignore is rewritten through the link, which stays a link.
mkdir -p "$FIX/linked/shared"
{ printf 'foo\n'; printf '\n%s\n%s\n' "$C_DEV" "$R_DEV"; } > "$FIX/linked/shared/ignore"
ln -s shared/ignore "$FIX/linked/.gitignore"
printf 'foo\n' > "$FIX/linked-expected"
remove_in "$FIX/linked/.gitignore"
assert_eq "symlinked .gitignore: removal succeeds" "0" "$RM_RC"
if [[ -L "$FIX/linked/.gitignore" ]]; then
    ok "symlinked .gitignore: still a symlink"
else
    no "symlinked .gitignore: still a symlink" "$(ls -l "$FIX/linked" 2>&1)"
fi
assert_bytes "symlinked .gitignore: the file it points at is rewritten" \
             "$FIX/linked/shared/ignore" "$FIX/linked-expected"

# No .gitignore at all: nothing to do, and none is created.
remove_in "$FIX/absent"
assert_eq "absent file: not an error" "0" "$RM_RC"
if [[ ! -e "$FIX/absent" ]]; then
    ok "absent file: none is created"
else
    no "absent file: none is created" "$(ls -l "$FIX/absent" 2>&1)"
fi
assert_eq "absent file: the scan lists nothing" "" "$(gitignore_rules_installed "$FIX/absent")"

# ---------------------------------------------------------------------------
echo ""
echo "-- lib knows every rule install.sh writes --"

table_has() {  # <comment> <rule>
    local entry
    for entry in "${GITIGNORE_RULES_TABLE[@]}"; do
        [[ "$entry" == "$1"$'\t'"$2" ]] && return 0
    done
    return 1
}
table_has_comment() {  # <comment>
    local entry
    for entry in "${GITIGNORE_RULES_TABLE[@]}"; do
        [[ "${entry%%$'\t'*}" == "$1" ]] && return 0
    done
    return 1
}

# Every `# Repo Skills …` line install.sh echoes is a .gitignore comment; a new
# write whose comment the table lacks would be left behind by the uninstaller.
INSTALLER_COMMENTS="$(grep -o 'echo "# Repo Skills [^"]*"' "$INSTALL_SH" | sed -e 's/^echo "//' -e 's/"$//')"
N_COMMENTS="$(grep -c . <<< "$INSTALLER_COMMENTS")"
if [[ "$N_COMMENTS" -ge 6 ]]; then
    ok "install.sh's .gitignore comments were found ($N_COMMENTS)"
else
    no "install.sh's .gitignore comments were found" "found $N_COMMENTS, expected at least 6: $INSTALLER_COMMENTS"
fi
MISSING_COMMENTS=""
while IFS= read -r c; do
    [[ -n "$c" ]] || continue
    table_has_comment "$c" || MISSING_COMMENTS+="$c"$'\n'
done <<< "$INSTALLER_COMMENTS"
assert_eq "every comment install.sh writes is in GITIGNORE_RULES_TABLE" "" "$MISSING_COMMENTS"

# The rule under each comment, spelled the way install.sh builds it.
# shellcheck source=../../../lib/codex-skill.sh
source "$REPO_ROOT/lib/codex-skill.sh"
# shellcheck source=../../../lib/guard-engine.sh
source "$REPO_ROOT/lib/guard-engine.sh"
check_pair() {  # <label> <comment> <rule>
    if table_has "$2" "$3"; then ok "$1"; else no "$1" "no table entry pairs [$2] with [$3]"; fi
}
check_pair "table: the copy-install sidecar rule"            "$C_SIDECAR"        ".claude/skills/repo/.install-local.json"
check_pair "table: the Codex-side sidecar rule"              "$C_CODEX_SIDECAR"  "$CODEX_SKILL_REL/.install-local.json"
check_pair "table: the loom-guard binary directory rule"     "$C_GUARD_BIN"      "${GUARD_ENGINE_BIN_REL%/*}/"
check_pair "table: the dev-mode .claude/ rule"               "$C_DEV"            ".claude/"
check_pair "table: the dev-mode Codex surface rule"          "$C_DEV_CODEX"      "$CODEX_SKILL_REL/"
check_pair "table: the dev-mode per-command Codex skills rule" "$C_DEV_CODEX_CMDS" "$CODEX_SKILLS_ROOT_REL/$CODEX_COMMAND_SLUG_PREFIX*/"

# ---------------------------------------------------------------------------
echo ""
echo "-- copy install, then uninstall: .gitignore is the consumer's again --"

T1="$(new_target copy)"
printf 'node_modules/\n*.log\n' > "$T1/.gitignore"
cp "$T1/.gitignore" "$SCRATCH/copy-original"
install_into "$T1" >/dev/null
assert_contains "copy: the installer added its sidecar rule (fixture is live)" \
                "$(cat "$T1/.gitignore")" "$C_SIDECAR"

# The heading above each item must agree with the confirmed uninstall, even
# when a foreign skill adds a preservation section to the preview.
mkdir -p "$T1/.agents/skills/repo-widget"
printf '# Consumer skill\n' > "$T1/.agents/skills/repo-widget/SKILL.md"
PREVIEW1="$(printf 'n\n' | HOME="$FAKE_HOME" bash "$UNINSTALL_SH" "$T1" 2>&1)"
REMOVALS="$(awk '/^Will / {show = /^Will remove from /} show' <<< "$PREVIEW1")"
PRESERVED="$(awk '/^Will / {show = /^Will NOT remove /} show' <<< "$PREVIEW1")"
assert_contains "copy: the preview lists the sidecar rule for removal" \
                "$REMOVALS" "  .gitignore $R_SIDECAR entry"
assert_contains "copy: the preview lists the Codex-side sidecar rule for removal" \
                "$REMOVALS" "  .gitignore $R_CODEX_SIDECAR entry"
assert_contains "copy: the preview lists the foreign skill for preservation" \
                "$PRESERVED" "  .agents/skills/repo-widget/"
assert_contains "copy: a declined uninstall leaves the rules in place" \
                "$(cat "$T1/.gitignore")" "$C_SIDECAR"

OUT1="$(uninstall_from "$T1")"; RC1=$?
assert_eq       "copy: uninstall exits 0" "0" "$RC1"
assert_bytes    "copy: .gitignore is byte-identical to the consumer's original" \
                "$T1/.gitignore" "$SCRATCH/copy-original"
assert_contains "copy: reports the sidecar rule removed" \
                "$OUT1" "Removed $R_SIDECAR from .gitignore"
assert_contains "copy: reports the Codex-side sidecar rule removed" \
                "$OUT1" "Removed $R_CODEX_SIDECAR from .gitignore"

# Save a consumer edit when the rewrite allocates its output file. Intercepting
# mktemp makes the interleaving independent of machine speed and file size.
T_EDIT="$(new_target concurrent-edit)"
install_into "$T_EDIT" >/dev/null
cp "$T_EDIT/.gitignore" "$SCRATCH/edit-expected"
printf 'editor-added/\n' >> "$SCRATCH/edit-expected"
mkdir -p "$SCRATCH/editor-bin"
cat > "$SCRATCH/editor-bin/mktemp" <<'SH'
#!/usr/bin/env bash
tmp="$("$REAL_MKTEMP" "$@")" || exit 1
if [[ "$tmp" == "$EDITED_IGNORE".* ]]; then
    printf 'editor-added/\n' >> "$EDITED_IGNORE" || exit 1
fi
printf '%s\n' "$tmp"
SH
chmod +x "$SCRATCH/editor-bin/mktemp"
OUT_EDIT="$(REAL_MKTEMP="$(command -v mktemp)" EDITED_IGNORE="$T_EDIT/.gitignore" \
            PATH="$SCRATCH/editor-bin:$PATH" uninstall_from "$T_EDIT")"
assert_bytes "concurrent edit: the saved rule and installer blocks survive" \
             "$T_EDIT/.gitignore" "$SCRATCH/edit-expected"
assert_contains "concurrent edit: uninstall explains why it skipped .gitignore" \
                "$OUT_EDIT" ".gitignore changed during uninstall"
assert_not_contains "concurrent edit: uninstall reports no removed rules" \
                    "$OUT_EDIT" "from .gitignore"

# A repository that had no .gitignore: none of the installer's lines stay.
T2="$(new_target copy-fresh)"
install_into "$T2" >/dev/null
assert_contains "copy, no prior .gitignore: the installer created one (fixture is live)" \
                "$(cat "$T2/.gitignore" 2>/dev/null)" "$C_SIDECAR"
uninstall_from "$T2" >/dev/null
if [[ ! -s "$T2/.gitignore" ]]; then
    ok "copy, no prior .gitignore: no installer line is left"
else
    no "copy, no prior .gitignore: no installer line is left" "$(cat "$T2/.gitignore")"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- --dev install, then uninstall: the consumer's .claude/ files are visible again --"

T3="$(new_target dev)"
printf 'node_modules/\n*.log\n' > "$T3/.gitignore"
cp "$T3/.gitignore" "$SCRATCH/dev-original"
install_into "$T3" --dev >/dev/null
assert_contains "dev: the installer added its .claude/ rule (fixture is live)" \
                "$(cat "$T3/.gitignore")" "$C_DEV"
mkdir -p "$T3/.claude"
printf '{}\n' > "$T3/.claude/settings.local.json"
if git -C "$T3" check-ignore -q .claude/settings.local.json; then
    ok "dev: while installed, a consumer file under .claude/ is hidden from git"
else
    no "dev: while installed, a consumer file under .claude/ is hidden from git" \
       "$(git -C "$T3" status --porcelain --untracked-files=all 2>&1)"
fi

OUT3="$(uninstall_from "$T3")"; RC3=$?
assert_eq       "dev: uninstall exits 0" "0" "$RC3"
assert_bytes    "dev: .gitignore is byte-identical to the consumer's original" \
                "$T3/.gitignore" "$SCRATCH/dev-original"
assert_contains "dev: reports the .claude/ rule removed" "$OUT3" "Removed $R_DEV from .gitignore"
assert_contains "dev: git status lists the consumer's file under .claude/" \
                "$(git -C "$T3" status --porcelain --untracked-files=all 2>&1)" \
                "?? .claude/settings.local.json"

# The consumer already ignored .claude/ before the dev install: the installer
# adds nothing for it, so that rule is theirs and has to outlive the uninstall.
T4="$(new_target dev-own-rule)"
printf 'node_modules/\n.claude/\n' > "$T4/.gitignore"
cp "$T4/.gitignore" "$SCRATCH/dev-own-original"
install_into "$T4" --dev >/dev/null
assert_not_contains "dev, own .claude/ rule: the installer adds no .claude/ block" \
                    "$(cat "$T4/.gitignore")" "$C_DEV"
assert_contains     "dev, own .claude/ rule: the installer added its Codex rule (fixture is live)" \
                    "$(cat "$T4/.gitignore")" "$C_DEV_CODEX"
OUT4="$(uninstall_from "$T4")"
assert_bytes        "dev, own .claude/ rule: .gitignore is byte-identical to the original" \
                    "$T4/.gitignore" "$SCRATCH/dev-own-original"
assert_eq           "dev, own .claude/ rule: the consumer's rule survives" \
                    "1" "$(grep -cxF '.claude/' "$T4/.gitignore")"
assert_not_contains "dev, own .claude/ rule: the uninstaller does not claim to remove it" \
                    "$OUT4" "Removed $R_DEV from .gitignore"

# An editor saves the installer-created file with a BOM and adds consumer
# rules below it. Preview and removal must still recognise the first block.
T_BOM="$(new_target dev-bom)"
install_into "$T_BOM" --dev >/dev/null
{
    printf '\357\273\277'
    cat "$T_BOM/.gitignore"
    printf '*.log\r\nlocal.tmp'
} > "$SCRATCH/dev-with-bom"
cp "$SCRATCH/dev-with-bom" "$T_BOM/.gitignore"
printf '\357\273\277*.log\r\nlocal.tmp' > "$SCRATCH/dev-bom-expected"
printf '{}\n' > "$T_BOM/.claude/settings.local.json"
PREVIEW_BOM="$(printf 'n\n' | HOME="$FAKE_HOME" bash "$UNINSTALL_SH" "$T_BOM" 2>&1)"
assert_contains "dev, BOM: preview lists the .claude/ rule" \
                "$PREVIEW_BOM" "  .gitignore $R_DEV entry"
uninstall_from "$T_BOM" >/dev/null
assert_bytes "dev, BOM: the BOM and the consumer's rules survive" \
             "$T_BOM/.gitignore" "$SCRATCH/dev-bom-expected"
assert_contains "dev, BOM: git status lists the consumer's settings after uninstall" \
                "$(git -C "$T_BOM" status --porcelain --untracked-files=all)" \
                "?? .claude/settings.local.json"

# On a last line without a newline, install.sh's separator supplies the
# terminator. Both install modes leave that newline with the consumer's rule.
printf '*.log\n' > "$SCRATCH/newline-expected"
round_trip_without_newline() {
    local mode="$1" target
    shift
    target="$(new_target "no-newline-$mode")"
    printf '*.log' > "$target/.gitignore"
    install_into "$target" "$@" >/dev/null && uninstall_from "$target" >/dev/null
    assert_eq "$mode: install and uninstall succeed with an unterminated rule" "0" "$?"
    assert_bytes "$mode: the originally unterminated rule keeps the installer's newline" \
                 "$target/.gitignore" "$SCRATCH/newline-expected"
}
round_trip_without_newline copy
round_trip_without_newline dev --dev

# install.sh appends plain-text blocks even to a UTF-16LE file. Keep the
# entire post-install file available for manual cleanup in that case.
round_trip_utf16le() {
    local mode="$1" rule="$2" target preview output
    shift 2
    target="$(new_target "utf16le-$mode")"
    printf '\377\376*\0.\0l\0o\0g\0\r\0\n\0' > "$target/.gitignore"
    install_into "$target" "$@" >/dev/null
    assert_eq "$mode, UTF-16LE: install succeeds" "0" "$?"
    LC_ALL=C grep -axF "$rule" "$target/.gitignore" >/dev/null
    assert_eq "$mode, UTF-16LE: the installer appended its rule" "0" "$?"
    cp "$target/.gitignore" "$SCRATCH/utf16le-$mode-installed"

    preview="$(printf 'n\n' | HOME="$FAKE_HOME" bash "$UNINSTALL_SH" "$target" 2>&1)"
    assert_contains "$mode, UTF-16LE: preview explains why the file stays" "$preview" "contains NUL bytes"
    assert_not_contains "$mode, UTF-16LE: preview lists no rule for removal" "$preview" "  .gitignore "
    output="$(uninstall_from "$target")"
    assert_eq "$mode, UTF-16LE: uninstall succeeds" "0" "$?"
    assert_contains "$mode, UTF-16LE: uninstall reports manual cleanup" "$output" \
                    'remove each rule under a "# Repo Skills" comment by hand'
    assert_bytes "$mode, UTF-16LE: uninstall preserves every byte, including the appended blocks" \
                 "$target/.gitignore" "$SCRATCH/utf16le-$mode-installed"
}
round_trip_utf16le copy "$R_SIDECAR"
round_trip_utf16le dev "$R_DEV" --dev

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
