- `install.sh --link` now merges its hooks through a `.claude/settings.json`
  symlink instead of replacing it. Switching a copy install to linked mode left
  a private regular file in the link's place, while the file behind it kept the
  copied hook commands and later edits to it no longer reached Claude Code. The
  file's mode is kept too: a link reset a `0640` or read-only `settings.json`
  to `0600`. Settings that leave the checkout (through `.claude` as well, even
  if they link back into it), that are reached through a link that cannot be
  read, or through a copied directory or Repo Skills link that the run removes or
  points elsewhere, or that share a file the link writes for its own use, such as
  `.repo/install-metadata.json`, are refused before anything changes, and
  `--dry-run` says so. If the file is saved,
  replaced or pointed elsewhere while the links are written, the run stops and
  keeps what is there now. `install.sh` also refuses a target directory whose
  name ends in a newline, and `--link` a symlink to one: it installed into the
  directory of the shorter name (#1710).
