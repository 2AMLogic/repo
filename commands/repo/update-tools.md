---
name: "update-tools"
description: "Check installed tool packages (Loom, Anvil, Repo Skills, …) against their source repos and offer to update"
domain: repo
type: command
user-invocable: true
---

# /repo:update-tools — Tool Package Updates

Find every tool package installed into this repo by an Anvil/Loom-style
installer, compare each against its source, and offer to update stale ones.
Third-party package dependencies (npm/cargo/pip, Dependabot) belong to
[[deps]], not this command.

Unlike safe-fix hygiene commands, updates execute tool installers/updaters, so
this command **reports and confirms before updating** (`--check` is report-only).
Confirmed updates are committed and landed on the default branch (never pushed),
unless `--no-commit` (`--stage-only`) is passed or the default branch is
PR-protected (step 5 lands on a `tooling/…` branch and offers a PR; `--branch`
forces that path). Detailed edge cases and scripts live in
`.claude/skills/repo/references/update-tools-reference.md`
or `.agents/skills/repo/references/update-tools-reference.md`.

## Usage

```
/repo:update-tools               # Report, then offer updates (commit + land on default branch)
/repo:update-tools --check       # Report only, never writes
/repo:update-tools loom          # Only check/update one tool
/repo:update-tools --no-commit   # Update the working tree but leave it uncommitted for review
/repo:update-tools --branch      # Force step 5's branch + PR landing path unconditionally
```

## Steps

### 1. Discover installed tools

