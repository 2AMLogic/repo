# Work Log

Chronological record of merged PRs and closed issues, maintained automatically by the Guide triage agent.

## Archives

- [2026-10](work_log/WORK_LOG_2026-10.md)
- [2026-09](work_log/WORK_LOG_2026-09.md)
- [2026-08](work_log/WORK_LOG_2026-08.md)
- [2026-07](work_log/WORK_LOG_2026-07.md)

## Entries

### 2026-12-30

- **PR #1610**: fix(handoff): announce a pending note by pointer on the agy bridge (#1606)
- **PR #1630**: Accept a Rust guard allow only on a completed verdict; bash stays the default
- **Issue #1606** (closed): agy SessionStart hook injects handoff note contents as a system message

### 2026-12-29

- **PR #1627**: test: re-record the guard-engine gap pins against loom-guard 0.2.0; check the suite's shard weight
- **PR #1336**: test: verify pinned loom-guard confinement for case in procsubs
- **Issue #1337** (closed): test-guard-engine.sh: restore the gap assertions dropped by the loom-guard 0.2.0 pin, and check the suite's shard weight
- **Issue #1233** (closed): Verify Rust guard confinement for case clauses in process substitutions

### 2026-12-28

- **PR #1625**: fix(guard): judge a relative forced rm against the directory a cd put it in (#1624)
- **PR #1623**: fix(branches, update-tools): prune under the command guard; refuse a hook-staged index and an off-branch landing
- **PR #1537**: fix(guard): check checkout-write destinations in their shell context
- **PR #1621**: update-tools: select Repo Skills' would sync records in the local-modification check
- **PR #1620**: handoff: a note written from a linked worktree lives in the main checkout and survives worktree removal
- **PR #1401**: fix(guard): keep the write command whole across an inner shell's command boundary
- **PR #1617**: update-tools: land a complete staged update under status.showUntrackedFiles=no, and refuse ignored and autostash overlaps
- **PR #1612**: branches --prune: delete by compare-and-delete instead of by name
- **PR #1615**: update-tools: keep a staged Loom update when the commit, the overlap or a concurrent run stops the landing
- **Issue #1529** (closed): guard: 0.29.61 allows commands Loom's vendored guard denies (function-body rm, tab-separated cp/mv, heredoc-fed shell, unset-variable writes, piped SQL)
- **Issue #1624** (closed): guard: rmScope=repo allows a relative forced delete after cd outside the repository (116 parity-corpus rows)
- **Issue #1622** (closed): branches prune block is guard-denied; update-tools landing can overwrite staged work or land on the wrong branch
- **Issue #1532** (closed): Apply checkout-write policy consistently to the three reported fixture families
- **Issue #1619** (closed): update-tools: local-modification check filters 'would update', but Repo Skills dry run prints 'would sync'
- **Issue #1618** (closed): /repo:handoff: a note written in a managed worktree is lost when Loom cleans up after the merge
- **Issue #1297** (closed): guard: a newline inside a word still ends the write command's segment inside $( … )/backticks and inside an interpreter-fed heredoc body (worktree confinement; left by #1209)
- **Issue #1616** (closed): update-tools: staged Loom update still reports success under hidden untracked files, an ignored local file or merge.autoStash
- **Issue #1604** (closed): /repo:branches --prune can delete commits added after the final tip check
- **Issue #1614** (closed): update-tools: preserve staged Loom updates on commit refusal, dirty overlap and concurrent runs

### 2026-12-27

- **PR #1609**: fix(handoff): Antigravity step-0 preflight reports the ignore rule instead of blocking
- **PR #1613**: update-tools: verify the tooling branch, and stage Loom's resync through --output
- **PR #1608**: fix(guard): deny rm with a quoted flag, a backslashed word, an env -S payload or a line continuation
- **PR #1607**: fix(guard): deny gh repo verbs right after (, <( or >(
- **Issue #1602** (closed): Antigravity /repo:handoff preflight blocks every fresh install: step 0 requires a .claude/handoff.md ignore rule the installer never writes
- **Issue #1611** (closed): update-tools --branch: can commit on the issue branch, and the Loom preview refuses to run in the tooling worktree
- **Issue #1577** (closed): rm-scope guard misses a quoted rm flag, an env -S payload, a line continuation and a backslash inside the rm word
- **Issue #1134** (closed): guard: the catastrophic anchor misses the subshell and process-substitution openers, so `(gh repo delete …)` and `<(gh repo delete …)` are allowed
- **PR #1603**: test: check heredoc worktree confinement through the pinned loom-guard
- **Issue #1208** (closed): Verify structured heredoc worktree confinement in the Rust guard

### 2026-12-26

- **PR #1592**: chore(loom): resync installed Loom to v0.20.184
- **PR #1585**: chore(guard-engine): move the loom-guard pin from v0.1.1 to v0.2.0 (#1582)
- **Issue #1582** (closed): Move the opt-in Rust guard pin from loom-guard v0.1.1 to v0.2.0

### 2026-12-25

- **PR #1596**: fix: keep a long gate verdict from ending the release cut (#1594)
- **Issue #1594** (closed): cut-release.sh can die on a broken pipe before cutting a due release (flakes test-cut-release.sh case 11)
- **Issue #1008** (closed): test: confirm the #978 force-scope fixture fix on the affected Mac
- **Issue #1447** (closed): Intermittent guard test failure when checking the hook-errors.log line count
- **PR #1396**: fix(guard): handle whitespace in recursive storage commands
- **Issue #1393** (closed): Guard handling of whitespace in recursive storage commands
- **PR #1587**: fix: refuse a /repo:sudo install for a login sudoers reads as more than one account
- **Issue #1548** (closed): Refuse a login /repo:sudo cannot write as exactly one account in the sudoers user field
- **PR #1570**: feat: add install.sh --global to link a user's home to a channel
- **PR #1578**: fix(guard): deny rm behind redirections, distant flags, quoted env
- **PR #1385**: docs: fix Loom guard selection wording in README and guard reference
- **PR #1412**: fix(install): list reference guides and per-command Codex skills in the --dry-run preview
- **PR #1446**: fix(install): replace a symlinked destination instead of writing through it
- **Issue #1554** (closed): feat(install): add --global symlink/linked install for Antigravity (~/.gemini/config) and Claude
- **Issue #1517** (closed): rm-scope guard misses an rm operand behind >& or &>, an rm with a redirection before its flags, and an rm behind a quoted env assignment
- **Issue #1383** (closed): Update the two-probe guard selection descriptions in the README and configuration reference
- **Issue #1305** (closed): Test that install + resync deliver skills/repo/references/ and that --dry-run previews what install writes
- **Issue #1436** (closed): Keep a copy install from writing through dev-mode symlinks into the source clone

### 2026-12-24

