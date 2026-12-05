# Roadmap

Repo Skills is a toolbox of general repository-hygiene and environment commands
(`/repo:<verb>` in Claude Code, `$repo-<verb>` in Codex CLI) plus the installer,
guard hook and installer contract that deliver them into consumer repos.

Status as of 2026-12-05, `main` @ `e4c83b5`, `VERSION` 0.27.11 (tag `v0.27.11`).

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
- **Codex packaging.** Every command is its own native skill and `$repo` is a
  thin router with no `references/` copies (#676; PR #728 merged).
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
- **Dependabot-first organization policy.** All five phases of #638
  (#652-#656) are closed; `policies/default.json` is the canonical source that
  `/repo:org-policy` reads, and a 403 on the policy repository is named as
  access refused rather than surfacing as a raw error (#803, PR #808).
- **Resync and handoff fixes in 0.26.1:** resync from a linked worktree (#793,
  PR #794), handoff preflight hook spellings (#789, PR #791), staging-mode
  guidance in `/repo:update-tools` (#792, PR #795).
- **Release mechanics.** `scripts/version.sh` is the single source of
  `VERSION`; tags are cut on each bump (#669); CI runs the
  installed-surface version-bump gate as a visible, non-required check.
- **Tests.** `pnpm test` runs `hooks/repo/tests/run.sh` on Linux and fails on
  any undelegated suite (#774, PR #776); the full suite also runs on macOS
  with BSD awk/sed and bash 3.2 — the `test-macos` job invokes
  `/bin/bash hooks/repo/tests/run.sh` on `macos-latest` (#805, PR #807).

Known drift: `CHANGELOG.md` has no version heading newer than `0.16.2`;
everything since sits under `Unreleased` (#769, fix in PR #770, held).

## Now

Can start today. Every merge in this repo currently needs a human (see
"Blocked and waiting"), so "start" means build and review, not land.

No open issue is free to pick up: each is claimed (`loom:building`), parked
(`loom:blocked`), operator-held, or already covered by an open PR. In flight:

1. **Claimed issues with a PR open:** #916 (PR #923), #921 (PR #924),
   #922 (PR #925), #906 (PR #910), #913 (PR #918) and #914 (PR #919). All six
   PRs are judge-approved; #918 and #919 sit on a Champion merge-risk hold
   for a guard-hook change. Done when: the PRs merge.
2. **Claimed issues with no PR yet:** #917 and #926. Done when: a PR is open
   for each.
3. **Open PRs filed against Loom issues or with no issue:** #905 (hook
   commands written quoted; approved, on a merge-risk hold), #888 (each `rm`
   operand judged where the `rm` runs; review passing, verdict not posted)
   and #891 (Loom write-confinement port; changes requested, held for the
   operator). Done when: the PRs merge.

## Next

- **First release with a real CHANGELOG section**, once PR #770 merges. Done
  when: `/repo:release` Phase 1.5's version-header check passes on `main` and
  the next bump cuts its own dated heading.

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

- **Merging.** #773: role commands under `.claude/` are git-ignored, so
  automated merge steps cannot run here; it carries a ranked decision block
  (commit the role commands, install them on provision, or merge by hand)
  awaiting the operator. Until it is ruled on, every approved PR waits for a
  human merge.
- **PR #770** (CHANGELOG headings, #769): approved; held for a human merge
  because it changes `.github/workflows/ci.yml`, and conflicting with `main`
  since 2026-11-22.
- **Linked install mode** (#880, PR #884). `INSTALLER-CONTRACT.md` L1-L8 are
  draft, not normative. The reference implementation has changes requested at
  `084f803` (eight blockers, the first being that the copy-to-linked
  conversion deletes consumer files) and is held for the operator after three
  review passes at that head changed nothing.
- **#676**: code complete; the remaining criterion is a live Codex CLI session
  selecting and invoking representative `$repo-<verb>` skills.
- **#638**: code complete; open until the owner-side Mend Renovate App removal
  is recorded.
- **#478**: a live-verification checklist that needs admin on a real GitHub
  organization; no code change proposed.
- **#816**: re-observing the six loom cells that need a full install (C3 and
  C5-C7 last observed 2026-08-06, repo#156; C10 on 2026-09-29, repo#511; C9
  never). Waits on the operator's choice of host: a full loom install builds
  `loom-daemon` and writes host-wide binaries.
- **#565**: obsolete pending the owner closing it. Its remaining acceptance
  criterion is a live VM check of `/repo:remote`, the command PR #766 removed
  on 2026-11-22. #424 is an auto-maintained digest, not work.

Open issues with buildable work and no PR: none. #917 and #926 are claimed
with no PR yet; every other open issue has an open PR, is blocked (#424, #638,
#893, #915) or is operator-held (#676, #478, #565, #816, #773, #908, #911).

## Not planned

- **A canonical remote-execution tool in this repo.** #681 and #680 were
  closed as not planned; `/repo:remote` itself was removed (#765, PR #766).
  [`remote-exec-provenance.md`](remote-exec-provenance.md) remains as a record.
- **Org-specific checks in the commands.** The "Adding a skill" rule in the
  README stands: no hardcoded hostnames, project names or infrastructure
  paths; repo-local behaviour belongs in the consumer repo.
