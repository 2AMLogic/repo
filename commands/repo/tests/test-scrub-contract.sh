#!/usr/bin/env bash
# Test suite for /repo:scrub's documented contract, its integration into
# /repo:all, and the ASK-tier package-manager prune added to /repo:tidy.
#
# Usage: ./commands/repo/tests/test-scrub-contract.sh
# Exit code 0 = all tests pass, 1 = failures detected.
#
# Structured like commands/repo/tests/test-tidy-keep-tiers.sh: pure bash, no
# test framework, PASS/FAIL/SKIP/TOTAL counters and a summary block. `pnpm test`
# delegates to this file via hooks/repo/tests/run.sh.
#
# WHY THIS FILE EXISTS (repo#174, #186, #145): all three landed as prose
# contracts rather than code, and every one of them encodes a rule that is
# tempting to "simplify" into its own failure mode:
#
#   - Excluding vendored trees to cut noise is the reasoning that hid a real
#     address in 12 public repos already declared clean. The exclusion must
#     stay absent.
#   - Failing the run on history-only findings makes every repo fail forever
#     and the signal worthless — exit 1 is reserved for findings AT HEAD.
#   - Emitting low-severity findings on every /repo:all run is how the check
#     gets skimmed and then ignored; severity has to gate verbosity, so
#     /repo:all must run the default form only.
#   - Reporting "cleaned" after a history rewrite is actively false while PR
#     refs and forks still serve the original content.
#   - The prune tier is defensible only because the package manager decides
#     what is unreferenced. A raw `rm` inside node_modules/ forfeits that, so
#     no ```bash fence may contain one.
#
# The contract under test:
#   1  scrub.md exists, is user-invocable, and is report-only
#   2  exit codes 0/1/2, with 1 bound to findings AT HEAD specifically
#   3  all five detection classes are documented, topology behind --deep
#   4  all seven removability surfaces carry a class, PR/refs/forks/registries
#      classed permanent
#   5  vendored trees are scanned by default — no default-exclusion rule
#   6  /repo:all runs the default form only and never fails on findings
#   7  all.md stage numbering stayed contiguous through the insertion
#   8  tidy's prune is ASK-tier, runs via the package manager, never raw rm

set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
CMD_DIR="$REPO_ROOT/commands/repo"

SCRUB_MD="$CMD_DIR/scrub.md"
ALL_MD="$CMD_DIR/all.md"
TIDY_MD="$CMD_DIR/tidy.md"
SKILL_MD="$REPO_ROOT/skills/repo/SKILL.md"
GUARD_CONFIG_MD="$REPO_ROOT/skills/repo/references/guard-config.md"
README_MD="$REPO_ROOT/README.md"

# Assertion helpers (ok/no/skip/assert_eq/assert_contains/assert_not_contains/
# assert_matches) plus the PASS/FAIL/SKIP/TOTAL counters and color vars are
# shared across the repo test suites — see lib/assert.sh (repo#307).
source "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"

SCRATCH="$(alloc_scratch)" || exit 1
trap 'rm -rf -- "$SCRATCH"' EXIT

for f in "$SCRUB_MD" "$ALL_MD" "$TIDY_MD" "$SKILL_MD" "$GUARD_CONFIG_MD" "$README_MD"; do
    if [[ ! -f "$f" ]]; then
        echo "FATAL: required file not found at $f" >&2
        exit 1
    fi
done

SCRUB="$(cat "$SCRUB_MD")"
ALL="$(cat "$ALL_MD")"
TIDY="$(cat "$TIDY_MD")"

# ---------------------------------------------------------------------------
echo "1. Command surface and report-only posture"
# ---------------------------------------------------------------------------

assert_matches "scrub.md declares name: scrub" "$SCRUB" '^name: "scrub"'
assert_matches "scrub.md is user-invocable" "$SCRUB" '^user-invocable: true'
assert_matches "scrub.md declares type: command" "$SCRUB" '^type: command'
assert_contains "scrub.md states it never edits" "$SCRUB" "It never edits."
assert_contains "scrub.md names orphans as its posture precedent" "$SCRUB" "[[orphans]]"

