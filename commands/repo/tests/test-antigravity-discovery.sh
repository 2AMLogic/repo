#!/usr/bin/env bash
# repo#1144: the published recipes must work on the `.agents/` (Antigravity /
# Codex) surface and on a dual-surface install, where `.agents/skills/<tool>/`
# holds a C5 mirror of the `.claude/skills/<tool>/` receipt and never carries
# the C6 sidecar.
#
# Usage: ./commands/repo/tests/test-antigravity-discovery.sh
set -euo pipefail
test_dir="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$test_dir/../../.." && pwd)"
source "$test_dir/lib/assert.sh"
source "$test_dir/lib/git-fixture.sh"
git_fixture_scrub_env
scratch="$(cd "$(mktemp -d)" && pwd -P)"
trap 'find "$scratch" -type d ! -perm -0200 -exec chmod u+w {} +; rm -rf "$scratch"' EXIT

fixture_home="$scratch/home"
mkdir -p "$fixture_home"

doc_has() {  # <label> <file> <needle> - matched on the whitespace-flattened file, so a re-wrap cannot break it
    local flat
    flat="$(tr '\n' ' ' < "$2" | tr -s ' ')"
    if [[ "$flat" == *"$3"* ]]; then ok "$1"; else no "$1" "missing [$3] in ${2#"$root/"}"; fi
}

# --- 1. The published doc contract -----------------------------------------
# One row per tool, and no repo#96 alarm for the mirror that has no sidecar.
doc_has "update-tools names the .agents metadata mirror" \
    "$root/commands/repo/update-tools.md" '`.agents/skills/<tool>/install-metadata.json`'
doc_has "update-tools evaluates the .claude receipt as primary" \
    "$root/commands/repo/update-tools.md" 'evaluate the `.claude/` copy as primary'
doc_has "update-tools calls the mirror a second C5 copy" \
    "$root/commands/repo/update-tools.md" 'second C5 copy'
doc_has "update-tools never reports the mirror as a missing sidecar" \
    "$root/commands/repo/update-tools.md" 'emit the repo#96 `sidecar missing'
doc_has "followups matches both metadata roots by tool" \
    "$root/commands/repo/followups.md" '`.agents/skills/<tool>/install-metadata.json`'
doc_has "followups step 3c scans AGENTS.md" "$root/commands/repo/followups.md" '`AGENTS.md`'
doc_has "followups step 3c scans GEMINI.md" "$root/commands/repo/followups.md" '`GEMINI.md`'

routing_src="$root/skills/repo/references/followups-routing.md"
doc_has "routing guide groups both receipts by tool" "$routing_src" '`.agents/skills/<tool>/install-metadata.json`'
doc_has "routing guide self-targets from either Repo Skills receipt" \
    "$routing_src" '`.agents/skills/repo/install-metadata.json`'
doc_has "routing guide reads squad from either receipt" \
    "$routing_src" '`.agents/skills/squad/install-metadata.json`'

confidential_src="$root/skills/repo/references/followups-source-confidentiality.md"
doc_has "confidentiality guide reads AGENTS.md" "$confidential_src" '`AGENTS.md`'
doc_has "confidentiality guide reads GEMINI.md" "$confidential_src" '`GEMINI.md`'

# Antigravity surfaces in the Batch A hygiene commands.
while IFS='|' read -r file needle label; do
    doc_has "$label" "$root/commands/repo/$file" "$needle"
