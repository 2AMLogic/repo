---
name: "links"
description: "Validate internal cross-references — markdown links, CLAUDE.md paths, skill graph edges"
domain: repo
type: command
user-invocable: true
disable-model-invocation: true
---

# /repo:links — Link Checker

Validate that internal cross-references across the repo actually resolve.
Catches broken links from reorganization, renames, and deletions.

This is the cross-reference layer of [[docs]]. Use it directly when that's all
you want to check; use [[docs]] for the full documentation sweep. Deep worked
examples live in `.claude/skills/repo/references/links-reference.md` (or
`.agents/skills/repo/references/links-reference.md`).

## Usage

```
/repo:links                    # Full repo — fix unambiguous links, report as you go
/repo:links CLAUDE.md          # Check one file
/repo:links .claude/           # Check skill/command files
/repo:links .agents/           # Check Antigravity/Codex skills, rules, hooks
/repo:links --ask              # Review findings and confirm before fixing
```

## What It Checks

### 1. Markdown Links
Scan all `.md` files for `[text](path)` links where `path` is a relative file
path (not a URL). Verify the target exists on disk.

**Strip code before scanning.** Remove fenced blocks and inline code spans from
the text first — a `[text](path)` inside backticks is a description of a link,
not a link:

```python
text = re.sub(r'```.*?```', '', text, flags=re.S)   # fenced blocks
text = re.sub(r'`[^`]*`', '', text)                  # inline spans
```

Without this the checker flags the sentences in this very file, and in
[[audit]], that explain what it looks for. Skip external URLs (`http://`,
`https://`), anchor-only links (`#section`), and external image URLs.

**Resolve against two bases, and only report a link that fails both.** A
relative path can legitimately point from:

1. the directory of the file containing the link
2. the repo root

**Both bases resolve only candidates that stay inside the repo toplevel.**
Normalize `dirname(F)/P` (base 1) and `P` (base 2) lexically — collapse `.`
and `..` without touching the filesystem, never `realpath`/`readlink -f` — and
check whether the normalized result still begins with `..`. Escaping candidates
skip bases 1 and 2 even if a file happens to exist there on disk and fall
through to the sibling-repo base below; resolving symlinks
(`realpath`/`readlink -f`) would deport an in-repo symlinked directory by
mistake.

Report the link only when missing under **both**. State which
base resolved it when the answer is not the file's own directory (silently
assuming in-place produced 28 wrong findings against `.loom/CLAUDE.md`, whose
links are root-relative).

**Install-template trees get a third base — their installed destination.**
This third base applies only when `.repo/link-roots.json` declares the mapping
(see **Install-template trees** below).

### 2. CLAUDE.md, AGENTS.md, GEMINI.md, and `.agents/rules/*.md` File References
Agent instruction files list key file paths (reference tables, "see X"
pointers). Verify every path mentioned resolves. This is **critical**
severity — these are the primary navigation paths for agents, and
the one most likely to be wrong if resolved only in place.

**A `CLAUDE.md` is loaded into an agent's context and its paths are read from the repo
root** — and the same root-relative convention applies to `AGENTS.md`,
`GEMINI.md`, and `.agents/rules/*.md` — not from wherever the file sits, so
root-relative is correct here, not a defect. Apply the same two-base check
(plus install-mapping base inside a declared template tree) to every
instruction file.

### 3. Skill/Command Cross-References & Hooks
- If the repo has `.claude/skills/` and `.claude/commands/`:
  - Every `[[wikilink]]` in a `SKILL.md` has a corresponding command `.md` file
    in the same domain
  - If `.claude/skill-graph.json` exists: every node references an existing
    file, and every edge connects two valid nodes
- If the repo has `.agents/skills/`:
  - Validate `SKILL.md` and `references/*.md` markdown links and cross-references
    (`[[wikilink]]`, `$repo-*`, `/repo-*`)
