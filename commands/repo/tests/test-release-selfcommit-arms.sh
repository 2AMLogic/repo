#!/usr/bin/env bash
# Test suite for the Phase 5 step 3 arms of the self-committing release tools
# documented in commands/repo/release.md — cargo-release, bumpversion and
# bump2version (repo#1449).
#
# Usage: ./commands/repo/tests/test-release-selfcommit-arms.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-release-push-atomic.sh: pure bash,
# no test framework, PASS/FAIL/SKIP/TOTAL counters, git fixtures built through
# lib/git-fixture.sh, and a doc-drift block pinning release.md and
# release-reference.md to what this suite implements. `pnpm test` delegates to
# this file via hooks/repo/tests/run.sh.
#
# WHY THIS FILE EXISTS (repo#1449): Phase 5 step 1 inserts the approved entry
# into the tracked CHANGELOG.md, and step 3 then ran each tool in its default,
# self-committing mode —
#
#     cargo-release)  cargo release <level> --execute --no-publish ;;
#     bumpversion)    bumpversion <level> --tag --commit ;;
#     bump2version)   bump2version <level> --tag --commit ;;
#
# — and every one of them refuses a tree with uncommitted changes before it
# commits. On the tree step 1 had just edited, cargo-release exited 101 with
# "uncommitted changes detected, please resolve before release", and the two
# bump tools exited 1 with "Git working directory is not clean": the version
# files kept the old version and no tag existed, so the release stopped on its
# own approved changelog edit. `--allow-dirty` alone is not a fix: allowed to
# commit on that tree, a bump tool commits its version files and its config
# file only and tags that commit, so the entry is left out of the tagged tree.
#
# Each arm now bumps the version files in the working tree only and then calls
# release_commit, which reads the version back, makes the release commit and
# tags it. release.md is prose an agent reads, not code a harness executes, so
# the apply block is lifted VERBATIM from the published Phase 5 reference
# functions and step 3 dispatch, then run here — the same way test-release-push-atomic.sh
# runs the published Phase 6 push (repo#858). A hand transcription would keep
# passing while the published block drifted back.
#
# Two kinds of tool stand behind the published arms:
#
#   stub    A stand-in script named like the tool, with the tool's files-only
#           behaviour as this suite defines it (rewrite the version files, or
#           fail / write another version / do nothing, per STUB_MODE). It pins
#           the block's own logic — which arguments reach the tool, the
#           read-back, the staging, the commit and the tag, and every stop —
#           on hosts without the tools, including CI. It says nothing about
#           the real tool.
#   real    The tool itself, when installed. These cases are the contract
#           check and are SKIPPED, with the reason named, when a tool is
#           absent: never a silent pass.

set -uo pipefail

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
RELEASE_MD="$REPO_ROOT/commands/repo/release.md"
RELEASE_REFERENCE_MD="$REPO_ROOT/skills/repo/references/release-reference.md"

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

for f in "$RELEASE_MD" "$RELEASE_REFERENCE_MD"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: $(basename "$f") not found at $f" >&2
        exit 1
    fi
done

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf "$SCRATCH"' EXIT

source "$SCRIPT_DIR/lib/release-apply.sh"
PUBLISHED_APPLY_BLOCK="$SCRATCH/published-phase5-apply.sh"
sed -n '/^#### Phase 5 release functions$/,/^```$/p' "$RELEASE_REFERENCE_MD" \
    | sed '1,/^```bash$/d; $d' > "$PUBLISHED_APPLY_BLOCK" || exit 1
release_lift_apply "$RELEASE_MD" >> "$PUBLISHED_APPLY_BLOCK" || exit 1

APPROVED_ENTRY="Approved entry: the release commit must carry this line."

# The HOME the published block runs under (see run_published_apply): an empty
# directory, so neither git nor a release tool reads the host user's
# configuration. cargo keeps its own homes: a rustup-managed `cargo` resolves
# its toolchain through RUSTUP_HOME, which defaults to under $HOME.
REAL_HOME="$HOME"
mkdir -p "$SCRATCH/home"

identify() {
    git -C "$1" config user.email "test@example.invalid"
    git -C "$1" config user.name "Release Self-Commit Test"
    git -C "$1" config commit.gpgSign false
    git -C "$1" config tag.gpgSign false
}

# Phase 5 step 1 writes the approved entry, including on a first release.
insert_entry() {
    printf '# Changelog\n\n## 1.0.1 (2026-12-21)\n\n- %s\n\n## 1.0.0 (2026-01-01)\n\n- First release.\n' \
        "$APPROVED_ENTRY" > "$1/CHANGELOG.md"
}

# start_fixture <case-name> [first-release] -> repo on main, optionally without a changelog.
start_fixture() {
    REL="$SCRATCH/$1/project"
    mkdir -p "$REL"
    git_fixture_init "$REL" -b main
    printf 'Project overview.\n' > "$REL/README.md"
    identify "$REL"
    if [[ "${2:-tracked}" == first-release ]]; then return; fi
    printf '# Changelog\n\n## 1.0.0 (2026-01-01)\n\n- First release.\n' > "$REL/CHANGELOG.md"
}

# finish_fixture -> commit the base, then apply Phase 5 step 1 on top.
finish_fixture() {
    git -C "$REL" add -A
    git -C "$REL" commit -qm "base"
    BASE="$(git -C "$REL" rev-parse HEAD)"
    insert_entry "$REL"
}

# build_cargo_fixture <case-name>
#
#   A Cargo package on main at 1.0.0 with a tracked CHANGELOG.md and
#   Cargo.lock, committed as BASE, and then Phase 5 step 1 applied on top.
#   /target is ignored the way a real project ignores it, because cargo
#   creates target/ on its first run.
build_cargo_fixture() {
    start_fixture "$1" "${2:-tracked}"
    printf '[package]\nname = "release-fixture"\nversion = "1.0.0"\nedition = "2021"\n' > "$REL/Cargo.toml"
    mkdir -p "$REL/src"
    printf 'pub fn f() {}\n' > "$REL/src/lib.rs"
    printf '# This file is automatically @generated by Cargo.\n# It is not intended for manual editing.\nversion = 3\n\n[[package]]\nname = "release-fixture"\nversion = "1.0.0"\n' > "$REL/Cargo.lock"
    printf '/target\n' > "$REL/.gitignore"
    if [[ -n "${3:-}" ]]; then
        printf '%s\n' "$3" > "$REL/release.toml"
        printf '1.0.0\n' > "$REL/VERSION"
    fi
    finish_fixture
}

