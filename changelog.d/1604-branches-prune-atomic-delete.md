- **`/repo:branches --prune` (also reached through `/repo:reset --prune`) no
  longer deletes a branch under a stale verdict (#1604).** The deletion block
  read the tip with `git show-ref` and then ran `git branch -d/-D -- <name>`,
  which deletes by name: a commit added to the branch between the two went
  with it. The block now ends in `git update-ref --no-deref -d
  refs/heads/<name> <reviewed sha>`, which refuses unless the ref still holds
  the commit step 5 cleared, and it makes the checks `git branch` ran on its
  own: a branch checked out in any worktree, a rebase or bisect in progress on
  it in any worktree, `-d`'s merge requirement (against the branch's upstream
  where one resolves, otherwise `HEAD`), and removal of the
  `branch.<name>.*` config section after the deletion. A branch with an
  unchanged tip and a SAFE verdict is still deleted; a moved or missing one
  reports KEEP and stays at its new commit. To keep the generated
  `repo-branches` skill under the 24,000-byte `/skill` preload cap, the
  block, the `-d`/`-D` guidance and their explanation now live in
  `skills/repo/references/branches-deletion.md`, which step 5c names on both
  installs ("Read before running this step"), as arm 4b names the commit
  lookup; the permanent-loss check and `## Safety Rules` stay inline.
  `test-branches-loss-check.sh` adds a `git` on PATH that moves the ref at the
  deleting command and asserts that the branch survives, for both `-d` and
  `-D`.