done <<'CASES'
orphans.md|AGENTS.md|orphans treats AGENTS.md as a reference source
orphans.md|GEMINI.md|orphans treats GEMINI.md as a reference source
orphans.md|.agents/rules/*.md|orphans treats .agents/rules/*.md as consumed by convention
orphans.md|.agents/agents/*/agent.md|orphans treats .agents/agents/*/agent.md as consumed by convention
orphans.md|.agents/hooks.json|orphans treats .agents/hooks.json as a recognized config
orphans.md|.agents/mcp_config.json|orphans treats .agents/mcp_config.json as a recognized config
orphans.md|.agents/plugins/*/plugin.json|orphans treats .agents/plugins/*/plugin.json as a recognized config
links.md|AGENTS.md|links checks AGENTS.md paths
links.md|GEMINI.md|links checks GEMINI.md paths
links.md|.agents/rules/*.md|links checks .agents/rules/*.md paths
links.md|.agents/skills/*/SKILL.md|links resolves references inside .agents/skills/ skills
links.md|.agents/hooks.json|links checks .agents/hooks.json command paths
links.md|.loom/AGENTS.md|links reports .loom/AGENTS.md as installer-managed
docs.md|AGENTS.md|docs checks AGENTS.md paths
docs.md|GEMINI.md|docs checks GEMINI.md paths
docs.md|.agents/skills/|docs cross-checks .agents/skills/
docs.md|.agents/hooks.json|docs checks .agents/hooks.json command paths
audit.md|AGENTS.md|audit checks AGENTS.md paths
audit.md|GEMINI.md|audit checks GEMINI.md paths
audit.md|.agents/rules/*.md|audit checks .agents/rules/*.md paths
audit.md|.agents/hooks.json|audit checks .agents/hooks.json command paths
help.md|.agents/skills/repo/install-metadata.json|help falls back to the .agents metadata mirror
help.md|.agents/skills/repo-<name>/SKILL.md|help falls back to .agents per-verb skills
browser.md|.agents/skills/browser-use/SKILL.md|browser checks the .agents skill location
host-optimize.md|.gemini/antigravity-cli/worktrees/|host-optimize audits Antigravity CLI worktrees
host-optimize.md|antigravity-cli/worktrees/*/target|host-optimize excludes Antigravity CLI build trees from Time Machine
host-optimize.md|worktree build trees are report-only|host-optimize never auto-deletes under the shared Antigravity root
CASES

# --- 2. Real installs -------------------------------------------------------
install_fixture() {
    if ! HOME="$fixture_home" bash "$root/install.sh" "$@" </dev/null >"$scratch/install.log" 2>&1; then
        cat "$scratch/install.log"
        return 1
    fi
}
new_consumer() {  # <dir>
    git_fixture_init "$1"
    git -C "$1" -c user.name=fixture -c user.email=fixture@example.invalid \
        commit -q --allow-empty -m initial
}

consumer="$scratch/copy"
new_consumer "$consumer"
install_fixture --yes "$consumer"
claude_meta=.claude/skills/repo/install-metadata.json
agents_meta=.agents/skills/repo/install-metadata.json
assert_eq "a copy install writes both receipts" 0 \
    "$([[ -f "$consumer/$claude_meta" && -f "$consumer/$agents_meta" ]] && echo 0 || echo 1)"
assert_eq "the Claude receipt carries the C6 sidecar" 0 \
    "$([[ -f "$consumer/.claude/skills/repo/.install-local.json" ]] && echo 0 || echo 1)"
assert_eq "the .agents receipt is a mirror with no sidecar" 0 \
    "$([[ ! -e "$consumer/.agents/skills/repo/.install-local.json" ]] && echo 0 || echo 1)"
assert_eq "both receipts carry the same version" \
    "$(jq -r .version "$consumer/$claude_meta")" "$(jq -r .version "$consumer/$agents_meta")"
