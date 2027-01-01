# Tool-Package Installer Contract

**Status:** normative, v1 · **Owner:** [Repo Skills](https://github.com/2AMLogic/repo) · **Applies to:** Loom, Anvil, Repo Skills, squad, kicad-tools, and any future tool package

A **tool package** is a repo that *copies* agent-facing surfaces — skills,
commands, agents, hooks, scripts — into a **consumer repo**. This document
specifies what such a package's installer MUST provide. It is the single
normative source for the rules that `/repo:update-tools` and `/repo:followups`
depend on; those commands link here rather than restating them.

Key words (**MUST**, **MUST NOT**, **SHOULD**, **MAY**) are used as in RFC 2119.

## Why a contract rather than a convention

These are **copy** installers: a fix merged to a tool's `main` does not reach
the repos that installed it. Something has to push those fixes across the
fleet, and that something can only be generic if every tool exposes the same
handful of entry points. Today it is not generic —
`2am/scripts/fleet-resync.sh` can drive **Loom** and nothing else, because C7
is the mechanism it calls and Loom was the only tool that shipped one. Every
other tool's update path was "re-run the installer by hand, per repo."

The metadata half is not cosmetic either. A *tracked* file that holds a
machine-local value is wrong on every machine except the one that wrote it, and
untracking it later is worse than leaving it: git represents "no longer
tracked" as a **deletion**, so the commit that fixes it deletes the working-tree
copy in every other checkout on pull (repo#96). C5 and C6 exist to keep that
value out of tracked history in the first place.

## Definitions

| Term | Meaning |
|---|---|
| **source repo** | The tool's own clone — where `install.sh` and the payload live. |
| **consumer repo** | The repo being installed into (the *target*). |
| **tool root** | The tool's directory inside the consumer repo: `.loom/` for Loom, `.anvil/` for Anvil, `.claude/skills/repo/` for Repo Skills. |
| **copied surface** | Any file the installer writes into the consumer repo from the source payload. |

## The requirements

### C1 — Entry point

The source repo **MUST** expose an executable `install.sh` at its root.

A three-line shim that delegates to `scripts/install-<tool>.sh` satisfies this:
the point is that a caller need not know the tool's internal layout to install
it. A driver that has to special-case each tool's installer path is not a
driver.

> Spot-check: `test -x <source>/install.sh`

### C2 — Target argument

The consumer repo **MUST** be a trailing **positional** argument, defaulting to
`.` when omitted.

Positional (not `--target=`) so that `install.sh <repo>` reads the same for
every tool, and defaulting to `.` so an operator standing in the consumer repo
can just run it.

> Spot-check: `<source>/install.sh --dry-run /tmp/scratch` names paths under
> `/tmp/scratch`, and `cd <consumer> && <source>/install.sh --dry-run` names
> paths under the consumer.

### C3 — Non-interactive mode

The installer **MUST** accept `-y` / `--yes` and complete without reading from
a TTY when given it.

Anything a driver runs headless — CI, a sweep, `fleet-resync.sh` — has no stdin
to answer a prompt with. An installer that blocks on a confirm in that context
does not fail: it hangs.

The installer **MUST NOT** treat `-y` as consent for anything *outside* the
consumer repo. Writes outside the target (a shell rc, a user-scope config)
**MUST** stay behind their own explicit opt-in flag and **MUST** be a strict
no-op under `-y` alone.

> Spot-check: `<source>/install.sh -y /tmp/scratch </dev/null` exits 0.

### C4 — Plan-only mode

The installer **MUST** accept `--dry-run`: print the planned writes, change
nothing anywhere on disk, and exit 0.

"Change nothing" is literal and includes the consumer's `.gitignore`,
`CLAUDE.md`, and `settings.json` — not just the payload. `--dry-run` is what
makes an update reviewable before it happens, and a dry run with side effects
is worse than none, because it is trusted.

The planned-writes list **SHOULD** be derived from the same constants the real
run uses, so the two cannot drift.

> Spot-check: fingerprint the target, run `--dry-run`, fingerprint again, and
> require the two to be identical.

### C5 — Tracked metadata

The installer **MUST** write `<tool-root>/install-metadata.json` containing at
least:

| Field | Type | Meaning |
|---|---|---|
| `version` | string | The source's `VERSION` at install time (see C8). |
| `commit` | string | The source's commit at install time. |
| `layout_version` | number | Bumped when the on-disk layout changes in a way a consumer must notice — a moved destination, a renamed or re-meaning'd field. Additive fields do **not** bump it. |

This file is **committed** to the consumer repo, and **MUST** be byte-identical
on every machine that installs the same version, commit, and options. It
therefore **MUST NOT** contain an absolute path, a hostname, a username, or a
timestamp — those go in the sidecar (C6).

Additional fields are permitted as long as they preserve that property (Repo
Skills also records `dev`, `filtered`, `guardHookInstalled`, the selected
`commands`, and — only when the operator opted out — `guardHook`).

**Recorded policy vs. recorded outcome.** A tracked field may record an
operator *policy* that later runs must honor, as distinct from the *outcome* of
one run. Repo Skills keeps the two apart for its destructive-command guard
(repo#557): `guardHookInstalled` is the outcome (`false` also means "deferred to
another tool's guard", re-evaluated on every install), while `"guardHook":
"disabled"` — written only by `install.sh --no-guard` — is the policy. A policy
field **MUST** be honored by every later installer run *and* by the C7 resync,
and **MUST** be preserved through every metadata rewrite (both the Claude and
Codex copies), so a plain reinstall or refresh never silently reverts it. An
outcome field alone **MUST NOT** be read as a policy. Re-enabling is an explicit
operator action: delete the `guardHook` line from
`.claude/skills/repo/install-metadata.json` and re-run `install.sh`.

> Spot-check: `jq -e '.version and .commit and .layout_version' <tool-root>/install-metadata.json`
> and `jq -e 'has("source") or has("installed_at") | not' <tool-root>/install-metadata.json`

### C6 — Machine-local sidecar

The absolute path of the source clone and the install timestamp **MUST** be
written to a **gitignored** sidecar, never to the tracked metadata. The
installer **MUST** ensure the sidecar is gitignored in the consumer repo (and
**SHOULD** stage `git rm --cached` for a sidecar it finds already tracked,
warning that committing that untracking will delete the file in other
checkouts — repo#96).

Consumers resolve the source clone in this order, treating every step's failure
as "source unknown" rather than an error:

1. **Sidecar first** — `<tool-root>/.install-local.json` (`source`,
   `installed_at`). Loom's equivalent is the plain-text
   `.loom/loom-source-path`. A sidecar is gitignored, so it exists only on the
   machine that ran the install; a fresh clone elsewhere legitimately has none.
2. **Legacy inline fallback** — pre-split installs embedded `source` /
   `installed_at` directly in `install-metadata.json`. Read them from there so
   existing installs keep their fast path.
   A consumer MAY also consult the primary checkout's sidecar when running
   from a linked worktree (the primary is found via
   `git rev-parse --git-common-dir`), after the legacy fallback and before
   giving up; a linked worktree never has its own gitignored sidecar.
3. **Unknown** — neither yields a usable path. Normal on a fresh clone; not a
   failure.

**The repo#96 signature.** Step 3 collapses two different situations. When
`install-metadata.json` exists (proof an install once ran *here*) but there is
no sidecar **and** no legacy inline fields, that is also exactly what a
previously-*tracked* sidecar leaves behind once it is untracked upstream and
this checkout pulls that commit. Report "source unknown" either way, but append
the distinct suggestion:

```
sidecar missing but install-metadata.json present — if this was previously
installed, re-run <tool>'s installer to regenerate the sidecar.
```

A genuinely fresh clone (no `install-metadata.json` at all) gets no such
suggestion — it was simply never installed here.

> Spot-check: `git -C <consumer> check-ignore -q <tool-root>/.install-local.json`

### C7 — Consumer-side resync

The installer **MUST** ship `<tool-root>/scripts/resync-installed.sh` into the
consumer repo. It refreshes the copied surfaces from the recorded source clone
and:

- **MUST** support `--dry-run` (report drift, write nothing) and `--quiet`
  (warnings, errors, and a one-line summary only);
- **MUST** be idempotent — a second run reports no writes;
- **MUST** report per-file outcomes (created / updated / unchanged / skipped);
- **MUST NOT** clobber a symlinked destination (a `--dev`-style live-edit install);
- **MUST** leave alone any file under the installed surfaces with no source
  counterpart, and **SHOULD** name what it left alone;
- **MUST** fail loudly, changing nothing, when the target has no install or the
  source clone cannot be resolved — never silently create a partial install;
- **MUST NOT** uninstall. Removing installed surfaces is the uninstaller's job
  and stays a separate, explicit action. **A refresh that can delete is not a
  refresh.**
- **MUST** honor and carry forward any recorded install *policy* (C5) — e.g.
  Repo Skills' `"guardHook": "disabled"`: the guard is neither refreshed nor
  re-added, and the field survives the metadata re-stamp. A resync whose source
  emitter cannot write the policy **MUST** leave the metadata as is rather than
  drop it.
- **SHOULD** restamp the tool's own version token wherever consumer-facing
  prose states it (a `CLAUDE.md`/`AGENTS.md` pointer block, a README badge
  written at install time, etc.), even though that file's *installer-managed
  boilerplate* otherwise belongs to the installer. This is a narrow,
  targeted field edit — not a license to rewrite the surrounding block — and
  it exists because C5/C6 already keep `install-metadata.json`'s version
  field current on every resync; a prose copy of the same number that resync
  does not also restamp silently drifts from it (repo#407). Both tools that
  currently implement C7 take this exception: Loom's
  `.loom/scripts/resync-installed.sh` restamps the `**Loom Version**` header
  in `.loom/CLAUDE.md` (loom#5559), and Repo Skills' restamps the `v<version>`
  token in the REPO-SKILLS marker block via `lib/claude-md-block.sh`
  (repo#407). A tool with no such prose pointer has nothing to restamp here.

Exit status **MUST** be: `0` in sync (or successfully applied), `2` from
`--dry-run` when drift was found, `1` on error. A driver can then branch on one
convention for every tool.

Writes **SHOULD** be atomic (stage beside the destination, `rename(2)` into
place). This is not fastidiousness: the resync script is itself one of the files
it refreshes, and an in-place rewrite of a running script makes `bash` resume
reading at a meaningless offset mid-run.

Reinstalling via `install.sh -y <consumer>` is **not** a substitute. It is a
full installer invocation driven from outside, it touches surfaces a refresh
must not (`CLAUDE.md`'s boilerplate prose beyond the version-token exception
above, `.gitignore`, `settings.json`), and on some tools it refuses to run
non-interactively over an existing install at all.

> Spot-check: `<tool-root>/scripts/resync-installed.sh --dry-run` exits 0 or 2
> and leaves the target's fingerprint unchanged.

### C8 — Honest source version

The source repo **MUST** carry a populated `VERSION` file at its root, and that
file **MUST** be the single source of truth for the tool's version.

No scraping a version out of prose (a heading, a changelog line, a README
badge), and no empty `VERSION` that a reader will mistake for authoritative. An
empty or scraped version is worse than none: the whole point of C5's `version`
field is that a consumer can compare it against the source and decide whether
it is stale.

> Spot-check: `test -s <source>/VERSION`

### C9 — Post-install gitignore sweep

After writing its payload, the installer **MUST** check every file it just
wrote against the consumer repo's `.gitignore` and **warn** — never fail —
about any that are hidden. The warning **MUST** name each ignored path and the
`.gitignore` rule that matches it (`git check-ignore -v`), so the operator can
find and fix the offending rule without guessing. The same sweep **SHOULD**
run again at the end of a C7 resync, since a consumer editing `.gitignore`
after install can introduce the condition without a fresh installer run.

This is a **warning**, not a failure: it MUST NOT abort or roll back an
otherwise-successful install, and it MUST NOT change the installer's exit
status. A consumer repo's pre-existing `.gitignore` can carry a broad,
unrelated rule (a heritage `*.css` glob, a catch-all `*.md`) that happens to
also match paths inside a tool's installed surface. Without this check the
installer succeeds, the files exist on disk, and they are silently
untracked — no error, no signal, nothing in `git status` unless the operator
already knows to look. That already happened in production: six
Anvil-installed CSS assets sat untracked for months in a consumer repo
because of one unrelated legacy `*.css` rule (repo#385), and because Anvil
had neither C4 (`--dry-run`) nor C7 (resync) implemented at the time, nothing
downstream could have caught it either.

The check MUST NOT warn about files the installer itself deliberately
gitignores (the C6 sidecar, for instance) — only about **payload** files a
consumer is expected to be able to track.

**Installed content vs. runtime output beneath the same root.** The sweep
walks payload *roots* (e.g. `.claude/skills/repo/`), not a literal list of
files this run wrote — a root can pre-date the run, and a root can also hold
files the installer never writes at all: output the *installed tooling itself*
produces later, at runtime (log files, caches, state a hook accumulates across
sessions). That output is not payload, even though it lives beneath a payload
root, and a consumer gitignoring it is correct, not a defect — runtime output
routinely carries machine-local detail (absolute filesystem paths, the
operator's account name) that must never be pushed to a shared remote. The
installer MUST distinguish the two by construction (a well-known subpath such
as a `logs/` directory, or an explicit runtime-path declaration) and exclude
runtime output from the sweep entirely, rather than warn and then rely on the
remedy text to hedge — a warning that fires on a deliberately-ignored runtime
path and tells the operator to "make it tracked" is actively harmful advice,
since following it commits exactly the machine-local detail the ignore rule
existed to keep out (repo#425).

> Spot-check: add a `.gitignore` rule in a scratch consumer repo that
> incidentally matches a file inside the installed surface, run the installer,
> and confirm it warns, names the exact path, and names the matching rule —
> while still exiting 0 and leaving every other file installed. Separately,
> place a file under the installed surface's runtime `logs/` directory,
> gitignore it, and confirm the sweep stays silent about it.

### C10 — Repo-owned pins

The consumer **MUST** be able to declare an installed path repo-owned, and
**every writer of the installed surface MUST honor that declaration** — the
installer, the C7 resync, and any clean sweep a *reinstall* performs. A pin
honored by one writer and not another is not a pin: the other one undoes it on
its next run, and the consumer cannot tell which writer did it.

An explicit **uninstall** is the one exception, and a narrow one: it is a
deliberate "take this tool out" instruction, and a pinned file is still a fork of
a tool file, so it goes with the rest. But the uninstaller **MUST NOT** remove a
pinned path silently — it **MUST** name every pin in its pre-removal preview,
above the confirmation, so the operator can copy the content out first.

The mechanism **MUST** be:

- **declarative and in-repo** — a plain-text list of paths committed to the
  consumer repo, not a flag passed at invocation time. The whole point is that
  the declaration survives being forgotten: whoever reinstalls next may be a
  different person, or an automated fleet driver, months later;
- **read from exactly one implementation** shared by every writer, for the
  reason C5/C6's single emitter exists — two readers of the same list eventually
  disagree, and the disagreement is invisible until it reaches a consumer;
- **reported, never silent** — each honored pin named in that run's per-file
  output, and each entry that matched **nothing** named as a dead pin. A pin
  that looks installed and does nothing is the failure mode, not a cosmetic
  gap: the consumer believes their file is protected and it is not;
- **non-fatal** — a typo in the list warns; it never aborts an install.

Scope: the **rendered payload copies**. Install bookkeeping (the C5 metadata,
the C6 sidecar) is deliberately NOT pinnable — freezing the version stamp every
"am I current?" check reads makes the repo lie about what it has installed,
which is the opposite of ownership. Files the installer only ever *merges into*
(`settings.json`, `.gitignore`) and marker-bounded blocks in consumer-owned
prose (`CLAUDE.md`) need no pin: everything outside the markers is already the
consumer's.

Why this is a requirement and not a nicety: without it, **the only edit to a
vendored file that survives a reinstall is no edit at all.** One consumer
(2AMLogic/2am, private) lost the same `/repo:scrub` customization four times
across a few months — 2am#463 wrote it, #593 found it gone, #594 re-added it,
the v0.10.0 → v0.11.12 upgrade removed it, #775/#776 re-added it with a
regression test, the v0.12.2 / v0.14.0 reinstalls removed it again, and #1596
finally moved the wiring out of the vendored file entirely because the vendored
file could not hold it (repo#511). The tell is a fix being re-applied because a
reinstall reverted it. A tool that offers no pin leaves its consumers with only
two options: re-apply forever, or fork the whole file out of the tool's reach.

A pin is a fork, so a tool **SHOULD** also offer extension points that make
pinning unnecessary for the common cases (a `.repo/`-style per-repo config a
command reads at runtime), and **SHOULD** say so where the pin is documented —
a pinned file stops receiving upstream fixes.

> Spot-check: in a scratch consumer repo, install, edit an installed payload
> file, list its path in the tool's pin list, then run **both** the installer
> again and the C7 resync. The file must be byte-identical afterwards, both runs
> must name it as pinned, and an entry naming a nonexistent path must produce a
> dead-pin warning without failing either run. Separately, run the uninstaller
> and confirm the pinned path is named before the confirmation prompt.

## Linked installs (optional mode)

**Status:** the requirements below are implemented by the reference
implementation — Repo Skills, [#880](https://github.com/2AMLogic/repo/issues/880),
whose `repo` column in the conformance table at the end of this document is
re-derived by test on every run. They remain draft for the other tools; the
per-tool tracking issues are listed at the end of this section. Requirements
here are numbered `L1`–`L8` so the `C` table above keeps meaning "what every copy
installer provides". A tool that offers a linked mode **MUST** meet all of
`L1`–`L8`; a tool **MAY** offer none.

### Why a second mode

Everything above assumes a **copy** installer, and C7 exists to push each
release into every consumer. That cost scales with *releases × consumers*, and
the diff size does not matter, because the cost is a reviewed PR per repo. One
fleet measured it over seven days (2026-11-24 to 2026-12-01): about one pull
request in twenty was a Loom resync carrying content already reviewed in Loom's
own repo, across at least 30 Loom releases, with roughly 870 vendored files per
consumer. A wrapper per shipped file does not fix it: a
release that adds, renames or removes one file still needs a PR per repo.

A linked install removes the per-release change from the consumer entirely.
The tool is installed **once per machine** under a fixed root, and the consumer
commits a **small, fixed set of directory symlinks** into it. A release then
changes one pointer on each machine and nothing in any repo.

Copy mode stays the default. It is the only mode that works with no host
install, which is what an outside user of a public tool has.

### Definitions

| Term | Meaning |
|---|---|
| **link root** | One absolute directory, identical on every machine that will open the consumer repo. Default `/opt/2amlogic`. |
| **version tree** | `<link-root>/<tool>/versions/<version>/`: one immutable install of one release. |
| **channel** | `<link-root>/<tool>/<channel>`: a symlink to one version tree. `stable` and `canary` are the two every tool provides. |
| **linked surface** | A directory in the consumer repo that is a committed symlink to `<link-root>/<tool>/<channel>/<subdir>`. |

### L1 — Host install

`install.sh --host` **MUST** install the payload into
`<link-root>/<tool>/versions/<version>/` and take no consumer argument. It
accepts `--root <dir>` (default `/opt/2amlogic`) and `--channel <name>`
(default: none, so installing a version does not by itself activate it).

- A version tree **MUST** be immutable once written. Re-running the same
  version over an existing tree **MUST** either verify it is byte-identical and
  report so, or refuse. It **MUST NOT** rewrite files in place: a session may
  be executing them.
- Before publishing a new tree, the installer **MUST** clear owner, group and
  other write bits on every file and directory, preserving execute bits. This
  prevents accidental edits. Earlier trees retain their installed modes.
  The installing user needs write access to `versions/` to install and prune
  releases and to its parent to move channels.
- The tree **MUST** carry `VERSION` and `layout_version` at its top level, and
  **MUST NOT** contain anything rendered for one consumer (L4).
- `--host` writes outside any consumer, so by C3 it is its own explicit flag
  and `-y` alone never implies it. It **MUST NOT** call `sudo`: creating the
  link root with the right owner is a one-time step for whoever administers
  the machine, and the installer reports the exact command when the root is
  missing or unwritable.
- `--dry-run` (C4) applies: print the tree and the pointer it would move,
  change nothing.

> Spot-check: `install.sh --host --root /tmp/lr` twice; the second run reports
> the tree unchanged, and `find /tmp/lr -newer <marker>` is empty.

### L2 — Channels

`install.sh --host --activate <version> --channel <name>` **MUST** repoint the
channel **atomically** (create the new symlink beside the old one and
`rename(2)` it into place; `ln -sfn` is not atomic). The same command is the
rollback: activating the previous version is one pointer move, with no change
in any repo.

- Activating a version with no tree **MUST** fail and change nothing.
- `install.sh --host --list` **MUST** print each installed version and which
  channels point at it.
- Removing old version trees is a separate explicit action
  (`--host --prune`), which **MUST** refuse to remove a tree any channel points
  at.

> Spot-check: activate A, then B, then A; `readlink <root>/<tool>/stable` names
> A's tree and no file under either tree changed.

### L3 — Consumer links

`install.sh --link[=<channel>] <consumer>` **MUST** write directory symlinks,
never per-file symlinks and never copies of the payload. The link targets are
absolute paths through the channel, for example
`.claude/commands/repo -> /opt/2amlogic/repo/stable/commands/repo`.

- The **set of links is part of the layout**. Adding, renaming or removing a
  shipped file **MUST NOT** change it. A release that needs a new link bumps
  `layout_version`, and that is the only kind of release a linked consumer has
  to take a PR for.
- A tool **SHOULD** need at most a handful of links. Where a harness finds a
  surface only at a fixed depth, that decides the shape (see "Verified so far"):
  Codex finds skills one level below a linked parent, so one link carries any
  number of them; Claude Code finds a skill only directly under
  `.claude/skills/`, so a tool gets one linked skill directory there and puts
  its per-command fan-out under `.claude/commands/<tool>/`, which is one link.
  A fan-out that cannot be put behind one link is declared in the layout and
  bumps `layout_version` when it changes.
- A link **MUST NOT** replace a directory that holds anything the tool did not
  ship. The installer refuses and names the files.
- `--link` **MUST** refuse when the consumer has pins (C10) and name them: a
  pin is a fork of a shipped file, and a linked directory has no place to hold
  one. The answer for a linked consumer is the tool's runtime extension points,
  which C10 already asks tools to provide.
- `--dev` and `--link` are different things and **MUST NOT** share a flag:
  `--dev` links one machine's source clone for live editing and is never
  committed; `--link` targets are the same on every machine and are committed.

> Spot-check: `install.sh --link <scratch>`; `git -C <scratch> ls-files -s`
> shows only mode `120000` entries for the payload, and the count equals the
> number the tool documents for its `layout_version`.

### L4 — Consumer-independent payload

Nothing under a version tree may depend on which consumer reads it.

- Install-time rendering (owner and repo names, paths) **MUST** move to
  runtime: the payload resolves the consumer from the working directory, from
  `git rev-parse --show-toplevel`, or from the harness (`CLAUDE_PROJECT_DIR`).
- Shipped scripts and hooks **MUST NOT** find the consumer from their own
  location. Under a link, `dirname "$0"`, `BASH_SOURCE`, `realpath`,
  `readlink -f`, `pwd -P`, `__file__` and `import.meta.url` all resolve into
  the link root. Their own location is the right way to find *sibling payload
  files*, and the wrong way to find the repo.
- The payload **MUST NOT** write beneath itself at runtime. Logs, caches and
  state go to a consumer-owned path or a per-user state directory. A session
  running as the installing owner can restore write permission, replace a
  version tree or repoint a channel. Preventing a session from changing the
  shared guard requires a payload owner that sessions do not run as and
  permissions that also keep sessions from writing the parent directories.

> Spot-check: install the same version into two scratch consumers with
> different remotes; one version tree serves both, and after a session in each
> `find <link-root> -newer <marker>` is empty.

### L5 — Tracked metadata in a linked consumer

The C5 file moves out of any linked directory to a repo-owned path, and
changes what it records:

| Field | Meaning |
|---|---|
| `mode` | `"linked"`. |
| `link_root` | The link root the links were written for. |
| `channel` | The channel the links name. |
| `layout_version` | As C5. |
| `min_version` | The oldest tool version this repo is known to work with. |

It **MUST NOT** record `version` or `commit`: the version in force is whatever
the channel points at on this machine, read from
`<link-root>/<tool>/<channel>/VERSION`. A linked consumer needs no C6 sidecar.

### L6 — Fail closed

A dangling link must never read as "the tool has nothing to say here".

- Every safety hook the tool wires into a merged file (`settings.json`, a
  Codex or OpenCode config, a git hook) **MUST** be wired so that a missing or
  unexecutable target **blocks** the action with a message naming the link
  root and the host-install command. A bare path is not enough: most harnesses
  treat "command not found" as a non-blocking hook error, which fails open.
- The wiring **MUST** be version-independent: it names the channel path and an
  event, not a shipped file that a release might rename.
- At session start the tool **MUST** compare the channel's `VERSION` with the
  consumer's `min_version` and stop with a clear message when the install is
  older.
- Surfaces with no safety role (a command, a skill, a document) may simply be
  absent when the link dangles.

> Spot-check: in a linked scratch consumer, point `--root` at an empty
> directory and attempt a guarded action; it is blocked, and the message names
> the root.

### L7 — Resync and uninstall in linked mode

- The C7 script, reached through the link, **MUST** exit `0` with "linked:
  nothing to refresh" when the consumer's `layout_version` matches the
  channel's, and exit `2` naming the difference when it does not. It writes
  nothing either way; re-linking is `install.sh --link`.
- The uninstaller removes the links and the tool's entries in merged files. It
  **MUST NOT** touch the link root.
- Switching a consumer between copy and linked mode is an installer run in the
  other mode, and **MUST** leave no mix of copied and linked payload behind.

### L8 — What stays in the consumer

Linked mode does not move everything, and a tool **MUST** document what is
left:

- **Merged files** (`settings.json`, `.gitignore`, marker blocks in
  `CLAUDE.md` / `AGENTS.md`) stay consumer-owned and are written at link time.
  Their content **MUST NOT** state the tool version, so they do not change per
  release.
- **CI workflows** cannot be symlinks. A tool that ships workflows offers them
  to linked consumers as short callers of a reusable workflow at a moving
  channel ref, so the caller does not change per release.
- **Consumer config and runtime output** stay in the consumer, outside every
  linked directory. A tool whose config, logs or state sit inside its tool
  root today moves them to a repo-owned path before that root can be a link.

### What a machine must provide

Linked mode moves a requirement from every repo to every machine, and it is
only worth having where that is cheaper:

- The link root exists at the same absolute path everywhere the repo is
  opened: developer machines, fleet hosts, and inside any container a session
  runs in (a read-only mount is enough).
- A hosted CI runner has no link root. The links dangle there, which is
  harmless unless a job walks them (`find -L`, an archive step, a linter that
  follows links). A job that needs the tool installs it first.
- A release that is bad reaches every linked repo on a machine at once. The
  `canary` channel and the one-pointer rollback are the mitigation, which is
  why L2 is a requirement and not a convenience.

### Verified so far

Checked 2026-12-01 in a scratch repo whose `.claude/commands/<tool>`,
`.claude/skills/<skill>`, `.agents/skills/<skill>` and a scripts directory were
committed symlinks through a channel pointer to a tree outside the repo:

| Harness | Result |
|---|---|
| Claude Code 2.1.333 | Slash command found and run through a linked `.claude/commands/<tool>`; a skill linked directly under `.claude/skills/` found; a script run and a document read through links. Skills one level below a linked parent were **not** found. |
| Codex CLI 0.172.0 | A skill linked directly under `.agents/skills/` and two skills one level below a single linked parent were all announced at session start; files read through the links under the read-only sandbox. |
| OpenCode | Not yet tested. |

Not yet tested: OpenCode discovery, and whether a Claude Code session in the
strictest permission mode prompts for a read that resolves outside the working
directory (the document read above ran with `defaultMode: auto`).

### Tracking

Implementation is tracked per tool: Repo Skills, the reference implementation,
[#880](https://github.com/2AMLogic/repo/issues/880); Loom
[2AMLogic/loom#16387](https://github.com/2AMLogic/loom/issues/16387); squad
[2AMLogic/squad#357](https://github.com/2AMLogic/squad/issues/357); Anvil
[2AMLogic/anvil#1559](https://github.com/2AMLogic/anvil/issues/1559).

## Conformance

`repo` is the only column below this repo can verify mechanically, and it does:
`commands/repo/tests/test-installer-contract.sh` re-derives every `repo` cell
from the working tree on each `pnpm test` run **and asserts it matches the cell
printed here**, so this column cannot go stale without turning the suite red.
The other three columns are point-in-time observations — each carries the
tool's tracking issue, and each requirement above carries a spot-check command
you can run against that tool's clone to re-derive its row in seconds.

Other tools' columns were re-observed 2026-11-14 (repo#804) from fresh clones
at loom `96f5053`, anvil `1403d9c` and squad `7031ae6`; squad's C4 cell was
re-confirmed 2026-11-19 (repo#804) at squad `4636e41`, which is where its
`after pnpm install + build` prerequisite was observed. The anvil and squad
columns re-derive every cell C1-C10, and loom's C1, C2, C4 and C8 keep that
2026-11-14 derivation. Loom's install-dependent cells — C3, C5-C7, C9 and
C10 — were observed 2026-12-06 (repo#816) at loom `a819d3f` (v0.20.96) on a
disposable Spot instance, the host a full loom install needs: `install.sh -y`
exits 0, but it also builds `loom-daemon`, installs user-level binaries under
`~/.local/bin` and re-wires `~/.claude/settings.json`, which is why C3 reads ❌
rather than ✅. C10 reads ❌ because `install.sh --quick --confirm-reinstall`
rewrites a pinned payload file with the upstream copy while the resync and the
uninstaller honor the same pin. C6 reads ❌ because loom's
sidecar holds only the absolute source path: C6 also requires the install
timestamp there, and loom writes its `install_date` to tracked metadata
instead. C7 reads ❌ because loom's non-dry resync exits 3 (a blocked local
fix) and 75 (a check that could not run), neither of which a driver using C7's
0/2/1 convention has a branch for; its dry runs returned only 0 and 2 and
preserved the target. C9 reads ❌ on the missing sweep for ignored payload
files: a `config.json`, a `*.md` and a `lib/` rule each hide installed files
without a word. Its runtime-log half was observed in a later run: the
installer's payload pass and the resync print nothing about an ignored
`.loom/logs/` file they keep. `install.sh --quick --confirm-reinstall` cannot
host that check, because the uninstall it chains removes `.loom/logs/` before
the installer runs.
Commands, exit statuses and decisive output for each cell are recorded on
repo#816. The `repo` column is verified on every test run.

| # | loom | anvil | repo | squad |
|---|---|---|---|---|
| C1 entry point | ✅ | ✅ `install.sh` → `scripts/install-anvil.sh` | ✅ | ✅ |
| C2 target arg | ❌ prompts when no target given | ❌ target required, no `.` default | ✅ | ✅ |
| C3 `-y` | ❌ exits 0, but `-y` alone also writes `~/.claude/settings.json` and `~/.local/bin` | ✅ | ✅ | ✅ |
| C4 `--dry-run` | ✅ | ✅ | ✅ | ✅ after pnpm install + build |
| C5 tracked metadata | ❌ `loom_version`/`loom_commit`, not `version`/`commit`; no `layout_version` | ❌ `anvil_version`, not `version` | ✅ | ✅ |
| C6 gitignored sidecar | ❌ `.loom/loom-source-path` holds the path only; no install timestamp (`install_date` goes to tracked metadata) | ✅ | ✅ | ✅ |
| C7 consumer resync | ❌ dry runs exit 0/2, but a real resync also exits 3 (blocked local fix) and 75 (check could not run), outside the 0/2/1 convention | ✅ | ✅ | ❌ none shipped |
| C8 honest `VERSION` | ✅ | ✅ | ✅ | ✅ |
| C9 gitignore sweep | ❌ no warning for ignored payload files; silent on an ignored runtime log | ❌ no warning | ✅ | ❌ no warning |
| C10 repo-owned pins | ❌ reinstall rewrites a pinned file; resync and uninstall honor it | ❌ | ✅ | ❌ |

Conformance work is tracked per tool: Loom
[2AMLogic/loom#16917](https://github.com/2AMLogic/loom/issues/16917) holds
reports for C3, C5, C9 and C10 (its triage limits the active decision to C10).
Loom's C6 and C7 gaps (the missing sidecar install timestamp; resync exits 3 and
75) are recorded observations with no loom tracker entry; their evidence is the
[batch record on repo#816](https://github.com/2AMLogic/repo/issues/816#issuecomment-7453979028).
Loom's C4 and C8 are tracked at
[rjwalters/loom#5517](https://github.com/rjwalters/loom/issues/5517) for C4 and
C8, Anvil
[rjwalters/anvil#894](https://github.com/rjwalters/anvil/issues/894), squad
[rjwalters/squad#4](https://github.com/rjwalters/squad/issues/4).

### Linked-mode conformance (L1–L8)

Same discipline as the table above, same column order (so `repo` is still the
fifth field): `commands/repo/tests/test-linked-install.sh` re-derives every
`repo` cell from the working tree on each `pnpm test` run — scratch link roots
and consumers, the behaviour behind each requirement — **and asserts it matches
the cell printed here**. The other columns stay empty until a tool claims the
mode; a tool adds its column by running the same suite's steps against its own
installer (the spot-checks under each requirement), never by editing a cell.

| # | loom | anvil | repo | squad |
|---|---|---|---|---|
| L1 host install | — | — | ✅ `install.sh --host`, immutable version tree | — |
| L2 channels | — | — | ✅ `--activate` (atomic), `--list`, `--prune` | — |
| L3 consumer links | — | — | ✅ `install.sh --link`, 3 directory symlinks (2 with `--no-codex`) | — |
| L4 consumer-independent payload | — | — | ✅ nothing rendered per consumer; runtime output goes to `.repo/logs/` | — |
| L5 linked metadata | — | — | ✅ `.repo/install-metadata.json` | — |
| L6 fail closed | — | — | ✅ `hooks/dispatch.sh`, exit 2 naming root and `--host` | — |
| L7 resync / uninstall / mode switch | — | — | ✅ `linked: nothing to refresh`; links removed as links | — |
| L8 what stays in the consumer | — | — | ✅ `settings.json`, `.gitignore`, version-less `CLAUDE.md` block, `.repo/` | — |

### Adding a tool to the table

1. Run each requirement's spot-check against that tool's clone and a scratch
   consumer repo.
2. Add a column with the result, and a row link to its tracking issue.
3. Do **not** add prose claims that no command can re-derive — a cell that
   cannot be re-checked in seconds is the failure mode this section exists to
   avoid.

## How Repo Skills implements this

| # | Where |
|---|---|
| C1 | [`install.sh`](install.sh) |
| C2 | `install.sh` — trailing positional, `TARGET="."` default |
| C3 | `install.sh -y`; `--shell-wrapper` is the separate opt-in for the one write outside the target |
| C4 | `install.sh --dry-run`, enumerated from the same constants the real run uses |
| C5 | `.claude/skills/repo/install-metadata.json`, emitted by [`lib/metadata.sh`](lib/metadata.sh). The Codex surface added by repo#285 carries a second copy at `.agents/skills/repo/install-metadata.json` from the same emitter, so each install destination is self-describing; both satisfy the "byte-identical on every machine" property, and the resync re-stamps both. The installer renders the document once per run and writes both copies from it, so they cannot record different installs, and a failed render stops the run before either is replaced (repo#1682) |
| C6 | `.claude/skills/repo/.install-local.json`, gitignored by `install.sh`, same emitter. Deliberately **not** duplicated for the Codex surface: the sidecar's only job is to point at the source clone, one pointer per install is enough, and a second gitignored-and-possibly-tracked file would double the repo#96 bookkeeping for no added information. The installer does gitignore `.agents/skills/repo/.install-local.json` (non-dev, Codex surface enabled and not foreign) so a leftover from a legacy `.agents/` mirror is never committable, and warns — never migrates or deletes — when it finds that mirror (repo#670). The installer stages the sidecar, like both tracked copies, beside its destination and renames it into place: a link found there is replaced by a regular file and never written through, so a sidecar linked to the tracked metadata cannot put the source path and timestamp into it (repo#1682) |
| C7 | [`scripts/repo/resync-installed.sh`](scripts/repo/resync-installed.sh) → installed to `.claude/skills/repo/scripts/` |
| C8 | [`VERSION`](VERSION) |
| C9 | [`lib/gitignore-check.sh`](lib/gitignore-check.sh)'s `warn_gitignored_payload`, called by both `install.sh` (generalizing the older single-path `dest_is_gitignored()` check) and `scripts/repo/resync-installed.sh` |
| C10 | `.claude/skills/repo/resync-ignore` in the consumer repo, read by [`lib/resync-ignore.sh`](lib/resync-ignore.sh) — the single implementation both `install.sh` (in `install_file()`, plus the Codex `SKILL.md` write) and `scripts/repo/resync-installed.sh` (in `sync_one()`) consult before writing a payload destination. The resync **refuses** to run when the target has pins but the source clone predates the lib, rather than degrading to overwriting them. Extension points that make a pin unnecessary: `/repo:scrub`'s `.repo/scrub.toml` + `.repo/scrub-local-checks.md`, `/repo:release`'s `.repo/` policy file |
| L1 | `install.sh --host [--root <dir>] [--channel <name>]` in [`install.sh`](install.sh) — stages `<root>/repo/versions/<VERSION>/` (`VERSION` + `layout_version` at the top, from `linked_payload_specs`) and renames it into place; an existing tree is compared byte-for-byte and reported unchanged or refused, never rewritten. The admin `mkdir`/`chown` command is printed, never run |
| L2 | `install.sh --host --activate <version> --channel <name>` (new symlink beside the old one, `os.replace`d — `ln -sfn` is not atomic and `mv -T` is GNU-only), `--host --list`, `--host --prune [--dry-run]` |
| L3 | `install.sh --link[=<channel>] [--root <dir>] [--no-codex] [--no-guard] [--dry-run] [-y] [consumer]` writes the directory symlinks in the layout below and refuses pins (from either pin-list file) and directories holding files this tool did not ship, naming them |
| L4 | The version tree is rendered once with no consumer identity and a template placeholder in any source file is refused outright; the hooks find the consumer from `CLAUDE_PROJECT_DIR` or the payload's cwd and write their logs to `<consumer>/.repo/logs/` (`.repo/config.json` is read first at every guard config site) |
| L5 | `.repo/install-metadata.json`, emitted by `metadata_linked_json` in [`lib/metadata.sh`](lib/metadata.sh): `mode`, `link_root`, `channel`, `layout_version` (`REPO_SKILLS_LINKED_LAYOUT_VERSION=1`), `min_version`, `guardHook: "disabled"` only on an opt-out, and `ownsSkillRegistration: true` when the installer added the discovery entry to `.agents/skills.json`. No `version`, no `commit`, no sidecar |
| L6 | [`hooks/repo/dispatch.sh`](hooks/repo/dispatch.sh) (shipped at `<version>/hooks/dispatch.sh`) and the fail-closed commands `install.sh --link` wires for `PreToolUse`/`Bash` and `SessionStart`/`startup`,`resume`: the dispatcher path is tested with `[ -x ]`, else a message naming the root and the `--host` command and `exit 2`. At `SessionStart` the dispatcher compares the channel's `VERSION` with the consumer's `min_version` and exits 2 when the channel is older |
| L7 | [`scripts/repo/resync-installed.sh`](scripts/repo/resync-installed.sh) exits before its copy-mode gate on `"mode": "linked"` (`0` / `2` / `1`, never writing) and skips a destination reached through a symlinked parent; [`uninstall.sh`](uninstall.sh) removes the links as links (`rm -f`), the linked metadata and the dispatcher entries, never the link root; a plain `install.sh` over a linked consumer, and `--link` over a copy install, each remove the other mode's payload and wiring first |
| L8 | `settings.json` (dispatcher entries), `.gitignore` (untouched — the links are meant to be committed; a hidden link is warned about, C9) and a `CLAUDE.md` REPO-SKILLS block that states no version. Consumer config and runtime output live in `.repo/`: `config.json`, `logs/`, `install-metadata.json`, `resync-ignore` |

The C5/C6 split has exactly one emitter (`lib/metadata.sh`) and the rendering
of copied surfaces exactly one implementation (`lib/render.sh`), shared by the
installer and the resync — because two writers of the same on-disk shape
eventually disagree, and the disagreement is invisible until it reaches a
consumer.

Behavioral coverage lives in
[`commands/repo/tests/test-resync-installed.sh`](commands/repo/tests/test-resync-installed.sh)
(C7's properties),
[`commands/repo/tests/test-resync-ignore.sh`](commands/repo/tests/test-resync-ignore.sh)
(C10's, including a positive control that the same edit is clobbered *without*
a pin) and
[`commands/repo/tests/test-installer-contract.sh`](commands/repo/tests/test-installer-contract.sh)
(the C1–C10 spot-checks and the conformance-table cross-check).
[`commands/repo/tests/test-linked-install.sh`](commands/repo/tests/test-linked-install.sh)
covers L1–L8 the same way and cross-checks the linked table. All four run
under `pnpm test`.

### Linked mode in Repo Skills

Two invocations, one per machine and one per consumer repo. Copy mode stays the
default and is unchanged by any of this.

```sh
install.sh --host --root /opt/2amlogic --channel stable   # once per machine
install.sh --link ~/projects/app                           # once per repo
```

**Version tree** — `<link-root>/repo/versions/<VERSION>/`, immutable, written
once per release and shared by every consumer on the machine:

```
VERSION  layout_version                 the release, and the link-set layout (L1)
commands/repo/<verb>.md                 every command (never commands/repo/tests/)
skills/repo/SKILL.md
skills/repo/references/*.md              shared guides named by commands and skills
skills/repo/hooks/{guard-destructive,session-start-handoff}.sh
skills/repo/scripts/{resync-installed,repo-scrub-forks}.sh, repo-org-policy.py, repo-optimize-ci.py
hooks/dispatch.sh                       the version-independent hook entry point (L6)
codex-skills/repo/SKILL.md              the Codex surface, pre-rendered once per version
codex-skills/repo-<verb>/SKILL.md
codex-skills/references/*.md             the same guides at the Codex reference path
```

`<link-root>/repo/<channel>` is a symlink to `versions/<VERSION>` (`stable` and
`canary` are the two to provide); `--activate` moves it atomically, and that is
the whole of a release or a rollback on a machine.

**Consumer links** — the committed set for `layout_version` 1, three directory
symlinks (two with `--no-codex`), all absolute through the channel:

| Consumer path | Points at | Why this shape |
|---|---|---|
| `.claude/commands/repo` | `<link-root>/repo/<channel>/commands/repo` | one link carries every `/repo:<verb>` |
| `.claude/skills/repo` | `<link-root>/repo/<channel>/skills/repo` | Claude Code finds a skill only directly under `.claude/skills/` |
| `.agents/skills/repo` | `<link-root>/repo/<channel>/codex-skills` | Codex announces skills one level below a linked parent, so one link carries `repo/` and every `repo-<verb>/`; each per-verb `SKILL.md` cites the sibling `../repo/SKILL.md`, which still resolves |

Adding, renaming or removing a shipped file never changes that set; only a
release that needs a new link bumps `layout_version`, and that is the only kind
of release a linked consumer has to take a PR for. `git ls-files -s` shows the
payload as mode `120000` entries and nothing else.

**What stays in the consumer** (L8): `.claude/settings.json` (the two
fail-closed dispatcher entries, written at link time, naming no version),
`.gitignore` (untouched), a `CLAUDE.md` REPO-SKILLS block that states no
version, and the repo-owned `.repo/`:

| `.repo/` path | Role |
|---|---|
| `install-metadata.json` | the L5 file (tracked; committed) |
| `linked-uninstall-preserved` | A linked uninstall writes this record only when real directories occupy paths that a later copy uninstall could delete. Uninstall removes the links, metadata and hooks while preserving those directories on every retry. Moving the directories aside and rerunning uninstall clears the record. A new copy installation restores the usual copy uninstall behavior. |
| `config.json` | the guard's toggles — read FIRST at every config site in both modes; a copy install's `.claude/skills/repo/config.json` moves here on `--link` |
| `logs/` | the hooks' runtime output in linked mode (self-ignoring); a copy install's `logs/` moves here on `--link` |
| `resync-ignore` | a second pin-list location, read alongside `.claude/skills/repo/resync-ignore` in both modes; `--link` refuses a consumer with a pin in either |

The answer to a customization a pin used to protect is a runtime extension point
(`.repo/config.json`, `.repo/scrub.toml`, `.repo/release-policy.md`), never an
edit inside a linked directory.

### User-level install (`--global`)

Repo Skills also offers the linked layout at user level: `install.sh --global`
points the current user's home directory at a channel with the same kind of
directory symlinks (`~/.claude/commands/repo`, `~/.claude/skills/repo`,
`~/.gemini/config/skills/repo`, and `~/.codex/skills/repo` or
`~/.agents/skills/repo` where those directories exist), registers the channel's
`codex-skills/` directory in Antigravity CLI's
`~/.gemini/config/skills.json`, and records what it wrote in a machine-local
receipt, `~/.config/repo-skills/global-install.json`. It is not a requirement
for other tools and adds no row to the tables above; the README section
"Global install" documents the flags.

- It writes outside every consumer, so by C3 it is its own explicit flag:
  `-y` alone never implies it. `--dry-run` (C4) writes nothing under `$HOME`.
- It takes no consumer argument and writes nothing into any repository. It
  wires no hook and no merged file: the guard, the handoff hook and
  `settings.json` stay per-repository.
- A path that holds anything the installer did not write is never replaced.
  The run names each such path and stops before writing anything — L3's rule,
  applied to a home directory.
- `uninstall.sh --global` removes only what the receipt records, plus a link of
  the exact shape the installer writes, and never touches the link root (L7).
- A user-level skill overrides a project skill of the same name in Claude
  Code, so a `--global` Claude link shadows a consumer's own repo-pinned or
  `--dev` skill there. `--no-claude` leaves the Claude links out where the
  consumer must win.
