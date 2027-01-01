- `install.sh` and `resync-installed.sh` no longer warn that an installed file
  is hidden by `.gitignore` when a `!` rule restores it. A repository that
  ignores `*.md` and re-includes `.claude/**/*.md` got one warning for each
  installed guide, though Git could track every one of them. A file that a
  later rule or an ignored parent directory still hides is reported as before,
  with the rule that hides it. A file name with non-ASCII characters is shown
  as it is on disk instead of in Git's quoted form, and one that holds a line
  break is checked as one file (#1718).
