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

### Recovering a consumed VERSION bump

A bump made on a PR branch can be consumed while the PR waits for review:
another PR lands the same bump on `main` first, and once this branch is
updated from `main`, its `VERSION` equals the base's again. The branch still
changes installed behavior, so the CI job
`consumer-visible changes require a VERSION bump` goes red —
`installed surface changed without a VERSION bump` once the values are equal, or
`VERSION was a downgrade` while the branch is still behind `main`. The bump
already in the branch's history does not count: the check compares the
branch's `VERSION` with the base's (#1107).

**In this repo the PR branch carries the bump, so the repair is a new bump on
the PR branch.** Vendored Loom text that forbids that — “never hand-bump
`VERSION`” in `.loom/roles/doctor.md`, the `version.sh bump` prohibition and the
`superseded (#7743)` conflict note in `.loom/roles/judge-merge-conflicts.md`, and the
`Fix: NEVER run './scripts/version.sh bump'` hint from
`.loom/scripts/version-check-gate.sh` — was written for Loom's own `defaults/`
release policy (loom#7743), where a post-merge workflow bumps on `main` and a
`--forbid-bump` CI check rejects a PR-side bump. Neither exists here:
`scripts/check-installed-surface-version-bump.sh` has no `--forbid-bump` mode,
and `.github/workflows/tag-version.yml` only tags a `VERSION` a PR already
bumped. When that red check is the finding, Doctor applies the procedure below
in a normal treatment pass, Judge cites it when routing the finding or applies
it when its own branch update consumes the bump, and a Builder that meets the
case in its own pre-push update applies it before pushing.

**Two checks, two questions.** Only a red `consumer-visible changes require a
VERSION bump` establishes that a bump is due: the branch changes a watched path
and its `VERSION` is not above the base's. The version-sync gate,
`.loom/scripts/version-check-gate.sh`, runs locally (`create-pr.sh` and the
roles' branch-update recipes), not in CI, and asks whether `VERSION` and
`package.json` agree on disk. Its `BLOCKER:`/`Fix:` output is repaired by
making the two files agree on the version the branch is meant to carry — its
own, when that is above the base's; otherwise the base's — and by itself never
calls for a bump. Its passing says nothing about a bump being due or committed.

**Procedure**, on the PR branch, after `git fetch origin main`:

1. Confirm a consumed bump, not a missing exemption. The PR changes installed
   behavior under `commands/`, `skills/`, `hooks/`, `lib/`, `install.sh`,
   `uninstall.sh`, `scripts/repo/` or `policies/`, and the base's `VERSION`
   (`git show origin/main:VERSION`) is equal to or higher than the branch's. A
   branch whose `VERSION` is already above the base's passes the check and
   needs no new bump; a watched change that does not alter installed behavior
   needs the marker above, not a bump.
2. Update the branch from `main` with the role's own branch-update recipe (the
   strategy `loom-daemon branch-update strategy` reports) and finish the merge
   or rebase completely. Resolve a `VERSION` or `package.json` conflict to the
   higher value: the base's when `main` has moved past the branch, the branch's
   own when it is still ahead. Do not take that recipe's push yet — steps 3
   to 6 run between its update and its push. `scripts/version.sh` only stages
   its files while a merge, rebase or cherry-pick is in progress, so a bump
   made mid-update is not a committed bump.
3. Put the PR's own pending changelog entry back under `## Unreleased` if the
   update left it under a version `main` has already released — the heading
   the branch's bump cut, which `main` then released with other entries. Keep
   every entry `main` brought under its released heading. Left alone, the
   entry sits in the changelog under a version that does not contain it and
   the new heading is cut empty.
4. Bump at the level the PR intended: `./scripts/version.sh bump patch` for a
   consumed patch bump, `minor` or `major` when that was the PR's release.
   Leave `--tag` off: tags are cut by `.github/workflows/tag-version.yml` when
   the bump lands on `main`.
5. Verify the version commit: `git show --stat HEAD` lists `VERSION`,
   `package.json` and `CHANGELOG.md`, and the PR's entry sits under the new
   version in `CHANGELOG.md`.
6. Run both checks, then push through the normal role workflow — its lease
   pinning, discard guard and review gates are unchanged, and the push re-runs
   CI on the new head: `./.loom/scripts/version-check-gate.sh`, then
   `PR_BODY='' ./scripts/check-installed-surface-version-bump.sh --base origin/main --head HEAD`
   (CI diffs the PR's base and head the same way), which should print
   `VERSION was bumped`.

**A one-release documentation offset is expected, not a defect (#1231).**
`scripts/version.sh bump` cuts `## Unreleased` as it stands when the bump
runs, so a PR-side bump absorbs only the entries already there. An entry `main`
adds under `## Unreleased` afterwards, and which the branch then merges in,
stays under `## Unreleased` above the branch's own new heading, and the next
bump documents it under the next release. The release that tags the branch's
`VERSION` therefore carries that change in its tree but not in its notes, by
one release. No gate reports this (`scripts/version.sh check`,
`scripts/check-changelog-version.sh` and
`scripts/check-installed-surface-version-bump.sh` all pass), and Judges and
Doctors do not request a changelog move for it.

This is not step 3's case, and step 3 still applies unchanged to that case. The
two differ in whose entry it is and where it sits: step 3 is about the PR's
*own* entry sitting under a heading `main` has *already released*, where it is
documented in no release at all. An entry `main` brought stays where `main`
put it; the PR's own entry never goes under a released heading.

## CI red with no job to name (`startup_failure`)

When a Judge meets a red Actions run that created no job, or zero check-runs at
a PR head, follow [`docs/ci-startup-failure.md`](docs/ci-startup-failure.md)
before the generic CI-red or pending procedure. It holds the only sufficient
confirmation of a startup failure, the one bounded whole-run rerun, and the
operator handoff for a refusal.