- **Issue #1521** (closed): install.sh --link --no-codex: CLAUDE.md block still says .agents/skills/repo is a committed symlink
- **PR #1563**: chore(loom): resync installed Loom to v0.20.175
- **PR #1314**: fix: deny catastrophic gh repo verbs separated by a blank run or tab
- **PR #1340**: fix: clear CDPATH in script-dir lookups across hooks and scripts
- **PR #1514**: fix: match the copy installer pointer preview to apply
- **PR #1378**: fix: refuse a resync whose pin helper cannot read .repo/resync-ignore
- **PR #1476**: fix(resync): keep a stale Codex skill dir that holds consumer files
- **PR #1474**: fix(resync): report and repair a copied hook that lost its execute bit
- **Issue #1464** (closed): Refresh the tracked Loom surfaces to the current Loom release
- **Issue #1303** (closed): guard: the command-position anchors need exactly one blank between words, so `gh  repo delete o/r` (two blanks, or a tab, between the words) is allowed
- **Issue #1339** (closed): CDPATH-sensitive script-path lookups remain in loom.sh, two hooks, the guard and check-changelog-version.sh (outside #1302's suite scope)
- **Issue #1512** (closed): Copy installer preview says CLAUDE.md is skipped when commands are tracked and skills are ignored
- **Issue #1377** (closed): Resync overwrites .repo/resync-ignore pins with a v0.27.8 source helper
- **Issue #1458** (closed): Preserve local files beside a stale Codex skill during resync
- **Issue #1460** (closed): Detect and repair missing execute permissions during copy-mode resync
- **PR #1575**: fix: accept a label written before its APPROVED comment in check-promotion-landed.sh
- **Issue #1572** (closed): check-promotion-landed.sh re-adds loom:issue when the label was written just before the APPROVED comment
- **Issue #1296** (closed): Confirm Antigravity accepts {} as a no-opinion PreToolUse response from guard-agy-bridge.sh
- **PR #1154**: feat(agy): add .agents/hooks.json bridge, AGENTS.md block, and handoff
- **PR #1573**: test(guard): pin function-body rm denial for an unset path root
- **Issue #1288** (closed): resync-installed.sh: name .agents/hooks.json in the EXPLICITLY OUT OF SCOPE list
- **Issue #1143** (closed): feat(agy): add .agents/hooks.json bridge, AGENTS.md block, and runtime-aware handoff
- **Issue #1533** (closed): Reconcile the reported recursive-delete and SQL decisions with canonical guard policy
- **PR #1538**: fix(guard): deny SQL DDL that echo or printf pipes to a client
- **PR #1508**: fix: name /repo:sudo's drop-in so sudo reads it and verify the grant
- **PR #1510**: fix(guard): resolve the rm command word behind compound keywords
- **Issue #1465** (closed): Name the sudo drop-in so sudo reads it, and fail the install when it does not
- **Issue #1507** (closed): rm-scope guard does not see an rm inside a case body or behind a compound keyword
- **PR #1569**: fix: track .loom/AGENTS.md from the Loom v0.20.175 template
- **PR #1566**: test: pin C collation in test-release-npm-commit.sh file sort
- **Issue #1567** (closed): Dangling links: five references to .loom/AGENTS.md, which this repo does not track (check-links exits 6 on main)
- **Issue #1564** (closed): test: test-release-npm-commit.sh sorts file lists in the host locale and fails outside LC_ALL=C
- **Issue #1541** (closed): Verify the first main-side release cut after #1427 lands
- **PR #1536**: fix: publish read-only host version trees
- **Issue #1530** (closed): install --host: the shared payload is writable by the user sessions run as, though the contract calls it read-only
- **PR #1546**: fix(guard): accept a tab after ln in the worktree-confinement prefilter
- **PR #1543**: fix(guard): track a subshell written directly after a shell keyword
- **PR #1518**: docs(guard): record the line-continuation limit of the primary-checkout resolver
- **Issue #1545** (closed): guard: tab-separated `ln` skips the worktree-confinement prefilter, so the write is never checked
- **Issue #1539** (closed): Reconcile the 43 remaining expected denials in the v0.29.61 Bash guard baseline
- **Issue #1415** (closed): guard: document and test static command spelling limitations in the primary-checkout resolver

### 2026-12-23

- **PR #1558**: fix: keep column-0 lines in the test runner's FAIL diagnostics
- **PR #1557**: test: show cut-release.sh's rc and output when case 8 fails
- **Issue #1555** (closed): test flake: '#3898: command-substitution inside a multi-line --body still denies' fails on pnpm test (guard/handoff/loss-check suite)
- **Issue #1559** (closed): Guard-suite helpers still indent FAIL continuations for a truncation that no longer exists
- **Issue #1553** (closed): test flake: test-cut-release.sh case 8 'the next surface merge releases after the carried bump' fails on pnpm test (guard/handoff/loss-check suite)
- **Issue #1017** (closed): guard: extract_write_targets output is truncated to 20 targets, so 20 harmless redirects hide a later write into the primary checkout (worktree confinement)
- **PR #1542**: feat: cut releases on main from per-PR changelog files instead of a VERSION bump on each PR
- **Issue #1427** (closed): Remove the per-PR VERSION bump and CHANGELOG cut: 101 of 165 bump commits since 2026-11-09 re-bumped a version another PR took first
- **Issue #1552** (closed): rm-target loop is unbounded after the head -20 cap removal (measured 10x at 2000 operands)
- **PR #1480**: fix: read the branch, not a same-named tag, in the prune loss check
- **Issue #1470** (closed): Use the branch ref when local prune checks encounter a same-named tag
- **Issue #1550** (closed): repo-branches' generated skill has 47 bytes of headroom under the 24,000-byte preload cap
- **Issue #1544** (closed): Reconcile the 42 checkout-write denials from the #1532 baseline that PR #1537 leaves open
- **Issue #1534** (closed): Document dispositions for the 172 expected-allow cases flagged by the release Bash guard
- **Issue #1531** (closed): Record the complete release baseline for the Bash guard compatibility corpus
- **PR #1439**: fix: ship reference guides on both linked install paths
- **Issue #1429** (closed): Ship the shared reference guides in linked installs

### 2026-12-22

- **PR #1526**: test: trim the guard test harness to the helpers its one suite calls
- **Issue #1471** (closed): Remove the 19 uncalled helpers from the guard test harness: the scope suites they were ported for were closed as superseded
- **PR #1525**: ci: run the Linux test suite directly
- **Issue #1432** (closed): Remove the pnpm and Node setup from the Linux CI job: pnpm is never called and the hand-pinned Node is two security releases behind
- **PR #1520**: fix: remove the obsolete root Docker Dependabot scan
- **PR #1478**: fix(release): commit the approved changelog with the cargo-release and bumpversion bumps
- **Issue #1449** (closed): Check whether the cargo-release and bumpversion release arms stop on the approved changelog edit
- **PR #1414**: fix: primary-checkout guard reads quoted or backslashed command words
- **Issue #1409** (closed): Recognize quoted and backslashed command words in the primary-checkout guard
- **PR #1456**: fix(uninstall): remove the installer's .gitignore rules and name them in the preview
- **Issue #1438** (closed): Remove the installer's .gitignore rules on uninstall
- **PR #1501**: refactor(skills): split update-tools and optimize-ci under the 24KB skill cap
- **Issue #1248** (closed): skills: split update-tools and optimize-ci under Antigravity's 24,000-byte cap and add per-verb size check
- **PR #1451**: fix(release): commit the approved changelog with the npm version bump
- **Issue #1440** (closed): Include the approved changelog in npm release commits
- **PR #1503**: fix(release): merged-work coverage flags unlogged PRs under zsh
- **PR #1485**: fix(optimize-ci): count complete job lists in runner-minute estimates
- **Issue #1502** (closed): Release coverage can report missing changelog entries as covered in zsh
- **Issue #1444** (closed): Count every job page when measuring CI runner minutes
- **PR #1504**: test: keep branches on unparseable same-name PR lookups
- **PR #1489**: fix(release): select the release baseline from tags merged into HEAD
- **PR #1479**: fix: report a never-pushed tip as unique work in /repo:branches
- **PR #1494**: fix(update-tools): escape pipes in the unavailable linked VERSION path
- **PR #1469**: fix(reset): stash untracked files with the rest of the dirty set
- **PR #1475**: fix(optimize-ci): count both paths of a rename when classifying doc-only PRs
- **PR #1498**: fix(optimize-ci): withhold duplicate-push-pr for an unreadable push trigger
- **Issue #1482** (closed): Loss-check suite: arm 4 lets an unparseable zero-exit lookup fall through to arm 4b
- **Issue #1462** (closed): Use a reachable release tag for the changelog and diff
- **Issue #1467** (closed): /repo:branches reports never-pushed work as unverifiable instead of unique work
- **Issue #1445** (closed): update-tools: escape pipes in unreadable linked VERSION paths in the report
- **Issue #1459** (closed): Include untracked files when reset stashes and reviews local work
- **Issue #1463** (closed): Count both paths of a rename when estimating documentation-only CI savings
- **Issue #1497** (closed): optimize-ci reports duplicate push runs for an anchored main-only push trigger
- **PR #1488**: fix(release): find a TOML-capable python3 under zsh for Cargo bumps
- **PR #1492**: fix(optimize-ci): verify path filters of unreadable PR triggers
- **PR #1495**: test: load every TestCase in test_optimize_ci.py from the module
- **Issue #1483** (closed): release: cargo-workspace bump aborts under zsh (`type -aP` is bash-only)
- **Issue #1484** (closed): optimize-ci: an anchored on:/pull_request: mapping hides an existing PR path filter
- **Issue #1491** (closed): test_optimize_ci.py: CI never runs ExpressionNamedRequiredCheckTests (23 tests); the class is missing from the file's __main__ suite
- **PR #1437**: fix: report incomplete fork content lookups during scrub
- **PR #1473**: fix(optimize-ci): tie PR runs to their PR by repository and commit, not branch name
- **Issue #1430** (closed): Report failed fork-content lookups as an inconclusive scrub
- **Issue #1454** (closed): Use pull request identity when estimating CI savings across forks