assert_eq "the published step-1 sweep returns the same tool twice" \
    "$(printf '%s\n' "./$agents_meta" "./$claude_meta" | LC_ALL=C sort)" \
    "$(cd "$consumer" && find . -maxdepth 4 -name "install-metadata.json" \
        -not -path "*/node_modules/*" -not -path "*/.venv/*" 2>/dev/null | LC_ALL=C sort)"
for installed in "$consumer/.claude/commands/repo/update-tools.md" \
    "$consumer/.agents/skills/repo-update-tools/SKILL.md"; do
    assert_contains "the installed update-tools deduplicates the mirror" \
        "$(cat "$installed")" 'Deduplicate `.agents/skills/<tool>/` mirrors'
done

# --- 3. Routing snippets, run as published ----------------------------------
routing="$consumer/.agents/skills/repo/references/followups-routing.md"
assert_eq "the routing guide ships unchanged" 0 \
    "$(cmp -s "$routing_src" "$routing" && echo 0 || echo 1)"
sed -n '/^  skill_md=/,/^  ```$/ { /^  ```$/!p; }' "$routing" >"$scratch/self-route.sh"
sed -n '/^  squad_metadata=/,/^  ```$/ { /^  ```$/!p; }' "$routing" >"$scratch/squad-route.sh"
[[ -s "$scratch/self-route.sh" && -s "$scratch/squad-route.sh" ]] \
    || { echo "routing snippets not found in the installed guide" >&2; exit 1; }

agents_only="$scratch/agents-only"
mkdir -p "$agents_only/.agents/skills"
cp -R "$consumer/.agents/skills/." "$agents_only/.agents/skills/"
for target in "$consumer" "$agents_only"; do
    assert_eq "${target##*/} self-target emits owner/repo" 2AMLogic/repo \
        "$(cd "$target" && bash -euo pipefail "$scratch/self-route.sh")"
done
mkdir -p "$scratch/no-skill"
assert_eq "self-target fallback emits owner/repo" 2AMLogic/repo \
    "$(cd "$scratch/no-skill" && bash -euo pipefail "$scratch/self-route.sh")"
printf '%s\n' 'https://github.com/example/repo-fork.git' >"$agents_only/.agents/skills/repo/SKILL.md"
assert_eq "an Agents-only install routes to the skill's own repo URL" example/repo-fork \
    "$(cd "$agents_only" && bash -euo pipefail "$scratch/self-route.sh")"
cp "$consumer/.agents/skills/repo/SKILL.md" "$agents_only/.agents/skills/repo/SKILL.md"

squad_route() { (cd "$1" && bash -euo pipefail "$scratch/squad-route.sh"); }
write_squad() {  # <dir> <surface> <json>
    mkdir -p "$1/$2/skills/squad"
    printf '%s\n' "$3" >"$1/$2/skills/squad/install-metadata.json"
}
squad_json='{"package":"@rjwalters/squad","repository":"https://github.com/2AMLogic/squad"}'
write_squad "$agents_only" .agents "$squad_json"
assert_eq "an Agents-only squad receipt routes without a sidecar" 2AMLogic/squad "$(squad_route "$agents_only")"
write_squad "$agents_only" .agents '{"package":"@rjwalters/squad","repository":"https://github.com/example/squad-fork.git"}'
assert_eq "squad uses the recorded URL and strips .git" example/squad-fork "$(squad_route "$agents_only")"
write_squad "$consumer" .agents "$(cat "$agents_only/.agents/skills/squad/install-metadata.json")"
write_squad "$consumer" .claude "$squad_json"
assert_eq "a dual-surface install routes squad from the Claude receipt" 2AMLogic/squad "$(squad_route "$consumer")"
write_squad "$agents_only" .agents '{"package":"other","repository":"https://github.com/2AMLogic/squad"}'
assert_eq "an unrecognized squad package stays unknown" UNKNOWN "$(squad_route "$agents_only")"
write_squad "$agents_only" .agents '{"package":"@rjwalters/squad","repository":"https://not-github.example/2AMLogic/squad"}'
assert_eq "a non-GitHub squad repository stays unknown" UNKNOWN "$(squad_route "$agents_only")"
write_squad "$agents_only" .agents '{"package":"@rjwalters/squad","repository":null}'
assert_eq "an explicitly invalid squad repository stays unknown" UNKNOWN "$(squad_route "$agents_only")"
write_squad "$agents_only" .agents '{"package":"other"}'
assert_eq "a mirror for an unknown package gets no inferred target" UNKNOWN "$(squad_route "$agents_only")"
# Squad's copy-mode emitter includes these fields and omits the repository key.
write_squad "$agents_only" .agents '{"package":"@rjwalters/squad","version":"1.2.3","commit":"unknown","layout_version":2,"artifacts":{}}'
assert_eq "a standard Agents-only squad receipt resolves through the known-package map" 2AMLogic/squad \
    "$(squad_route "$agents_only" 2>"$scratch/squad-route-note")"
