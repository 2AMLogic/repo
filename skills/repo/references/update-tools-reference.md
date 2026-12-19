# /repo:update-tools — Reference Notes

Extended per-tool discovery edge cases, three-axis drift details, resync
migration notes, and default-branch protection implementation for
[[update-tools]] (`commands/repo/update-tools.md`).

## Tool discovery and metadata edge cases (Step 1)

### Mirror deduplication (`.claude/skills/<tool>/` vs `.agents/skills/<tool>/`)

Dual-surface installers write C5 `install-metadata.json` under both
`.claude/skills/<tool>/install-metadata.json` and
`.agents/skills/<tool>/install-metadata.json`, while Antigravity/Codex-only
installs write only `.agents/skills/<tool>/install-metadata.json`.

- When `find . -maxdepth 4 -name "install-metadata.json"` returns both for the
  same `<tool>`, deduplicate by `<tool>` and evaluate
  `.claude/skills/<tool>/install-metadata.json` as primary.
- When only `.agents/skills/<tool>/install-metadata.json` exists, recognize it
  as a C5 tracked mirror that intentionally omits `.install-local.json` rather
  than firing a false `repo#96` `"sidecar missing — re-run installer?"` warning.
  Check `.claude/skills/<tool>/.install-local.json` if `.claude/skills/<tool>/`
  exists before emitting `sidecar missing`.

### Tool-specific resolution rules

- **Repo Skills** (`.claude/skills/repo/` or `.agents/skills/repo/`): when
  C6 lookup yields no usable local source, use Step 1's self-target recipe
  to extract the installed umbrella skill's GitHub URL (Claude first, then
  Agents), strip the host prefix and optional `.git` suffix, and fall back
  to `2AMLogic/repo` if no URL is found. Use the resolved `owner/repo` for
  Step 2's Contents API version lookup even when the selected Agents
  receipt has no sidecar. Commit drift remains unknown.
- **kicad-tools** (`.kct/install-metadata.json`): does not conform to C5/C6.
  Carries `kct_version` / `kct_commit` and records `source_mode` (`"path"` or
  `"git"`) and `source_ref` inline without a sidecar. `"path"` uses `source_ref`
  as `<source>` directly; `"git"` (the default) has no local clone — treat like
  "source unknown" and skip straight to Step 2's GitHub check (never report as
  missing/broken source repo).
- **Loom** (`.loom/`): conforms to C6's ladder, using the plain-text
  `.loom/loom-source-path` (a single path, not JSON) as its sidecar instead of
  `.install-local.json`. Treat `.loom/loom-source-path`'s presence as a resolved
  sidecar for Step 3's `sidecar missing` check. If C6 lookup finds no usable
  clone, validate and verify the tracked `loom_source_remote` as described in
  Step 1. Report stale or missing sidecar diagnostics alongside the version
  comparison, with commit drift unknown.
- **squad** (`.claude/skills/squad/` or `.agents/skills/squad/`): use the
  selected receipt's `repository` GitHub URL when it names
  `package: @rjwalters/squad` and no local remote is usable, including an
  Agents-only mirror without a sidecar. Follow the release-path rule in
  Step 1 and the recipe in `followups-routing.md`; only infer the mapped
  slug without a URL when the source resolves to a release directory.
  Compare versions through GitHub and report unknown commit drift.
