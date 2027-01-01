- When `.claude/settings.json` links to a file inside the checkout,
  `uninstall.sh` now removes Repo Skills hooks from that file and keeps the
  link. Uninstall preserves file permissions, other hooks and unrelated
  settings. It warns and skips broken links and links outside the checkout.
  It removes the hooks before the scripts they run. If it cannot read the
  settings or the path changes during confirmation, it keeps the scripts
  in place so you can retry (#1638).
- When switching from linked to copy mode, `install.sh` prepares the guard
  and handoff hooks together. The linked install stays intact if the
  settings link is broken or leaves the checkout, the hooks cannot be
  merged, or the settings change during preparation (#1638).
