- `install.sh --link` now merges its hooks through a `.claude/settings.json`
  symlink instead of replacing it. Switching a copy install to linked mode left
  a private regular file in the link's place, while the file behind it kept the
  copied hook commands and later edits to it no longer reached Claude Code. The
  file's mode is kept too: a link reset a `0640` or read-only `settings.json`
  to `0600`. A link that leaves the checkout, or points into a copied directory
  the switch removes, is refused before anything changes, and `--dry-run` says
  so (#1710).
