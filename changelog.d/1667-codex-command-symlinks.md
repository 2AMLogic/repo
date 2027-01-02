- `install.sh` now skips symlinked `.agents/skills/repo-<verb>` directories
  and lists them as skipped in `--dry-run`. Installing a command can no longer
  create or overwrite `SKILL.md` in another checkout through such a link, even
  one that replaces the directory while the install is running (#1667).
