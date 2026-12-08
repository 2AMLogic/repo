# CI startup failure: a run that ended before creating jobs

Runbook for the Judge in this repository, for a GitHub Actions run at a PR head
that ended `startup_failure` having created no job. It does not replace
`judge-ci-red.md` (a finished run with a named test) or the pending procedure in
`judge.md`; it is the path to take when the red has no job to name. Filed as
#1135 after the 2026-12-07 incident: nine runs on nine unrelated branches in
19:14–19:29 UTC, six `CI` and three `CodeQL`.

**Load when** `judge-ci-red.md` step 2 finds no job for a red `run_id`, or when
the pending procedure's zero-check-run test prints `0` for the head.

## Why this is its own case

- **Nothing to name.** A `startup_failure` run is decided before any job
  exists, so `judge-ci-red.md` step 2 has no test or step to report and
  `--log-failed` has nothing to read.
- **The pending fallback does not reach it.** The zero-check-run fallback in
  `judge.md` ("When CI is Pending") requires `mergeStateStatus` not `CLEAN`.
  CI here is deliberately not a required check (`.github/workflows/ci.yml`,
  issue #73), so a head with no check-run reads `CLEAN` (#1092 at `a66173c0`,
  2026-12-07) and the fallback does not fire. Where it fires, it ends in
  `update-branch`: a new head, and the review just completed is void.