# In the virtual workspace, nested product metadata is independent of the crate version.
build_workspace_fixture() {
    local member defaults='"one", "two"'
    if [[ "$2" == dependent ]]; then defaults='"one"'; fi
    start_fixture "$1"
    printf '[workspace]\nresolver = "2"\nmembers = ["one", "two", "other"]\ndefault-members = [%s]\n' "$defaults" > "$REL/Cargo.toml"
    for member in one two other; do
        mkdir -p "$REL/$member/src"
        touch "$REL/$member/src/lib.rs"
        printf '[package]\nname = "%s"\nversion = "1.0.0"\nedition = "2021"\n[package.metadata.product]\nversion = "3.2.1"\n' "$member" > "$REL/$member/Cargo.toml"
    done
    if [[ "$2" == dependent ]]; then
        # Only one is released. two needs a new exact dependency, other is independent.
        printf '[dependencies]\nrenamed = { package = "one", path = "../one", version = "=1.0.0" }\n' >> "$REL/two/Cargo.toml"
    elif [[ "$2" == excluded ]]; then
        printf '[package.metadata.release]\nrelease = false\ntag = false\n' >> "$REL/two/Cargo.toml"
    elif [[ "$2" == forbidden ]]; then
        printf '[workspace.metadata.release]\nallow-branch = ["release"]\n' >> "$REL/Cargo.toml"
        for member in one two; do
            printf '[package.metadata.release]\nallow-branch = ["main"]\n' >> "$REL/$member/Cargo.toml"
        done
    elif [[ "$2" == signed-workspace ]]; then
        printf '[workspace.metadata.release]\nsign-commit = true\n' >> "$REL/Cargo.toml"
        for member in one two; do
            printf '[package.metadata.release]\nsign-commit = false\n' >> "$REL/$member/Cargo.toml"
        done
    elif [[ "$2" == workspace-custom-tag ]]; then
        printf '[workspace.metadata.release]\ntag-name = "build-{{version}}"\n' >> "$REL/Cargo.toml"
    elif [[ "$2" == member-no-tag ]]; then
        printf '[package.metadata.release]\ntag = false\n' >> "$REL/two/Cargo.toml"
    fi
    printf '/target\n' > "$REL/.gitignore"
    case "${3:-tracked}" in
        tracked) (cd "$REL" && cargo generate-lockfile --offline) || exit 1 ;;
        ignored) printf '/Cargo.lock\n' >> "$REL/.gitignore" ;;
        missing) ;; # cargo-release generates the first lockfile during the bump.
    esac
    finish_fixture
}

# build_bump_fixture <case-name> <setup.cfg|.bumpversion.cfg>
#
#   A bumpversion project on main at 1.0.0: the named config file holds
#   [bumpversion] current_version and bumps VERSION. Tracked CHANGELOG.md,
#   committed as BASE, then Phase 5 step 1 applied on top.
build_bump_fixture() {
    start_fixture "$1" "${3:-tracked}"
    local eol='\n'
    if [[ "${3:-}" == crlf ]]; then
        printf '*.cfg text eol=crlf\n' > "$REL/.gitattributes"
        eol='\r\n'
    fi
    printf "%s${eol}" '[bumpversion]' 'current_version = 1.0.0' > "$REL/$2"
    if [[ -n "${4:-}" ]]; then printf "%s${eol}" "$4" >> "$REL/$2"; fi
    printf "%s${eol}" '' '[bumpversion:file:VERSION]' >> "$REL/$2"
    printf '1.0.0\n' > "$REL/VERSION"
    finish_fixture
}

# ---------------------------------------------------------------------------
# Stubs: scripts named like the tools, with the files-only behaviour this
# suite defines for them. STUB_MODE selects what the stub does:
#   ok   (default) rewrite the version files to the requested version
#   fail           exit 1 before writing anything
#   other          exit 0 after writing 9.9.9 instead of the requested version
#   noop           exit 0 without writing anything
# Every invocation records its arguments, one per line, in $STUB_LOG.
# ---------------------------------------------------------------------------
STUB="$SCRATCH/stub-bin"
mkdir -p "$STUB"

cat > "$STUB/cargo-release" <<'EOF'
#!/bin/sh
# Stand-in for `cargo release version <VERSION> --execute --no-confirm`.
printf '%s\n' "$@" >> "$STUB_LOG"
# Cargo passes the subcommand name ("release") as the first argument.
if [ "$2" = config ]; then
    case "${STUB_MODE:-}" in
        forbidden) echo 'allow-branch = ["release"]' ;;
        permitted) echo 'allow-branch = ["main", "release"]' ;;
        negated) echo 'allow-branch = ["*", "!main"]' ;;
        *) echo 'allow-branch = ["*", "!HEAD"]' ;;
    esac
    case "${STUB_MODE:-ok}:$4" in
        excluded:*/two/Cargo.toml) echo 'release = false' ;;
        *) echo 'release = true' ;;
    esac
    for setting in sign-commit sign-tag; do
        if [ "${STUB_MODE:-}" = "$setting" ]; then echo "$setting = true"
        else echo "$setting = false"; fi
    done
    case "${STUB_MODE:-}" in
        custom-tag|workspace-custom-tag) echo 'tag-name = "build-{{version}}"' ;;
        standard-tag) echo 'tag-name = "v{{version}}"' ;;
        *) echo 'tag-name = "{{prefix}}v{{version}}"' ;;
    esac
    case "${STUB_MODE:-}:$4" in
        no-tag:*|member-no-tag:*/two/Cargo.toml|excluded:*/two/Cargo.toml) echo 'tag = false' ;;
        *) echo 'tag = true' ;;
    esac
    if [ "${STUB_MODE:-}" = custom-prefix ]; then echo 'tag-prefix = "build-"'; fi
    if [ "${STUB_MODE:-}" = hook ]; then echo 'pre-release-hook = ["false"]'; fi
    if [ "${STUB_MODE:-}" = replacements ]; then
        echo '[[pre-release-replacements]]'
        echo 'file = "VERSION"'
    else
        echo 'pre-release-replacements = []'
    fi
    exit 0
fi
ver=""; prev=""
for arg in "$@"; do
    [ "$prev" = version ] && ver="$arg"
    prev="$arg"
done
case "${STUB_MODE:-ok}" in
    fail)  echo "stub cargo-release: failing as asked" >&2; exit 1 ;;
    noop)  exit 0 ;;
    other) ver="9.9.9" ;;
esac
[ -n "$ver" ] || { echo "stub cargo-release: no version argument" >&2; exit 2; }
bump_manifest() {
    sed -i.bak "/^\\[package\\]/,/^\\[/s/^version = \".*\"/version = \"$ver\"/" "$1" && rm -f "$1.bak"
}
if [ -f one/Cargo.toml ]; then
    bump_manifest one/Cargo.toml || exit 2
    if [ "${STUB_MODE:-}" = all ]; then bump_manifest two/Cargo.toml || exit 2; fi
    if [ "${STUB_MODE:-}" = dependent ]; then
        sed -i.bak "s/=1\.0\.0/=$ver/" two/Cargo.toml && rm -f two/Cargo.toml.bak || exit 2
    fi
    cargo generate-lockfile --offline || exit 2
else
    bump_manifest Cargo.toml || exit 2
    sed -i.bak "s/^version = \".*\"/version = \"$ver\"/" Cargo.lock && rm -f Cargo.lock.bak || exit 2
fi
exit 0
EOF

for stub_tool in bumpversion bump2version; do
    cat > "$STUB/$stub_tool" <<'EOF'
#!/bin/sh
# Stand-in for `<tool> <level> --new-version <VERSION> --allow-dirty --no-commit --no-tag`.
tool="$(basename "$0")"
printf '%s\n' "$@" >> "$STUB_LOG"
new=""; prev=""
for arg in "$@"; do
    [ "$prev" = --new-version ] && new="$arg"
    prev="$arg"
done
case "${STUB_MODE:-ok}" in
    fail)  echo "stub $tool: failing as asked" >&2; exit 1 ;;
    noop)  exit 0 ;;
    other) new="9.9.9" ;;
esac
cfg=.bumpversion.cfg; [ -f "$cfg" ] || cfg=setup.cfg
[ -n "$new" ] || { echo "stub $tool: no --new-version argument" >&2; exit 2; }
sed -i.bak "s/^current_version[[:blank:]]*=[[:blank:]]*[^[:space:]]*/current_version = $new/" "$cfg" && rm -f "$cfg.bak" || exit 2
if grep -Fxq '[bumpversion:file:CHANGELOG.md]' "$cfg"; then
    sed -i.bak "s/1\.0\.0/$new/g" CHANGELOG.md && rm -f CHANGELOG.md.bak || exit 2