- **Anvil** (`.anvil/install-metadata.json`): `install-anvil.sh` skips
  overwriting consumer-modified skill bodies while stamping `anvil_version`
  (`anvil#1320`). Read `skipped_overrides`, `skill_versions` (`anvil#633` —
  pre-#633 manifests without `skill_versions` mark frozen skills as `unknown`),
  and `skill_hashes` directly from the tracked manifest. Optional fast path
  (only when present, `anvil#1324+`):

  ```bash
  if [[ -x "<source>/scripts/check-install-staleness.sh" ]]; then
    <source>/scripts/check-install-staleness.sh <this-repo>          # human report
    <source>/scripts/check-install-staleness.sh <this-repo> --json   # machine-readable
    # exit 0 = uniformly current, 1 = N skill(s) frozen behind, 2 = could not evaluate
  fi
  ```

- **Dev installs (`install.sh --dev .`)**: symlink files directly into
  `.claude/` (or `.agents/`), so stamped-version comparison is meaningless.
  Detect via either `dev: true` in metadata OR structural symlink check
  `[[ -L <path> ]]` on a primary installed file (same check
  `scripts/repo/resync-installed.sh:317` uses).

## Three-axis drift and GitHub fallback rationale (Step 2)

### Why three drift dimensions matter

1. **Version drift**: installed `version` vs `VERSION` / `package.json` /
   `pyproject.toml` at `origin/HEAD`.
2. **Commit drift**: `git -C <source> log --oneline <installed-commit>..origin/HEAD | wc -l`.
   Upstream routinely merges work without bumping `VERSION` (observed: 24 and 7
   commits behind while `VERSION` matched, `repo#291`). Verify resolvability
   first with `git -C <source> cat-file -e <installed-commit>^{commit} 2>/dev/null`;
   if `<source>` is missing, commit is absent, or upstream rebased it away,
   record `unknown` — never `0 commits behind`.
3. **Frozen-component drift**: Anvil's `skipped_overrides` + `skill_versions`
   (0 by construction for Loom, Repo Skills, kicad-tools, squad). Computable
   without a source clone or remote fetch.

### GitHub API version check order

Tags routinely lag `VERSION` (observed on `2AMLogic/loom`: tag `v0.18.0` vs
`VERSION` `0.18.121`), so read `VERSION`, `package.json`, or `pyproject.toml`
at `origin/HEAD` via `gh api repos/<owner>/<repo>/contents/<file>` before
falling back to `/tags` or latest release. If a fallback tag is older than the
installed version, report `UNKNOWN` — never `STALE`.

### Repo move / stale remote check

After reading `<owner>/<repo>` from `<source>`'s `origin` remote, verify via
`gh api repos/<owner>/<repo> --jq .full_name`. If `full_name` differs, use
`full_name` for checks/followups and add a report row suggesting
`git -C <source> remote set-url origin <new-url>` (do not rewrite the remote).

## Resync, `layout_version`, and local-modification details (Step 4)

### C7 resync vs. installer re-run

- **Loom**: resolves target via `git rev-parse --git-common-dir` (points at
  primary checkout even from a linked worktree). Prefer `--output <dir>` in
  Loom-managed repos or mid-sweep so resync stages into a disposable detached
  worktree without touching the primary checkout (`--allow-worktree` is the
  primary-writing fallback). Never run `<source>/install.sh --quick -y <this-repo>`
  on an existing `.loom/` (it refuses non-interactive reinstall). Only
  `--confirm-reinstall` is Loom's destructive uninstall-then-reinstall path
  (confirm separately; inventory project-owned hooks/scripts/config first).
- **Repo Skills**: resolves target via `git rev-parse --show-toplevel` (writes
  to current worktree). Re-stamps `version`/`commit` into tracked
  `install-metadata.json` and `last_resync` into `.install-local.json`. On a
  `layout_version` bump (e.g. 1 → 2 adding `.agents/skills/repo/`), re-running
  `install.sh` is safe and idempotent.
- **Anvil and kicad-tools (`issue #135`)**: verified idempotent on re-run
  (`install-anvil.sh` sets `UPGRADE=true` in Stage 3; `install-kct.sh` no-ops
  existing dependencies in Stage 5).
- **`resync-installed.sh` self-sync caveat**: because `resync-installed.sh`
  overwrites itself mid-run, an older copy can fail partway through after
  writing the newer script (observed 0.16.0 → 0.18.0: `verb_past: unbound
  variable`). Retry once before escalating.

### Flagging repo-local modifications between dry-run and apply

For a Repo Skills or Loom copy install, run this preview from the consumer
root, with `TOOL` set to the selected tool and `SOURCE` to its absolute
source-clone path. For Loom on a branch, in a linked worktree, or mid-sweep,
also set `OUTPUT` to the staging directory (and `BASE` if you pass `--base`);
the updater refuses a linked worktree without `--output`. Choose the landing
checkout first (see staged Loom landing below); run from that checkout with
an absolute, nonexistent `OUTPUT`. Leave `OUTPUT` and `BASE` unset for
direct updates. Step 1's selected source clone must be
usable and pulled before constructing the array. The preview shows the full
report on stderr and emits existing-file update candidates on stdout. Inspect
the report before applying.

```bash
case "$TOOL" in
  repo|repo-skills)
    updater=("$SOURCE/scripts/repo/resync-installed.sh" --source "$SOURCE" --target "$PWD")
    verb=sync ;;
  loom)
    updater=(./.loom/scripts/resync-installed.sh --source "$SOURCE")
    # From a linked worktree or mid-sweep, stage with the same OUTPUT (and
    # BASE, if given) the apply step will use. A dry run removes its staging
    # worktree, so the apply run can reuse the path.
    [[ -z "${OUTPUT:-}" ]] || updater+=(--output "$OUTPUT")
    [[ -z "${BASE:-}" ]] || updater+=(--base "$BASE")
    verb=update ;;
  *) exit 1 ;;
esac

status=0
preview=$("${updater[@]}" --dry-run) || status=$?
printf '%s\n' "$preview" >&2
case "$status" in
  0) ;;  # already in sync
  2) sed -n "s/^[[:space:]]*would $verb[[:space:]][[:space:]]*//p" <<<"$preview" ;;
  *) exit "$status" ;;  # preview failed, stop before apply
esac
```

Read each candidate as a whole line. For Loom, separate any explanatory
suffix from the path and use the updater's source mapping (e.g.
`roles/guide.md` maps to `defaults/roles/guide.md`). For Repo Skills, use
the map in `scripts/repo/resync-installed.sh` (e.g.
`.claude/commands/repo/links.md` maps to `commands/repo/links.md`).
Check each mapped source in the clone:

