# Work Log Archive — 2026-10

Sections moved byte-for-byte from [WORK_LOG.md](../WORK_LOG.md) by `loom-daemon work-docs archive`.

### 2026-10-06
- **PR #563**: fix(repo-remote): pin IMDSv2 hop-limit-1 metadata options on AWS launch
- **Issue #562** (closed): repo-remote: pass --metadata-options HttpTokens=required,HttpPutResponseHopLimit=1 on run-instances (launches IMDSv1 / hop 2 today)
### 2026-10-05
- **PR #561**: feat: launch AWS root volume as gp3 and warn on gp2 roots at reuse
- **PR #558**: followups: attribute filed issues with a requested-by marker (#556)
- **Issue #559** (closed): repo-remote (AWS): root volume launches as gp2 (default) — burst credits drain under sustained builds/tests and the box crawls; launch gp3 and expose REPO_REMOTE_VOLUME_TYPE/IOPS/THROUGHPUT
- **Issue #556** (closed): /repo:followups: write a <!-- loom:requested-by login=… via=… --> marker naming who asked
### 2026-10-03
- **Issue #144** (closed): Guard telemetry review 2026-09-28: all four logged patterns confirmed correct denials (keep flagged)
- **Issue #126** (closed): OPERATOR: bronze (T1) grant decision — 10/10 read since 2026-08-22, all holes closed, item 11 now outstanding
- **PR #555**: fix(guard): single-quoted spans inert in vendored qsplit() (#447)
- **Issue #447** (closed): Upstream the repo#443 single-quoted-span inertness fix to Loom's vendored guard
### 2026-10-02
- **PR #554**: fix: locale-independent 403 assertion in deps alerts test
- **Issue #553** (closed): test-deps-dependabot-alerts.sh: 403 assertion fails under C/unset locale
### 2026-10-01
- **PR #552**: feat: report open Dependabot alerts in deps --check and /repo:all
- **PR #550**: fix(guard): never pair an escaped quote as a span close or opener
- **Issue #551** (closed): deps --check (and /repo:all) does not report open Dependabot security alerts
- **Issue #548** (closed): guard: an escaped \" in a double-quoted span hides a write into the main checkout
