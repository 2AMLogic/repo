#!/usr/bin/env bash
# Exercise the published host audit and help recipes against real worktrees
# and both installer layouts (repo#1144).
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
install_fixture -y "$scratch/copy"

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
    files="$(cd "$consumer" && bash "$scratch/list.sh")"
    # All verbs in this unfiltered install also have a Claude command file.
    expected="$(for file in "$consumer"/.claude/commands/repo/*.md; do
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

printf '  Total:  %s\n  Passed: %s\n  Failed: %s\n' "$TOTAL" "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