- If `.agents/hooks.json` exists:
  - Verify every referenced hook script / command path resolves on disk (critical
    if missing)

### 4. Nested Instruction File References
Subdirectory `CLAUDE.md`, `AGENTS.md`, and `GEMINI.md` files often list key
files relative to their own directory or the repo root. Verify those paths
resolve against that directory **and** the repo root (plus the install-mapping
base when inside a declared template tree).

### 5. Vendored and installer-managed files
A file under a tool's dot-directory (`.loom/CLAUDE.md`, `.loom/AGENTS.md`,
`.anvil/CLAUDE.md`, installer-generated `.agents/skills/{repo*,loom-*}/SKILL.md`
carrying a managed marker, and anything else written by an installer) is
**reported but never edited in place**, even when `--ask` is not in play. The
next install overwrites the edit, so report these in their own group,
name the upstream repo that owns the file, and say the fix belongs there.

## Install-template trees

A template tree is the original a repo *sends* (`defaults/`, skeletons), whose
links are addressed to the installed destination.

### The declaration

Read the mapping from `.repo/link-roots.json` (tree → destination prefix,
where `""` means the destination root):

```json
{
  "defaults/.loom": "",
  "defaults/docs": ".loom/docs",
  "defaults/.claude/commands/loom": ".claude/commands/loom"
}
```

**Absent the file — or given an empty object — nothing in this section runs and
resolution is exactly the two-base rule above.** No tree is ever treated as a
template by inference from its name (`defaults/`, `template/`, `skeleton/`).

### Resolution order

For target `P` in file `F`, try in order (bases 1–2 restricted to non-escaping
candidates):

1. **In place** — `dirname(F)/P`.
2. **Repo root** — `P`.
3. **Install mapping** — only when `F` sits under a declared template tree:
   - **Forward.** Pick the longest declared prefix `T` of `F` (destination `D`).
     The file's installed path is `D/relpath(F, T)`. Resolve `P` against that
     installed directory (and destination root) to get installed target `Q`.
   - **Reverse.** Map `Q` back to `T'/relpath(Q, D')` (or `T'` when `D' == Q`) —
     map it back to find what would be installed there —
     for each matching `D'`, **longest `D'` first**, plus literal `Q`. The link
     resolves if **any** candidate exists on disk; an absent candidate is
     skipped and the search continues.

In `repo#208`, `defaults/.loom/CLAUDE.md` → `.loom/docs/troubleshooting.md`
mapped forward (`defaults/.loom -> ""`) and reverse (`.loom/docs -> defaults/docs`)
to source `defaults/docs/troubleshooting.md`. All 22 findings in that run were
this shape. Longest-first reverse ordering is an **attribution** rule, not a
correctness one; the verdict-changing longest-prefix rule is the **forward** step's.
See `links-reference.md` for the full walkthrough.

### It adds a base; it never deletes a finding

A link missing under all three bases is still reported with every base named:
`| 88 | .loom/docs/gone.md | MISSING (in place, repo root, and via defaults/.loom -> <dest root>) |`.

### Report what the mapping did

Any run loading `.repo/link-roots.json` prints the mapping table
whether or not there were findings, flagging declared trees that are not
directories or that resolved **0** links across files containing relative links.
Per-link disclosure reads **resolved via install mapping (`defaults/.loom` ->
`<dest root>`, source `defaults/docs/troubleshooting.md`)**.
The mapping named is the **forward** one; the source is the reverse candidate.
Fixes inside a template tree are editable and must be written in **destination** coordinates.

## Sibling-repo relative links

A relative link that resolves **outside the repo root** can cite a sibling
checkout in a multi-repo workspace (see `links-reference.md` for the table and
full rationale).

### The declaration

Read `.repo/link-siblings.json` — a **different** file from `link-roots.json`,
using the same flat-map **shape** as `link-roots.json`:

