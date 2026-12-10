---
name: "followups"
description: "Capture follow-on work surfaced during this session and file it as issues — routed to this repo or the right upstream tool repo, always confirmed first"
domain: repo
type: command
user-invocable: true
---

# /repo:followups — File Session Follow-Ups

Mine the current working session for follow-on work surfaced but not done, then
file each as an issue in the right repo (this repo, or an upstream tool repo).
**Confirmation is the default and only mode; there is no `--ask` flag.**

Mining a private session and publishing into a public repo is a
visibility boundary crossing, so every cross-repo candidate is scrubbed at
authoring time against [[scrub]]'s detection classes before it is proposed — see step 3b.
Extended routing and REST notes live in
`.claude/skills/repo/references/followups-reference.md`.

## Usage

```
/repo:followups                 # Review this session, propose issues, confirm, then file
/repo:followups --dry-run       # Propose only — show what would be filed, file nothing
/repo:followups --repo loom     # Restrict to follow-ups targeting one tool repo
/repo:followups --here          # Only this repo; skip all upstream tool repos
```

## Steps

### 1. Mine the session for candidates

Collect concrete follow-on work actually surfaced in the session (never invent
tasks): **bugs found but not fixed**, **deferred TODOs**, **documentation
gaps**, and **upstream tool limitations** (Loom, Anvil, Repo Skills, squad,
kicad-tools). Capture title, session context/repro, and acceptance criteria.

### 2. Build the target-routing table

- **This repo** (`origin`): `git config --get remote.origin.url` → `owner/repo`.
- **Upstream tool repos**: sweep for metadata (same as `/repo:update-tools` step 1):

  ```bash
  find . -maxdepth 4 -name "install-metadata.json" \
    -not -path "*/node_modules/*" -not -path "*/.venv/*" 2>/dev/null
  ```

  **Deduplicate `.agents/skills/<tool>/` mirrors:** if both
  `.claude/skills/<tool>/install-metadata.json` and
  `.agents/skills/<tool>/install-metadata.json` exist for the same `<tool>`,
  treat `.claude/skills/<tool>/install-metadata.json` as primary. The
  `.agents/skills/<tool>/` copy is a C5 tracked mirror that intentionally
  carries no `.install-local.json` sidecar (do not emit a false `repo#96`
  `sidecar missing` warning on an `.agents/` mirror alone).

  - **Self-target short-circuit (Repo Skills):** when the metadata path is
    `.claude/skills/repo/install-metadata.json` or
    `.agents/skills/repo/install-metadata.json`, read the slug directly from
    `.claude/skills/repo/SKILL.md` or `.agents/skills/repo/SKILL.md` (fallback
    `github.com/2AMLogic/repo`) and skip the sidecar ladder — never surface
    Repo Skills as UNKNOWN:

    ```bash
    SKILL_MD=$(ls .claude/skills/repo/SKILL.md .agents/skills/repo/SKILL.md 2>/dev/null | head -1)
    SLUG=$([ -n "$SKILL_MD" ] && grep -oE 'github\.com/[^)/]+/[^)/]+' "$SKILL_MD" | head -1)
    echo "${SLUG:-github.com/2AMLogic/repo}"
    ```

  - **Other tools (contract [C6][contract]):** resolve `source` via
    **sidecar → legacy inline → unknown**, then derive the slug via
    `git -C <source> config --get remote.origin.url`. Read key variants
    (`version`/`loom_version`/`anvil_version`/`kct_version`).
    - **kicad-tools** (`.kct/install-metadata.json`): `source_mode: "path"` uses
      `source_ref` as `<source>`; `"git"` reads the slug straight off `source_ref`.
    - **squad** (`.claude/skills/squad/install-metadata.json` or
      `.agents/skills/squad/install-metadata.json`): when the sidecar `source`
      has no git remote and metadata names `package: @rjwalters/squad`, resolve
      from a recorded repo URL or the known-package map (`@rjwalters/squad` →
      `2AMLogic/squad`), stating it is inferred (never assume npm scope equals
      GitHub owner).
    - **Loom** (`.loom/`): sidecar is plain-text `.loom/loom-source-path`.
  - **Unresolvable targets:** mark **UNKNOWN** and surface to the user (never
    guess). If `install-metadata.json` (outside an `.agents/` C5 mirror) has no
    sidecar or legacy fields, append C6's repo#96 suggestion (`"sidecar missing
    but install-metadata.json present — …"`). See `followups-reference.md`.

