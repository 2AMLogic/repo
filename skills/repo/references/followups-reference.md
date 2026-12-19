# /repo:followups — Reference Notes

Extended routing, dedup, scrubbing, and REST-filing rationale for
[[followups]] (`commands/repo/followups.md`).

## Target-routing edge cases (Step 2)

### Self-target short-circuit (Repo Skills)

Repo Skills already writes its own repo slug into every copy of itself it
installs (`https://github.com/2AMLogic/repo` in `.claude/skills/repo/SKILL.md`,
`.agents/skills/repo/SKILL.md`, and the `CLAUDE.md` / `AGENTS.md` install
block). When the swept metadata path is `.claude/skills/repo/install-metadata.json`
or `.agents/skills/repo/install-metadata.json`, resolve its target from that
literal directly and skip the sidecar → legacy → unknown ladder — there is no
source clone to look for, and this target is never surfaced as UNKNOWN.

This is intentionally **not fork-aware** — a fork of Repo Skills that renames
itself without also editing its own copy of `SKILL.md` still resolves to
`2AMLogic/repo`, matching the literal `install.sh` writes into every
consumer's `CLAUDE.md` / `AGENTS.md`.

### Mirror deduplication (`.claude/skills/<tool>/` vs `.agents/skills/<tool>/`)

Dual-surface installers write C5 `install-metadata.json` under both
`.claude/skills/<tool>/install-metadata.json` and
`.agents/skills/<tool>/install-metadata.json` (and Antigravity/Codex-only
installs write only `.agents/skills/<tool>/install-metadata.json`). When both
exist for the same `<tool>`, deduplicate by `<tool>` and evaluate
`.claude/skills/<tool>/install-metadata.json` as primary. The
`.agents/skills/<tool>/` copy is a C5 tracked mirror that intentionally carries
no C6 `.install-local.json` sidecar, so never fire a false `repo#96`
`"sidecar missing"` warning on the `.agents/` mirror alone.

### Tool-specific metadata shapes

- **kicad-tools** (`.kct/install-metadata.json`): does not conform to C6.
  Carries `kct_version` / `kct_commit`, `source_mode` (`"path"` or `"git"`), and
  `source_ref` inline without a sidecar. When `source_mode` is `"path"`,
  `source_ref` is the local clone path; when `"git"` (the default), there is no
  local clone at all — degrade to "source unknown" like a fresh clone (not an
  error) and read the slug straight off `source_ref` (`<git-url>@<tag-or-rev>`).
- **squad** (`.claude/skills/squad/` or `.agents/skills/squad/`): conforms to
  C5/C6, but its sidecar `source` points to `<SQUAD_HOME>/current` (a release
  install with no `.git` / `origin`). When `git -C <source> config --get
  remote.origin.url` yields nothing and `install-metadata.json` names
  `package: @rjwalters/squad`, resolve the slug from a recorded repository URL
  if present, else from the known-package map (`@rjwalters/squad` →
  `2AMLogic/squad`), noting that it is inferred (never assume the npm scope
  equals the GitHub owner). Full detail: `/repo:update-tools` step 1.
- **Loom** (`.loom/`): conforms to C6's ladder, but its sidecar is the
  plain-text `.loom/loom-source-path` (a single path, not JSON) — check that
  file instead of `.install-local.json`. When no usable source clone is found,
  use the verified `loom_source_remote` in `.loom/install-metadata.json` per
  `/repo:update-tools` step 1.
- **Key name variants**: `install-metadata.json` key names vary (`version` vs
  `loom_version` / `anvil_version` / `kct_version`). Neither tracked metadata
  nor the sidecar stores an `owner/repo` slug directly for Loom/Anvil. Derive it
  from `<source>`'s `origin` remote, or Loom's verified metadata remote when
  local lookup fails.
- **repo#96 signature**: when `install-metadata.json` exists without a sidecar
  or legacy inline fields (and is not an `.agents/skills/<tool>/` C5 mirror),
  keep any target resolved by the rules above and append C6's distinct `"sidecar missing but
  install-metadata.json present — …"` suggestion rather than treating it like a
  fresh clone.

## Dedup rate-limit and payload notes (Step 3)

`gh issue list --search` goes through GitHub's GraphQL API, whose rate-limit
bucket is separate from REST's and is routinely exhausted on a busy multi-agent
host while `core` sits nearly unused. `search/*` is a third bucket (30
requests/minute authenticated), so deduping over REST costs nothing from the
`core` pool step 5 needs to file. Check live budgets with
`gh api rate_limit --jq .resources` if either step starts failing.

Terms go into `q` as `+`-joined tokens; URL-encode anything that isn't
alphanumeric and quote the whole URL so the shell leaves it alone.

Search result items already carry `number`, `title`, and `html_url` — plus a
`pull_request` object present only on pull requests — so the REST search query
replaces `--json number,title,url` without a second-pass mapping (while
deliberately keeping PRs in scope).

## REST filing rationale (Step 5)

Two reasons `jq --rawfile` + `gh api --method POST` is used instead of
`gh issue create --body "$(cat <<'EOF' … EOF)"`:

1. **Rate-limit pool.** `gh issue create` and `gh issue comment` are
   GraphQL-backed; `POST repos/<slug>/issues` and
   `POST repos/<slug>/issues/<n>/comments` are REST (`core` pool). GraphQL
   exhausts first on a busy agent host, and filing runs *after* the user has
   already approved the set.
2. **The body never re-enters the shell.** A heredoc body is still shell input:
   `>=`, backticks, or `$(…)` get tokenized by the shell and by command-matching
   guards, which can deny the call outright. `jq --rawfile` reads the file as
   one raw string and JSON-escapes it, so markdown checkboxes, headings, and
   code fences survive verbatim.

The payload's `labels` array is left `[]` (applied atomically at creation if a
variant ever needed labels, avoiding a create-then-label round trip; filed
issues are triaged like any other afterward).

## Source-firewall block mode output shape (Step 3c / Step 4)

When `.repo/scrub.toml` sets `source_confidential = "block"` (`source-block-mode = true`), replace the advisory warning above the proposal table with the explicit hold banner and `Hold` column:

```
🔒 SOURCE FIREWALL ACTIVE — this repo's .repo/scrub.toml sets
    source_confidential = "block". Every row below marked HOLD — source
    firewall is held by default; approving the set below does NOT file
    it. To file a held row anyway, say so explicitly for that row number
    after this warning — a plain "yes" to the table is not an override.

FOLLOW-UPS FROM THIS SESSION
============================
| # | Target repo        | Vis     | Title                              | Dedup                   | Hold                    |
|---|--------------------|---------|------------------------------------|-------------------------|-------------------------|
| 1 | 2AMLogic/repo      | public  | orphans check misses nested dirs   | NEW                     | HOLD — source firewall  |
| 2 | 2AMLogic/repo      | private | internal note about this repo      | NEW                     | —                       |
```