# Report-only is the whole safety story: no fence may run a mutating git or gh
# verb. A tool that can rewrite history on its own findings is a different
# command with a different safety contract.
#
# Fence openers/closers are matched with optional leading whitespace, since a
# fence nested inside a numbered list item (as every step-by-step
# commands/repo/*.md writes fences) is indented. The opener and closer
# patterns are kept in sync (both indentation-tolerant) so an indented opener
# can't run unmatched against an anchored closer and swallow following prose.
SCRUB_BASH_FENCES="$(awk '/^[[:space:]]*```bash/{f=1;next} /^[[:space:]]*```/{f=0} f' "$SCRUB_MD")"
for verb in "filter-repo" "push --force" "gh issue delete" "gh issue edit" "gh pr edit" "git commit"; do
    assert_eq "no bash fence in scrub.md runs '$verb'" "0" \
        "$(printf '%s\n' "$SCRUB_BASH_FENCES" | grep -cF -- "$verb")"
done

# ---------------------------------------------------------------------------
echo ""
echo "2. Exit codes — 1 is bound to findings AT HEAD"
# ---------------------------------------------------------------------------

assert_contains "exit 0 documented as clean" "$SCRUB" '| `0` |'
assert_contains "exit 1 documented" "$SCRUB" '| `1` |'
assert_contains "exit 2 documented" "$SCRUB" '| `2` |'
assert_matches "exit 1 is scoped to findings at HEAD" "$SCRUB" '\| `1` \| Findings \*\*at HEAD\*\*'
assert_contains "history-only findings never set exit 1 on their own" "$SCRUB" \
    "History-only findings never set exit 1 on their own."
assert_contains "exit 2 is inconclusive, never reported as clean" "$SCRUB" \
    "must never be reported as clean"

# ---------------------------------------------------------------------------
echo ""
echo "3. Detection classes"
# ---------------------------------------------------------------------------

for class in "Credentials" "Cloud resource IDs" "Identity" "Affiliated entities" "Network topology"; do
    assert_contains "detection class documented: $class" "$SCRUB" "$class"
done
assert_contains "topology is --deep only" "$SCRUB" '| `--deep` only |'
assert_contains "32-hex ambiguity is triaged on context, not a bare regex" "$SCRUB" \
    "nearby-word context"
assert_contains "md5/checksum demote a 32-hex match" "$SCRUB" '`checksum`'
assert_contains "dashed-hostname IP form is covered alongside dotted" "$SCRUB" "ip-172-31-74-176"
assert_contains "placeholder emails are excluded" "$SCRUB" '`*.noreply.github.com`'
assert_contains "third-party addresses outrank the operator's own" "$SCRUB" \
    "ranks"
assert_contains "affiliated entities need alias expansion" "$SCRUB" "Alias expansion"
assert_contains "affiliated entities split substantive vs incidental" "$SCRUB" \
    "Substantive vs incidental"

# ---------------------------------------------------------------------------
echo ""
echo "4. Removability — every surface classed, permanence stated"
# ---------------------------------------------------------------------------

assert_contains "removability class is required on every finding" "$SCRUB" \
    "Every finding carries a **removability class**"
for surface in "Working tree" "Branch/tag history" "Issue body/comment" "PR body/comment" "Forks" "Published registries"; do
    assert_contains "removability row present: $surface" "$SCRUB" "$surface"
done
assert_contains "refs/pull row present" "$SCRUB" '`refs/pull/*`'
assert_contains "PR bodies are permanent" "$SCRUB" \
    "No delete endpoint exists for pull requests"
assert_contains "hidden refs refuse client rewrites" "$SCRUB" "deny updating a hidden ref"
assert_contains "issue edits leave userContentEdits" "$SCRUB" "userContentEdits"
assert_contains "unrecognized surface fails loudly" "$SCRUB" \
    "error, not a default"
assert_contains "'cleaned' is forbidden after a partial check" "$SCRUB" \
    "forbidden word unless every surface was checked"
assert_contains "rewrite-only reports name what was NOT checked" "$SCRUB" \
    "name the surfaces it did not check"
assert_contains "rotation is orthogonal to removability class" "$SCRUB" \
    "Don't conflate the two axes."
assert_contains "fresh-clone verification is required" "$SCRUB" \
    "Verify from a fresh clone of origin"
assert_contains "the report names which clone type was used" "$SCRUB" \
    "clones legitimately disagree"