[contract]: https://github.com/2AMLogic/repo/blob/main/INSTALLER-CONTRACT.md

Honor `--here` (this repo only) and `--repo <tool>` (one discovered tool).

### 3. Dedup against existing open issues

Query the **REST search** endpoint (never `gh issue list --search`):

```bash
gh api "search/issues?q=repo:<slug>+state:open+<key+terms>&per_page=30" \
  --jq '.items[] | "#\(.number) [\(if .pull_request then "PR" else "issue" end)] \(.title) \(.html_url)"'
```

**A dedup query MUST carry the match type, not only the URL.** The
`[\(if .pull_request then "PR" else "issue" end)]` expression (testing
`pull_request`, present only on pull requests) is load-bearing; if you write
your own `--jq`, it **must** emit the type as well as `html_url` — printing only
`#number title` is not a valid dedup query for this step (a live run closed an
approved PR as a "duplicate" issue in repo#515).

**Pull requests are deliberately in scope.** `search/issues` returns issues and
PRs; do not narrow with `+is:issue` — an open PR covering a candidate is a
**stronger** dedup signal than an open issue. Every classification names the
match type — there is no type-less near-match:

- **New** — no match: `NEW`.
- **Near-match on an issue** — flag with number and URL (`near #N (issue)`);
  user chooses file anyway, skip, or comment.
- **Near-match on a pull request** — work is **in flight**: `in flight: #N (PR)`,
  never as a "duplicate", and never with the word *duplicate* attached to a PR
  number at all.

**Verify the type before you write a number into a row.** For any number from
outside the query above, check:

```bash
gh api "repos/<slug>/issues/<n>" --jq '.pull_request != null'   # true => it is a PR
```

`gh issue view <n>` is **not** a type check, and `gh issue close` / `gh issue
comment` both act on a PR number without warning (`Closed issue …`, repo#515).
**An implementation is not a duplicate.** If one item lists the other in
`closingIssuesReferences`, report it as `in flight`, never as a duplicate of the
thing it implements.

### 3b. Scrub cross-repo candidates before they are proposed

Filing is the point of no return: per [[scrub]], an issue body is only
`removable-by-deletion` (`userContentEdits`) and a PR comment is `permanent`. In
a live run (2026-08-11) un-scrubbed drafts leaked consumer slugs and counts, so
scrub here before step 4.

**Scope: every candidate whose target repo is not this repo.** `--here`
**skips this step entirely** (crosses no boundary); `--repo <tool>` is still cross-repo and is in scope;
any UNKNOWN target enters scope once the user names a slug for it. Resolve each
distinct target's visibility once:

```bash
gh repo view <slug> --json visibility --jq '.visibility | ascii_downcase'
```

**Reuse [[scrub]]'s detection classes — do not restate them here** (two copies drift).
Check every draft against [[scrub]]'s **Detection classes** table —
credentials, cloud resource IDs, identity, affiliated entities (reading
`.repo/scrub.toml`), network topology — and rewrite findings before step 4.
Also scrub three session-specific draft classes:

| Session-specific class | Examples | Rewrite as |
|---|---|---|
| Consumer identity | org/repo slug and aliases, branch/worktree names, machine paths (`/Users/<name>/…`, `/home/<name>/…`), hostnames, account names | `"a consumer repo"`; repo-relative path |
| Environment fingerprint | fleet/pool/agent counts, token-pool size, per-session operational counts, host-identifying timings | drop, or go qualitative |
| Session identifiers | session/run/sweep IDs, agent/terminal names, transcript paths, private-repo issue/PR numbers | drop |

**Bar by target visibility:** **public** (full bar — world-readable and permanent),
**private** (lower bar, not an exemption — credentials and third-party identity
never travel), **unknown** (treated as **public** — Fail closed).

**Preferred citation style for a public target: point at the value, never quote
it** (same posture [[scrub]] takes). Cite `path:line` the receiving
maintainer can open; for a consumer-only file, name its **role**:

```
Prefer:  the fallback path is hardcoded at scripts/spawn.sh:212 rather than read from config
Avoid:   the fallback path is hardcoded as "/Users/<name>/work/<org>-infra/bin/spawn"
```

Mark any candidate that cannot be drafted without a sensitive value `HOLD —
needs redaction` for step 4.

### 3c. Detect source-repo confidentiality

Check whether the *source* repo declared itself off-limits for outward writes.
**Runs once per session, not once per candidate.** Read this repo's root
`CLAUDE.md`, `AGENTS.md`, and `GEMINI.md` (whichever exist) and scan
case-insensitively for: `"confidential"`, `"do not disclose"`, `"private"`
(disclosure sense), `"before a provisional is filed"`, `"pre-disclosure"`.

Also honor a structured opt-in in `.repo/scrub.toml`: `source_confidential =
true` skips the keyword scan and sets `source-looks-confidential = true`.
`.repo/scrub.toml` also accepts the string `source_confidential = "block"`
(distinct from the boolean `true`), setting `source-block-mode = true`. The
keyword scan above never sets block mode on its own; only an explicit
`.repo/scrub.toml` opt-in can select block mode.

**When in doubt, warn** — any keyword match sets `source-looks-confidential =
true`. Only a **missing** `CLAUDE.md` (along with missing `AGENTS.md` and
`GEMINI.md`) produces no signal and does not warn.

### 4. Report the proposed set and confirm

If step 3c set `source-looks-confidential = true` and any row's `Vis` is
`public` or `unknown`, print this advisory warning above the table (additive to the `Vis` column, not
a replacement — **purely advisory** in the default case and boolean `true` case:
it never blocks filing and never auto-redacts):

```
⚠️  SOURCE REPO LOOKS CONFIDENTIAL — filing to a PUBLIC repo below. This
    repo's instruction file carries a confidentiality/pre-disclosure signal
    (step 3c); the body of any row marked `public` will be publicly visible
    once filed. Advisory only — review before approving, filing is not blocked.

FOLLOW-UPS FROM THIS SESSION
============================
| # | Target repo        | Vis     | Title                              | Dedup                    |
|---|--------------------|---------|------------------------------------|--------------------------|
| 1 | 2AMLogic/repo      | public  | orphans check misses nested dirs   | NEW                      |
| 2 | 2AMLogic/loom      | public  | worktree.sh fails on detached HEAD | near #217 (issue)        |
| 3 | 2AMLogic/repo      | public  | followups dedup also matches PRs   | in flight: #99 (PR)      |
| 4 | 2AMLogic/anvil     | public  | (docs gap) …                       | NEW                      |
| 5 | UNKNOWN            | unknown | kicad-tools DRC false positive     | ask — no slug            |
```

If step 3c set `source-block-mode = true` (`source_confidential = "block"`),
replace that warning with a hold instead: every `public`/`unknown` row gets
`HOLD — source firewall` (the convention step 3b
already uses for `HOLD — needs redaction`), and that row is **not** filed by
the ordinary confirmation — filing it requires a
separate, explicit per-run override naming the row(s); a plain `"yes"` to the
table is not an override. A row targeting this repo or with `Vis` `private` is never held.

Show scrubbed body previews, dedup status, and `Vis` (The `Vis` column is step 3b's resolved visibility,
and step 3c reuses 3b's already-resolved `Vis`).
**A match cell always states the type** (`near #N (issue)` or `in flight: #N
(PR)`, never a bare `near #N`, which led a live run to propose closing an
approved PR as a duplicate issue in repo#515). This table proposes filings, not
actions on existing items. **If `--dry-run` was passed, stop here — file
nothing.**

### 5. File the approved issues

Write each body to a literal scratch path (**Use a literal, spelled-out scratch path — never a
shell variable** as `>` target or `--input`) and POST over REST:

```bash
# 1. Write the issue body to a literal scratch path (not a heredoc):
#      ## Context
#      <where this came up in the session / repro>
#      ## Suggested acceptance criteria
#      - [ ] …
#      <!-- loom:requested-by login=<login> via=<session|agent> -->

# 2. Verify exactly one effective marker outside fences before building payload:
awk '/^[[:space:]]*(```|~~~)/ { f = !f; next } !f && /^[[:space:]]*<!-- loom:requested-by login=[^ ]+ via=(session|agent) -->[[:space:]]*$/ { n++ } END { exit (n == 1 ? 0 : 1) }' /tmp/followup-body.md

# 3. Build payload and POST over REST:
jq -n --arg t "<title>" --rawfile b /tmp/followup-body.md \
  '{title: $t, body: $b, labels: []}' > /tmp/followup-payload.json

gh api --method POST "repos/<slug>/issues" --input /tmp/followup-payload.json --jq '.html_url'
```

**Attribute the requester.** Every newly filed issue body MUST end with exactly
one requested-by marker, written into the scratch body before the payload is
built, for this-repo and upstream targets alike:

`<!-- loom:requested-by login=<login> via=<session|agent> -->`

Resolve once per run from invocation context (repo#556):

- **Operator session** — a human operator ran `/repo:followups` in this
  session: `login=<operator GitHub login> via=session`.
- **Agent-originated** — an autonomous agent ran it (a Loom role such as
  builder, doctor, or champion): `login=<initiating role> via=agent`, even when
  the agent and the operator share the same token.

**The token's authenticated login alone does not establish the requester.**
You must never infer a human requester from a shared agent token, and never mark agent
work `via=session`. If a human login is unknown, ask for it before filing (do
not invent one); if an agent run cannot name its role, leave candidates
unfiled. Attribution never bypasses step 4. The marker is appended after step
3b's scrub; Show it in step 4's body preview. **Only the real marker counts:**
a marker inside a fenced example does not attribute anything, and any existing
marker outside a fence is stripped before appending. Comments carry no marker.

Print the resulting issue URLs. For user-approved comments on matches, use REST with
literal paths and **Re-check the type immediately before posting**:

```bash
gh api "repos/<slug>/issues/<n>" --jq '.pull_request != null'   # true => it is a PR
jq -n --rawfile b /tmp/followup-body.md '{body: $b}' > /tmp/followup-payload.json
gh api --method POST "repos/<slug>/issues/<n>/comments" --input /tmp/followup-payload.json --jq '.html_url'
```

**Those two POSTs are the only writes this command makes.** It never closes,
edits, relabels, reopens, or assigns an existing item, and there is no flag,
mode, or approval phrasing that unlocks one — approving the table never
authorizes one (`closing that issue is the user's call, made outside this
command`, and `gh issue close` has no place in this command at any step). Leave
UNKNOWN/skipped items listed; never apply `loom:*` labels.

## Safety Rules

1. **Never file without confirmation** — present the full proposed set (target
   repo, title, body preview, dedup status) and file only what's approved.
2. **Dedup before filing** — check open issues **and pull requests** in each
   target repo; show matches, typed, and let the user decide file / skip /
   comment-on-existing.
3. **Never guess a target repo** — unresolved targets are reported as UNKNOWN.
4. **`--dry-run` files nothing** — pure proposal mode for review.
5. **Reach the forge over REST** — dedup via `gh api search/issues`, file via
   `gh api --method POST repos/<slug>/issues --input <payload>` with `--rawfile`.
6. **Scrub before proposing, not before filing** — cross-repo candidates are
   scrubbed in step 3b (`removable-by-deletion` / `permanent`; unknown fails
   closed to public); the operator is a backstop, never the mechanism.
7. **Warn, never block, on a confidential source filing to a public target** —
   step 3c checks this repo's root `CLAUDE.md` / `AGENTS.md` / `GEMINI.md` (and
   `.repo/scrub.toml`); advisory only in the default/boolean cases.
8. **Hold, don't warn, when the source repo opts into block mode** —
   `.repo/scrub.toml` `source_confidential = "block"` holds `public`/`unknown`
   rows as `HOLD — source firewall` and
   requires an explicit per-run operator override naming that row.
9. **Never act on an existing issue or pull request** — files or reports only;
   never closes/edits/relabels; `gh issue close` has no place here.
10. **Classify every match by type, and verify the type before using a
    number** — typed query `[PR]`/`[issue]`, `near #N (issue)` / `in flight: #N
    (PR)`, verify via `--jq '.pull_request != null'`, `closingIssuesReferences`
    is implementation, not duplicate.
11. **Attribute every filed issue to its requester** —
    `<!-- loom:requested-by login=<login> via=<session|agent> -->` outside fences.
