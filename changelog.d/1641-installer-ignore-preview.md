- `install.sh --dry-run` now lists only pending root `.gitignore` entries for
  copy and dev installs. The preview marks rules that depend on a successful
  Rust guard install, a Git check after removing symlinks, or Git objects
  missing from a partial clone, which a dry run no longer fetches (#1641).
