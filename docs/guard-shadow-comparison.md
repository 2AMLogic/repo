# Guard shadow comparison

Bash remains the default for Repo Skills. The pinned `loom-guard` 0.2.0 gives
weaker answers on the Bash guard's regression fixtures, including when its
standard rules enforce their declared actions. [Default switch tracking issue](https://github.com/2AMLogic/repo/issues/1628)

## Run and results

The run used the Linux x86_64 musl release from the archive pinned in
`lib/guard-engine.sh`. The SHA-256 of the unpacked executable was
`42738e3a1b6b20f9be59abb3169c3b44d6240c482fff5e85e43837c10e30d491`.

The runner uses these two policies. The seven catastrophic rules retain their
release actions in both. The fixtures keep their repository settings and
family toggles.

- **Shipped** sets the 55 standard rules to the release's `log` mode.
- **Enforced** sets those rules to their declared `ask` or `deny` action.

**The main table below is out of date.** It was measured before two changes:
any failed parse now takes the Bash decision, and `BASH_ENV` alone no longer
excludes a call. A rerun on 2026-12-30 with both changes was stopped at its
time limit with one of the four partitions of the largest suite unfinished.
The other eight jobs passed and gave these incomplete figures: 6,133 measured
calls, 5,279 distinct evaluations and 3,080 distinct Bash `ask` or `deny`, with
13 fault-injected calls excluded.

| Policy, incomplete rerun | Raw weaker | Effective weaker | Raw stricter | Effective stricter |
|---|---:|---:|---:|---:|
| shipped | 2807 | 2752 | 9 | 9 |
| enforced | 736 | 681 | 654 | 654 |

Regenerate the full table before using it to decide a default switch.

In the earlier run, on 2026-12-30, all six suites passed. The runner measured 8,041 calls,
representing 6,661 distinct evaluations. Bash answered `ask` or `deny` in
3,900 of them. The counts exclude 54 fault-injected calls and 0 inputs
outside the Bash command corpus.

| Policy | Raw weaker | Effective weaker | Raw stricter | Effective stricter |
|---|---:|---:|---:|---:|
| shipped | 3625 | 3557 | 9 | 9 |
| enforced | 1034 | 966 | 729 | 729 |

The ordering is `allow` < `ask` < `deny`. **Raw** compares each binary decision
with the Bash decision. **Effective** applies the hook's verdict checks to each
policy independently. For example, a raw allow with a failed parse takes the
Bash decision. The stricter columns include cases that Bash allowed.

## Repeating the comparison

Use the verified executable from a copy install made with
`./install.sh --guard-engine=rust`. Supply a new output directory outside
scratch space so that the temporary checkout exercises ordinary checkout
policy. Run from the Repo Skills source checkout.

```bash
scripts/guard-shadow-corpus.sh /path/to/verified/loom-guard ../guard-comparison
```

The six suites are the five `hooks/repo/tests/test-guard-destructive*.sh`
files and `test-guard-engine-heredoc-confinement.sh`. The reason-assert suite
tests assertion helpers with canned responses. The other five produce the
measurements. The largest suite runs its four CI partitions. Suite logs and
exit codes are under `suites/` in the output directory.

The recorder passes the configured hook's output and exit status back to each
suite. If the suite selects Rust or shadow, the recorder separately runs the
same payload through forced Bash. For each payload it runs the release binary
with both policies while the fixture still exists. Fixture commands are inputs
to the guards.

`summary.txt` contains the generated table. The runner groups by command,
Bash decision, and each policy's raw decision, effective decision, and parse
status. It replaces random `tmp.XXXXXXXXXX` fixture names with placeholders
in encounter order, preserving repeated references to the same directory
within a command. Calls that a fixture marks with `GUARD_SHADOW_FAULT=1`,
because it breaks the guard on purpose, and inputs outside the Bash command
corpus are excluded before grouping. A startup file alone (`BASH_ENV`) does not
exclude a call. A failed suite, an unfinished record,
or a measurement suite with zero evaluations makes the run fail before it
publishes totals.

## Interpreting the differences

These regression fixtures concentrate on boundary cases. A weaker verdict
counts a policy difference. Some reflect Bash over-caution, including literal
text in an otherwise read-only command. Others reflect differences in shell
parsing, resolution of command words, or repository-specific configuration.
Earlier hand checks also found different enforcement for container volume
removal and cloud resource group deletion. The previously investigated cases are tracked in
[loom-guard#190](https://github.com/2AMLogic/loom-guard/issues/190),
[loom-guard#194](https://github.com/2AMLogic/loom-guard/issues/194), and
[loom-guard#195](https://github.com/2AMLogic/loom-guard/issues/195).

The binary reads the environment and `.loom/config.json`. Repo Skills settings
in `.repo/config.json` and `.claude/skills/repo/config.json`, including
`positionalMaskAllowlist`, `rmAllowDirs`, `readOnlyFastPathExtra`,
`scratchRoot` and `tmpfsScratch`, remain relevant to the default-switch
decision. The integration also depends on upstream's debugging interface
`--verdict`. [Integration tracking issue](https://github.com/2AMLogic/loom-guard/issues/195)

Repeat the comparison on a pin bump and check the override list against the new
release's rule table. The default switch remains gated on the effective results
and review of the remaining differences.
