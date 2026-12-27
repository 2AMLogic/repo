# Branch audit — deletion (step 5c)

The deletion block for the branches that passed the permanent-loss check,
with the checks `git branch` made on its own and the block makes itself.
`/repo:branches --prune` (and `/repo:reset --prune`, which delegates to it)
run it once per SAFE record, after confirmation.

## The block

Run this in one call per SAFE record, with its step 1 branch assignment, its
original `<branch-sha>`, and the `<delete-flag>` for its tag (`-d` for
`no unique commits`, `-D` for a `landed` tag).

```bash
ref="refs/heads/$branch"
if ! current_tip=$(git show-ref --verify --hash "$ref") ||
   [ "$current_tip" != "<branch-sha>" ]; then
  echo "KEEP $branch: unverifiable: branch tip changed or could not be read" >&2
  exit 1
fi
# `git update-ref` deletes without the checks `git branch` makes itself, so make them here.
if ! worktrees=$(git worktree list --porcelain); then
  echo "KEEP $branch: unverifiable: git worktree list failed" >&2
  exit 1
fi
if grep -qxF "branch $ref" <<< "$worktrees"; then
  echo "KEEP $branch: checked out in a worktree" >&2
  exit 1
fi
if ! common=$(git rev-parse --git-common-dir) || [ -z "$common" ] ||
   ! common=$(CDPATH= cd "$common" && pwd -P); then
  echo "KEEP $branch: unverifiable: cannot locate the common git dir" >&2
  exit 1
fi
for head_name in "$common/rebase-merge/head-name" "$common/rebase-apply/head-name" \
                 "$common"/worktrees/*/rebase-merge/head-name \
                 "$common"/worktrees/*/rebase-apply/head-name; do
  if [ "$(cat "$head_name" 2>/dev/null)" = "$ref" ]; then
    echo "KEEP $branch: a rebase on it is in progress in a worktree" >&2
    exit 1
  fi
done
for bisect_start in "$common/BISECT_START" "$common"/worktrees/*/BISECT_START; do
  case "$(cat "$bisect_start" 2>/dev/null)" in
    "$branch" | "$ref")
      echo "KEEP $branch: a bisect on it is in progress in a worktree" >&2
      exit 1 ;;
  esac
done
if [ "<delete-flag>" = -d ]; then
  upstream=$(git for-each-ref --format='%(upstream)' "$ref")
  merged_into=
  if [ -n "$upstream" ]; then
    merged_into=$(git rev-parse --verify --quiet "$upstream^{commit}") || merged_into=
  fi
  if [ -z "$merged_into" ]; then
    merged_into=$(git rev-parse --verify --quiet 'HEAD^{commit}') || {
      echo "KEEP $branch: unverifiable: -d compares against the upstream or HEAD, and neither resolves to a commit" >&2
      exit 1
    }
  fi
  if ! git merge-base --is-ancestor "<branch-sha>" "$merged_into"; then
    echo "KEEP $branch: not merged into ${upstream:-HEAD}, which -d requires" >&2
    exit 1
  fi
fi
if ! delete_error=$(git update-ref --no-deref -d "$ref" "<branch-sha>" 2>&1); then
  echo "KEEP $branch: unverifiable: branch tip changed before the deletion ($delete_error)" >&2
  exit 1
fi
# `git branch` removed the branch.<name> config section with the ref.
if ! git config --remove-section "branch.$branch" 2>/dev/null &&
   grep -qF "branch.$branch." <<< "$(git config --list)"; then
  echo "DELETED $branch (was <branch-sha>), but its branch.$branch config could not be removed" >&2
fi
echo "DELETED $branch (was <branch-sha>)"
```

A changed or missing ref invalidates the verdict: report KEEP, and rerun the
loss check from the resolver before any later attempt. The deletion is itself
the last guard: `git update-ref --no-deref -d` takes the reviewed
`<branch-sha>` as the ref's expected value and deletes `refs/heads/$branch`
only while it still holds exactly that commit, under one lock. A writer that
moved the ref after the `show-ref` above — forward, back, or away — makes the
deletion fail, and the branch stays at the new commit. The by-name
`git branch -d` or `-D -- <name>` the block used to end in deleted whatever
the name pointed at, so a commit added between the tip read and the delete
went with the branch; do not go back to it.

## What `git branch` checked implicitly

`git update-ref` performs none of the checks `git branch` made implicitly, so
the block makes each one itself, and each one keeps the branch:

- **Checked out in any worktree** — `branch refs/heads/<name>` in
  `git worktree list --porcelain` covers the main and every linked worktree.
  A worktree list that fails is `unverifiable`, never "not checked out".
- **A rebase or bisect in progress on it, in any worktree** — the state lives
  in each worktree's own git dir (`rebase-merge/head-name`,
  `rebase-apply/head-name`, `BISECT_START`), which the worktree listing above
  does not report: the main worktree's is the common git dir itself, a linked
  worktree's is `worktrees/<id>/` under it.
- **For `-d`, merged** — exactly what `git branch -d` required: the tip must
  be reachable from the branch's upstream where one is configured and
  resolves, otherwise from `HEAD`. A `landed` tag's `-D` skips this check,
  as it always did.
- **The `branch.<name>.*` config section** — `git branch` removed it with the
  ref; the block removes it after the deletion, and a refused deletion leaves
  the section as it is.

One window remains, and it cannot cost commits: between the worktree and
rebase/bisect reads and the deletion, another process can check the branch out
or start a rebase on it, which `update-ref` does not see. The ref's *value*
cannot change undetected, so the branch still holds only the commit step 5
cleared; what may be left is a worktree whose `HEAD` names a branch that no
longer exists. Report that worktree if it turns up, and KEEP a branch with an active
writer until that writer is finished.

## Reading a `-d` refusal

> **`git branch -d` is not the classifier — and `-D` is not the fix.**
> On a squash-merging repo `-d` refuses *every* landed branch, because squashing
> makes the branch's original commits unreachable from `<default>` forever. Git's
> hint text on that refusal literally suggests re-running with `-D`, and taking
> the hint is the inverse failure: `-D` ignores merge state entirely and deletes
> genuinely unmerged work just as happily. One refuses everything, the other
> refuses nothing; **neither can tell "landed" from "lost"** — that is what step 5
> is for. Escalate to `-D` only for a branch step 5 tagged `landed (...)`. If the
> tag is `unique work` or `unverifiable`, the `-d` refusal is correct: leave the
> branch alone and let a human look at it. The block gives a `no unique commits`
> branch the same refusal when its tip is reachable from neither its upstream
> nor `HEAD` — that is `git branch -d`'s own answer, the branch stays, and `-D`
> is not the answer for it either.
