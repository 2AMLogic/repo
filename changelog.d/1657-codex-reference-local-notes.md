- Re-running `install.sh` or `resync-installed.sh` no longer deletes your own
  files from `.agents/skills/repo/references/`. The one-time cleanup of the
  command copies that releases before 0.26.0 installed there removed every
  Markdown file or symlink that was not a current guide, hidden ones included.
  It now removes only the 24 file names those releases installed, such as
  `tidy.md`. A file you edited at one of those names still needs a pin (#1657).
