# Repo

**General-purpose repository skills for Claude Code and OpenAI Codex CLI.**

Repo is a collection of skills for keeping any git repository healthy and productive — auditing hygiene, tidying clutter, and preparing releases. Skills install into a target repository (the consumer repo) and are invoked from Claude Code as `/repo:<command>`, or from Codex CLI as the `repo` skill (see [Codex packaging](#codex-packaging-agentsskillsrepo)).

### The 2AM Logic Rig

Five composable tools for agent-driven software and hardware engineering — **[2amlogic.com/rig](https://2amlogic.com/rig)**. All five install side by side in the same repository.

| Tool | Role |
| :--- | :--- |
| **[`loom`](https://github.com/2AMLogic/loom)** | Forge loop — Rust-daemon worktree isolation, 4-lane label state machine, and adversarial PR review |
| **[`anvil`](https://github.com/2AMLogic/anvil)** | Artifact convergence — filesystem-versioned multi-critic drafting and audit across 24 document skills |
| **[`squad`](https://github.com/2AMLogic/squad)** | Cross-harness room — zero-daemon SQLite WAL chat, shared goals, and evidence-gated Science Cards |
| **[`loom-guard`](https://github.com/2AMLogic/loom-guard)** | Shell referee — stateless Rust `PreToolUse` destructive-command guard (`brush-parser` AST, 58 rules) |
| **[`repo`](https://github.com/2AMLogic/repo)** *(this repo)* | Repository hygiene — audit, public-surface scrub, CI optimization, and release skills |

## Skills

| Command | What it does |
|---|---|
| `/repo:help` | Explain the installed `/repo:*` commands — what each does, where to start |
| `/repo:all` | The whole hygiene pass in order — audit, scrub, docs, tidy, update-tools, reset — safe fixes by default, destructive steps gated |
| `/repo:audit` | Full health sweep — runs every check below, produces one summary report |
| `/repo:scrub` | Public-surface scrub — scan code, history, issues, PRs (and forks) for sensitive identifiers, and report which findings can actually be removed. Report-only |
| `/repo:reset` | Back to baseline — review stale worktrees/branches/stashes, sync with remote, return to main |
| `/repo:handoff` | Roll the session safely — file follow-ups, reset, check for a CLI update, write a handoff note the next session reads first |
| `/repo:tidy` | Tidy up — build artifacts, caches, temp files, empty dirs |
| `/repo:release` | Cut a release — pre-flight checks, semver decision, CHANGELOG, version bump, tag, GitHub Release. Supports per-project release policy via named phase-boundary seams in `.repo/release-policy.md` |
| `/repo:browser` | Check the environment's browser-automation stack (Browser Use CLI, official agent skill, auth, cloud credits) and offer confirm-gated installs; report-first, provisions only |
| `/repo:sudo` | Opt-in passwordless-sudo setup for a dev machine — install a `visudo`-validated `/etc/sudoers.d` drop-in (blanket `ALL` or a scoped command list) so an agent over SSH isn't blocked on password prompts; always confirmed, validated with rollback on failure |
| `/repo:host-optimize` | Prepare a Mac (or Linux box) for heavy Loom/agent build use — audit Gatekeeper churn, backup-agent interference, build-tree bloat; apply safe fixes, gate consequential ones |
| `/repo:update-tools` | Check installed tool packages (Loom, Anvil, …) against their sources and offer updates |
| `/repo:deps` | Third-party dependency currency — reconcile organization policy, Dependabot-first setup with cooldown (Renovate opt-in), and bot PRs; report-only under `--check` |
| `/repo:optimize-ci` | Audit GitHub Actions for wasted CI minutes — change-relevance path filtering (required-check safe), cache keys, superseded runs; ranked by measured savings, report-only unless `--apply` |
| `/repo:org-policy` | Preview or deploy canonical 2AMLogic/repo preferences to the client's GitHub owner/.github repository through a policy PR |
| `/repo:decide` | Put operator decisions to the operator as ranked options — best to worst, each with why — so they can answer with a number |
| `/repo:followups` | Capture follow-on work from this session and file it as issues — here or in upstream tool repos, always confirmed first |
| `/repo:branches` | Branch & worktree hygiene — merged PRs, orphaned worktree branches, stale worktrees |
| `/repo:gitignore` | Gitignore audit — over-ignored files, under-ignored build artifacts, stale rules |
| `/repo:docs` | Documentation health — content accuracy, README structure, and cross-references (canonical docs command) |
| `/repo:links` | Validate internal cross-references — markdown links, CLAUDE.md paths, skill graphs |
| `/repo:orphans` | Find unreferenced files — dead scripts, stale data, outputs without sources |
| `/repo:readme` | Check README accuracy against actual directory contents |

Organization preferences are maintained in [`policies/`](policies/README.md) in
2AMLogic/repo. From any client, `/repo:org-policy --install` previews and opens
a PR installing the resolved preferences into that owner's `.github` repository.
`/repo:deps` then handles client adoption. The default is 14-day routine updates,
one-day advisory-backed security updates, and a separate opt-in for automerge.

Hygiene skills **apply their safe, reversible fixes by default** and report each change; add `--ask` to review findings and confirm first. Irreversible actions (deleting branches, worktrees, stashes, untracked files) are never automatic — they require an explicit opt-in and pass a permanent-loss check. Commands whose only action is consequential (`orphans`, `update-tools`, `deps`, `followups`, `release`, `browser`, `sudo`) always confirm first.

## Destructive-command protection

Installing Repo Skills also wires a **PreToolUse safety hook** (`guard-destructive.sh`) into the target repo's `.claude/settings.json`. This is the **canonical generic destructive-command guard**. It runs before every agent `Bash` command and **blocks** catastrophic operations (`rm -rf /` or `$HOME` or outside-repo targets, force-push to `main`, fork bombs, piping a download into a shell, `gh repo delete`, S3 bucket and CloudFormation stack deletion, `az … delete`, `gcloud … delete`, `DROP TABLE`, `DELETE` without `WHERE`, …) and **asks** for confirmation on risky-but-legitimate ones (force ops, mutating cloud verbs, AWS IAM deletes, `kubectl delete`, credential reads). An unattended fleet session rejects an unanswered IAM confirmation (#914). Read-only commands take a zero-fork fast path; scoped deletes like `rm -rf node_modules` are allowed; quote-aware parsing and literal-text redaction keep prose, commit messages, and issue bodies from tripping it.

During a Loom agent step, the guard also protects the primary checkout from commits and switches away from the default branch. Use the issue worktree for implementation.

Every category is configurable per repo (`REPO_GUARD_*`/`REPO_*` env vars or `guards.*` config keys, with legacy `LOOM_*` names honored). See [`skills/repo/SKILL.md`](skills/repo/SKILL.md#destructive-command-guard-pretooluse-hook) for the toggle table and resolution order. The owner review that classified the guard's confinement behavior against an external evidence set is recorded in [`docs/guard-confinement-review.md`](docs/guard-confinement-review.md). If the target already has a compatible guard wired (e.g. a pre-consolidation Loom install), the installer defers to it rather than adding a duplicate.

**Deferral by other tooling is conditional.** Loom wires its own `.loom/hooks/guard-destructive.sh`, which is a dispatcher: it execs this canonical guard only when the installed copy is readable and passes all four probes — the version probe (`repo#29`), **Bash-tool write confinement** (`worktree-write-confinement`), masking of `gh --search` and `jq --arg`/`--argjson` values (`--comment|--search` and `--arg|--argjson`), and the `--body @path` literal-string deny for comment bodies (`gh-comment-body-literal-at`). An absent, unreadable, or ineligible copy sends the dispatcher to Loom's vendored `guard-destructive-generic.sh` when that copy is readable and not empty. When neither guard can run, Loom v0.20.184 denies the command, unless `LOOM_GUARD_WIRING_FAILOPEN=1` is set in the environment that starts the session. A repository that sets `guards.genericGuard` to `"vendored"` keeps the vendored guard even when the installed copy is eligible, but only if the vendored copy also passes all four probes. Which guard runs therefore depends on the Repo Skills and Loom versions installed together.

Before 0.9.0 this guard lacked Bash-tool write confinement and failed that probe, so the dispatcher ran Loom's vendored copy. Passing the probes switches which guard runs **entirely**, so passing them while behind on other categories would have silently downgraded protection. Emitting the `worktree-write-confinement` marker was therefore gated on reaching behavioral parity with the vendored copy, verified by comparing both guards' deny/allow decisions over the full pattern surface rather than by counting features. The reconciliation closed a `git stash` gap (`pop`/`drop`/`clear` had **no** coverage here at all) and four checks that scanned the raw command instead of the literal-redacted working copy — which made this guard deny ordinary prose that merely mentioned a destructive statement. Bare AWS IAM deletes now ask in both copies (#914). This guard still denies `az … delete` and `gcloud … delete` by default. Setting `guards.cloudCli` to `false` opts out of those two denies.

## Handoff notes at session start

The **SessionStart hook** (`session-start-handoff.sh`) looks for an untracked, regular file at `.claude/handoff.md`. It skips tracked notes, symlinks at either path component, and notes inside a nested `.claude/` checkout. When you run `/repo:handoff` from a linked worktree, it saves the note in the main checkout so it survives worktree removal. The hook checks the current worktree first, then the main checkout.

- **Claude Code** receives the path and age on startup and resume, with a stale warning after seven days. By default, the hook includes the full note up to 10 KB. For larger notes it includes a heading outline and a size warning.
- **Antigravity** receives the path and age through its SessionStart bridge. The bridge uses `REPO_HANDOFF_POINTER_ONLY=1` so the hook announces the note without opening it. The session can then read the file separately.

The hook never writes or deletes the note. `/repo:handoff` handles removing it once the session has read it. Hook errors leave session startup uninterrupted. In Claude Code, `/clear` skips the hook.

A note is repo-scoped, which makes "no note in this repo" and "no note anywhere" look identical at session start — and a real handoff has been lost that way, sitting unread in a sibling checkout. Setting `REPO_HANDOFF_SIBLING_ROOT` to the directory your checkouts live in opts into closing that gap: when the current repo has no note, the hook also reports which repos directly under that root do have one — **path and age only, never the body**, since a note is one-shot for the repo it belongs to. The scan is single-level, capped at 64 directories, writes nothing, and fails open to silence. Leave the variable unset and behavior is exactly as above.

### Optional: surface the note to the human too (`--shell-wrapper`)

The `SessionStart` hook above gets the note into **Claude's** context. It shows the **human** nothing before the session starts — you quit, relaunch, and there's no visible signal that the previous session left instructions. Pass `--shell-wrapper` to `install.sh` to also opt into a shell `claude` wrapper that prints a compact banner (note path, age, a `##`-header outline, and a STALE warning past seven days) *before* Claude starts.

This is the **one thing a copy install writes outside the target repo** — it edits your shell rc (`~/.zshrc` or `~/.bashrc`, detected from `$SHELL`/`$ZSH_VERSION`/`$BASH_VERSION`; fish isn't supported yet and is skipped with a clear message rather than half-supported) — so it is treated with more care than everything else installed:

- **Off by default.** `--yes`/non-interactive installs are a **strict no-op** for this feature unless `--shell-wrapper` is also passed — the rc file is neither read nor written. An interactive install without the flag still *offers* it via a confirm (default **N**), always showing the exact pending diff first.
- **Marker-bounded and idempotent**, same convention as the `CLAUDE.md` block (`# BEGIN REPO-SKILLS CLAUDE WRAPPER` / `# END …`) — re-running `--shell-wrapper` replaces the block in place rather than duplicating it.
- **Backed up before every edit.** The path is reported after install/uninstall.
- **Preserves an existing `claude` alias.** If your rc already has `alias claude='command claude --dangerously-skip-permissions'` (or similar), its flags are folded into the new function and `unalias claude` runs ahead of the function definition so the two don't fight over which wins. Your original alias line is left untouched outside the markers. Anything outside that common single-line form is left alone with a message rather than guessed at.
- **Never recurses and never breaks non-interactive invocations.** The function always calls `command claude`, and always falls through to it unmodified — the banner helper is skipped (not fatal) if it's ever missing, so scripted calls like `claude mcp list` behave exactly like the real binary.

```bash
./install.sh --shell-wrapper ~/projects/my-app       # interactive: offers a confirm either way
./install.sh -y --shell-wrapper ~/projects/my-app    # non-interactive opt-in, no prompt
```

`uninstall.sh` removes the block (from both `~/.zshrc` and `~/.bashrc`, whichever has it) automatically, with the same backup discipline, and is a no-op if it was never installed.

### Optional: Codex operator wrapper (`--shell-wrapper`)

The same `--shell-wrapper` opt-in installs a **second**, independent marker-bounded block (`# BEGIN REPO-SKILLS CODEX WRAPPER` / `# END …`) that defines two Codex entry points, mirroring the hand-rolled convention many operators already keep in their rc:

- **`codex`** — the interactive-operator default. It injects `--dangerously-bypass-approvals-and-sandbox` so a human driving a full session isn't stopped by repeated approval prompts. It adds that flag **exactly once, and only when you haven't already chosen a posture**: if your argv already carries `--sandbox`/`-s`, `--ask-for-approval`/`-a`, or the bypass flag itself (in either `--flag value` or `--flag=value` form), your choice is respected and nothing is injected. Non-session utility subcommands (`codex doctor`, `codex update`, `codex mcp …`) pass straight through, unmodified.
- **`codex-safe`** — runs `command codex` with your argv byte-for-byte, no injection. Use it for read-only / review work.

> **Security boundary — read before opting in.** The `codex` default is an **explicit, interactive operator opt-in for a human at a keyboard**. It is deliberately dangerous (it bypasses Codex's approval prompts *and* its sandbox), and it is **not** the sandbox policy for unattended or daemon-dispatched workers. Automated/worker contexts must set their own posture explicitly (or use `codex-safe`) — never rely on this convenience default in a headless pipeline. The wrapper's argv scan errs on the safe side: if it can't tell whether you passed an explicit posture flag, it declines to inject the dangerous default rather than risk overriding a safer choice you made.

Both blocks are installed, previewed, backed up, and removed together under the single `--shell-wrapper` opt-in — same idempotency and backup discipline as the `claude` wrapper above. `uninstall.sh` removes the Codex block too.

## Codex packaging (`.agents/skills/repo/`)

> **Not the same thing as the operator wrapper above.** That section is a shell convenience for a human launching `codex` — argv handling, nothing else. This section is how Codex *discovers the workflows themselves*. The two are independent: you get this one by default, and the wrapper only with `--shell-wrapper`.

Every install writes a second, Codex-native copy of the same workflows alongside the Claude Code one:

```
.agents/skills/repo/SKILL.md              # `$repo`: thin router to the per-command skills
.agents/skills/repo-<verb>/SKILL.md       # `$repo-<verb>`: one skill per command
.agents/skills/repo/install-metadata.json # version/commit, same shape as the Claude side
```

Codex CLI scans `.agents/skills` in every directory from your working directory up to the repository root and loads each `SKILL.md` it finds, using the open [Agent Skills](https://agentskills.io) format. So this is a plain repo-scoped install: **no config file, no manifest registration, and nothing written outside the target repo.** After installing, `/skills` (or typing `$repo`) in Codex shows the skill, and Codex can also select it on its own when a request matches its `description`. Skip it with `./install.sh --no-codex <repo>`.

**One canonical body, two runtime wrappers.** The Codex `SKILL.md` body *is* [`skills/repo/SKILL.md`](skills/repo/SKILL.md), and each `repo-<verb>` skill is rendered from the same `commands/repo/<verb>.md` file Claude Code registers as `/repo:<verb>` — one procedure, not a second copy. Only the frontmatter is generated, because the two runtimes want different frontmatter:

| Frontmatter | Claude Code copy | Codex copy | Why |
|---|---|---|---|
| `name` | `"Repo Skills"` | `repo` | The Agent Skills spec requires a lowercase `a-z0-9-` slug that matches the skill's directory name. This repo's canonical value is neither, so the Codex copy is rendered with a conforming one rather than shipped broken |
| `description` | verbatim | verbatim | The field both runtimes match against to decide when to use the skill — genuinely runtime-neutral |
| `domain` | top-level key | under `metadata:` | An inert grouping tag this repo invented; the spec has a `metadata` map for exactly that, so it goes there instead of as an unknown top-level key |
| `type`, `user-invocable` | present | dropped | These name Claude Code's own two install targets (`.claude/skills/` vs `.claude/commands/`) and mean nothing to Codex's discovery — see [`skills/README.md`](skills/README.md) § "Frontmatter field reference" |

**One skill per command (`$repo-<verb>`).** Codex lists skills by name and description, so each command is also installed as its own skill, `.agents/skills/repo-<verb>/SKILL.md` (`name: repo-<verb>`, matching its directory), whose description is that command's own. The body is the command's body, with `/repo:<verb>` cross-references rewritten to `$repo-<verb>` at render time, so `/repo:tidy` in Claude Code is `$repo-tidy` in Codex. `--skills=` installs only the selected verbs, `--no-codex` writes none, and `.claude/skills/repo/scripts/resync-installed.sh` repairs them and removes marked ones whose verb left the install. Paths such as `.claude/skills/repo/scripts/…` and `.claude/handoff.md` in a command are relative to the repository root and exist when the Claude Code surface is installed too. Each per-command skill points at the sibling umbrella (`../repo/SKILL.md`, relative to the skill directory) for the shared safety and confirmation rules; that text is not copied.

**`$repo` is a router.** The umbrella skill keeps the canonical help body and a list of the `$repo-<verb>` skills; it no longer carries per-verb procedure copies.

**Migration from per-command copies.** Older installs kept command procedures in `.agents/skills/repo/references/`. If `.agents/skills/repo/SKILL.md` carries the Repo Skills marker, reinstall and resync remove the old copies and refresh the shared guides from `skills/repo/references/`. Only a file named after one of those commands (`tidy.md`, `help.md` and so on) counts as a copy; any other file you keep there is left alone. [Check the preview before refreshing](#updating-an-existing-install).

If you customized and pinned an old command copy, move your edits before the pin. A pin protects a file but does not copy its content. Changing the pin first lets the migration delete your edited copy.

1. Keep `.agents/skills/repo/references/<verb>.md` pinned and reinstall with `install.sh`. From a version without per-command skills, the first resync can leave the new skill missing.
2. Copy only your edits into the generated `.agents/skills/repo-<verb>/SKILL.md`. Keep the generated frontmatter and `repo-skills:codex-managed` marker.
3. Check that the new file contains all your edits, then replace the old pin with `.agents/skills/repo-<verb>/SKILL.md`.
4. Run `.claude/skills/repo/scripts/resync-installed.sh --dry-run`. It should list the new path as `pinned` and the old one as `would drop`. Rerun without `--dry-run` to apply.

**Ownership.** Unlike `.claude/skills/repo/`, the `.agents/skills/` namespace is *shared* — Codex loads every skill any tool or person puts there. So the installer writes only `.agents/skills/repo/` and its own `.agents/skills/repo-<verb>/` directories, marks what it wrote, and refuses to overwrite a same-named skill it did not write; `uninstall.sh` applies the same test before removing anything, prunes the shared parent directories only when it emptied them, and leaves sibling skills alone. `.claude/skills/repo/scripts/resync-installed.sh` refreshes the Codex surface too and reports drift in it — but only when it is already installed, so a repo that declined it never has it added behind the operator's back. A marker reached through a symlink does not count. When `.agents` or `.agents/skills` is a link, or `.agents/skills/repo` is a link to anything but a linked install's channel, the marked skills behind it belong to wherever it points. Resync and uninstall name the link and change nothing behind it, and a copy-mode reinstall leaves a marked `repo` skill there alone. A resync whose source clone is too old to make this check refuses to run there; update the source clone and retry. The installer does not yet protect anything else behind a linked `.agents` or `.agents/skills`: it writes the Codex skills through the link when no `repo` skill is there, and it replaces or removes a linked install's `repo` link. Give a checkout its own `.agents/skills` directory before installing into it.

## Installation

The installer copies the skill files into a target repository's `.claude/` (Claude Code) and `.agents/skills/` (Codex CLI) directories, wires the guard hook into `.claude/settings.json`, and appends a marker-bounded section to its `CLAUDE.md`.

```bash
# Install everything into the current directory
./install.sh .

# Install into another repo
./install.sh ~/projects/my-app

# Install only specific skills
./install.sh --skills=reset,tidy ~/projects/my-app

# Claude Code only — skip the Codex skill surface (see "Codex packaging" above)
./install.sh --no-codex ~/projects/my-app

# Preview without writing
./install.sh --dry-run ~/projects/my-app

# Non-interactive
./install.sh -y ~/projects/my-app

# Dev mode: symlink source files for live editing (dogfooding)
./install.sh --dev .

# Skip the destructive-command guard (persisted — see "Opting out of the guard")
./install.sh --no-guard ~/projects/my-app

# Also install the Rust guard engine binary (opt-in; see "Rust guard engine")
./install.sh --guard-engine=rust ~/projects/my-app

# Opt into the shell `claude` wrapper (see "Optional: surface the note to the
# human too" above) — off by default, edits your shell rc
./install.sh --shell-wrapper ~/projects/my-app
```

To remove: `./uninstall.sh /path/to/target-repo`.

A plain `./install.sh <target>` over a `--dev` install switches that target back
to copies: each symlink is replaced by a regular rendered file, and the source
clone is only read. The `.gitignore` rules the dev install added (`.claude/` and
the `.agents/skills/` entries) stay, so the copies remain ignored until you
remove those rules.

### Opting out of the guard

`./install.sh --no-guard <target>` installs everything except the Repo Skills
destructive-command guard: `guard-destructive.sh` is neither copied nor (under
`--dev`) symlinked, and no `PreToolUse` entry for it is added to
`.claude/settings.json`. Other hooks, permissions, and commands are installed
exactly as usual.

The opt-out is **persisted** as `"guardHook": "disabled"` in the tracked
`.claude/skills/repo/install-metadata.json` (and the Codex copy), so later plain
`./install.sh <target>` runs and `resync-installed.sh` refreshes keep the guard
out — even when no other guard is wired. `--dry-run` reports the effective
policy without writing anything. `guardHookInstalled: false` on its own is *not*
an opt-out (it also records deferral to another tool's guard).

The opt-out does not remove a guard an earlier install already wired; delete
that `PreToolUse` entry and `.claude/skills/repo/hooks/guard-destructive.sh` by
hand if wanted. **To re-enable**, delete the `"guardHook": "disabled"` line from
`.claude/skills/repo/install-metadata.json` and re-run `./install.sh <target>`
without `--no-guard`; the default (coexistence-aware) behavior returns.

### Rust guard engine (opt-in)

The bash guard is being replaced by [`loom-guard`](https://github.com/2AMLogic/loom-guard),
a Rust guard shared with Loom ([loom#17177](https://github.com/2AMLogic/loom/issues/17177)).
Until it passes shadow mode, bash stays the default and the authority. The
pinned release does not pass yet: most of its rules only log, and it still
answers weaker than bash with every rule switched on
([comparison](docs/guard-shadow-comparison.md)). Selecting `rust` today gives up
protection you have with `bash`.

`./install.sh --guard-engine=rust <target>` downloads the `loom-guard` release
pinned in `lib/guard-engine.sh` for the host (Linux x86_64/arm64, macOS arm64),
checks it against the sha256 pinned there for that target and against the
release's `SHA256SUMS`, installs it at
`.claude/skills/repo/bin/loom-guard` and gitignores it. Installing it changes
nothing on its own; select it with `REPO_GUARD_ENGINE` or with `guards.engine`
in `.repo/config.json` (copy and linked installs) or
`.claude/skills/repo/config.json` (copy installs):

- `rust`: the binary answers each call. It reads its settings from the
  environment and `.loom/config.json` only, so guard settings in
  `.repo/config.json` or `.claude/skills/repo/config.json` do not reach it.
- `shadow`: the bash guard answers without waiting on the binary; a detached
  job runs the binary and appends each disagreement to
  `.claude/skills/repo/logs/guard-shadow.log` as the two verdicts and the
  command's sha256 (never its text).
- `bash` (or unset): the bash guard alone, as if the binary were not installed.
  To go back, set `"guards": {"engine": "bash"}` in either config file above, or
  `REPO_GUARD_ENGINE=bash`, which outranks both.

The hook copies a binary from any location into a private temporary directory,
checks the copy's SHA-256 against the executables in the pinned release, and
runs that copy as `loom-guard --verdict` with a timeout of
`REPO_GUARD_BIN_TIMEOUT` seconds (default 2). Every decision requires a
completed parse, and an ask or deny also requires a string reason. Bash answers
if the binary is missing, has a different digest, fails to run, cannot parse the
command or returns an unusable verdict. Runtime failures other than an absent binary go to `hook-errors.log`.

A failed download or verification leaves the Bash hook installed and registered,
including on a fresh install. The installer exits nonzero so callers can detect
the unsatisfied Rust request. Each clone that wants the binary runs the installer
with the flag. A linked install (`--link`) can use a pinned release executable
from `PATH` or `REPO_GUARD_BIN`.

### Updating an existing install

For a copy install, preview changes from the recorded source clone in the
consumer repository before applying them.

```bash
.claude/skills/repo/scripts/resync-installed.sh --dry-run
```

**Check the preview for `would drop` before applying.** Resync can remove
retired files, obsolete managed Codex skills and old command copies. In
`.agents/skills/repo/references/`, a file named after an old command copy, such
as `tidy.md`, counts as one even if you wrote or edited it. Before reinstalling
or resyncing, move such a file outside the managed directory or pin its path as
described below. Notes under other names stay, as
[C7](INSTALLER-CONTRACT.md#c7--consumer-side-resync) requires. A source clone
from before the fix for [#1657](https://github.com/2AMLogic/repo/issues/1657)
can remove those too, so update the clone first.

To apply the changes, rerun the command without `--dry-run`.
Resync is idempotent and reports per-file outcomes. It does not write through
symlinked (`--dev`) destinations, but the Codex migration can remove an unpinned
symlink named after an old command copy in `.agents/skills/repo/references/`.
The link's target is kept.
Resync exits with `0` when in sync, `2` when `--dry-run` finds drift and `1` on
error. Add `--quiet` for a one-line summary.

### Keeping a local customization (`resync-ignore`)

Because the installed surfaces are copies, **an edit to one of them reverts on
the next install or resync.** For a copy install, list paths in
`.repo/resync-ignore` or `.claude/skills/repo/resync-ignore`. Both files
contribute to the same list. Use one target-relative path per line and a
trailing `/` to pin a subtree. Blank lines and `#` comments are ignored.

```
# keep our allowlist-drift wiring in /repo:scrub
.claude/commands/repo/scrub.md
.agents/skills/repo-scrub/SKILL.md
# keep an edited old command copy until its edits are moved
.agents/skills/repo/references/tidy.md
```

`install.sh` and `resync-installed.sh` read the same list through
[`lib/resync-ignore.sh`](lib/resync-ignore.sh), so a pin cannot be honored by
one writer and undone by the other. `uninstall.sh` reads it too, but for a
different purpose: a pin protects a file from a refresh, not from a deliberate
uninstall, so it still removes pinned paths — it just names them in the
pre-removal preview first, so the operator can copy anything they want to keep.
Every honored pin is reported; an entry that
matches nothing is reported as a dead pin rather than silently doing nothing.
A pin covers a file's permissions as well as its contents: neither writer sets
a mode on a pinned path, so a pinned hook or helper script has to keep its own
execute bit.
Install bookkeeping (`install-metadata.json`, `.install-local.json`) is
deliberately not pinnable — freezing the version stamp would make the consumer
repo lie about what it has installed.

**A pin is a fork**, so a pinned file stops receiving upstream fixes. Prefer a
command's per-repo extension point where one exists (`/repo:scrub` reads
`.repo/scrub.toml` and `.repo/scrub-local-checks.md`) and pin only when there is
no hook to use. This is requirement C10 of the same contract; it exists because
one consumer lost the same `/repo:scrub` customization four times to reinstalls
before there was any way to say "this file is ours".

### Write footprint

The installer is designed to coexist with whatever already lives in the consumer repo (including Anvil and Loom installs):

- `.claude/skills/repo/` — the domain skill file plus install metadata
- `.claude/skills/repo/hooks/guard-destructive.sh` — the PreToolUse guard hook (colocated under the skill dir; removed with it on uninstall). **Conditional**: skipped entirely when another destructive-command guard is already wired in `.claude/settings.json` (e.g. an existing Loom install) — the same coexistence check the `.claude/settings.json` bullet below describes decides both whether to wire the hook *and* whether to even copy the script, so a deferred install never ships a copy of the script nothing would run. The decision is recorded in `install-metadata.json`'s `guardHookInstalled` field so `resync-installed.sh` keeps respecting it on every later refresh. Also skipped (along with its `settings.json` entry) under an explicit `--no-guard` opt-out, persisted as `guardHook: "disabled"` — see "Opting out of the guard" above
- `.claude/skills/repo/hooks/session-start-handoff.sh` — the SessionStart handoff-note hook (same colocation, same uninstall behavior)
- `.claude/skills/repo/hooks/agy-handoff.sh` and `.claude/skills/repo/hooks/guard-agy-bridge.sh` — the Antigravity SessionStart entry point and hook bridge
- `.agents/hooks.json` — when Antigravity hooks are enabled, the installer merges `repo-skills-handoff` for SessionStart and, if Repo Skills supplies the guard, `repo-skills-guard` for PreToolUse. It preserves unrelated entries.
- `.claude/skills/repo/scripts/resync-installed.sh` — the consumer-side resync (see "Updating an existing install" above). Same colocation, removed with the skill dir on uninstall
- `.claude/skills/repo/scripts/repo-scrub-forks.sh` — the `/repo:scrub --forks` fork-network sweep. Same colocation, removed with the skill dir on uninstall
- `.claude/skills/repo/scripts/repo-optimize-ci.py` — the `/repo:optimize-ci` workflow audit (read-only GitHub calls). Same colocation, removed with the skill dir on uninstall
- `.claude/skills/repo/scripts/repo-org-policy.py` — the `/repo:org-policy` plan/apply engine (writes only through an explicitly applied plan, to the organization's `.github` repo — never to the consumer repo). Same colocation, removed with the skill dir on uninstall
- `.claude/commands/repo/` — one file per command, namespaced under `repo/` so nothing else is touched
- `.claude/settings.json` — a single `PreToolUse` → `Bash` hook entry is **merged in** (never wholesale-copied): existing hooks, permissions, and unrelated entries are preserved, re-installs don't duplicate, and if another guard is already wired the installer defers instead. `uninstall.sh` removes only the entry it owns and prunes empty containers
- `.claude/settings.json` — two `SessionStart` entries (`startup` and `resume`) are merged the same way for the handoff-note hook. A pre-existing `SessionStart` hook from another tool is preserved rather than clobbered, and uninstall removes only the two entries it owns. On reinstall, an entry of ours that spells the script with its absolute path is rewritten to the `"${CLAUDE_PROJECT_DIR}/…"` form, which survives a checkout name containing `$` or a space
- `.agents/skills/repo/` — the Codex skill: `SKILL.md` (the `$repo` router) and its own `install-metadata.json`; the per-command skills are the sibling `.agents/skills/repo-<verb>/` directories. Written by default, skipped with `--no-codex`; only this directory and the per-command `repo-<verb>` skills below are touched, never a sibling skill under the shared `.agents/skills/` namespace, and never a same-named skill this installer did not write. See "Codex packaging" above
- `.agents/skills/repo-<verb>/SKILL.md` — one Codex skill per selected command (`$repo-<verb>`), each carrying the ownership marker. Written with the umbrella skill, skipped with `--no-codex`, limited by `--skills=`; `uninstall.sh` removes only marked `repo-*` directories and `resync-installed.sh` repairs them
- `.gitignore` — one rule per machine-local path the install creates, each under its own `# Repo Skills …` comment line: `.claude/skills/repo/.install-local.json` (plus the Codex-side `.agents/skills/repo/.install-local.json`, and `.claude/skills/repo/bin/` with `--guard-engine=rust`) for a copy install; `.claude/`, `.agents/skills/repo/` and `.agents/skills/repo-*/` for `--dev`. A rule your `.gitignore` already has is not added again. `uninstall.sh` removes each rule together with its comment line and lists them in its preview; the same rule without that comment directly above it is yours and stays. If the file contains NUL bytes, uninstall warns and leaves the entire file for manual cleanup.
- `CLAUDE.md` — one lightweight marker-bounded block (`<!-- BEGIN REPO-SKILLS --> … <!-- END REPO-SKILLS -->`) appended after your existing content; re-installs replace it in place. The block is deliberately just a pointer to `/repo:help` and `.claude/skills/repo/SKILL.md` — it does not inline the command list, so it never goes stale. A block already in a `CLAUDE.md` that contains a NUL byte is never rewritten: install refuses and exits non-zero, uninstall warns and leaves the file for manual cleanup. A file that something else saves while its block is being rewritten is refused the same way. A first install only appends the block, so it succeeds on a file with a NUL byte and keeps the byte.

Nothing else in the target repository is read or modified.

Opt-in only, and outside the target repository: with `--shell-wrapper`, your shell rc (`~/.zshrc` or `~/.bashrc`) gains two marker-bounded blocks (`# BEGIN REPO-SKILLS CLAUDE WRAPPER` / `# END …` and `# BEGIN REPO-SKILLS CODEX WRAPPER` / `# END …`), backed up first — see "Optional: surface the note to the human too" and "Optional: Codex operator wrapper" above. `install.sh --global` is the other opt-in write outside any repository; it has no target at all — see "Global install" below.

### Global install (`--global`)

Copy mode installs into one repository. `--global` instead links **your home directory** to a channel of this machine's link root, so `/repo:<command>` (Claude Code), `/repo-<command>` (Antigravity CLI) and `$repo-<command>` (Codex CLI) are on offer in every workspace: new repositories, scratch checkouts, and repositories that never ran the installer. It is the user-level counterpart of the linked mode in [`INSTALLER-CONTRACT.md`](INSTALLER-CONTRACT.md), where `install.sh --host` installs a release once per machine and `install.sh --link` points one repository at it.

```bash
install.sh --host --root /opt/2amlogic --channel stable   # once per machine
install.sh --global                                        # once per user
install.sh --global --link=canary --root /opt/2amlogic     # another channel or link root
install.sh --global --dry-run                              # list what a run would write
uninstall.sh --global                                      # take it out again
```

The channel must already be hosted; a missing one fails before anything is written and prints the `install.sh --host` command to run. Every link goes through the channel, so moving it — `install.sh --host --root <link-root> --channel <name>` — upgrades every workspace on the machine with nothing to re-run. `--global` takes no target repository, writes nothing into any repository, and asks before it writes (`-y` to skip the question).

What it writes under `$HOME`:

| Path | Holds | Left out by |
|---|---|---|
| `~/.claude/commands/repo` | link to `<link-root>/repo/<channel>/commands/repo` — every `/repo:<command>` | `--no-claude` |
| `~/.claude/skills/repo` | link to `<link-root>/repo/<channel>/skills/repo` | `--no-claude` |
| `~/.gemini/config/skills/repo` | link to `<link-root>/repo/<channel>/codex-skills` — Antigravity CLI's user-level skills directory | — |
| `~/.gemini/config/skills.json` | one `entries` item, `{"path": "<link-root>/repo/<channel>/codex-skills", "exclude": ["references"]}`, which is how Antigravity CLI is told to scan the `repo` and `repo-<command>` skills inside that directory | — |
| `~/.codex/skills/repo` | link to the same `codex-skills` directory — Codex CLI's user-level skills | `--no-codex`; also when `~/.codex/skills` does not exist (pass `--codex` to create it) |
| `~/.agents/skills/repo` | link to the same directory — the shared user-level skills location | `--no-codex`; also when `~/.agents/skills` does not exist |
| `~/.config/repo-skills/global-install.json` | the ownership receipt: every link, the `skills.json` entry, and the directories the installer created | — |

**What is already there stays.** A file, directory or symlink that `--global` did not write is never replaced: the run names it and stops before writing anything. `skills.json` is merged, not replaced — other `entries`, other fields and the file mode are kept — and a file that is a symlink, or does not hold one JSON object, stops the run the same way. A later run with the same flags changes nothing; the flags describe the wanted state, so a later run with `--no-claude` or `--no-codex` removes that surface's links. `uninstall.sh --global` removes what the receipt records (a link is also removed when it has exactly the shape above, should the receipt be gone), prunes the directories the installer created only where they are empty, and leaves every other skill and entry alone.

**Precedence in Claude Code is the reverse of copy mode.** A user-level skill overrides a project skill of the same name, and a skill overrides a `.claude/commands/` file of the same name, so `~/.claude/skills/repo` shadows a repository's own repo-pinned or `--dev` install in every workspace. Pass `--no-claude` on a machine where the repository's install must win. For Antigravity CLI the CLI's own guide ranks workspace discovery above the global configuration, so a repository's own `.agents/skills/repo` should win there; that order is taken from the guide and has not been verified in a live session, so do not rely on it either way.

**Repo-relative paths.** The links make the command and skill files reachable from anywhere, but some commands then read further payload files by a path relative to the current repository — `.claude/skills/repo/scripts/…`, `.claude/skills/repo/references/…` or `.agents/skills/repo/references/…` — and in a workspace without a Repo Skills install those paths do not resolve, so those steps fail there. Run the installer in a repository that needs them. Affected commands: `/repo:all`, `/repo:branches`, `/repo:deps`, `/repo:followups`, `/repo:handoff`, `/repo:host-optimize`, `/repo:links`, `/repo:optimize-ci`, `/repo:org-policy`, `/repo:release`, `/repo:scrub`, `/repo:sudo`, `/repo:tidy`, `/repo:update-tools`.

No hooks are wired: the destructive-command guard, the session-start handoff hook and `settings.json` stay per-repository, so an unconfigured workspace has none of them.

## Repository layout

```
skills/README.md             Frontmatter/structure contract for skills/*/SKILL.md — which fields are
                             runtime-neutral vs. Claude-specific, and the canonical-source/thin-alias
                             pattern skills/repo/SKILL.md + commands/repo/*.md demonstrate
skills/repo/SKILL.md         Domain overview installed to .claude/skills/repo/ (Claude Code) and,
                             with Codex-native frontmatter, to .agents/skills/repo/ (Codex CLI)
commands/repo/*.md           Command files installed to .claude/commands/repo/ and, unchanged,
                             to .agents/skills/repo-<verb>/
scripts/repo/resync-installed.sh  Consumer-side resync (contract C7), installed to .claude/skills/repo/scripts/
scripts/repo/repo-scrub-forks.sh  /repo:scrub fork-network sweep, installed to the same place
scripts/repo/repo-optimize-ci.py  /repo:optimize-ci workflow audit, installed to the same place
scripts/repo/repo-org-policy.py  /repo:org-policy plan/apply engine, installed to the same place
policies/                    Canonical organization preferences (Dependabot-first policy + validators; Renovate opt-in) that
                             /repo:org-policy reads from GitHub — consumer-visible, not installed
hooks/repo/guard-destructive.sh  PreToolUse guard hook installed to .claude/skills/repo/hooks/
hooks/repo/session-start-handoff.sh  SessionStart handoff-note hook installed to the same place
hooks/repo/agy-handoff.sh   Antigravity SessionStart entry point
hooks/repo/guard-agy-bridge.sh  Antigravity bridge for SessionStart and PreToolUse
hooks/repo/dispatch.sh     Version-independent, fail-closed hook entry point for the linked install
                             mode (install.sh --host / --link, INSTALLER-CONTRACT.md L1-L8)
hooks/repo/tests/run.sh      Test entry point (bash, no framework needed): inline smoke cases
                             plus every delegated suite below. `pnpm test` runs it
hooks/repo/tests/test-*.sh   Hook suites — guard regression, handoff hook, CLAUDE.md
                             markers, sidecar untracking, uninstall .gitignore rules,
                             Codex skill surface,
                             claude + codex shell wrappers, Claude/Codex skill parity,
                             install guard coexistence
commands/repo/tests/test-*.sh  Command-contract suites — branches loss check,
                             verify-after-write, early sync-and-switch, tidy
                             KEEP tiers, C7 resync, C10 repo-owned pins, installer contract,
                             linked install (contract L1-L8), global install,
                             dev-to-copy install switch,
                             fork-network sweep,
                             scrub/all/prune contract, links precision, guard equivalence
                             (its case table lives in guard-equivalence-cases.txt),
                             README layout block vs disk, SKILL.md Commands
                             table vs disk, sudo.md guard note vs the guard,
                             sudo.md paths, ownership and policy verification
                             against captured sudo output (its fixtures live in
                             fixtures/sudo/ and are recaptured by capture.sh),
                             WORK_LOG.md docs-PR self-loop contract,
                             followups pre-filing scrub step, /repo:all orphan-stage
                             ownership, CHANGELOG merged-work and version-citation
                             checks, label-description lint,
                             version.sh, the installed-surface VERSION gate, the
                             release cut on main, and per-command contracts (deps,
                             followups, handoff, tidy,
                             update-tools, release notes, gitignore, fixtures). The
                             full delegated list is in hooks/repo/tests/run.sh's header
commands/repo/tests/test_*.py  Python suites for repo-optimize-ci.py, repo-org-policy.py and the
                             Dependabot policy validator
commands/repo/tests/lib/     Shared test helpers (assertion counters, git fixtures)
docs/                        Design and review records (remote-exec provenance, guard
                             confinement review, Bash and Rust guard comparison)
INSTALLER-CONTRACT.md        Normative tool-package installer contract (C1-C10), owned by this repo
install.sh                   Installer
uninstall.sh                 Uninstaller
lib/claude-md-block.sh       Marker-bounded CLAUDE.md surgery shared by install.sh/uninstall.sh
lib/render.sh                Template-variable rendering shared by install.sh/resync-installed.sh
lib/metadata.sh              The C5/C6 tracked-vs-sidecar metadata shape, same two callers
lib/codex-skill.sh           The Codex skill surface (.agents/skills/repo/): paths, ownership marker,
                             and the one SKILL.md emitter shared by install/uninstall/resync. Its header
                             records how the target format was confirmed against Codex's own docs
lib/shell-wrapper.sh         Opt-in claude + codex shell wrappers (--shell-wrapper): detection, alias parsing, runtime posture-flag dedup, marker-bounded rc surgery
lib/gitignore-check.sh       C9 post-install sweep: warns (never fails) when a written payload file is gitignored in the consumer repo
lib/gitignore-rules.sh       The .gitignore rules install.sh adds, and their removal by uninstall.sh: only a rule under
                             the installer's own `# Repo Skills …` comment is removed
lib/resync-ignore.sh         C10 repo-owned pins: the one reader of .claude/skills/repo/resync-ignore, shared by
                             install.sh and resync-installed.sh so a pin cannot be honored by one writer and undone
                             by the other; also read by uninstall.sh, which still removes pinned paths but names
                             them in the pre-removal preview first
lib/retired-files.sh         Install and resync verify ownership before removing retired files,
                             honor repo-owned pins and limit Codex cleanup to managed installs
lib/guard-engine.sh          Downloads and verifies the pinned loom-guard release for install.sh --guard-engine=rust
scripts/guard-shadow-corpus.sh  Runs the Bash guard's regression fixtures against both engines
scripts/guard-shadow-summary.py  Counts weaker and stricter Rust verdicts relative to Bash,
                             before and after applying the Bash fallback
scripts/version.sh           Single source of truth for VERSION (`print|check|bump <level>|set <x.y.z>`, both accepting
                             `--tag`/`--no-commit`; bump/set stage without committing mid merge/rebase/cherry-pick;
                             bump folds the pending changelog.d/ entries), used by /repo:release and the release cut
scripts/check-installed-surface-version-bump.sh  Installed-surface VERSION gate: on main, is a change waiting for a release;
                             on a PR (--forbid-bump), does it change a version value
scripts/cut-release.sh       The release cut on main (tag-version.yml): judges each merge since the last release
                             and bumps, folds the pending entries a PR left in changelog.d/<name>.md and verifies
                             one release for what is due (the directory exists only while entries are pending);
                             --publish tags and publishes what main has released, oldest first
```

## Adding a skill

1. Create `commands/repo/<name>.md` with the standard frontmatter (`name`, `description`, `domain: repo`, `type: command`, `user-invocable: true`).
2. Add a `[[<name>]]` row to the commands table in `skills/repo/SKILL.md`.
3. Add a row to the Skills table in this README.
4. Keep it **general**: no org-specific hostnames, project names, branch names, or infrastructure paths. If a check needs configuration, read it from the consumer repo (e.g. its `.env` or `CLAUDE.md`), never hardcode it.

See [`skills/README.md`](skills/README.md) for which of the frontmatter fields above are runtime-neutral vs. Claude-Code-specific, and for `skills/repo/SKILL.md` + `commands/repo/*.md` documented as the canonical "one canonical source, thin per-runtime alias" example other repos/runtimes should replicate.

## License

MIT
