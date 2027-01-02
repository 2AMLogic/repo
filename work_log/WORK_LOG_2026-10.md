# Work Log Archive — 2026-10

Sections moved byte-for-byte from [WORK_LOG.md](../WORK_LOG.md) by `loom-daemon work-docs archive`.

### 2026-10-31
- **PR #724**: fix: skip SQL DDL scan of heredoc bodies fed to inert consumers
- **Issue #721** (closed): guards.sqlDdl blocks a gh comment or issue body whose prose contains a DDL phrase; match only commands that can execute SQL

### 2026-10-29
- **PR #677**: feat(codex): install each command as its own repo-<verb> skill
### 2026-10-23
- **PR #672**: fix(install): warn on legacy .agents mirror and ignore its sidecar
- **Issue #670** (closed): Installing over a legacy .agents mirror layout gives a non-canonical tree and leaves .install-local.json un-ignored
- **PR #714**: fix(security): pin patched Node workflow runtimes
- **Issue #713** (closed): Pin workflow Node runtime to October security releases

### 2026-10-22
- **Issue #681** (closed): Adopt one canonical remote-exec with provenance-by-construction (2run?) — retire hand-managed box clones
- **Issue #680** (closed): remote-run: refuse dirty tracked tree + record/stamp the synced HEAD SHA (remote-exec provenance)

### 2026-10-21
- **PR #709**: feat: opt-in Rust toolchain in AWS box user-data
- **Issue #708** (closed): repo-remote: bake Rust/cargo (or a prebuilt 2run) into the fit-box bootstrap so on-box 2run install works (retire onbox_2run:off)

### 2026-10-20
- **PR #701**: feat: deny Bash writes into peer worktrees under a valid LOOM_WORKTREE_PATH pin
- **Issue #694** (closed): guard: Bash writes into another agent's linked worktree are allowed (gf180-opamp #214 cases F1/F2)
- **PR #700**: feat: confine mkdir/touch/ln/install writes into the main checkout
- **Issue #693** (closed): guard: mkdir into the main checkout is not a write-confinement idiom (gf180-opamp #214 case E5)
- **PR #689**: chore(deps): bump actions/checkout from 4 to 7 in the github-actions group across 1 directory
- **PR #698**: feat: record HEAD sha and dirty flag on the box in /repo:remote step 5
- **PR #695**: docs: record owner review of guard-confinement evidence cases
- **PR #679**: docs(gitignore): explain tracked files matching an ignore rule
- **Issue #697** (closed): /repo:remote step 5: record SHA on the box, opt-in refuse dirty tracked tree
- **Issue #692** (closed): Review dated guard-confinement evidence and owner-specific cases from gf180-opamp #214
- **Issue #678** (closed): audit/gitignore: 'tracked files match an ignore rule' advice recommends dropping rules that only hide new untracked files
- **PR #686**: docs(update-tools): use Loom's recognized resync commit subject for Loom updates
- **Issue #683** (closed): update-tools: the Loom commit subject it prescribes isn't recognized by Loom's resync guard, so later resyncs block pristine files

### 2026-10-19
- **PR #690**: fix(guard): inert git-search and jq string args no longer trip DELETE-without-WHERE (#688)
- **PR #682**: docs: add remote-exec provenance requirement/owner/gap map
- **Issue #688** (closed): Guard: DELETE-without-WHERE scan denies inert git-search and jq string arguments

### 2026-10-18
- **PR #687**: chore(loom): resync vendored Loom to v0.19.1180

### 2026-10-16
- **PR #667**: fix(install): rewrite a symlinked CLAUDE.md through the link, not over it

### 2026-10-15
- **PR #671**: feat: tag and release each VERSION bump on main, record tag in install metadata
- **Issue #669** (closed): VERSION has moved to 0.24.x but there are no tags or releases since v0.16.1
- **PR #665**: repo-remote: REPO_REMOTE_NAME overrides the box name
- **Issue #664** (closed): repo-remote: allow overriding the box NAME (REPO_REMOTE_NAME / --name) so one checkout can drive a second dedicated box (e.g. a fit box separate from the build/test box)

