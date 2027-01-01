- `/repo:scrub --forks` now finds detached copies with backslashes in their
  descriptions or non-ASCII text in a description or README fingerprint.
  JSON reports preserve control characters in paths, and failed fork listings
  show the error from `gh`. `warn-before-private` exits 2 if it cannot save the
  fork list before a visibility change (#1711).