assert_contains "local tags need --force on fetch" "$SCRUB" '`--force`'

# ---------------------------------------------------------------------------
echo ""
echo "5. Vendored trees are scanned by default"
# ---------------------------------------------------------------------------

assert_contains "vendored trees scanned by default" "$SCRUB" "Scan vendored trees by default"
assert_contains "the exclusion temptation is named and rejected" "$SCRUB" \
    "precisely backwards"
assert_contains "high volume means rank lower, never drop" "$SCRUB" \
    "never drop them"
assert_contains "vendored findings point upstream, not at a local edit" "$SCRUB" \
    "next reinstall overwrites the edit"
# The regression this guards: a default exclusion list is exactly the shape of
# the mistake. If one is ever added, each entry must be justified here.
assert_contains "any default exclusion list must be justified per entry" "$SCRUB" \
    "justify each entry against this failure mode"

# ---------------------------------------------------------------------------
echo ""
echo "6. Forge enumeration and visibility confirmation"
# ---------------------------------------------------------------------------

assert_contains "enumerates from the forge, not a manifest" "$SCRUB" \
    "never from a manifest"
assert_contains "manifest blind spots are quantified" "$SCRUB" "6 of 58"
assert_contains "authenticated search hits need visibility confirmed" "$SCRUB" \
    "Confirm visibility on every search hit"
assert_contains "fork sweep delegates to the existing script" "$SCRUB" \
    "repo-scrub-forks.sh"
assert_contains "warn-before-private is referenced" "$SCRUB" "warn-before-private"

FORKS_SH="$REPO_ROOT/scripts/repo/repo-scrub-forks.sh"
if [[ -f "$FORKS_SH" ]]; then
    ok "the delegated fork-sweep script exists at the referenced path"
else
    no "the delegated fork-sweep script exists at the referenced path" "missing $FORKS_SH"
fi

# ---------------------------------------------------------------------------
echo ""
echo "7. /repo:all integration — quiet by default, never fails the run"
# ---------------------------------------------------------------------------

assert_matches "all.md has a Scrub stage" "$ALL" '^### [0-9]+\. Scrub \(see \[\[scrub\]\]\)'
assert_contains "all.md runs the default form only" "$ALL" "Run the **default form only**"
for flag in "--deep" "--owner" "--forks"; do
    assert_contains "all.md explicitly withholds $flag" "$ALL" "$flag"
done
assert_contains "findings never fail the /repo:all run" "$ALL" \
    "**Findings never fail the run.**"
assert_contains "exit 2 reported as inconclusive, not clean" "$ALL" \
    "inconclusive, not clean"
assert_contains "scrub findings reach the final summary" "$ALL" "Scrub:"
assert_contains "the skipped line names the withheld scrub modes" "$ALL" \
    "scrub --deep/--owner/--forks"

# Stage numbering must be contiguous from 1 — the renumbering half of a stage
# insertion is exactly what gets forgotten.
STAGE_NUMS="$(grep -oE '^### [0-9]+\.' "$ALL_MD" | grep -oE '[0-9]+' | tr '\n' ' ')"
EXPECTED_NUMS=""
_n=1
for _ in $STAGE_NUMS; do EXPECTED_NUMS+="$_n "; _n=$((_n + 1)); done
assert_eq "all.md stage headings are numbered contiguously from 1" \
    "$EXPECTED_NUMS" "$STAGE_NUMS"

# Scrub is read-only, so it must sit before the stages that edit. Docs is the
# first mutating stage.
SCRUB_LN="$(grep -nE '^### [0-9]+\. Scrub' "$ALL_MD" | head -1 | cut -d: -f1)"
DOCS_LN="$(grep -nE '^### [0-9]+\. Docs' "$ALL_MD" | head -1 | cut -d: -f1)"
if [[ -n "$SCRUB_LN" && -n "$DOCS_LN" ]]; then
    assert_eq "the Scrub stage precedes the first mutating stage (Docs)" "yes" \
        "$([[ "$SCRUB_LN" -lt "$DOCS_LN" ]] && echo yes || echo no)"
else
    no "the Scrub stage precedes the first mutating stage (Docs)" \
        "scrub=$SCRUB_LN docs=$DOCS_LN"
fi

