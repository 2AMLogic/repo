<!-- BEGIN LOOM ORCHESTRATION (AGENTS) -->
This repository uses [Loom](https://github.com/rjwalters/loom) for AI-powered development orchestration (dual-runtime: Claude Code reads `CLAUDE.md`; OpenAI Codex CLI and other AGENTS.md-aware runtimes read this file). See the Loom repository for the full guide (roles, labels, worktrees, configuration). When installed, Loom also writes a locally-substituted copy of the runtime-neutral guide to `.loom/AGENTS.md`.
<!-- END LOOM ORCHESTRATION (AGENTS) -->

## VERSION recovery in this repo

A PR in this repo carries its own `VERSION` bump. When the CI job
`consumer-visible changes require a VERSION bump`
(`scripts/check-installed-surface-version-bump.sh`) is red after `main`
advanced, `main` may already hold this branch's bump. For that case the
vendored Loom rule against a hand-bump on a PR branch (loom#7743) does not
apply: it describes Loom's own `defaults/` release policy, and here no
post-merge workflow bumps and nothing rejects a PR-side bump. Doctor and
Judge follow the recovery procedure in
[CLAUDE.md, "Recovering a consumed VERSION bump"](CLAUDE.md#recovering-a-consumed-version-bump):
update the branch from `main` first and finish the merge or rebase, put
the branch's pending changelog entry back under `## Unreleased`, run
`./scripts/version.sh bump patch` without `--tag`, verify the version
commit, run both checks, then push through the normal role workflow. A red
version-sync gate (`.loom/scripts/version-check-gate.sh`) alone is not a
reason to bump.

## CI red with no job to name (`startup_failure`)

When a Judge meets a red Actions run that created no job, or zero check-runs at
a PR head, follow [`docs/ci-startup-failure.md`](docs/ci-startup-failure.md)
before the generic CI-red or pending procedure. It holds the only sufficient
confirmation of a startup failure, the one bounded whole-run rerun, and the
operator handoff for a refusal.
