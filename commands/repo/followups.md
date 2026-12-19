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
`.claude/skills/repo/references/followups-reference.md`
or `.agents/skills/repo/references/followups-reference.md`.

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

Every candidate has to land in *some* repo. Build the routing table by reusing
`/repo:update-tools`' discovery — do **not** hardcode a repo list.

- **This repo** (`origin`): follow-ups about the Repo Skills commands
  themselves, or whatever code/docs live in the current repo. Derive its slug
  with `git config --get remote.origin.url`.
- **Upstream tool repos**: discover installed tools exactly as
  `/repo:update-tools` step 1 does — sweep for `install-metadata.json`, resolve
  each tool's local source clone **sidecar-first** in the order that is
  normative in the [tool-package installer contract][contract] (requirement
  **C6**), and derive the GitHub slug from that clone's `origin` remote.
  When Loom's local lookup yields no clone, use the canonical GitHub slug
  verified from `loom_source_remote` in `/repo:update-tools` step 1.
  Repo Skills' own root resolves by a self-target short-circuit and is never UNKNOWN.

  Match `.claude/skills/<tool>/install-metadata.json` and
  `.agents/skills/<tool>/install-metadata.json` by tool. Use the Claude copy
  first when both exist. The Agents C5 mirror intentionally omits the local
  sidecar. For `.claude/skills/repo/install-metadata.json` or
  `.agents/skills/repo/install-metadata.json`, derive the `owner/repo` slug
  from the installed Repo Skills `SKILL.md`. For `.claude/skills/squad/install-metadata.json`
  or `.agents/skills/squad/install-metadata.json`, apply the squad release
  rule in the routing guide when the install has no usable git remote,
  including a recognized mirror receipt with a repository URL and no sidecar.

  [contract]: https://github.com/2AMLogic/repo/blob/main/INSTALLER-CONTRACT.md
- **Unresolvable targets** are marked **UNKNOWN** and surfaced for the user to
  name a slug, per the safety rules; a candidate that doesn't clearly belong to
  any discovered repo is surfaced for a target decision — never dropped, never
  guessed.

**Read before running this step:** `.claude/skills/repo/references/followups-routing.md` (or `.agents/skills/repo/references/followups-routing.md`) — the discovery commands, the
self-target short-circuit, the per-tool exceptions (kicad-tools, squad, Loom)
and the C6 signature check.

Honor scope flags: `--here` keeps only this-repo targets; `--repo <tool>`
restricts to a single discovered tool.

### 3. Dedup against existing open issues

Before proposing to file, check each target repo for issues that already cover
the candidate so nothing is re-filed. Query the **REST search** endpoint, not
`gh issue list --search`:

```bash
gh api "search/issues?q=repo:<slug>+state:open+<key+terms>&per_page=30" \
  --jq '.items[] | "#\(.number) [\(if .pull_request then "PR" else "issue" end)] \(.title) \(.html_url)"'
```

