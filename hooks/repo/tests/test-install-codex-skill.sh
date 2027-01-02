#!/usr/bin/env bash
# Regression suite for the Codex-side skill surface (.agents/skills/repo/).
#
# Usage: ./hooks/repo/tests/test-install-codex-skill.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like test-install-sidecar-untracking.sh next door: pure bash, no
# test framework, PASS/FAIL counters and a summary block, scratch git repos the
# real install.sh / uninstall.sh / resync-installed.sh are driven against.
#
# WHAT IS UNDER TEST (repo#285): install.sh packaged skills and commands for
# Claude Code only. Codex CLI discovers skills from a repo-scoped
# `.agents/skills/<name>/SKILL.md` in the open Agent Skills format — see
# lib/codex-skill.sh's header for the citations — so the installer now writes
# that surface too, the uninstaller removes it, and the C7 resync detects drift
# in it.
#
# The contract asserted below:
#   FORMAT     - the installed SKILL.md satisfies the parts of the Agent Skills
#                spec that are mechanically checkable: a lowercase-slug `name`
#                matching its parent directory, a non-empty `description` under
#                the length cap, and none of the Claude-Code-specific frontmatter
#                keys skills/README.md classifies as non-portable
#   NO DUPES   - the workflow body is the canonical skills/repo/SKILL.md body and
#                the per-verb procedures are the same commands/repo/*.md files,
#                not a second copy rewritten for Codex (#282's core criterion)
#   OWNERSHIP  - `.agents/skills/` is a shared namespace, so a hand-authored
#                `repo` skill is never overwritten by install nor deleted by
#                uninstall, and a sibling skill is untouched by either
#   LIFECYCLE  - install is idempotent, honors --skills= and --no-codex, is a
#                strict no-op under --dry-run, and uninstall prunes only the
#                directories it emptied
#   DRIFT      - resync-installed.sh reports and repairs drift in the Codex
#                surface, and never ADOPTS it into an install that declined it

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INSTALL_SH="$REPO_ROOT/install.sh"
UNINSTALL_SH="$REPO_ROOT/uninstall.sh"
SRC_SKILL="$REPO_ROOT/skills/repo/SKILL.md"

CODEX_REL=".agents/skills/repo"
CODEX_REFS_REL="$CODEX_REL/references"
MARKER='<!-- repo-skills:codex-managed -->'

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see commands/repo/tests/lib/assert.sh
# (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/../../../commands/repo/tests/lib/assert.sh"

for f in "$INSTALL_SH" "$UNINSTALL_SH" "$SRC_SKILL"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: required file not found at $f" >&2
        exit 1
    fi
done

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT
# install.sh's shell-wrapper step is a strict no-op under -y, but point HOME at
# the scratch tree anyway so a regression there cannot touch the developer's rc.
FAKE_HOME="$SCRATCH/home"
mkdir -p "$FAKE_HOME"

# ---------------------------------------------------------------------------
# File-specific assertion helpers (not in the shared lib)
# ---------------------------------------------------------------------------

assert_file() {  # <label> <path>
    if [[ -f "$2" ]]; then ok "$1"; else no "$1" "no such file: $2"; fi
}
assert_absent() {  # <label> <path>
    if [[ ! -e "$2" ]]; then ok "$1"; else no "$1" "unexpectedly present: $2"; fi
}
# The umbrella references/ directory is current payload (repo#1145): it must
# hold exactly the shipped guide set (SHIPPED_REFERENCE_NAMES / the source
# skills/repo/references/*.md) -- no legacy or unpinned entry such as tidy.md.
SHIPPED_REFS="$(cd "$REPO_ROOT/skills/repo/references" && ls *.md | LC_ALL=C sort)"
assert_refs_shipped_only() {  # <label> <dir>
    local got
    got="$([[ -d "$2" ]] && { cd "$2" && ls -A | LC_ALL=C sort; } || echo ABSENT)"
    if [[ "$got" == "$SHIPPED_REFS" ]]; then ok "$1"; else no "$1" "expected only the shipped guides in $2, got: $(echo "$got" | tr '\n' ' ')"; fi
}
# Antigravity's `/skill` preload cap (repo#1230, repo#1248): a generated
# per-command skill at or above SKILL_CAP bytes is truncated, and `## Safety
# Rules` is a command's last section, so it is the first text lost. No skill is
# exempted: a command that outgrows the cap moves its per-step detail into
# skills/repo/references/ and points at it from the step that needs it.
SKILL_CAP=24000
oversized_skills() {  # <skills-dir> -> "<name>=<bytes>" per repo-<verb> skill at or over the cap
    local f size
    for f in "$1"/repo-*/SKILL.md; do
        [[ -f "$f" ]] || continue
        size="$(wc -c <"$f" | tr -d ' ')"
        if [[ "$size" -ge "$SKILL_CAP" ]]; then
            printf '%s=%s\n' "$(basename "$(dirname "$f")")" "$size"
        fi
    done
    return 0
}
# A split command names each guide from the step that needs it, on both install
# surfaces. <flattened skill body> <guide prefix> <guide suffix>... -> the
# "<surface>/<guide>" pointers it lacks, or nothing when all are present.
missing_guide_pointers() {
    local flat="$1" prefix="$2" guide surface out=""
    shift 2
    for guide in "$@"; do
        for surface in claude agents; do
            if [[ "$flat" != *".$surface/skills/repo/references/$prefix-$guide.md"* ]]; then
                out+=" $surface/$guide"
            fi
        done
    done
    printf '%s' "${out# }"
}

# ---------------------------------------------------------------------------
# Fixture helpers
# ---------------------------------------------------------------------------

g() {  # <repo> <git args...>
    local r="$1"; shift
    git -C "$r" -c user.email=test@example.com -c user.name='Repo Skills Test' \
        -c commit.gpgsign=false "$@"
}

new_target() {  # <name> -> prints the target path
    local t="$SCRATCH/$1"
    mkdir -p "$t"
    git init -q "$t" 2>/dev/null
    printf '%s\n' '# scratch' > "$t/README.md"
    g "$t" add README.md
    g "$t" commit -q -m "initial"
    printf '%s' "$t"
}

install_into() {  # <target> [extra install.sh args...] -> prints combined output
    local t="$1"; shift
    HOME="$FAKE_HOME" bash "$INSTALL_SH" -y "$@" "$t" 2>&1
}

# The value of a frontmatter key in a SKILL.md, double quotes stripped.
fm() {  # <file> <key>
    awk -v key="$2" '
        NR == 1 && $0 != "---" { exit }
        NR == 1 { next }
        $0 == "---" { exit }
        {
            i = index($0, ":")
            if (i > 0) {
                k = substr($0, 1, i - 1); v = substr($0, i + 1)
                gsub(/^[ \t]+|[ \t]+$/, "", k); gsub(/^[ \t]+|[ \t]+$/, "", v)
                if (k == key) {
                    if (length(v) > 1 && substr(v, 1, 1) == "\"" && substr(v, length(v), 1) == "\"")
                        v = substr(v, 2, length(v) - 2)
                    print v; exit
                }
            }
        }
    ' "$1"
}