- **The head cannot go green on its own.** On 2026-12-07 GitHub refused to
  re-run the `CodeQL` run of #1092 in place (`forbidden: This workflow run
  cannot be retried`, run 47899734635). With no path to follow, that PR cost
  two Judge passes, a CI-failing verdict and a Doctor pass that pushed a new
  head.

So: confirm from the Actions API, re-run the reviewed commit once, and give a
refusal to the operator rather than to the Doctor, who can only push a new head.

## 1. Match the latest runs to the current head

Plain `gh` reads, never a cached one: a verdict is gated on what they return.

```bash
head="$(gh pr view <number> --json headRefOid --jq .headRefOid)"
gh api "repos/{owner}/{repo}/actions/runs?head_sha=${head}&per_page=100" \
  | jq -r --arg head "$head" --argjson pr <number> '
    .workflow_runs
    | map(select(.head_sha == $head
        and ((.pull_requests | map(.number) | index($pr) != null)
             or ((.pull_requests | length) == 0
                 and .head_branch == "refs/pull/\($pr)/head"))))
    | group_by([.path, .event]) | map(max_by([.created_at, .id]))
    | .[] | [.name, .path, .event, .status, (.conclusion // "-"),
             ("attempt " + (.run_attempt | tostring)), (.id | tostring), .html_url] | @tsv'
```

One row per workflow and event: its latest run at that head **for this PR**. Two
PRs can share a commit, so a run is kept only when its `pull_requests` lists this
PR, or when that list is empty and `head_branch` is `refs/pull/<number>/head`
(the dynamic CodeQL run: #923's has an empty list). Any other row, including one
that lists only another PR, is ambiguous and is left out of automatic retries.
An older run at the same head (superseded, cancelled) is not read.

## 2. Confirm each `startup_failure` row

```bash
gh api "repos/{owner}/{repo}/actions/runs/<run_id>" \
  --jq '{status, conclusion, attempt: .run_attempt, head_sha, html_url}'
gh api "repos/{owner}/{repo}/actions/runs/<run_id>/attempts/<attempt>/jobs?per_page=100" \
  --jq .total_count
```

`<attempt>` is the `attempt` the first request printed. Do not use
`jobs?filter=latest`: a retry that starts between the two reads would pair
attempt 1's conclusion with attempt 2's job count.

A run is a **confirmed startup failure** only when all three hold:

1. `status` is `completed`;
2. `conclusion` is `startup_failure`;
3. the attempt-scoped jobs request exits `0` and prints `0`: zero jobs for the
   recorded attempt.

Missing checks, unreadable responses and unavailable logs are not evidence,
alone or together:

| Reading | Why it is not enough |
|---|---|
| A missing check: `commits/<sha>/check-runs` prints `total_count` `0`, `wait-checks` prints `LOOM-CHECKS-NONE`, a context never reported | The same reading comes from a run still queued (#1128: `CodeQL` queued for an hour, no `CI` run) and from a head with no run at all |
| An unreadable response: a non-zero `gh api`, HTTP 401/403/404/429, a timeout | `gh run view <run_id> --json jobs` answered `HTTP 401: Bad credentials` in the session that judged the incident, while `gh api` on the same endpoint succeeded. Unreadable is not zero |
| An unavailable log (`--log-failed`) | Also unavailable for a run in progress, or to a credential without log access |

With no confirmed run, leave this runbook: the ordinary pending or
environment-gap path, and no rerun request.

## 3. Decide

A confirmed run **qualifies for the one retry** when it is on attempt `1` and
the diff does not edit **that run's own workflow file** (a PR that edits the
file can stop its own workflow from starting). The test is per run, not per
directory: compare the run's `path` (printed in step 1) with the files the diff
touches. An edit to a different workflow file does not remove the retry, and a
`dynamic/…` path (the default-setup CodeQL run) can never match a repository
file, so that run always passes this test:

```bash
run_path="<path from step 1>"; run_file="${run_path%%@*}"   # drop any @ref suffix
files="$(gh api "repos/{owner}/{repo}/pulls/<number>/files" --paginate \
  --jq '.[] | .filename, (.previous_filename // empty)')" || echo "lookup failed"
printf '%s\n' "$files" | grep -Fx -- "$run_file"   # output: the run's own workflow file is in the diff
```

A failed lookup is not "no match": see the table. A rename counts through
`previous_filename`.

| Reading at the head | Action |
|---|---|
| A job ran and a test or step failed | Not this case: `judge-ci-red.md`, with the test or step named |
| The latest run of a workflow is `queued` or `in_progress` | Not this case: ordinary pending. A queued run has not failed to start |
| Jobs response unreadable, or only a missing check | Not this case: ordinary pending or environment gap; no rerun request |
| Confirmed, attempt `1`, the run's own workflow file is not in the diff (including a `dynamic/…` path, or an edit to another workflow file) | Qualifies: step 4 |
| Confirmed, but the diff edits the run's own workflow file | No retry: the red may be the PR's own. Without a specific diagnostic or a diagnosed failed job or step, an edited filename alone is no finding and gives the author nothing to fix: leave it unattributed and take step 6. With one, it is a workflow defect: CI-failing verdict naming the diagnostic, for the Doctor |
| The changed-files lookup failed | Applicability unknown: no retry, no attribution; ordinary pending or environment gap |
| Confirmed on attempt `2` or later | The retry is spent: step 6 |

Every row ends the same way: approval needs the normal checks green on the
reviewed head, through `post-verdict.sh`. A head with a confirmed startup
failure has not been exercised, whatever `wait-checks` printed. A diagnosed job
or step failure on another workflow of the same head is still the ordinary
CI-failing verdict (`judge-ci-red.md` step 5) and does not wait on this runbook.

## 4. Record, then re-run the reviewed commit once

For each qualifying run, in this order:

1. **Recheck the head and the run.** `gh pr view <number> --json headRefOid --jq .headRefOid`
   must still equal the head the runs were matched to. If it moved, stop: those
   runs belong to a head no longer under review, and the new head gets its own.
   Re-read the run: it must still be `completed`, `startup_failure` and on the
   recorded attempt. Otherwise a retry is already in flight: stop.
2. **Read the run's recorded disposition, then record on the incident tracker,
   before the request.** The tracker is #1135 while it exists; look it up by
   number, since a title search misses it (it returned `[]` while #1135 was
   `OPEN`). If it is closed, comment on its successor, linked from it. If it is
   closed and no comment on it links a successor, or the number resolves to
   nothing, file a new tracker, then comment the new number on #1135 (when that
   number resolves) so later passes find it from the number they already have.
   Search by title is not the lookup, and a second tracker splits the refusal
   history that enforces the retry limit. Before any request, find this run id on the tracker:
   a recorded request or refusal sets the budget (step 4.4).

   ```bash
   gh issue view 1135 --json number,state,comments
   ./.loom/scripts/post-comment.sh <tracker> --body-file -      # a comment on it
   ./.loom/scripts/create-issue.sh --label loom:triage --body-file <scratch file> \
     --title "ci startup failure: Actions runs end startup_failure before creating jobs"
   ```

   Record the PR, the head SHA, the workflow name, the run URL and the attempt,
   with "attempt 1, whole-run rerun requested by Judge".
3. **Request one whole-run retry:** `loom-daemon forge rerun <run_id>`. No
   `--failed`: the run has no failed job to re-run, and on 2026-12-07 the
   `--failed` request on run 47899734635 was refused with the same 403 as the
   whole-run one.
4. **Record the sentinel on the tracker**, then branch on it:

   | Sentinel | Action |
   |---|---|
   | `LOOM-RERUN-OK <run> <id>` | Retry queued. Post the Judge note, release as pending, wait for the checks |
   | `LOOM-RERUN-DENIED rate-limit …` or `secondary-rate-limit …` | Refused before anything was queued, so the retry is unspent. Record it and release as pending. A later pass may send exactly one more request for this run, after reading the tracker (`ci-refusals-reference.md`: once more later, never in a loop). A second refusal of any class is final |
   | Any other `LOOM-RERUN-DENIED`, or `LOOM-RERUN-ERROR …` | Final, unless a re-read of the run shows `queued`, `in_progress` or an attempt above `1`: a retry already in flight, which counts as `OK`. Otherwise step 6 |

The budget is one accepted retry per run. Nothing here loops.

The Judge note after an accepted retry, one line per run:

```bash
./.loom/scripts/post-comment.sh <number> --pr --body-file - <<'EOF'
CI startup failure: `<workflow>` run <run_id> ended `startup_failure` with no jobs (attempt 1, head `<sha>`): <run url>.
Tracker: #<tracker>. Whole-run rerun requested via `loom-daemon forge rerun <run_id>`.
<!-- loom:judge-note -->
EOF
```

The marker is required: an unmarked comment reads as a human comment newer than
the review start and refuses your own approval (#13222). Then release exactly as
"When CI is Pending" does, with no end-state label; `loom:review-requested`
stays:

```bash
gh pr edit <number> --remove-label "loom:reviewing"
loom-daemon lease pr release <number> --role judge \
  --watch-pid "${LOOM_AGENT_SESSION_PID:-${CLAUDE_PID:-$PPID}}" --skip-reason ci-pending
```

## 5. The pass after an accepted retry

The retried run is attempt `2` or later of the same `run_id` at the same head.
Start from the ordinary procedures:

- `wait-checks` is `GREEN`: continue the review, and approve only through
  `post-verdict.sh`.
- A job ran and failed: `judge-ci-red.md`, naming the test or step. That red is
  the PR's.
- Red again, the run `completed / startup_failure` and jobs `0`: confirmed by
  step 2, and the retry is spent. Step 6. No second request and no
  `update-branch`.

## 6. Operator handoff

When a refusal is final (step 4), or a later attempt again failed before
creating jobs (step 5). The red is not the PR's, so `loom:changes-requested` is
wrong: it routes to the Doctor, who can only push a new head. `loom:operator`
is a hold no role acts on, so nothing retries again or updates the branch until
a human removes it (`.loom/docs/label-state-machine.md`, "The three holds").

1. **One comment on the PR**, naming the step and the evidence:

   ```text
   Operator reason: outward-facing — GitHub will not re-run `<workflow>` run <run_id> at head `<sha>`; a fresh `pull_request` event is needed, and automation must not produce it.

   Routing to the operator: produce a fresh `pull_request` event for head `<sha>`, or move the head and let the PR be reviewed again.

   - PR #<number>, head `<sha>`
   - Run: <run url> — attempt <N>, `completed / startup_failure`, jobs `total_count` 0
   - Base branch: `<base>`; affected context: `<check context name>`; required: yes / no / unreadable
   - Retry: `loom-daemon forge rerun <run_id>` → <sentinel, verbatim>    (or: attempt <N>, again `startup_failure`, jobs 0)
   - Tracker: #<tracker>

   No retry is repeated and the branch is not updated for this head. The PR is not approved until the checks pass on a reviewed head.
   <!-- loom:judge-note -->
   ```

   For `LOOM-RERUN-DENIED permission (needs actions:write)` the step is the
   grant: `Operator reason: credential/access — …`, naming the permission. The
   incident record on #1135 names closing and reopening the PR as the way to
   keep the head; that was not measured.
2. **Hold the PR:**
   `gh pr edit <number> --add-label "loom:operator" --remove-label "loom:reviewing"`.
   `loom:review-requested` stays; no `loom:pr`, `loom:changes-requested` or
   `loom:ci-failure`.
3. **Release the lease** as on any stand-down:
   `loom-daemon lease pr release <number> --role judge --watch-pid "${LOOM_AGENT_SESSION_PID:-${CLAUDE_PID:-$PPID}}"`.
4. **Record the handoff on the tracker.**

## 7. When it recurs across unrelated heads

The tracker already records other PRs, or one listing shows `startup_failure`
on unrelated branches. Collect the evidence and read the configuration before
attributing the cause:

```bash
gh api "repos/{owner}/{repo}/actions/runs?per_page=100&created=<start>..<end>" \
  | jq -r '.workflow_runs[] | [.path, .event, .head_branch, (.conclusion // .status),
             (.run_attempt | tostring), .created_at, (.id | tostring)] | @tsv'