fi
printf '%s\n' "$new" > VERSION || exit 2
exit 0
EOF
done
chmod +x "$STUB/cargo-release" "$STUB/bumpversion" "$STUB/bump2version"

# run_published_apply <tool> <tool-bin-dir> <new-version> [shell] -> sets APPLY_RC,
# APPLY_OUT, NEXT_STEP_REACHED and STUB_ARGS for the current fixture.
#
# Fills the block's `<level>` placeholder the way the operator's Phase 3 choice
# does, then runs it in the chosen shell. Its NEXT step stands in for Phase 5
# step 4 and Phase 6: if the block fails without ending the shell, that step is
# reached. <tool-bin-dir> is prepended to PATH, so it holds either the stubs or
# the directory a real tool was found in.
run_published_apply() {
    local tool="$1" bin="$2" new="$3" block log
    local -a apply_shell=(bash)
    if [[ "${4:-bash}" == zsh ]]; then apply_shell=(zsh -f); fi
    block="$(dirname "$REL")/apply.sh"
    log="$(dirname "$REL")/stub-args.log"
    sed "s/<level>/patch/g" "$PUBLISHED_APPLY_BLOCK" > "$block"
    echo 'echo NEXT_STEP_REACHED' >> "$block"
    : > "$log"
    NEXT_STEP_REACHED=0
    STUB_ARGS=""
    APPLY_OUT="$(
        {
            cd "$REL" || exit 99
            export PATH="$bin:$PATH"
            export HOME="$SCRATCH/home"
            export RUSTUP_HOME="${RUSTUP_HOME:-$REAL_HOME/.rustup}"
            export CARGO_HOME="${CARGO_HOME:-$REAL_HOME/.cargo}"
            export STUB_MODE="${STUB_MODE:-ok}"
            export STUB_LOG="$log"
            VERSION_TOOL="$tool" NEW="$new" "${apply_shell[@]}" "$block"
        } </dev/null 2>&1
    )"
    APPLY_RC=$?
    [[ "$APPLY_OUT" == *"NEXT_STEP_REACHED"* ]] && NEXT_STEP_REACHED=1
    STUB_ARGS="$(cat "$log")"
    return 0
}

apply_rc_class() {
    if [[ "$APPLY_RC" -ne 0 ]]; then echo "non-zero"; else echo "zero"; fi
}

# invoked_with <argument> -> "yes" when the tool was last invoked with exactly
# that argument (--no-commit is not --commit). Empty for a real tool.
invoked_with() {
    local a
    for a in $STUB_ARGS; do [[ "$a" == "$1" ]] && { echo yes; return 0; }; done
    echo no
}

tag_commit()   { git -C "$REL" rev-parse -q --verify "refs/tags/$1^{commit}" 2>/dev/null; }
head_commit()  { git -C "$REL" rev-parse HEAD; }
porcelain()    { git -C "$REL" status --porcelain; }
all_tags()     { git -C "$REL" tag --list; }
# The files the commits after BASE touch, space-joined in sorted order.
commit_files() { git -C "$REL" diff --name-only "$BASE" HEAD | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
manifest_version() { git -C "$REL" show "$1:Cargo.toml" 2>/dev/null | sed -n 's/^version = "\(.*\)"/\1/p'; }

# assert_no_release <label> -> the block stopped: nothing was committed or
# tagged and the step after it never ran.
assert_no_release() {
    assert_eq "$1: the apply block exits non-zero" "non-zero" "$(apply_rc_class)"
    assert_eq "$1: the step after the block is never reached" "0" "$NEXT_STEP_REACHED"
    assert_eq "$1: no release tag was created" "" "$(all_tags)"
    assert_eq "$1: no commit was made" "$BASE" "$(head_commit)"
}

# assert_release <label> <expected commit files> -> one release commit holding
# exactly those files, its annotated tag, the approved entry in the tagged
# tree, and a clean working tree.
assert_release() {
    assert_eq "$1: the apply block exits zero" "zero" "$(apply_rc_class)"
    assert_eq "$1: the step after the block is reached" "1" "$NEXT_STEP_REACHED"
    assert_eq "$1: v1.0.1 is the only tag" "v1.0.1" "$(all_tags)"
    assert_eq "$1: v1.0.1 is an annotated tag" "tag" "$(git -C "$REL" cat-file -t v1.0.1 2>/dev/null)"
    assert_eq "$1: v1.0.1 points at HEAD" "$(head_commit)" "$(tag_commit v1.0.1)"
    assert_eq "$1: exactly one commit was added" "1" "$(git -C "$REL" rev-list --count "$BASE..HEAD")"
    assert_eq "$1: that commit holds exactly the approved changelog edit and the bumped files" \
        "$2" "$(commit_files)"
    assert_contains "$1: the tagged CHANGELOG.md carries the approved entry" \
        "$(git -C "$REL" show v1.0.1:CHANGELOG.md 2>/dev/null)" "$APPROVED_ENTRY"
    assert_eq "$1: the working tree is clean" "" "$(porcelain)"
}

build_tool_fixture() {
    case "$1" in
        cargo-release) build_cargo_fixture "$2" "${3:-tracked}" ;;
        bumpversion)   build_bump_fixture "$2" setup.cfg "${3:-tracked}" ;;
        bump2version)  build_bump_fixture "$2" .bumpversion.cfg "${3:-tracked}" ;;
    esac
}

# Exercise the same first-release path with the stand-ins and installed tools.
check_first_release() {
    local tool="$1" bin="$2" label="$3" files="$4"
    build_tool_fixture "$tool" "$label-first" first-release
    assert_eq "$label: step 1 bootstrapped the changelog" "?? CHANGELOG.md" "$(porcelain)"
    run_published_apply "$tool" "$bin" 1.0.1
    assert_release "$label first release" "$files"
}

check_unrelated_edits() {
    local tool="$1" bin="$2" label="$3" mode before index
    for mode in staged unstaged; do
        build_tool_fixture "$tool" "$label-$mode"
        printf 'Draft edit.\n' >> "$REL/README.md"
        if [[ "$mode" == staged ]]; then git -C "$REL" add -- README.md || exit 1; fi
        before="$(porcelain)"
        index="$(git -C "$REL" write-tree)"
        run_published_apply "$tool" "$bin" 1.0.1
        assert_no_release "$label $mode README"
        assert_eq "$label $mode: same staged content" "$index" "$(git -C "$REL" write-tree)"
        assert_eq "$label $mode: same working tree changes, version files untouched" "$before" "$(porcelain)"
        assert_contains "$label $mode: draft preserved" "$(cat "$REL/README.md")" "Draft edit."
        assert_contains "$label $mode: approved entry preserved" "$(cat "$REL/CHANGELOG.md")" "$APPROVED_ENTRY"
        assert_contains "$label $mode: diagnostic identifies unrelated path" "$APPLY_OUT" "README.md"
        if [[ "$bin" == "$STUB" ]]; then
            assert_eq "$label $mode: tool was never invoked" "" "$STUB_ARGS"
        fi
    done
}