### 2026-12-21

- **PR #1487**: fix: encode Contents paths and refs in fork sweeps
- **PR #1431**: fix(update-tools): report the active Repo Skills channel in linked consumers
- **Issue #1486** (closed): Fork scrub misses files with a literal # in the path
- **Issue #1424** (closed): Report the active Repo Skills channel in /repo:update-tools
- **PR #1435**: fix(optimize-ci): match required checks against rendered matrix job names
- **Issue #1425** (closed): Keep required CI jobs with expression-led names eligible for job-level filtering only
- **PR #1450**: fix(release): limit Cargo workspace bumps to the verified package version
- **Issue #1443** (closed): Limit the Cargo workspace release bump to the workspace package version
- **PR #1434**: fix(release): include all reachable commits in a first release
- **Issue #1428** (closed): Gather the full commit history for a first release
- **PR #1477**: docs: refresh ROADMAP to 0.29.36 and fix the Codex references note
- **Issue #1452** (closed): Refresh docs/ROADMAP.md: its Now and Next items have closed and linked install has shipped
- **PR #1448**: fix(optimize-ci): exit non-zero when a remote workflow or root lookup cannot be read
- **Issue #1441** (closed): Distinguish unreadable workflow files from repositories without CI
- **PR #1468**: fix: require the release remote's default branch in preflight
- **Issue #1453** (closed): Check the default branch before starting a release
- **PR #1466**: fix(branches): clear a merged-PR branch only at the head the PR recorded
- **Issue #1442** (closed): Keep local branch work added after a PR merged
- **PR #1461**: fix(release): scope automatic version commits to staged version files
- **Issue #1455** (closed): Keep unrelated staged work out of version commits
- **PR #1433**: fix(optimize-ci): page the PR file list before counting doc-only savings
- **Issue #1426** (closed): Verify the full PR file list before counting documentation-only CI savings
- **Issue #1417** (closed): handoff preflight rejects the linked SessionStart dispatcher, so /repo:handoff stops in a healthy linked install
- **PR #1420**: fix(handoff): recognise the linked SessionStart dispatcher in step 0
- **Issue #1030** (closed): guard: an interpreter-fed heredoc is still masked behind a process substitution, a redirection-first word, a mid-word ")" or coproc (found while fixing #996)
- **Issue #1184** (closed): guard tests: the mawk regression row for the #1080 awk load site is vacuous (it passes without the fix); the allow-direction twin is the sensitive case
- **Issue #1174** (closed): guard: widen or fail closed for assembled flags in quoted, backtick, wrapper, compound, git -C and reset shapes (split from #1170)
- **Issue #1176** (closed): CHANGELOG 0.28.3 quotes stale test-case counts for the #1049 block (27/21, measured 33/27)
- **PR #1410**: fix: primary-checkout guard reads a case arm with no blank after )
- **Issue #1321** (closed): guard: the primary-checkout case-arm rule misses an arm whose first command is glued to the pattern-list ')' (case $x in *)git commit -m x ;; esac)
- **Issue #1260** (closed): tests: run.sh's guard-suite aggregation drops the Skipped count, so skipped guard cases are invisible in CI
- **Issue #1144** (closed): fix(skills): deduplicate .agents install-metadata, add Antigravity hygiene, and split Batch A skills
- **PR #1407**: fix(skills): deduplicate .agents metadata mirrors and cover Antigravity surfaces
- **PR #1406**: fix: select the update-tools landing checkout before the update
- **Issue #1404** (closed): update-tools landing recipe: honor --branch from a feature checkout and use the helper's worktreePath

### 2026-12-20

- **PR #1319**: fix: primary-checkout guard reads the first command of a case arm
- **Issue #1062** (closed): guard: the primary-checkout scan does not see the first command of a case arm, so case $x in *) git commit -m x ;; esac is allowed in the primary checkout during an agent step
- **PR #905**: fix(install): write hook commands quoted and heal bare ones
- **Issue #1402** (closed): guard: nlshellfed() rebuilds the opener's logical line per heredoc opener, so many openers on one line scale quadratically
- **Issue #1209** (closed): guard: a newline inside a quoted word or a braced expansion still ends the cp/mv segment, so the destination after it is never judged (worktree confinement)
- **PR #1299**: fix(guard): keep a write command whole across a newline inside a word

### 2026-12-19

- **Issue #1267** (closed): Builder recovery path re-opens a PR an operator closed, from the branch the close left behind (#1264 duplicated closed #1216 at the identical head)
- **Issue #1070** (closed): lease fence reports EXPIRED (renewal loop died) while the renewer is alive and rate-limited
- **Issue #1331** (closed): Guard: substitute literal call arguments so a helper writing to "$1" is judged on its real path
- **PR #1350**: fix(guard): substitute literal call arguments in function body scans
- **Issue #1392** (closed): guard: the catastrophic aws s3 rb, aws cloudformation delete-stack and docker system prune anchors still need exactly one blank between words
- **PR #1394**: fix(guard): deny blank-run and tab spellings of catastrophic anchors
- **PR #1395**: fix(guard): keep a backslash-escaped blank inside its shell word
- **Issue #1391** (closed): guard: direct touch denial truncates filenames at an escaped space
- **PR #1312**: fix: keep installed layout_version on resync layout mismatch (#1306)
- **Issue #1306** (closed): A layout_version mismatch in resync-installed.sh warns once, then restamps the version so the warning cannot fire again

### 2026-12-18

