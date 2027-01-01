- When `.claude/settings.json` links to a file inside the checkout,
  `uninstall.sh` now removes Repo Skills hooks from that file and keeps the
  link. Uninstall preserves file permissions, other hooks and unrelated
  settings. It warns and skips broken links and links outside the checkout
  (#1638).