```bash
git -C <source> diff --name-only <installed-commit>..origin/HEAD -- <source-path>
```

A successful diff with empty output means **LOCAL MODIFICATION**. If the
mapping or comparison fails, pause for a manual comparison before applying.
List each flagged installed path and show
`git diff --no-index -- <source>/<source-path> <this-repo>/<installed-path>`.
For staged Loom updates the comparison is against the committed file in the
staging base (`git show "${BASE:-HEAD}:<installed-path>"`), since the preview
worktree is removed and uncommitted edits in the invoking checkout will not
be copied there. Wait for the operator to choose **apply and re-patch**,
**skip this tool**, or **abort**. For a re-patch, save the edits before resync
and verify them before committing.

### Apply the approved preview

In the same consumer checkout and shell, after reviewing the report and
receiving confirmation, reuse the exact preview array (including `--source`,
`--output` and `--base` for Loom when selected). Omit only `--dry-run`:

```bash
"${updater[@]}" || exit 1
```

Read the complete apply report. For staged Loom, inspect the files in
`OUTPUT`, including metadata and any patches the operator chose to re-apply.
Do not derive the change list from the invoking checkout.

Note: a large `blocked` count after a `chore(tooling): update loom …`
commit is a subject mismatch with `RESYNC_COMMIT_SUBJECT_RE` (use Step 5's
`chore(loom): resync installed Loom to v<new>`).

Historical `.loom/roles/guide.md` note: prior to Loom 0.18.130 (`loom#6627`),
this repo patched `preflight_refresh_docs_pr_exclude()`; upstream now ships
`refresh_docs_pr_exclude_from_origin()`. Do not re-apply the old historical
patch; any new divergence in `roles/guide.md` should be investigated fresh.
Shape for re-applying a genuine local patch after resync:

```bash
git log --oneline -- .loom/roles/guide.md          # find <last-restoring-commit>
# Apply and verify in the checkout that received resync output.
git show <last-restoring-commit> -- .loom/roles/guide.md | git -C "${OUTPUT:-$PWD}" apply
(cd "${OUTPUT:-$PWD}" && bash commands/repo/tests/test-work-log-docs-pr-self-loop.sh)
```

For **Loom specifically**, `--confirm-reinstall` is the destructive
uninstall-then-reinstall fallback (confirm separately; inventory and back up
project-owned Loom hooks, scripts, and agent configuration first):

```bash
<source>/install.sh --quick -y --confirm-reinstall <this-repo>
```

