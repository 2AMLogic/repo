# Guard shadow comparison: `loom-guard` against the bash guard

**Result: `loom-guard` 0.2.0 answers weaker than the bash guard, also with every
rule switched on. `guards.engine` therefore stays `bash` by default** (#1628).

## What was compared

| | |
|---|---|
| Date | 2026-12-29 |
| Release | `loom-guard` 0.2.0, `x86_64-unknown-linux-musl`, the digest pinned in `lib/guard-engine.sh` |
| Bash guard | `hooks/repo/guard-destructive.sh` with the engine unset (its verdicts are those of `2ffa1615`) |
| Corpus | The six defensive suites `hooks/repo/tests/test-guard-destructive*.sh` and `test-guard-engine-heredoc-confinement.sh` |
| Policy `shipped` | The release's own rule modes: 55 of its 62 rules are in `log` mode, so they allow |
| Policy `enforced` | All 55 switched to their own `ask` or `deny` with `REPO_GUARD_MODE_<ID>`, the strictest policy Repo Skills can set from outside |

To repeat it:

```bash
scripts/guard-shadow-corpus.sh <path to loom-guard> <new output dir>
```

Each time a suite runs the bash guard, the script asks the binary about the same
payload, in the same environment, while the fixture still exists. Nothing is
executed: both guards only read the command string.

## Totals

The bash guard answered `ask` or `deny` in 3904 distinct evaluations. Of those:

| Policy | Weaker, from the binary | Weaker, as the hook would answer | Stricter than bash |
|--------|------------------------:|---------------------------------:|-------------------:|
| `shipped` | 3609 | 3541 | 9 |
| `enforced` | 1020 | 952 | 735 |

The hook column hands a `parse: failed` allow back to bash, as
`guard-destructive.sh` does. "Stricter" counts all evaluations, including those
bash allows.

A "distinct evaluation" is one combination of command and verdicts, with
temporary paths normalised. There were 6718, of which 49 ran under `BASH_ENV`
fault injection and are left out of every figure above.

## Weaker verdicts under `enforced`, by the bash guard's reason

| Bash guard's reason | Weaker (binary) | of which unparsed |
|---------------------|----------------:|------------------:|
| Bash could not follow the command (incomplete scan, unknown directory or variable) | 271 | 5 |
| `gh` commands | 140 | 17 |
| Force and discard git operations | 128 | 0 |
| Worktree write confinement | 115 | 18 |
| `rm` scope and protected paths | 102 | 10 |
| Other dangerous patterns | 89 | 14 |
| Primary-checkout mutation | 70 | 1 |
| Cloud, service and credential commands | 58 | 0 |
| SQL | 39 | 2 |
| System lifecycle | 6 | 1 |
| Stash scope | 2 | 0 |

The groups come from matching the text of the bash guard's reason, so read the
boundaries between them as approximate.

"Weaker" means `allow` where bash says `ask` or `deny`, or `ask` where bash says
`deny`. **Not every one is a missed danger**, and they have not all been
classified by hand.

### Checked by hand: real misses

Each was reproduced with the release binary outside the suites, with every rule
enforced:

| Command | Bash | `loom-guard` | Upstream |
|---|---|---|---|
| `!(rm -rf /)`, `!(gh repo delete acme/widgets)` | deny | allow, `understood` (catastrophic tier) | [loom-guard#190](https://github.com/2AMLogic/loom-guard/issues/190) |
| `$(which rm) -rf /etc`, `env -S 'rm -rf /opt/x'` | deny | allow, `unresolved` | [loom-guard#194](https://github.com/2AMLogic/loom-guard/issues/194) |
| `gh pr close 42` with `guards.reversibleGh: true` in `.repo/config.json` | ask | allow (setting not read) | [loom-guard#195](https://github.com/2AMLogic/loom-guard/issues/195) |
| `docker rm "--volumes=true" x` | ask | allow | not filed |
| `az group delete my-rg --yes` | deny | ask (the rule's own action) | not filed |

### Checked by hand: the bash guard is over-cautious

`echo a \& touch <file in the primary checkout>` runs no `touch`, and a `halt`
line in the body of a `cat` here-document runs nothing. Bash denies both;
`loom-guard` allows both.

### A difference of policy

Where the bash guard cannot follow a command (a write target after a computed
command word, a scan that hit its size limit) it denies. `loom-guard` allows
what it cannot resolve.

## Other blockers for the default

- **Settings.** The binary reads the environment and `.loom/config.json`. It
  does not read `.repo/config.json` or `.claude/skills/repo/config.json`, and
  has no `positionalMaskAllowlist`, `rmAllowDirs`, `readOnlyFastPathExtra`,
  `scratchRoot` or `tmpfsScratch`
  ([loom-guard#195](https://github.com/2AMLogic/loom-guard/issues/195)).
- **Completed verdicts.** The wrapper relies on `loom-guard --verdict`, which
  upstream documents for its corpus runner and debugging only (same issue).

## Limits of this run

- The host was heavily loaded. The largest suite (`test-guard-destructive.sh`)
  was run in two overlapping jobs: one from the start to about line 15,800,
  where it was stopped at a time limit, and a second that skipped the guard up
  to line 14,062 and recorded from there to the end. Together they cover the
  suite. The second job ran with `set -e` off, because a skipped section depends
  on the guard's output. The script itself runs each suite once, whole.
- The other five suites ran to their end. One assertion in the large suite
  failed because the throwaway copy sits under `$TMPDIR`, where the guard's
  scratch carve-out applies. One in the heredoc suite was the assertion this
  change updates.
- The suites are the bash guard's own regression fixtures. They are dense in
  adversarial spellings, so the counts are not rates for everyday commands.

## When to run it again

On each bump of the `loom-guard` pin. The default can change when a run shows no
weaker verdict apart from differences listed and accepted here. Re-read the
release's rule table first: a `log` rule missing from the script's list would
stay off under `enforced`.
