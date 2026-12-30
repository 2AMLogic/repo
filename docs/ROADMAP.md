# Roadmap

Repo Skills is a toolbox of general repository-hygiene and environment commands
(`/repo:<verb>` in Claude Code, `$repo-<verb>` in Codex CLI) plus the installer,
guard hook and installer contract that deliver them into consumer repos.

Status as of 2026-12-21, `main` @ `4cee8b0`, `VERSION` 0.29.36 (tag `v0.29.36`).

The label-by-label queue is [`WORK_PLAN.md`](../WORK_PLAN.md) and the merge
history is [`WORK_LOG.md`](../WORK_LOG.md); both are generated, not repeated here.

## Where it stands

Done and evidenced on `main`:

- **23 commands** in `commands/repo/*.md`, each listed in the README Skills
  table and in `skills/repo/SKILL.md`; the tables are checked against disk by
  `commands/repo/tests/test-skill-commands-table.sh` and
  `test-readme-layout-block.sh`.
- **`/repo:remote` is removed (#765, PR #766 merged 2026-11-22).** The cloud
  dev-box command, its headless `repo-remote.sh` entry point, the root
  `Dockerfile` and `docker-build.yml` and the `test-repo-remote.sh` and
  `test-json-escape-parity.sh` suites are deleted, with no replacement or
  shim. `install.sh` and `resync-installed.sh` retire the command's installed
  files by name, and retired-file cleanup verifies ownership first
  (#890, PR #892).
- **Installer contract C1-C10** (`INSTALLER-CONTRACT.md`) is normative and this
  repo's own column of its conformance table is verified on every test run
  (`commands/repo/tests/test-installer-contract.sh`); `install.sh` and
  `uninstall.sh` match bare and double-quoted guard-hook entries in consumers'
  `settings.json` (#798, PR #800).
  The 2026-11-14 checks covered every anvil and squad cell and loom's C1, C2,
  C4 and C8. The final update for #804 on 2026-11-19 reconfirmed squad's C4
  and recorded that loom's C9 had never been observed.
- **Linked install mode** (#880, PR #884 merged 2026-12-08). `install.sh --host`
  stages an immutable version tree and `install.sh --link` points a consumer at
  it through directory symlinks. `INSTALLER-CONTRACT.md` L1-L8 are implemented
  here and remain draft for the other tools.
- **Codex packaging.** Every command is its own native skill and `$repo` is a
  thin router (#676; PR #728 merged). The router's `references/` directory
  holds the shared reference guides from `skills/repo/references/`, not
  per-command copies.
- **Destructive-command guard** (`hooks/repo/guard-destructive.sh`). The owner
  review of an external evidence set is recorded in
  [`guard-confinement-review.md`](guard-confinement-review.md). Merged since
  0.26.11:
  - Primary-checkout mutation protection and its behavioural suite ported
    from Loom (PR #900).
  - `guards.gitReadTree` tier toggle, `ask` by default and `deny` for headless
    autonomous consumers (PR #898).
  - File-write heredocs masked, the denial floor kept when awk fails and two
    false-asks stopped (PR #885); Loom masking, `--body @path`, heredoc
    capture, continuation, `sed -i` and config-tier fixes ported (PR #894).
  - Proven worktree paths resolved in force-operation checks (PR #887).
  - Main-checkout lookups no longer depend on an inherited `CDPATH`
    (#907, PR #912).
  - Exported `GIT_CONFIG_*` config pairs no longer make a worktree recovery
    ask (#909, PR #920).
- **Rust guard engine (opt-in).** `install.sh --guard-engine=rust` downloads the
  `loom-guard` release pinned in `lib/guard-engine.sh` and installs it at
  `.claude/skills/repo/bin/loom-guard`. Installing it changes nothing on its
  own: `REPO_GUARD_ENGINE` or `guards.engine` selects `rust` or `shadow`
  (`bash`, the default, undoes it, in copy and linked installs alike), and the
  flag is not persisted. The bash guard answers whenever the selected binary
  differs from the pinned release or gives no completed verdict. A failed Rust
  download or verification still leaves Bash installed and wired. It stays the default and the authority (README, "Rust
  guard engine (opt-in)"; #1628).
- **Dependabot-first organization policy.** All five phases of #638
  (#652-#656) are closed; `policies/default.json` is the canonical source that
  `/repo:org-policy` reads, and a 403 on the policy repository is named as
  access refused rather than surfacing as a raw error (#803, PR #808).
- **Resync and handoff fixes in 0.26.1:** resync from a linked worktree (#793,
  PR #794), handoff preflight hook spellings (#789, PR #791), staging-mode
  guidance in `/repo:update-tools` (#792, PR #795).
- **Release mechanics.** `scripts/version.sh` is the single source of
  `VERSION`; tags are cut on each bump (#669) and so is the CHANGELOG's dated
  heading (#769, PR #770 merged 2026-12-06), which
  `scripts/check-changelog-version.sh` checks against `VERSION`. Releases are
  cut on main (#1427): `scripts/cut-release.sh`, run by `tag-version.yml`
  after every merge, bumps for an installed-surface change and folds the
  pending `changelog.d/` entries under the new heading. CI runs the
  installed-surface gate's `--forbid-bump` verdict on pull requests as a
  visible, non-required check.
- **Tests.** `pnpm test` runs `hooks/repo/tests/run.sh` on Linux and fails on
  any undelegated suite (#774, PR #776); the full suite also runs on macOS
  with BSD awk/sed and bash 3.2 — the `test-macos` job invokes
  `/bin/bash hooks/repo/tests/run.sh` on `macos-latest` (#805, PR #807).
- **Worker merges.** Approved PRs are merged by the fleet App through
  `merge-pr.sh` (PR #1420, merged 2026-12-21, is one). #773 closed on
  2026-12-06: its premise, that no worker can merge here, was stale. A hold
  now belongs to the individual PR, not the repo (see "Blocked and waiting").

## Now

Can start today. The item-by-item list is not kept here: it changes daily, and
`WORK_PLAN.md` is regenerated on each Guide pass. Its "In Progress" section
names the claimed issues and its "Approved (Awaiting Merge)" section the
reviewed PRs, each marked `*(held …)*` when it waits on a hold.

On the status date the work in flight is mostly bash guard fixes (the
primary-checkout rule, worktree write confinement and the catastrophic-command
anchors), installer and resync fixes, and release and CI-measurement fixes.
Separate from the fixes, the Antigravity surface is in flight: a hook bridge
(#1143, PR #1154), approved and on the merge-risk hold below, and a split of
`/repo:update-tools` under Antigravity's size cap awaiting approval (#1248).

## Next

- **The Rust guard engine replaces the bash guard.** The README states the
  direction in "Rust guard engine (opt-in)": the bash guard is being replaced
  by `loom-guard`, a Rust guard shared with Loom, and until it passes shadow
  mode bash stays the default and the authority. On 2026-12-10 the operator
  closed #1118 and #1182 as superseded by that replacement. #1628 tracks the
  switch; `loom-guard` 0.2.0 does not pass
  ([comparison](guard-shadow-comparison.md)). Done when: the comparison shows no
  verdict weaker than bash, `guards.engine` unset selects `rust`, and each
  parked guard issue has been run against what ships.

## Later

- **Should the test check become required?** #73 decided against a required
  status check for a solo-operator repo and recorded that any future enabler
  must use classic branch protection, not a ruleset (comment above the `test`
  job in `.github/workflows/ci.yml`). Question first: have collaborators
  joined?
- **A linter.** `package.json`'s `lint` script is a placeholder. Question
  first: which shell linter and which baseline of existing findings is
  acceptable, given the suite's bash 3.2 portability constraint?

## Blocked and waiting

Each entry waits on something only a human can do; none has work a Builder
can pick up.

- **Merge-risk holds.** Champion's merge-risk policy holds a PR that changes
  the guard hook or the installer and updater for a human merge decision. The
  held PRs are listed in the auto-maintained digest #424 and, marked
  `*(held …)*`, under "Approved (Awaiting Merge)" in `WORK_PLAN.md`. Waits on:
  the operator's merge release for each held PR.
- **#638**: code complete; open until the owner-controlled Mend Renovate App
  removal is recorded (operator ruling of 2026-10-16).
- **#478**: a live-verification checklist that needs admin on a real GitHub
  organization; no code change proposed. Waits on the next real organization
  onboarding (operator ruling of 2026-10-12, reaffirmed 2026-12-06).

## Not planned

- **A canonical remote-execution tool in this repo.** #681 and #680 were
  closed as not planned; `/repo:remote` itself was removed (#765, PR #766).
  [`remote-exec-provenance.md`](remote-exec-provenance.md) remains as a record.
- **Org-specific checks in the commands.** The "Adding a skill" rule in the
  README stands: no hardcoded hostnames, project names or infrastructure
  paths; repo-local behaviour belongs in the consumer repo.
