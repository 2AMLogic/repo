- When `.claude/settings.json` links to a file inside the checkout,
  `uninstall.sh` now removes Repo Skills hooks from that file and keeps the
  link. Uninstall preserves file permissions, other hooks and unrelated
  settings. It warns and skips broken links and links outside the checkout.
  It removes the hooks before the scripts they run, and stops without removing
  anything if the link changes while it waits for confirmation (#1638).
- Switching a linked install to copy mode follows the same links. If the
  settings file is invalid, or its link is broken or leaves the checkout,
  `install.sh` now stops before it changes the linked install. It used to
  finish and leave the old hooks active (#1638).
