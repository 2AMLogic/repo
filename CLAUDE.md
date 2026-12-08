<!-- BEGIN LOOM ORCHESTRATION -->
This repository uses [Loom](https://github.com/rjwalters/loom) for AI-powered development orchestration — see the Loom repository for the full guide (roles, labels, worktrees, configuration). When installed, Loom also writes a locally-substituted copy of that guide to `.loom/CLAUDE.md`.
<!-- END LOOM ORCHESTRATION -->

## Contributing: VERSION is the release on `main`

`install.sh` copies `commands/`, `skills/`, `hooks/`, `lib/`, `install.sh`,
`uninstall.sh`, and `scripts/repo/` (into `.claude/skills/repo/scripts/`) into
every consumer repo, and every "am I current?" check a consumer runs
(`install-metadata.json`, `/repo:update-tools`, downstream compute-drift
tooling) compares against `VERSION`. That signal is only honest if `VERSION`
moves whenever this surface does. The canonical `policies/` directory also
counts as a consumer-visible surface: `/repo:org-policy` reads it from GitHub
when deploying organization preferences.

**Before opening a PR, ask: does this change touch the installed surface
above?**
- **Yes, and it changes installed behavior** → bump the version:
  `./scripts/version.sh bump patch` (or `minor`/`major` for a larger change).
- **Yes, but it does not change installed behavior** (a comment, a test-only
  edit, a typo fix) → add this exact marker instead of bumping:
  `<!-- loom:no-surface-change -->`. Where it sits decides what it covers:
  - **A commit message** exempts only the watched paths that commit changes.
    Every commit with a watched change needs its own marker: one marked commit
    does not cover a neighbour's unmarked installed change, even in the same
    file. A merge commit needs one only when its conflict resolution itself
    changes a watched path; a clean merge does not.
  - **The PR body** declares the whole PR. It is read on `pull_request` runs
    only: a merge-group run carries no PR body, so there only commit markers
    count.
  - A watched change that no commit on the branch made — because `main` moved
    ahead and the branch has not merged it — cannot be attributed to any
    marker. Merge `main` into the branch, or bump.
- **No** (e.g. only `.loom/`, docs, or tests outside the installed surface) →
  nothing to do.

CI enforces this via `scripts/check-installed-surface-version-bump.sh`, run as
the `consumer-visible changes require a VERSION bump` job — a thin local
wrapper around the same contract as the vendored
`.loom/scripts/check-defaults-version-bump.sh` (loom's own `defaults/` gate,
loom#5874), scoped to this repo's actual installed surface since it has no
`defaults/` tree. This check is a visible, non-required status — see the
comment above the `test` job in `.github/workflows/ci.yml` for why (issue
#73) — so a red run is a strong signal to fix, not a hard merge block.

## CI red with no job to name (`startup_failure`)

When a Judge meets a red Actions run that created no job, or zero check-runs at
a PR head, follow [`docs/ci-startup-failure.md`](docs/ci-startup-failure.md)
before the generic CI-red or pending procedure. It holds the only sufficient
confirmation of a startup failure, the one bounded whole-run rerun, and the
operator handoff for a refusal.
