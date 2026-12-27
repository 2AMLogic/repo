# Branch audit — deletion (step 5c)

`/repo:branches --prune` and `/repo:reset --prune` use this block to delete
branches that passed the permanent-loss check.

## The block

Run this in one call per SAFE record, with its step 1 branch assignment, its
original `<branch-sha>`, and the `<delete-flag>` for its tag (`-d` for
`no unique commits`, `-D` for a `landed` tag).

```bash
(
  keep_branch() {
    printf 'KEEP %s: %s\n' "$branch" "$1" >&2
    exit 1
  }

  ref="refs/heads/$branch"
  if ! current_tip=$(git show-ref --verify --hash "$ref") ||
     [ "$current_tip" != "<branch-sha>" ]; then
    keep_branch 'unverifiable: branch tip changed or could not be read'
  fi
  if ! common=$(git rev-parse --git-common-dir) || [ -z "$common" ] ||
     ! common=$(CDPATH= cd "$common" && pwd -P); then
    keep_branch 'unverifiable: cannot locate the common git dir'
  fi
  scratch=$(mktemp -d "${TMPDIR:-/tmp}/repo-branch-prune.XXXXXX") ||
    keep_branch 'unverifiable: cannot create a temporary directory'
  lock_token=${scratch##*/}
  index_locks=()
  release_prune_locks() {
    for lock in ${index_locks[@]+"${index_locks[@]}"}; do
      if [ -f "$lock" ] && [ ! -L "$lock" ] &&
         IFS= read -r lock_owner < "$lock" && [ "$lock_owner" = "$lock_token" ]; then
        rm -f -- "$lock"
      fi
    done
    rm -f -- "$scratch/ref-lock"
    rmdir "$scratch"
  }
  trap release_prune_locks EXIT
  trap 'exit 1' HUP INT TERM

  # A switch can hold the index lock before it publishes the new HEAD.
  gitdirs=("$common" "$common"/worktrees/*)
  for gitdir in "${gitdirs[@]}"; do
    [ -d "$gitdir" ] || continue
    lock="$gitdir/index.lock"
    if [ -e "$lock" ] || [ -L "$lock" ] ||
       ! (set -o noclobber; printf '%s\n' "$lock_token" > "$lock") 2>/dev/null; then
      keep_branch 'unverifiable: a worktree index is locked or could not be locked'
    fi
    index_locks+=("$lock")
  done
  worktrees=$(git worktree list --porcelain) ||
    keep_branch 'unverifiable: git worktree list failed'
  if grep -qxF "branch $ref" <<< "$worktrees"; then
    keep_branch 'checked out in a worktree'
  fi
  for gitdir in "${gitdirs[@]}"; do
    for state in rebase-merge/head-name rebase-apply/head-name rebase-merge/update-refs BISECT_START; do
      file="$gitdir/$state"
      [ -e "$file" ] || [ -L "$file" ] || continue
      contents=$(cat "$file") || keep_branch "unverifiable: cannot read worktree state ($state)"
      case "$state" in
        rebase-merge/update-refs)
          if grep -qxF "$ref" <<< "$contents"; then
            keep_branch 'a rebase will update it in a worktree'
          fi ;;
        BISECT_START)
          if [ "$contents" = "$branch" ] || [ "$contents" = "$ref" ]; then
            keep_branch 'a bisect on it is in progress in a worktree'
          fi ;;
        *)
          [ "$contents" != "$ref" ] || keep_branch 'a rebase on it is in progress in a worktree' ;;
      esac
    done
  done

  if [ '<delete-flag>' = -d ]; then
    upstream=$(git for-each-ref --format='%(upstream)' -- "$ref") ||
      keep_branch 'unverifiable: upstream lookup failed'
    merged_into=
    if [ -n "$upstream" ]; then
      merged_into=$(git rev-parse --verify --quiet "$upstream^{commit}") || merged_into=
    fi
    if [ -z "$merged_into" ]; then
      merged_into=$(git rev-parse --verify --quiet 'HEAD^{commit}') ||
        keep_branch 'unverifiable: -d compares against the upstream or HEAD, and neither resolves to a commit'
    fi
    git merge-base --is-ancestor "<branch-sha>" "$merged_into" ||
      keep_branch "not merged into ${upstream:-HEAD}, which -d requires"
  fi
  if ! delete_error=$(git update-ref --no-deref -d "$ref" '<branch-sha>' 2>&1); then
    keep_branch "unverifiable: could not delete the reviewed branch tip ($delete_error)"
  fi

  remove_branch_section() {
    config_keys=$(git config --local --no-includes --name-only --list) || return 1
    while IFS= read -r key; do
      if [ "${key%.*}" = "branch.$branch" ]; then
        git config --local --remove-section "branch.$branch"
        return $?
      fi
    done <<< "$config_keys"
  }

  clean_deleted_branch_config() (
    # Keep the name locked with a prepared verification of an absent ref.
    mkfifo "$scratch/ref-lock" || return 1
    exec 4< <(git update-ref --stdin < "$scratch/ref-lock")
    exec 3> "$scratch/ref-lock" || return 1
    printf 'start\noption no-deref\nverify %s\nprepare\n' "$ref" >&3 || return 1
    IFS= read -r response <&4 && [ "$response" = 'start: ok' ] &&
      IFS= read -r response <&4 && [ "$response" = 'prepare: ok' ] || return 1

    cleanup_status=0
    remove_branch_section || cleanup_status=$?
    printf 'abort\n' >&3 && IFS= read -r response <&4 && [ "$response" = 'abort: ok' ] || return 1
    return "$cleanup_status"
  )

  if ! clean_deleted_branch_config; then
    printf 'PARTIAL %s: deleted reviewed ref (was %s). Branch config cleanup could not finish safely.\n' \
      "$branch" '<branch-sha>' >&2
    exit 2
  fi
  printf 'DELETED %s (was %s)\n' "$branch" '<branch-sha>'
)
```

A changed or missing ref invalidates the verdict. Report KEEP and rerun the
loss check from the resolver before any later attempt. `git update-ref
--no-deref -d` compares the ref with `<branch-sha>` under the same lock it uses
to delete it. A move to a different commit before deletion leaves that commit
and its ref in place.

## Worktree, merge and config checks

- The block holds the existing worktrees' index locks through the worktree scan
  and ref deletion. A busy index keeps the branch, including when `git switch`
  is paused in a checkout filter and has yet to update `HEAD`.
- The worktree inventory identifies checked-out branches. Each worktree's Git
  directory records its rebase branch (`rebase-merge/head-name` or
  `rebase-apply/head-name`), pending `rebase --update-refs` targets
  (`rebase-merge/update-refs`), and bisect branch (`BISECT_START`). All of these
  reserve their branches.
- For `-d`, the tip must be reachable from the configured upstream, or from
  `HEAD` when no upstream resolves. A failed upstream query keeps the branch.
- After deletion, a prepared `git update-ref` verification locks the ref name
  while it is absent. The block removes local `branch.<name>.*` settings under
  that lock. If the name has been reused or cleanup fails, report `PARTIAL`
  (exit 2) so the operator sees that the reviewed ref was deleted and cleanup
  could not finish safely.

Run pruning while other worktree operations are idle. A command that has
resolved the branch but is paused outside the index-lock phase, or a worktree
created during the scan, can still race the deletion and leave a `HEAD`
pointing at the missing branch.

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
