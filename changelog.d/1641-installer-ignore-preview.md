- `install.sh --dry-run` now lists only pending root `.gitignore` entries for
  copy and dev installs. The preview marks rules that depend on a successful
  Rust guard install or a Git check after removing symlinks (#1641).