**A dedup query MUST carry the match type** (`PR` or `issue`), not only the
URL — the `--jq` above does; a hand-rolled query that prints only `#number
title` is not a valid dedup query for this step (repo#515). Pull requests are
deliberately in scope: an open PR covering a candidate is a stronger dedup
signal than an open issue. Never narrow the search with `+is:issue`.

**Read before running this step:** `.claude/skills/repo/references/followups-dedup.md` (or `.agents/skills/repo/references/followups-dedup.md`) — why PRs are in scope, why REST search
rather than `gh issue list --search`, the forge type check, and why an
implementing PR is never a duplicate.

Terms go into `q` as `+`-joined tokens; URL-encode anything that isn't
alphanumeric, and quote the whole URL so the shell leaves it alone.

Classify each candidate against its target repo's open issues **and pull
requests** (the search returns both, per the note above). **Every
classification names the match type** — there is no type-less near-match:

- **New** — no match; propose to file. Reported as `NEW`.
- **Near-match on an issue** — a similar *issue* exists; **flag it for the
  user** with the existing issue's number and URL and let them choose: file
  anyway, skip, or comment on the existing one. Reported as
  `near #N (issue)`. Never silently file over it or silently drop it.
- **Near-match on a pull request** — the match is a PR, so the work is already
  **in flight**. Reported as `in flight: #N (PR)` — never as a "duplicate",
  and never with the word *duplicate* attached to a PR number at all. A PR
  match argues *more* strongly for skip-or-comment than an issue match does.
  Commenting works either way (`POST /issues/<n>/comments` accepts a PR
  number), but on a PR the comment lands in that PR's conversation rather than
  on a standalone issue, so confirm that's what the user wants.

**Verify the type before you write a number into a row** whenever it reaches
this step from anywhere but the search output above:

```bash
gh api "repos/<slug>/issues/<n>" --jq '.pull_request != null'   # true => it is a PR
```

`gh issue view <n>` is **not** a type check. A PR that implements an issue is
`in flight`, never a duplicate of it.

### 3b. Scrub cross-repo candidates before they are proposed

Candidates are mined from a **private working session**; every target that is
not this repo is someone else's repo, usually a **public** one. Filing is the
point of no return — an issue body is only `removable-by-deletion` and a PR
comment is `permanent` (per [[scrub]]) — so the scrub happens here, at authoring
time, before the set is proposed in step 4.

**Scope: every candidate whose target repo is not this repo.** That is each
upstream target from step 2, plus any UNKNOWN once the user names a slug for
it. `--here` keeps only this-repo targets and therefore **skips this step
entirely** — filing into the repo the session is already working in crosses no
boundary. A `--repo <tool>` run is still cross-repo and is in scope.

Resolve each distinct target's visibility once, and carry it into step 4's
`Vis` column:

```bash
gh repo view <slug> --json visibility --jq '.visibility | ascii_downcase'
```

Read every candidate's title and body against [[scrub]]'s **Detection classes**
table (do not restate it here) plus three session-specific classes — consumer
identity, environment fingerprint, session identifiers — and **rewrite** a
finding before the draft is shown. The bar follows the target's visibility:
**public** is the full bar, **private** a lower one, and **unknown** is treated
as **public** (fail closed). A candidate that cannot be written without a
sensitive value is **not quietly dropped and not filed as drafted** — carry it
into step 4 marked `HOLD — needs redaction` and let the user decide.

**Read before running this step:** `.claude/skills/repo/references/followups-scrub.md` (or `.agents/skills/repo/references/followups-scrub.md`) — the session-specific class table, the
bar by visibility, the preferred cite-don't-quote style, and the rationale.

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

**Read before running this step:** `.claude/skills/repo/references/followups-source-confidentiality.md` (or `.agents/skills/repo/references/followups-source-confidentiality.md`) — the phrase list, the `.repo/scrub.toml`
opt-ins and why the keyword scan never sets block mode.

### 4. Report the proposed set and confirm

Present the full proposal and get explicit approval before touching any repo.

**Source-repo gate (from step 3c).** If `source-looks-confidential` is set,
print a distinct, louder `⚠️  SOURCE REPO LOOKS CONFIDENTIAL` warning immediately
above the table whenever at least one row's `Vis` is `public` or `unknown` —
advisory only: filing is not blocked. If `source-block-mode` is set, replace it
with a `🔒 SOURCE FIREWALL ACTIVE` hold instead: every `public`/`unknown` row is
marked `HOLD — source firewall` and is **not** filed by approving the set — a
plain "yes" to the table is not an override; filing a held row needs a separate,
explicit per-run override naming that row. A row targeting this repo, or whose
`Vis` is `private`, is never held. `--dry-run` still stops before any filing,
block mode included. With no signal, or every row `private`, show the table
alone.

**Read before presenting the table:** `.claude/skills/repo/references/followups-confirmation.md` (or `.agents/skills/repo/references/followups-confirmation.md`) — the exact warning and hold
templates, the example tables (the `Vis` and `Dedup` columns, with the Hold
column in block mode) and the advisory-vs-block rationale.

For each proposed issue show the target repo, its visibility, title, a body
preview (context / repro / suggested acceptance criteria), and dedup status.
Then confirm which to file. **If `--dry-run` was passed, stop here — file
nothing.**

The `Vis` column is step 3b's resolved visibility — `public`, `private`, or
`unknown` — and it is what tells the user (and anyone reading the transcript
later) which scrub bar each row was held to. Show the **scrubbed** body in the
preview, note which rows were rewritten, and mark any `HOLD — needs redaction`
row so an unscrubbable candidate is decided on rather than skimmed past. A row
targeting this repo still shows its visibility but carries no scrub obligation
(step 3b skips it) — say so rather than leaving the cell blank.

The `Dedup` column carries step 3's classification: `NEW`, a match, or `ask`
for an unresolved target. **A match cell always states the type** — step 3
searches open issues *and* open pull requests on purpose, so the cell is
`near #N (issue)` or `in flight: #N (PR)` (rows 2 and 3 of the example table in
the confirmation guide), never a bare
`near #N` and never the word "duplicate" against a PR number. A PR match means
the work is already in flight, which usually changes the user's choice; a
type-less cell is what let a live run propose closing an approved PR as a
duplicate issue (repo#515).

**This table proposes filings, not actions on existing items.** A match row
records what exists and hands the decision to the user; it is never a
"close #N" / "relabel #N" instruction, and approving the table never authorizes
one. See safety rule 9.

### 5. File the approved issues

For each approved, non-UNKNOWN candidate, write the body to a scratch file and
POST it through REST. **Use a literal, spelled-out scratch path — never a
shell variable — as the `>` redirect target and the `--input` argument.**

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

**Read before running this step:** `.claude/skills/repo/references/followups-filing.md` (or `.agents/skills/repo/references/followups-filing.md`) — how to resolve `login` and `via`, the
marker's exact placement rules, and why the body goes through `jq --rawfile`
over REST rather than a heredoc.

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