# Simulate another writer during the bump. Even a staged file must stay out
# of the tag, with the index and worktree versions preserved separately.
check_edit_during_bump() {
    local tool="$1" wrapper="$SCRATCH/late-$1" files="$2" label="$1 edit during bump"
    build_tool_fixture "$tool" "late-$tool"
    mkdir -p "$wrapper"
    cat > "$wrapper/$tool" <<'WRAPPER'
#!/bin/sh
if [ "$1" = patch ] || [ "$2" = version ]; then
    printf 'Staged draft.\n' > README.md && git add -- README.md || exit 1
    printf 'Working draft.\n' > README.md || exit 1
fi
exec "$STUB_TOOL" "$@"
WRAPPER
    chmod +x "$wrapper/$tool"
    STUB_TOOL="$STUB/$tool" run_published_apply "$tool" "$wrapper" 1.0.1
    assert_eq "$label: release succeeded" zero "$(apply_rc_class)"
    assert_eq "$label: tag points to release commit" "$(head_commit)" "$(tag_commit v1.0.1)"
    assert_eq "$label: commit holds exactly the release files" "$files" "$(commit_files)"
    assert_eq "$label: tag contains original README" "Project overview." "$(git -C "$REL" show v1.0.1:README.md)"
    assert_eq "$label: staged draft preserved" "Staged draft." "$(git -C "$REL" show :README.md)"
    assert_eq "$label: unstaged draft preserved" "Working draft." "$(cat "$REL/README.md")"
}

check_configured_changelog() {
    local tool="$1" bin="$2" label="$3" cfg="$4"
    build_bump_fixture "$label-configured-changelog" "$cfg" tracked $'\n[bumpversion:file:CHANGELOG.md]'
    printf '\n- Fix upgrades from 1.0.0.\n' >> "$REL/CHANGELOG.md"
    run_published_apply "$tool" "$bin" 1.0.1
    assert_contains "$label: tool rewrote the approved bullet" "$(cat "$REL/CHANGELOG.md")" 'Fix upgrades from 1.0.1.'
    assert_no_release "$label configured changelog"
    assert_contains "$label: diagnostic identifies the changed notes" "$APPLY_OUT" "approved CHANGELOG.md"
}

check_commit_hook_release_files() {
    local tool="$1" bin="$2" label="$3" hook file approved original
    local -a version_files
    build_tool_fixture "$tool" "$label-hook-changelog"
    hook="$(git -C "$REL" config core.hooksPath)/pre-commit"
    cat > "$hook" <<'HOOK'
#!/bin/sh
# Leave the approved working copy in place while substituting the committed blob.
cp CHANGELOG.md "$0.approved" &&
    printf 'Hook-generated notes.\n' > CHANGELOG.md &&
    git add -- CHANGELOG.md &&
    mv "$0.approved" CHANGELOG.md
HOOK
    chmod +x "$hook"
    run_published_apply "$tool" "$bin" 1.0.1
    assert_eq "$label: hook changed the committed changelog" 'Hook-generated notes.' "$(git -C "$REL" show HEAD:CHANGELOG.md)"
    assert_contains "$label: working copy still has approved notes" "$(cat "$REL/CHANGELOG.md")" "$APPROVED_ENTRY"
    assert_eq "$label: hook mismatch stops the release" non-zero "$(apply_rc_class)"
    assert_eq "$label: the step after the block is never reached" 0 "$NEXT_STEP_REACHED"
    assert_eq "$label: the hook-modified commit has no tag" "" "$(all_tags)"
    assert_contains "$label: diagnostic identifies the commit to inspect" "$APPLY_OUT" "$(head_commit)"

    case "$tool" in
        cargo-release) version_files=(Cargo.toml Cargo.lock) ;;
        bumpversion) version_files=(VERSION setup.cfg) ;;
        bump2version) version_files=(VERSION .bumpversion.cfg) ;;
    esac
    for file in "${version_files[@]}"; do
        build_tool_fixture "$tool" "$label-hook-$file"
        original="$(git -C "$REL" show "HEAD:$file")"
        approved="$(cat "$REL/CHANGELOG.md")"
        hook="$(git -C "$REL" config core.hooksPath)/pre-commit"
        printf '#!/bin/sh\ngit --literal-pathspecs restore --source=HEAD --staged -- "%s"\n' "$file" > "$hook"
        chmod +x "$hook"
        run_published_apply "$tool" "$bin" 1.0.1
        assert_eq "$label: hook restored $file in the commit" "$original" "$(git -C "$REL" show "HEAD:$file")"
        assert_contains "$label: working $file still has the bump" "$(cat "$REL/$file")" "1.0.1"
        assert_eq "$label: committed changelog still matches approved notes" "$approved" "$(git -C "$REL" show HEAD:CHANGELOG.md)"
        assert_eq "$label $file: hook mismatch stops the release" non-zero "$(apply_rc_class)"
        assert_eq "$label $file: the step after the block is never reached" 0 "$NEXT_STEP_REACHED"
        assert_eq "$label $file: the hook-modified commit has no tag" "" "$(all_tags)"
        assert_eq "$label $file: local commit remains for inspection" 1 "$(git -C "$REL" rev-list --count "$BASE..HEAD")"
        assert_contains "$label $file: diagnostic identifies the changed path" "$APPLY_OUT" "$file"
        assert_contains "$label $file: diagnostic identifies the commit to inspect" "$APPLY_OUT" "$(head_commit)"
    done
}

# Exercise the tool's legacy list, recursive glob and labelled file sections.
check_configured_version_files() {
    local tool="$1" bin="$2" cfg="$3" files="$4"
    build_bump_fixture "real-$tool-configured-files" "$cfg" tracked 'files = legacy'
    mkdir -p "$REL/versions/sub"
    printf '1.0.0\n' > "$REL/legacy"
    printf '1.0.0\n' > "$REL/versions/sub/pkg.ver"
    printf '1.0.0\n' > "$REL/ver [a]"
    ln -s 'ver [a]' "$REL/current version"
    printf '\n[bumpversion:file (alias):current version]\n\n[bumpversion:glob:versions/**/*.ver]\n' >> "$REL/$cfg"
    git -C "$REL" add -- "$cfg" legacy versions ':(literal)ver [a]' 'current version' || exit 1
    git -C "$REL" commit -qm "track additional version files" || exit 1
    BASE="$(head_commit)"
    run_published_apply "$tool" "$bin" 1.0.1
    assert_release "$tool configured paths" "$files"
    local file
    for file in legacy 'ver [a]' versions/sub/pkg.ver; do
        assert_eq "$tool: tagged $file contains the bump" "1.0.1" "$(git -C "$REL" show "v1.0.1:$file")"
    done
}

# The generic commit/tag step must never bypass a tool's signing policy.
check_bump_signing() {
    local tool="$1" bin="$2" label="$3" cfg="$4" mode setting
    for mode in sign-tags sign-tags-false commit-signing; do
        case "$mode" in
            sign-tags) setting='sign_tags = true' ;;
            sign-tags-false) setting='sign_tags = false' ;;
            commit-signing) setting='commit_args = -S' ;;
        esac
        build_bump_fixture "$label-$mode" "$cfg" crlf "$setting"
        run_published_apply "$tool" "$bin" 1.0.1
        assert_no_release "$label $mode"
        assert_contains "$label $mode: directs user to project release procedure" "$APPLY_OUT" "Use the project's release procedure"
        assert_eq "$label $mode: only the approved edit remains" " M CHANGELOG.md" "$(porcelain)"
        assert_eq "$label $mode: VERSION is unchanged" "1.0.0" "$(cat "$REL/VERSION")"
    done
}