# ---------------------------------------------------------------------------
echo ""
echo "8. Command tables list scrub"
# ---------------------------------------------------------------------------

assert_contains "SKILL.md command table lists [[scrub]]" "$(cat "$SKILL_MD")" "| [[scrub]] |"
assert_contains "README command table lists /repo:scrub" "$(cat "$README_MD")" '| `/repo:scrub` |'

# ---------------------------------------------------------------------------
echo ""
echo "9. tidy prune tier (repo#145) — ASK, package-manager-native, never rm"
# ---------------------------------------------------------------------------

assert_contains "tidy.md detects a pnpm lockfile" "$TIDY" "pnpm-lock.yaml"
assert_contains "tidy.md detects an npm lockfile" "$TIDY" "package-lock.json"
assert_contains "the prune offer is ASK-tier, with rationale" "$TIDY" \
    "**ASK, not CACHE**"
assert_contains "--caches deliberately does not reach the prune" "$TIDY" \
    '`--caches` deliberately does'
assert_contains "the tier adds a tier and relaxes nothing" "$TIDY" \
    "adds a tier and relaxes nothing"
assert_contains "node_modules stays denylisted and ASK" "$TIDY" \
    "full-tree deletion stays denylisted"
assert_contains "prune runs the package manager's own verb" "$TIDY" \
    "runs the package manager's own verb"
assert_contains "pnpm is the real case, npm a near-no-op" "$TIDY" \
    "near-no-op"
assert_contains "pnpm workspaces need recursion" "$TIDY" '`-r`'
assert_contains "the pre-run size estimate is optional" "$TIDY" \
    "A pre-run size estimate is optional"
assert_contains "safety rule 10 covers the prune" "$TIDY" \
    "10. **Prune only through the package manager**"

# The core safety property: nothing in tidy.md may show an `rm` inside
# node_modules/, in any fence. The tier is defensible only because the package
# manager decides what is unreferenced.
#
# See the SCRUB_BASH_FENCES comment above: opener/closer are both
# indentation-tolerant so a fence nested in a list item (e.g. tidy.md's
# `git ls-files` block) is not skipped.
TIDY_BASH_FENCES="$(awk '/^[[:space:]]*```bash/{f=1;next} /^[[:space:]]*```/{f=0} f' "$TIDY_MD")"
assert_eq "no bash fence in tidy.md runs rm against node_modules" "0" \
    "$(printf '%s\n' "$TIDY_BASH_FENCES" | grep -cE 'rm .*node_modules')"
assert_eq "no bash fence in tidy.md hand-walks .pnpm" "0" \
    "$(printf '%s\n' "$TIDY_BASH_FENCES" | grep -cE 'rm .*\.pnpm')"
assert_eq "no bash fence in tidy.md runs git clean against node_modules" "0" \
    "$(printf '%s\n' "$TIDY_BASH_FENCES" | grep -cE 'git clean.*node_modules')"

# ---------------------------------------------------------------------------
echo ""
echo "10. Guard deferral claim (repo#168) is no longer unconditional"
# ---------------------------------------------------------------------------

README_TXT="$(cat "$README_MD")"
SKILL_TXT="$(cat "$SKILL_MD")"
assert_not_contains "README no longer claims Loom defers to this copy" "$README_TXT" \
    "Loom and other tooling defer to this copy rather than shipping their own"
assert_not_contains "SKILL.md no longer claims unconditional deferral" "$SKILL_TXT" \
    "Loom and other tooling defer to this copy instead"
assert_contains "README names the capability probe" "$README_TXT" \
    "worktree-write-confinement"
assert_contains "SKILL.md states deferral is conditional" "$SKILL_TXT" \
    "Deferral by other tooling is conditional"
assert_contains "SKILL.md records the single-marker hazard" "$SKILL_TXT" \
    "switches which guard runs entirely"
# Both guards now ask for bare IAM deletes. The Azure and Google Cloud denies
# remain deliberate differences.
assert_not_contains "SKILL.md no longer records the IAM-deletion divergence" "$SKILL_TXT" \
    "stricter on IAM deletion"
assert_not_contains "README no longer records the IAM-deletion divergence" "$README_TXT" \
    "stricter behavior on IAM deletion"
assert_contains "SKILL.md records the closed IAM-deletion divergence" "$SKILL_TXT" \
    "both copies now ask"
