# /repo:links — Reference Notes and Worked Examples

Detailed resolution walkthroughs and reporting rationale for [[links]]
(`commands/repo/links.md`).

## Two-base resolution rationale

A relative path can legitimately be written against either the file's own
directory or the repo root, and both conventions are in active use:

1. the directory of the file containing the link
2. the repo root

Silently assuming the file's own directory produced 28 wrong findings in a
single run against `.loom/CLAUDE.md`, whose links are root-relative and all
correct. The same root-relative convention applies to `AGENTS.md`, `GEMINI.md`,
and `.agents/rules/*.md`, which are loaded into an agent's context and read from
the repo root.

## Install-template trees: worked example and attribution rules

Worked example — the report that produced this rule (`repo#208`):

`defaults/.loom/CLAUDE.md` links to `.loom/docs/troubleshooting.md`. In place
that is `defaults/.loom/.loom/docs/troubleshooting.md`, which is missing; from
the repo root it is `.loom/docs/troubleshooting.md`, missing in a repo that has
not installed itself.

1. **Forward:** `defaults/.loom → ""`, so the file installs to `CLAUDE.md` at
   the destination root and the installed target is
   `.loom/docs/troubleshooting.md`.
2. **Reverse:** the longest matching destination is `.loom/docs → defaults/docs`,
   giving `defaults/docs/troubleshooting.md` — which exists.

Resolved via install mapping; not a finding. All 22 findings in that run were
this shape, and all 22 were wrong.

### Longest-prefix ordering: forward vs. reverse

Longest-first ordering in the reverse step is an **attribution** rule, not a
correctness one. Because the step resolves on *any* existing candidate, the
ordering cannot change a resolved-vs-`MISSING` verdict — an absent candidate is
skipped, not fatal. What it changes is *which* declared tree is named as the
source that satisfies the link: `""` is a path-prefix of *every* path, so
wherever `defaults/.loom/.loom/docs/…` does happen to exist, a shortest-first
search credits `defaults/.loom` for a target that `.loom/docs → defaults/docs`
actually installs. Longest `D'` is the most specific mapping and owns the
installed path.

The verdict-changing longest-prefix rule is the **forward** step's. There
exactly one `T` is chosen, and that choice fixes the installed path and
therefore `Q` itself: taking a shorter prefix where a longer declared tree also
contains `F` resolves the link against the wrong destination and can turn a
healthy link into a finding. An asymmetric mapping — where a tree installs
*above* one of its own siblings — is the normal case, not the corner case, so
nested declarations and multi-candidate reverse steps both see real traffic.

### Install mapping report example

```
### Install mappings (.repo/link-roots.json)
| Template tree | Installs to | Links resolved |
|---|---|---|
| defaults/.loom | <dest root> | 19 |
| defaults/docs | .loom/docs | 3 |
| defaults/.claude/commands/loom | .claude/commands/loom | 0  <- declared, never used |
```

Per-link disclosure names both the forward mapping and the reverse source:
**resolved via install mapping (`defaults/.loom` -> `<dest root>`, source
`defaults/docs/troubleshooting.md`)**. They are frequently different trees, and
a wrong mapping is easiest to spot in the pair.

### Fixing a link inside a template tree

Template files are this repo's source of truth, so unlike vendored dot-dir
files they are editable. Compute the fix against the installed layout, then
write it in **destination** coordinates — a fix written in source coordinates
resolves here and breaks in every repo the template installs into. When the
two coordinate systems disagree about what the fix is, report it instead of
editing.

## Sibling-repo relative links: rationale and worked example

In a multi-repo workspace where docs cite files in checked-out sibling repos
(e.g. `[session note](../../notes/sessions/2026-07-30.md)`), those citations are
the provenance trail behind a decision (`repo#268`).

`.repo/link-siblings.json` uses the same flat-map shape as `link-roots.json`,
mapping sibling names to workspace-relative locations (including nested sibling
locations like `"archive": "../notes/archive"` that the earlier
`{"parent": "..", "siblings": [names]}` shape could not express).

### Sibling-repo report example

```
| Line | Target | Status |
|------|--------|--------|
| 12 | ../../notes/sessions/2026-07-30.md | resolved via sibling repo `notes` |
| 45 | ../../notes/sessions/2026-06-01.md | MISSING (sibling `notes` present, file not found — renamed?) |
| 61 | ../../kicad-tools/docs/setup.md | sibling repo not present — unverifiable (declared, no checkout at `../kicad-tools`) |
```

### Worked example (repo#268)

A strategy doc at `workspace/repo-a/docs/strategy.md` links
`[session note](../../notes/sessions/2026-07-30.md)`. Normalized against the
file's own directory that is `workspace/notes/sessions/2026-07-30.md` —
outside `repo-a`'s root entirely, so base 1 does not apply (the candidate
escapes) and, absent a sibling declaration, the two-base rule alone reports it
`MISSING`. With `repo-a/.repo/link-siblings.json` declaring
`{"notes": "../notes"}`:

- If `workspace/notes/` is checked out and the session file exists, the link
  resolves via sibling repo `notes` — not a finding.
- If `workspace/notes/` is checked out but the file is gone (renamed, deleted),
  it's a genuine `MISSING` finding — the provenance trail really is broken.
- If `workspace/notes/` is not checked out on this machine at all, the link is
  `sibling repo not present — unverifiable` — not a false positive.

## Interaction and verify-after-write notes

Group findings by source file:

```
## CLAUDE.md — 2 broken links

| Line | Target | Status |
|------|--------|--------|
| 42 | docs/setup.md | MISSING (removed?) |
| 87 | legacy/MIGRATION.md | MISSING (renamed?) |

## packages/core/CLAUDE.md — 1 broken link
...
```

A high false-positive rate (`30 findings, 0 actionable — 2 were code spans, 28
resolve from the repo root`) is a defect in the checker: a check returning 100%
noise on a healthy repo teaches people to skim past its output.
