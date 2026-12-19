#!/usr/bin/env bash
# Exercise the published host audit, help, browser and tool-update recipes
# in consumer worktrees and installs (repo#1144).
set -euo pipefail
test_dir="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$test_dir/../../.." && pwd)"
source "$test_dir/lib/assert.sh"
source "$test_dir/lib/git-fixture.sh"
git_fixture_scrub_env
scratch="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$scratch"' EXIT

fixture_home="$scratch/home"
trees="$fixture_home/.gemini/antigravity-cli/worktrees"
owner="$fixture_home/.gemini/owner repo"
live="$trees/live"
mkdir -p "$trees" "$owner" "$scratch/auditor"
git_fixture_init "$owner"
git -C "$owner" -c user.name=fixture -c user.email=fixture@example.invalid commit -q --allow-empty -m initial
git -C "$owner" worktree add -q --detach "$live"
mkdir "$live/target"
# Use a relative gitfile even with Git versions predating --relative-paths.
printf 'gitdir: ../../../owner repo/.git/worktrees/live\n' >"$live/.git"
assert_eq "Git resolves the relative pointer in the live fixture" true \
    "$(git -C "$live" rev-parse --is-inside-work-tree)"

registry="$owner/.git/worktrees"
git -C "$owner" worktree add -q --detach "$trees/stale"
mkdir "$trees/stale/target"
mv "$trees/stale" "$scratch/offline"
git -C "$owner" worktree prune --expire=now
mv "$scratch/offline" "$trees/stale"

mkdir -p "$trees/missing-owner/target" "$trees/dangling/target"
printf 'gitdir: %s/worktrees/lost\n' "$scratch/missing" >"$trees/missing-owner/.git"
ln -s "$scratch/unavailable" "$registry/dangling"
printf 'gitdir: %s/dangling\n' "$registry" >"$trees/dangling/.git"

sed -n "/^python3 - <<'PY'$/,/^PY$/p" "$root/skills/repo/references/host-optimize-worktrees.md" >"$scratch/audit.sh"
audit() { (cd "$scratch/auditor" && HOME="$fixture_home" bash "$scratch/audit.sh"); }
result="$(audit)"
assert_contains "a live relative gitdir stays report-only from another cwd" "$result" "report-only: $live"
assert_contains "an unavailable owner stays report-only" "$result" "report-only: $trees/missing-owner"
assert_contains "a dangling registration stays report-only" "$result" "report-only: $trees/dangling"
assert_contains "a confirmed absent registration is stale" "$result" "stale: $trees/stale"

# An inconsistent gitfile is insufficient proof when the owner still lists
# this directory under a different registration.
printf 'gitdir: %s/pruned\n' "$registry" >"$live/.git"
result="$(audit)"
assert_contains "the owner still lists this candidate" "$result" "report-only: $live"

if [[ "$(id -u)" != 0 ]]; then
    chmod 000 "$registry"
    result="$(audit)"
    chmod 700 "$registry"
    assert_contains "an inaccessible registry stays report-only" "$result" "report-only: $trees/stale"
fi

mkdir -p "$scratch/copy" "$scratch/linked" "$scratch/link root"
git_fixture_init "$scratch/copy"
git_fixture_init "$scratch/linked"
install_fixture() {
    if ! HOME="$fixture_home" bash "$root/install.sh" "$@" </dev/null >"$scratch/install.log" 2>&1; then
        cat "$scratch/install.log"
        return 1
    fi
}
install_fixture --host --root "$scratch/link root" --channel stable
install_fixture --link --root "$scratch/link root" -y "$scratch/linked"
foreign="$scratch/copy/.agents/skills/repo-decide/SKILL.md"
mkdir -p "$(dirname "$foreign")"
printf '%s\n' '---' 'name: repo-decide' 'description: Personal decision journal' '---' >"$foreign"
install_fixture -y "$scratch/copy"
assert_contains "copy install preserves the user-owned decide skill" "$(cat "$foreign")" 'Personal decision journal'