# The tool hands every commit_args line to its own git commit. Phase 5 makes
# the release commit instead, so a configured option (a sign-off, a hook
# bypass) must stop the release before the bump rather than be dropped.
check_bump_commit_args() {
    local tool="$1" bin="$2" label="$3" cfg="$4" files="$5" mode setting option
    for mode in signoff signoff-short no-verify multiline; do
        case "$mode" in
            signoff)       setting='commit_args = --signoff'; option='--signoff' ;;
            signoff-short) setting='commit_args = -s'; option='-s' ;;
            no-verify)     setting='commit_args = --no-verify'; option='--no-verify' ;;
            multiline)     setting=$'commit_args =\n    --quiet\n    --signoff'; option='--quiet --signoff' ;;
        esac
        build_bump_fixture "$label-commit-args-$mode" "$cfg" tracked "$setting"
        run_published_apply "$tool" "$bin" 1.0.1
        assert_no_release "$label commit_args $mode"
        assert_contains "$label commit_args $mode: names the configured options" "$APPLY_OUT" "(commit_args: $option)"
        assert_contains "$label commit_args $mode: directs user to project release procedure" "$APPLY_OUT" "Use the project's release procedure"
        assert_eq "$label commit_args $mode: only the approved edit remains" " M CHANGELOG.md" "$(porcelain)"
        assert_eq "$label commit_args $mode: VERSION is unchanged" "1.0.0" "$(cat "$REL/VERSION")"
        assert_eq "$label commit_args $mode: did not invoke the bump" "no" "$(invoked_with patch)"
    done

    # No configured option: the release proceeds, and Phase 5 adds no sign-off
    # that the project did not ask for.
    build_bump_fixture "$label-commit-args-empty" "$cfg" tracked 'commit_args ='
    run_published_apply "$tool" "$bin" 1.0.1
    assert_release "$label empty commit_args" "$files"
    assert_eq "$label empty commit_args: the tagged commit carries no sign-off" "" \
        "$(git -C "$REL" show -s --format='%(trailers:key=Signed-off-by)' 'v1.0.1^{commit}' 2>/dev/null)"
}

check_bump_tag_policy() {
    local tool="$1" bin="$2" label="$3" cfg="$4" files="$5"
    build_bump_fixture "$label-custom-tag" "$cfg" crlf 'tag_name = build-{new_version}'
    run_published_apply "$tool" "$bin" 1.0.1
    assert_no_release "$label custom tag"
    assert_contains "$label custom tag: explains the tag policy" "$APPLY_OUT" "tag_name"
    assert_contains "$label custom tag: directs user to project release procedure" "$APPLY_OUT" "Use the project's release procedure"
    assert_eq "$label custom tag: only the approved edit remains" " M CHANGELOG.md" "$(porcelain)"
    assert_eq "$label custom tag: did not invoke the bump" "no" "$(invoked_with patch)"

    build_bump_fixture "$label-standard-tag" "$cfg" tracked 'tag_name = v{new_version}'
    run_published_apply "$tool" "$bin" 1.0.1
    assert_release "$label compatible tag" "$files"
}

# An unreachable tag is excluded from the release baseline, but it still
# occupies the exact ref that Phase 5 will create.
check_existing_tag() {
    local tool="$1" bin="$2" label="$3" sibling tag_oid
    build_tool_fixture "$tool" "$label-existing-tag"
    sibling="$(git -C "$REL" commit-tree "$BASE^{tree}" -p "$BASE" -m sibling)" || exit 1
    git -C "$REL" branch sibling "$sibling" || exit 1
    git -C "$REL" tag -a v1.0.1 "$sibling" -m existing || exit 1
    tag_oid="$(git -C "$REL" rev-parse refs/tags/v1.0.1)"
    # Create a different main commit, keeping the approved edit uncommitted.
    git -C "$REL" commit --allow-empty -qm main || exit 1
    BASE="$(head_commit)"
    assert_eq "$label existing tag: no tag is reachable from HEAD" "" "$(git -C "$REL" tag --merged HEAD)"
    run_published_apply "$tool" "$bin" 1.0.1
    assert_eq "$label existing tag: the apply block exits non-zero" "non-zero" "$(apply_rc_class)"
    assert_eq "$label existing tag: the step after the block is never reached" "0" "$NEXT_STEP_REACHED"
    assert_eq "$label existing tag: no commit was made" "$BASE" "$(head_commit)"
    assert_eq "$label existing tag: the original tag ref is unchanged" "$tag_oid" "$(git -C "$REL" rev-parse refs/tags/v1.0.1)"
    assert_eq "$label existing tag: the original tag is the only tag" "v1.0.1" "$(all_tags)"
    assert_eq "$label existing tag: only the approved edit remains" " M CHANGELOG.md" "$(porcelain)"
    assert_contains "$label existing tag: the approved entry remains available" "$(cat "$REL/CHANGELOG.md")" "$APPROVED_ENTRY"
    assert_contains "$label existing tag: explains the stop" "$APPLY_OUT" "v1.0.1 already exists"
    assert_eq "$label existing tag: did not invoke the version step" "no" "$(invoked_with version)"
    assert_eq "$label existing tag: did not invoke the Python bump" "no" "$(invoked_with patch)"
}

check_cargo_config() {
    local bin="$1" label="$2" mode config files
    for mode in forbidden negated workspace; do
        case "$mode" in
            forbidden) build_cargo_fixture "$label-$mode" tracked 'allow-branch = ["release"]' ;;
            negated) build_cargo_fixture "$label-$mode" tracked 'allow-branch = ["*", "!main"]' ;;
            workspace) build_workspace_fixture "$label-$mode" forbidden ;;
        esac
        STUB_MODE="$mode" run_published_apply cargo-release "$bin" 1.0.1
        assert_no_release "$label $mode branch policy"
        assert_contains "$label $mode: explains the stop" "$APPLY_OUT" "allow-branch"
        assert_eq "$label $mode: only the approved edit remains" " M CHANGELOG.md" "$(porcelain)"
    done

    build_cargo_fixture "$label-permitted" tracked 'allow-branch = ["main", "release"]'
    STUB_MODE=permitted run_published_apply cargo-release "$bin" 1.0.1
    assert_release "$label permitted branch" "CHANGELOG.md Cargo.lock Cargo.toml"

    for mode in hook replacements; do
        case "$mode" in
            hook) config='pre-release-hook = ["false"]' ;;
            replacements) config='pre-release-replacements = [{file = "VERSION", search = "1.0.0", replace = "{{version}}"}]' ;;
        esac
        build_cargo_fixture "$label-$mode" tracked "$config"
        STUB_MODE="$mode" run_published_apply cargo-release "$bin" 1.0.1
        assert_no_release "$label $mode"
        assert_contains "$label $mode: explains why the project release procedure is needed" "$APPLY_OUT" "pre-release hook or replacements"
        assert_eq "$label $mode: stopped before changing versions" " M CHANGELOG.md" "$(porcelain)"
    done

    for mode in sign-commit sign-tag signed-workspace; do
        if [[ "$mode" == signed-workspace ]]; then
            build_workspace_fixture "$label-$mode" "$mode"
        else
            build_cargo_fixture "$label-$mode" tracked "$mode = true"
        fi
        STUB_MODE="$mode" run_published_apply cargo-release "$bin" 1.0.1
        assert_no_release "$label $mode"
        assert_contains "$label $mode: directs user to project release procedure" "$APPLY_OUT" "Use the project's release procedure"
        assert_eq "$label $mode: stopped before changing versions" " M CHANGELOG.md" "$(porcelain)"
        assert_eq "$label $mode: did not invoke the version step" "no" "$(invoked_with version)"
    done

    for mode in custom-tag custom-prefix no-tag; do
        case "$mode" in
            custom-tag) config='tag-name = "build-{{version}}"' ;;
            custom-prefix) config='tag-prefix = "build-"' ;;
            no-tag) config='tag = false' ;;
        esac
        build_cargo_fixture "$label-$mode" tracked "$config"
        STUB_MODE="$mode" run_published_apply cargo-release "$bin" 1.0.1
        assert_no_release "$label $mode"
        assert_contains "$label $mode: directs user to project release procedure" "$APPLY_OUT" "Use the project's release procedure"
        assert_eq "$label $mode: only the approved edit remains" " M CHANGELOG.md" "$(porcelain)"
        assert_eq "$label $mode: did not invoke the version step" "no" "$(invoked_with version)"
    done
    for mode in workspace-custom-tag member-no-tag; do
        build_workspace_fixture "$label-$mode" "$mode"
        STUB_MODE="$mode" run_published_apply cargo-release "$bin" 1.0.1
        assert_no_release "$label $mode"
        assert_contains "$label $mode: directs user to project release procedure" "$APPLY_OUT" "Use the project's release procedure"
        assert_eq "$label $mode: only the approved edit remains" " M CHANGELOG.md" "$(porcelain)"
        assert_eq "$label $mode: did not invoke the version step" "no" "$(invoked_with version)"
    done

    build_cargo_fixture "$label-standard-tag" tracked 'tag-name = "v{{version}}"'
    STUB_MODE=standard-tag run_published_apply cargo-release "$bin" 1.0.1
    assert_release "$label compatible tag" "CHANGELOG.md Cargo.lock Cargo.toml"

    for mode in excluded all; do
        build_workspace_fixture "$label-$mode" "$mode"
        files="CHANGELOG.md Cargo.lock one/Cargo.toml"
        if [[ "$mode" == all ]]; then files+=" two/Cargo.toml"; fi
        STUB_MODE="$mode" run_published_apply cargo-release "$bin" 1.0.1
        assert_release "$label $mode" "$files"
        assert_contains "$label $mode: nested metadata is preserved" "$(git -C "$REL" show v1.0.1:one/Cargo.toml)" 'version = "3.2.1"'
    done
}

