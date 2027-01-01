- `install.sh` removes temporary copies of `.bashrc` and `.zshrc` after the
  shell wrapper preview, even when the preview fails or you decline the
  wrappers. Each real edit still creates a backup and reports its path (#1633).