# Run the installed Time Machine probe with a recording tmutil on either OS.
host_skill="$scratch/copy/.agents/skills/repo-host-optimize/SKILL.md"
sed -n '/^# Time Machine exclusions/,/^# Spotlight/ { /^#/!p; }' "$host_skill" >"$scratch/time-machine.sh"
tm_repo="$scratch/tm-repo"
tm_home="$scratch/tm-home"
tm_trees="$tm_home/.gemini/antigravity-cli/worktrees"
mkdir -p "$tm_repo/target" "$tm_repo/.loom/worktrees/issue one/target" \
    "$tm_repo/.loom/worktrees/no-build" "$tm_trees/agent one/target" "$tm_trees/no-build"
tm_audit() {
    (cd "$tm_repo" && HOME="$tm_home" bash -eu -c '
        tmutil() {
            [[ "$1" == isexcluded ]] || return 1
            shift
            printf "%s\n" "$@"
        }
        source "$1"
    ' _ "$scratch/time-machine.sh")
}
assert_eq "Time Machine audits each existing apply target, including paths with spaces" \
    "$(printf '%s\n' ./target '.loom/worktrees/issue one/target' "$tm_trees/agent one/target" | LC_ALL=C sort)" \
    "$(tm_audit | LC_ALL=C sort)"
tm_repo="$scratch/tm-empty"
mkdir -p "$tm_repo"
tm_home="$tm_repo"
assert_eq "Time Machine skips missing targets and unmatched globs" "" "$(tm_audit)"

for mode in copy linked; do
    consumer="$scratch/$mode"
    if [[ "$mode" == linked ]]; then
        help="$consumer/.agents/skills/repo/repo-help/SKILL.md"
    else
        help="$consumer/.agents/skills/repo-help/SKILL.md"
    fi
    for surface in .claude .agents; do
        cmp "$root/skills/repo/references/host-optimize-worktrees.md" \
            "$consumer/$surface/skills/repo/references/host-optimize-worktrees.md"
    done
    sed -n '/^skill_root=/,/^```$/ { /^```$/!p; }' "$help" >"$scratch/list.sh"
    files="$(cd "$consumer" && bash -e "$scratch/list.sh")"
    # Claude has every selected command. Only the copy-mode Agents namespace
    # has a user-owned skill occupying the decide path.
    expected="$(for file in "$consumer"/.claude/commands/repo/*.md; do
        if [[ "$mode" == copy && "${file##*/}" == decide.md ]]; then continue; fi
        basename "$file" .md
    done | LC_ALL=C sort)"
    verbs="$(sed -n 's|.*/repo-\([^/]*\)/SKILL.md$|\1|p' <<<"$files" | LC_ALL=C sort)"
    assert_eq "$mode help lists the installed commands" "$expected" "$verbs"
    named="$(grep '/repo-reset/SKILL.md$' <<<"$files" || true)"
    if [[ -n "$named" ]] && grep -q '^name: repo-reset$' "$consumer/$named"; then
        ok "$mode help opens reset from the discovery list"
    else
        no "$mode help opens reset from the discovery list"
    fi
done

# A link-time minimum can differ from the channel currently serving commands.
receipt="$scratch/linked/.repo/install-metadata.json"
jq '.min_version = "0.0.1"' "$receipt" >"$scratch/minimum.json"
cp "$scratch/minimum.json" "$receipt"
linked_help="$scratch/linked/.agents/skills/repo/repo-help/SKILL.md"
sed -n '/^version_file=/,/^```$/ { /^```$/!p; }' "$linked_help" >"$scratch/version.sh"
assert_eq "linked help reads the active channel version" "$(cat "$root/VERSION")" \
    "$(cd "$scratch/linked" && bash "$scratch/version.sh")"

