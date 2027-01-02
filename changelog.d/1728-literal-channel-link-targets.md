- `install.sh` and `uninstall.sh` no longer treat a symlink you created as a
  Repo Skills channel link when its target is a channel path followed by a
  newline. Linked install refuses it, and uninstall and copy install leave it
  in place (#1728).
