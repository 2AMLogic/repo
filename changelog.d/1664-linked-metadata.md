- Re-linking or switching to copy mode now preserves `--no-guard` when the
  `mode` value in `.repo/install-metadata.json` starts on a new line. A copy
  install removes the linked metadata so `resync-installed.sh --dry-run`
  reports edits to the copied files (#1664).
- Uninstall no longer treats a `mode` of `"linked\n"` in
  `.repo/install-metadata.json` as `"linked"`, so it leaves that file in place.
  A `guardHook` of `"disabled\n"` no longer disables the guard (#1664).
- Install, re-link and uninstall now stop and name `.repo/install-metadata.json`
  when it exists but is not a file holding exactly one JSON object. Nothing is
  changed until it is repaired. Without `jq`, copy installs and uninstall accept
  any file in which they find a `mode` value (#1664).
- Uninstall also stops when `.repo/install-metadata.json` holds any `mode` other
  than `"linked"`, no links are left and `.claude/skills/repo/install-metadata.json`
  lacks the `version`, `commit` and `layout_version` a copy install writes.
  Before, it deleted the real directories a linked consumer keeps at those
  paths (#1664).
- Reinstalling over damaged copy-mode metadata still repairs it, and now prints
  a warning with the guard policy it found there (#1664).
