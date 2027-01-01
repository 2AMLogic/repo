- Re-linking or switching to copy mode now preserves `--no-guard` when the
  `mode` value in `.repo/install-metadata.json` starts on a new line. A copy
  install removes the linked metadata so `resync-installed.sh --dry-run`
  reports edits to the copied files (#1664).
- Install and uninstall no longer treat a `mode` of `"linked\n"` in
  `.repo/install-metadata.json` as `"linked"`, so they leave that file in
  place. A `guardHook` of `"disabled\n"` no longer disables the guard (#1664).