assert_contains "README records the closed IAM-deletion divergence" "$README_TXT" \
    "now ask in both copies"
assert_contains "SKILL.md records the Azure and Google Cloud deny default" "$SKILL_TXT" \
    'az … delete` and `gcloud … delete` by default'
assert_contains "README records the Azure and Google Cloud deny default" "$README_TXT" \
    'az … delete` and `gcloud … delete` by default'

# Loom's dispatcher runs the canonical guard only when the installed copy is
# readable and passes all four probes (repo#1383). README.md and the shipped
# guard reference describe that rule: each must name every probe, make the
# fallback conditional on a readable vendored copy, say the command is denied
# when neither guard can run, name the vendored pin, and stop short of claiming
# the selection holds, because which guard runs depends on the Repo Skills and
# Loom versions installed together. The search/jq masking probe is two markers
# counted as one capability.
DISPATCHER_PROBES=(
    'repo#29'
    'worktree-write-confinement'
    '--comment|--search'
    '--arg|--argjson'
    'gh-comment-body-literal-at'
)
assert_selection_doc() {  # <file> <section heading prefix>
    local label="${1##*/}" txt claim probe
    txt="$(awk -v heading="$2" '/^## / { selected = index($0, heading) == 1 } selected' "$1")"
    assert_contains "$label requires a readable copy that passes all four probes" "$txt" \
        "only when the installed copy is readable and passes all four probes"
    assert_contains "$label conditions the fallback on a readable vendored copy" "$txt" \
        '`guard-destructive-generic.sh` when that copy is readable'
    assert_contains "$label says the command is denied when neither guard can run" "$txt" \
        'When neither guard can run, Loom v0.20.184 denies the command'
    assert_contains "$label names the fail-open override" "$txt" 'LOOM_GUARD_WIRING_FAILOPEN=1'
    assert_contains "$label names the vendored guard pin" "$txt" 'guards.genericGuard'
    assert_contains "$label conditions the pin on the vendored copy's probes" "$txt" \
        'only if the vendored copy also passes all four probes'
    for claim in "allows the command when neither" "it now holds" "it holds" "passes **both**" "passes both"; do
        assert_not_contains "$label no longer claims: $claim" "$txt" "$claim"
    done
    for probe in "${DISPATCHER_PROBES[@]}"; do
        assert_contains "$label names the dispatcher probe $probe" "$txt" "$probe"
    done
}
assert_selection_doc "$README_MD" '## Destructive-command protection'
assert_selection_doc "$GUARD_CONFIG_MD" '## Loom guard deferral & parity'

