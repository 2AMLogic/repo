<!-- BEGIN LOOM ORCHESTRATION (AGENTS) -->
This repository uses [Loom](https://github.com/rjwalters/loom) for AI-powered development orchestration (dual-runtime: Claude Code reads `CLAUDE.md`; OpenAI Codex CLI and other AGENTS.md-aware runtimes read this file). See the Loom repository for the full guide (roles, labels, worktrees, configuration). When installed, Loom also writes a locally-substituted copy of the runtime-neutral guide to `.loom/AGENTS.md`.
<!-- END LOOM ORCHESTRATION (AGENTS) -->

## CI red with no job to name (`startup_failure`)

When a Judge meets a red Actions run that created no job, or zero check-runs at
a PR head, follow [`docs/ci-startup-failure.md`](docs/ci-startup-failure.md)
before the generic CI-red or pending procedure. It holds the only sufficient
confirmation of a startup failure, the one bounded whole-run rerun, and the
operator handoff for a refusal.
