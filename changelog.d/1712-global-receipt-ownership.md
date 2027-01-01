- `install.sh --global` and `uninstall.sh --global` no longer replace or delete
  what sits at `~/.config/repo-skills/global-install.json` when it is not a
  Repo Skills global receipt. The install and its `--dry-run` name the path and
  stop before writing anything. The uninstall warns, lists it as left in place
  and still removes the installer's links. Both also stop, before writing or
  removing anything, when the receipt changes while the confirmation prompt is
  up (#1712).
