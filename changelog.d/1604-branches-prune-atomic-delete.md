- **Branch pruning deletes only the commit that passed the loss check (#1604).**
  `/repo:branches --prune` and `/repo:reset --prune` keep branches that moved,
  are checked out, or are reserved by a rebase or bisect. This includes
  branches scheduled for `rebase --update-refs`. It also keeps
  symbolic branch refs, and keeps any branch when a worktree or its operation
  state cannot be fully inspected. Pruning requires exclusive
  worktree access through ref deletion, including while a switch runs its
  post-index hook. Ordinary deletion checks the exact upstream ref and falls
  back to HEAD when that ref is missing. It deletes only if that merge
  target is still unmoved, and it keeps the branch if the delete mode is not
  `-d` or `-D`. After deleting the reviewed ref,
  prune locks the vacant branch name during local config cleanup to protect
  a replacement branch's settings. If cleanup
  cannot finish safely or branch settings survive in a worktree, it reports
  `PARTIAL`.
