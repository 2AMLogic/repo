- When `.claude/settings.json` links to a file inside the checkout,
  `uninstall.sh` now removes Repo Skills hooks from that file and keeps the
  link. Uninstall preserves file permissions, other hooks and unrelated
  settings. It warns and skips broken links and links outside the checkout.
  It removes the hooks before the scripts they run. If it cannot read or
  write the settings, or they change while it runs, it keeps your edit and
  the scripts so you can retry (#1638).
- When switching from linked to copy mode, `install.sh` prepares the guard
  and handoff hooks together. The linked install stays intact if the
  settings link is broken or leaves the checkout, the hooks cannot be
  merged, or the settings change during preparation (#1638).
- A copy install now writes the guard and handoff hooks in one step. It
  exits with an error if it cannot write them or the settings change while
  it prepares them, and leaves the settings as they are. Before, it could
  report success with the hooks in a file that was no longer in use (#1638).
