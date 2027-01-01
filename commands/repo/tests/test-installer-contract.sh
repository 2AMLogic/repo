#!/usr/bin/env bash
# Conformance suite for INSTALLER-CONTRACT.md (repo#156).
#
# Usage: ./commands/repo/tests/test-installer-contract.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# WHY THIS FILE EXISTS: a conformance table maintained by hand is a table that
# goes stale, and a stale one is worse than none — it reads as authoritative
# while quietly describing a tool that has moved on. This suite RE-DERIVES the
# `repo` column of that table from the working tree on every run, using the same
# spot-checks the document publishes, and then asserts each derived result
# matches the cell the document prints. Regressing a requirement (or editing the
# table to claim a ✅ this repo has not earned) turns `pnpm test` red.
#
# It deliberately checks only the column this repo can verify: loom, anvil and
# squad live in other repos and are point-in-time observations there. Each
# requirement in the contract carries the command to re-derive those rows.
#
# Structured like the sibling suites: pure bash, no framework, PASS/FAIL/TOTAL
# counters and a summary block. `pnpm test` delegates to this file via
# hooks/repo/tests/run.sh.

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
CONTRACT="$REPO_ROOT/INSTALLER-CONTRACT.md"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see lib/assert.sh (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"
# Fixture hermeticity (repo#518): a Loom-dispatched session overrides
# core.hooksPath through GIT_CONFIG_* env pairs (loom-daemon's provenance
# hooks), which fixture repos inherit unless the override is scrubbed — see
# lib/git-fixture.sh.
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
git_fixture_scrub_env

if [[ ! -f "$CONTRACT" ]]; then
    echo "FATAL: INSTALLER-CONTRACT.md not found at $CONTRACT" >&2
    exit 1
fi

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT
FAKE_HOME="$SCRATCH/home"
mkdir -p "$FAKE_HOME"

# ---------------------------------------------------------------------------
# Read the documented `repo` cell for a requirement out of the conformance
# table. Columns are: | # | loom | anvil | repo | squad |, so awk field 5 is
# `repo` (field 1 is the empty string before the leading pipe).
# ---------------------------------------------------------------------------
documented_repo_cell() {  # <C1..C10> -> "yes" | "no" | "" (row not found)
    local id="$1" cell
    cell="$(awk -F'|' -v id="$id" '
        $2 ~ ("^ " id " ") { gsub(/^[ \t]+|[ \t]+$/, "", $5); print $5; exit }
    ' "$CONTRACT")"
    case "$cell" in
        "")   echo "" ;;
        ✅*)  echo "yes" ;;
        *)    echo "no" ;;
    esac
}

# tree_fingerprint <dir> — content+mode manifest, used for the "changes nothing"
# requirements (C4 and C7's --dry-run).
tree_fingerprint() {
    [[ -d "$1" ]] || { echo "ABSENT"; return; }
    ( cd "$1" && find . \( -type f -o -type l \) | LC_ALL=C sort | while IFS= read -r f; do
        if [[ -L "$f" ]]; then printf '%s SYMLINK %s\n' "$f" "$(readlink "$f")"
        else printf '%s %s\n' "$f" "$(cksum <"$f")"; fi
      done )
}

# target_files <dir> — every regular file and symlink under <dir> outside its
# .git/, one relative path per line, sorted. The filesystem half of C4's
# preview-parity check: what `install.sh -y` really created. The `./` find
# prints for each starting-point-relative path is stripped so the lines
# compare directly with the preview's target-relative paths.
target_files() {
    ( cd "$1" && find . -path ./.git -prune -o \( -type f -o -type l \) -print \
        | sed 's|^\./||' | LC_ALL=C sort )
}

# set_diff <lines-a> <lines-b> — the lines of A that B lacks, blank lines
# dropped, sorted. Lets a failed set comparison name the paths found on one
# side only.
set_diff() {
    comm -23 <(printf '%s\n' "$1" | grep -v '^$' | LC_ALL=C sort -u) \
             <(printf '%s\n' "$2" | grep -v '^$' | LC_ALL=C sort -u)
}

# preview_planned_paths <dry-run output> <target> — the target-relative paths
# named in the `Would write:` section of an install.sh --dry-run listing. An
# entry there is `<target>/<path>` optionally followed by a space and an
# annotation, so the path is everything before the first blank. An indented
# line that is pure annotation (`(…)`) names no path; the first line that is
# not indented ends the section, so the `Would remove` and pin listings that
# follow it are never read as writes (a blank line ends it too). Sorted but NOT
# de-duplicated, so that a path listed twice stays visible to the caller.
preview_planned_paths() {
    local line rest in_list=false
    while IFS= read -r line; do
        if [[ "$in_list" != true ]]; then
            [[ "$line" == "Would write:"* ]] && in_list=true
            continue
        fi
        [[ "$line" == [[:space:]]* ]] || break
        rest="${line#"${line%%[![:space:]]*}"}"
        [[ "$rest" == "$2/"* ]] || continue
        rest="${rest#"$2"/}"
        printf '%s\n' "${rest%% *}"
    done <<<"$1" | LC_ALL=C sort
}

new_target() { mkdir -p "$1"; git_fixture_init "$1"; }

echo "INSTALLER-CONTRACT.md conformance suite"
echo "======================================="

# Derived results, filled in below and cross-checked against the document last.
C1=no; C2=no; C3=no; C4=no; C5=no; C6=no; C7=no; C8=no; C9=no; C10=no

# ---------------------------------------------------------------------------
echo ""
echo "-- C1: entry point --"
if [[ -f "$REPO_ROOT/install.sh" && -x "$REPO_ROOT/install.sh" ]]; then
    C1=yes; ok "install.sh exists at the source root and is executable"
else
    no "install.sh exists at the source root and is executable"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- C2: trailing positional target, defaulting to . --"
C2_T="$SCRATCH/c2"; new_target "$C2_T"
C2_OUT="$( HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" --dry-run "$C2_T" 2>&1 )"
C2_DEFAULT="$( cd "$C2_T" && HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" --dry-run 2>&1 )"
if [[ "$C2_OUT" == *"$C2_T/.claude/skills/repo/SKILL.md"* ]]; then
    ok "a trailing positional selects the target"
else
    no "a trailing positional selects the target" "$C2_OUT"
fi
if [[ "$C2_DEFAULT" == *"$C2_T/.claude/skills/repo/SKILL.md"* ]]; then
    ok "an omitted target defaults to the current directory"
else
    no "an omitted target defaults to the current directory" "$C2_DEFAULT"
fi
[[ "$C2_OUT" == *"$C2_T/.claude/skills/repo/SKILL.md"* && "$C2_DEFAULT" == *"$C2_T/.claude/skills/repo/SKILL.md"* ]] && C2=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- C4: --dry-run changes nothing and exits 0 --"
# Capture both baselines before the first preview can write to this target.
C4_T="$SCRATCH/c4"; new_target "$C4_T"
C4_BEFORE="$(tree_fingerprint "$C4_T")"
C4_BASELINE="$(target_files "$C4_T")"
C4_PREVIEW="$( HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" --dry-run "$C4_T" 2>&1 )"
C4_RC=$?
C4_AFTER="$(tree_fingerprint "$C4_T")"
assert_eq "install.sh --dry-run exits 0" "0" "$C4_RC"
assert_eq "install.sh --dry-run leaves the target byte-identical" "$C4_BEFORE" "$C4_AFTER"