### 2026-10-14
- **PR #662**: chore: bump version to 0.24.0 for Dependabot default flip (#654)
- **PR #661**: docs: Dependabot-first commands and docs flip (#656)
- **PR #660**: feat(org-policy): Renovate only behind explicit opt-in (#655)
- **Issue #656** (closed): Dependabot default 4/5: commands and docs flip to Dependabot-first (#638)
- **Issue #655** (closed): Dependabot default 3/5: repo-org-policy.py stops publishing Renovate by default (#638)
- **Issue #654** (closed): Dependabot default 5/5: VERSION bump for provider default flip (#638)
- **Issue #636** (closed): /repo:deps: Renovate setup must end active — detect Mend Silent mode (no Dependency Dashboard) and request mode=full
- **Issue #622** (closed): Finish Dependabot→Renovate migration: disable Dependabot PR generation
- **PR #658**: Dependabot default 2/5: Dependabot validator + CI job (#638)
- **PR #657**: Dependabot default 1/5: policy model (provider=dependabot, cooldown) (#638)
- **Issue #653** (closed): Dependabot default 2/5: Dependabot validator + CI job (#638)
- **Issue #652** (closed): Dependabot default 1/5: policy model (provider=dependabot, cooldown) (#638)

### 2026-10-13
- **Issue #140** (closed): README: embed the fleet burndown chart (one line)
- **PR #651**: fix(guard): anchor scratch-clone exemption family on CLAUDE_PROJECT_DIR (#635)
- **PR #650**: Dependabot: render dependabot.yml from the org policy
- **PR #648**: Remove Renovate config: Dependabot takes over
- **PR #647**: Dependabot: render dependabot.yml from the org policy
- **PR #646**: policy: the rjwalters account moves to Dependabot
- **PR #645**: fix(guard): qualified and +refspec force pushes to the protected branch (#634)
- **PR #644**: fix(org-policy): no Renovate App line after a dependabot apply (2AMLogic/2am#4351)
- **PR #643**: fix(guard): look through command/env/nohup wrappers for force ops (#633)
- **PR #642**: feat(org-policy): provider dependabot (2AMLogic/2am#4351)
- **PR #641**: feat(repo-remote): stable name, alias cleanup on terminate, prune (#628)
- **PR #640**: fix(guard): judge force-op reset by the --work-tree it rewrites (#632)
- **PR #639**: fix(guard): treat zsh directory-stack cd (+N/-N, ~+/~-) as unknown cwd (#626)
- **PR #631**: fix(guard): cd to a missing directory leaves the cwd unknown (#625)
- **PR #630**: repo-remote: require a per-user GitHub App token (device flow) for attach (#627)
- **PR #615**: guard: decode quoted force-op words and model --git-dir/--work-tree (#612)
- **Issue #635** (closed): guard: the scratch-clone exemption allows a force op aimed at the main checkout from an unrelated clone
- **Issue #634** (closed): guard: qualified or +refspec force pushes to the protected branch (HEAD:refs/heads/<branch>) are not recognized
- **Issue #633** (closed): guard: force ops behind command/env/nohup wrappers (command git reset --hard) are not parsed
- **Issue #632** (closed): guard: git --work-tree <main> from a worktree rewrites the protected checkout and is allowed
- **Issue #628** (closed): repo-remote: make it reliable & declarative — GC stale ssh-config aliases, consistent host naming, additive SG, sourced creds
- **Issue #627** (closed): repo:remote: require a per-user GitHub App user access token (device flow) for VM sessions
- **Issue #626** (closed): guard: zsh cd +N / -N (directory stack) and pushd/popd are misread as relative paths
- **Issue #625** (closed): guard: a ;-chained write after a cd to a missing directory lands in the protected checkout
- **Issue #612** (closed): guard: quoted git subcommand/flags and --git-dir/--work-tree hide force ops from parse_force_ops
- **PR #611**: guard: cwd trackers see a cd behind a leading redirection and cd options (#604)
- **Issue #604** (closed): guard: cwd trackers miss a cd behind a leading redirection (>/dev/null cd X) and cd options (cd -P/-- X)

