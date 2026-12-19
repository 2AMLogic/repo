# `/repo:followups` Reference — Target routing (step 2)

Read this before running step 2 of `commands/repo/followups.md`.

Every candidate has to land in *some* repo. Build the routing table by reusing
`/repo:update-tools`' discovery — do **not** hardcode a repo list.

- **This repo** (`origin`): follow-ups about the Repo Skills commands
  themselves, or whatever code/docs live in the current repo.

  ```bash
  git config --get remote.origin.url    # → derive this repo's owner/repo slug
  ```

- **Upstream tool repos**: discover installed tools exactly as
  `/repo:update-tools` step 1 does — sweep for their metadata files, then
  resolve each tool's local source clone **sidecar-first**. Use its `origin`
  when available and apply the tool-specific rules below.

  ```bash
  # a. Find installed-tool metadata (same sweep /repo:update-tools step 1 uses)
  find . -maxdepth 4 -name "install-metadata.json" \
    -not -path "*/node_modules/*" -not -path "*/.venv/*" 2>/dev/null
  ```

  A fixed list of known paths structurally cannot find a family member added
  after this doc was last updated (repo#165) — sweep for the file itself
  instead. `-maxdepth 4` reaches every known tool root (`.loom/`, `.anvil/`,
  `.kct/` at depth 2, and the two-levels-deeper `.claude/skills/*/` at depth 4).

  Group matching `.claude/skills/<tool>/install-metadata.json` and
  `.agents/skills/<tool>/install-metadata.json` paths before looking for a
  sidecar. Prefer the Claude copy. The Agents C5 mirror omits the C6
  sidecar by design.

  **Self-target short-circuit.** For `.claude/skills/repo/install-metadata.json`
  or `.agents/skills/repo/install-metadata.json`, use the repo URL written
  into the installed skill. This rule is independent of a local clone and
  deliberately uses the installed URL even in a fork.

  ```bash
  skill_md=.claude/skills/repo/SKILL.md
  [[ -r "$skill_md" ]] || skill_md=.agents/skills/repo/SKILL.md
  repo_url=$(grep -oE 'https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' "$skill_md" 2>/dev/null | head -n 1 || true)
  slug=${repo_url#https://github.com/}
  slug=${slug%.git}
  echo "${slug:-2AMLogic/repo}"
  ```

  Resolve every **other** discovered tool root's `source` clone path with the
  **sidecar → legacy inline → unknown** order that is normative in the
  [tool-package installer contract][contract] (requirement **C6**, which also
  covers the repo#96 signature below). Each step failing is "source unknown",
  not an error. Do not re-derive the order from what a given tool happens to
  do — read C6.

  [contract]: https://github.com/2AMLogic/repo/blob/main/INSTALLER-CONTRACT.md

  **kicad-tools does not conform to C6.** `.kct/install-metadata.json` carries
  `kct_version` / `kct_commit` and no sidecar — it always records `source_mode`
  (`"path"` or `"git"`) and `source_ref` inline instead. When `source_mode` is
  `"path"`, `source_ref` **is** the local clone path — read its `origin`
  remote directly, skipping the sidecar ladder above. When `source_mode` is
  `"git"` (kicad-tools' default), there is no local clone at all — this
  degrades to "source unknown" exactly like a fresh clone, not an error, and
  the slug can be read straight off `source_ref` (a `<git-url>@<tag-or-rev>`
  string) without a `git -C <source> config` lookup.

  **squad release-path rule.** The sidecar may point to a release install
  with no git remote, or be absent on an Agents C5 mirror. When no usable
  local remote exists, use the selected receipt (Claude first) if it names
  `package: @rjwalters/squad`. Parse its recorded `repository` GitHub URL into
  `owner/repo` even when the source path is unknown. If the URL is absent
  and the resolved source is a release directory with no git remote, infer
  the slug from the known-package map (`@rjwalters/squad` → `2AMLogic/squad`)
  and state that it is inferred. Never assume the npm scope equals the
  GitHub owner. An unrecognized package, invalid URL, or missing URL
  without a release directory leaves the target UNKNOWN. Commit drift
  remains unknown without a clone. Full detail: `/repo:update-tools` step 1.

  For the recorded-URL path, after local remote lookup fails:

  ```bash
  squad_metadata=.claude/skills/squad/install-metadata.json
  [[ -f "$squad_metadata" ]] || squad_metadata=.agents/skills/squad/install-metadata.json
  squad_slug=UNKNOWN
  if [[ "$(jq -r '.package // empty' "$squad_metadata" 2>/dev/null)" == @rjwalters/squad ]]; then
    squad_url=$(jq -r '.repository // empty | strings' "$squad_metadata")
    if [[ "$squad_url" =~ ^(https://github\.com/|git@github\.com:)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/?$ ]]; then
      squad_slug=${BASH_REMATCH[2]%.git}
    fi
  fi
  echo "$squad_slug"
  ```

  If this returns UNKNOWN, apply the known-package map only under the
  release-directory and absent-URL conditions above.

  **Loom.** Follow `/repo:update-tools` step 1. Check the plain-text
  `.loom/loom-source-path`, the legacy inline source, then the primary
  checkout's sidecar in a linked worktree. If none supplies a usable clone,
  use the tracked `.loom/install-metadata.json` field `loom_source_remote`.
  Apply step 1's GitHub URL and `gh api repos/<owner>/<repo> --jq .full_name`
  checks and route to the returned canonical slug. A missing or unverifiable
  target stays UNKNOWN.

  For a resolved local clone, read its origin and verify the slug as in
  `/repo:update-tools` step 2:

  ```bash
  git -C <source> config --get remote.origin.url   # → owner/repo for gh --repo
  ```

  Read the tool's own field names from tracked `install-metadata.json`
  (`version`, `loom_version`, `anvil_version`, `kct_version`, etc.), as in
  `/repo:update-tools`.

- **Unresolvable targets.** If neither local discovery nor the applicable
  tool-specific rule resolves the target, mark that follow-up **UNKNOWN**
  and surface it for the user to name a slug, per the safety rules.
  Likewise, if a candidate doesn't clearly belong to any discovered repo,
  surface it for a target decision rather than dropping it or guessing. Repo
  Skills itself never reaches this branch — the self-target short-circuit above
  always resolves it before the ladder runs, so it is never surfaced to the
  operator as UNKNOWN.

  **Signature check** (contract **C6**, "the repo#96 signature"): when
  `install-metadata.json` exists but neither a sidecar nor legacy inline fields
  do (except on the Agents C5 mirror), that is also what a previously
  *tracked* sidecar leaves behind once it is untracked upstream. Keep any
  target resolved above and append C6's distinct suggestion (`"sidecar missing but
  install-metadata.json present — …"`) rather than treating it identically to a
  fresh clone, which gets no such suggestion. This is the same handling
  `/repo:update-tools` step 1 applies, and both follow C6 rather than each other.