- **PR #1386**: fix(guard): keep the comment body tag literal for Loom's dispatcher
- **Issue #1384** (closed): Restore Loom dispatcher selection of the Repo Skills guard
- **PR #1369**: docs(guard): move redirect comments beside the code they describe
- **Issue #1343** (closed): guard: four repo#1241 notes in extract_write_targets() describe code ~1500 lines away, and the merge that updated the branch dropped the line explaining their placement

### 2026-12-17

- **PR #1382**: docs: explain guard installation and Loom dispatcher selection
- **Issue #1381** (closed): SKILL.md still claims the guard hook is wired after install.sh defers (and names two probes, not four)
- **PR #1380**: fix(release): push release branch and tag atomically in Phase 6
- **Issue #1379** (closed): release: Phase 6 masks a rejected branch push when the tag push succeeds

### 2026-12-16

- **PR #1374**: docs: restore canonical forge titles in six WORK_LOG records
- **Issue #1373** (closed): Restore canonical titles in six WORK_LOG records
- **PR #1364**: fix: spell the pin-list file names the same way in every diagnostic
- **Issue #1289** (closed): Pin-list diagnostics join with a space in install.sh/uninstall.sh but ", " in resync-installed.sh, whose comment claims one shared wording source
- **PR #1335**: fix(guard): close assignment, array, and brace write-scan gaps
- **Issue #1034** (closed): guard: three allow shapes on the bash guard (glued redirect on an assignment word, array assignment prefix, brace in operand position) (worktree confinement)
- **PR #1348**: fix: refuse resync when Claude metadata is unreadable or invalid
- **Issue #1345** (closed): Resync widens a filtered install when the Claude metadata cannot be read
- **PR #1310**: fix: escaped quote inside ANSI-C quoting no longer leaves the guard's quote state open
- **Issue #1304** (closed): guard: an escaped quote inside $'…' leaves the quote state open, so every later write idiom is invisible (worktree confinement)
- **PR #1290**: fix(guard): judge write-idiom operands after a >& / <& / &> redirect (#1241)
- **Issue #1241** (closed): [title redacted]

### 2026-12-14

- **Issue #1125** (closed): Guard handling of spaces in braced parameter expansions (closed as not planned)
- **PR #1202**: fix: name the real pin-list file in install and uninstall diagnostics
- **Issue #1150** (closed): Pin-list diagnostics name .claude/skills/repo/resync-ignore even when the pin came from .repo/resync-ignore

### 2026-12-13

- **Issue #1352** (closed): Claude-runtime steps do nothing here: .claude/commands/loom is gitignored and missing on most hosts
- **PR #1353**: fix: track .claude/commands/loom so Claude-runtime Loom steps can run here
- **Issue #1359** (closed): Scratch allocation still unchecked in 30 further shell test suites
- **PR #1360**: test: share checked scratch allocator across 33 shell test suites
- **Issue #1355** (closed): Stop shell lint suites before cleanup when scratch allocation fails
- **PR #1358**: test: check mktemp allocation before trap in shell test suites
- **PR #1346**: fix(guard): strip outer trailing comments after nested syntax and fail closed on ambiguity
- **Issue #1189** (closed): guard: enforce worktree confinement when trailing comment parsing is ambiguous
- **Issue #911** (closed): Vendored guard copies still resolve the main-checkout root through a CDPATH-sensitive cd (re-vendor after #907)
- **Issue #1325** (closed): Port checkout-root resolution fix into the pinned Loom guard
- **PR #1344**: fix: clear CDPATH in pinned generic guard root lookups
- **Issue #1349** (closed): followups & update-tools: fall back to Loom's tracked loom_source_remote URL when .loom/loom-source-path is stale
- **PR #1351**: fix: resolve Loom's GitHub remote when its local clone is missing

### 2026-12-12

- **Issue #1251** (closed): guard: Bash 3.2 heredoc masking at a command-substitution boundary
- **Issue #985** (closed): guard: force-op scan does not see git inside compound commands (case arms, loops, subshells, function bodies, command substitutions)
- **Issue #1324** (closed): Refresh generated .loom surfaces from Loom v0.20.108
- **PR #1329**: chore: refresh generated .loom surfaces from Loom v0.20.108
- **PR #1322**: fix(guard): track relative writes by shell execution directory
- **PR #1338**: test: clear CDPATH in BASH_SOURCE lookups and widen dirname lint
- **Issue #1302** (closed): Fix CDPATH-sensitive BASH_SOURCE lookups in the shell test runner and suites
- **Issue #1096** (closed): Port the worktree write-target limit and scan checks from #1066 to the vendored guard
- **Issue #1054** (closed): Guard relative writes using the parent directory after subshells and the caller directory for functions

### 2026-12-11

- **PR #1332**: fix: repoint builder.md probe protocol link at the canonical skill
- **Issue #1330** (closed): Dangling link: pinned .loom/roles/builder.md points at probe-protocol.md, removed by the v0.20.108 resync
- **Issue #1280** (closed): CHANGELOG 0.29.7 entry says 39 new guard test cases; the diff adds 35 (#1241 / PR #1255)
- **Issue #1175** (closed): Guard test coverage and reliability
- **PR #1326**: test: scan standalone guard awk fragments for apostrophes
- **Issue #1276** (closed): Guard test coverage and reliability
- **PR #1323**: test: cover run.sh gd4 aggregation of guard suite pass, fail, and skip counts
- **PR #1265**: fix(tests): show the guard suite's skipped count in the run.sh breakdown row
- **Issue #1307** (closed): Shell guard parsing and enforcement
- **PR #1320**: test: isolate guard suites from inherited CDPATH
- **Issue #1316** (closed): tests: pin the inline gates in commands/repo/{followups,links}.md so the guide splice cannot hide a move
- **PR #1318**: test: pin inline followups and links rules to their commands
- **Issue #1309** (closed): Limit fixtures exclusions to directories below each shell lint scan root
- **PR #1317**: test: prune fixtures/ below the scan root in the shell-lint suites
- **Issue #1300** (closed): 65 test suites still resolve SCRIPT_DIR through a CDPATH-sensitive cd
- **PR #1308**: test: clear CDPATH in suite SCRIPT_DIR lookups and lint the idiom
- **Issue #1311** (closed): Guard performance and parser limits
- **PR #1313**: test(guard): check the write scanner's awk argument headroom
- **Issue #1230** (closed): skills: three generated per-verb Codex skills still exceed Antigravity's 24,000-byte preload cap (update-tools, followups, links)
- **PR #1315**: refactor(skills): split followups and links under the 24KB skill cap
- **Issue #1243** (closed): Shell guard parsing and enforcement

### 2026-12-10