### 2026-10-12
- **PR #621**: chore(deps): adopt Renovate via the rjwalters/.github preset
- **PR #620**: fix(repo-remote): per-caller SSH ingress marker so one host can't revoke another's rule (loom#11616)
- **PR #560**: feat(install): persisted --no-guard opt-out for destructive guard hook
- **Issue #557** (closed): install.sh: per-repo opt-out so a reinstall does not re-wire the guard-destructive PreToolUse hook
- **PR #624**: org-policy check-app: report Renovate on personal accounts from activity evidence
- **Issue #623** (closed): org-policy check-app: report Renovate installation from behavioral evidence on personal accounts instead of a bare UNKNOWN
- **Issue #579** (closed): Guard: upstream Loom's vendored-only guard functions so Loom can re-vendor in full and pick up the tmpfs refusal
- **PR #618**: repo-remote: opt-in AWS Spot launch via REPO_REMOTE_MARKET (#616)
- **Issue #616** (closed): repo-remote: optional Spot launch (one-time, terminate on interruption/shutdown)

### 2026-10-11
- **PR #614**: guard: resolve git -C paths with whitespace for force ops (#608)
- **Issue #608** (closed): guard: git -C with a whitespace path fails open for force ops under forceScope: protected
- **PR #610**: guard: cwd trackers follow control flow conservatively (#601)
- **Issue #601** (closed): guard: cwd trackers ignore control flow (short-circuit cd, pushd, eval, functions, case arms)

### 2026-10-10
- **PR #606**: guard: force-op scratch exemption knows the whole repository family (#602)
- **Issue #602** (closed): guard: force-op scratch exemption treats the main checkout as outside known roots from a worktree cwd
- **PR #607**: policies: 2AMLogic preset turns the Dependency Dashboard off
- **PR #605**: policies: add the 2AMLogic organization override
- **PR #603**: fix(guard): recognise disguised cd spellings in the cwd trackers (#600)
- **Issue #600** (closed): guard: cwd tracker misses quoted/escaped cd spellings (c''d, c\d, "c"d, ${C:-c}d)
- **PR #599**: guard: same-command mktemp /tmp template is proven /tmp-rooted for write-confinement (#597)
- **Issue #597** (closed): Write-confinement: treat same-command NAME=$(mktemp -d /tmp/<prefix>.XXXX) as proven /tmp-rooted

### 2026-10-09
- **Issue #159** (closed): T1 item 11: declare ties[] in the array supply spec, re-run klt erc, and cite the ERC and LVS reports together
- **PR #595**: Guard: reconcile Loom environment, service, stash and index rules (#585)
- **Issue #585** (closed): Guard: reconcile Loom environment service stash and index rules
- **PR #594**: guard: port Loom read-only fast path pipelines, reserved extras, tiered config (#584)
- **Issue #584** (closed): Guard: reconcile Loom read-only fast path and configuration precedence

### 2026-10-08
- **Issue #150** (closed): Guard-decision review: rm-scope-unresolved-var never got its own #3898 review, propose keep-flagged
- **PR #592**: Guard: reconcile Loom write confinement and managed worktree rules (#582)
- **PR #591**: Guard: port cargo clean scope while preserving tmpfs target-dir resolution
- **Issue #583** (closed): Guard: port cargo clean scope while preserving tmpfs target-dir resolution
- **Issue #582** (closed): Guard: reconcile Loom write confinement and managed worktree rules
- **PR #588**: Guard: port rm-scope session scratch and same-command resolution (#581)
- **PR #587**: Guard: port Loom --search/jq --arg masking and gh body @path denies (#580)
- **Issue #581** (closed): Guard: reconcile Loom rm scope and session scratch allowances
- **Issue #580** (closed): Guard: port Loom literal masking and gh body-file misuse checks
### 2026-10-07
- **PR #576**: fix(optimize-ci): cache false positives for version keys and shared matrix caches
- **Issue #574** (closed): optimize-ci: false positives for version-keyed caches and matrix legs that share one cache
- **PR #575**: optimize-ci: per-workflow run sampling with true totals and job spread
- **Issue #573** (closed): optimize-ci: default run sample is far too small on busy repos, and bursty workflow_run workflows crowd it out
- **PR #571**: feat(remote): per-session GitHub credentials via repo-remote attach (#565)
- **PR #569**: optimize-ci: cover push-only default-branch workflows; measure overlap and heavy main suites
- **Issue #566** (closed): optimize-ci: cover push-only default-branch workflows, and measure default-branch overlap and scheduled batching of heavy main suites
- **PR #567**: feat(remote): optional SSM Session Manager transport for AWS
- **Issue #564** (closed): repo-remote: optional SSM Session Manager transport (instance profile at launch, no inbound :22)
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