# The version tool updates a dependent's requirement before a separate writer
# stages one draft of the independent manifest and leaves another on disk.
check_workspace_manifest_edits() {
    local bin="$1" label="$2" wrapper="$SCRATCH/$2-manifest-wrapper" original mode
    build_workspace_fixture "$label-manifest-edits" dependent
    original="$(cat "$REL/other/Cargo.toml")"
    mkdir -p "$wrapper"
    cat > "$wrapper/cargo-release" <<'WRAPPER'
#!/bin/sh
"$VERSION_BINARY" "$@" || exit $?
if [ "$2" = version ]; then
    case "${DURING_BUMP:-independent}" in
        independent)
            printf 'draft = "staged"\n' >> other/Cargo.toml && git add -- other/Cargo.toml || exit 1
            printf '# Working draft.\n' >> other/Cargo.toml || exit 1 ;;
        mixed) printf '[package.metadata.editor]\ndraft = true\n' >> two/Cargo.toml || exit 1 ;;
        staged) git add -- two/Cargo.toml && printf '# Unstaged draft.\n' >> two/Cargo.toml || exit 1 ;;
    esac
fi
WRAPPER
    chmod +x "$wrapper/cargo-release"
    STUB_MODE=dependent VERSION_BINARY="$bin/cargo-release" run_published_apply cargo-release "$wrapper" 1.0.1
    assert_eq "$label: workspace release succeeded" zero "$(apply_rc_class)"
    assert_eq "$label: release tag points to HEAD" "$(head_commit)" "$(tag_commit v1.0.1)"
    assert_eq "$label: release includes the selected crate and its dependent" \
        "CHANGELOG.md Cargo.lock one/Cargo.toml two/Cargo.toml" "$(commit_files)"
    assert_contains "$label: tagged dependent requires the bumped crate" \
        "$(git -C "$REL" show v1.0.1:two/Cargo.toml)" 'version = "=1.0.1"'
    assert_eq "$label: independent tagged manifest" "$original" "$(git -C "$REL" show v1.0.1:other/Cargo.toml)"
    assert_eq "$label: independent staged manifest" "$original"$'\ndraft = "staged"' "$(git -C "$REL" show :other/Cargo.toml)"
    assert_eq "$label: independent working manifest" "$original"$'\ndraft = "staged"\n# Working draft.' "$(cat "$REL/other/Cargo.toml")"

    for mode in mixed staged; do
        build_workspace_fixture "$label-overlap-$mode" dependent
        DURING_BUMP="$mode" STUB_MODE=dependent VERSION_BINARY="$bin/cargo-release" run_published_apply cargo-release "$wrapper" 1.0.1
        assert_no_release "$label $mode edits in the dependent manifest"
        if [[ "$mode" == mixed ]]; then
            assert_contains "$label: identifies mixed changes" "$APPLY_OUT" 'two/Cargo.toml has other edits'
            assert_eq "$label: mixed manifest remains unstaged" "" "$(git -C "$REL" diff --cached --name-only)"
        else
            assert_contains "$label: identifies index overlap" "$APPLY_OUT" 'staged changes'
            assert_contains "$label: index retains the staged dependency" "$(git -C "$REL" show :two/Cargo.toml)" 'version = "=1.0.1"'
            assert_not_contains "$label: staged manifest preserved" "$(git -C "$REL" show :two/Cargo.toml)" '# Unstaged draft.'
            assert_contains "$label: working manifest preserved" "$(cat "$REL/two/Cargo.toml")" '# Unstaged draft.'
        fi
    done
}

# cargo-release can create the workspace lockfile for the first time.
check_new_cargo_lock() {
    local bin="$1" label="$2" shell files
    for shell in bash zsh; do
        if ! command -v "$shell" >/dev/null 2>&1; then
            skip "$label: new Cargo.lock under $shell" "$shell is not installed"
            continue
        fi
        build_workspace_fixture "$label-new-lock-$shell" all missing
        STUB_MODE=all run_published_apply cargo-release "$bin" 1.0.1 "$shell"
        files="CHANGELOG.md Cargo.lock one/Cargo.toml two/Cargo.toml"
        assert_release "$label new lock under $shell" "$files"
        assert_contains "$label $shell: the tagged lockfile has the new version" \
            "$(git -C "$REL" show v1.0.1:Cargo.lock 2>/dev/null)" 'version = "1.0.1"'
    done

    build_workspace_fixture "$label-ignored-lock" all ignored
    STUB_MODE=all run_published_apply cargo-release "$bin" 1.0.1
    assert_release "$label ignored lock" "CHANGELOG.md one/Cargo.toml two/Cargo.toml"
    assert_contains "$label: the ignored lockfile was generated locally" \
        "$(cat "$REL/Cargo.lock")" 'version = "1.0.1"'
}

# assert_refused_commit <label> -> a pre-commit hook rejects the release
# commit: never tag an uncommitted bump.
assert_refused_commit() {
    assert_eq "$1: the apply block exits non-zero" "non-zero" "$(apply_rc_class)"
    assert_eq "$1: the step after the block is never reached" "0" "$NEXT_STEP_REACHED"
    assert_eq "$1: no commit was made" "$BASE" "$(head_commit)"
    assert_eq "$1: no release tag was created" "" "$(all_tags)"
}

# install_rejecting_hook -> the fixture's next `git commit` is refused.
install_rejecting_hook() {
    local hooks_dir
    hooks_dir="$(git -C "$REL" config core.hooksPath)"
    printf '#!/bin/sh\necho "pre-commit: rejected" >&2\nexit 1\n' > "$hooks_dir/pre-commit"
    chmod +x "$hooks_dir/pre-commit"
}