# The probe list above describes the dispatcher's own selection condition, so
# exercise that condition instead of trusting a single marker: a canonical copy
# carrying every documented probe must be selected, and a copy missing any one
# of them, absent, or unreadable must fall back to the vendored guard. With no
# usable guard the dispatcher denies, unless the fail-open override is set. A probe
# added or dropped in .loom/hooks/guard-destructive.sh fails here until the
# docs move with it.
GUARD_SH="$REPO_ROOT/hooks/repo/guard-destructive.sh"
DISPATCHER_SH="$REPO_ROOT/.loom/hooks/guard-destructive.sh"
if [[ -f "$DISPATCHER_SH" ]]; then
    mkdir -p "$SCRATCH/hooks" "$SCRATCH/bare" "$SCRATCH/present/.claude/skills/repo/hooks"
    cp "$DISPATCHER_SH" "$SCRATCH/hooks/guard-destructive.sh"
    cp "$DISPATCHER_SH" "$SCRATCH/bare/guard-destructive.sh"
    printf '#!/usr/bin/env bash\necho VENDORED\n' > "$SCRATCH/hooks/guard-destructive-generic.sh"
    CANONICAL="$SCRATCH/present/.claude/skills/repo/hooks/guard-destructive.sh"
    PAYLOAD='{"tool_name":"Bash","tool_input":{"command":"ls"},"cwd":"/"}'
    write_canonical() {  # <probe to omit>
        local probe
        { echo '#!/usr/bin/env bash'; echo 'echo CANONICAL'
          for probe in "${DISPATCHER_PROBES[@]}"; do
              [[ "$1" == "$probe" ]] || echo "# $probe"
          done; } > "$CANONICAL"
    }
    dispatches_to() {  # <project root> <dispatcher>
        LOOM_GUARD_WIRING_FAILOPEN="${3:-0}" LOOM_PROJECT_ROOT="$1" \
            bash "$2" <<< "$PAYLOAD" 2>/dev/null
    }
    write_canonical ""
    assert_eq "dispatcher selects a canonical copy carrying every documented probe" "CANONICAL" \
        "$(dispatches_to "$SCRATCH/present" "$SCRATCH/hooks/guard-destructive.sh")"
    for probe in "${DISPATCHER_PROBES[@]}"; do
        write_canonical "$probe"
        assert_eq "dispatcher falls back when the canonical copy lacks $probe" "VENDORED" \
            "$(dispatches_to "$SCRATCH/present" "$SCRATCH/hooks/guard-destructive.sh")"
    done
    assert_eq "dispatcher falls back when no canonical copy is installed" "VENDORED" \
        "$(dispatches_to "$SCRATCH/absent" "$SCRATCH/hooks/guard-destructive.sh")"
    rm -f -- "$CANONICAL"
    ln -s "$SCRATCH/nowhere" "$CANONICAL"
    assert_eq "dispatcher falls back when the canonical copy is unreadable" "VENDORED" \
        "$(dispatches_to "$SCRATCH/present" "$SCRATCH/hooks/guard-destructive.sh")"
    neither="$(dispatches_to "$SCRATCH/absent" "$SCRATCH/bare/guard-destructive.sh")"
    assert_contains "dispatcher denies the command when neither guard can run" "$neither" \
        '"permissionDecision":"deny"'
    : > "$SCRATCH/bare/guard-destructive-generic.sh"
    assert_contains "dispatcher denies the command when the only vendored copy is empty" \
        "$(dispatches_to "$SCRATCH/absent" "$SCRATCH/bare/guard-destructive.sh")" \
        '"permissionDecision":"deny"'
    neither="$(dispatches_to "$SCRATCH/absent" "$SCRATCH/bare/guard-destructive.sh" 1)"
    assert_contains "dispatcher warns instead under the fail-open override" "$neither" \
        'Commands are running unguarded'
    assert_not_contains "dispatcher does not deny under the fail-open override" "$neither" \
        '"permissionDecision"'
    rm -f -- "$CANONICAL"
    write_canonical ""
    mkdir -p "$SCRATCH/present/.loom"
    printf '{"guards":{"genericGuard":"vendored"}}\n' > "$SCRATCH/present/.loom/config.json"
    # The pin counts only for a vendored copy carrying every probe (loom#17680),
    # so an empty or truncated one cannot displace the canonical guard.
    assert_eq "dispatcher ignores the pin when the vendored guard lacks the probes" "CANONICAL" \
        "$(dispatches_to "$SCRATCH/present" "$SCRATCH/hooks/guard-destructive.sh")"
    printf '# %s\n' "${DISPATCHER_PROBES[@]}" >> "$SCRATCH/hooks/guard-destructive-generic.sh"
    assert_eq "dispatcher keeps the vendored guard when the repository pins it" "VENDORED" \
        "$(dispatches_to "$SCRATCH/present" "$SCRATCH/hooks/guard-destructive.sh")"
else
    skip "dispatcher selection matches the documented probes" "Loom dispatcher not installed at $DISPATCHER_SH"
fi

# Parity is the precondition for emitting that marker, so pin the two gaps the
# reconciliation closed. Each has a tempting "simplification" that reopens it.
assert_contains "guard covers git stash pop/drop/clear" "$(cat "$GUARD_SH")" \
    'stash[[:space:]]+(pop|drop|clear)'
assert_contains "stash guard is toggleable" "$(cat "$GUARD_SH")" \
    "REPO_GUARD_STASH_SCOPE"
# The four checks that must scan the literal-redacted copy, not the raw command.
GUARD_TXT="$(cat "$GUARD_SH")"
# The SQL scan input is _SQL_SCAN: it must start from COMMAND_ASK_SCAN (never
# raw $COMMAND), optionally heredoc-masked from that same copy, and the DDL
# grep must read _SQL_SCAN.
assert_contains "SQL DDL scan input is seeded from the redacted working copy" "$GUARD_TXT" \
    '_SQL_SCAN="$COMMAND_ASK_SCAN"'
