- Re-linking or switching to copy mode now preserves `--no-guard` when the
  `mode` value in `.repo/install-metadata.json` starts on a new line. A copy
  install removes the linked metadata so `resync-installed.sh --dry-run`
  reports edits to the copied files (#1664).
