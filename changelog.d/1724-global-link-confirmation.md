- `install.sh --global` and `uninstall.sh --global` now stop before writing
  if a link in the preview disappears, changes target, or gets replaced while
  you confirm. They also stop if a new link's path becomes occupied. This
  keeps personal files safe when uninstalling or using `--no-claude` and
  prevents a partial channel switch (#1724).