assert_contains "SQL DDL heredoc masking derives from the redacted working copy" "$GUARD_TXT" \
    '_SQL_SCAN=$(_sql_scan_mask_heredocs "$COMMAND_ASK_SCAN")'
assert_contains "SQL DDL scans the redacted working copy" "$GUARD_TXT" \
    'echo "$_SQL_SCAN" | grep -qiE "$SQL_DDL_PATTERN"'  # loom:pipe-grep-ok
# Exercise the cloud scan even for grep, which normally takes the read-only fast path.
# The hook allows silently and emits a JSON decision when it asks or denies.
assert_cloud_decision() {
    local label="$1" expected="$2" cmd="$3" decision
    if decision=$(jq -n --arg cmd "$cmd" --arg cwd "$REPO_ROOT" \
            '{tool_name:"Bash", tool_input:{command:$cmd}, cwd:$cwd}' \
        | REPO_GUARD_READONLY_FASTPATH=0 REPO_GUARD_CLOUD=1 REPO_GUARD_DECISION_LOG=0 bash "$GUARD_SH" \
        | jq -rs 'if length == 0 then "allow" else .[].hookSpecificOutput.permissionDecision end'); then
        assert_eq "$label" "$expected" "$decision"
    else
        no "$label" "could not read the guard decision"
    fi
}
cloud_cmd='aws s3 sync ./fixture s3://example-bucket'
assert_cloud_decision "cloud CLI text in a quoted grep pattern is allowed" allow "grep -F '$cloud_cmd' notes.txt"
assert_cloud_decision "an executable cloud CLI command asks for confirmation" ask "$cloud_cmd"
assert_contains "force-op parse reads the redacted working copy" "$GUARD_TXT" \
    'parse_force_ops "$COMMAND_ASK_SCAN"'
# The symlinked-ancestor half of the #4495 class.
assert_contains "write confinement resolves a physical spelling" "$GUARD_TXT" \
    "_wt_physical_form"

# The capability marker alone does not make Loom run this guard (repo#1384).
# `.loom/hooks/guard-destructive.sh` execs an installed copy only when the
# copy's source passes five probes, and one of them greps for the
# `gh-comment-body-literal-at` decision tag as a single literal. From v0.27.6
# through v0.29.22 gh_options() built that tag at runtime from the subcommand
# (`"gh-" verb "-body-literal-at"`), so the --body @path rule still denied while
# the probe failed and a Loom-managed repo silently ran the vendored guard.
# Nothing compared the dispatcher's probes with this file; the runs below do.
DISPATCHER_SH="$REPO_ROOT/.loom/hooks/guard-destructive.sh"
VENDORED_SH="$REPO_ROOT/.loom/hooks/guard-destructive-generic.sh"
if [[ -f "$DISPATCHER_SH" && -f "$VENDORED_SH" ]]; then
    DISPATCH_PROJECT="$SCRATCH/project with spaces"
    INSTALLED_GUARD="$DISPATCH_PROJECT/.claude/skills/repo/hooks/guard-destructive.sh"
    mkdir -p "${INSTALLED_GUARD%/*}" "$SCRATCH/bin"
    # Start the dispatcher with the real Bash. Its 'exec bash' finds this
    # recorder on PATH and passes the selected guard as the first argument.
    cat > "$SCRATCH/bin/bash" <<'SH'
#!/bin/sh
printf '%s\n' "$1"
SH
    chmod +x "$SCRATCH/bin/bash"
    dispatched_guard() {
        LOOM_PROJECT_ROOT="$1" PATH="$SCRATCH/bin:$PATH" \
            "$BASH" "$DISPATCHER_SH" </dev/null
    }
    cp "$GUARD_SH" "$INSTALLED_GUARD"
    assert_eq "Loom's dispatcher selects an installed copy of the real guard" \
        "$INSTALLED_GUARD" "$(dispatched_guard "$DISPATCH_PROJECT")"
    # Model the missing source literal in v0.27.6 through v0.29.22.
    grep -vF -- 'gh-comment-body-literal-at' "$GUARD_SH" > "$INSTALLED_GUARD"
    assert_eq "Loom's dispatcher falls back when the installed copy lacks the comment decision tag" \
        "$VENDORED_SH" "$(dispatched_guard "$DISPATCH_PROJECT")"
    assert_eq "Loom's dispatcher falls back when no copy is installed" "$VENDORED_SH" \
        "$(dispatched_guard "$SCRATCH/uninstalled")"