- **Issue #1294** (closed): Shell guard parsing and enforcement
- **Issue #1145** (closed): refactor(skills): split oversized Batch B Repo Skills <20KB and add Antigravity MCP/merge checks
- **PR #1153**: refactor(skills): split Batch B skills <20KB and protect agy MCP dirs
- **Issue #1127** (closed): Shell guard parsing and enforcement
- **Issue #1090** (closed): Shell guard parsing and enforcement
- **Issue #1291** (closed): Make the installer CDPATH regression suite runnable by bare relative path
- **PR #1301**: test: clear CDPATH in the installer CDPATH suite's SCRIPT_DIR lookup
- **Issue #1231** (closed): CHANGELOG: a PR-side bump that predates main's new ## Unreleased entries leaves them documented one release late
- **Issue #1167** (closed): Guard test coverage and reliability
- **Issue #1120** (closed): Shell guard parsing and enforcement
- **Issue #1109** (closed): Shell guard parsing and enforcement
- **Issue #1108** (closed): Shell guard parsing and enforcement
- **Issue #1126** (closed): Shell guard parsing and enforcement
- **Issue #1256** (closed): Shell guard parsing and enforcement
- **Issue #1186** (closed): Shell guard parsing and enforcement
- **Issue #1168** (closed): Shell guard parsing and enforcement
- **Issue #1076** (closed): Shell guard parsing and enforcement
- **Issue #1045** (closed): Shell guard parsing and enforcement
- **Issue #1021** (closed): Shell guard parsing and enforcement
- **Issue #1015** (closed): Shell guard parsing and enforcement
- **Issue #977** (closed): Guard performance and parser limits
- **Issue #966** (closed): Shell guard parsing and enforcement
- **Issue #956** (closed): Shell guard parsing and enforcement
- **Issue #926** (closed): Make install.sh, uninstall.sh, resync-installed.sh and version.sh immune to an exported CDPATH
- **PR #929**: fix(installer): clear CDPATH before resolving relative paths
- **Issue #1099** (closed): Shell guard parsing and enforcement
- **Issue #1080** (closed): Shell guard parsing and enforcement
- **Issue #1298** (closed): Shell guard parsing and enforcement
- **Issue #1266** (closed): Guard performance and parser limits
- **Issue #1219** (closed): Shell guard parsing and enforcement
- **Issue #986** (closed): Shell guard parsing and enforcement
- **Issue #1069** (closed): Shell guard parsing and enforcement
- **Issue #1244** (closed): Shell guard parsing and enforcement
- **Issue #963** (closed): Shell guard parsing and enforcement
- **Issue #1183** (closed): Shell guard parsing and enforcement
- **Issue #1218** (closed): Shell guard parsing and enforcement
- **Issue #947** (closed): Shell guard parsing and enforcement
- **Issue #893** (closed): Shell guard parsing and enforcement
- **Issue #959** (closed): Shell guard parsing and enforcement
- **Issue #935** (closed): Shell guard parsing and enforcement
- **Issue #1156** (closed): Shell guard parsing and enforcement
- **Issue #1057** (closed): Shell guard parsing and enforcement
- **Issue #1056** (closed): Exercise the parser budget in the closed-substitution control
- **Issue #1058** (closed): Shell guard parsing and enforcement
- **Issue #1149** (closed): Shell guard parsing and enforcement
- **Issue #1188** (closed): Shell guard parsing and enforcement
- **Issue #1213** (closed): Shell guard parsing and enforcement
- **Issue #1270** (closed): Shell guard parsing and enforcement
- **Issue #1273** (closed): Shell guard parsing and enforcement
- **Issue #1272** (closed): Shell guard parsing and enforcement
- **Issue #1239** (closed): Shell guard parsing and enforcement
- **Issue #1226** (closed): Shell guard parsing and enforcement
- **Issue #1225** (closed): Shell guard parsing and enforcement
- **Issue #1217** (closed): Shell guard parsing and enforcement
- **Issue #1182** (closed): Shell guard parsing and enforcement
- **Issue #1179** (closed): Shell guard parsing and enforcement
- **Issue #1169** (closed): Shell guard parsing and enforcement
- **Issue #1118** (closed): Shell guard parsing and enforcement
- **Issue #1114** (closed): Shell guard parsing and enforcement
- **Issue #1103** (closed): Shell guard parsing and enforcement
- **Issue #1094** (closed): Shell guard parsing and enforcement
- **Issue #1088** (closed): Shell guard parsing and enforcement
- **Issue #1078** (closed): Shell guard parsing and enforcement
- **Issue #1064** (closed): Shell guard parsing and enforcement
- **Issue #1059** (closed): Guard test coverage and reliability
- **Issue #1049** (closed): Shell guard parsing and enforcement
- **Issue #1043** (closed): Shell guard parsing and enforcement
- **Issue #1040** (closed): Shell guard parsing and enforcement
- **Issue #1038** (closed): Shell guard parsing and enforcement
- **Issue #1025** (closed): Shell guard parsing and enforcement
- **Issue #1283** (closed): Guard performance and parser limits
- **Issue #1012** (closed): Shell guard parsing and enforcement
- **PR #1287**: ci: rename the 100 KB guard timing step to say 20 seconds
- **Issue #1009** (closed): Shell guard parsing and enforcement
- **Issue #1005** (closed): Shell guard parsing and enforcement
- **Issue #1002** (closed): Shell guard parsing and enforcement
- **Issue #991** (closed): Shell guard parsing and enforcement
- **Issue #990** (closed): Shell guard parsing and enforcement
- **Issue #988** (closed): Shell guard parsing and enforcement
- **Issue #982** (closed): Shell guard parsing and enforcement
- **Issue #968** (closed): Shell guard parsing and enforcement
- **Issue #955** (closed): Shell guard parsing and enforcement
- **Issue #953** (closed): Shell guard parsing and enforcement
- **Issue #946** (closed): Shell guard parsing and enforcement
- **Issue #945** (closed): Shell guard parsing and enforcement
- **Issue #943** (closed): Shell guard parsing and enforcement
- **Issue #942** (closed): Shell guard parsing and enforcement
- **Issue #941** (closed): Shell guard parsing and enforcement
- **Issue #936** (closed): Shell guard parsing and enforcement
- **Issue #916** (closed): Shell guard parsing and enforcement
- **Issue #1203** (closed): resync-installed.sh pin report says "repo-owned via .claude/skills/repo/resync-ignore" regardless of which pin list held the pin
- **PR #1249**: fix: resync-installed.sh names the real pin list(s); too-old-clone guard covers .repo/resync-ignore
- **Issue #1281** (closed): Guard test coverage and reliability
- **PR #1284**: test: raise the 100 KB primary-checkout guard timing cap to 20s
- **Issue #1137** (closed): Shell guard parsing and enforcement
- **PR #1206**: fix(guard): read a cd into a directory without the search permission as a failed cd
- **PR #1286**: docs: declare the one-release changelog offset after a PR-side bump expected
- **Issue #1279** (closed): Guard test coverage and reliability
- **PR #1285**: test: guard suites against quiet-grep pipes under pipefail
- **Issue #1261** (closed): test flake: test-branches-loss-check.sh 'its tag carries the PR number and merge date' false FAIL from SIGPIPE in classify() arm 3
- **PR #1262**: fix(test): here-string for cherry '+' check in loss-check suite (SIGPIPE flake)
- **Issue #973** (closed): Shell guard parsing and enforcement
- **Issue #1271** (closed): test flake class: four live `printf | grep -q` sites remain under pipefail (repo#466 class), two of which fail as false PASS
- **PR #1278**: test: remove eight '| grep -q' pipes under pipefail (repo#466 class)
- **Issue #1245** (closed): Shell guard parsing and enforcement
- **PR #1259**: docs: name .repo/config.json as the first guards config home

### 2026-12-09