assert_contains "the mapped squad target is labeled as inferred" \
    "$(cat "$scratch/squad-route-note")" 'inferred from package metadata: 2AMLogic/squad'

# --- 4. Help discovery on each layout ---------------------------------------
link_root="$scratch/link root"
mkdir -p "$link_root"
linked="$scratch/linked"
new_consumer "$linked"
install_fixture --host --root "$link_root" --channel stable
install_fixture --link --root "$link_root" -y "$linked"
help_skill() {  # <copy|linked>
    if [[ "$1" == linked ]]; then
        printf '%s\n' "$linked/.agents/skills/repo/repo-help/SKILL.md"
    else
        printf '%s\n' "$consumer/.agents/skills/repo-help/SKILL.md"
    fi
}
for mode in copy linked; do
    skill="$(help_skill "$mode")"
    assert_contains "the $mode help skill ships the .agents discovery" "$(cat "$skill")" 'skill_root=.agents/skills'
    sed -n '/^skill_root=/,/^```$/ { /^```$/!p; }' "$skill" >"$scratch/list.sh"
    if [[ "$mode" == copy ]]; then dir="$consumer"; else dir="$linked"; fi
    foreign="$dir/.agents/skills/repo-personal/SKILL.md"
    mkdir -p "${foreign%/*}"
    printf '%s\n' '---' 'name: repo-personal' 'description: Personal skill' '---' >"$foreign"
    expected="$(for file in "$dir"/.claude/commands/repo/*.md; do basename "$file" .md; done | LC_ALL=C sort)"
    files="$(cd "$dir" && bash -e "$scratch/list.sh")"
    verbs="$(sed -n 's|.*/repo-\([^/]*\)/SKILL.md$|\1|p' <<<"$files" | LC_ALL=C sort)"
    assert_eq "$mode help lists the installed commands and no user-owned skill" "$expected" "$verbs"
done
files="$(cd "$agents_only" && bash -e "$scratch/list.sh")"
assert_eq "help lists the commands with no .claude/ directory at all" \
    "$(for file in "$consumer"/.claude/commands/repo/*.md; do basename "$file" .md; done | LC_ALL=C sort)" \
    "$(sed -n 's|.*/repo-\([^/]*\)/SKILL.md$|\1|p' <<<"$files" | LC_ALL=C sort)"

sed -n '/^version_file=/,/^```$/ { /^```$/!p; }' "$(help_skill linked)" >"$scratch/version.sh"
assert_eq "linked help reads the active channel version" "$(cat "$root/VERSION")" \
    "$(cd "$linked" && bash -euo pipefail "$scratch/version.sh")"

# --- 5. Browser skill probe -------------------------------------------------
awk '/^### 2\. Official skill presence/ {step=1}
     step && /^```/ {if (code) exit; code=1; next}
     code {print}' "$root/commands/repo/browser.md" >"$scratch/browser.sh"
[[ -s "$scratch/browser.sh" ]] || { echo "browser probe not found" >&2; exit 1; }
assert_not_contains "the browser probe extraction holds only the code block" \
    "$(cat "$scratch/browser.sh")" '```'
check_browser() {  # <label> <surfaces...>
    local label="$1" fixture="$scratch/browser-$1" surface file output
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
        assert_eq "$label browser probe reports each location and still reaches the CLI check" \
            "$(printf '%s\n' "${expected[@]}" | LC_ALL=C sort)" "$(LC_ALL=C sort <<<"$output")"
    else
        no "$label browser probe exited before completing the checks"
    fi
}
check_browser claude-only .claude
check_browser agents-only .agents
check_browser both .claude .agents
check_browser neither