else
    skip "Loom's dispatcher selects an installed copy of the real guard" \
        "dispatcher or vendored guard not installed under $REPO_ROOT/.loom/hooks"
fi

# ---------------------------------------------------------------------------
echo ""
echo "11. Repo-local check extension point (repo#511)"
# ---------------------------------------------------------------------------
# WHY THIS SECTION EXISTS: before this hook existed, the only place a consumer
# could say "also run my own check" was an edit to the vendored scrub.md, and a
# reinstall deleted it. One consumer re-added the same wiring FOUR times
# (2am#463 -> #593 -> #594 -> v0.11.12 -> #775/#776 -> v0.12.2/v0.14.0 ->
# #1596). The hop only works while this file actually documents it, so every
# load-bearing clause is pinned here: if a future edit reworders one away, the
# consumer's wiring silently disconnects again with nothing to catch it — which
# is exactly how the first four regressions happened.

assert_contains "scrub.md names the repo-local check file" "$SCRUB" \
    '`.repo/scrub-local-checks.md`'
assert_contains "the file is READ and its checks RUN" "$SCRUB" \
    "read it and run the checks it lists"
assert_contains "findings fold in under the class each check names" "$SCRUB" \
    "under the class each one names"
# The load-bearing safety clause: a broken check must never read as a pass.
assert_contains "a check that cannot run is 'check incomplete'" "$SCRUB" \
    "check incomplete"
assert_contains "'check incomplete' is never reported as clean" "$SCRUB" \
    "never as clean"
assert_contains "an incomplete check forces the inconclusive exit code" "$SCRUB" \
    'inconclusive), never `0`'
assert_matches "exit 2 covers a repo-local check that could not run" "$SCRUB" \
    'repo-local check that could not run'
# The machine-readable form, and the fields a runner needs to act on it.
assert_contains "the [[local_check]] table is the machine-readable form" "$SCRUB" \
    "[[local_check]]"
for field in "name" "command" "class" "findings_exit"; do
    assert_contains "[[local_check]] documents the '$field' field" "$SCRUB" "$field"
done
assert_contains "the table wins when both forms are present" "$SCRUB" \
    "preferred when both are present"
# A local check inherits the report-only posture; a check that edits is a bug in
# the check, not a licensed exception to this command's whole safety story.
assert_contains "local checks are report-only too" "$SCRUB" \
    "report-only, like everything else here"
# The rationale has to survive too: without it, the next editor "simplifies"
# the hook back into "just edit scrub.md" and the four-time regression returns.
assert_contains "the rationale names the vendored-copy failure mode" "$SCRUB" \
    "deleted by the next reinstall"
assert_contains "the rationale cites the four-time incident" "$SCRUB" \
    "four times over a few months"
assert_contains "the pin list is named as the fallback, not the first choice" "$SCRUB" \
    ".claude/skills/repo/resync-ignore"
assert_contains "the report groups local findings under the declared class" "$SCRUB" \
    "Repo-local check findings are grouped by the class each"
assert_contains "the sample report shows a check-incomplete line" "$SCRUB" \
    "check incomplete: [local:"
assert_contains "the principles section names the local-check config" "$SCRUB" \
    '`.repo/scrub-local-checks.md`, never'

# The pin list referenced above must actually be implemented — a doc pointing at
# a mechanism that does not exist is worse than no pointer (the consumer follows
# it, the pin does nothing, and the next resync clobbers the file anyway).
RESYNC_IGNORE_LIB="$REPO_ROOT/lib/resync-ignore.sh"
if [[ -f "$RESYNC_IGNORE_LIB" ]]; then
    ok "the pin mechanism scrub.md points at is implemented (lib/resync-ignore.sh)"
else
    no "the pin mechanism scrub.md points at is implemented (lib/resync-ignore.sh)" \
       "missing $RESYNC_IGNORE_LIB — scrub.md tells consumers to pin a path in .claude/skills/repo/resync-ignore, so that list must be honored by install.sh and resync-installed.sh"
fi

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