- **Issue #1234** (closed): Shell guard parsing and enforcement
- **PR #1254**: fix(guard): mask a case-wrapped --body heredoc body
- **Issue #989** (closed): Shell guard parsing and enforcement
- **Issue #1084** (closed): Shell guard parsing and enforcement
- **Issue #1275** (closed): Shell guard parsing and enforcement
- **Issue #1124** (closed): guard: #1021's shell-segment gate false-denies a prescribed gh pr comment --body heredoc whose body line starts with a shell word
- **Issue #1170** (closed): guard: an assembled flag still hides from the text scans in a quoted operand, behind a wrapper, in git -C/reset, and from the rm protected-path tier (#1038 follow-up)
- **PR #1257**: test: assert_ask_reason_lacks fails on a malformed ERE (#1228)
- **Issue #1228** (closed): guard test helpers: assert_ask_reason_lacks passes vacuously on a malformed ERE (grep exits 2, the ! inverts it)
- **PR #1200**: test(guard): pin the escaped-separator false deny in the write scan
- **Issue #1152** (closed): guard: a backslash-escaped separator is read as a command boundary at depth 0, so a no-write echo into the primary checkout denies (payload spelling allows)
- **Issue #1258** (closed): guard-destructive: dq_close() is quadratic on many unbalanced ${ spans in a data-sink argument (0.30s -> 14.2s at 14KB)
- **PR #1252**: fix(guard): open an ANSI-C span only after a free dollar in the heredoc reader
- **Issue #1224** (closed): guard: the heredoc reader opens an ANSI-C span after $$, so X=$$'a\'b' <<3 masks a real write into the main checkout (worktree confinement)
- **PR #1229**: test: pipe-free, self-diagnosing reason assertions in guard monolith
- **Issue #1198** (closed): test flake class: test-guard-destructive.sh keeps its own pipefail-exposed echo | grep -q reason assertions (same shape as #1178)
- **PR #1185**: test(repo): fix SIGPIPE false FAIL in work-log self-loop test
- **Issue #1235** (closed): guard: the PCM lexer's own mask_ws() still splits a word at whitespace inside a braced parameter expansion (#1125 fixed only the shared copy)
- **PR #1142**: fix(guard): count sed -i's empty operand as the script, not only the BSD suffix
- **PR #1147**: test: add nl: (real-newline) rows to guard equivalence for --body heredocs
- **Issue #1238** (closed): A VERSION-bumping PR does not sweep pending `## Unreleased` entries into the release heading it cuts

### 2026-12-08

- **PR #1180**: docs: document how to recover a VERSION bump that main consumed
- **Issue #1107** (closed): Vendored loom 'never hand-bump VERSION' guidance contradicts this repo's required PR-side bump

- **PR #1222**: docs(readme): add 2AM Logic Rig sibling table and update 2AMLogic links
- **Issue #1178** (closed): test flake: 'export PIPESTATUS cannot supply a directory' fails in test-guard-destructive-force-scope.sh with the asserted verdict in hand
- **PR #1199**: test: pipe-free, self-diagnosing reason-match assertions in the guard harness
- **PR #1196**: fix(guard): see an output redirection split by a line continuation in the write scan
- **Issue #1135** (closed): Document recovery for GitHub Actions startup failures before jobs are created
- **PR #1146**: docs: add runbook for Actions runs that fail before creating jobs
- **Issue #1193** (closed): guard: when the closer of a non-arithmetic (( ends its line, bash run from a script file drops the first word of the next line it reads, so `echo cp … <primary>/x` runs the copy (found while fixing #1129)
- **Issue #1074** (closed): guard: write-confinement allows `cd <worktree> -L; touch x` from outside the worktree (trailing cd option skipped)
- **PR #1082**: fix(guard): read no cd option after the directory operand
- **Issue #1023** (closed): guard: digit-delimited and other unrecognized heredoc openers hide the write after the body from worktree confinement (heredoc_delim_at)
- **PR #1083**: fix(guard): read whole-word heredoc delimiters in the write guard
- **Issue #880** (closed): Linked install mode: reference implementation (install.sh --host / --link)
- **PR #884**: feat: add linked install mode (install.sh --host / --link) per INSTALLER-CONTRACT L1-L8
- **Issue #1075** (closed): guard: quoted command word containing whitespace inverts quote parity in strip_datasink_literals (worktree confinement)
- **PR #1104**: fix(guard): read the whole shell word before classifying a data sink
- **Issue #1072** (closed): guard: primary-checkout mutation allows `cd <missing-dir>; git commit` (a failed cd leaves the shell in the primary checkout, the scan adopts the missing directory and drops the record)
- **PR #1100**: fix(guard): deny primary-checkout mutations after a cd to a directory that is not there
- **Issue #1163** (closed): guard: a literal 0x02 (STX) in a write target is reported as a space, so the denial names a file that does not exist (SPMASK not escaped)
- **Issue #1141** (closed): check-main-clean.sh exits 3 on a registered .loom-wt-<n> worktree in the primary checkout; --quarantine then moves stray files yet still fails
- **PR #1159**: fix: ignore Git-registered linked worktrees in check-main-clean.sh
- **Issue #1157** (closed): Find what creates .loom-wt-<n> worktrees in the primary checkout root (follow-up to #1141)

### 2026-12-07

- **Issue #906** (closed): Two guard test suites fail on a clean checkout of main when run locally on macOS
- **PR #910**: test: isolate guard suites from HOME, git config and worktree state
- **Issue #971** (closed): install: preserve literal dollar signs when migrating absolute SessionStart hook paths
- **PR #1029**: fix(install): rewrite absolute SessionStart paths to variable form
- **Issue #1140** (closed): Closed as not planned after reviewing the missing CI-run signal.
- **Issue #1138** (closed): Closed as not planned after reviewing PR lease reattachment.
- **Issue #1132** (closed): Closed as not planned after reviewing the Git version required by the merge-attribution tests.
- **Issue #1093** (closed): Closed as not planned after reviewing arithmetic expansion handling in the guard.
- **Issue #1091** (closed): Resolved incorrect scope and collision handling in the installed-surface version-bump checks.
- **PR #1105**: fix: scope a commit's no-surface-change marker to the paths that commit changes
- **Issue #1131** (closed): Closed as not planned after reviewing duplicate PreToolUse entries.
- **Issue #769** (closed): Restored version headings in the changelog.
- **PR #1130**: Parallelize the test runner and shard macOS CI.
- **PR #1121**: Pin the optional Rust guard engine to `loom-guard` 0.1.1.
- **PR #1117**: Add opt-in Rust and shadow guard modes and the installer flag.
- **PR #1102**: Deny write targets rooted at a backtick substitution.
- **Issue #1087** (closed): Resolve the guard's backtick-substitution write-target gap.

### 2026-12-06

- **PR #984**: docs: re-observe loom's installer-contract cells at a819d3f
- **Issue #917** (closed): Fixed guard handling for tee commands with heredocs.
- **PR #1067**: Record the Loom C9 runtime-log observation.
- **Issue #816** (closed): Re-observe Loom's installer-contract cells.
- **PR #1068**: Report failed scratch allocations in guard test fixtures.
- **Issue #1027** (closed): Improve diagnostics for guard test fixture allocation failures.
- **PR #1010**: Select the system Git in plain-fetch force-scope test fixtures.
- **Issue #978** (closed): Isolate plain-fetch fixtures from the active Git binary.
- **PR #937**: Preserve write targets adjacent to input redirections.
- **Issue #932** (closed): Preserve write targets adjacent to input redirections.
- **PR #924**: Support stdin comment writers and apostrophes in comment bodies.
- **Issue #921** (closed): Allow supported comment writers in the primary-checkout guard.