# --- 6. Host build-directory audit and backup recipes, as installed ----------
host_skill="$consumer/.agents/skills/repo-host-optimize/SKILL.md"
sed -n '/^each_build_dir() {$/,/^}$/p' "$host_skill" >"$scratch/build-dirs.sh"
sed -n '/^# Time Machine exclusions already covering build dirs?$/,/^# Spotlight indexing status/ { /^#/!p; }' \
    "$host_skill" >"$scratch/time-machine.sh"
sed -n '/^# target\/ sizes across/,/^# Dead Loom worktrees/ { /^#/!p; }' \
    "$host_skill" >"$scratch/sizes.sh"
awk '/^- \*\*Backblaze exclusion instructions/ {step=1}
     step && /^### / {exit}
     step && /^  ```/ {if (code) exit; code=1; next}
     code {print}' "$host_skill" >"$scratch/backblaze.sh"

tm_repo="$scratch/tm-repo"
tm_home="$scratch/tm-home"
tm_trees="$tm_home/.gemini/antigravity-cli/worktrees"
flat="$tm_repo/.loom/worktrees"
namespace="$flat/${tm_repo##*/}"
external="$scratch/external volume"
external_pr="$external/${tm_repo##*/}/pr-1407"
mkdir -p "$tm_repo/target" "$flat/issue one/target" "$namespace/pr-1407/target" \
    "$external_pr/target" "$tm_trees/agent one/target" "$flat/no-build/src" \
    "$external/other-repo/issue-two/target" "$tm_trees/no-build"
ln -s "$flat/no-build/src" "$flat/no-build/target"
touch "$namespace/pr-1407/uncommitted.txt"

run_host_recipe() (
    cd "$tm_repo"
    export HOME="$tm_home" LOOM_CONFIG_DEFAULTS_FILE=''
    source "$scratch/build-dirs.sh"
    # Record the operand passed to each audit tool without changing the host.
    tmutil() { [[ $# == 2 && $1 == isexcluded ]] && printf '%s\n' "$2"; }
    du() { [[ $# == 2 && $1 == -sh ]] && printf '%s\n' "$2"; }
    source "$scratch/$1.sh"
)
check_build_dirs() {
    local layout="$1" recipe expected='' output
    shift
    if (( $# )); then expected="$(printf '%s\n' "$@" | LC_ALL=C sort)"; fi
    for recipe in time-machine sizes backblaze; do
        if output="$(run_host_recipe "$recipe" | LC_ALL=C sort)"; then
            assert_eq "$layout: $recipe lists exactly the existing build directories" "$expected" "$output"
        else
            no "$layout: $recipe failed"
        fi
    done
}

unset LOOM_WORKTREE_ROOT
targets=("$tm_repo/target" "$flat/issue one/target" "$namespace/pr-1407/target" "$tm_trees/agent one/target")
check_build_dirs 'without Loom installed' "${targets[@]}"
mkdir -p "$tm_repo/.loom/scripts"
ln -s "$root/.loom/scripts/lib" "$tm_repo/.loom/scripts/lib"
jq -n --arg root "$external" '{worktree:{root:$root}}' >"$tm_repo/.loom/config.json"
check_build_dirs 'external configured root' "${targets[@]}" "$external_pr/target"
LOOM_WORKTREE_ROOT="$flat" check_build_dirs 'override at default root, with both layouts' "${targets[@]}"
assert_eq "the host recipes preserve the namespaced checkout's uncommitted file" 0 \
    "$([[ -f "$namespace/pr-1407/uncommitted.txt" ]] && echo 0 || echo 1)"

tm_repo="$scratch/tm-empty"
mkdir -p "$tm_repo"
tm_home="$tm_repo"
check_build_dirs 'no build directories'

printf '  Total:  %s\n  Passed: %s\n  Failed: %s\n' "$TOTAL" "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