echo "release.md Phase 5 self-committing tools release-commit test suite"
echo "====================================================================="
echo ""

# ---------------------------------------------------------------------------
echo "-- case 0: the published apply block was lifted intact --"
# ---------------------------------------------------------------------------
# If release.md is ever restructured so the lift above captures nothing (or a
# different block), every later case would run the wrong code; fail here,
# loudly, instead.
LIFTED="$(cat "$PUBLISHED_APPLY_BLOCK")"
assert_matches "lifted block is not empty" "$LIFTED" '.'
assert_contains "lifted block is Phase 5's tool dispatch" "$LIFTED" 'case "$VERSION_TOOL" in'
assert_contains "lifted block defines release_commit" "$LIFTED" 'release_commit() ('
FILLED="$SCRATCH/published-phase5-apply-filled.sh"
sed "s/<level>/patch/g" "$PUBLISHED_APPLY_BLOCK" > "$FILLED"
if bash -n "$FILLED" 2>"$SCRATCH/syntax.err"; then
    ok "lifted block parses once <level> is filled in"
else
    no "lifted block parses once <level> is filled in" "$(cat "$SCRATCH/syntax.err")"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- stub cases: the published arms' own logic, with stand-in tools --"
# ---------------------------------------------------------------------------

for tool in bumpversion bump2version; do
    # Phase 2 picks the bumpversion arm for a setup.cfg, the bump2version arm
    # only for a .bumpversion.cfg.
    if [[ "$tool" == bumpversion ]]; then cfg=setup.cfg; files="CHANGELOG.md VERSION setup.cfg"
    else cfg=.bumpversion.cfg; files=".bumpversion.cfg CHANGELOG.md VERSION"; fi

    echo ""
    echo "-- $tool: tracked changelog + config -> one release commit, tagged --"
    build_bump_fixture "stub-$tool" "$cfg" crlf
    assert_eq "fixture: step 1 left exactly the approved CHANGELOG edit uncommitted" \
        " M CHANGELOG.md" "$(porcelain)"
    assert_eq "fixture: no tag exists yet" "" "$(all_tags)"
    run_published_apply "$tool" "$STUB" 1.0.1
    assert_contains "$tool: read back a bumped CRLF config" "$(cat "$REL/$cfg")" $'current_version = 1.0.1\r'
    assert_release "$tool" "$files"
    assert_eq "$tool: the tagged VERSION file is at 1.0.1" "1.0.1" "$(git -C "$REL" show v1.0.1:VERSION 2>/dev/null)"
    assert_eq "$tool: the tool was told the confirmed version" "yes" "$(invoked_with 1.0.1)"
    assert_eq "$tool: the tool was told --new-version" "yes" "$(invoked_with --new-version)"
    assert_eq "$tool: the tool was told the level" "yes" "$(invoked_with patch)"
    assert_eq "$tool: the tool was allowed onto the edited tree" "yes" "$(invoked_with --allow-dirty)"
    assert_eq "$tool: the tool was told not to commit" "yes" "$(invoked_with --no-commit)"
    assert_eq "$tool: the tool was told not to tag" "yes" "$(invoked_with --no-tag)"
    assert_eq "$tool: the tool was not told to commit" "no" "$(invoked_with --commit)"
    assert_eq "$tool: the tool was not told to tag" "no" "$(invoked_with --tag)"

    check_first_release "$tool" "$STUB" "stub-$tool" "$files"
    check_configured_changelog "$tool" "$STUB" "stub-$tool" "$cfg"
    check_commit_hook_release_files "$tool" "$STUB" "stub-$tool"
    check_bump_signing "$tool" "$STUB" "stub-$tool" "$cfg"
    check_bump_commit_args "$tool" "$STUB" "stub-$tool" "$cfg" "$files"
    check_bump_tag_policy "$tool" "$STUB" "stub-$tool" "$cfg" "$files"
    check_edit_during_bump "$tool" "$files"
    check_unrelated_edits "$tool" "$STUB" "stub-$tool"
    check_existing_tag "$tool" "$STUB" "stub-$tool"

    echo ""
    echo "-- $tool: the tool fails -> no commit, no release tag --"
    build_bump_fixture "stub-$tool-fail" "$cfg"
    STUB_MODE=fail run_published_apply "$tool" "$STUB" 1.0.1
    assert_no_release "failed bump"
    assert_eq "failed bump: VERSION still reads 1.0.0" "1.0.0" "$(cat "$REL/VERSION")"
    assert_eq "failed bump: the approved CHANGELOG edit is still in the working tree" \
        " M CHANGELOG.md" "$(porcelain)"

    echo ""
    echo "-- $tool: the tool writes another version -> read-back stops before the commit --"
    build_bump_fixture "stub-$tool-other" "$cfg"
    STUB_MODE=other run_published_apply "$tool" "$STUB" 1.0.1
    assert_no_release "version mismatch"
    assert_contains "version mismatch: the error names the version found" "$APPLY_OUT" "9.9.9"
    assert_contains "version mismatch: the error names the version expected" "$APPLY_OUT" "1.0.1"
    assert_eq "version mismatch: nothing is left staged" "" "$(git -C "$REL" diff --cached --name-only)"

    echo ""
    echo "-- $tool: the tool exits 0 without bumping -> read-back stops before the commit --"
    build_bump_fixture "stub-$tool-noop" "$cfg"
    STUB_MODE=noop run_published_apply "$tool" "$STUB" 1.0.1
    assert_no_release "silent no-op"
    assert_contains "silent no-op: the error names the version still on disk" "$APPLY_OUT" "1.0.0"

    echo ""
    echo "-- $tool: the release commit is refused -> no release tag --"
    build_bump_fixture "stub-$tool-hook" "$cfg"
    install_rejecting_hook
    run_published_apply "$tool" "$STUB" 1.0.1
    assert_refused_commit "refused commit"
done

if ! command -v cargo >/dev/null 2>&1; then
    skip "cargo-release stub cases (the published arm's read-back runs cargo)" "cargo not installed"
