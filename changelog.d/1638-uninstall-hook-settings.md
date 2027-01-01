- When `.claude/settings.json` links to a file inside the checkout,
  `uninstall.sh` now removes Repo Skills hooks from that file and keeps the
  link. Uninstall preserves file permissions, other hooks and unrelated
  settings. It warns and skips broken links and links outside the checkout.
  It removes the hooks before the scripts they run, and stops without removing
  anything if the settings path changes during confirmation (#1638).
- When switching from linked to copy mode, `install.sh` prepares the guard
  and handoff hooks together. If the settings link is broken or leaves the
  checkout, or the hooks cannot be merged, the linked install stays intact
  (#1638).
