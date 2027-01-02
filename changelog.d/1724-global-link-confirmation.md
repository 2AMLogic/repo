- `install.sh --global` and `uninstall.sh --global` now stop before writing
  if a link in the preview disappears, changes target, or gets replaced while
  you confirm. They also stop if a new link's path becomes occupied. This
  keeps personal files safe when uninstalling or using `--no-claude` and
  prevents a partial channel switch (#1724).
- `install.sh --global` now refuses before writing when a symlinked directory
  makes two of its links the same path and they need different targets, for
  example when `~/.claude/skills` points at `~/.agents/skills`. It names both
  paths. Turn one surface off with `--no-claude` or `--no-codex`, or give them
  separate directories (#1724).
