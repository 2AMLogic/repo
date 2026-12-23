<!-- BEGIN LOOM ORCHESTRATION -->
This repository uses [Loom](https://github.com/rjwalters/loom) for AI-powered development orchestration — see the Loom repository for the full guide (roles, labels, worktrees, configuration). When installed, Loom also writes a locally-substituted copy of that guide to `.loom/CLAUDE.md`.
<!-- END LOOM ORCHESTRATION -->

## Contributing: releases are cut on `main`

`install.sh` copies `commands/`, `skills/`, `hooks/`, `lib/`, `install.sh`,
`uninstall.sh`, and `scripts/repo/` (into `.claude/skills/repo/scripts/`) into
every consumer repo, and every "am I current?" check a consumer runs
(`install-metadata.json`, `/repo:update-tools`, downstream compute-drift
tooling) compares against `VERSION`. That signal is only honest if `VERSION`
moves whenever this surface does. The canonical `policies/` directory also
counts as a consumer-visible surface: `/repo:org-policy` reads it from GitHub
when deploying organization preferences.

`VERSION` therefore moves on `main`, once per change that needs one. A pull
request never edits `VERSION`, `package.json`'s `version` or `CHANGELOG.md`.
Those were the three files every surface PR used to edit, so each merge took
the next version number and left every other open surface PR conflicting with
`main`, in need of a new bump, a CI run and a review (#1427 reverses #387).
After a merge, `.github/workflows/tag-version.yml` runs
`scripts/cut-release.sh`: it judges each merge on `main` since the last
release, and for one that moved the installed surface without a
no-surface-change marker it runs `scripts/version.sh bump`, folds the pending
changelog entries under the new heading, tags the release commit and publishes
the release. A release that could not be tagged or published is completed by
the next run, before that run cuts anything newer.

**Before opening a PR, ask: does this change touch the installed surface
above?**
- **Yes, and it changes installed behavior** → add the changelog entry as its
  own file: `changelog.d/<issue-or-PR-number>-<slug>.md`, holding the
  bullet(s) exactly as they should read in `CHANGELOG.md`. The next release
  folds every pending file under its new heading, in file-name order, and
  deletes it. That release is a patch unless a pending file asks for more:
  name it `<name>.minor.md` or `<name>.major.md`, and the highest request wins.
  Put nothing else in `changelog.d/`, not even a `.gitkeep`: any other entry
  stops the release.
- **Yes, but it does not change installed behavior** (a comment, a test-only
  edit, a typo fix) → add this exact marker, which tells the release cut that
  the merge needs no `VERSION`: `<!-- loom:no-surface-change -->`. It counts
  only on a line of its own, without quotes and outside a code block: a
  sentence that mentions it declares nothing. Where it sits decides what it
  covers:
  - **A commit message** exempts only the watched paths that commit changes.
    Every commit with a watched change needs its own marker: one marked commit
    does not cover a neighbour's unmarked installed change, even in the same
    file. A merge commit needs one only when its conflict resolution itself
    changes a watched path; a clean merge does not.
  - **The PR body** declares the whole PR. Only the release cut reads it: it
    fetches the merged PR's body from the forge, so a marker that lives only
    there still holds on `main`. No CI job reads it, so a commit message is
    the surer place.
- **No** (e.g. only `.loom/`, docs, or tests outside the installed surface) →
  nothing to do.

CI enforces the PR side with
`scripts/check-installed-surface-version-bump.sh --forbid-bump`, run as the
`PR does not change VERSION (releases are cut on main)` job: it fails a PR
whose own commits change the version value of `VERSION` or `package.json`.
This check is a visible, non-required status — see the comment above the
`test` job in `.github/workflows/ci.yml` for why (issue #73) — so a red run
is a strong signal to fix, not a hard merge block.

**When it is red**, first move the branch's own entry out of `CHANGELOG.md`
into its `changelog.d/` file. Then give the release files back the values the
branch started from:

```bash
git fetch origin main
base="$(git merge-base origin/main HEAD)"
git checkout "$base" -- VERSION CHANGELOG.md
./scripts/version.sh set "$(git show "$base:VERSION")" --no-commit
git add changelog.d
git commit -m "chore: leave the release to main"
```

`version.sh set` writes only the `version` field of `package.json`, so the
branch's other edits there stay. If the branch also corrects older text in
`CHANGELOG.md`, leave that file out of the `git checkout` and delete only the
entry and the heading the branch added. Do not take the files from
`origin/main`: that drops the branch's other `package.json` edits, and once
`main` has released again its values differ from the ones the check compares
with, so it stays red. `main`'s newer values arrive when `main` is merged in.

**Do not run `./scripts/version.sh bump` on a PR branch.** It is what
`scripts/cut-release.sh` runs on `main`. The version-sync gate
(`.loom/scripts/version-check-gate.sh`, run locally by `create-pr.sh` and the
roles' branch-update recipes) asks only whether `VERSION` and `package.json`
agree on disk; a PR carries `main`'s values for both, so its verdict says
nothing about a release.

## CI red with no job to name (`startup_failure`)

When a Judge meets a red Actions run that created no job, or zero check-runs at
a PR head, follow [`docs/ci-startup-failure.md`](docs/ci-startup-failure.md)
before the generic CI-red or pending procedure. It holds the only sufficient
confirmation of a startup failure, the one bounded whole-run rerun, and the
operator handoff for a refusal.
