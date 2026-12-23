<!-- BEGIN LOOM ORCHESTRATION (AGENTS) -->
This repository uses [Loom](https://github.com/rjwalters/loom) for AI-powered development orchestration (dual-runtime: Claude Code reads `CLAUDE.md`; OpenAI Codex CLI and other AGENTS.md-aware runtimes read this file). See the Loom repository for the full guide (roles, labels, worktrees, configuration). When installed, Loom also writes a locally-substituted copy of the runtime-neutral guide to `.loom/AGENTS.md`.
<!-- END LOOM ORCHESTRATION (AGENTS) -->

## Releases in this repo

A pull request does not bump `VERSION` or edit `CHANGELOG.md`. Releases are cut
on `main`: after a merge changes the installed surface, CI
(`.github/workflows/tag-version.yml`) bumps `VERSION`, folds the pending
`changelog.d/` entries into `CHANGELOG.md`, tags and releases. A PR leaves its
changelog entry in `changelog.d/<issue-or-PR-number>-<slug>.md` and marks a
watched change that does not alter installed behavior with
`<!-- loom:no-surface-change -->` on a line of its own; a PR that changes a
version value fails the `PR does not change VERSION` check. The full rule,
including release levels and the repair for a red check, is in
[CLAUDE.md, "Contributing: releases are cut on main"](CLAUDE.md#contributing-releases-are-cut-on-main).

## CI red with no job to name (`startup_failure`)

When a Judge meets a red Actions run that created no job, or zero check-runs at
a PR head, follow [`docs/ci-startup-failure.md`](docs/ci-startup-failure.md)
before the generic CI-red or pending procedure. It holds the only sufficient
confirmation of a startup failure, the one bounded whole-run rerun, and the
operator handoff for a refusal.