```json
{
  "notes": "../notes",
  "kicad-tools": "../kicad-tools",
  "archive": "../notes/archive"
}
```

Nested locations like `"archive": "../notes/archive"` work directly (the old
`parent`/`siblings` shape could not express at all). **Absent the file — or
given an empty object — nothing in this section runs and
out-of-repo links are handled exactly as they are today.**
No sibling is ever inferred from a directory name or shape.

### Resolution order

Bases 1–2 (and base 3) resolve only candidates that stay inside the repo
toplevel; resolving symlinks (`realpath`/`readlink -f`) would deport an in-repo
symlinked directory by mistake. An escaping candidate (`..` after lexical
normalization) reaches this fourth base:

1. Recompute lexical `Q = norm(dirname(F)/P)`.
2. Match `Q` against normalized declared locations and
   pick the sibling whose location is the **longest** path-prefix of `Q` (so a
   target that actually belongs to a longer, absent nested sibling reports
   unverifiable rather than a false `MISSING`).
3. If the matched location directory exists on disk: exists →
   `resolved via sibling repo <name>`; missing → `MISSING (sibling <name> present, file not found)`.
4. If the matched location does not exist on disk: report
   `sibling repo not present — unverifiable` (distinct from `MISSING` — same
   different failure modes discipline as [[update-tools]] step 3; folding
   "sibling absent" into `MISSING` would create permanent false positives, and
   Never fold the third row into the first two).

### It adds a base; it never deletes a finding

A link missing under all bases is reported normally; an unused or unreferenced
declared sibling is reported as a question, not silently ignored.

### Worked example

`workspace/repo-a/docs/strategy.md` linking `../../notes/sessions/2026-07-30.md`
with `{"notes": "../notes"}`: present + file exists → `resolved via sibling repo`;
present + file gone → `MISSING (sibling `notes` present, file not found)`;
checkout absent → `sibling repo not present — unverifiable` — not a false positive.

## Interaction

Group findings by source file, fuzzy-matching unambiguous fixes (and proposing
under `--ask`).

### Precision is itself a finding

When a run produces many findings and few actionable ones (`30 findings,
0 actionable — 2 were code spans, 28 resolve from the repo root`), **say so on
its own line**. A noisy run teaches people to skim past its output.

### Verify after write

Immediately after applying each fix, and **before counting it as applied**,
re-read the changed region of the file and confirm your specific edit is
present. `git diff -- <path>` / `git status --porcelain -- <path>` is a cheap
first pass, but only proves the path differs from HEAD — it cannot distinguish
your edit from someone else's, so it must not be the sole check when the file
may carry other uncommitted changes.

This check is **unconditional** — detecting a daemon first would be racy, and in
a repo with no concurrent writer the check always finds the edit still applied.
If a fix is gone on re-check, report it on its own line as **reverted after
apply — needs re-run**. Do not silently re-apply it, and do not count it in the
fixed total.

### Loom-managed repo: land fixes where a sweep cannot take them

**The destination ladder lives in one place: [[docs]] → "Loom-managed repo: land
fixes where a sweep cannot take them".** Follow it exactly (including
`check-main-clean.sh --quarantine`, the `loom-quarantine` stash label, and the
`chore/repo-hygiene-<date>` worktree arm). **Decide the destination before
applying the first fix** and report it once, up front:

- Uncommitted warning (final arm):
  ```
  Loom-managed repo: uncommitted link fixes in the primary checkout can be quarantined by a sweep — commit or stash them now.
  ```
- Report format:
  ```
  Links: 2 fixed on feature/issue-448 (worktree .loom/worktrees/issue-448, a1b2c3d)
  Links: 2 fixed on chore/repo-hygiene-2026-09-30 (worktree .loom/worktrees/repo-hygiene-2026-09-30, a1b2c3d) — main protected; push + PR offered
  Links: 2 fixed, committed on main (a1b2c3d)
  Links: 2 fixed — uncommitted, at risk
  ```
