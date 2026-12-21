# docs/

Design, review and operations records for this repository. These are deliberate
records, not user documentation, and they are **not installed** into consumer
repos (`docs/` is outside the installed surface). Usage documentation lives in
the top-level [`README.md`](../README.md) and in `commands/` / `skills/`.

| Record | Purpose | Issue | Status |
| --- | --- | --- | --- |
| [`guard-confinement-review.md`](guard-confinement-review.md) | Owner review of the gf180-opamp evidence handoff: classifies 29 inert synthetic cases against the canonical destructive-command guard (`hooks/repo/guard-destructive.sh`). A review record only; it authorizes no guard, hook, settings or CI change. | #692 | Historical (point-in-time review) |
| [`remote-exec-provenance.md`](remote-exec-provenance.md) | Requirement → owner → gap map for remote-execution provenance (SHA pinning, dirty-tree refusal, output stamping) across `/repo:remote` and 2run. | #681 | Historical (October 2026 design record) |
| [`ROADMAP.md`](ROADMAP.md) | Where the repo stands and what comes next (Now / Next / Later, blocked items, non-goals), with the done-criterion, blocker or open question stated for each item. | n/a | Current (as of 2026-12-21) |
| [`ci-startup-failure.md`](ci-startup-failure.md) | Runbook for a GitHub Actions run that ends `startup_failure` before creating jobs: the only sufficient confirmation, one bounded whole-run rerun, the operator handoff, and the evidence to collect when it recurs. | #1135 | Current (runbook, as of 2026-12-07) |

Status meanings: **current** records still track live work; **historical**
records describe a past point in time and are kept for reference.
