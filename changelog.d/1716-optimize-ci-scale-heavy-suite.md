- `/repo:optimize-ci` now scales the `heavy-default-branch-suite` estimate to
  the workflow's true run count when `--runs` caps the sample, as it does for
  every other measured estimate. On a busy repository the finding and
  `summary.estMinutesSavedTotal` were far too low, which also lowered the
  repository's rank in `--all-repos`. The `alternatives` and the daily rate
  keep the sample's own figures. An estimate that is `not measured` no longer
  has `scaled xN` on its evidence line (#1716).