gh api "repos/{owner}/{repo}/actions/workflows" --jq '.workflows[] | [.name, .path, .state] | @tsv'
gh api "repos/{owner}/{repo}/rulesets" --jq '[.[] | {name, enforcement}]'
gh api "repos/{owner}/{repo}/rules/branches/<base>" \
  --jq '[.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context]'
gh api "repos/{owner}/{repo}/branches/<base>/protection/required_status_checks" --jq .contexts
```

- **Per affected workflow:** its name and `path` (a repository file under
  `.github/workflows/`, or a `dynamic/…` default-setup run), its event, the run
  ids and URLs, the window, and how many runs in the window created jobs against
  how many did not. The same workflow completing `success` on other heads inside
  or beside the window shows that it starts.
- **Actions configuration:** whether each affected workflow is still `active`.
- **Required contexts:** which contexts the base requires. A context can differ
  from the workflow's display name, so record the context itself. The ruleset
  listing gives only a name and enforcement; the effective
  `required_status_checks` rules for the base branch (second call above) are what
  apply. The classic protection read
  answered `403 Resource not accessible by integration` on the fleet credential
  (2026-12-07). Record "unreadable", never "none required".

A repository-side finding (a workflow file that does not start, a default setup
no longer listed, a required context no workflow reports) is this repository's
own change: record it on the tracker and file it as an issue. With none, the
cause stays **unverified**: a run with no job has no startup diagnostics, and "a
GitHub-side transient" is a hypothesis, not a finding.

## Walk-throughs: the 2026-12-07 records

The readings are those recorded on #1135. Steps 1 and 2 were run again against
the API on 2026-12-07 between 20:20 and 20:30 UTC, with the same result.

**#923 at `ce9505328c375adfe9661a585ab61947f06216bd`: both entry points.** The
commit's `check-runs` printed `total_count` `0`, and `wait-checks --settle-red`
on the SHA printed `LOOM-CHECKS-RED ce950532… CI,CodeQL`. Step 1 returned two
rows, each `completed`, `startup_failure`, attempt `1`, jobs `total_count` `0`:

| Workflow | `path` | Run |
|---|---|---|
| `CI` | `.github/workflows/ci.yml` | https://github.com/2AMLogic/repo/actions/runs/47900369662 |
| `CodeQL` | `dynamic/github-code-scanning/codeql` | https://github.com/2AMLogic/repo/actions/runs/47900091642 |

Neither is on a later attempt, and the PR touched no workflow file: two
qualifying runs. Record both on the tracker, then `loom-daemon forge rerun
47900369662` and `loom-daemon forge rerun 47900091642`. The PR's head has since
moved, so a Judge entering today stops at step 4.1.

**#1092 at `a66173c0e5eb72b0987d8d5317e3804f48176da6`: a mixed head.**
`mergeStateStatus` was `CLEAN` with zero check-runs. Step 1 returned `CodeQL`
run https://github.com/2AMLogic/repo/actions/runs/47899734635 (`completed`,
`startup_failure`, attempt `1`, jobs `0`) and `CI` run
https://github.com/2AMLogic/repo/actions/runs/47899740735, `queued` since
19:14:34 UTC. One qualifying run, so one request: `loom-daemon forge rerun
47899734635`. The queued `CI` run is ordinary pending. That request was refused
`LOOM-RERUN-DENIED rate-limit`; the one a later pass sent, `LOOM-RERUN-DENIED
forbidden HTTP 403 …: forbidden: This workflow run cannot be retried`. The
second is final: step 6, the handoff, and no branch update.

## Not changed here

GitHub's own cause; workflow YAML, CodeQL setup, rulesets and required checks;
daemon behavior; and the ordinary failed-job, cancellation and
pending-without-evidence procedures. The `judge.md` fallback is Loom's file,
not this repository's to edit.