# C4 also requires the preview to LIST the planned writes, and the contract's
# table claims this repo enumerates them "from the same constants the real run
# uses" (repo#1305). Check that against the filesystem rather than by trusting
# the listing: apply the install to the very target that was previewed and
# require the two path sets to be equal. A destination the real run writes but
# the preview never names (the references/ guides were exactly that) is
# reported as "written but not previewed"; a preview entry naming a path the
# install does not create is reported as "previewed but not written".
# Subtract the pre-preview manifest to exclude pre-existing fixture files.
HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y "$C4_T" >/dev/null 2>&1 </dev/null
C4_APPLY_RC=$?
assert_eq "install.sh -y exits 0 on the previewed target" "0" "$C4_APPLY_RC"
C4_PLANNED="$(preview_planned_paths "$C4_PREVIEW" "$C4_T")"
C4_WRITTEN="$(set_diff "$(target_files "$C4_T")" "$C4_BASELINE")"
C4_MISSING="$(set_diff "$C4_WRITTEN" "$C4_PLANNED")"
C4_EXTRA="$(set_diff "$C4_PLANNED" "$C4_WRITTEN")"
assert_matches "the preview's Would write listing was found and parsed" "$C4_PLANNED" '\.claude/skills/repo/SKILL\.md$'
# The set comparisons above cannot see a repeated entry, so check that apart.
# `.claude/settings.json` is the one intended repeat (once per hook merge).
C4_REPEATED="$(printf '%s\n' "$C4_PLANNED" | uniq -d | grep -vxF '.claude/settings.json')"
if [[ -z "$C4_REPEATED" ]]; then
    ok "the --dry-run preview lists no path twice (settings.json hook merges aside)"
else
    no "the --dry-run preview lists no path twice (settings.json hook merges aside)" \
        "listed more than once (target-relative):"$'\n'"$C4_REPEATED"
fi
if [[ -z "$C4_MISSING" ]]; then
    ok "the --dry-run preview lists every file install.sh -y creates"
else
    no "the --dry-run preview lists every file install.sh -y creates" \
        "written but not previewed (target-relative):"$'\n'"$C4_MISSING"
fi
if [[ -z "$C4_EXTRA" ]]; then
    ok "every path the --dry-run preview lists is created by install.sh -y"
else
    no "every path the --dry-run preview lists is created by install.sh -y" \
        "previewed but not written (target-relative):"$'\n'"$C4_EXTRA"
fi

