- **Branch pruning deletes only the commit that passed the loss check (#1604).**
  `/repo:branches --prune` and `/repo:reset --prune` keep branches that moved,
  are checked out, or are reserved by a rebase or bisect. This includes
  branches scheduled for `rebase --update-refs`. A busy worktree index also
  stops the deletion, including during a branch switch paused in checkout.
  Ordinary deletion keeps the branch when its upstream lookup fails. After
  deleting the reviewed ref, prune locks the vacant branch name during local
  config cleanup to protect a replacement branch's settings. If cleanup
  cannot finish safely, it reports `PARTIAL`.
