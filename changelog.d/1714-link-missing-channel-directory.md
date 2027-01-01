- `install.sh --link` now refuses a channel that lacks a directory the run
  links: `commands/repo`, `skills/repo`, or `codex-skills` unless `--no-codex`
  is given. The preview and the run both exit 1, name the missing directory
  and leave the consumer as it was. Over a copy install both used to exit 0,
  and the run removed the copied commands and left a dangling link in their
  place. `--link` and `--global` now make one shared channel check, so the
  `--link` refusal of an unreadable or empty `layout_version` also prints the
  `install.sh --host` command that re-hosts the channel (#1714).