- **Issue #1001** (closed): Closed as not planned after Bash argument checks showed the reported command did not write to the named destination.
- **PR #770**: Backfill CHANGELOG version headings, generate a dated heading on version bumps, and check the current heading in CI.
- **Issue #908** (closed): Verified the #910 guard-suite fix on macOS with a temporary home directory and the dispatched session’s Git settings.
- **Issue #676** (closed): Verified that Codex CLI discovers and invokes the installed per-command Repo skills.
- **Issue #914** (closed): Recorded unattended confirmation behavior and the operator’s decision on AWS IAM deletion.
- **PR #919**: Require confirmation for AWS IAM deletion.
- **Issue #773** (closed): Recent Champion merges resolved the concern that workers could no longer merge PRs.
- **Issue #944** (closed): Check commands inside process substitutions for worktree confinement
- **PR #951**: fix(guard): judge process substitution inner commands as segments

### 2026-12-05

- **PR #931**: fix(guard): exclude heredoc/here-string operators from write targets
- **Issue #927** (closed): Refresh docs/ROADMAP.md: /repo:remote removal shipped (PR #766), 23 commands, guard port, linked install in flight
- **PR #928**: docs: refresh ROADMAP to main @ e4c83b5 (VERSION 0.27.11)
- **Issue #922** (closed): .loom/account-ranking.codex (loom-daemon state) is not gitignored, so check-main-clean.sh reports the main checkout as dirty (exit 3)
- **PR #925**: chore: ignore .loom/account-ranking.* daemon state
- **Issue #909** (closed): guard: #9885 worktree recovery asks when GIT_CONFIG_COUNT is exported, as every dispatched session does
- **PR #920**: fix(guard): key-screen GIT_CONFIG env pairs in the plain-fetch proof
- **Issue #907** (closed): Resolve the primary checkout consistently when CDPATH is inherited
- **PR #912**: fix(guard): empty CDPATH when resolving the main-checkout root
- **PR #900**: feat(guard): port primary-checkout mutation guard and behavioural suite

### 2026-12-03

- **PR #887**: fix(guard): resolve proven managed-worktree paths in force-operation checks
- **Issue #890** (closed): retire_installed_files deletes unowned local files and resync --dry-run disagrees with apply
- **PR #892**: fix: verify ownership before retiring files and align resync preview
- **PR #898**: feat(guard): add guards.gitReadTree tier toggle (default ask, opt-in deny)
- **PR #894**: fix(guard): port Loom masking, --body @path, heredoc capture, continuation, sed-i and config-tier fixes
- **PR #886**: fix: name the safe replacement in the stash-scope asks
- **PR #885**: fix(guard): mask file-write heredocs, keep the denial floor when awk fails, stop two false-asks

### 2026-12-02

- **PR #882**: docs: default link root is /opt/2amlogic

### 2026-12-01

- **PR #879**: docs: draft a linked install mode in the installer contract

### 2026-11-29

- **PR #874**: chore: repo hygiene fixes (2026-11-23)

### 2026-11-23

- **Issue #870** (closed): Cover the #859 legacy-link rewrite on bash 3.2 (macOS)
- **PR #873**: test: cover the legacy Repo Skills link rewrite under bash 3.2
- **Issue #871** (closed): Organization policy names a renamed policy source (fleet-gitops → .loom) and a renamed renderer script
- **PR #872**: fix(policies): point 2amlogic policySource at 2AMLogic/.loom
- **Issue #859** (closed): Refresh the managed CLAUDE.md link on the first Repo Skills update after the owner move
- **PR #860**: fix: refresh managed CLAUDE.md link on first update from a pre-move install

### 2026-11-22

- **Issue #765** (closed): Remove /repo:remote (cloud dev-VM command) from Repo Skills
- **Issue #565** (closed): repo:remote: support short-lived or brokered GitHub credentials instead of a long-lived PAT on the VM
- **PR #766**: feat: remove /repo:remote and retire its installed files on reinstall/resync

### 2026-11-19

- **Issue #858** (closed): /repo:release: $0/$1 in shell and awk snippets are replaced by skill-argument substitution
- **PR #861**: fix: spell shell/awk positionals substitution-proof in command Markdown
- **PR #855**: docs: stop citing shipped work (#803/#805/#798) as live roadmap trackers
- **PR #852**: docs: restate ROADMAP Now item 3 against the re-observed conformance table
- **Issue #856** (closed): CI flake: hooks/repo/tests/run.sh (macOS, bash 3.2) — hosted runner lost communication after 62m on PR #853
- **Issue #854** (closed): docs/ROADMAP.md cites four closed issues as live trackers (Now items 2 and 4, Blocked and waiting)
- **Issue #851** (closed): docs/ROADMAP.md Now item 3 is stale: the conformance table it describes has already been re-observed
- **Issue #804** (closed): INSTALLER-CONTRACT: re-observe the loom/anvil/squad conformance columns and fill the C9 row
- **PR #850**: docs: disclose squad C4 build prerequisite and loom C9 unobserved state in conformance table
- **PR #809**: docs: re-observe anvil and squad installer-contract conformance cells

### 2026-11-18

- **Issue #849** (closed): resync-installed.sh can't find its source clone when run from a linked worktree (sidecar is gitignored)
- **Issue #837** (closed): SessionStart handoff hook entry: quoted form matched on removal but not on listing or wiring (asymmetry after #798)
- **PR #848**: fix: recognise quoted SessionStart handoff entry on install and uninstall listing
- **Issue #798** (closed): 0.26.1 installer leaves the quoted guard-destructive.sh entry in .claude/settings.json after deleting the script
- **PR #800**: fix: match quoted guard-destructive.sh hook entry in installer and uninstaller
- **Issue #846** (closed): Non-shipped self-references still name rjwalters/repo (README.md, INSTALLER-CONTRACT.md)
- **PR #847**: docs: repoint non-shipped self-references to 2AMLogic/repo and widen slug detector
- **Issue #844** (closed): Re-point Repo Skills' own and sibling-tool slugs after the move to 2AMLogic; detect a stale source-clone remote
- **PR #845**: fix: name 2AMLogic/repo in shipped self-references; detect stale source remotes
- **Issue #843** (closed): Merge queue: no-surface-change marker is PR-body-only, unavailable on merge_group runs
- **Issue #841** (closed): ci: qualify PR checks for GitHub merge queues
- **PR #842**: ci: run CI jobs on merge-group commits with per-group concurrency

### 2026-11-17

- **Issue #839** (closed): skills/README.md says command files carry "the same four keys" where all five are present
- **PR #840**: docs: correct "four keys" to "five keys" in command frontmatter description
- **Issue #834** (closed): skills/README.md still claims every command file has the "same five-key" frontmatter, contradicting its own repo#832 paragraph
- **PR #838**: docs: scope skills/README.md frontmatter lead to allow the repo#832 sixth key
- **Issue #835** (closed): check-installed-surface-version-bump.sh accepts a VERSION downgrade as a satisfied bump
- **PR #836**: fix: require VERSION to increase in the installed-surface bump gate
- **Issue #832** (closed): Half of the installed repo: commands are rarely or never dispatched but are listed in every session's context
- **PR #833**: feat: unlist nine rarely-dispatched repo commands from the model-visible listing

### 2026-11-16

- **Issue #830** (closed): repo-remote: ssh_alias_written reports true on the empty/None-IP skip, where no stanza is written either
- **PR #831**: fix: report ssh_alias_written:false when repo-remote up skips the alias write
- **Issue #823** (closed): test portability: date +%s%N silently loses sub-second resolution on the BSD/macOS CI leg (repo#815 overlap assertion is Linux-only)
- **PR #829**: test: portable nanosecond clock for BSD date +%s%N in both suites
- **Issue #827** (closed): repo-remote: a rejected SSH alias write is log-only — emit_up_result does not carry the degraded state
- **PR #828**: feat: up reports whether the SSH alias was actually written (ssh_alias_written)
- **Issue #824** (closed): repo-remote: gcp_up ignores write_ssh_alias's exit status, reporting a successful up for an alias that was never written
- **PR #826**: fix: gcp_up reports a rejected SSH alias write instead of swallowing it