# The shared reference guides are part of both sets — the omission this
# comparison exists for — and a fresh copy install delivers exactly the
# shipped set, byte for byte.
REF_NAMES=()
for _ref in "$REPO_ROOT"/skills/repo/references/*.md; do REF_NAMES+=("${_ref##*/}"); done
if [[ ${#REF_NAMES[@]} -gt 0 ]]; then
    ok "the source ships at least one reference guide (fixture precondition)"
else
    no "the source ships at least one reference guide (fixture precondition)"
fi
C4_REF_UNLISTED=""
for _ref_name in "${REF_NAMES[@]}"; do
    grep -qxF ".claude/skills/repo/references/$_ref_name" <<<"$C4_PLANNED" || C4_REF_UNLISTED+="$_ref_name"$'\n'
done
if [[ -z "$C4_REF_UNLISTED" ]]; then
    ok "the --dry-run preview lists every shipped reference guide"
else
    no "the --dry-run preview lists every shipped reference guide" "${C4_REF_UNLISTED%$'\n'}"
fi
C4_REF_DIR="$C4_T/.claude/skills/repo/references"
C4_REF_LISTING="$(ls -1A "$C4_REF_DIR" 2>/dev/null)"
C4_REF_ABSENT="$(set_diff "$(printf '%s\n' "${REF_NAMES[@]}")" "$C4_REF_LISTING")"
C4_REF_FOREIGN="$(set_diff "$C4_REF_LISTING" "$(printf '%s\n' "${REF_NAMES[@]}")")"
if [[ -z "$C4_REF_ABSENT" && -z "$C4_REF_FOREIGN" ]]; then
    ok "a fresh install creates exactly the shipped reference guides under .claude/skills/repo/references/"
else
    no "a fresh install creates exactly the shipped reference guides under .claude/skills/repo/references/" \
        "shipped but not installed:"$'\n'"$C4_REF_ABSENT"$'\n'"installed but not shipped:"$'\n'"$C4_REF_FOREIGN"
fi
# Byte for byte against the SOURCE, so an installer that truncated a guide or
# shipped a stale copy fails here. The shipped guides carry no template tokens,
# so the rendered copy equals the source for any target identity.
C4_REF_DIFFERS=""
for _ref_name in "${REF_NAMES[@]}"; do
    cmp -s "$REPO_ROOT/skills/repo/references/$_ref_name" "$C4_REF_DIR/$_ref_name" || C4_REF_DIFFERS+="$_ref_name"$'\n'
done
if [[ -z "$C4_REF_DIFFERS" ]]; then
    ok "each installed reference guide is byte-identical to its shipped source"
else
    no "each installed reference guide is byte-identical to its shipped source" "${C4_REF_DIFFERS%$'\n'}"
fi
[[ "$C4_RC" -eq 0 && "$C4_BEFORE" == "$C4_AFTER" && -z "$C4_MISSING" && -z "$C4_EXTRA" && -z "$C4_REPEATED" ]] && C4=yes

# A path comparison cannot see which rules will be appended to an existing
# .gitignore. Compare the single root listing to the actual additions in order.
# test-guard-engine.sh covers the successful download with its pinned fixture.
check_ignore_preview() {  # <target> [install flags...]
    local target="$1" before lines=0 preview entries="" rule expected=""
    shift
    local label="${target##*/}" ignore="$target/.gitignore"
    local install=(bash "$REPO_ROOT/install.sh" -y --skills=help "$@")
    [[ ! -f "$ignore" ]] || lines="$(awk 'END { print NR }' "$ignore")"
    before="$(tree_fingerprint "$target")"
    preview="$(HOME="$FAKE_HOME" "${install[@]}" --dry-run "$target" 2>&1)"
    assert_eq "$label: preview succeeds" "0" "$?"
    assert_eq "$label: preview leaves the target and index intact" "$before" "$(tree_fingerprint "$target")"
    HOME="$FAKE_HOME" "${install[@]}" "$target" >/dev/null 2>&1 </dev/null
    assert_eq "$label: apply succeeds" "0" "$?"
    if [[ -f "$ignore" ]]; then
        while IFS= read -r rule; do
            entries+="${entries:+ + }$rule entry"
        done < <(awk -v n="$lines" 'NR > n && NF && !/^#/' "$ignore")
    fi
    [[ -z "$entries" ]] || expected="  $ignore ($entries)"
    assert_eq "$label: preview lists only the appended rules on one line" \
        "$expected" "$(grep -F "  $ignore" <<<"$preview")"
    preview="$(HOME="$FAKE_HOME" "${install[@]}" --dry-run "$target" 2>&1)"
    assert_eq "$label: repeat preview succeeds" "0" "$?"
    assert_not_contains "$label: repeat preview omits the root .gitignore" "$preview" "  $ignore"
}

C4_IGNORE_FAIL="$FAIL"
C4_COMMAND="$SCRATCH/ignored-command"; new_target "$C4_COMMAND"
echo '.claude/commands/repo/help.md' >"$C4_COMMAND/.gitignore"
check_ignore_preview "$C4_COMMAND" --no-codex
C4_SIDECAR="$SCRATCH/ignored-sidecar"; new_target "$C4_SIDECAR"
echo '.claude/skills/repo/.install-local.json' >"$C4_SIDECAR/.gitignore"
check_ignore_preview "$C4_SIDECAR" --no-codex
C4_DEV="$SCRATCH/partial-dev"; new_target "$C4_DEV"
printf '%s\n' '.claude/' '.agents/skills/repo/' >"$C4_DEV/.gitignore"
check_ignore_preview "$C4_DEV" --dev
# Only Claude's sidecar will be untracked. Git still sees the tracked legacy
# Codex file even under a broad ignore rule.
C4_TRACKED="$SCRATCH/tracked-sidecar"; new_target "$C4_TRACKED"
mkdir -p "$C4_TRACKED/.claude/skills/repo" "$C4_TRACKED/.agents/skills/repo"
echo '{}' >"$C4_TRACKED/.claude/skills/repo/.install-local.json"
echo '{}' >"$C4_TRACKED/.agents/skills/repo/.install-local.json"
git -C "$C4_TRACKED" add .claude/skills/repo/.install-local.json .agents/skills/repo/.install-local.json
assert_eq "fixture tracks both sidecars" "0" "$?"
echo '*.json' >"$C4_TRACKED/.gitignore"
check_ignore_preview "$C4_TRACKED"

C4_SIDECAR_REL=.claude/skills/repo/.install-local.json
track_ignored_sidecar() {
    mkdir -p "$1/${C4_SIDECAR_REL%/*}"
    echo '*.json' >"$1/.gitignore"
    echo '{}' >"$1/$C4_SIDECAR_REL"
    git -C "$1" add -f .gitignore "$C4_SIDECAR_REL"
}

# Refreshing an index can run a clean filter on a file with changed stat
# data. The log is part of the fingerprint checked before apply.
C4_FILTER="$SCRATCH/clean-filter"; new_target "$C4_FILTER"
git -C "$C4_FILTER" config filter.record.clean 'echo %f >>.git/clean.log; cat'
echo '*.json filter=record' >"$C4_FILTER/.gitattributes"
track_ignored_sidecar "$C4_FILTER"
assert_contains "clean-filter: staging runs the filter" "$(cat "$C4_FILTER/.git/clean.log")" "$C4_SIDECAR_REL"
touch -t 202401010000 "$C4_FILTER/$C4_SIDECAR_REL"
check_ignore_preview "$C4_FILTER" --no-codex

# Even check-ignore in a fresh repo can launch an external file monitor.
# Keep the caller's Git config so the preview sees its global ignore rule.
C4_MONITOR="$SCRATCH/file-monitor"; new_target "$C4_MONITOR"
echo 'echo called >>.git/monitor.log' >"$C4_MONITOR/.git/monitor.sh"
git -C "$C4_MONITOR" config core.fsmonitor 'sh .git/monitor.sh'
echo '*.json' >"$SCRATCH/excludes"
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.excludesFile GIT_CONFIG_VALUE_0="$SCRATCH/excludes" \
    check_ignore_preview "$C4_MONITOR"
git -C "$C4_MONITOR" status --short >/dev/null 2>&1
assert_contains "file-monitor: Git can run the monitor" "$(cat "$C4_MONITOR/.git/monitor.log")" "called"

# The glob covers the sidecar only if Git can lock the real index and
# untrack it. The installer still appends the literal rule on failure.
for restriction in locked symlink-locked read-only; do
    C4_BLOCKED="$SCRATCH/$restriction-index"; new_target "$C4_BLOCKED"
    track_ignored_sidecar "$C4_BLOCKED"
    if [[ "$restriction" == locked ]]; then
        touch "$C4_BLOCKED/.git/index.lock"
    elif [[ "$restriction" == symlink-locked ]]; then
        mv "$C4_BLOCKED/.git/index" "$C4_BLOCKED/.git/actual"
        ln -s actual "$C4_BLOCKED/.git/index"
        touch "$C4_BLOCKED/.git/actual.lock"
    else
        chmod a-w "$C4_BLOCKED/.git"
        if [[ -w "$C4_BLOCKED/.git" ]]; then
            chmod u+w "$C4_BLOCKED/.git"
            skip "read-only-index" "this user can still write to the directory"
            continue
        fi
    fi
    check_ignore_preview "$C4_BLOCKED" --no-codex
    if [[ "$restriction" == read-only ]]; then chmod u+w "$C4_BLOCKED/.git"; fi
    assert_eq "$restriction-index: apply leaves the sidecar tracked" "$C4_SIDECAR_REL" \
        "$(git -C "$C4_BLOCKED" ls-files -- "$C4_SIDECAR_REL")"
done

# A target can sit below the worktree root. Untracking must use its prefix.
C4_PARENT="$SCRATCH/subdir"; new_target "$C4_PARENT"
track_ignored_sidecar "$C4_PARENT/nested target"
check_ignore_preview "$C4_PARENT/nested target" --no-codex

# A sparse checkout can leave .claude/.gitignore only in the index. Its rule
# can negate a root glob or cover the untracked sidecar on its own.
check_sparse_ignore_preview() {  # <target> <nested rule> [root rule] [tracked]
    local target="$1" sidecar=.claude/skills/repo/.install-local.json expected="S .claude/.gitignore"
    new_target "$target"
    mkdir -p "$target/.claude"
    echo "$2" >"$target/.claude/.gitignore"
    if [[ -n "${3:-}" ]]; then echo "$3" >"$target/.gitignore"; fi
    git -C "$target" add .claude/.gitignore
    if [[ "${4:-}" == tracked ]]; then
        mkdir -p "$target/${sidecar%/*}"
        echo '{}' >"$target/$sidecar"
        git -C "$target" add -f "$sidecar"
        expected+=$'\n'"S $sidecar"
    fi
    git -C "$target" sparse-checkout set --cone src
    assert_eq "${target##*/}: .claude files are outside the sparse cone" \
        "$expected" "$(git -C "$target" ls-files -t .claude)"
    check_ignore_preview "$target" --no-codex
}
check_sparse_ignore_preview "$SCRATCH/sparse-negation" '!*.json' '*.json'
check_sparse_ignore_preview "$SCRATCH/sparse-ignore" '.install-local.json'
# Git refuses to untrack a sidecar outside the sparse cone.
C4_SPARSE="$SCRATCH/sparse-tracked"
check_sparse_ignore_preview "$C4_SPARSE" '!*.json' '*.json' tracked
# Apply restored the file on disk. Git can now clear its skip-worktree flag
# while still refusing to untrack it. Restore just the original root rule.
if git -C "$C4_SPARSE" sparse-checkout check-rules </dev/null >/dev/null 2>&1; then
    echo '*.json' >"$C4_SPARSE/.gitignore"
    check_ignore_preview "$C4_SPARSE" --no-codex
fi

# A non-cone checkout can include the sidecar while nested rules stay in the
# index. Git can untrack the sidecar, and those rules still decide the probe.
check_sparse_untracking_preview() {  # <target> <nested rule> <root rule>
    local target="$1"
    new_target "$target"
    mkdir -p "$target/${C4_SIDECAR_REL%/*}"
    echo "$2" >"$target/.claude/.gitignore"
    echo "$3" >"$target/.gitignore"
    echo '{}' >"$target/$C4_SIDECAR_REL"
    git -C "$target" add -f .gitignore .claude
    git -C "$target" sparse-checkout set --no-cone /.gitignore "/$C4_SIDECAR_REL"
    assert_eq "${target##*/}: only the nested rules are outside the checkout" \
        "S .claude/.gitignore"$'\n'"H $C4_SIDECAR_REL" "$(git -C "$target" ls-files -t .claude)"
    check_ignore_preview "$target" --no-codex
    assert_eq "${target##*/}: apply untracks the sidecar" "" "$(git -C "$target" ls-files "$C4_SIDECAR_REL")"
}
check_sparse_untracking_preview "$SCRATCH/sparse-untrack-negation" '!*.json' '*.json'
check_sparse_untracking_preview "$SCRATCH/sparse-untrack-ignore" '.install-local.json' '# no rules'

# The patterns now select a tracked sidecar that is still missing from disk and
# flagged as skipped. Git normally clears the flag when apply writes the file,
# unless configured to expect files outside the sparse patterns.
for expect_files in false true; do
    C4_STALE="$SCRATCH/sparse-stale-flag-$expect_files"; new_target "$C4_STALE"
    track_ignored_sidecar "$C4_STALE"
    git -C "$C4_STALE" sparse-checkout set --no-cone /.gitignore
    git -C "$C4_STALE" config sparse.expectFilesOutsideOfPatterns "$expect_files"
    echo "/$C4_SIDECAR_REL" >>"$C4_STALE/.git/info/sparse-checkout"
    assert_eq "sparse-stale-flag-$expect_files: the sidecar is only in the index" \
        "S $C4_SIDECAR_REL" "$(git -C "$C4_STALE" ls-files -t .claude)"
    check_ignore_preview "$C4_STALE" --no-codex
done

# The first appended rule creates a root file that was only in the index. Git
# then stops reading the indexed copy, so its rules cannot cover later probes.
C4_ROOT="$SCRATCH/sparse-root"; new_target "$C4_ROOT"
mkdir -p "$C4_ROOT/src"
echo doc >"$C4_ROOT/src/doc.md"
echo '/.agents/skills/repo/.install-local.json' >"$C4_ROOT/.gitignore"
git -C "$C4_ROOT" add .gitignore src
git -C "$C4_ROOT" sparse-checkout set --no-cone /src/
assert_eq "sparse-root: the root .gitignore is only in the index" \
    "S .gitignore" "$(git -C "$C4_ROOT" ls-files -t .gitignore)"
# An unrelated file newer than the index can be filtered on every rewrite,
# including the one that drops the indexed root rule.
git -C "$C4_ROOT" config filter.record.clean 'echo %f >>.git/clean.log; cat'
echo '*.md filter=record' >"$C4_ROOT/src/.gitattributes"
touch -t 203701010000 "$C4_ROOT/src/doc.md"
git -C "$C4_ROOT" add src
assert_contains "sparse-root: staging runs the filter" "$(cat "$C4_ROOT/.git/clean.log")" "src/doc.md"
check_ignore_preview "$C4_ROOT"

# The installer accepts any .git directory, including one Git cannot read.
C4_BAD_GIT="$SCRATCH/unusable-git"; mkdir -p "$C4_BAD_GIT/.git"
check_ignore_preview "$C4_BAD_GIT"

# Without a readable index apply cannot untrack the sidecar, but still adds its
# rule. The preview must list that rule instead of failing to copy the index.
C4_UNREADABLE="$SCRATCH/unreadable-index"; new_target "$C4_UNREADABLE"
track_ignored_sidecar "$C4_UNREADABLE"
chmod 000 "$C4_UNREADABLE/.git/index"
if [[ -r "$C4_UNREADABLE/.git/index" ]]; then
    skip "unreadable-index" "this user can still read the file"
else
    C4_PLAN="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --skills=help --no-codex --dry-run "$C4_UNREADABLE" 2>&1)"
    assert_eq "unreadable-index: preview succeeds" "0" "$?"
    assert_contains "unreadable-index: preview lists the sidecar rule" "$C4_PLAN" \
        "  $C4_UNREADABLE/.gitignore ($C4_SIDECAR_REL entry)"
fi
chmod 644 "$C4_UNREADABLE/.git/index"

# In a sparse partial clone, an ignore file can be missing from both the
# worktree and the object store. Git would fetch it to answer a probe, which
# writes a pack into the consumer. The preview must leave the rule open instead.
FETCH_CONDITION="if the path is not ignored after fetching missing Git objects"
partial_clone() {  # <target> <ignore file> <its rule>
    local origin="$1-origin"
    new_target "$origin"
    mkdir -p "$origin/src" "$(dirname "$origin/$2")"
    echo doc >"$origin/src/doc.md"
    echo "$3" >"$origin/$2"
    git -C "$origin" add -f src "$2"
    git -C "$origin" -c user.name=Test -c user.email=test@example.invalid commit -qm fixture
    git -C "$origin" config uploadpack.allowFilter true
    git clone -q --no-checkout --filter=blob:none "file://$origin" "$1" 2>/dev/null
    git -C "$1" sparse-checkout set --no-cone /src/
    git -C "$1" checkout -q 2>/dev/null
    assert_eq "${1##*/}: $2 is only in the index" "S $2" "$(git -C "$1" ls-files -t -- "$2")"
    assert_contains "${1##*/}: its object is missing" \
        "$(git -C "$1" rev-list --objects --missing=print HEAD)" "?$(git -C "$origin" rev-parse "HEAD:$2")"
}
check_partial_preview() {  # <target> <expected root entries> [install flags...]
    local target="$1" expected="$2" before
    shift 2
    before="$(tree_fingerprint "$target")"
    C4_PLAN="$(HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --skills=help "$@" --dry-run "$target" 2>&1)"
    assert_eq "${target##*/}: preview succeeds" "0" "$?"
    assert_eq "${target##*/}: preview fetches nothing into the target" "$before" "$(tree_fingerprint "$target")"
    assert_eq "${target##*/}: only the unanswered rules are conditional" \
        "  $target/.gitignore ($expected)" "$(grep -F "  $target/.gitignore" <<<"$C4_PLAN")"
}
C4_CODEX_SIDECAR=.agents/skills/repo/.install-local.json
C4_PARTIAL="$SCRATCH/partial-claude"
partial_clone "$C4_PARTIAL" .claude/skills/.gitignore '*.json'
check_partial_preview "$C4_PARTIAL" "$C4_SIDECAR_REL entry $FETCH_CONDITION" --no-codex
# Apply may fetch. Here the fetched rule covers the sidecar.
HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --skills=help --no-codex "$C4_PARTIAL" >/dev/null 2>&1 </dev/null
assert_eq "partial-claude: apply succeeds" "0" "$?"
if [[ ! -e "$C4_PARTIAL/.gitignore" ]]; then ok "partial-claude: apply adds no root rule"; else no "partial-claude: apply adds no root rule" "$(cat "$C4_PARTIAL/.gitignore")"; fi

partial_clone "$SCRATCH/partial-codex" .agents/skills/.gitignore '*.json'
check_partial_preview "$SCRATCH/partial-codex" \
    "$C4_SIDECAR_REL entry + $C4_CODEX_SIDECAR entry $FETCH_CONDITION"
partial_clone "$SCRATCH/partial-binary" .claude/skills/repo/bin/.gitignore loom-guard
check_partial_preview "$SCRATCH/partial-binary" \
    "$C4_SIDECAR_REL entry + .claude/skills/repo/bin/ entry if loom-guard installs and ${FETCH_CONDITION#if }" \
    --no-codex --guard-engine=rust
# Whether Claude's rule replaces the indexed root file also decides Codex's.
partial_clone "$SCRATCH/partial-root" .gitignore "/$C4_CODEX_SIDECAR"
check_partial_preview "$SCRATCH/partial-root" \
    "$C4_SIDECAR_REL entry $FETCH_CONDITION + $C4_CODEX_SIDECAR entry $FETCH_CONDITION"
# The CLAUDE.md line depends on the same kind of probe, so the preview says so.
partial_clone "$SCRATCH/partial-pointer" .claude/commands/.gitignore '*.md'
check_partial_preview "$SCRATCH/partial-pointer" "$C4_SIDECAR_REL entry" --no-codex
assert_contains "partial-pointer: preview says the CLAUDE.md line may change" "$C4_PLAN" "this partial clone lacks some .gitignore data"

C4_DISABLED="$SCRATCH/disabled-guard"; new_target "$C4_DISABLED"
check_ignore_preview "$C4_DISABLED" --no-guard --guard-engine=rust
[[ "$FAIL" == "$C4_IGNORE_FAIL" ]] || C4=no

# ---------------------------------------------------------------------------
echo ""
echo "-- C3: -y completes with no TTY --"
C3_T="$SCRATCH/c3"; new_target "$C3_T"
HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y "$C3_T" >/dev/null 2>&1 </dev/null
C3_RC=$?
assert_eq "install.sh -y exits 0 with stdin closed" "0" "$C3_RC"
# -y must not be read as consent for the one thing written outside the target.
if [[ ! -e "$FAKE_HOME/.zshrc" && ! -e "$FAKE_HOME/.bashrc" ]]; then
    ok "-y alone writes nothing outside the target repo"
else
    no "-y alone writes nothing outside the target repo"
fi
[[ "$C3_RC" -eq 0 && ! -e "$FAKE_HOME/.zshrc" && ! -e "$FAKE_HOME/.bashrc" ]] && C3=yes

TOOL_ROOT="$C3_T/.claude/skills/repo"
META="$TOOL_ROOT/install-metadata.json"
SIDECAR="$TOOL_ROOT/.install-local.json"

# ---------------------------------------------------------------------------
echo ""
echo "-- C5: tracked metadata, machine-independent --"
C5_OK=true
if [[ -f "$META" ]]; then ok "install-metadata.json exists in the tool root"; else no "install-metadata.json exists in the tool root"; C5_OK=false; fi
META_BODY="$(cat "$META" 2>/dev/null)"
for field in '"version"' '"commit"' '"layout_version"'; do
    if [[ "$META_BODY" == *"$field"* ]]; then ok "tracked metadata carries $field"; else no "tracked metadata carries $field"; C5_OK=false; fi
done
for forbidden in '"source"' '"installed_at"' '"last_resync"'; do
    if [[ "$META_BODY" != *"$forbidden"* ]]; then ok "tracked metadata carries no $forbidden"; else no "tracked metadata carries no $forbidden"; C5_OK=false; fi
done
if [[ "$META_BODY" != *"$SCRATCH"* && "$META_BODY" != *"$HOME"* ]]; then
    ok "tracked metadata embeds no absolute path"
else
    no "tracked metadata embeds no absolute path" "$META_BODY"
    C5_OK=false
fi
# Byte-identical across two installs of the same version+options: the property
# that makes it safe to commit.
C5_T2="$SCRATCH/c5-second"; new_target "$C5_T2"
HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y "$C5_T2" >/dev/null 2>&1 </dev/null
if cmp -s "$META" "$C5_T2/.claude/skills/repo/install-metadata.json"; then
    ok "two installs of the same version produce identical tracked metadata"
else
    no "two installs of the same version produce identical tracked metadata"
    C5_OK=false
fi
[[ "$C5_OK" == true ]] && C5=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- C6: gitignored machine-local sidecar --"
C6_OK=true
if [[ -f "$SIDECAR" ]]; then ok "the sidecar exists"; else no "the sidecar exists"; C6_OK=false; fi
SIDE_BODY="$(cat "$SIDECAR" 2>/dev/null)"
for field in '"source"' '"installed_at"'; do
    if [[ "$SIDE_BODY" == *"$field"* ]]; then ok "the sidecar carries $field"; else no "the sidecar carries $field"; C6_OK=false; fi
done
if git -C "$C3_T" check-ignore -q .claude/skills/repo/.install-local.json 2>/dev/null; then
    ok "the installer gitignored the sidecar in the consumer repo"
else
    no "the installer gitignored the sidecar in the consumer repo"
    C6_OK=false
fi
if ! git -C "$C3_T" check-ignore -q .claude/skills/repo/install-metadata.json 2>/dev/null; then
    ok "the tracked metadata is NOT gitignored"
else
    no "the tracked metadata is NOT gitignored"
    C6_OK=false
fi
[[ "$C6_OK" == true ]] && C6=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- C7: consumer-side resync --"
C7_SH="$TOOL_ROOT/scripts/resync-installed.sh"
C7_OK=true
if [[ -x "$C7_SH" ]]; then ok "resync-installed.sh is installed and executable"; else no "resync-installed.sh is installed and executable"; C7_OK=false; fi

ORG_POLICY_HELPER="$TOOL_ROOT/scripts/repo-org-policy.py"
if [[ -x "$ORG_POLICY_HELPER" ]] && python3 "$ORG_POLICY_HELPER" --help >/dev/null 2>&1; then
    ok "organization policy helper runs from a client install"
else
    no "organization policy helper runs from a client install"
fi
OPTIMIZE_CI_HELPER="$TOOL_ROOT/scripts/repo-optimize-ci.py"
if [[ -x "$OPTIMIZE_CI_HELPER" ]] && python3 "$OPTIMIZE_CI_HELPER" scan --root "$C3_T" --json >/dev/null 2>&1; then
    ok "optimize-ci helper runs from a client install"
else
    no "optimize-ci helper runs from a client install"
fi
if [[ -f "$C3_T/.agents/skills/repo-org-policy/SKILL.md" ]]; then
    ok "organization policy command is discoverable in the Codex install"
else
    no "organization policy command is discoverable in the Codex install"
fi

C7_BEFORE="$(tree_fingerprint "$C3_T/.claude")"
C7_OUT="$( cd "$C3_T" && HOME="$FAKE_HOME" bash "$C7_SH" --dry-run 2>&1 )"
C7_RC=$?
C7_AFTER="$(tree_fingerprint "$C3_T/.claude")"
if [[ "$C7_RC" -eq 0 || "$C7_RC" -eq 2 ]]; then
    ok "--dry-run exits 0 (in sync) or 2 (drift)"
else
    no "--dry-run exits 0 (in sync) or 2 (drift)" "exit $C7_RC: $C7_OUT"
    C7_OK=false
fi
if [[ "$C7_BEFORE" == "$C7_AFTER" ]]; then ok "--dry-run leaves the install byte-identical"; else no "--dry-run leaves the install byte-identical"; C7_OK=false; fi

C7_QOUT="$( cd "$C3_T" && HOME="$FAKE_HOME" bash "$C7_SH" --quiet 2>&1 )"
C7_QRC=$?
if [[ "$C7_QRC" -eq 0 ]]; then ok "--quiet apply exits 0"; else no "--quiet apply exits 0" "$C7_QOUT"; C7_OK=false; fi
if [[ "$(printf '%s\n' "$C7_QOUT" | grep -c .)" == "1" ]]; then
    ok "--quiet prints a single summary line"
else
    no "--quiet prints a single summary line" "$C7_QOUT"
    C7_OK=false
fi

# Never uninstalls: a full apply must leave every installed file in place.
C7_COUNT_BEFORE="$(find "$C3_T/.claude" -type f | wc -l | tr -d ' ')"
( cd "$C3_T" && HOME="$FAKE_HOME" bash "$C7_SH" >/dev/null 2>&1 )
C7_COUNT_AFTER="$(find "$C3_T/.claude" -type f | wc -l | tr -d ' ')"
if [[ "$C7_COUNT_BEFORE" == "$C7_COUNT_AFTER" ]]; then
    ok "a resync removes no installed file"
else
    no "a resync removes no installed file" "$C7_COUNT_BEFORE -> $C7_COUNT_AFTER"
    C7_OK=false
fi

# Fails loudly rather than half-installing into a target with no install.
C7_BARE="$SCRATCH/c7-bare"; new_target "$C7_BARE"
C7_BOUT="$( cd "$C7_BARE" && HOME="$FAKE_HOME" bash "$C7_SH" --dry-run 2>&1 )"
C7_BRC=$?
if [[ "$C7_BRC" -eq 1 && ! -e "$C7_BARE/.claude" ]]; then
    ok "an uninstalled target fails with exit 1 and stays untouched"
else
    no "an uninstalled target fails with exit 1 and stays untouched" "exit $C7_BRC: $C7_BOUT"
    C7_OK=false
fi
[[ "$C7_OK" == true ]] && C7=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- C8: honest VERSION --"
C8_OK=true
if [[ -s "$REPO_ROOT/VERSION" ]]; then ok "VERSION exists and is non-empty"; else no "VERSION exists and is non-empty"; C8_OK=false; fi
VERSION_VALUE="$(tr -d '[:space:]' <"$REPO_ROOT/VERSION" 2>/dev/null)"
if [[ -n "$VERSION_VALUE" ]]; then ok "VERSION holds a value, not whitespace"; else no "VERSION holds a value, not whitespace"; C8_OK=false; fi
# The installer must report that same value — a version read from anywhere else
# is the "scraped from prose" failure C8 forbids.
if [[ "$META_BODY" == *"\"version\": \"$VERSION_VALUE\""* ]]; then
    ok "install-metadata.json records exactly the VERSION file's value"
else
    no "install-metadata.json records exactly the VERSION file's value" "$META_BODY"
    C8_OK=false
fi
[[ "$C8_OK" == true ]] && C8=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- C9: post-install gitignore sweep --"
C9_OK=true

# A target whose .gitignore incidentally shadows some (not all) installed
# files — the exact repo#385 failure mode: a broad pre-existing rule reaching
# into an otherwise-tracked install and hiding a subset of it.
C9_T="$SCRATCH/c9"; new_target "$C9_T"
echo '*.md' >"$C9_T/.gitignore"
C9_OUT="$( HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y "$C9_T" 2>&1 </dev/null )"
C9_RC=$?

if [[ "$C9_RC" -eq 0 ]]; then
    ok "install.sh still exits 0 when the sweep finds ignored payload files"
else
    no "install.sh still exits 0 when the sweep finds ignored payload files" "exit $C9_RC"
    C9_OK=false
fi
if [[ "$C9_OUT" == *".claude/commands/repo/help.md"* ]]; then
    ok "the warning names an ignored payload path"
else
    no "the warning names an ignored payload path" "$C9_OUT"
    C9_OK=false
fi
if [[ "$C9_OUT" == *".gitignore:1:*.md"* ]]; then
    ok "the warning names the matching .gitignore rule"
else
    no "the warning names the matching .gitignore rule" "$C9_OUT"
    C9_OK=false
fi
# The install itself must have proceeded normally — this is a warning, not an
# abort or rollback.
if [[ -f "$C9_T/.claude/skills/repo/install-metadata.json" ]]; then
    ok "the sweep does not abort or roll back an otherwise-successful install"
else
    no "the sweep does not abort or roll back an otherwise-successful install"
    C9_OK=false
fi
# The C6 sidecar is deliberately gitignored by the installer itself — it must
# never appear as a C9 sweep hit (its own "Wrote .install-local.json" success
# line is expected and unrelated; only a sweep-warning line for it would be a
# false positive).
if [[ "$C9_OUT" != *"install-local.json  <-"* ]]; then
    ok "the sweep does not false-positive on the installer's own C6 sidecar"
else
    no "the sweep does not false-positive on the installer's own C6 sidecar" "$C9_OUT"
    C9_OK=false
fi

# A clean target (no shadowing rule) must produce no C9 warning at all.
C9_CLEAN="$SCRATCH/c9-clean"; new_target "$C9_CLEAN"
C9_CLEAN_OUT="$( HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y "$C9_CLEAN" 2>&1 </dev/null )"
if [[ "$C9_CLEAN_OUT" != *"INSTALLER-CONTRACT.md C9"* ]]; then
    ok "an unshadowed install produces no C9 warning"
else
    no "an unshadowed install produces no C9 warning" "$C9_CLEAN_OUT"
    C9_OK=false
fi

# resync-installed.sh (C7) re-derives the same sweep after a refresh.
C9_RESYNC_SH="$C9_T/.claude/skills/repo/scripts/resync-installed.sh"
C9_RESYNC_OUT="$( cd "$C9_T" && HOME="$FAKE_HOME" bash "$C9_RESYNC_SH" --dry-run 2>&1 )"
if [[ "$C9_RESYNC_OUT" == *".claude/commands/repo/help.md"* && "$C9_RESYNC_OUT" == *".gitignore:1:*.md"* ]]; then
    ok "resync-installed.sh (C7) runs the same sweep after a refresh"
else
    no "resync-installed.sh (C7) runs the same sweep after a refresh" "$C9_RESYNC_OUT"
    C9_OK=false
fi

# repo#425 — a gitignored *runtime* file under the tool root (guard-hook logs,
# not installer payload) must never trigger the C9 warning. Unlike the C6
# sidecar case above, this file is not written by the installer at all: it is
# left behind by the installed guard hooks running between installs, and a
# consumer deliberately ignoring it (it carries absolute filesystem paths) is
# the CORRECT state, not a defect the warning should flag.
#
# DELIBERATELY REAFFIRMED under repo#482 (which asked whether this case should
# survive the fix, rather than leaving the answer implicit): the hooks now ship
# their OWN self-ignoring `.gitignore` into that directory, so a consumer no
# longer has to write the rule seeded below by hand. This case stays because
# the consumer-authored rule is still a legal, supported arrangement — every
# repo that added one before repo#482 still has it, and the C9 sweep must keep
# staying silent about it whether the ignore comes from the consumer's root
# .gitignore (here) or from the hooks' own file (the C9_SELFIG case after it).
# The fix is purely additive: it never requires removing an existing rule.
C9_RUNTIME="$SCRATCH/c9-runtime"; new_target "$C9_RUNTIME"
cat >"$C9_RUNTIME/.gitignore" <<'EOF'
# guard-hook decision logs (machine-local)
.claude/skills/repo/logs/
EOF
HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y "$C9_RUNTIME" >/dev/null 2>&1 </dev/null
# Simulate a guard hook having run since install and left runtime output behind
# — this directory is never part of the installer's own payload.
mkdir -p "$C9_RUNTIME/.claude/skills/repo/logs"
echo '{"decision":"allow","cmd":"/Users/some-operator/project/run.sh"}' \
    >"$C9_RUNTIME/.claude/skills/repo/logs/guard-decisions.log"
C9_RUNTIME_OUT="$( HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y "$C9_RUNTIME" 2>&1 </dev/null )"
if [[ "$C9_RUNTIME_OUT" != *"INSTALLER-CONTRACT.md C9"* ]]; then
    ok "a gitignored runtime log under the tool root does not trigger the C9 warning"
else
    no "a gitignored runtime log under the tool root does not trigger the C9 warning" "$C9_RUNTIME_OUT"
    C9_OK=false
fi
if [[ "$C9_RUNTIME_OUT" != *"guard-decisions.log"* ]]; then
    ok "the runtime log path is not named anywhere in C9 output"
else
    no "the runtime log path is not named anywhere in C9 output" "$C9_RUNTIME_OUT"
    C9_OK=false
fi

# repo#482 — the same runtime-log path, in a consumer that has NO .gitignore
# rule of its own (the ordinary case: nothing in the installed payload ever told
# them to add one). Before the fix the guard's first log write left an untracked
# file under the tool root forever, which is enough on its own to stall an
# installed-surface resync that gates on a clean `git status --porcelain`. The
# hooks now drop a `*`-only .gitignore into the logs directory as they create
# it, so the directory ignores its own contents wherever it appears.
#
# This runs the REAL installed guard hook (not a simulated log write) so the
# assertion covers the shipped behaviour end to end.
C9_SELFIG="$SCRATCH/c9-selfignore"; new_target "$C9_SELFIG"
HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y "$C9_SELFIG" >/dev/null 2>&1 </dev/null
if [[ -f "$C9_SELFIG/.gitignore" ]] && grep -qE 'logs|\.log' "$C9_SELFIG/.gitignore"; then
    no "the fresh target carries no logs rule of its own (fixture precondition)" \
        "$(cat "$C9_SELFIG/.gitignore")"
    C9_OK=false
else
    ok "the fresh target carries no logs rule of its own (fixture precondition)"
fi
C9_SELFIG_LOGS="$C9_SELFIG/.claude/skills/repo/logs"
jq -nc --arg w "$C9_SELFIG" '{tool_name:"Bash", tool_input:{command:"rm -rf /"}, cwd:$w}' \
    | env REPO_GUARD_DECISION_LOG=1 \
      bash "$C9_SELFIG/.claude/skills/repo/hooks/guard-destructive.sh" >/dev/null 2>&1
if [[ -f "$C9_SELFIG_LOGS/guard-decisions.log" ]]; then
    ok "the installed guard hook writes its decision log under the tool root"
else
    no "the installed guard hook writes its decision log under the tool root" \
        "$(ls -a "$C9_SELFIG_LOGS" 2>&1)"
    C9_OK=false
fi
C9_SELFIG_STATUS="$( git -C "$C9_SELFIG" status --porcelain 2>&1 | grep -F 'skills/repo/logs' || true )"
if [[ -z "$C9_SELFIG_STATUS" ]]; then
    ok "a guard-hook run leaves no untracked runtime log behind (self-ignoring logs/)"
else
    no "a guard-hook run leaves no untracked runtime log behind (self-ignoring logs/)" \
        "$C9_SELFIG_STATUS"
    C9_OK=false
fi
C9_SELFIG_RULE="$( git -C "$C9_SELFIG" check-ignore -v .claude/skills/repo/logs/guard-decisions.log 2>/dev/null || true )"
if [[ "$C9_SELFIG_RULE" == *".claude/skills/repo/logs/.gitignore:"* ]]; then
    ok "the matching rule is the hooks' own shipped logs/.gitignore, not a consumer rule"
else
    no "the matching rule is the hooks' own shipped logs/.gitignore, not a consumer rule" \
        "${C9_SELFIG_RULE:-<no match>}"
    C9_OK=false
fi
# ...and C9 itself is unchanged by any of that: still silent about runtime logs.
C9_SELFIG_OUT="$( HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y "$C9_SELFIG" 2>&1 </dev/null )"
if [[ "$C9_SELFIG_OUT" != *"INSTALLER-CONTRACT.md C9"* && "$C9_SELFIG_OUT" != *"guard-decisions.log"* ]]; then
    ok "a self-ignored runtime log does not trigger the C9 warning either"
else
    no "a self-ignored runtime log does not trigger the C9 warning either" "$C9_SELFIG_OUT"
    C9_OK=false
fi

[[ "$C9_OK" == true ]] && C9=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- C10: repo-owned pins, honored by every writer --"
# This is C10's published spot-check, run verbatim: install, edit an installed
# payload file, pin it, then run BOTH writers again and require the file to be
# byte-identical. The deeper behavioural coverage (positive controls, format,
# subtree pins, the too-old-clone refusal) lives in test-resync-ignore.sh; this
# is the cell derivation, so it stays the contract's own check and nothing more.
C10_OK=true
C10_T="$SCRATCH/c10"; new_target "$C10_T"
HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$C10_T" >/dev/null 2>&1 </dev/null
C10_FILE="$C10_T/.claude/commands/repo/scrub.md"
C10_PINS="$C10_T/.claude/skills/repo/resync-ignore"
if [[ -f "$C10_FILE" ]]; then
    printf '\n<!-- C10-SPOTCHECK-LOCAL-EDIT -->\n' >>"$C10_FILE"
    {
        echo "# repo-owned: our local wiring lives in this file"
        echo ".claude/commands/repo/scrub.md"
        echo ".claude/commands/repo/does-not-exist.md"
    } >"$C10_PINS"
    C10_SUM="$(cksum <"$C10_FILE")"

    C10_RESYNC_OUT="$( cd "$C10_T" && HOME="$FAKE_HOME" bash "$C10_T/.claude/skills/repo/scripts/resync-installed.sh" 2>&1 )"
    C10_RESYNC_RC=$?
    if [[ "$(cksum <"$C10_FILE")" == "$C10_SUM" ]]; then
        ok "a pinned payload file survives the C7 resync byte-for-byte"
    else
        no "a pinned payload file survives the C7 resync byte-for-byte" "$C10_RESYNC_OUT"
        C10_OK=false
    fi
    if [[ "$C10_RESYNC_RC" -eq 0 ]]; then ok "the resync still exits 0 with pins present"; else no "the resync still exits 0 with pins present" "exit $C10_RESYNC_RC"; C10_OK=false; fi
    if [[ "$C10_RESYNC_OUT" == *"pinned"* ]]; then
        ok "the resync names the pin rather than skipping it silently"
    else
        no "the resync names the pin rather than skipping it silently" "$C10_RESYNC_OUT"
        C10_OK=false
    fi
    if [[ "$C10_RESYNC_OUT" == *"pin had no effect: '.claude/commands/repo/does-not-exist.md'"* ]]; then
        ok "the resync warns about a dead pin"
    else
        no "the resync warns about a dead pin" "$C10_RESYNC_OUT"
        C10_OK=false
    fi

    C10_INSTALL_OUT="$( HOME="$FAKE_HOME" bash "$REPO_ROOT/install.sh" -y --no-codex "$C10_T" 2>&1 </dev/null )"
    C10_INSTALL_RC=$?
    if [[ "$(cksum <"$C10_FILE")" == "$C10_SUM" ]]; then
        ok "a pinned payload file survives a reinstall byte-for-byte"
    else
        no "a pinned payload file survives a reinstall byte-for-byte" "$C10_INSTALL_OUT"
        C10_OK=false
    fi
    if [[ "$C10_INSTALL_RC" -eq 0 ]]; then ok "the installer still exits 0 with pins present"; else no "the installer still exits 0 with pins present" "exit $C10_INSTALL_RC"; C10_OK=false; fi
    if [[ "$C10_INSTALL_OUT" == *"Pinned (repo-owned, left alone)"* ]]; then
        ok "the installer names the pin it honored"
    else
        no "the installer names the pin it honored" "$C10_INSTALL_OUT"
        C10_OK=false
    fi
    if [[ "$C10_INSTALL_OUT" == *"pin had no effect: '.claude/commands/repo/does-not-exist.md'"* ]]; then
        ok "the installer warns about the same dead pin"
    else
        no "the installer warns about the same dead pin" "$C10_INSTALL_OUT"
        C10_OK=false
    fi

    # The uninstall half of C10: a pinned path IS removed (uninstall is a
    # deliberate removal, not a refresh) but must be named before the
    # confirmation so the operator can copy it out.
    C10_UNINSTALL_OUT="$( cd "$C10_T" && HOME="$FAKE_HOME" bash "$REPO_ROOT/uninstall.sh" -y "$C10_T" 2>&1 )"
    if [[ "$C10_UNINSTALL_OUT" == *".claude/commands/repo/scrub.md"* && "$C10_UNINSTALL_OUT" == *"resync-ignore"* ]]; then
        ok "the uninstaller names pinned paths before removing them"
    else
        no "the uninstaller names pinned paths before removing them" "$C10_UNINSTALL_OUT"
        C10_OK=false
    fi
else
    no "a pinned payload file survives the C7 resync byte-for-byte" "no install at $C10_FILE"
    C10_OK=false
fi
[[ "$C10_OK" == true ]] && C10=yes

# ---------------------------------------------------------------------------
echo ""
echo "-- the conformance table matches what was just derived --"
for id in C1 C2 C3 C4 C5 C6 C7 C8 C9 C10; do
    documented="$(documented_repo_cell "$id")"
    derived="$(eval "echo \"\$$id\"")"
    if [[ -z "$documented" ]]; then
        no "$id has a row in the conformance table"
    else
        assert_eq "$id: table says '$documented', tree says '$derived'" "$derived" "$documented"
    fi
done

# ---------------------------------------------------------------------------
echo ""
echo "-- the contract is normative and self-describing --"
CT="$(cat "$CONTRACT")"
assert_contains "the contract states its normative status" "$CT" "normative"
assert_contains "the contract cites RFC 2119 key words" "$CT" "RFC 2119"
for id in C1 C2 C3 C4 C5 C6 C7 C8 C9 C10; do
    assert_contains "the contract has a section for $id" "$CT" "### $id"
done
assert_contains "every requirement publishes a spot-check" "$CT" "Spot-check:"
assert_contains "the table's freshness is stamped" "$CT" "observed 2026-12-06"
assert_contains "the contract explains how the repo column stays honest" \
    "$CT" "test-installer-contract.sh"

# The two consumer commands must LINK here rather than restate the rules.
UT="$(cat "$REPO_ROOT/commands/repo/update-tools.md")"
FU="$(cat "$REPO_ROOT/commands/repo/followups.md")"
CONTRACT_URL="https://github.com/2AMLogic/repo/blob/main/INSTALLER-CONTRACT.md"
assert_contains "update-tools.md links to the contract" "$UT" "$CONTRACT_URL"
assert_contains "followups.md links to the contract" "$FU" "$CONTRACT_URL"
# Installed command files live in consumer repos where a relative link would
# 404, so the reference must be a URL.
if [[ "$UT" != *"](INSTALLER-CONTRACT.md)"* && "$FU" != *"](INSTALLER-CONTRACT.md)"* ]]; then
    ok "neither command uses a repo-relative link that would 404 once installed"
else
    no "neither command uses a repo-relative link that would 404 once installed"
fi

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