browser="$scratch/copy/.agents/skills/repo-browser/SKILL.md"
awk '/^### 2\. Official skill presence/ {step=1}
     step && /^```/ {if (code) exit; code=1; next}
     code {print}' "$browser" >"$scratch/browser.sh"
check_browser() {
    local layout="$1" fixture="$scratch/browser-$1" surface file output
    local expected=()
    shift
    mkdir -p "$fixture"
    for surface in "$@"; do
        file="$surface/skills/browser-use/SKILL.md"
        mkdir -p "$fixture/${file%/*}"
        touch "$fixture/$file"
        expected+=("$file")
    done
    if [[ $# == 0 ]]; then expected+=("Browser Use skill missing"); fi
    expected+=("browser-use skill list")
    if output="$(cd "$fixture" && bash -ec 'browser-use() { echo "browser-use $*"; }; source "$1"' _ "$scratch/browser.sh")"; then
        assert_eq "$layout browser probe reports presence and reaches the CLI check" \
            "$(printf '%s\n' "${expected[@]}" | LC_ALL=C sort)" "$(LC_ALL=C sort <<<"$output")"
    else
        no "$layout browser probe exited before completing the checks"
    fi
}
check_browser claude-only .claude
check_browser agents-only .agents
check_browser both .claude .agents
check_browser neither

# Exercise the actual installed routing snippets with no local source clone.
routing="$scratch/copy/.agents/skills/repo/references/followups-routing.md"
sed -n '/^  skill_md=/,/^  ```$/ { /^  ```$/!p; }' "$routing" >"$scratch/self-route.sh"
sed -n '/^  squad_metadata=/,/^  ```$/ { /^  ```$/!p; }' "$routing" >"$scratch/squad-route.sh"

agents_only="$scratch/agents-only"
mkdir -p "$agents_only/.agents/skills/repo"
cp "$scratch/copy/.agents/skills/repo/SKILL.md" "$agents_only/.agents/skills/repo/"
cp "$scratch/copy/.agents/skills/repo/install-metadata.json" "$agents_only/.agents/skills/repo/"
for consumer in "$scratch/copy" "$agents_only"; do
    assert_eq "${consumer##*/} self-target emits owner/repo" "2AMLogic/repo" \
        "$(cd "$consumer" && bash -euo pipefail "$scratch/self-route.sh")"
done
mkdir -p "$scratch/no-skill"
assert_eq "self-target fallback emits owner/repo" "2AMLogic/repo" \
    "$(cd "$scratch/no-skill" && bash -euo pipefail "$scratch/self-route.sh")"

# The update-tools entry point must resolve the same upstream before calling
# the Contents API; the Agents mirror has no local source or repository URL.
update_skill="$agents_only/.agents/skills/repo-update-tools/SKILL.md"
mkdir -p "$(dirname "$update_skill")"
cp "$scratch/copy/.agents/skills/repo-update-tools/SKILL.md" "$update_skill"
if [[ $(wc -c <"$update_skill") -lt 20000 && $(wc -l <"$update_skill") -lt 500 ]]; then
    ok "installed update-tools stays below 20,000 bytes and 500 lines"
else
    no "installed update-tools exceeds its preload budget"
fi
sed -n '/^  skill_md=/,/^  ```$/ { /^  ```$/!p; }' "$update_skill" >"$scratch/update-route.sh"
sed -n '/^  gh api "repos\/\$slug\/contents\/VERSION"/p' "$update_skill" >"$scratch/update-version.sh"
assert_eq "Agents-only update discovery finds just the mirror receipt" \
    './.agents/skills/repo/install-metadata.json' \
    "$(cd "$agents_only" && find . -maxdepth 4 -name install-metadata.json)"
assert_eq "Agents-only update discovery has no local sidecar" absent \
    "$(if [[ -e "$agents_only/.agents/skills/repo/.install-local.json" ]]; then echo present; else echo absent; fi)"
check_update_version() {
    local consumer="$1" expected_slug="$2"
    assert_eq "${consumer##*/} update-tools reads upstream VERSION via $expected_slug" 0.99.0 \
        "$(cd "$consumer" && bash -euo pipefail -c '
            expected_slug=$1
            gh() {
                [[ "$*" == "api repos/$expected_slug/contents/VERSION --jq .content" ]] || return 1
                printf "0.99.0\n" | base64
            }
            source "$2"
            source "$3"
        ' _ "$expected_slug" "$scratch/update-route.sh" "$scratch/update-version.sh")"
}
check_update_version "$agents_only" 2AMLogic/repo
check_update_version "$scratch/copy" 2AMLogic/repo
check_update_version "$scratch/no-skill" 2AMLogic/repo
printf '%s\n' 'https://github.com/example/repo-fork.git' >"$agents_only/.agents/skills/repo/SKILL.md"
check_update_version "$agents_only" example/repo-fork

# Preview a real copy-mode update before the operator decides about local edits.
reference="$scratch/copy/.agents/skills/repo/references/update-tools-reference.md"
awk '/^### Flagging repo-local modifications/ {step=1}
     step && /^```/ {if (code) exit; code=1; next}
     code {print}' "$reference" >"$scratch/preview.sh"
preview_paths() {
    (cd "$scratch/copy" && HOME="$fixture_home" TOOL="$1" SOURCE="$root" \
        bash -euo pipefail "$scratch/preview.sh") 2>"$scratch/preview.log"
}
edited=.claude/commands/repo/links.md
printf '\nLocal link policy\n' >>"$scratch/copy/$edited"
assert_eq "Repo Skills preview flags the consumer edit before apply" "$edited" "$(preview_paths repo)"
assert_eq "preview preserves the edit for the operator's decision" 'Local link policy' \
    "$(tail -1 "$scratch/copy/$edited")"

# A preview can fail after printing candidate paths. Only a drift exit may
# provide the list that feeds the confirmation step.
mkdir -p "$scratch/copy/.loom/scripts"
cat >"$scratch/copy/.loom/scripts/resync-installed.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >"${LOOM_PREVIEW_ARGS:?}"
[[ " $* " == *" --dry-run "* ]] || exit 1
printf '  would update roles/guide.md\n  would create roles/new.md\n'
exit "$LOOM_PREVIEW_RC"
SH
chmod +x "$scratch/copy/.loom/scripts/resync-installed.sh"
export LOOM_PREVIEW_ARGS="$scratch/loom-args"
assert_eq "Loom drift preview extracts updates" roles/guide.md "$(LOOM_PREVIEW_RC=2 preview_paths loom)"
assert_eq "Loom preview passes the selected source" \
    "--source $root --dry-run" "$(cat "$LOOM_PREVIEW_ARGS")"
status=0
paths="$(LOOM_PREVIEW_RC=1 preview_paths loom)" || status=$?
assert_eq "a failed preview stops the update" 1 "$status"
assert_eq "a failed preview emits no partial candidate list" "" "$paths"

# Execute the installed landing snippets without errexit, so an unguarded
# failed commit would continue to the next operation and return success.
LC_ALL=C sed -n '/^MSG=/,/^```$/ { /^```$/!p; }' "$reference" >"$scratch/subject.sh"
for path_number in 1 2 3; do
    # Match ASCII shell syntax while preserving UTF-8 commit subjects and prose.
    LC_ALL=C awk -v number="$path_number" '
        /^### Three landing paths/ { paths=1 }
        paths && $0 ~ ("^" number "[.] ") { selected=1 }
        selected && /^   ```/ { if (code) exit; code=1; next }
        code {
            gsub(/<this-repo>/, "\"$fixture\"")
            gsub(/<tool>/, "repo")
            gsub(/<new>/, "1.2.0")
            print
            # Simulate the installer step before the protected-path commit.
            if (number == 3 && /# Re-run step 4/) {
                print "     printf \"update\\n\" >\"$WT/update.md\""
                print "     git -C \"$WT\" add update.md"
            }
        }
    ' "$reference" >"$scratch/land-$path_number.sh"
done

check_subject() {
    local tool="$1" old="$2" new="$3" expected="$4"
    assert_eq "$tool $old to $new landing subject" "$expected" \
        "$(TOOL="$tool" OLD_VERSION="$old" NEW_VERSION="$new" OLD_COMMIT=abc123456 NEW_COMMIT=def567890 \
            bash -euo pipefail -c 'source "$1"; printf "%s\n" "$MSG"' _ "$scratch/subject.sh")"
}
check_subject repo 1.1.0 1.2.0 'chore(tooling): update repo 1.1.0→1.2.0'
check_subject repo 1.2.0 1.2.0 'chore(tooling): update repo 1.2.0 (abc1234→def5678)'
check_subject loom 1.2.0 1.2.0 'chore(loom): resync installed Loom to v1.2.0'

check_landing() {
    local path_number="$1" outcome="$2" fixture="$scratch/landing-$1-$2"
    local cur=main script="$scratch/land-$1.sh" landing_repo output status=0 initial
    git_fixture_init "$fixture" -b main
    git -C "$fixture" config user.name fixture
    git -C "$fixture" config user.email fixture@example.invalid
    git -C "$fixture" commit -q --allow-empty -m initial
    initial="$(git -C "$fixture" rev-parse HEAD)"
    landing_repo="$fixture"
    case "$path_number" in
        2) cur=feature/update; git -C "$fixture" checkout -qb "$cur" ;;
        3)
            mkdir -p "$fixture/.loom/worktrees"
            git -C "$fixture" remote add origin "$fixture"
            landing_repo="$fixture/.loom/worktrees/tooling-update-repo-1.2.0"
            ;;
    esac
    if [[ "$path_number" != 3 ]]; then
        printf 'update\n' >"$fixture/update.md"
        git -C "$fixture" add update.md
    fi
    if [[ "$outcome" == failure ]]; then
        printf '#!/bin/sh\nexit 1\n' >"$fixture/.git/loom-test-no-hooks/pre-commit"
        chmod +x "$fixture/.git/loom-test-no-hooks/pre-commit"
    fi
    output="$(bash -c '
        fixture=$1; CUR=$2; DEFAULT=main; path_number=$3
        ISSUE_NUMBER=; TOOL=repo; OLD_VERSION=1.1.0; NEW_VERSION=1.2.0
        default_branch_requires_pr() { [[ "$path_number" == 3 ]]; }
        source "$4"
        source "$5"
    ' _ "$fixture" "$cur" "$path_number" "$scratch/subject.sh" "$script" 2>&1)" || status=$?
    if [[ "$outcome" == success ]]; then
        assert_eq "landing path $path_number succeeds" 0 "$status"
        assert_eq "landing path $path_number uses the initialized subject" \
            'chore(tooling): update repo 1.1.0→1.2.0' \
            "$(git -C "$landing_repo" log -1 --format=%s)"
    else
        assert_eq "landing path $path_number stops on a refused commit" 1 "$status"
        assert_eq "landing path $path_number creates no commit on failure" "$initial" \
            "$(git -C "$landing_repo" rev-parse HEAD)"
        assert_eq "landing path $path_number preserves the staged change" update.md \
            "$(git -C "$landing_repo" diff --cached --name-only)"
        assert_not_contains "landing path $path_number never reports success on failure" "$output" "landed"
        assert_not_contains "landing path $path_number never reports success on failure (capitalized)" "$output" "Landed"
        if [[ "$path_number" == 1 ]]; then
            assert_eq "unprotected landing never switches back on commit failure" tooling/update-repo-1.2.0 \
                "$(git -C "$fixture" branch --show-current)"
        fi
    fi
}
for path_number in 1 2 3; do
    check_landing "$path_number" success
    check_landing "$path_number" failure
done

# Run the installed preview, apply and landing blocks against Loom's real
# updater. The primary sidecar and linked worktree sidecar intentionally
# resolve to distinct sources; BASE=main also exercises cherry-pick landing.
LC_ALL=C awk '/^### Apply the approved preview/ {step=1}
     step && /^```/ {if (code) exit; code=1; next}
     code {print}' "$reference" >"$scratch/apply.sh"
LC_ALL=C awk '/^### Staged Loom landing/ {step=1}
     step && /^```/ {if (code) exit; code=1; next}
     code {print}' "$reference" >"$scratch/land-staged.sh"

primary_source="$scratch/primary source"
chosen_source="$scratch/chosen source"
for source_repo in "$primary_source" "$chosen_source"; do
    git_fixture_init "$source_repo" -b main
    git -C "$source_repo" config user.name fixture
    git -C "$source_repo" config user.email fixture@example.invalid
    mkdir -p "$source_repo/defaults/hooks" "$source_repo/defaults/roles"
    printf '%s\n' "${source_repo##*/}" >"$source_repo/defaults/roles/guide.md"
    printf '{"version":"1.2.0"}\n' >"$source_repo/package.json"
    git -C "$source_repo" add defaults package.json
    git -C "$source_repo" commit -qm source
done
printf 'selected clone only\n' >"$chosen_source/defaults/roles/chosen-source.md"
git -C "$chosen_source" add defaults/roles/chosen-source.md
git -C "$chosen_source" commit -qm 'chosen source addition'

# Disable host daemon integration in this disposable fixture, independent
# of whether the test host has a real Loom binary installed.
mkdir -p "$scratch/test-bin"
printf '#!/bin/sh\nexit 1\n' >"$scratch/test-bin/loom-daemon"
chmod +x "$scratch/test-bin/loom-daemon"
check_staged_loom() {
    local base="$1" fixture="$scratch/loom-$1" worktree="$scratch/loom-wt-$1"
    local stage="$scratch/loom stage-$1" main_head feature_head status=0
    git_fixture_init "$fixture" -b main
    git -C "$fixture" config user.name fixture
    git -C "$fixture" config user.email fixture@example.invalid
    mkdir -p "$fixture/.loom/scripts" "$fixture/.loom/roles"
    cp "$root/.loom/scripts/resync-installed.sh" "$fixture/.loom/scripts/"
    printf 'old guide\n' >"$fixture/.loom/roles/guide.md"
    printf '%s\n' "$primary_source" >"$fixture/.loom/loom-source-path"
    printf '.loom/loom-source-path\n' >"$fixture/.gitignore"
    printf '{"loom_version":"1.1.0","loom_commit":"old","installed_files":[]}\n' \
        >"$fixture/.loom/install-metadata.json"
    git -C "$fixture" add .loom/scripts/resync-installed.sh .loom/roles/guide.md \
        .loom/install-metadata.json .gitignore
    git -C "$fixture" commit -qm 'chore: install Loom v1.1.0'
    main_head="$(git -C "$fixture" rev-parse HEAD)"
    git -C "$fixture" worktree add -qb feature/update "$worktree"
    printf '%s\n' "$chosen_source" >"$worktree/.loom/loom-source-path"
    printf 'feature work\n' >"$worktree/feature.md"
    git -C "$worktree" add feature.md
    git -C "$worktree" commit -qm feature
    feature_head="$(git -C "$worktree" rev-parse HEAD)"

    (
        cd "$worktree"
        HOME="$fixture_home" PATH="$scratch/test-bin:$PATH" LC_ALL=C \
            LOOM_DAEMON_BIN="$scratch/test-bin/loom-daemon" TOOL=loom \
            SOURCE="$(cat .loom/loom-source-path)" OUTPUT="$stage" BASE="$base" \
            LAND_REPO="$worktree" OLD_VERSION=1.1.0 NEW_VERSION=1.2.0 \
            bash -euo pipefail -c '
                refused=0
                (OUTPUT= BASE=; source "$1/preview.sh") >"$1/refused-candidates" 2>"$1/refused-preview" || refused=$?
                [[ "$refused" == 1 && ! -s "$1/refused-candidates" ]]
                source "$1/preview.sh" >"$1/staged-candidates" 2>"$1/staged-preview"
                [[ ! -e "$OUTPUT" ]]
                expected_base=$(git -C "$LAND_REPO" rev-parse "$BASE")
                source "$1/apply.sh" >"$1/staged-apply" 2>&1
                [[ $(git -C "$OUTPUT" rev-parse HEAD) == "$expected_base" ]]
                [[ -z $(git -C "$LAND_REPO" status --porcelain) ]]
                # Execute only the real updater-generated git add allowlist
                # in the output checkout, just as the guide directs.
                report=$(sed -E "s/$(printf "\\033")\\[[0-9;]*m//g" "$1/staged-apply")
                add=$(sed -n "s/^[[:space:]]*\(git add -- .*\)/\1/p" <<<"$report")
                [[ -n "$add" ]]
                (cd "$OUTPUT" && bash -ec "$add")
                git -C "$OUTPUT" diff --cached --name-only >"$1/staged-paths"
                source "$1/subject.sh"
                source "$1/land-staged.sh"
            ' _ "$scratch"
    ) >"$scratch/staged-landing" 2>&1 || status=$?
    if [[ "$status" != 0 ]]; then
        no "staged Loom $base preview/apply/landing succeeds" "$(cat "$scratch/staged-landing" "$scratch/staged-preview" "$scratch/staged-apply" 2>/dev/null || true)"
        return
    fi
    ok "staged Loom $base preview/apply/landing succeeds"
    assert_eq "$base preview returns the updated guide" roles/guide.md "$(cat "$scratch/staged-candidates")"
    assert_matches "$base preview uses chosen clone" "$(cat "$scratch/staged-preview")" 'would create[[:space:]]+roles/chosen-source[.]md'
    assert_contains "$base apply stages chosen addition" "$(cat "$scratch/staged-paths")" .loom/roles/chosen-source.md
    assert_eq "$base landing commits selected source content" 'chosen source' "$(git -C "$worktree" show HEAD:.loom/roles/guide.md)"
    assert_eq "$base landing commits chosen addition" 'selected clone only' \
        "$(git -C "$worktree" show HEAD:.loom/roles/chosen-source.md)"
    assert_eq "$base landing retains feature commit" "$feature_head" "$(git -C "$worktree" rev-parse HEAD^)"
    assert_eq "$base landing uses Loom commit subject" 'chore(loom): resync installed Loom to v1.2.0' \
        "$(git -C "$worktree" log -1 --format=%s)"
    assert_eq "$base landing removes output worktree" absent "$(if [[ -e "$stage" ]]; then echo present; else echo absent; fi)"
    assert_eq "$base primary head unchanged" "$main_head" "$(git -C "$fixture" rev-parse HEAD)"
    assert_eq "$base primary remains clean" '' "$(git -C "$fixture" status --porcelain)"
    assert_eq "$base landing leaves feature checkout clean" '' "$(git -C "$worktree" status --porcelain)"
}
check_staged_loom HEAD
check_staged_loom main

for surface in .claude .agents; do
    mkdir -p "$scratch/copy/$surface/skills/squad"
done
mkdir -p "$agents_only/.agents/skills/squad"
# The fallback must use the actual recorded URL, including on a renamed repo.
printf '%s\n' '{"package":"@rjwalters/squad","repository":"https://github.com/2AMLogic/squad"}' \
    >"$agents_only/.agents/skills/squad/install-metadata.json"
assert_eq "Agents-only Squad receipt routes without a sidecar" "2AMLogic/squad" \
    "$(cd "$agents_only" && bash -euo pipefail "$scratch/squad-route.sh")"
printf '%s\n' '{"package":"@rjwalters/squad","repository":"https://github.com/example/squad-fork.git"}' \
    >"$agents_only/.agents/skills/squad/install-metadata.json"
assert_eq "Squad uses the recorded URL and strips .git" "example/squad-fork" \
    "$(cd "$agents_only" && bash -euo pipefail "$scratch/squad-route.sh")"
cp "$agents_only/.agents/skills/squad/install-metadata.json" "$scratch/copy/.agents/skills/squad/"
printf '%s\n' '{"package":"@rjwalters/squad","repository":"https://github.com/2AMLogic/squad"}' \
    >"$scratch/copy/.claude/skills/squad/install-metadata.json"
assert_eq "dual-runtime Squad uses the primary receipt" "2AMLogic/squad" \
    "$(cd "$scratch/copy" && bash -euo pipefail "$scratch/squad-route.sh")"
printf '%s\n' '{"package":"other","repository":"https://github.com/2AMLogic/squad"}' \
    >"$agents_only/.agents/skills/squad/install-metadata.json"
assert_eq "unrecognized Squad package stays unknown" UNKNOWN \
    "$(cd "$agents_only" && bash -euo pipefail "$scratch/squad-route.sh")"
printf '%s\n' '{"package":"@rjwalters/squad","repository":"https://not-github.example/2AMLogic/squad"}' \
    >"$agents_only/.agents/skills/squad/install-metadata.json"
assert_eq "non-GitHub Squad repository stays unknown" UNKNOWN \
    "$(cd "$agents_only" && bash -euo pipefail "$scratch/squad-route.sh")"
printf '%s\n' '{"package":"@rjwalters/squad"}' >"$agents_only/.agents/skills/squad/install-metadata.json"
assert_eq "Squad with no repository or source stays unknown" UNKNOWN \
    "$(cd "$agents_only" && bash -euo pipefail "$scratch/squad-route.sh")"

printf '  Total:  %s\n  Passed: %s\n  Failed: %s\n' "$TOTAL" "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
