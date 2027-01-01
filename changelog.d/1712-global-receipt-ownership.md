- `install.sh --global` and `uninstall.sh --global` no longer replace or delete
  what sits at `~/.config/repo-skills/global-install.json` when it is not a
  Repo Skills global receipt. The install and its `--dry-run` name the path and
  stop before writing anything. The uninstall warns, lists it as left in place
  and still removes the installer's links. Both commands stop before making
  changes if the receipt changes at the prompt. If they detect a later change,
  they leave the receipt path alone and warn that links or `skills.json` may
  already have changed (#1712).