Two blind spots remain: files touched by *both* upstream and a local patch
(caught by Step 5's net-negative-lines cross-check), and `would remove` lines
for retired upstream files (save local content before applying).

## Default-branch protection detector and landing paths (Step 5)

Mirrors `.loom/scripts/land-resync-commit.sh`'s `default_branch_requires_pr()`
(lines 598–625 at `082176e`) — reuse the pattern without sourcing the script:

```bash
DEFAULT=$(git -C <this-repo> symbolic-ref --quiet --short refs/remotes/origin/HEAD | sed 's#^origin/##')
DEFAULT=${DEFAULT:-main}
CUR=$(git -C <this-repo> symbolic-ref --short HEAD)

PROTECTION_SOURCE=""
default_branch_requires_pr() {
  if [ "$FORCE_BRANCH" = "1" ]; then
    PROTECTION_SOURCE="--branch forced the branch + PR path (detection skipped)"
    return 0
  fi
  case "$(printf '%s' "${LOOM_FORGE_TYPE:-}" | tr '[:upper:]' '[:lower:]')" in
    gitea) return 1 ;;
  esac
  command -v gh >/dev/null 2>&1 || return 1
  local rule_types
  if ! rule_types="$(cd <this-repo> && gh api "repos/{owner}/{repo}/rules/branches/$DEFAULT" --jq '.[].type' 2>/dev/null)"; then
    PROTECTION_SOURCE="rules API call failed — assumed protected (fail closed)"
    return 0
  fi
  if grep -qvE '^[A-Za-z0-9_]*$' <<< "$rule_types"; then
    PROTECTION_SOURCE="rules API answer unparseable — assumed protected (fail closed)"
    return 0
  fi
  if grep -qxE 'pull_request|required_status_checks' <<< "$rule_types"; then
    PROTECTION_SOURCE="ruleset rule(s): $(grep -xE 'pull_request|required_status_checks' <<< "$rule_types" | tr '\n' ' ' | sed 's/ $//')"
    return 0
  fi
  local legacy
  legacy="$(cd <this-repo> && gh api "repos/{owner}/{repo}/branches/$DEFAULT/protection" \
    --jq '[.required_pull_request_reviews, .required_status_checks] | map(select(. != null)) | length' 2>/dev/null || true)"
  if [[ "$legacy" =~ ^[0-9]+$ && "$legacy" -gt 0 ]]; then
    PROTECTION_SOURCE="legacy branch protection (PR reviews / status checks required)"
    return 0
  fi
  return 1
}
```

### Three landing paths

Set `TOOL`, `OLD_VERSION`, and `NEW_VERSION` from the confirmed update.
Set `OLD_COMMIT` and `NEW_COMMIT` to the installed and updated commits
(empty if unavailable) for each tool. Initialize the shared subject before
any of the three paths (Loom's resync guard requires its exact subject).
The `printf` formats emit the UTF-8 arrow from ASCII input for system Bash 3.2.

```bash
MSG="$(printf 'chore(tooling): update %s %s\342\206\222%s' "$TOOL" "$OLD_VERSION" "$NEW_VERSION")"
if [ "$TOOL" = loom ]; then
  MSG="chore(loom): resync installed Loom to v$NEW_VERSION"
elif [ "$OLD_VERSION" = "$NEW_VERSION" ] &&
     [ -n "${OLD_COMMIT:-}" ] && [ -n "${NEW_COMMIT:-}" ] &&
     [ "$OLD_COMMIT" != "$NEW_COMMIT" ]; then
  MSG="$(printf 'chore(tooling): update %s %s (%s\342\206\222%s)' \
    "$TOOL" "$OLD_VERSION" "${OLD_COMMIT:0:7}" "${NEW_COMMIT:0:7}")"
fi
```

Run the selected landing block with this subject. On any failure, stop the
landing flow, report the error, and keep the changes for diagnosis. For Loom
with `OUTPUT` set use the staged landing recipe instead of the three direct
checkout commit blocks.

1. **Unprotected default branch (`$CUR = $DEFAULT && ! default_branch_requires_pr`)**:

   ```bash
   if [ "$CUR" = "$DEFAULT" ] && ! default_branch_requires_pr; then
     tmp="tooling/update-<tool>-<new>"
     git -C <this-repo> checkout -b "$tmp" || exit 1
     git -C <this-repo> commit -m "$MSG" || exit 1
     git -C <this-repo> checkout "$DEFAULT" || exit 1
     git -C <this-repo> merge --ff-only "$tmp" || exit 1
     git -C <this-repo> branch -d "$tmp" || exit 1
   fi
   ```

2. **Already on a feature branch (`$CUR != $DEFAULT`)**:

   ```bash
   if [ "$CUR" != "$DEFAULT" ]; then
     git -C <this-repo> commit -m "$MSG" || exit 1
     echo "Landed the update on '$CUR' (not '$DEFAULT') — you are on a feature branch."
   fi
   ```

3. **Protected default branch (`$CUR = $DEFAULT && default_branch_requires_pr`, or `--branch`)**:

   ```bash
   if [ "$CUR" = "$DEFAULT" ] && default_branch_requires_pr; then
     WANT_BRANCH="tooling/update-<tool>-<new>"
     git -C <this-repo> fetch origin "$DEFAULT" --quiet || exit 1
     if [ -x <this-repo>/.loom/scripts/worktree.sh ] && [ -n "${ISSUE_NUMBER:-}" ]; then
       # worktree.sh prefixes custom branch names to feature/<arg>
       <this-repo>/.loom/scripts/worktree.sh "$ISSUE_NUMBER" "$WANT_BRANCH" || exit 1
       WT="<this-repo>/.loom/worktrees/issue-$ISSUE_NUMBER"
     else
       WT_ROOT="<this-repo>/.loom/worktrees"; [ -d "<this-repo>/.loom" ] || WT_ROOT="/tmp"
       WT="$WT_ROOT/tooling-update-<tool>-<new>"
       git -C <this-repo> worktree add -b "$WANT_BRANCH" "$WT" "origin/$DEFAULT" || exit 1
     fi
     BRANCH="$(git -C "$WT" symbolic-ref --short HEAD)" || exit 1
     # Re-run step 4's installer/updater inside $WT (cwd-based), isolate footprint, cross-check, then:
     git -C "$WT" commit -m "$MSG" || exit 1
     echo "$DEFAULT is protected — landed on '$BRANCH' in $WT instead of local $DEFAULT."
   fi
   ```

   After the protected-branch commit succeeds, and only on explicit
   operator confirmation, push `$BRANCH` (never `$DEFAULT`) and open the PR:

   ```bash
   git -C "$WT" push -u origin "$BRANCH" || exit 1
   gh pr create --head "$BRANCH" --base "$DEFAULT" --title "$MSG" \
     --body "Automated tool bump via /repo:update-tools (Safety Rule 5 carve-out)."
   ```

### Staged Loom landing (`--output`)

Before step 4, choose the checkout that should receive the commit. For a
feature branch or unprotected default branch, this is the invoking checkout.
For protected default or forced `--branch`, create the tooling worktree as
in path 3 (run the creation commands through the `BRANCH` assignment),
and run preview and apply from that worktree. Set `LAND_REPO` to its absolute path (or to the original
checkout for the other two paths). Retain that choice throughout. Both runs
use the same absolute `SOURCE`, `OUTPUT`, and optional `BASE`.

The updater creates a fresh detached checkout at `OUTPUT`, based on the
invoking HEAD or the explicit `BASE`. Review `git -C "$OUTPUT" status --short`
and its diff. In that checkout, run **only the updater's printed `git add --`
command** with its exact allowlist of resync paths (including new and removed
files). Do not copy its suggested commit message or push command. Re-apply
and stage approved local patches in `OUTPUT` too, and review the staged
`git diff --stat --cached` and `git diff --numstat --cached` there for loss of
local edits. The initial staging checkout was clean; unrelated dirty paths
are excluded by the allowlist. If apply produced no paths and the staging
checkout is clean, report already current and remove the empty worktree.
With `--no-commit`, leave it available and report its path. Otherwise,
after reviewing the staged changes with the initialized Loom subject, confirm
the selected checkout is still on the intended branch with a clean index and
preserve unrelated working-tree edits. If the base or destination differs,
review the staged diff against the intended branch before cherry-picking it:

```bash
STAGED_BASE=$(git -C "$OUTPUT" rev-parse HEAD) || exit 1
git -C "$OUTPUT" commit -m "$MSG" || exit 1
STAGED_COMMIT=$(git -C "$OUTPUT" rev-parse HEAD) || exit 1
LAND_HEAD=$(git -C "$LAND_REPO" rev-parse HEAD) || exit 1
if [ "$STAGED_BASE" = "$LAND_HEAD" ]; then
  git -C "$LAND_REPO" merge --ff-only "$STAGED_COMMIT" || exit 1
else
  git -C "$LAND_REPO" cherry-pick "$STAGED_COMMIT" || exit 1
fi
git -C "$LAND_REPO" worktree remove "$OUTPUT" || exit 1
```

A failed commit or landing leaves `OUTPUT` available for diagnosis; resolve any cherry-pick conflicts before removing it. Report
the landed SHA from `LAND_REPO`. For a tooling branch, offer path 3's push
and PR commands only after explicit operator confirmation. Never push the
default branch or the detached staging checkout.
