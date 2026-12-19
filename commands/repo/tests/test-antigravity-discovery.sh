#!/usr/bin/env bash
# Exercise the published host audit, help and browser recipes in consumer
# worktrees and installs (repo#1144).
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
