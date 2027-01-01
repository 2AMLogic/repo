- A Codex router (`.agents/skills/repo/SKILL.md`) is no longer published when
  its source body cannot be read or rendered. Resync reports `render failed`
  and keeps the installed router, a reinstall stops before replacing it, and
  `install.sh --host` writes no version tree. Each could previously publish a
  router cut down to its frontmatter and command list, without the Commands
  table or the safety rules. The installer now reports a failed read as one
  instead of as a missing `description`. Older installed updaters are covered
  once their source clone is updated (#1684).