# Everything after the leading frontmatter block, with leading blank lines and
# the generated provenance comments dropped, so two bodies can be compared.
body_of() {  # <file>
    awk 'seen == 2 { print } /^---$/ { seen++ }' "$1" \
        | grep -vF "$MARKER" \
        | grep -v '^<!-- Generated by Repo Skills install.sh' \
        | sed '/./,$!d'
}

# A tree manifest (path + content checksum + symlink targets) for the
# "changed nothing" assertions.
fingerprint() {  # <dir>
    [[ -d "$1" ]] || { echo "ABSENT"; return; }
    ( cd "$1" && find . \( -type f -o -type l \) | LC_ALL=C sort | while IFS= read -r f; do
        if [[ -L "$f" ]]; then printf '%s SYMLINK %s\n' "$f" "$(readlink "$f")"
        else printf '%s %s\n' "$f" "$(cksum <"$f")"; fi
      done )
}

# ===========================================================================
echo "install.sh Codex skill surface suite"
echo "===================================="

# ---------------------------------------------------------------------------
echo ""
echo "-- the installed SKILL.md conforms to the Agent Skills format --"

T1="$(new_target format)"
OUT1="$(install_into "$T1")"; RC1=$?

assert_eq   "install exits 0" "0" "$RC1"
assert_file "SKILL.md lands at the Codex-scanned path" "$T1/$CODEX_REL/SKILL.md"
assert_contains "install reports the Codex SKILL.md" "$OUT1" "Installed $CODEX_REL/SKILL.md"
assert_contains "install reports the per-command skills" "$OUT1" "per-command Codex skills"
assert_refs_shipped_only "umbrella references/ holds exactly the shipped guides" "$T1/$CODEX_REFS_REL"

CODEX_MD="$T1/$CODEX_REL/SKILL.md"
NAME="$(fm "$CODEX_MD" name)"
DESC="$(fm "$CODEX_MD" description)"

# The spec's `name` rules: 1-64 chars, lowercase a-z0-9 and hyphens, no leading,
# trailing or consecutive hyphens, and it MUST equal the parent directory name.
if [[ "$NAME" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]]; then
    ok "name is a lowercase alphanumeric/hyphen slug"
else
    no "name is a lowercase alphanumeric/hyphen slug" "got [$NAME]"
