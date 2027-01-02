- `install.sh` now saves a missing destructive-command guard once when
  `.claude/settings.json` spreads its `PreToolUse` Bash hooks over several
  groups. It used to add the same guard command to every Bash group, and a
  reinstall kept them all. The guard now goes into the first Bash group, by
  the rule the `SessionStart` handoff hook already followed. A guard saved in
  any group still stops the insertion, and duplicates from an earlier install
  are left as they are. A `PreToolUse` value that is an object instead of a
  list is now left unchanged with a warning, where the installer used to
  rewrite it as a list (#1687).
