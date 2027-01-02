- Resync now preserves the original install date shown by `/repo:help` when
  migrating a legacy copy install's `installed_at` timestamp from
  `install-metadata.json` to `.install-local.json` (#1644).
- On macOS without `jq`, resync now respects `--skills` selections and
  leaves the guard hook uninstalled when another tool provides it (#1653).