### 2026-11-15

- **Issue #820** (closed): No test coverage for run.sh's print_failures: the diagnostic path green CI never exercises
- **PR #825**: test: pin run.sh failure-output helpers (print_failures/strip_ansi/suite_count)
- **Issue #811** (closed): org-policy: the new 403 message would claim "No change was made" after apply created OWNER/.github
- **PR #822**: fix: org-policy apply reports a post-creation 403 as repository created, not 'No change was made'
- **Issue #815** (closed): test flake: test-repo-remote.sh 'concurrent write_ssh_alias: first/second writer's block survives' fails on pnpm test (guard/handoff/loss-check suite) — now red on main's tip
- **PR #818**: fix: pid-symlink SSH-alias lock with owned release and identity-verified stale-break (repo#815)
- **Issue #814** (closed): macOS (bash 3.2): repo-scrub-forks.sh aborts on the first fingerprint hit — empty-array expansion under set -u
- **PR #821**: fix(repo): guard empty-array expansion in fork-sweep fingerprint search (bash 3.2 set -u)
- **Issue #817** (closed): hooks/repo/tests/run.sh drops failing cases' diagnostics: delegated-suite output is filtered to '^ +FAIL'
- **PR #819**: fix: keep delegated-suite failure diagnostics in run.sh output (repo#817)
- **Issue #805** (closed): CI: run the full hooks/repo/tests/run.sh suite on macOS (bash 3.2, BSD userland)
- **PR #807**: ci: run full hooks/repo/tests/run.sh on macOS (bash 3.2, BSD userland)
- **Issue #806** (closed): test flake: test-repo-remote.sh 'concurrent write_ssh_alias: first writer block survives' fails intermittently in the guard/handoff/loss-check suite
- **PR #813**: test: report concurrent write_ssh_alias writers' exit status and stderr on failure

### 2026-11-14

- **Issue #803** (closed): org-policy: name a 403 on the target policy repository instead of surfacing a raw API error
- **PR #808**: fix: name a 403 on the org-policy target repository
- **PR #802**: docs: roadmap as of 2026-11-13

### 2026-11-11

- **PR #791**: fix: accept expanded and variable hook spellings in handoff preflight
- **Issue #789** (closed): handoff preflight 2a misses hooks written with a ${CLAUDE_PROJECT_DIR} prefix
- **PR #794**: resync-installed: fall back to primary checkout's sidecar in linked worktrees
- **Issue #793** (closed): resync-installed.sh from a linked worktree fails 'Source clone unknown' — sidecar only exists in the primary checkout
- **PR #795**: docs: recommend resync --output staging over --allow-worktree in update-tools
- **Issue #792** (closed): update-tools: recommend Loom's resync --output staging mode over --allow-worktree

### 2026-11-10

- **PR #728**: feat(codex): make $repo a thin router and migrate away umbrella references/
- **PR #786**: fix: treat >(cmd) process substitution as non-redirect in write-confinement guard
- **Issue #785** (closed): guard-destructive: process substitution >(cmd) misread as a worktree write

### 2026-11-07

- **PR #778**: chore: drop dangling worktree:return script from package.json
- **Issue #767** (closed): package.json: drop dangling worktree:return script after Loom resync removed worktree-return.sh
- **PR #772**: ci: run repo-remote.sh suite on macOS with BSD awk
- **Issue #771** (closed): CI: exercise repo-remote.sh tests on macOS (BSD awk) runner
- **PR #780**: docs: document pin-had-no-effect false positive for guard-destructive-generic pin
- **Issue #759** (closed): .loom/resync-ignore: guard-destructive-generic.sh pin no longer matches anything (resync warns 'pin had no effect')
- **PR #779**: fix: make dependabot.yml locally owned and drop review label
- **Issue #757** (closed): .github/dependabot.yml claims fleet-gitops ownership and adds loom:review-requested; rjwalters policy declares no source

### 2026-11-06

- **PR #776**: Fail pnpm test on undelegated test files (#774)
- **Issue #774** (closed): Wire test-update-tools-squad.sh into pnpm test and fail on any undelegated test suite
- **PR #762**: fix(repo-remote): stop prune emptying ssh config under BSD awk
- **Issue #754** (closed): repo-remote prune --yes empties the whole SSH config on macOS when removing 2+ aliases (BSD awk rejects newline in -v)
- **PR #753**: chore(loom): resync installed Loom to v0.19.1263
- **PR #752**: chore: repo hygiene fixes (2026-11-04)
- **PR #736**: fix: unwire our own guard entry when install defers to another guard
- **Issue #733** (closed): install.sh: deferring to another guard leaves Repo Skills' own guard hook wired but unrefreshed, and records guardHookInstalled=false against a tree that still runs it

### 2026-11-05

- **PR #763**: fix(tests): make #722 opaque-heredoc target assertion macOS-portable
- **Issue #755** (closed): test-guard-destructive.sh: three #722 opaque-heredoc cases fail on macOS (target= logical vs physical /private/var path)
- **PR #760**: docs: add docs/ index and link design records from README
- **Issue #758** (closed): docs/: add a README indexing the design/review records
- **PR #751**: feat(guard): add guards.rmAllowDirs (#747)
- **Issue #747** (closed): guard-destructive.sh: allow cleanup outside the repo, and stop parsing quoted/heredoc text as write targets

### 2026-11-04

- **PR #761**: docs(repo): point /repo:decide at loom:operator + decision block
- **Issue #756** (closed): /repo:decide points at the loom:operator-decision label, which Loom 0.19.1263 retires
- **PR #745**: docs(repo): teach update-tools and followups about squad release installs
- **Issue #744** (closed): update-tools/followups: support squad (release-path source has no git remote; document update path; legacy adoption)
- **PR #749**: docs: treat Loom-managed default branch as PR-only in /repo:docs ladder
- **Issue #748** (closed): docs destination ladder: treat Loom-managed default branch as PR-only even when unprotected
- **PR #725**: fix(guard): accurate deny for opaque interpreter-heredoc writes (#722)
- **Issue #722** (closed): worktree-isolation guard blocks a stdin heredoc whose only writes are outside the repository, reporting a write to the repo root

### 2026-11-02
- **PR #741**: fix(repo-remote): keep recently-authorized SSH ingress rules for alternating egress IPs
- **Issue #703** (closed): repo-remote: SSH ingress flip-flops between a host's two egress IPs (revokes the other as 'stale'), leaving boxes unreachable

### 2026-11-01
- **PR #685**: fix(repo): treat a failed git status as unknown, not clean
- **Issue #684** (closed): branches: a failed git status (e.g. broken submodule gitfile) reads as a clean worktree
- **PR #735**: deps: CI value `none` with a local-check substitute (#731); uv ecosystem row and scaffold (#730)
- **Issue #730** (closed): deps: ecosystem detection table lacks Dependabot's dedicated uv ecosystem
- **Issue #731** (closed): deps: define the evidence bar for PR review when the repo has no CI

### 2026-10-31
- **PR #724**: fix: skip SQL DDL scan of heredoc bodies fed to inert consumers
- **Issue #721** (closed): guards.sqlDdl blocks a gh comment or issue body whose prose contains a DDL phrase; match only commands that can execute SQL