Sweep dynamically rather than hardcoding paths (repo#165):

```bash
find . -maxdepth 4 -name "install-metadata.json" \
  -not -path "*/node_modules/*" -not -path "*/.venv/*" 2>/dev/null
```

**Deduplicate `.agents/skills/<tool>/` mirrors.** When both
`.claude/skills/<tool>/install-metadata.json` and
`.agents/skills/<tool>/install-metadata.json` exist for the same `<tool>`,
deduplicate by `<tool>` and evaluate `.claude/skills/<tool>/install-metadata.json`
as primary. If only `.agents/skills/<tool>/install-metadata.json` exists
(Antigravity/Codex-only install), treat it as a C5 tracked mirror that
intentionally omits `.install-local.json` — do **not** emit a false `repo#96`
`"sidecar missing — re-run installer?"` warning (check
`.claude/skills/<tool>/.install-local.json` if `.claude/skills/<tool>/` exists
first).

Metadata layout (**C5**) and source resolution (`sidecar → legacy inline →
unknown`, **C6**, including the `repo#96` signature) are normative in the
[tool-package installer contract][contract]. Read key variants (`version` /
`loom_version` / `anvil_version` / `kct_version`). In a linked worktree, also
check the primary checkout's sidecar via `git rev-parse --git-common-dir`. An
unresolved source skips to step 2's GitHub check (not an error).

[contract]: https://github.com/2AMLogic/repo/blob/main/INSTALLER-CONTRACT.md

Known family members: Loom (`.loom/`), Anvil (`.anvil/`), Repo Skills
(`.claude/skills/repo/`), squad (`.claude/skills/squad/`), kicad-tools
(`.kct/`), and any future tool matching this layout. Per-tool rules (full
details in `update-tools-reference.md`):

- **kicad-tools** (`.kct/install-metadata.json`): non-C5/C6; `"path"` uses
  `source_ref` as `<source>`; `"git"` (default) skips straight to GitHub check
  (never report as missing source repo).
- **Repo Skills** (`.claude/skills/repo/` or `.agents/skills/repo/`): if
  no usable local source is resolved, use the installed umbrella skill's
  GitHub URL, as in `followups-routing.md`. Prefer the readable Claude
  skill, then the Agents skill, and normalize the URL to `owner/repo`:

  ```bash
  skill_md=.claude/skills/repo/SKILL.md
  [[ -r "$skill_md" ]] || skill_md=.agents/skills/repo/SKILL.md
  repo_url=$(grep -oE 'https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' "$skill_md" 2>/dev/null | head -n 1 || true)
  slug=${repo_url#https://github.com/}
  slug=${slug%.git}
  slug=${slug:-2AMLogic/repo}
  ```

  Use that slug for step 2's GitHub version check even with only the
  sidecar-free Agents receipt. Commit drift stays unknown.
- **Loom** (`.loom/`): sidecar is plain-text `.loom/loom-source-path` (treat
  its presence as a resolved sidecar for step 3's `sidecar missing` check).
  Look for a local clone in C6 order: read the single path in
  `.loom/loom-source-path`, then try the legacy inline source, then the primary
  checkout's `.loom/loom-source-path` in a linked worktree. Skip missing paths
  and use the first usable clone for step 2. Keep track of any sidecar whose
  recorded directory is missing for the report in step 3.

  If these lookups yield no clone, read `loom_source_remote` from the tracked
  `.loom/install-metadata.json`. Parse the GitHub remote (for example,
  `https://github.com/<owner>/<repo>.git` or `git@github.com:<owner>/<repo>`).
  Require the host to be `github.com` and the path to be a valid `owner/repo`
  after stripping an optional trailing `.git`. Verify the
  candidate with `gh api repos/<owner>/<repo> --jq .full_name`. Use the
  returned `owner/repo` for step 2's GitHub version-file lookup and for
  `/repo:followups` routing. If the field is absent, the URL is invalid or
  non-GitHub, or verification fails to return a valid slug, leave the target
  `UNKNOWN`. Commit drift stays unknown without a clone.
- **squad** (`.claude/skills/squad/` or `.agents/skills/squad/`): conforms
  to C5/C6; its sidecar may point to `<SQUAD_HOME>/current` (no git remote),
  or be absent on the Agents mirror. When no usable local remote exists,
  apply the **release-path rule** to the selected receipt naming
  `package: @rjwalters/squad`: resolve `owner/repo` from its recorded
  `repository` GitHub URL even if no source is resolved. If the URL is
  absent and the source resolves to a release directory, use the
  known-package map (`@rjwalters/squad` → `2AMLogic/squad`) and say it
  is inferred — never assume the npm scope equals the GitHub owner. Use
  step 2's GitHub version check with the resolved slug; commit drift stays
  unknown. An unrecognized package, invalid URL, or absent URL without a
  release directory leaves the target UNKNOWN. See `followups-routing.md`
  for the recorded-URL recipe.
- **Anvil** (`.anvil/install-metadata.json`): read `skipped_overrides` and
  `skill_versions` directly from the tracked manifest (`anvil#1320` / `anvil#633`,
  using `<source>/scripts/check-install-staleness.sh` only if executable) so
  frozen skills are never masked by top-level `anvil_version`.
- **Dev installs (`install.sh --dev .`)**: detect via `dev: true` in metadata
  OR symlink check `[[ -L <path> ]]` on a primary installed file. Dev-mode tools
  skip step 2's version comparison and are never offered an update in step 4.

### 2. Determine the latest version of each

- **Dev-mode tools:** check only whether the source clone is behind its remote
  (`git -C <source> fetch origin --quiet && git -C <source> log --oneline HEAD..origin/HEAD | wc -l`).
- **Non-dev tools with a local `<source>`:** fetch `origin`, verify the remote
  slug against `gh api repos/<owner>/<repo> --jq .full_name` (if moved, use
  `full_name` and report the `remote set-url` fix), and measure **three**
  dimensions:
  1. **Version drift:** installed `version` vs `origin/HEAD` `VERSION` /
     `package.json` / `pyproject.toml`.
  2. **Commit drift:** `git -C <source> log --oneline <installed-commit>..origin/HEAD | wc -l`
     after confirming resolvability with
     `git -C <source> cat-file -e <installed-commit>^{commit} 2>/dev/null`
     (otherwise record **unknown**, never `0 commits behind`).
  3. **Frozen-component drift:** count from step 1 (`0` for tools without
     per-component manifests).
- **No local `<source>` (GitHub API fallback):** read `VERSION`,
  `package.json`, or `pyproject.toml` on `origin/HEAD` via
  the Contents API first. For example, with `slug` set to the resolved
  `owner/repo` from step 1:

  ```bash
  gh api "repos/$slug/contents/VERSION" --jq .content | base64 -d
  ```

  Fall back to `/tags` or latest release only if none exist (if a
  lagging tag is older than installed, report `UNKNOWN`, never `STALE`). Commit
  drift stays unknown; frozen-component drift is still computed from metadata.

### 3. Report

```
TOOL PACKAGES
=============
| Tool        | Installed        | Latest  | Status      |
|-------------|------------------|---------|-------------|
| loom        | 0.9.1 (Jun 4)    | 0.10.6  | STALE       |
| anvil       | 0.11.6 (Jul 1)   | 0.11.6  | current, but 14 skill(s) frozen behind (memo 0.10.1, deck 0.10.1, …) |
| other-tool  | 1.2.0 (commit abc1234) | 1.2.0 | current, but 24 commits behind source HEAD |
| repo-skills | 0.8.0 (Aug 9)    | —       | dev (symlinked to /Users/you/GitHub/repo) |
| kicad-tools | 2.3.0 (May 20)   | ?       | source repo missing — clone it? |
| some-tool   | 1.2.0 (Jun 30)   | ?       | sidecar missing — re-run installer? |
```

Resolve non-dev status from all three dimensions in precedence order:

| Version vs `origin/HEAD` | Frozen (step 2.3) | Commit vs `origin/HEAD` | Status |
|---|---|---|---|
| behind | — | — | `STALE` |
| equal | N > 0 | M > 0 commits behind | `current, but N skill(s) frozen behind (<name> <ver>, …); also M commits behind source HEAD` |
| equal | N > 0 | 0 or unknown | `current, but N skill(s) frozen behind (<name> <ver>, …)` |
| equal | 0 | 0 commits behind | `current` |
| equal | 0 | N > 0 commits behind | `current, but N commits behind source HEAD` |
| equal | 0 | not computable | `current (commit drift unknown — <why>)` |

- **squad release-path wording:**
  `current (commit drift unknown — source is a release install, not a source clone)`.
  If routing used only the mirror receipt, report
  `current (commit drift unknown — no source clone)` when the versions match.
- **Commit-drift rows:** put installed short SHA in `Installed` (`1.2.0 (commit abc1234)`).
- **`source repo missing` vs `sidecar missing`:** keep distinct. Report
  `sidecar missing` for Loom only when `.loom/loom-source-path` is also absent,
  and never on an `.agents/skills/<tool>/` C5 mirror alone when no `.claude/`
  sidecar is expected. For Loom, report `source repo missing` for a stale
  `.loom/loom-source-path` and tell the user to refresh it with the current
  clone path. Include the applicable diagnostic alongside the version result
  even when the GitHub lookup succeeds. On the metadata fallback, include
  `commit drift unknown — no source clone` for every result.
- **Dev-mode rows:** always `dev (symlinked to <source>)` (or fold source-behind
  into `dev (symlinked; source clone N commits behind origin)`), never `current`
  or `STALE`. Summarize upstream changelog entries between installed and latest
  for non-dev tools where available.

### 4. Update (with confirmation)

- **Never offer dev-mode tools an update** (operator runs `git -C <source> pull`
  for source-behind dev installs).
- **Offer commit-drift tools on the same terms as `STALE`**, but never offer a
  tool whose commit drift was `unknown` on that basis alone.
- **Frozen components:** never pass `install-anvil.sh --force` on your own
  initiative; show the trade-off and `diff -ru <source>/anvil/skills/<name> <this-repo>/.anvil/skills/<name>`
  and let the operator choose (plain re-run only if also commit-behind).

For each approved non-dev tool, update `<source>` first, then run its C7 resync
(`--dry-run` first, checking `layout_version` bumps which require re-running the
installer — safe/idempotent for Repo Skills, Anvil, and kicad-tools, while Loom
falls back to resync unless `--confirm-reinstall` is explicitly confirmed):

```bash
git -C <source> pull --ff-only
# Loom:        <this-repo>/.loom/scripts/resync-installed.sh --source <source> [--output <dir> [--base <ref>]]
#              (use the appendix's same command array for preview and apply)
# Repo Skills: <source>/scripts/repo/resync-installed.sh --source <source> --target <this-repo> --dry-run
#              <source>/scripts/repo/resync-installed.sh --source <source> --target <this-repo>
#              (the SOURCE's script, not the installed copy: an older installed
#              resync cannot add files a newer release introduces, e.g. the
#              skills/repo/references/*.md appendices the commands point at)
# Anvil:       <source>/scripts/install-anvil.sh <this-repo>
# kicad-tools: <source>/scripts/install-kct.sh <this-repo>
# squad:       <source>/scripts/release-install.sh
#              bash <SQUAD_HOME>/current/install.sh [--no-codex] [--no-link] <this-repo>
#              (squad ships no C7 resync-installed.sh)
# Unknown:     <tool-root>/scripts/resync-installed.sh (C7), else source installer
```

- **Resync cwd invariant:** `<this-repo>/.../resync-installed.sh` resolves target
  from cwd, not a positional arg — run from the selected landing checkout,
  not the source clone. For Loom, prefer `--output <dir>` mid-sweep / on branches.
  Choose the landing branch before previewing a staged update (step 5); use
  the exact source selected in step 1 and the same output and base for apply.
- **squad release-install:** run `scripts/release-install.sh` in the squad
  source clone first, then the installer from `<SQUAD_HOME>/current`. If it
  exits `1` with `differs from its installed copy`, report as a
  **legacy (pre-receipt) install needing manual adoption** (point at
  `2AMLogic/squad`) — do not force or retry.
- **Flag repo-local modifications before applying:** run the selected updater's
  preview as shown in `update-tools-reference.md`. For Repo Skills and Loom,
  exit 0 means in sync and 2 means drift. On any other status, report the
  error and stop. For each `would sync` (Repo Skills) or `would update` (Loom)
  path, run `git -C <source> diff --name-only <installed-commit>..origin/HEAD -- <source-path>`.
  If upstream left it unchanged, show its installed path and local diff before
  offering **apply and re-patch**, **skip this tool**, or **abort**. For a
  re-patch, save the edits before resync. After updating, re-read metadata and
  summarize `git status --short` in the checkout the updater wrote (`OUTPUT`
  for staged Loom updates).

### 5. Land the update (default)

Unless `--no-commit` (`--stage-only`) was passed, land each tool's bump as its
own commit.

**Staged Loom (`--output`)**: choose the landing checkout before preview
(path 3 for protected default or `--branch`). Follow the appendix's staged
landing recipe in place of steps 1–3: review and stage the updater's listed
paths in `OUTPUT`, re-patch there, then commit with the Loom subject. Land by
fast-forward or cherry-pick before removing `OUTPUT`. With `--no-commit`,
leave `OUTPUT` for review. The usual explicit push confirmation applies.

For updates written directly to the selected checkout:

1. **Isolate the installer's footprint** using literal scratch paths (never
   `$(mktemp)` variables — destructive-write guards deny variable redirect
   targets):

   ```bash
   git -C <this-repo> status --porcelain | sed 's/^...//' | sort > /tmp/update-tools-pre.txt
   # ... run tool's installer/updater (step 4) ...
   git -C <this-repo> status --porcelain | sed 's/^...//' | sort > /tmp/update-tools-post.txt
   comm -13 /tmp/update-tools-pre.txt /tmp/update-tools-post.txt > /tmp/update-tools-changed.txt
   ```

   Stage only `$(cat /tmp/update-tools-changed.txt)` (never `git add -A`). Empty
   means no-op ("already current").

2. **Cross-check net line delta before committing:**

   ```bash
   git -C <this-repo> diff --stat --cached -- $(cat /tmp/update-tools-changed.txt)
   git -C <this-repo> diff --numstat --cached -- $(cat /tmp/update-tools-changed.txt) \
     | awk '{printf "%+d\t%s\n", $(1) - $(2), $(3)}' | sort -n
   ```

   Call out any flagged local modification with a negative delta and re-apply
   (or stop) before committing.

3. **Detect default-branch protection and commit + land:** use the tool's
   required commit subject — **Loom** MUST use
   `chore(loom): resync installed Loom to v<new>` (even on commit drift, so its
   local-divergence guard `RESYNC_COMMIT_SUBJECT_RE` recognizes it); **Repo
   Skills, Anvil, kicad-tools** use `chore(tooling): update <tool> <old>→<new>`
   (or `0.9.0 (abc1234→def5678)` on commit drift).
   Initialize `MSG` once per tool using the recipe in
   `update-tools-reference.md` before choosing a landing path. Stop on a
   failed commit and leave its changes available for diagnosis before
   reporting a landing or offering a PR.

   Check `default_branch_requires_pr()` (fail-closed on GitHub API errors,
   fail-open on Gitea / no `gh`, overridden by `--branch`; full detector in
   `update-tools-reference.md`):
   - **Unprotected default branch (`$CUR = $DEFAULT`)**: commit on short-lived
     `tooling/update-<tool>-<new>`, fast-forward merge into `$DEFAULT`, delete
     temp branch.
   - **Already on feature branch (`$CUR != $DEFAULT`)**: commit on `$CUR` and
     report.
   - **Protected default branch (`$CUR = $DEFAULT`, or `--branch`)**: create a
     worktree off `origin/$DEFAULT` (`worktree.sh` if `ISSUE_NUMBER` is set,
     otherwise `git worktree add -b tooling/update-<tool>-<new>`), re-run step 4
     inside `$WT`, commit there, and offer explicit confirmation to push
     `$(git -C "$WT" symbolic-ref --short HEAD)` and open a PR (narrow Safety
     Rule 5 carve-out — never push `$DEFAULT`).

4. **Report** the commit SHA, flagged-set outcome, landing shape +
   `$PROTECTION_SOURCE`, and push reminder (or PR URL if opened).

## Safety Rules

1. **Never update without confirmation** — show installed → latest per tool
   first (including commit-drift ranges and any `LOCAL MODIFICATIONS` that
   resync would overwrite). **Never pass `install-anvil.sh --force` on your own
   initiative**; show the `diff -ru` preview and let the operator decide.
2. **Always use the tool's own installer or update mechanism** — prefer C7
   `resync-installed.sh` for content drift; use installer re-runs for
   `layout_version` bumps (safe/idempotent for Repo Skills, Anvil, kicad-tools;
   only Loom's `--confirm-reinstall` is destructive). Never hand-copy files.
3. **Never resolve source-repo git problems silently** (diverged clone, dirty
   tree) — report and skip.
4. **Land the update, don't just stage it** — commit per-tool with Loom's
   `chore(loom): resync installed Loom to v<new>` or generic `chore(tooling):
   update <tool> <old>→<new>`, staging only installer-changed paths. `--no-commit`
   / `--stage-only` leaves changes uncommitted.
5. **Never push** — except the explicit, operator-confirmed carve-out when
   `<this-repo>`'s default branch is PR-protected (or `--branch` is set): push
   only the `tooling/update-<tool>-<new>` (or `feature/tooling/...`) branch to
   open a PR, never `$DEFAULT`.
