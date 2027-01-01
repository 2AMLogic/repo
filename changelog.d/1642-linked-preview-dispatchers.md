- `install.sh --link --dry-run` now lists the dispatchers the run will wire.
  Over a copy install it used to take that install's own guard for another
  tool's and leave the Bash dispatcher out. It also promised a `SessionStart`
  dispatcher for a source that a foreign handoff hook keeps. The
  `.agents/hooks.json` line now follows the same Bash decision. When the run
  would refuse the settings file, the preview says so instead of listing
  writes. The settings a link installs are unchanged (#1642).