fi
assert_not_contains "name has no consecutive hyphens" "$NAME" "--"
if [[ ${#NAME} -ge 1 && ${#NAME} -le 64 ]]; then
    ok "name is within the 64-character cap"
else
    no "name is within the 64-character cap" "length ${#NAME}"
fi
assert_eq "name equals the parent directory name" "$(basename "$T1/$CODEX_REL")" "$NAME"

# The source's own `name` is NOT a legal slug — that is precisely why the Codex
# copy is rendered rather than copied. Pin it so a future edit to the source
# frontmatter cannot make this adaptation look unnecessary without being noticed.
SRC_NAME="$(fm "$SRC_SKILL" name)"
if [[ ! "$SRC_NAME" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]]; then
    ok "the canonical source name is not a legal slug (so the render is load-bearing)"
else
    no "the canonical source name is not a legal slug (so the render is load-bearing)" \
       "source name [$SRC_NAME] is now a legal slug — the name adaptation this suite pins looks unnecessary; re-justify or drop it deliberately"
fi

assert_eq "description is copied verbatim from the canonical source" \
          "$(fm "$SRC_SKILL" description)" "$DESC"
if [[ -n "$DESC" && ${#DESC} -le 1024 ]]; then
    ok "description is non-empty and within the 1024-character cap"
else
    no "description is non-empty and within the 1024-character cap" "length ${#DESC}"
fi

CODEX_FM="$(awk 'NR > 1 && /^---$/ { exit } NR > 1 { print }' "$CODEX_MD")"
assert_not_contains "Claude-specific 'type' is not passed through"           "$CODEX_FM" "type:"
assert_not_contains "Claude-specific 'user-invocable' is not passed through" "$CODEX_FM" "user-invocable:"
assert_contains     "domain is carried forward under the spec's metadata map" "$CODEX_FM" "metadata:"
assert_contains     "domain value survives"                                   "$CODEX_FM" "domain: \"repo\""
assert_contains     "umbrella SKILL.md sets disable-slash-command: true"      "$CODEX_FM" "disable-slash-command: true"
assert_contains     "the ownership marker is written"  "$(cat "$CODEX_MD")" "$MARKER"

# ---------------------------------------------------------------------------
echo ""
echo "-- one canonical procedure body, packaged twice (not duplicated) --"

assert_eq "the Codex body is the canonical SKILL.md body (modulo /repo:<verb> -> /repo-<verb>)" \
          "$(body_of "$T1/.claude/skills/repo/SKILL.md" | sed -E 's#/repo:([a-z][a-z0-9]*(-[a-z0-9]+)*)#/repo-\1#g')" \
          "$(body_of "$CODEX_MD" | sed '/^## Command skills$/,$d' | sed -e :a -e '/^$/{$d;N;ba' -e '}')"
assert_contains "umbrella SKILL.md rewrites /repo:<verb> to /repo-<verb>" \
                "$(cat "$CODEX_MD")" "/repo-scrub"
assert_not_contains "umbrella SKILL.md leaves no /repo:<verb> in rewritten body" \
                    "$(cat "$CODEX_MD" | sed '/^## Command skills$/,$d')" "/repo:scrub"


# The reference files hold the procedures; SKILL.md points at them. If a verb's
# procedure text were inlined into SKILL.md too, that would be the duplication
# #282 exists to prevent.
TIDY_MARKER="$(grep -m1 '^## ' "$T1/.claude/commands/repo/tidy.md" | head -c 60)"
if [[ -n "$TIDY_MARKER" ]]; then
    assert_not_contains "a verb's procedure is not inlined into SKILL.md" \
                        "$(cat "$CODEX_MD")" "$TIDY_MARKER"
else
    no "a verb's procedure is not inlined into SKILL.md" "could not derive a probe line from tidy.md"
fi
assert_contains "SKILL.md routes to the per-command skill instead" \
                "$(cat "$CODEX_MD")" '`$repo-tidy`'
assert_contains "per-command skill points at the sibling umbrella by relative path" \
                "$(cat "$T1/.agents/skills/repo-tidy/SKILL.md")" '`../repo/SKILL.md`'

CMD_COUNT="$(find "$REPO_ROOT/commands/repo" -maxdepth 1 -name '*.md' | wc -l | tr -d ' ')"
assert_file "the Codex surface carries its own tracked metadata" "$T1/$CODEX_REL/install-metadata.json"
META1="$(cat "$T1/$CODEX_REL/install-metadata.json" 2>/dev/null)"
assert_contains "metadata records the version"      "$META1" '"version"'
assert_contains "metadata records the layout"       "$META1" '"layout_version"'
assert_not_contains "metadata embeds no source path"  "$META1" '"source"'
assert_not_contains "metadata embeds no timestamp"    "$META1" '"installed_at"'
assert_absent "no second machine-local sidecar is written" "$T1/$CODEX_REL/.install-local.json"

# ---------------------------------------------------------------------------
echo ""
echo "-- re-installing is idempotent --"

FP_BEFORE="$(fingerprint "$T1/.agents")"
install_into "$T1" >/dev/null
assert_eq "a second install leaves the Codex surface byte-identical" \
          "$FP_BEFORE" "$(fingerprint "$T1/.agents")"

# ---------------------------------------------------------------------------
echo ""
echo "-- --skills= installs a subset, --no-codex installs none --"

T2="$(new_target filtered)"
install_into "$T2" --skills=tidy,reset >/dev/null
assert_file   "filtered: the selected verb ships"      "$T2/.agents/skills/repo-tidy/SKILL.md"
assert_file   "filtered: help always ships"            "$T2/.agents/skills/repo-help/SKILL.md"
assert_absent "filtered: an unselected verb does not"  "$T2/.agents/skills/repo-followups"
assert_not_contains "filtered: SKILL.md does not advertise an unselected verb" \
                    "$(cat "$T2/$CODEX_REL/SKILL.md")" '`$repo-followups`'

T3="$(new_target no-codex)"
OUT3="$(install_into "$T3" --no-codex)"
assert_absent   "--no-codex writes nothing under .agents/" "$T3/.agents"
assert_contains "--no-codex says so"                       "$OUT3" "Skipping the Codex skill surface"
assert_file     "--no-codex still installs the Claude surface" "$T3/.claude/skills/repo/SKILL.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- --dry-run enumerates the Codex writes and performs none --"

T4="$(new_target dry-run)"
FP4="$(fingerprint "$T4")"
OUT4="$(HOME="$FAKE_HOME" bash "$INSTALL_SH" --dry-run "$T4" 2>&1)"; RC4=$?
assert_eq       "--dry-run exits 0" "0" "$RC4"
assert_contains "--dry-run names the SKILL.md destination"  "$OUT4" "$T4/$CODEX_REL/SKILL.md"
assert_contains "--dry-run names the metadata destination"  "$OUT4" "$T4/$CODEX_REL/install-metadata.json"
assert_contains "--dry-run names a per-command destination"  "$OUT4" "$T4/.agents/skills/repo-tidy/SKILL.md"
assert_eq       "--dry-run leaves the target byte-identical" "$FP4" "$(fingerprint "$T4")"
assert_absent   "--dry-run creates no .agents directory"     "$T4/.agents"

OUT4B="$(HOME="$FAKE_HOME" bash "$INSTALL_SH" --dry-run --no-codex "$T4" 2>&1)"
assert_contains "--dry-run --no-codex says the surface is skipped" "$OUT4B" "--no-codex given"

# ---------------------------------------------------------------------------
echo ""
echo "-- ownership: a hand-authored 'repo' skill is never clobbered --"

T5="$(new_target foreign)"
mkdir -p "$T5/$CODEX_REL"
printf -- '---\nname: repo\ndescription: hand authored by the consumer\n---\n\nMY OWN CONTENT\n' \
    > "$T5/$CODEX_REL/SKILL.md"
FOREIGN_FP="$(fingerprint "$T5/.agents")"

OUT5="$(install_into "$T5")"; RC5=$?
assert_eq       "foreign: install still exits 0"             "0" "$RC5"
assert_eq       "foreign: the .agents tree is untouched"     "$FOREIGN_FP" "$(fingerprint "$T5/.agents")"
assert_contains "foreign: install explains the skip"         "$OUT5" "carries no Repo Skills marker"
assert_file     "foreign: the Claude surface installed anyway" "$T5/.claude/skills/repo/SKILL.md"
assert_absent   "foreign: no references directory was created" "$T5/$CODEX_REFS_REL"

OUT5B="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T5" 2>&1)"
assert_eq       "foreign: uninstall leaves the .agents tree untouched" \
                "$FOREIGN_FP" "$(fingerprint "$T5/.agents")"
assert_contains "foreign: uninstall says what it left"       "$OUT5B" "Left $CODEX_REL/ in place"

# The mirror of T11's happy-path dev gitignore entry: --dev must not ignore a
# directory it just declined to write. Ignoring someone else's skill would hide
# THEIR future files from git status, under a comment claiming a surface we do
# not own.
T5C="$(new_target foreign-dev)"
mkdir -p "$T5C/$CODEX_REL"
printf -- '---\nname: repo\ndescription: hand authored by the consumer\n---\n\nMY OWN CONTENT\n' \
    > "$T5C/$CODEX_REL/SKILL.md"
FOREIGN_DEV_FP="$(fingerprint "$T5C/.agents")"

OUT5C="$(HOME="$FAKE_HOME" bash "$INSTALL_SH" --dry-run --dev "$T5C" 2>&1)"
assert_contains     "foreign+dev: --dry-run says the Codex surface is skipped" \
                    "$OUT5C" "is not managed by Repo Skills"
assert_not_contains "foreign+dev: --dry-run does not promise a $CODEX_REL/ gitignore entry" \
                    "$OUT5C" "+ $CODEX_REL/ entry"

OUT5D="$(install_into "$T5C" --dev)"; RC5D=$?
assert_eq           "foreign+dev: install still exits 0"        "0" "$RC5D"
assert_contains     "foreign+dev: install explains the skip"    "$OUT5D" "carries no Repo Skills marker"
assert_eq           "foreign+dev: the .agents tree is untouched" \
                    "$FOREIGN_DEV_FP" "$(fingerprint "$T5C/.agents")"
assert_contains     "foreign+dev: .claude/ is still gitignored" \
                    "$(cat "$T5C/.gitignore" 2>/dev/null)" ".claude/"
assert_not_contains "foreign+dev: the foreign skill dir is NOT added to .gitignore" \
                    "$(cat "$T5C/.gitignore" 2>/dev/null)" "$CODEX_REL/"

# ---------------------------------------------------------------------------
echo ""
echo "-- uninstall removes our skill, and only ours --"

T6="$(new_target uninstall-sibling)"
install_into "$T6" >/dev/null
mkdir -p "$T6/.agents/skills/other"
printf -- '---\nname: other\ndescription: someone else\n---\n\nOTHER\n' \
    > "$T6/.agents/skills/other/SKILL.md"
SIBLING_FP="$(fingerprint "$T6/.agents/skills/other")"

OUT6="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T6" 2>&1)"; RC6=$?
assert_eq       "uninstall exits 0"                       "0" "$RC6"
assert_contains "uninstall lists the Codex skill"         "$OUT6" "$CODEX_REL/"
assert_absent   "uninstall removed the Codex skill dir"   "$T6/$CODEX_REL"
assert_eq       "uninstall left the sibling skill intact" \
                "$SIBLING_FP" "$(fingerprint "$T6/.agents/skills/other")"
if [[ -d "$T6/.agents/skills" ]]; then
    ok "uninstall kept the shared .agents/skills/ directory (a sibling lives there)"
else
    no "uninstall kept the shared .agents/skills/ directory (a sibling lives there)"
fi

# A checkout path may hold a newline (repo#1676). The per-command scan handed
# its paths on as newline-separated text, so such a path came back as two: the
# part before the newline, and the rest as a path relative to the working
# directory. `rm -rf` ran on both, and the skill the marker check had passed
# stayed. The fixture is a copy, so that only the uninstaller meets the name.
T6N_SRC="$(new_target uninstall-newline-src)"
install_into "$T6N_SRC" --skills=help >/dev/null
T6N_PARENT="$SCRATCH/uninstall-newline"
T6N="$T6N_PARENT/"$'consumer\nexample'
mkdir -p "$T6N_PARENT"
cp -R "$T6N_SRC" "$T6N"
# An unmarked sibling under the per-command prefix, and a directory symlink
# whose target does carry the marker: both are foreign.
mkdir -p "$T6N/.agents/skills/repo-mine" "$T6N_PARENT/linked-skill"
printf -- '---\nname: repo-mine\ndescription: someone else\n---\n\nMINE\n' \
    > "$T6N/.agents/skills/repo-mine/SKILL.md"
printf -- '---\nname: repo-linked\ndescription: reached through a link\n---\n\n%s\n' "$MARKER" \
    > "$T6N_PARENT/linked-skill/SKILL.md"
ln -s "$T6N_PARENT/linked-skill" "$T6N/.agents/skills/repo-linked"
# A real directory with local notes, where only SKILL.md is a link to a marked
# file. The marker is the other install's, so the directory is foreign too.
mkdir -p "$T6N/.agents/skills/repo-tidy"
ln -s "$T6N_PARENT/linked-skill/SKILL.md" "$T6N/.agents/skills/repo-tidy/SKILL.md"
printf '%s\n' 'local notes' > "$T6N/.agents/skills/repo-tidy/team-notes.md"
# What the two halves of the split path named, seen from the parent directory.
mkdir -p "$T6N_PARENT/consumer" "$T6N_PARENT/example/.agents/skills/repo-help"
printf '%s\n' 'not the install' > "$T6N_PARENT/consumer/KEEP"
printf '%s\n' 'not the install' > "$T6N_PARENT/example/.agents/skills/repo-help/KEEP"
newline_outside_fp() {
    local d
    for d in consumer example linked-skill; do fingerprint "$T6N_PARENT/$d"; done
}
NL_TREE_FP="$(fingerprint "$T6N")"
NL_OUTSIDE_FP="$(newline_outside_fp)"
NL_MINE_FP="$(fingerprint "$T6N/.agents/skills/repo-mine")"
NL_TIDY_FP="$(fingerprint "$T6N/.agents/skills/repo-tidy")"

OUT6N="$(cd "$T6N_PARENT" && printf 'n\n' | HOME="$FAKE_HOME" bash "$UNINSTALL_SH" "$T6N" 2>&1)"; RC6N=$?
assert_eq       "newline path: declining exits 0"                    "0" "$RC6N"
assert_contains "newline path: the prompt counts the one managed command" \
                "$OUT6N" "(1 per-command Codex skills)"
assert_contains "newline path: the prompt lists the unmarked sibling as kept" \
                "$OUT6N" "  .agents/skills/repo-mine/"
assert_contains "newline path: the prompt lists the directory symlink as kept" \
                "$OUT6N" "  .agents/skills/repo-linked/"
assert_contains "newline path: the prompt lists the directory with a linked SKILL.md as kept" \
                "$OUT6N" "  .agents/skills/repo-tidy/"
assert_eq       "newline path: declining leaves the tree intact"     "$NL_TREE_FP" "$(fingerprint "$T6N")"
assert_eq       "newline path: declining leaves its neighbours intact" \
                "$NL_OUTSIDE_FP" "$(newline_outside_fp)"

OUT6NY="$(cd "$T6N_PARENT" && printf 'y\n' | HOME="$FAKE_HOME" bash "$UNINSTALL_SH" "$T6N" 2>&1)"; RC6NY=$?
assert_eq       "newline path: confirming exits 0"                   "0" "$RC6NY"
assert_contains "newline path: confirming reports the removal"       "$OUT6NY" "Removed per-command Codex skills"
assert_absent   "newline path: the managed command is removed"       "$T6N/.agents/skills/repo-help"
assert_absent   "newline path: the Codex skill dir is removed"       "$T6N/$CODEX_REL"
assert_eq       "newline path: the unmarked sibling is intact" \
                "$NL_MINE_FP" "$(fingerprint "$T6N/.agents/skills/repo-mine")"
assert_eq       "newline path: the directory symlink still points at its target" \
                "$T6N_PARENT/linked-skill" "$(readlink "$T6N/.agents/skills/repo-linked" 2>/dev/null)"
assert_eq       "newline path: the linked SKILL.md and the notes beside it are intact" \
                "$NL_TIDY_FP" "$(fingerprint "$T6N/.agents/skills/repo-tidy")"
assert_eq       "newline path: nothing outside the target was removed" \
                "$NL_OUTSIDE_FP" "$(newline_outside_fp)"

# Both checkouts have a managed command. Dropping the final newline would
# select the neighbour and delete its locally edited copy.
T6N_NEIGHBOUR="$SCRATCH/"$'consumer\nexample'
T6N_TRAILING="$T6N_NEIGHBOUR"$'\n'
mkdir -p "$T6N_NEIGHBOUR/.agents/skills"
cp -R "$T6N_SRC/.agents/skills/repo-help" "$T6N_NEIGHBOUR/.agents/skills/"
# The helpers that follow relative symlinks must keep the same parent too.
printf 'Local notes\n<!-- BEGIN REPO-SKILLS -->\ninstalled\n<!-- END REPO-SKILLS -->\n' > "$T6N_NEIGHBOUR/notes"
ln -s notes "$T6N_NEIGHBOUR/CLAUDE.md"
printf 'local/\n\n' > "$T6N_NEIGHBOUR/ignore"
cat "$T6N_SRC/.gitignore" >> "$T6N_NEIGHBOUR/ignore"
ln -s ignore "$T6N_NEIGHBOUR/.gitignore"
cp -R "$T6N_NEIGHBOUR" "$T6N_TRAILING"
printf '\nLocal edit\n' >> "$T6N_NEIGHBOUR/.agents/skills/repo-help/SKILL.md"
TRAILING_FP="$(fingerprint "$T6N_TRAILING")"
NEIGHBOUR_FP="$(fingerprint "$T6N_NEIGHBOUR")"

OUT6T="$(cd "$SCRATCH" && printf 'n\n' | HOME="$FAKE_HOME" bash "$UNINSTALL_SH" "$T6N_TRAILING" 2>&1)"
assert_eq       "trailing newline: declining exits 0" "0" "$?"
assert_contains "trailing newline: preview names the requested checkout" "$OUT6T" "Will remove from $T6N_TRAILING:"
assert_eq       "trailing newline: declining preserves the target" "$TRAILING_FP" "$(fingerprint "$T6N_TRAILING")"
assert_eq       "trailing newline: declining preserves the neighbour" "$NEIGHBOUR_FP" "$(fingerprint "$T6N_NEIGHBOUR")"

(cd "$SCRATCH" && printf 'y\n' | HOME="$FAKE_HOME" bash "$UNINSTALL_SH" "$T6N_TRAILING" >/dev/null 2>&1)
assert_eq       "trailing newline: confirming exits 0" "0" "$?"
assert_absent   "trailing newline: confirming removes the requested command" "$T6N_TRAILING/.agents/skills/repo-help"
assert_eq       "trailing newline: cleans the target's linked instructions" "Local notes" "$(cat "$T6N_TRAILING/notes")"
assert_eq       "trailing newline: cleans the target's linked ignore file" "local/" "$(cat "$T6N_TRAILING/ignore")"
assert_eq       "trailing newline: confirming preserves the edited neighbour" "$NEIGHBOUR_FP" "$(fingerprint "$T6N_NEIGHBOUR")"

# The destination of each link can itself end in newlines. Give the shorter
# names removable blocks too, so rewriting the wrong file cannot pass silently.
T6L="$SCRATCH/"$'linked-files\n'
mkdir -p "$T6L/.agents/skills"
cp -R "$T6N_SRC/.agents/skills/repo-help" "$T6L/.agents/skills/"
LINK_NOTES=$'notes\n'
LINK_IGNORE="$T6L/"$'ignore.\n\n'
printf 'Notes\n<!-- BEGIN REPO-SKILLS -->\ninstalled\n<!-- END REPO-SKILLS -->\n' > "$T6L/$LINK_NOTES"
cp "$T6L/$LINK_NOTES" "$T6L/notes"
printf 'Unrelated notes\n' >> "$T6L/notes"
cp "$T6N_SRC/.gitignore" "$LINK_IGNORE"
cp "$LINK_IGNORE" "$T6L/ignore."
printf 'unrelated/\n' >> "$T6L/ignore."
printf 'local/\n' >> "$LINK_IGNORE"
ln -s "$LINK_NOTES" "$T6L/CLAUDE.md"
ln -s "$LINK_IGNORE" "$T6L/.gitignore"
NOTES_BEFORE="$(cksum < "$T6L/notes")"
IGNORE_BEFORE="$(cksum < "$T6L/ignore.")"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T6L" >/dev/null 2>&1
assert_eq "newline link destinations: uninstall exits 0" "0" "$?"
assert_eq "the relative destination loses just its block" "Notes" "$(cat "$T6L/$LINK_NOTES")"
assert_eq "the absolute destination loses just the installed rules" "local/" "$(cat "$LINK_IGNORE")"
assert_eq "the shorter notes file stays intact" "$NOTES_BEFORE" "$(cksum < "$T6L/notes")"
assert_eq "the shorter ignore file stays intact" "$IGNORE_BEFORE" "$(cksum < "$T6L/ignore.")"

# macOS readlink adds no extra newline when the destination already ends in
# one. Model that on GNU hosts too. With no shorter file, a truncated path can
# leave the rules behind without even a warning.
T6B="$SCRATCH/linked-no-shorter-file"
BSD_NOTES="$T6B/"$'notes\n'
BSD_IGNORE=$'ignore\n'
mkdir -p "$T6B/.agents/skills"
cp -R "$T6N_SRC/.agents/skills/repo-help" "$T6B/.agents/skills/"
printf 'Notes\n<!-- BEGIN REPO-SKILLS -->\ninstalled\n<!-- END REPO-SKILLS -->\n' > "$BSD_NOTES"
cp "$T6N_SRC/.gitignore" "$T6B/$BSD_IGNORE"
printf 'local/\n' >> "$T6B/$BSD_IGNORE"
ln -s "$BSD_NOTES" "$T6B/CLAUDE.md"
ln -s "$BSD_IGNORE" "$T6B/.gitignore"
cat > "$SCRATCH/macos-readlink.sh" <<'EOF'
readlink() {
    case "$1" in
        */CLAUDE.md|*/.gitignore) command readlink -n "$1" ;;
        *) command readlink "$@" ;;
    esac
}
EOF
BASH_ENV="$SCRATCH/macos-readlink.sh" HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T6B" >/dev/null 2>&1
assert_eq "macOS readlink: uninstall exits 0" "0" "$?"
assert_eq "macOS readlink: removes the linked block" "Notes" "$(cat "$BSD_NOTES")"
assert_eq "macOS readlink: removes the linked rules" "local/" "$(cat "$T6B/$BSD_IGNORE")"

T7="$(new_target uninstall-prunes)"
install_into "$T7" >/dev/null
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T7" >/dev/null 2>&1
assert_absent "uninstall prunes .agents/ when it emptied it" "$T7/.agents"

# Uninstall must also work when ONLY the Codex surface is present (a Claude-side
# removal already happened, or someone deleted .claude/ by hand).
T8="$(new_target uninstall-codex-only)"
install_into "$T8" >/dev/null
rm -rf "$T8/.claude"
OUT8="$(HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T8" 2>&1)"
assert_absent   "codex-only: the skill directory is removed" "$T8/$CODEX_REL"
assert_not_contains "codex-only: not reported as 'no install found'" "$OUT8" "No Repo Skills install found"

# ---------------------------------------------------------------------------
echo ""
echo "-- drift detection: the C7 resync covers the Codex surface --"

T9="$(new_target drift)"
install_into "$T9" >/dev/null
RESYNC="$T9/.claude/skills/repo/scripts/resync-installed.sh"

bash "$RESYNC" --dry-run --target "$T9" >/dev/null 2>&1
assert_eq "a fresh install reports no drift (exit 0)" "0" "$?"

printf '%s\n' 'drifted' >> "$T9/$CODEX_REL/SKILL.md"
rm -f "$T9/.agents/skills/repo-tidy/SKILL.md"
DRIFT_OUT="$(bash "$RESYNC" --dry-run --target "$T9" 2>&1)"; DRIFT_RC=$?
assert_eq       "--dry-run exits 2 when the Codex surface drifted" "2" "$DRIFT_RC"
assert_contains "--dry-run names the drifted SKILL.md"   "$DRIFT_OUT" "would sync $CODEX_REL/SKILL.md"
assert_contains "--dry-run names the missing per-command skill"  "$DRIFT_OUT" "would add .agents/skills/repo-tidy/SKILL.md"
if grep -qF 'drifted' "$T9/$CODEX_REL/SKILL.md"; then
    ok "--dry-run repaired nothing"
else
    no "--dry-run repaired nothing" "the dry run wrote to the target"
fi

APPLY_OUT="$(bash "$RESYNC" --target "$T9" 2>&1)"; APPLY_RC=$?
assert_eq       "applying the resync exits 0"           "0" "$APPLY_RC"
assert_contains "the resync repaired the SKILL.md"      "$APPLY_OUT" "synced    $CODEX_REL/SKILL.md"
assert_contains "the resync restored the per-command skill" "$APPLY_OUT" "added     .agents/skills/repo-tidy/SKILL.md"
assert_not_contains "the repaired SKILL.md lost the drift" \
                    "$(cat "$T9/$CODEX_REL/SKILL.md")" "drifted"
bash "$RESYNC" --dry-run --target "$T9" >/dev/null 2>&1
assert_eq "the repaired install reports no drift" "0" "$?"

# A refresh must never ADOPT a surface the operator declined: resync refreshes
# what is installed, it is not a second, quieter installer.
T10="$(new_target drift-no-codex)"
install_into "$T10" --no-codex >/dev/null
bash "$T10/.claude/skills/repo/scripts/resync-installed.sh" --target "$T10" >/dev/null 2>&1
assert_absent "resync does not create a Codex surface the install declined" "$T10/.agents"

# Nor may it silently delete an unrelated file living beside our skill.
printf '%s\n' 'consumer note' > "$T9/$CODEX_REL/NOTES.md"
ORPHAN_OUT="$(bash "$RESYNC" --target "$T9" 2>&1)"
assert_contains "resync names a file it left alone under the Codex surface" \
                "$ORPHAN_OUT" "$CODEX_REL/NOTES.md"
assert_file     "resync left that file in place" "$T9/$CODEX_REL/NOTES.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- --dev: Codex skills are generated, never symlinked --"

T11="$(new_target dev)"
OUT11="$(install_into "$T11" --dev)"; RC11=$?
assert_eq       "dev: install exits 0" "0" "$RC11"
assert_contains "dev: install reports the Codex SKILL.md" "$OUT11" "Installed $CODEX_REL/SKILL.md"
if [[ -f "$T11/$CODEX_REL/SKILL.md" && ! -L "$T11/$CODEX_REL/SKILL.md" ]]; then
    ok "dev: SKILL.md is generated, not symlinked (its frontmatter is rendered)"
else
    no "dev: SKILL.md is generated, not symlinked (its frontmatter is rendered)"
fi
if [[ -f "$T11/.agents/skills/repo-tidy/SKILL.md" && ! -L "$T11/.agents/skills/repo-tidy/SKILL.md" ]] \
   && grep -qF "$MARKER" "$T11/.agents/skills/repo-tidy/SKILL.md"; then
    ok "dev: per-command skill is generated (marked, not symlinked)"
else
    no "dev: per-command skill is generated (marked, not symlinked)"
fi
assert_refs_shipped_only "dev: umbrella references/ holds exactly the shipped guides" "$T11/$CODEX_REFS_REL"
assert_contains "dev: the machine-local Codex surface is gitignored" \
                "$(cat "$T11/.gitignore" 2>/dev/null)" "$CODEX_REL/"
install_into "$T11" --dev >/dev/null
assert_eq "dev: re-installing does not duplicate the .gitignore entry" \
          "1" "$(grep -cxF "$CODEX_REL/" "$T11/.gitignore")"

# ---------------------------------------------------------------------------
echo ""
echo "-- per-command skills: one repo-<verb> skill per command (repo#676) --"

T12="$(new_target percmd)"
install_into "$T12" >/dev/null
VERBS="$(ls "$REPO_ROOT/commands/repo"/*.md | xargs -n1 basename | sed 's/\.md$//')"
EXPECT_SET="$( { echo repo; for v in $VERBS; do echo "repo-$v"; done; } | LC_ALL=C sort)"
ACTUAL_SET="$(ls "$T12/.agents/skills" | LC_ALL=C sort)"
assert_eq "the discovered skill set is {repo, repo-<verb>...}" "$EXPECT_SET" "$ACTUAL_SET"

# The preload cap: T12 is a full install, so every per-command skill is
# measured. The boundary self-check keeps the check honest from both sides --
# an empty glob or an off-by-one (`-gt`) would otherwise pass silently.
assert_eq "every generated per-command skill is under the ${SKILL_CAP}-byte /skill preload cap" \
          "" "$(oversized_skills "$T12/.agents/skills")"
CAP_DIR="$SCRATCH/percmd-cap/.agents/skills"
mkdir -p "$CAP_DIR/repo-fits" "$CAP_DIR/repo-edge" "$CAP_DIR/repo"
head -c $((SKILL_CAP - 1)) /dev/zero | tr '\000' x > "$CAP_DIR/repo-fits/SKILL.md"
head -c "$SKILL_CAP" /dev/zero | tr '\000' x > "$CAP_DIR/repo-edge/SKILL.md"
head -c $((SKILL_CAP + 1)) /dev/zero | tr '\000' x > "$CAP_DIR/repo/SKILL.md"
assert_eq "the cap check flags a skill at exactly ${SKILL_CAP} bytes and names its size" \
          "repo-edge=$SKILL_CAP" "$(oversized_skills "$CAP_DIR")"

# The split must not move what the cap exists to protect (repo#1248): `## Safety
# Rules`, every confirmation gate and optimize-ci's required-check rule stay in
# the generated skill an agent reads first, and each step names the guide that
# holds the rest of it on both installs. Flattened so a re-wrap cannot break it.
BR_SKILL="$(flatten "$T12/.agents/skills/repo-branches/SKILL.md")"
assert_contains "branches: the permanent-loss check stays inline" "$BR_SKILL" \
                '**Before deleting anything, run the permanent-loss check.**'
assert_eq "branches: the commit lookup and the deletion name their guides on both installs" "" \
          "$(missing_guide_pointers "$BR_SKILL" branches commit-lookup deletion)"
RELEASE_SKILL="$T12/.agents/skills/repo-release/SKILL.md"
RELEASE_POLICY="$(sed -n '/^## Phase 0 /,/^## Phase 1 /p' "$RELEASE_SKILL")"
RELEASE_TOOL="$(sed -n '/^## Phase 2 /,/^## Phase 3 /p' "$RELEASE_SKILL")"
assert_eq "release: phase 0 names the policy guide on both installs" "" \
          "$(missing_guide_pointers "$RELEASE_POLICY" release reference)"
assert_contains "release: policy warnings still require a choice before pre-flight" \
                "$RELEASE_POLICY" 'stop and ask **[c]** continue or **[a]** abort before Phase 1'
assert_eq "release: phase 2 names the detection guide on both installs" "" \
          "$(missing_guide_pointers "$RELEASE_TOOL" release reference)"
assert_contains "release: a version mismatch still requires confirmation" \
                "$RELEASE_TOOL" 'on mismatch, confirm using the latest git tag as tie-breaker'
UT_SKILL="$(flatten "$T12/.agents/skills/repo-update-tools/SKILL.md")"
assert_contains "update-tools: Safety Rules stay inline" "$UT_SKILL" '## Safety Rules'
assert_contains "update-tools: a dev-mode tool is never offered an update" "$UT_SKILL" \
                '**Never offer a dev-mode tool (step 1/3) an update here'
assert_contains "update-tools: an update runs only if the user approves it" "$UT_SKILL" \
                'is updated only if the user approves it'
assert_contains "update-tools: --force is never added on the agent's own initiative" "$UT_SKILL" \
                'Never add `--force` on your own initiative'
assert_contains "update-tools: flagged local modifications get a named three-way prompt" "$UT_SKILL" \
                '**The confirmation prompt must list these files by name and offer three choices for the affected tool**'
assert_contains "update-tools: Loom's destructive fallback is confirmed separately" "$UT_SKILL" \
                'Confirm that separately with the user'
# The numbered procedure must order the gates, not merely mention them.
# Scope to the installed step 4 so a later Safety Rule cannot satisfy this.
UT_STEP4="$(sed -n '/^### 4\. Update (with confirmation)/,/^### 5\. Land the update/p' \
    "$T12/.agents/skills/repo-update-tools/SKILL.md" | tr '\n' ' ' | tr -s ' ')"
assert_matches "update-tools: preview stops, operator chooses, snapshot precedes apply" "$UT_STEP4" \
    '2\. \*\*Update the source clone first, then preview.*stop at the preview\..*3\. \*\*Between the dry-run and the apply: flag repo-local modifications.*Wait for the operator.s choice\..*Confirm that separately with the user.*4\. \*\*Take the pre-update footprint snapshot before applying.*pre-update snapshot command in `\$LAND`\..*5\. \*\*Apply the confirmed update\.\*\* Only now run'
assert_matches "update-tools: step 4 reads both landing guide paths before taking the snapshot" "$UT_STEP4" \
    '4\. \*\*Take the pre-update footprint snapshot.*\.claude/skills/repo/references/update-tools-landing\.md.*\.agents/skills/repo/references/update-tools-landing\.md.*pre-update snapshot command.*5\. \*\*Apply the confirmed update'
assert_contains "update-tools: a patch that will not re-apply stops the commit" "$UT_SKILL" \
                'stop and report rather than committing the loss'
assert_contains "update-tools: the tooling-branch push needs explicit operator confirmation" "$UT_SKILL" \
                '**Pushing the `tooling/…` branch and opening the PR happens only on explicit operator confirmation — never automatically:**'
OC_SKILL="$(flatten "$T12/.agents/skills/repo-optimize-ci/SKILL.md")"
assert_contains "optimize-ci: Safety Rules stay inline" "$OC_SKILL" '## Safety Rules'
assert_contains "optimize-ci: the required-check rule for path filtering stays inline" "$OC_SKILL" \
                '### Path filtering — the required-check rule is absolute'
assert_contains "optimize-ci: …with its rule: never workflow-level paths on a required-check workflow" "$OC_SKILL" \
                '**never recommend workflow-level `paths:` on a workflow that contains a required check'
assert_contains "optimize-ci: the --apply diff is confirmed before committing" "$OC_SKILL" \
                'Show the concrete diff and confirm before committing'
assert_contains "optimize-ci: the fan-out survey never writes" "$OC_SKILL" \
                'It never writes, edits, or opens a PR in any repo it enumerates'
assert_eq "update-tools: every step names its guide on both the .claude/ and .agents/ install" "" \
          "$(missing_guide_pointers "$UT_SKILL" update-tools discovery versions report update landing)"
assert_eq "optimize-ci: names each guide on both the .claude/ and .agents/ install" "" \
          "$(missing_guide_pointers "$OC_SKILL" optimize-ci fixes survey)"

BAD=""
SEEN_NAMES=""
for d in "$T12"/.agents/skills/*/; do
    d="${d%/}"; base="$(basename "$d")"
    n="$(fm "$d/SKILL.md" name)"; ds="$(fm "$d/SKILL.md" description)"
    [[ "$n" == "$base" ]] || BAD+=" name!=dir:$base"
    [[ "$n" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ && ${#n} -le 64 ]] || BAD+=" slug:$base"
    [[ -n "$ds" ]] || BAD+=" nodesc:$base"
    grep -qF "$MARKER" "$d/SKILL.md" || BAD+=" nomarker:$base"
    [[ -z "$(fm "$d/SKILL.md" type)$(fm "$d/SKILL.md" user-invocable)" ]] || BAD+=" claude-keys:$base"
    SEEN_NAMES+="$n"$'\n'
done
assert_eq "every skill: name==dir, valid slug, description, marker, no Claude-only keys" "" "$BAD"
assert_eq "skill names are unique" "" "$(printf '%s' "$SEEN_NAMES" | sort | uniq -d)"
assert_contains "cross-references are rewritten to /repo-<verb> (and \$repo-<verb> in header)" \
                "$(cat "$T12/.agents/skills/repo-help/SKILL.md")" '/repo-help'
assert_contains "per-command header names Codex \$repo-<verb> too" \
                "$(cat "$T12/.agents/skills/repo-help/SKILL.md")" '$repo-help'
assert_not_contains "per-command skill does not set disable-slash-command" \
                    "$(awk 'NR > 1 && /^---$/ { exit } NR > 1 { print }' "$T12/.agents/skills/repo-help/SKILL.md")" \
                    "disable-slash-command:"
assert_not_contains "no /repo:<verb> cross-references remain in the body" \
                    "$(sed -n '/^# /,$p' "$T12/.agents/skills/repo-help/SKILL.md")" '/repo:help'

FP_A="$(fingerprint "$T12/.agents/skills")"
install_into "$T12" >/dev/null
assert_eq "re-install leaves the per-command skills byte-identical" "$FP_A" "$(fingerprint "$T12/.agents/skills")"

T13="$(new_target percmd-filtered)"
install_into "$T13" --skills=tidy,reset >/dev/null
assert_eq "--skills= installs only the selected per-command skills" \
          "$(printf 'repo\nrepo-help\nrepo-reset\nrepo-tidy\n')" "$(ls "$T13/.agents/skills" | LC_ALL=C sort)"

T14="$(new_target percmd-nocodex)"
install_into "$T14" --no-codex >/dev/null
assert_absent "--no-codex writes no per-command skills" "$T14/.agents"

# Ownership: an unmarked repo-decide/ and a hand-made foo/ survive install,
# resync and uninstall.
T15="$(new_target percmd-foreign)"
mkdir -p "$T15/.agents/skills/repo-decide" "$T15/.agents/skills/foo"
printf '%s\n' 'mine' > "$T15/.agents/skills/repo-decide/SKILL.md"
printf '%s\n' 'foo' > "$T15/.agents/skills/foo/SKILL.md"
# The preview names that skip rather than promising the write (repo#1305).
T15_DRY="$(HOME="$FAKE_HOME" bash "$INSTALL_SH" --dry-run "$T15" 2>&1)"
assert_contains "dry-run reports the unmarked repo-decide/ as skipped" "$T15_DRY" \
    "(skipped — .agents/skills/repo-decide/SKILL.md exists and is not managed by Repo Skills)"
assert_not_contains "dry-run does not promise to write the unmarked repo-decide/" \
    "$T15_DRY" "$T15/.agents/skills/repo-decide/SKILL.md"
assert_contains "dry-run still names a managed per-command destination" \
    "$T15_DRY" "$T15/.agents/skills/repo-tidy/SKILL.md"
install_into "$T15" >/dev/null
assert_eq "install does not overwrite an unmarked repo-decide/" "mine" "$(cat "$T15/.agents/skills/repo-decide/SKILL.md")"
bash "$T15/.claude/skills/repo/scripts/resync-installed.sh" --target "$T15" >/dev/null 2>&1
assert_eq "resync does not overwrite an unmarked repo-decide/" "mine" "$(cat "$T15/.agents/skills/repo-decide/SKILL.md")"
HOME="$FAKE_HOME" bash "$UNINSTALL_SH" -y "$T15" >/dev/null 2>&1
assert_eq "uninstall keeps the unmarked repo-decide/" "mine" "$(cat "$T15/.agents/skills/repo-decide/SKILL.md")"
assert_eq "uninstall keeps the hand-made foo/"       "foo"  "$(cat "$T15/.agents/skills/foo/SKILL.md")"
assert_absent "uninstall removed our repo-tidy/"     "$T15/.agents/skills/repo-tidy"
assert_absent "uninstall removed the umbrella repo/" "$T15/.agents/skills/repo"

# Resync: no phantom drift, repairs drift, drops stale verbs after a filtered install.
bash "$T12/.claude/skills/repo/scripts/resync-installed.sh" --dry-run --target "$T12" >/dev/null 2>&1
assert_eq "resync reports no phantom drift for per-command skills" "0" "$?"
printf '%s\n' 'drifted' >> "$T12/.agents/skills/repo-tidy/SKILL.md"
DRIFT2="$(bash "$T12/.claude/skills/repo/scripts/resync-installed.sh" --dry-run --target "$T12" 2>&1)"
assert_contains "resync names a drifted per-command skill" "$DRIFT2" "would sync .agents/skills/repo-tidy/SKILL.md"

# Narrow an installed set by hand-editing the recorded filter: easier to
# simulate "verb no longer in the install" with a stray marked dir.
mkdir -p "$T13/.agents/skills/repo-retired"
cp "$T13/.agents/skills/repo-tidy/SKILL.md" "$T13/.agents/skills/repo-retired/SKILL.md"
pinned_stale=".agents/skills/repo-pinned/SKILL.md"
mkdir -p "$T13/${pinned_stale%/*}"
cp "$T13/.agents/skills/repo-tidy/SKILL.md" "$T13/$pinned_stale"
printf '%s\n' "$pinned_stale" >"$T13/.claude/skills/repo/resync-ignore"
bash "$T13/.claude/skills/repo/scripts/resync-installed.sh" --quiet --dry-run --target "$T13" >/dev/null 2>&1
assert_eq "a stale per-command skill is resync drift" "2" "$?"
bash "$T13/.claude/skills/repo/scripts/resync-installed.sh" --target "$T13" >/dev/null 2>&1
assert_file   "resync keeps a pinned per-command skill whose verb left the install" "$T13/$pinned_stale"
assert_absent "resync removes a marked per-command skill whose verb left the install" "$T13/.agents/skills/repo-retired"
assert_file   "resync keeps the selected per-command skills" "$T13/.agents/skills/repo-tidy/SKILL.md"

# ---------------------------------------------------------------------------
echo ""
echo "-- legacy .agents mirror: warn, ignore the sidecar path, never delete (#670) --"

SIDE_REL="$CODEX_REL/.install-local.json"

T16="$(new_target legacy)"
mkdir -p "$T16/.agents/commands/repo" "$T16/$CODEX_REL/hooks"
printf '%s\n' 'legacy' > "$T16/.agents/commands/repo/x.md"
printf '%s\n' 'legacy' > "$T16/$CODEX_REL/hooks/h.sh"
printf '%s\n' '---' 'name: repo' '---' 'no marker' > "$T16/$CODEX_REL/SKILL.md"
OUT12="$(install_into "$T16")"; RC12=$?
assert_eq       "legacy: install exits 0" "0" "$RC12"
assert_contains "legacy: warns about the legacy commands path" "$OUT12" ".agents/commands/repo/"
assert_contains "legacy: warns about the legacy hooks path" "$OUT12" "$CODEX_REL/hooks/"
assert_file     "legacy: .agents/commands file is not deleted" "$T16/.agents/commands/repo/x.md"
assert_file     "legacy: .agents hooks file is not deleted" "$T16/$CODEX_REL/hooks/h.sh"
assert_eq       "legacy: foreign SKILL.md gets no sidecar ignore line" \
                "0" "$(grep -cxF "$SIDE_REL" "$T16/.gitignore")"

# Same legacy layout but the SKILL.md is ours: sidecar path ignored exactly once.
T17="$(new_target legacy-managed)"
install_into "$T17" >/dev/null
mkdir -p "$T17/.agents/commands/repo"
printf '%s\n' 'legacy' > "$T17/.agents/commands/repo/x.md"
OUT13="$(install_into "$T17")"
assert_contains "legacy-managed: warns on re-install" "$OUT13" "legacy .agents/ mirror"
install_into "$T17" >/dev/null
assert_eq       "legacy-managed: sidecar ignore line appears exactly once across runs" \
                "1" "$(grep -cxF "$SIDE_REL" "$T17/.gitignore")"
printf '%s\n' '{}' > "$T17/$SIDE_REL"
if git -C "$T17" check-ignore -q "$SIDE_REL" 2>/dev/null; then
    ok "legacy-managed: git check-ignore covers the .agents sidecar path"
else
    no "legacy-managed: git check-ignore covers the .agents sidecar path"
fi

T18="$(new_target legacy-nocodex)"
mkdir -p "$T18/.agents/commands/repo"
OUT14="$(install_into "$T18" --no-codex)"
assert_eq       "legacy --no-codex: no sidecar ignore line" \
                "0" "$(grep -cxF "$SIDE_REL" "$T18/.gitignore" 2>/dev/null)"
assert_not_contains "legacy --no-codex: no legacy-layout warning" "$OUT14" "legacy .agents/ mirror"

T19="$(new_target fresh)"
OUT15="$(install_into "$T19")"
assert_not_contains "fresh install: no legacy-layout warning" "$OUT15" "legacy .agents/ mirror"
assert_eq       "fresh install: sidecar ignore line present once" \
                "1" "$(grep -cxF "$SIDE_REL" "$T19/.gitignore")"

# ---------------------------------------------------------------------------
echo ""
echo ""
echo "-- migration: legacy umbrella references/ entries pruned, shipped guides kept (repo#676, repo#1145) --"

mk_legacy() {  # <target>
    mkdir -p "$1/$CODEX_REFS_REL"; echo old > "$1/$CODEX_REFS_REL/tidy.md"
}
T13="$(new_target migrate-install)"
install_into "$T13" >/dev/null
mk_legacy "$T13"
install_into "$T13" >/dev/null
assert_refs_shipped_only "install prunes legacy references/ entries when SKILL.md is marked" "$T13/$CODEX_REFS_REL"
install_into "$T13" >/dev/null
assert_refs_shipped_only "re-run stays migrated (idempotent)" "$T13/$CODEX_REFS_REL"

T14="$(new_target migrate-resync)"
install_into "$T14" >/dev/null
mk_legacy "$T14"
bash "$T14/.claude/skills/repo/scripts/resync-installed.sh" --dry-run --target "$T14" >/dev/null 2>&1
assert_eq "a legacy references directory is resync drift" "2" "$?"
assert_file   "resync --dry-run keeps legacy references/tidy.md" "$T14/$CODEX_REFS_REL/tidy.md"
bash "$T14/.claude/skills/repo/scripts/resync-installed.sh" --target "$T14" >/dev/null 2>&1
assert_refs_shipped_only "resync prunes legacy references/ entries" "$T14/$CODEX_REFS_REL"
EXPECT14="$( { echo repo; for v in $VERBS; do echo "repo-$v"; done; } | LC_ALL=C sort)"
assert_eq "post-migration discovered set is {repo, repo-<verb>...}" "$EXPECT14" "$(ls "$T14/.agents/skills" | LC_ALL=C sort)"
bash "$T14/.claude/skills/repo/scripts/resync-installed.sh" --dry-run --target "$T14" >/dev/null 2>&1
assert_eq "post-migration resync reports no drift" "0" "$?"

T15="$(new_target migrate-foreign)"
install_into "$T15" >/dev/null
mk_legacy "$T15"
# Portable in-place edit (test-side, #805 AC3): GNU sed rejects `sed -i ''` and
# BSD sed requires a suffix argument for -i, so neither form works on both
# platforms — go through a temp file instead.
sed "/$MARKER/d" "$T15/$CODEX_REL/SKILL.md" > "$T15/$CODEX_REL/SKILL.md.tmp" \
  && mv "$T15/$CODEX_REL/SKILL.md.tmp" "$T15/$CODEX_REL/SKILL.md"
bash "$T15/.claude/skills/repo/scripts/resync-installed.sh" --target "$T15" >/dev/null 2>&1
install_into "$T15" >/dev/null
assert_file "unmarked repo/ keeps its references/ through resync and install" "$T15/$CODEX_REFS_REL/tidy.md"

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