else
    echo ""
    echo "-- cargo-release: tracked changelog + manifest + lockfile -> one release commit, tagged --"
    build_cargo_fixture stub-cargo
    assert_eq "fixture: step 1 left exactly the approved CHANGELOG edit uncommitted" \
        " M CHANGELOG.md" "$(porcelain)"
    run_published_apply cargo-release "$STUB" 1.0.1
    assert_release "cargo-release" "CHANGELOG.md Cargo.lock Cargo.toml"
    assert_eq "cargo-release: the tagged Cargo.toml is at 1.0.1" "1.0.1" "$(manifest_version v1.0.1)"
    assert_eq "cargo-release: only the version step was requested" "yes" "$(invoked_with version)"
    assert_eq "cargo-release: the tool was told the confirmed version" "yes" "$(invoked_with 1.0.1)"
    assert_eq "cargo-release: the tool was told --execute" "yes" "$(invoked_with --execute)"
    assert_eq "cargo-release: the tool was told --no-confirm, so it cannot stop on a terminal prompt" \
        "yes" "$(invoked_with --no-confirm)"
    assert_eq "cargo-release: the tool was not asked to derive a version from the level" "no" "$(invoked_with patch)"
    assert_eq "cargo-release: the tool was not told to publish" "no" "$(invoked_with --publish)"

    check_first_release cargo-release "$STUB" stub-cargo "CHANGELOG.md Cargo.lock Cargo.toml"
    check_commit_hook_release_files cargo-release "$STUB" stub-cargo
    check_cargo_config "$STUB" stub-cargo
    check_edit_during_bump cargo-release "CHANGELOG.md Cargo.lock Cargo.toml"
    check_unrelated_edits cargo-release "$STUB" stub-cargo
    check_existing_tag cargo-release "$STUB" stub-cargo
    check_workspace_manifest_edits "$STUB" stub-cargo
    check_new_cargo_lock "$STUB" stub-cargo
    build_workspace_fixture stub-partial all
    STUB_MODE=partial run_published_apply cargo-release "$STUB" 1.0.1
    assert_no_release "a selected package still reads the old version"

    echo ""
    echo "-- cargo-release: the tool fails -> no commit, no release tag --"
    build_cargo_fixture stub-cargo-fail
    STUB_MODE=fail run_published_apply cargo-release "$STUB" 1.0.1
    assert_no_release "failed bump"
    assert_eq "failed bump: Cargo.toml still reads 1.0.0" "1.0.0" "$(sed -n 's/^version = "\(.*\)"/\1/p' "$REL/Cargo.toml")"

    echo ""
    echo "-- cargo-release: the tool writes another version -> read-back stops before the commit --"
    build_cargo_fixture stub-cargo-other
    STUB_MODE=other run_published_apply cargo-release "$STUB" 1.0.1
    assert_no_release "version mismatch"
    assert_contains "version mismatch: the error names the version found" "$APPLY_OUT" "9.9.9"
    assert_eq "version mismatch: nothing is left staged" "" "$(git -C "$REL" diff --cached --name-only)"

    echo ""
    echo "-- cargo-release: the tool exits 0 without bumping -> read-back stops before the commit --"
    build_cargo_fixture stub-cargo-noop
    STUB_MODE=noop run_published_apply cargo-release "$STUB" 1.0.1
    assert_no_release "silent no-op"
    assert_contains "silent no-op: the error names the version still on disk" "$APPLY_OUT" "1.0.0"

    echo ""
    echo "-- cargo-release: the release commit is refused -> no release tag --"
    build_cargo_fixture stub-cargo-hook
    install_rejecting_hook
    run_published_apply cargo-release "$STUB" 1.0.1
    assert_refused_commit "refused commit"
fi

# ---------------------------------------------------------------------------
echo ""
echo "-- real tools: the published arms against cargo-release, bumpversion and bump2version --"
# ---------------------------------------------------------------------------
# The contract check. A tool that is not installed is a SKIP with the tool
# named, never a pass: the stub cases above say nothing about the real tool.
for tool in cargo-release bumpversion bump2version; do
    real_bin=""
    if command -v "$tool" >/dev/null 2>&1 && { [[ "$tool" != cargo-release ]] || command -v cargo >/dev/null 2>&1; }; then
        real_bin="$(CDPATH='' cd -- "$(dirname "$(command -v "$tool")")" && pwd)"
    fi
    if [[ -z "$real_bin" ]]; then
        skip "real $tool: tracked changelog -> one release commit, tagged" "$tool is not installed"
        continue
    fi
    if [[ "$tool" == cargo-release ]]; then
        build_cargo_fixture "real-$tool"
        files="CHANGELOG.md Cargo.lock Cargo.toml"
    elif [[ "$tool" == bumpversion ]]; then
        cfg=setup.cfg
        build_bump_fixture "real-$tool" "$cfg" crlf
        files="CHANGELOG.md VERSION setup.cfg"
    else
        cfg=.bumpversion.cfg
        build_bump_fixture "real-$tool" "$cfg" crlf
        files=".bumpversion.cfg CHANGELOG.md VERSION"
    fi
    assert_eq "real $tool: fixture: step 1 left exactly the approved CHANGELOG edit uncommitted" \
        " M CHANGELOG.md" "$(porcelain)"
    run_published_apply "$tool" "$real_bin" 1.0.1
    if [[ "$tool" != cargo-release ]]; then
        assert_contains "real $tool: read back a bumped CRLF config" "$(cat "$REL/$cfg")" $'current_version = 1.0.1\r'
    fi
    assert_release "real $tool" "$files"
    check_first_release "$tool" "$real_bin" "real-$tool" "$files"
    check_unrelated_edits "$tool" "$real_bin" "real-$tool"
    check_commit_hook_release_files "$tool" "$real_bin" "real-$tool"
    check_existing_tag "$tool" "$real_bin" "real-$tool"
    if [[ "$tool" == cargo-release ]]; then
        check_cargo_config "$real_bin" real-cargo
        check_workspace_manifest_edits "$real_bin" real-cargo
        check_new_cargo_lock "$real_bin" real-cargo
    else
        if [[ "$cfg" == setup.cfg ]]; then extra_files="CHANGELOG.md VERSION legacy setup.cfg ver [a] versions/sub/pkg.ver"
        else extra_files=".bumpversion.cfg CHANGELOG.md VERSION legacy ver [a] versions/sub/pkg.ver"; fi
        check_configured_changelog "$tool" "$real_bin" "real-$tool" "$cfg"
        check_configured_version_files "$tool" "$real_bin" "$cfg" "$extra_files"
        check_bump_signing "$tool" "$real_bin" "real-$tool" "$cfg"
        check_bump_commit_args "$tool" "$real_bin" "real-$tool" "$cfg" "$files"
        check_bump_tag_policy "$tool" "$real_bin" "real-$tool" "$cfg" "$files"
    fi
done

# ---------------------------------------------------------------------------
echo ""
echo "-- doc drift: release.md and release-reference.md still specify what this suite implements --"
# ---------------------------------------------------------------------------
MD="$(cat "$RELEASE_MD")"
REF="$(cat "$RELEASE_REFERENCE_MD")"

assert_contains "release.md directs these arms to the reference functions" "$MD" 'prepend the **Phase 5 release functions** block'
assert_contains "release-reference.md: cargo-release runs only the version step, told the confirmed version" \
    "$REF" '["cargo", "release", "version", sys.argv[1], "--execute", "--no-confirm"]'
assert_contains "release.md: both Python tools use the shared bump" \
    "$MD" 'bumpversion|bump2version) release_commit bumpversion_bump'
assert_contains "release-reference.md: the chosen tool bumps files only, told the confirmed version" \
    "$REF" '"$VERSION_TOOL" "${1}" --new-version "$NEW" --allow-dirty --no-commit --no-tag'
assert_not_contains "release.md no longer runs cargo-release's self-committing, self-pushing release" \
    "$MD" 'cargo release <level> --execute --no-publish'
assert_not_contains "release.md no longer lets bumpversion commit and tag by itself" \
    "$MD" 'bumpversion <level> --tag --commit'
assert_not_contains "release.md no longer lets bump2version commit and tag by itself" \
    "$MD" 'bump2version <level> --tag --commit'
assert_contains "release.md says not to commit or tag again after these arms" \
    "$MD" 'do not commit or tag again after them'

assert_contains "release-reference.md documents the three apply branches" \
    "$REF" '### `cargo-release`, `bumpversion` and `bump2version` apply branches'
assert_contains "release-reference.md names cargo-release's refusal of the edited tree" \
    "$REF" 'uncommitted changes detected, please resolve before release'
assert_contains "release-reference.md names the bump tools' refusal of the edited tree" \
    "$REF" 'Git working directory is not clean'
assert_contains "release-reference.md names the files-only cargo invocation" \
    "$REF" 'cargo release version "$NEW" --execute --no-confirm'
assert_contains "release-reference.md names why --allow-dirty is not the fix by itself" \
    "$REF" '--allow-dirty'
assert_contains "release-reference.md points at this suite" \
    "$REF" 'commands/repo/tests/test-release-selfcommit-arms.sh'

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
