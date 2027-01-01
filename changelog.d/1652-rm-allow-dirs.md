- The Bash guard now reads and normalizes `guards.rmAllowDirs` at most once
  per request, even when `rm` has many targets. It still checks each target
  separately and picks up configuration edits on the next request (#1652).
