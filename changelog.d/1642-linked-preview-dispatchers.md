- `install.sh --link --dry-run` now lists what the run will do to the settings
  file. Both prepare the file with the same code. Over a copy install the
  preview used to take that install's own guard for another tool's and leave
  the Bash dispatcher out. It also promised a `SessionStart` dispatcher for a
  source that a foreign handoff hook keeps, and did not say when a re-link only
  removes dispatchers. The `.agents/hooks.json` line now follows the same Bash
  decision. When the run would refuse the settings file, the preview says so
  instead of listing writes. The preview and the install keep their temporary
  copies private, clean them up on failure or cancellation, and no longer
  prompt when staging read-only settings (#1642).
- `install.sh --link` now stops before it changes anything when a malformed
  hook entry keeps it from removing the entries it replaces. It used to finish
  with the old entries still wired. It also refuses a settings path that is not
  a regular file, such as a FIFO, instead of waiting on it. If the installer
  cannot determine which guard to wire, it stops before replacing the
  existing hooks (#1642).
