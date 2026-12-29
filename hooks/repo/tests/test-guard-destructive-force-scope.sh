#!/usr/bin/env bash
# hooks/repo/tests/test-guard-destructive-force-scope.sh
#
# Force-op scope vs. hooks/repo/guard-destructive.sh (the canonical guard):
# same-command $NAME / $(pwd) / $(cat f) / $(realpath) / $(cd && pwd)
# resolution at the -C / cd operands (loom#6152/#6724/#9885/#7532/#9312/
# #9317/#9405) and quoted cd operands (loom#5372). Bare #NNNN refs are
# 2AMLogic/loom issues.
#
# Ported from 2AMLogic/loom tests/hooks/test-guard-destructive-force-scope.sh.
#
# One slice of the former monolithic tests/hooks/test-guard-destructive.sh,
# split per #7741. Shared fixtures, assertions and catastrophic-phrase payloads
# live in tests/hooks/lib/guard-destructive-harness.sh.
#
# Usage: ./tests/hooks/test-guard-destructive-force-scope.sh

set -euo pipefail

# Only cases that explicitly set CDPATH should exercise search-path lookup (repo#1307).
unset CDPATH

# shellcheck source=tests/hooks/lib/guard-destructive-harness.sh
. "$(CDPATH= cd "$(dirname "$0")" && pwd)/lib/guard-destructive-harness.sh"

echo -e "${YELLOW}--- Force-op branch scope (guards.forceScope / LOOM_FORCE_SCOPE) (#3674) ---${NC}"
# =========================================================================
#
# guards.forceScope controls branch-aware handling of git push --force / -f /
# --force-with-lease and git reset --hard:
#   "all"       (default) — every force op asks (byte-for-byte pre-#3674).
#   "protected"           — ask only when the resolved target is a protected
#                           branch (repo default / main / master) or the branch
#                           identity is ambiguous (detached HEAD); own working
#                           branches pass through.
#   "off"                 — never ask/deny; the ALWAYS_BLOCK main/master
#                           force-push hard-denies STILL apply.
#
# Fresh `git init` repos here default to main or master (git-version-dependent);
# both are in the protected literal set, so default-branch cases work either way.
# A LOOM_DEFAULT_BRANCH seam drives the non-main/master default-branch cases
# (exercising resolve_default_branch(), not just the main/master literals).

# Configure a small git repo with forceScope config + optional branch setup.
git -c init.defaultBranch=master >/dev/null 2>&1 || true

# ---- Default state (forceScope absent → "all"): existing behaviour preserved. ----
FORCE_ALL_REPO=$(make_sql_repo '{"champion":{"auto_merge_max_lines":200}}')
assert_ask "forceScope default(all): force-push to a working branch still asks" \
    "git push --force origin feature/my-branch" "$FORCE_ALL_REPO"
assert_ask "forceScope default(all): git reset --hard still asks" \
    "git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask "forceScope default(all): force-with-lease still asks" \
    "git push --force-with-lease origin feature/x" "$FORCE_ALL_REPO"

# ---- protected mode: default-branch repo (checked-out branch is main/master). ----
FORCE_PROT_DEFAULT=$(make_sql_repo '{"guards":{"forceScope":"protected"}}')
# reset --hard while on the default branch → protected → ask.
assert_ask "forceScope protected: reset --hard on default branch asks" \
    "git reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"
# force-push resolving HEAD to the default branch → ask.
assert_ask "forceScope protected: force-push HEAD (resolves to default branch) asks" \
    "git push --force origin HEAD" "$FORCE_PROT_DEFAULT"
# force-push to a non-default working branch → allow.
assert_allow "forceScope protected: force-push to working branch allowed" \
    "git push --force origin feature/my-branch" "$FORCE_PROT_DEFAULT"
# force-push naming a bare ref with a leading '+' (stripped) → working branch allow.
assert_allow "forceScope protected: force-push +feature/x (plus stripped) allowed" \
    "git push -f origin +feature/x" "$FORCE_PROT_DEFAULT"
# <src>:<dst> refspec targeting a working branch → allow.
assert_allow "forceScope protected: force-push HEAD:feature/x refspec allowed" \
    "git push --force origin HEAD:feature/x" "$FORCE_PROT_DEFAULT"

# ---- protected mode with a non-main/master default branch (LOOM_DEFAULT_BRANCH). ----
# Exercises resolve_default_branch() rather than the main/master literals.
assert_ask_env "forceScope protected: force-push to configured default branch (develop) asks" \
    "LOOM_DEFAULT_BRANCH=develop" "git push --force origin develop" "$FORCE_PROT_DEFAULT"
assert_ask_env "forceScope protected: force-push HEAD:develop to default branch asks" \
    "LOOM_DEFAULT_BRANCH=develop" "git push --force origin HEAD:develop" "$FORCE_PROT_DEFAULT"
assert_ask_env "forceScope protected: force-push +develop (plus stripped) to default asks" \
    "LOOM_DEFAULT_BRANCH=develop" "git push -f origin +develop" "$FORCE_PROT_DEFAULT"
assert_allow_env "forceScope protected: force-push to feature/x when default=develop allowed" \
    "LOOM_DEFAULT_BRANCH=develop" "git push --force origin feature/x" "$FORCE_PROT_DEFAULT"

# ---- protected mode: working-branch repo (reset/push resolve to a feature branch). ----
FORCE_PROT_FEATURE=$(make_sql_repo '{"guards":{"forceScope":"protected"}}')
git -C "$FORCE_PROT_FEATURE" checkout -q -b feature/work 2>/dev/null || \
    git -C "$FORCE_PROT_FEATURE" checkout -q -b feature/work
assert_allow "forceScope protected: reset --hard on own working branch allowed" \
    "git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_allow "forceScope protected: bare force-push (no refspec) on working branch allowed" \
    "git push --force" "$FORCE_PROT_FEATURE"

# ---- protected mode: detached HEAD → ambiguous → ask (never silently allow). ----
FORCE_PROT_DETACHED=$(make_sql_repo '{"guards":{"forceScope":"protected"}}')
git -C "$FORCE_PROT_DETACHED" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$FORCE_PROT_DETACHED" checkout -q --detach
assert_ask "forceScope protected: reset --hard on detached HEAD asks (ambiguous)" \
    "git reset --hard HEAD~1" "$FORCE_PROT_DETACHED"

# ---- protected mode: git -C <other repo> resolves cwd from the -C argument. ----
# Command runs with the hook cwd = default-branch repo, but -C points at the
# feature-branch repo, so the target resolves to feature/work → allow. Without
# -C the same command would resolve the default branch and ask.
assert_allow "forceScope protected: git -C <feature-repo> reset --hard honors -C cwd" \
    "git -C $FORCE_PROT_FEATURE reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"

# ---- off mode: force ops bypass entirely; main/master hard-deny still applies. ----
FORCE_OFF_REPO=$(make_sql_repo '{"guards":{"forceScope":"off"}}')
assert_allow "forceScope off: force-push to a non-protected branch bypassed" \
    "git push --force origin develop" "$FORCE_OFF_REPO"
assert_allow "forceScope off: reset --hard bypassed" \
    "git reset --hard HEAD~1" "$FORCE_OFF_REPO"
assert_deny "forceScope off: explicit force-push to main STILL hard-denied (ALWAYS_BLOCK)" \
    "git push --force origin main" "$FORCE_OFF_REPO"
assert_deny "forceScope off: explicit force-push to master STILL hard-denied (ALWAYS_BLOCK)" \
    "git push -f origin master" "$FORCE_OFF_REPO"

# ---- Env overrides config for the toggle itself. ----
# LOOM_FORCE_SCOPE=all overrides config "protected" → ask even on a working branch.
assert_ask_env "forceScope: LOOM_FORCE_SCOPE=all overrides config protected (working branch asks)" \
    "LOOM_FORCE_SCOPE=all" "git push --force origin feature/my-branch" "$FORCE_PROT_DEFAULT"
# LOOM_FORCE_SCOPE=off overrides config "protected" → allow even on default branch.
assert_allow_env "forceScope: LOOM_FORCE_SCOPE=off overrides config protected (default branch allowed)" \
    "LOOM_FORCE_SCOPE=off" "git reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"
# LOOM_FORCE_SCOPE=protected overrides a config "all" for a working branch → allow.
assert_allow_env "forceScope: LOOM_FORCE_SCOPE=protected overrides config-absent all (working branch allowed)" \
    "LOOM_FORCE_SCOPE=protected" "git push --force origin feature/x" "$FORCE_PROT_FEATURE"

# ---- Malformed / out-of-range config falls through to "all" (asks). ----
FORCE_BAD_REPO=$(make_sql_repo '{ this is not valid json ')
assert_ask "forceScope malformed-config: falls through to all (force-push asks)" \
    "git push --force origin feature/x" "$FORCE_BAD_REPO"
FORCE_BOGUS_REPO=$(make_sql_repo '{"guards":{"forceScope":"bogus"}}')
assert_ask "forceScope out-of-range value: falls through to all (reset asks)" \
    "git reset --hard HEAD~1" "$FORCE_BOGUS_REPO"

# ---- forceScope must NOT weaken unrelated guards, and main/master deny holds in every mode. ----
assert_deny "forceScope protected: explicit force-push to main STILL hard-denied" \
    "git push --force origin main" "$FORCE_PROT_DEFAULT"
assert_deny_env "forceScope all(env): explicit force-with-lease to main STILL hard-denied" \
    "LOOM_FORCE_SCOPE=all" "git push --force-with-lease origin main" "$FORCE_PROT_DEFAULT"
assert_deny "forceScope protected: gh repo delete still blocked" \
    "gh repo delete myrepo --yes" "$FORCE_PROT_DEFAULT"
# A commit message merely MENTIONING --force / rm -rf is not a force op → allow.
assert_allow "forceScope protected: commit message mentioning --force is not a force op" \
    'git commit -m "document --force handling and rm -rf cleanup"' "$FORCE_PROT_DEFAULT"

# ---- protected mode: EVERY positional refspec is resolved, not just the first. ----
# Regression for the multi-refspec gap: parse_force_ops() previously inspected
# only pos[2] (the first refspec), so a protected branch in a non-first refspec
# position slipped through in protected mode. Now every refspec is emitted and
# the caller asks if ANY resolves to a protected/ambiguous target. The protected
# branch literal is assembled from a variable so this test file's own command
# text never contains a raw "push --force origin <protected>" substring that the
# session guard hook would trip on.
_PROT=main
# Protected branch as the SECOND refspec (was silently allowed pre-fix — THE gap).
assert_ask "forceScope protected: multi-refspec force-push with protected 2nd refspec asks" \
    "git push --force origin feature/x $_PROT" "$FORCE_PROT_DEFAULT"
# Protected branch as the FIRST refspec: the raw command carries the
# "push --force origin main" substring, so ALWAYS_BLOCK hard-denies it before the
# force-scope block is ever reached — kept as a control that the deny still holds.
assert_deny "forceScope protected: multi-refspec force-push with protected 1st refspec hard-denied" \
    "git push --force origin $_PROT feature/x" "$FORCE_PROT_DEFAULT"
# Protected branch in a non-first <src>:<dst> refspec is resolved to <dst> and asks.
assert_ask "forceScope protected: multi-refspec force-push with protected dst in 2nd refspec asks" \
    "git push --force origin feature/x HEAD:$_PROT" "$FORCE_PROT_DEFAULT"
# Configured non-main/master default branch in a non-first refspec → resolved → ask.
assert_ask_env "forceScope protected: multi-refspec with default branch (develop) 2nd refspec asks" \
    "LOOM_DEFAULT_BRANCH=develop" "git push --force origin feature/x develop" "$FORCE_PROT_DEFAULT"
# Multiple non-protected refspecs → every target resolves to a working branch → allow.
assert_allow "forceScope protected: multi-refspec force-push, all working branches allowed" \
    "git push --force origin feature/x feature/y" "$FORCE_PROT_DEFAULT"
# Multiple non-protected refspecs including a stripped '+' and a <src>:<dst> form → allow.
assert_allow "forceScope protected: multi-refspec force-push +feature/x and HEAD:feature/y allowed" \
    "git push -f origin +feature/x HEAD:feature/y" "$FORCE_PROT_DEFAULT"
# In "all" mode, a multi-refspec force-push still asks (unchanged behaviour).
assert_ask "forceScope default(all): multi-refspec force-push asks" \
    "git push --force origin feature/x feature/y" "$FORCE_ALL_REPO"

# ---- protected mode: `cd <worktree> &&` prefix before an "@HEAD@"-target force
# op (#5156). ----
# Regression: the hook's reported session cwd can still be the MAIN repo root
# while the COMMAND itself first `cd`s into a linked worktree and
# force-operates on that worktree's own already-checked-out branch — a
# routine, safe operation (e.g. fast-forwarding a worktree to its own
# just-pushed/rebased branch). Before the #5156 fix, "@HEAD@" branch-identity
# resolution for a hard reset / refspec-less force-push fell back to the raw
# session cwd whenever no explicit `-C` flag was present, so it queried the
# checked-out branch of the MAIN root (protected) instead of the worktree's own
# feature branch, and incorrectly asked citing the protected branch. A REAL
# linked `git worktree add` fixture is used (not a plain subdirectory) so the
# worktree genuinely has its own independent HEAD, mirroring make_wt_repo_linked
# above.
FORCE_CD_REPO=$(mktemp -d 2>/dev/null)
FORCE_CD_REPO=$(cd "$FORCE_CD_REPO" && pwd -P)
git -C "$FORCE_CD_REPO" init -q >/dev/null 2>&1
mkdir -p "$FORCE_CD_REPO/.loom"
printf '%s' '{"guards":{"forceScope":"protected"}}' > "$FORCE_CD_REPO/.loom/config.json"
# .loom/config.json must be COMMITTED (not left untracked) so it is present in
# the linked worktree's own checkout too -- force_scope_mode() resolves
# REPO_ROOT from `git rev-parse --show-toplevel` on the hook's OWN reported
# cwd, which for a cwd inside the worktree is the WORKTREE root, not this main
# root; an untracked file here would be invisible from there.
git -C "$FORCE_CD_REPO" add .loom/config.json >/dev/null 2>&1
git -C "$FORCE_CD_REPO" -c user.email=loom@test -c user.name=loom \
    commit -q -m init >/dev/null 2>&1
mkdir -p "$FORCE_CD_REPO/.loom/worktrees"
git -C "$FORCE_CD_REPO" worktree add -q "$FORCE_CD_REPO/.loom/worktrees/issue-1" \
    -b feature/issue-1 >/dev/null 2>&1
FORCE_CD_WT="$FORCE_CD_REPO/.loom/worktrees/issue-1"

# Hook cwd = MAIN repo root; command cd's into the worktree, then hard-resets
# the worktree's own already-checked-out branch -> must ALLOW (the false-ask
# this issue fixes).
assert_allow "forceScope protected (#5156): cd into worktree then reset --hard own branch allows (hook cwd=main root)" \
    "cd $FORCE_CD_WT && git reset --hard origin/feature/issue-1" "$FORCE_CD_REPO"
# Same effective operation with the hook cwd already AT the worktree -> must
# also ALLOW (this was already correct pre-fix; kept as a matching control).
assert_allow "forceScope protected (#5156): reset --hard own branch allows (hook cwd=worktree already)" \
    "git reset --hard origin/feature/issue-1" "$FORCE_CD_WT"
# A refspec-less force-push after a cd-prefix resolves "@HEAD@" the same way ->
# ALLOW.
assert_allow "forceScope protected (#5156): cd into worktree then bare force-push allows (hook cwd=main root)" \
    "cd $FORCE_CD_WT && git push --force" "$FORCE_CD_REPO"

# Control: cd-ing BACK into the main (protected-branch) root and hard-resetting
# there must still ASK -- the fix must never widen an allow past a genuine
# protected-branch target.
assert_ask "forceScope protected (#5156): cd into main root then reset --hard still asks (hook cwd=worktree)" \
    "cd $FORCE_CD_REPO && git reset --hard HEAD~1" "$FORCE_CD_WT"
# Control: cd into a directory with no real git checkout must stay ambiguous ->
# ASK, never silently allow ("never widen a deny into an allow").
assert_ask "forceScope protected (#5156): cd into an unresolvable directory still asks (ambiguous)" \
    "cd /nonexistent-dir-5156-does-not-exist && git reset --hard HEAD~1" "$FORCE_CD_REPO"
# Control: an explicit branch refspec is untouched by cd-tracking -- a
# cd-prefixed push naming a protected branch by refspec still asks (it was
# already correctly resolved from the refspec text, not cwd/HEAD).
assert_ask_env "forceScope protected (#5156): cd-prefixed push naming a protected refspec branch still asks (explicit-refspec path untouched)" \
    "LOOM_DEFAULT_BRANCH=develop" "cd $FORCE_CD_WT && git push --force origin develop" "$FORCE_CD_REPO"

# #5315: the SAME cd-tracking here now tilde/$HOME-expands its argument via
# expand_cd_arg(). With HOME set to the main repo root, `cd ~/.loom/worktrees/
# issue-1` must resolve to the worktree exactly like the literal-path control
# at the top of this block -> hard-resetting the worktree's own branch ALLOWS.
# Pre-#5315 the literal `~` was joined onto curcwd (`<main>/~/.loom/...`), a
# bogus path whose HEAD cannot resolve -> the guard would have (wrongly) asked.
assert_allow_env "forceScope protected (#5315): 'cd ~/.loom/worktrees/issue-1' (HOME=main root) then reset --hard own branch allows" \
    "HOME=$FORCE_CD_REPO" "cd ~/.loom/worktrees/issue-1 && git reset --hard origin/feature/issue-1" "$FORCE_CD_REPO"
# Control: cd back into the main (protected) root via a bare `~` must still ASK
# -- the expansion must never widen an ask into an allow.
assert_ask_env "forceScope protected (#5315): 'cd ~' (HOME=main root) then reset --hard still asks (no widening)" \
    "HOME=$FORCE_CD_REPO" "cd ~ && git reset --hard HEAD~1" "$FORCE_CD_WT"
# Control: a QUOTED tilde is not expanded -> the cd resolves to a bogus literal
# path -> ambiguous -> ASK (fail-closed), never silently allowed.
assert_ask_env "forceScope protected (#5315): 'cd '\''~/.loom/worktrees/issue-1'\''' (quoted tilde stays literal) still asks (ambiguous)" \
    "HOME=$FORCE_CD_REPO" "cd '~/.loom/worktrees/issue-1' && git reset --hard origin/feature/issue-1" "$FORCE_CD_REPO"

# #5372: parse_force_ops()'s `cd`-argument classification now reuses
# strip_cd_quoting() (#5363), mirroring extract_write_targets(). A FULLY
# quoted absolute `cd` argument ('<worktree>' / "<worktree>") starts with a
# quote character rather than `/`, so the pre-#5372 naive `~ /^\//` test
# misclassified it RELATIVE and joined it onto curcwd (`<main-root>/'<wt>'`,
# a nonexistent path) instead of recognizing it as absolute -- headcpath
# resolved to an unresolvable directory and the guard fell back to ASK
# (fail-closed, never a bypass -- this feeds the ask-gate, not
# write-confinement). Post-fix it correctly resolves to the worktree's own
# checked-out branch -> ALLOW.
for _q5372 in "'" '"'; do
    assert_allow "forceScope protected (#5372): cd ${_q5372}-quoted worktree path && reset --hard own branch allows (hook cwd=main root)" \
        "cd ${_q5372}$FORCE_CD_WT${_q5372} && git reset --hard origin/feature/issue-1" "$FORCE_CD_REPO"
done
unset _q5372

# PARTIALLY quoted absolute `cd` argument -- the quote closes MID-TOKEN
# (e.g. '<parent>'/issue-1) -- is also now classified ABSOLUTE (mirrors the
# extract_write_targets() partial-quote fixture, #5363 probe A).
assert_allow "forceScope protected (#5372): cd PARTIALLY-quoted worktree path && reset --hard own branch allows (hook cwd=main root)" \
    "cd '$FORCE_CD_REPO/.loom/worktrees'/issue-1 && git reset --hard origin/feature/issue-1" "$FORCE_CD_REPO"

# Control: an unbalanced/unterminated quote keeps today's verdict (ASK) --
# strip_cd_quoting()'s fallback contract never widens ambiguity into an
# allow.
assert_ask "forceScope protected (#5372): unbalanced leading single-quote in cd argument keeps today's ask" \
    "cd '$FORCE_CD_WT && git reset --hard origin/feature/issue-1" "$FORCE_CD_REPO"

# Control: cd-ing (quoted) BACK into the main (protected-branch) root and
# hard-resetting there must still ASK -- the fix must never widen an allow
# past a genuine protected-branch target.
assert_ask "forceScope protected (#5372): cd quoted main root then reset --hard still asks (hook cwd=worktree)" \
    "cd '$FORCE_CD_REPO' && git reset --hard HEAD~1" "$FORCE_CD_WT"

rm -rf "$FORCE_CD_REPO"

# ---- force-op:detached (#5772): a known-safe reset RECOVERY target in a ----
# ---- Loom-managed worktree must not stall on the transient detached-HEAD ----
# ---- state alone.                                                       ----
#
# Guard-decision telemetry (#3898) showed force-op:detached firing at ASK
# tier -- no human to answer in a headless run -- for the SAME shape every
# time: an operator/role resetting a worktree it already owns back to
# origin/main or plain HEAD via `git -C "$WT" reset --hard ...` while that
# worktree happened to be in a detached-HEAD state at the time. `reset
# --hard` never switches branches, so a detached worktree has no branch ref
# to protect in the first place -- the RESET TARGET itself (parsed via
# parse_force_ops()'s third field, see its header comment) is what actually
# matters, and "origin/main"/"origin/master"/"origin/<default>"/"HEAD" name
# nothing protected. The exemption is deliberately narrow: it requires BOTH
# a recognized recovery-target literal AND a cwd that resolves inside a
# Loom-managed worktree (`.loom-managed` sentinel) -- never the main
# checkout, never an unrecognized target, never a push (which mutates a
# remote, a materially different risk this exemption does not touch).
FORCE_DETACHED_WT_REPO=$(mktemp -d 2>/dev/null)
FORCE_DETACHED_WT_REPO=$(cd "$FORCE_DETACHED_WT_REPO" && pwd -P)
git -C "$FORCE_DETACHED_WT_REPO" init -q >/dev/null 2>&1
mkdir -p "$FORCE_DETACHED_WT_REPO/.loom"
printf '%s' '{"guards":{"forceScope":"protected"}}' > "$FORCE_DETACHED_WT_REPO/.loom/config.json"
git -C "$FORCE_DETACHED_WT_REPO" add .loom/config.json >/dev/null 2>&1
git -C "$FORCE_DETACHED_WT_REPO" -c user.email=loom@test -c user.name=loom \
    commit -q -m init >/dev/null 2>&1
mkdir -p "$FORCE_DETACHED_WT_REPO/.loom/worktrees"
git -C "$FORCE_DETACHED_WT_REPO" worktree add -q "$FORCE_DETACHED_WT_REPO/.loom/worktrees/issue-2" \
    -b feature/issue-2 >/dev/null 2>&1
FORCE_DETACHED_WT="$FORCE_DETACHED_WT_REPO/.loom/worktrees/issue-2"
# Mirrors write_loom_sentinel() in defaults/scripts/worktree.sh exactly (#7530
# reads the `# Branch: ` line as the worktree's authoritative own-branch
# record) -- a bare `: >` sentinel (pre-#7530) had no such line.
cat > "$FORCE_DETACHED_WT/.loom-managed" <<'EOF'
# Loom-managed worktree marker
# Created by .loom/scripts/worktree.sh
# Issue: 2
# Branch: feature/issue-2
# Removing this file makes Loom treat the worktree as user-owned and refuse
# to clean it up automatically.
EOF
git -C "$FORCE_DETACHED_WT" checkout -q --detach >/dev/null 2>&1

assert_allow "force-op:detached (#5772): git -C <managed worktree, detached HEAD> reset --hard origin/main allows" \
    "git -C $FORCE_DETACHED_WT reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached (#5772): git -C <managed worktree, detached HEAD> reset --hard origin/master allows" \
    "git -C $FORCE_DETACHED_WT reset --hard origin/master" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached (#5772): git -C <managed worktree, detached HEAD> reset --hard HEAD allows (explicit HEAD)" \
    "git -C $FORCE_DETACHED_WT reset --hard HEAD" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached (#5772): bare 'git reset --hard' (no target, hook cwd=managed worktree, detached HEAD) allows (defaults to HEAD)" \
    "git reset --hard" "$FORCE_DETACHED_WT"
assert_allow "force-op:detached (#5772): cd into managed worktree (detached HEAD) then reset --hard origin/main allows (cd form, hook cwd=main root)" \
    "cd $FORCE_DETACHED_WT && git reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow_env "force-op:detached (#5772): reset --hard origin/<configured default branch> allows (resolve_default_branch path)" \
    "LOOM_DEFAULT_BRANCH=develop" "git -C $FORCE_DETACHED_WT reset --hard origin/develop" "$FORCE_DETACHED_WT_REPO"

# Control: an unrecognized reset target on a detached managed worktree still
# asks -- the exemption is narrow, never a blanket "detached is fine".
assert_ask "force-op:detached (#5772): git -C <managed worktree, detached HEAD> reset --hard to an unrecognized target still asks" \
    "git -C $FORCE_DETACHED_WT reset --hard some-other-branch" "$FORCE_DETACHED_WT_REPO"
# Control: a bare local-branch-shaped literal ("main", not "origin/main") is
# NOT in the recognized recovery-literal set -- still asks.
assert_ask "force-op:detached (#5772): git -C <managed worktree, detached HEAD> reset --hard to bare 'main' (not origin/main) still asks" \
    "git -C $FORCE_DETACHED_WT reset --hard main" "$FORCE_DETACHED_WT_REPO"
# Control: the same recognized target (origin/main) with a detached HEAD but
# OUTSIDE any Loom-managed worktree still asks -- reuses FORCE_PROT_DETACHED
# (detached HEAD, no `.loom-managed` sentinel anywhere in its path).
assert_ask "force-op:detached (#5772): reset --hard origin/main on a detached HEAD OUTSIDE a managed worktree still asks (no sentinel)" \
    "git reset --hard origin/main" "$FORCE_PROT_DETACHED"
# Control: the exemption is reset-only -- a bare force-PUSH on the very same
# detached, managed worktree still asks (mutating a remote is a materially
# different risk this exemption does not touch).
assert_ask "force-op:detached (#5772): bare force-push (not reset) on detached HEAD in a managed worktree still asks (exemption is reset-only)" \
    "git push --force" "$FORCE_DETACHED_WT"

# ---- #6152: SAME-COMMAND $VAR resolution at the -C/cd cwd-capture points ----
#
# #5775 (immediately above) added the managed-worktree detached-HEAD reset-
# recovery allowlist, but only worked when the `-C`/`cd` argument was a
# LITERAL path. Guard-decision telemetry (#3898) kept showing force-op:detached
# firing at ASK for the Guide role's own `docs-guide-lock.sh release` path,
# which threads its cwd through a shell variable assigned on a preceding line:
#
#   DOCS_WT="/path/to/.loom/worktrees/docs-guide"
#   git -C "$DOCS_WT" reset --hard HEAD
#
# parse_force_ops() captured `cpath`/`cdarg` as the literal unexpanded "$VAR"
# token (no call to resolve_var()), so `_in_any_managed_worktree` downstream
# always got an empty/non-absolute cwd and could never recognize the target
# as safe -- the exact #5775 allowlist decided this shape was fine, but the
# guard could never SEE that. Reuses FORCE_DETACHED_WT / FORCE_DETACHED_WT_REPO
# (still detached HEAD, `.loom-managed` sentinel present) from the block above.
assert_allow "force-op:detached + \$VAR resolution (#6152): DOCS_WT assigned then git -C \"\$DOCS_WT\" reset --hard HEAD allows" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
git -C \"\$DOCS_WT\" reset --hard HEAD" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$VAR resolution (#6152): DOCS_WT assigned then git -C \"\$DOCS_WT\" reset --hard origin/main allows" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$VAR resolution (#6152): braced \${DOCS_WT} form in -C also resolves and allows" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
git -C \"\${DOCS_WT}\" reset --hard HEAD" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$VAR resolution (#6152): cd \"\$DOCS_WT\" && git reset --hard origin/main allows (cd-prefix form, hook cwd=main root)" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
cd \"\$DOCS_WT\" && git reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# Control: an UNRESOLVABLE variable (no matching same-command assignment at
# all) must NOT be guessed -- stays exactly the pre-#6152 literal-unexpanded-
# token treatment, so it keeps asking (fail-toward-asking unchanged).
assert_ask "force-op:detached + \$VAR resolution (#6152): unresolvable \$VAR in -C (no matching assignment) still asks" \
    "git -C \"\$NOSUCHVARFORLOOMTEST6152\" reset --hard HEAD" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached + \$VAR resolution (#6152): unresolvable \$VAR in cd prefix (no matching assignment) still asks" \
    "cd \"\$NOSUCHVARFORLOOMTEST6152\" && git reset --hard HEAD" "$FORCE_DETACHED_WT_REPO"
# Control: a $VAR assigned from ANOTHER unresolved $VAR (chained -- this
# single-pass resolver deliberately does not follow chains, mirrors the
# #4881 write-confinement chained-$VAR fixture) also stays fail-closed.
assert_ask "force-op:detached + \$VAR resolution (#6152): \$VAR assigned from an unresolved \$VAR (chained) stays fail-closed, still asks" \
    "DOCS_WT=\"\$SOMETHINGUNKNOWN6152\"
git -C \"\$DOCS_WT\" reset --hard HEAD" "$FORCE_DETACHED_WT_REPO"
# Control: the resolved value must still respect the existing recovery-target
# allowlist -- an unrecognized reset TARGET via a resolved $VAR cwd still
# asks (the exemption narrows the cwd-resolution gap, not the target check).
assert_ask "force-op:detached + \$VAR resolution (#6152): DOCS_WT resolves but reset target is unrecognized -- still asks" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
git -C \"\$DOCS_WT\" reset --hard some-other-branch" "$FORCE_DETACHED_WT_REPO"

# ---- #6724: NAME=$(pwd) capture of a proven same-command `cd`, at the -C/cd ----
# ---- cwd-capture points.                                                    ----
#
# #6152 (immediately above) resolves a same-command `$VAR` at the -C/cd
# capture points, but only when record_assign() captured a LITERAL string.
# Guard-decision telemetry (#3898) showed force-op:detached firing at ASK for
# the exact shape below -- a worktree path resolved via `cd <path>` followed
# by capturing the NEW cwd into a variable with `WORKTREE_ABS="$(pwd)"`,
# rather than a static string in the command text -- because record_assign()
# stores the substitution TEXT "$(pwd)" verbatim and resolve_var()'s
# chain-refusal guard (it starts with "$") correctly refuses to touch it.
# Reuses FORCE_DETACHED_WT / FORCE_DETACHED_WT_REPO (still detached HEAD,
# `.loom-managed` sentinel present) from the block above.
assert_allow "force-op:detached + \$(pwd) capture (#6724): cd <worktree> then WORKTREE_ABS=\"\$(pwd)\" then git -C \"\$WORKTREE_ABS\" reset --hard allows" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\"\$(pwd)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(pwd) capture (#6724): braced \${WORKTREE_ABS} form also resolves and allows" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\"\$(pwd)\"
git -C \"\${WORKTREE_ABS}\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(pwd) capture (#6724): backtick-substitution spelling WORKTREE_ABS=\`pwd\` also resolves and allows" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\"\`pwd\`\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(pwd) capture (#6724): unquoted WORKTREE_ABS=\$(pwd) also resolves and allows" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\$(pwd)
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# #9885: a $(pwd) capture with NO preceding same-command `cd` resolves and
# allows. curcwd is seeded from startcwd (the hook's own already-trusted
# invocation cwd) and is untouched here since nothing `cd`s -- a bare,
# argument-less `pwd` evaluated at that point is BY DEFINITION exactly
# startcwd, not a guess, so this is no weaker a trust assumption than the
# `-C`/`cd` capture points' own `[[ -z "$_fcwd" ]] && _fcwd="$CWD"` fallback
# already makes unconditionally when no `-C`/`cd` is given at all. This was
# previously a false positive (51 guard-decision-telemetry occurrences, filed
# as #9885): the hook's own cwd here IS the detached worktree, but the
# unresolved literal "$WORKTREE_ABS" text reaching the consumption site as a
# non-empty `_fcpath` suppressed that same fallback from ever using $CWD.
assert_allow "force-op:detached + \$(pwd) capture (#9885): \$(pwd) capture with NO preceding cd now resolves and allows" \
    "WORKTREE_ABS=\"\$(pwd)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT"
# The issue's own exact reproduction shape: fetch + reset + set-upstream-to,
# chained on separate lines, no leading cd.
recovery_command='WORKTREE_ABS="$(pwd)"
git -C "$WORKTREE_ABS" fetch origin
git -C "$WORKTREE_ABS" reset --hard origin/main
git -C "$WORKTREE_ABS" branch --set-upstream-to=origin/main'
color_config="$TEST_REPO/color.gitconfig"
git config --file "$color_config" color.ui auto
# The plain-fetch proof trusts the system Git only: the guard requires the
# selected `git` to be the file found on the system search path (repo#978).
# The positive cases below select it explicitly instead of inheriting the
# suite's PATH, where another Git can come first and every case answered ask.
fetch_system_path=$(command -p getconf PATH)
system_git=$(PATH="$fetch_system_path" type -P git)
system_git_bin="$TEST_REPO/system-git"
mkdir "$system_git_bin"
ln -s "$system_git" "$system_git_bin/git"
system_git_path="$system_git_bin:$PATH"
# A different executable ahead of the system Git stays outside that trust rule,
# even one that only forwards to the system Git.
alternate_git_bin="$TEST_REPO/alternate-git"
mkdir "$alternate_git_bin"
cat > "$alternate_git_bin/git" <<EOF
#!/bin/sh
exec "$system_git" "\$@"
EOF
chmod +x "$alternate_git_bin/git"
alternate_git_path="$alternate_git_bin:$PATH"
for global_config in /dev/null "$color_config"; do
    PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$global_config" assert_allow \
        "#9885 fetch and recover with global config ${global_config##*/}" "$recovery_command" "$FORCE_DETACHED_WT"
done
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$color_config" assert_allow \
    "a leading comment preserves the pwd capture used for fetch recovery" \
    $'# recovery\n'"$recovery_command" "$FORCE_DETACHED_WT"
# repo#909: a dispatched session exports its git config overrides as
# GIT_CONFIG_COUNT / GIT_CONFIG_KEY_<n> / GIT_CONFIG_VALUE_<n> pairs
# (spawn-claude.sh injects user.useConfigOnly=true). Each pair is set on the
# guard invocation, not on the suite's environment, so the cases hold whether
# or not the suite itself inherits a pair (repo#906).
with_config_override() {
    local count="$1" key="$2" value="$3"
    shift 3
    GIT_CONFIG_COUNT="$count" GIT_CONFIG_KEY_0="$key" GIT_CONFIG_VALUE_0="$value" "$@"
}
for global_config in /dev/null "$color_config"; do
    PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$global_config" with_config_override 1 user.useConfigOnly true assert_allow \
        "#9885 fetch and recover with global config ${global_config##*/} and the dispatched GIT_CONFIG pair" \
        "$recovery_command" "$FORCE_DETACHED_WT"
    PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$global_config" with_config_override 0 '' '' assert_allow \
        "#9885 fetch and recover with global config ${global_config##*/} and GIT_CONFIG_COUNT=0" \
        "$recovery_command" "$FORCE_DETACHED_WT"
done
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$color_config" with_config_override 1 user.useConfigOnly true assert_allow \
    "a leading comment preserves the pwd capture used for fetch recovery with the dispatched GIT_CONFIG pair" \
    $'# recovery\n'"$recovery_command" "$FORCE_DETACHED_WT"
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$color_config" with_config_override 0 '' '' assert_allow \
    "a leading comment preserves the pwd capture used for fetch recovery with GIT_CONFIG_COUNT=0" \
    $'# recovery\n'"$recovery_command" "$FORCE_DETACHED_WT"
# Control: an injected key meets the same key list as a key from a config
# file, so it cannot preserve checkout evidence either -- whatever its case,
# whatever it rewrites, and even when it is merely unlisted. Git refuses to
# read a malformed pair at all, which fails closed the same way.
for injected_pair in 'core.hooksPath=/nonexistent' 'Core.HooksPath=/nonexistent' \
    'core.fsmonitor=fixture' 'core.sshCommand=fixture' 'foo.bar=true' \
    'url.https://example.invalid/.insteadOf=origin' 'include.path=/nonexistent'; do
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null with_config_override 1 \
        "${injected_pair%%=*}" "${injected_pair#*=}" assert_ask_reason_matches \
        "a GIT_CONFIG pair injecting ${injected_pair%%=*} cannot preserve checkout evidence" \
        "$recovery_command" 'branch it acts on is unknown' "$FORCE_DETACHED_WT"
done
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null with_config_override abc '' '' assert_ask \
    "a malformed GIT_CONFIG_COUNT cannot preserve checkout evidence" \
    "$recovery_command" "$FORCE_DETACHED_WT"
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null with_config_override 1 '' '' assert_ask \
    "a GIT_CONFIG pair with an empty key cannot preserve checkout evidence" \
    "$recovery_command" "$FORCE_DETACHED_WT"
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null with_config_override 1 credential.helper fixture assert_allow \
    "a GIT_CONFIG pair injecting credential.helper preserves the checkout while the origin URL is the local path origin" \
    "$recovery_command" "$FORCE_DETACHED_WT"
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_PARAMETERS="'user.useConfigOnly=true'" assert_allow \
    "a GIT_CONFIG_PARAMETERS entry with user.useConfigOnly preserves the saved checkout" \
    "$recovery_command" "$FORCE_DETACHED_WT"
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_PARAMETERS="'core.hooksPath'='/nonexistent'" assert_ask_reason_matches \
    "a GIT_CONFIG_PARAMETERS entry injecting core.hooksPath cannot preserve checkout evidence" \
    "$recovery_command" 'branch it acts on is unknown' "$FORCE_DETACHED_WT"
assert_allow "force-op:detached + \$(pwd) capture (#9885): braced \${WORKTREE_ABS} form with NO preceding cd also resolves and allows" \
    "WORKTREE_ABS=\"\$(pwd)\"
git -C \"\${WORKTREE_ABS}\" reset --hard origin/main" "$FORCE_DETACHED_WT"
assert_allow "force-op:detached + \$(pwd) capture (#9885): backtick-substitution spelling WORKTREE_ABS=\`pwd\` with NO preceding cd also resolves and allows" \
    "WORKTREE_ABS=\"\`pwd\`\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT"
assert_allow "force-op:detached + \$(pwd) capture (#9885): unquoted WORKTREE_ABS=\$(pwd) with NO preceding cd also resolves and allows" \
    "WORKTREE_ABS=\$(pwd)
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT"
# Control: the resolved value must still respect the existing recovery-target
# allowlist even with NO preceding cd -- an unrecognized reset TARGET still
# asks (the #9885 widening narrows the cwd-resolution gap only, not the
# target check).
assert_ask "force-op:detached + \$(pwd) capture (#9885): WORKTREE_ABS resolves via no-cd \$(pwd) but reset target is unrecognized -- still asks" \
    "WORKTREE_ABS=\"\$(pwd)\"
git -C \"\$WORKTREE_ABS\" reset --hard some-other-branch" "$FORCE_DETACHED_WT"
# Control: an UNMANAGED directory (detached HEAD, no .loom-managed sentinel,
# reuses FORCE_PROT_DETACHED) with NO preceding cd still asks -- the #9885
# widening only trusts curcwd itself, it does not relax the SEPARATE
# managed-worktree membership check.
assert_ask "force-op:detached + \$(pwd) capture (#9885): WORKTREE_ABS resolves via no-cd \$(pwd) but cwd is NOT a managed worktree -- still asks" \
    "WORKTREE_ABS=\"\$(pwd)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_PROT_DETACHED"

# Control: this fix is scoped to the literal `pwd` substitution only -- any
# other command substitution stays unresolved and still asks.
assert_ask "force-op:detached + \$(pwd) capture (#6724): a non-pwd command substitution stays unresolved, still asks" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\"\$(git rev-parse --show-toplevel)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# Control: a SINGLE-QUOTED '$(pwd)' is a literal string the shell never
# evaluates (not a cwd capture) -- must stay unresolved, still asks.
assert_ask "force-op:detached + \$(pwd) capture (#6724): single-quoted literal '\$(pwd)' is NOT a cwd capture, still asks" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS='\$(pwd)'
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# Control: the resolved value must still respect the existing recovery-target
# allowlist -- an unrecognized reset TARGET via a resolved $(pwd)-captured cwd
# still asks (the exemption narrows the cwd-resolution gap, not the target
# check).
assert_ask "force-op:detached + \$(pwd) capture (#6724): WORKTREE_ABS resolves but reset target is unrecognized -- still asks" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\"\$(pwd)\"
git -C \"\$WORKTREE_ABS\" reset --hard some-other-branch" "$FORCE_DETACHED_WT_REPO"

# ---- #7532: NAME=$(cat <file>) capture of a proven same-command `cd`, at ----
# ---- the -C/cd cwd-capture points.                                      ----
#
# #6724 (immediately above) resolves a same-command `NAME=$(pwd)` capture,
# but guard-decision telemetry (#7419, dated AFTER #6724 merged) showed
# force-op:detached still firing at ASK for a DIFFERENT capture shape -- the
# cwd is round-tripped through a FILE instead of a direct `$(pwd)`
# substitution:
#   cd <worktree>
#   WORKTREE_ABS=$(cat /tmp/worktree_abs_7419.txt)
#   git -C "$WORKTREE_ABS" reset --hard origin/main
# record_assign() stores the substitution TEXT "$(cat <file>)" verbatim, and
# resolve_var()'s chain-refusal guard (it starts with "$") correctly refuses
# to touch it. The guard is a PreToolUse hook -- it evaluates the WHOLE
# command BEFORE any of it runs -- so these tests populate <file> on disk
# with real content BEFORE invoking the guard (mirroring "a file already
# sitting on disk with the cwd, written moments earlier or by any other
# legitimate means"), rather than embedding the write inside the guarded
# command text itself, which the guard never executes. Reuses
# FORCE_DETACHED_WT / FORCE_DETACHED_WT_REPO (still detached HEAD,
# `.loom-managed` sentinel present) from the block above.
FORCE_7532_CATFILE="$(mktemp -u 2>/dev/null)"
FORCE_7532_OTHERFILE="$(mktemp -u 2>/dev/null)"
printf '%s' "$FORCE_DETACHED_WT" > "$FORCE_7532_CATFILE"
printf '%s' "/some/other/path/not-the-worktree" > "$FORCE_7532_OTHERFILE"

assert_allow "force-op:detached + \$(cat <file>) capture (#7532): cd <worktree> then WORKTREE_ABS=\$(cat <file>) then git -C \"\$WORKTREE_ABS\" reset --hard allows" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\$(cat $FORCE_7532_CATFILE)
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cat <file>) capture (#7532): double-quoted whole substitution WORKTREE_ABS=\"\$(cat <file>)\" also resolves and allows" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\"\$(cat $FORCE_7532_CATFILE)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cat <file>) capture (#7532): backtick-substitution spelling WORKTREE_ABS=\`cat <file>\` also resolves and allows" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\"\`cat $FORCE_7532_CATFILE\`\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cat <file>) capture (#7532): braced \${WORKTREE_ABS} form in -C also resolves and allows" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\$(cat $FORCE_7532_CATFILE)
git -C \"\${WORKTREE_ABS}\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cat <file>) capture (#7532): cd \"\$WORKTREE_ABS\" && git reset --hard origin/main allows (cd-prefix form, hook cwd=main root)" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\$(cat $FORCE_7532_CATFILE)
cd \"\$WORKTREE_ABS\" && git reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# Control: a $(cat <file>) capture whose file contents do NOT match the
# same-command `cd` target stays fail-closed -- still asks (AC2).
assert_ask "force-op:detached + \$(cat <file>) capture (#7532): \$(cat <file>) whose contents do NOT match the same-command cd target stays fail-closed, still asks" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\$(cat $FORCE_7532_OTHERFILE)
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# Control: a $(cat <file>) capture whose file does not exist at all stays
# fail-closed -- still asks (unreadable file, same fail-toward-asking default).
assert_ask "force-op:detached + \$(cat <file>) capture (#7532): \$(cat <file>) naming a file that does not exist stays fail-closed, still asks" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\$(cat /tmp/loom-test-7532-does-not-exist-$$.txt)
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# Control: a $(cat <file>) capture with NO preceding same-command `cd` (curcwd
# is only the hook's own default invocation cwd, never proven) must NOT be
# guessed -- stays fail-closed, still asks, mirroring the #6724 $(pwd) control.
assert_ask "force-op:detached + \$(cat <file>) capture (#7532): \$(cat <file>) with NO preceding cd stays fail-closed, still asks" \
    "WORKTREE_ABS=\$(cat $FORCE_7532_CATFILE)
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT"

# Control: this fix is scoped to the literal `cat <file>` substitution only --
# any other command reading the file (e.g. `head -1`) stays unresolved and
# still asks.
assert_ask "force-op:detached + \$(cat <file>) capture (#7532): a non-cat command substitution reading the same file stays unresolved, still asks" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\$(head -1 $FORCE_7532_CATFILE)
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# Control: a SINGLE-QUOTED '$(cat <file>)' is a literal string the shell never
# evaluates (not a capture) -- must stay unresolved, still asks.
assert_ask "force-op:detached + \$(cat <file>) capture (#7532): single-quoted literal '\$(cat <file>)' is NOT a capture, still asks" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS='\$(cat $FORCE_7532_CATFILE)'
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# Control: a relative (non-absolute) <file> argument is left unresolved --
# still asks, mirroring the narrow "only absolute paths are read" scope.
assert_ask "force-op:detached + \$(cat <file>) capture (#7532): a relative <file> argument stays unresolved, still asks" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\$(cat relative-file.txt)
git -C \"\$WORKTREE_ABS\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# Control: the resolved value must still respect the existing recovery-target
# allowlist -- an unrecognized reset TARGET via a resolved $(cat)-captured cwd
# still asks (the exemption narrows the cwd-resolution gap, not the target
# check).
assert_ask "force-op:detached + \$(cat <file>) capture (#7532): WORKTREE_ABS resolves but reset target is unrecognized -- still asks" \
    "cd $FORCE_DETACHED_WT
WORKTREE_ABS=\$(cat $FORCE_7532_CATFILE)
git -C \"\$WORKTREE_ABS\" reset --hard some-other-branch" "$FORCE_DETACHED_WT_REPO"

rm -f "$FORCE_7532_CATFILE" "$FORCE_7532_OTHERFILE"
# ---- #7530: extend the #5772 safe-list to the worktree's OWN tracked ----
# ---- branch, read from the `.loom-managed` sentinel's `# Branch:` line. ----
#
# Guard-decision telemetry (#3898) showed force-op:detached firing at ASK for
# a builder/doctor resyncing its OWN worktree to its OWN `origin/feature/
# issue-N` after an upstream force-push/rebase -- a shape #5772's literal
# HEAD/origin/main/origin/master/origin/<default> allow-list did not cover.
# FORCE_DETACHED_WT's sentinel (above) now records `# Branch: feature/issue-2`,
# matching worktree.sh's write_loom_sentinel() format exactly.
assert_allow "force-op:detached (#7530): git -C <managed worktree, detached HEAD> reset --hard origin/<own tracked branch> allows" \
    "git -C $FORCE_DETACHED_WT reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached (#7530): cd into managed worktree (detached HEAD) then reset --hard origin/<own tracked branch> allows (cd form)" \
    "cd $FORCE_DETACHED_WT && git reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"

# Control: the exemption is scoped to THIS worktree's own branch -- resetting
# to a DIFFERENT issue's branch must still ask, even though it has the exact
# same `origin/feature/issue-*` shape. The exemption must never widen to "any
# origin/feature/issue-* target", only the worktree's own (per the issue's
# explicit acceptance criterion).
assert_ask "force-op:detached (#7530): git -C <managed worktree, detached HEAD> reset --hard origin/<ANOTHER issue's branch> still asks" \
    "git -C $FORCE_DETACHED_WT reset --hard origin/feature/issue-9999" "$FORCE_DETACHED_WT_REPO"

# Control: the exemption is reset-only -- a bare force-push (ambiguous target,
# no explicit ref -- parse_force_ops() never populates a RESET-TARGET for a
# push line, so the new own-branch check is unreachable here) on the same
# detached, managed worktree still asks (mutating a remote is a materially
# different risk this exemption does not touch; mirrors the existing #5772
# "exemption is reset-only" control above, re-asserted here as a #7530
# regression guard on the -C form specifically).
assert_ask "force-op:detached (#7530): git -C <managed worktree own branch, detached HEAD> bare force-push still asks (exemption is reset-only)" \
    "git -C $FORCE_DETACHED_WT push --force" "$FORCE_DETACHED_WT_REPO"

# Control: the same own-branch reset target with a detached HEAD but OUTSIDE
# any Loom-managed worktree (no `.loom-managed` sentinel) still asks -- the
# exemption stays sentinel-gated, reusing FORCE_PROT_DETACHED.
assert_ask "force-op:detached (#7530): reset --hard origin/feature/issue-2 on a detached HEAD OUTSIDE a managed worktree still asks (no sentinel)" \
    "git reset --hard origin/feature/issue-2" "$FORCE_PROT_DETACHED"

# Control: origin/main and origin/<default> behavior is unchanged by this
# extension -- re-assert alongside the new own-branch cases so a future
# regression that narrows or removes the #5772 literals is caught here too.
assert_allow "force-op:detached (#7530 regression guard): origin/main safe-list entry from #5772 is unchanged" \
    "git -C $FORCE_DETACHED_WT reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_allow_env "force-op:detached (#7530 regression guard): origin/<configured default branch> safe-list entry from #5772 is unchanged" \
    "LOOM_DEFAULT_BRANCH=develop" "git -C $FORCE_DETACHED_WT reset --hard origin/develop" "$FORCE_DETACHED_WT_REPO"

# ---- #9312: NAME=$(cd <literal-path> && pwd) / NAME=$(realpath <literal-path>) ----
# ---- SELF-CONTAINED cwd capture, at the -C/cd cwd-capture points.              ----
#
# Guard-decision telemetry (#3898) showed force-op:detached firing at ASK 31
# times for a capture shape none of #6152/#6724/#7532 above cover: a SINGLE
# assignment whose OWN command substitution both `cd`s and captures `pwd` in
# one shot, e.g.:
#   WORKTREE_ABS="$(cd .loom/worktrees/issue-N && pwd)"
#   git -C "$WORKTREE_ABS" reset --hard origin/feature/issue-N
# This is a genuinely distinct shape from #6724's cd_proven/$(pwd) carve-out
# (which requires a SEPARATE, EARLIER same-command `cd` segment) -- here the
# `cd` and `pwd` are both INSIDE the assignment's own substitution, so #6724's
# scan never even fires. Reuses FORCE_DETACHED_WT / FORCE_DETACHED_WT_REPO
# (still detached HEAD, `.loom-managed` sentinel present, own branch
# `feature/issue-2`) from the block above; hook cwd is the REPO ROOT so the
# literal `.loom/worktrees/issue-2` argument exercises the same RELATIVE-path
# join against curcwd the issue's own reproduction uses.
assert_allow "force-op:detached + \$(cd <path> && pwd) capture (#9312): the issue's exact reproduction -- WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd)\" then git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2 allows" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cd <path> && pwd) capture (#9312): backtick-substitution spelling WORKTREE_ABS=\`cd <path> && pwd\` also resolves and allows" \
    "WORKTREE_ABS=\"\`cd .loom/worktrees/issue-2 && pwd\`\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cd <path> && pwd) capture (#9312): unquoted WORKTREE_ABS=\$(cd <path> && pwd) also resolves and allows" \
    "WORKTREE_ABS=\$(cd .loom/worktrees/issue-2 && pwd)
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cd <path> && pwd) capture (#9312): braced \${WORKTREE_ABS} form in -C also resolves and allows" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd)\"
git -C \"\${WORKTREE_ABS}\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cd <path> && pwd) capture (#9312): cd \"\$WORKTREE_ABS\" && git reset --hard origin/feature/issue-2 allows (cd-prefix form, hook cwd=main root)" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd)\"
cd \"\$WORKTREE_ABS\" && git reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"

# realpath variant, named explicitly in the issue body -- mirrors the cd&&pwd
# coverage above.
assert_allow "force-op:detached + \$(realpath <path>) capture (#9312): WORKTREE_ABS=\"\$(realpath .loom/worktrees/issue-2)\" then git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2 allows" \
    "WORKTREE_ABS=\"\$(realpath .loom/worktrees/issue-2)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(realpath <path>) capture (#9312): backtick-substitution spelling WORKTREE_ABS=\`realpath <path>\` also resolves and allows" \
    "WORKTREE_ABS=\"\`realpath .loom/worktrees/issue-2\`\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(realpath <path>) capture (#9312): unquoted WORKTREE_ABS=\$(realpath <path>) also resolves and allows" \
    "WORKTREE_ABS=\$(realpath .loom/worktrees/issue-2)
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"

# Control: resolved cwd is correct, but the reset TARGET names a DIFFERENT
# issue's branch -- must still ask, mirrors the #7530 own-branch-only control
# re-run through this new capture shape (proves the fix does not loosen the
# safe-shape predicate itself, only the upstream cwd resolution feeding it).
assert_ask "force-op:detached + \$(cd <path> && pwd) capture (#9312): resolved cwd but reset target names ANOTHER issue's branch still asks" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-9999" "$FORCE_DETACHED_WT_REPO"

# Control: a genuinely unresolvable $VAR -- the substitution is neither
# `cd ... && pwd` nor `realpath ...` -- must NOT be guessed, stays fail-closed,
# still asks (mirrors the #6724/#7532 "non-pwd/non-cat substitution" controls).
assert_ask "force-op:detached + \$(cd <path> && pwd) capture (#9312): a non-cd/realpath command substitution stays unresolved, still asks" \
    "WORKTREE_ABS=\"\$(some_dynamic_command)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"

# Control: the <literal-path> argument itself is NOT a true literal (it
# embeds a further $OTHER expansion) -- fails the literal-only contract, falls
# through unresolved, still asks (fail closed, never guessed).
assert_ask "force-op:detached + \$(cd <path> && pwd) capture (#9312): a nested \$VAR inside the cd path is not a true literal, stays unresolved, still asks" \
    "WORKTREE_ABS=\"\$(cd \$OTHERVARFORLOOMTEST9312/issue-2 && pwd)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"

# Control: the push sibling from the issue body is unaffected by this fix's
# own-branch-RESET scope -- git -C "$VAR" push --force-with-lease still
# resolves through the existing, unrelated force-push code path (the
# own-branch reset-recovery exemption is reset-only), so this refinement is
# not mistakenly read as also softening force-push handling.
assert_ask "force-op:detached + \$(cd <path> && pwd) capture (#9312): push sibling -- git -C \"\$WORKTREE_ABS\" push --force-with-lease still asks (exemption is reset-only)" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd)\"
git -C \"\$WORKTREE_ABS\" push --force-with-lease" "$FORCE_DETACHED_WT_REPO"

# ---- #9317: the assignment span must not TRUNCATE a trailing suffix. ----
#
# match_realpath_assignword() measures the assignment as "up to the first
# `)`/backtick, plus trailing whitespace". Without a bounds check on what
# FOLLOWS that close, an unquoted `NAME=$(realpath <path>)<suffix>` had its
# suffix silently dropped: the guard judged safety against
# `<repo>/.loom/worktrees/issue-2` (managed, detached, own branch -> the
# #5772 recovery-target safe-list allows `origin/main`) while the shell
# actually sets the variable to `<repo>/.loom/worktrees/issue-2/../../..`
# = the REPO ROOT, so the real operation hard-resets the PRIMARY checkout and
# destroys uncommitted work. That is an ASK -> ALLOW regression on exactly the
# shape this carve-out exists to widen, and the trigger is ordinary idiomatic
# unquoted shell, not an injection. These cases pin it closed: a
# non-whitespace byte after the close now refuses the match outright, so the
# value falls through unresolved and the force op stays fail-closed at ASK.
#
# NOTE these are `..`-traversal ESCAPES, not the safe shapes above: each one
# resolves in a real shell to a directory OUTSIDE the managed worktree.
assert_ask "force-op:detached + \$(realpath <path>) capture (#9317): trailing /../../.. suffix after the close is NOT truncated -- resolves to the repo root in a real shell, so reset --hard origin/main still asks" \
    "W=\$(realpath .loom/worktrees/issue-2)/../../..
git -C \"\$W\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached + \$(realpath <path>) capture (#9317): same suffix escape with an own-branch target (origin/feature/issue-2) still asks -- the cwd is the repo root, not the worktree" \
    "W=\$(realpath .loom/worktrees/issue-2)/../../..
git -C \"\$W\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached + \$(realpath <path>) capture (#9317): a SINGLE /.. level of suffix is enough to leave the worktree -- still asks" \
    "W=\$(realpath .loom/worktrees/issue-2)/..
git -C \"\$W\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached + \$(realpath <path>) capture (#9317): backtick spelling of the suffix escape (\`realpath <path>\`/../../..) also stays fail-closed" \
    "W=\`realpath .loom/worktrees/issue-2\`/../../..
git -C \"\$W\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
# Non-traversal suffix: the value is still not what the guard measured, so it
# must refuse the match regardless of whether the suffix happens to escape.
assert_ask "force-op:detached + \$(realpath <path>) capture (#9317): a non-traversal /<subdir> suffix is also refused (the measured span is a PREFIX of the real value, traversal or not)" \
    "W=\$(realpath .loom/worktrees/issue-2)/nested
git -C \"\$W\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
# The cd&&pwd sibling never had this bug (its close-test already required an
# empty/`\"` remainder) -- pin that so a future refactor that unifies the two
# recognizers cannot regress the half that was always correct.
assert_ask "force-op:detached + \$(cd <path> && pwd) capture (#9317 regression pin): the cd&&pwd close-test already rejected a trailing suffix -- \$(cd <path> && pwd)/../../.. still asks" \
    "W=\$(cd .loom/worktrees/issue-2 && pwd)/../../..
git -C \"\$W\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
# Non-regression: the fix refuses a MATCH, it does not change the force-push
# path -- the push sibling of the escape stays ASK for its own, unrelated
# reason (the exemption is reset-only).
assert_ask "force-op:detached + \$(realpath <path>) capture (#9317): push sibling of the suffix escape still asks (exemption remains reset-only)" \
    "W=\$(realpath .loom/worktrees/issue-2)/../../..
git -C \"\$W\" push --force-with-lease" "$FORCE_DETACHED_WT_REPO"

# ---- #9317: the intended #9312 fixes are UNAFFECTED by the bounds check. ----
# Re-asserted here rather than relying on the block above: the bounds check
# fires on the same code path those cases take, so a too-strict version of it
# would silently re-break the issue this PR exists to fix.
assert_allow "force-op:detached + \$(realpath <path>) capture (#9317 non-regression): unquoted \$(realpath <path>) with NOTHING after the close still resolves and allows" \
    "WORKTREE_ABS=\$(realpath .loom/worktrees/issue-2)
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(realpath <path>) capture (#9317 non-regression): unquoted backtick \`realpath <path>\` with nothing after the close still resolves and allows" \
    "WORKTREE_ABS=\`realpath .loom/worktrees/issue-2\`
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(realpath <path>) capture (#9317 non-regression): a space+\`;\`+command AFTER the close is whitespace-separated, not a suffix -- still resolves and allows" \
    "WORKTREE_ABS=\$(realpath .loom/worktrees/issue-2) ; git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cd <path> && pwd) capture (#9317 non-regression): the issue's exact reproduction is untouched by the bounds check" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"

# ---- #9317: state-leak regression pins for the cross-segment pending machinery. ----
# These already passed before the fix; they are pinned here because they are
# the highest-value regression guards in the whole #9312 change. The single
# most dangerous failure mode of the pending_cdpwd_name/_path carry-forward
# would be leaking the captured path into the tracked `curcwd` / setting
# `cd_proven` -- which would make a LATER, unrelated force op in the same
# command inherit the worktree as its cwd. It does not, and must not.
assert_ask "force-op:detached (#9317 state-leak pin): a \$(cd <path> && pwd) CAPTURE does not set curcwd -- a following BARE 'git reset --hard' (no -C) still asks, because the shell cwd really is still the repo root" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd)\"
git reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached (#9317 state-leak pin): a \$(cd <path> && pwd) capture does not set cd_proven -- a following X=\$(pwd) captures the REPO ROOT, so git -C \"\$X\" reset --hard still asks" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd)\"
X=\$(pwd)
git -C \"\$X\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached (#9317 state-leak pin): an ABANDONED pending capture (close is \`echo\`, not \`pwd)\`) leaves no state behind -- a following bare reset still asks" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && echo hi)\"
git reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached (#9317 abandon-path pin): an UNBALANCED \$( with no close at all never resolves -- still asks" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached (#9317 close-token pin): \`pwd -P)\` is NOT the recognized close token -- the capture is abandoned and still asks" \
    "WORKTREE_ABS=\"\$(cd .loom/worktrees/issue-2 && pwd -P)\"
git -C \"\$WORKTREE_ABS\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"

# ---- #9405: the cd/pwd capture closes ONLY across a `&&` or `;` split. ----
# qsplit() now records the operator it split at, so parse_force_ops() refuses
# the pending capture's close when that operator is `|`/`&` (each side runs in
# its own subshell -- W is the REPO ROOT, so the reset would hit the primary
# checkout) or `||` (cd succeeded, pwd never runs -- W is empty).
assert_ask "force-op:detached + \$(cd <path> | pwd) capture (#9405): a pipe runs pwd in its own subshell -- W is the repo root, still asks" \
    "W=\"\$(cd .loom/worktrees/issue-2 | pwd)\"
git -C \"\$W\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached + \$(cd <path> & pwd) capture (#9405): a backgrounded cd never reaches pwd's shell -- W is the repo root, still asks" \
    "W=\"\$(cd .loom/worktrees/issue-2 & pwd)\"
git -C \"\$W\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached + \$(cd <path> || pwd) capture (#9405): pwd never runs after a successful cd -- W is empty, still asks" \
    "W=\"\$(cd .loom/worktrees/issue-2 || pwd)\"
git -C \"\$W\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cd <path> ; pwd) capture (#9405 non-regression): a \`;\` split runs pwd in the cd'd shell -- still resolves and allows" \
    "W=\"\$(cd .loom/worktrees/issue-2 ; pwd)\"
git -C \"\$W\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_allow "force-op:detached + \$(cd <path> && pwd) capture (#9405 non-regression): the \`&&\` split still resolves and allows" \
    "W=\"\$(cd .loom/worktrees/issue-2 && pwd)\"
git -C \"\$W\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"

# A refused close must not leave the variable's PREVIOUS value live: the shell
# DID reassign W (to the repo root / empty), so trusting the earlier worktree
# value flips ask->allow on a command that targets the primary checkout.
git -C "$FORCE_DETACHED_WT_REPO" worktree add -q "$FORCE_DETACHED_WT_REPO/.loom/worktrees/issue-3" \
    -b feature/issue-3 >/dev/null 2>&1
FORCE_ATTACHED_WT="$FORCE_DETACHED_WT_REPO/.loom/worktrees/issue-3"
cat > "$FORCE_ATTACHED_WT/.loom-managed" <<'EOF'
# Loom-managed worktree marker
# Created by .loom/scripts/worktree.sh
# Issue: 3
# Branch: feature/issue-3
EOF
assert_ask "force-op:detached + stale-W reassign via \$(cd <repo> | pwd) (#9405): W is now the repo root, previous worktree value must not be kept" \
    "W=$FORCE_DETACHED_WT; W=\"\$(cd $FORCE_DETACHED_WT_REPO | pwd)\"; git -C \"\$W\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached + stale-W reassign via \$(cd <repo> & pwd) (#9405): W is now the repo root, previous worktree value must not be kept" \
    "W=$FORCE_DETACHED_WT; W=\"\$(cd $FORCE_DETACHED_WT_REPO & pwd)\"; git -C \"\$W\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached + stale-W reassign via \$(cd <repo> || pwd) (#9405): W is now empty (git -C \"\" = cwd), previous worktree value must not be kept" \
    "W=$FORCE_DETACHED_WT; W=\"\$(cd $FORCE_DETACHED_WT_REPO || pwd)\"; git -C \"\$W\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:detached + stale-W after a closed && capture then \$(cd . | pwd) (#9405): the refused reassign must poison the earlier resolved value" \
    "W=\"\$(cd $FORCE_DETACHED_WT && pwd)\"; W=\"\$(cd . | pwd)\"; git -C \"\$W\" reset --hard origin/feature/issue-2" "$FORCE_DETACHED_WT_REPO"
assert_ask "force-op:attached + stale-W reassign then git -C \"\$W\" push --force origin HEAD (#9405): would force-push the primary checkout" \
    "W=$FORCE_ATTACHED_WT; W=\"\$(cd $FORCE_DETACHED_WT_REPO | pwd)\"; git -C \"\$W\" push --force origin HEAD" "$FORCE_DETACHED_WT_REPO"

# ---- #6077: guard-decision telemetry audit — reproduce the EXACT real-world ----
# ---- command shapes cited as suspected false positives, against CURRENT    ----
# ---- code.                                                                 ----
#
# Investigation finding: every cited sample already resolves correctly on
# current `defaults/hooks/guard-destructive-generic.sh` — the underlying bug
# was real, but was already fixed by #5156 (cd-prefix tracking), #5315 (tilde/
# $HOME expansion), #5372 (quoted cd-argument classification), and #5772 (the
# detached-HEAD reset-recovery exemption), all merged 2026-08-04 or earlier.
# The `.loom/logs/guard-decisions.log` samples #6077 cites are dated
# 2026-08-02 through 2026-08-03 — BEFORE the #5156 fix landed (2026-08-04) —
# so the telemetry was already stale by the time this issue was filed. No
# production code change is made here; these fixtures lock in the
# already-correct behavior against regressions and cover shapes (trailing
# pipes/chained commands, a raw-SHA reset target, a `pr-N`-style detached
# worktree) not previously exercised verbatim.
FORCE_6077_REPO=$(mktemp -d 2>/dev/null)
FORCE_6077_REPO=$(cd "$FORCE_6077_REPO" && pwd -P)
git -C "$FORCE_6077_REPO" init -q >/dev/null 2>&1
mkdir -p "$FORCE_6077_REPO/.loom"
printf '%s' '{"guards":{"forceScope":"protected"}}' > "$FORCE_6077_REPO/.loom/config.json"
git -C "$FORCE_6077_REPO" add .loom/config.json >/dev/null 2>&1
git -C "$FORCE_6077_REPO" -c user.email=loom@test -c user.name=loom \
    commit -q -m init >/dev/null 2>&1
git -C "$FORCE_6077_REPO" -c user.email=loom@test -c user.name=loom \
    commit -q --allow-empty -m second >/dev/null 2>&1
FORCE_6077_SHA=$(git -C "$FORCE_6077_REPO" rev-parse HEAD)
mkdir -p "$FORCE_6077_REPO/.loom/worktrees"
git -C "$FORCE_6077_REPO" worktree add -q "$FORCE_6077_REPO/.loom/worktrees/issue-3950" \
    -b feature/issue-3950 >/dev/null 2>&1
git -C "$FORCE_6077_REPO" worktree add -q "$FORCE_6077_REPO/.loom/worktrees/issue-4028" \
    -b feature/issue-4028 >/dev/null 2>&1
git -C "$FORCE_6077_REPO" worktree add -q "$FORCE_6077_REPO/.loom/worktrees/pr-5042" \
    -b pr-5042-review >/dev/null 2>&1
git -C "$FORCE_6077_REPO/.loom/worktrees/pr-5042" checkout -q --detach >/dev/null 2>&1

# (1) worktree-scoped `git reset --hard <own-remote-branch>`, piped/chained
# trailing commands (mirrors the issue's `issue-5110` sample) -> allow.
assert_allow "#6077: cd into worktree then reset --hard own remote branch, piped to tail, allows" \
    "cd $FORCE_6077_REPO/.loom/worktrees/issue-3950 && git reset --hard origin/feature/issue-3950 2>&1 | tail -2" \
    "$FORCE_6077_REPO"
assert_allow "#6077: cd into worktree then reset --hard own remote branch with chained trailing commands allows" \
    "cd $FORCE_6077_REPO/.loom/worktrees/issue-3950 && git reset --hard origin/feature/issue-3950 && git log --oneline -2 && git status --short" \
    "$FORCE_6077_REPO"

# (2) worktree-scoped `git push --force-with-lease` (no refspec), piped/
# chained (mirrors the issue's `issue-3950`/`issue-4031` samples) -> allow.
assert_allow "#6077: cd into worktree then bare force-with-lease piped to tail allows" \
    "cd $FORCE_6077_REPO/.loom/worktrees/issue-3950 && git push --force-with-lease 2>&1 | tail -20" \
    "$FORCE_6077_REPO"
assert_allow "#6077: cd into worktree then bare force-with-lease with trailing stderr redirect allows" \
    "cd $FORCE_6077_REPO/.loom/worktrees/issue-3950 && git push --force-with-lease 2>&1" \
    "$FORCE_6077_REPO"

# A raw-SHA reset target (not an origin/<branch> refspec) on a worktree's own
# checked-out (non-detached) branch resolves via the CHECKED-OUT branch
# identity, not the reset-target literal -- allows regardless of target shape
# (mirrors the issue's `issue-4028` sample: `git reset --hard 26dfb265`).
assert_allow "#6077: cd into worktree then reset --hard to a raw SHA on own (non-detached) branch allows" \
    "cd $FORCE_6077_REPO/.loom/worktrees/issue-4028 && git reset --hard $FORCE_6077_SHA" \
    "$FORCE_6077_REPO"

# (3) A `pr-N`-style REVIEW worktree that is genuinely on a detached HEAD, force
# op targets a raw SHA (not a recognized origin/main|master|<default>|HEAD
# recovery literal), with chained trailing commands (mirrors the issue's
# `pr-5042` anomaly) -- must take the force-op:DETACHED path, never
# force-op:protected.
assert_ask_reason_matches "#6077: cd into a detached-HEAD pr-N worktree then reset --hard <raw sha> asks via force-op:detached, not force-op:protected" \
    "cd $FORCE_6077_REPO/.loom/worktrees/pr-5042 && git reset --hard $FORCE_6077_SHA --quiet && git status --short && git log --oneline -1" \
    "detached or unresolved branch" \
    "$FORCE_6077_REPO"

# Control: a force op that genuinely targets main/master/default -- even from
# a `cd`-prefixed worktree path -- must still ask force-op:protected. Never
# widen the fix into a bypass for a real protected-branch target.
assert_ask_reason_matches "#6077: cd back into the main (protected) root and reset --hard still asks via force-op:protected (no widening)" \
    "cd $FORCE_6077_REPO && git reset --hard HEAD~1" \
    "targets protected branch" \
    "$FORCE_6077_REPO/.loom/worktrees/issue-3950"

rm -rf "$FORCE_6077_REPO"

# ---- repo#16496: proven-path resolution never widens into a bypass ----------
#
# The ported same-command resolution (loom#5372/#6152/#6724/#9885/#7532/#9312)
# lets a force op that names a PROVEN managed worktree through a quoted
# literal, a $VAR assignment or a capture be judged like the literal path.
# These cases are upstream's own regression guard for the other half of that
# contract: a proven path never exempts a force-push or a protected-branch
# target, an unproven path still asks, and the command text stays data -- no
# substitution in it is ever executed to learn a path.
# Reuses FORCE_DETACHED_WT / FORCE_DETACHED_WT_REPO (detached HEAD,
# `.loom-managed` sentinel present).
assert_ask "repo#16496: proven \$VAR worktree + force-push to main still asks (target branch is still checked)" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
git -C \"\$DOCS_WT\" push --force origin main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: proven \$VAR worktree + force-push of HEAD still asks (the exemption is reset-only)" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
git -C \"\$DOCS_WT\" push --force origin HEAD" "$FORCE_DETACHED_WT_REPO"
assert_deny "repo#16496: quoted-literal cd into a proven worktree + force-push to main is still hard-denied (ALWAYS_BLOCK)" \
    "cd \"$FORCE_DETACHED_WT\" && git push --force origin main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: unresolved \$VAR (never assigned) + reset --hard still asks" \
    "git -C \"\$NEVER_ASSIGNED_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: \$VAR re-assigned from an unresolved \$VAR after a proven value stays fail-closed" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
DOCS_WT=\"\$ELSEWHERE\"
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: \$VAR assigned with += (value depends on the inherited one) stays fail-closed" \
    "DOCS_WT+=\"$FORCE_DETACHED_WT\"
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: a proven \$VAR is forgotten after eval, so a later -C \"\$VAR\" asks" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
eval 'DOCS_WT=/somewhere/else'
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: \$VAR captured by \$(pwd) after cd back to the primary checkout (not a managed worktree) still asks" \
    "cd $FORCE_DETACHED_WT_REPO && WT=\$(pwd) && git -C \"\$WT\" reset --hard origin/main" "$FORCE_DETACHED_WT"

# Rebound / shadowed $VAR must forget its earlier proven value (repo#887 review).
# Glued redirections, here-strings, array subscripts, glued builtin flags,
# getopts/select, bare local/declare, compound prefixes, array literals,
# redirected assignments, arithmetic and deferred function bodies must all
# fail closed (ask) instead of reusing the stale proven worktree path.
assert_ask "repo#16496: read DOCS_WT</dev/null (glued redirection) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
read DOCS_WT</dev/null
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: read -r DOCS_WT<<<\"/x\" (glued here-string) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
read -r DOCS_WT<<<\"/x\"
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: read -r DOCS_WT<<<\"\$x\" (glued here-string with expansion) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
read -r DOCS_WT<<<\"\$x\"
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: read -aDOCS_WT<<<\"/x\" (glued -a flag) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
read -aDOCS_WT<<<\"/x\"
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: read</dev/null DOCS_WT (redirection glued to builtin) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
read</dev/null DOCS_WT
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: </dev/null read DOCS_WT (leading redirection) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
</dev/null read DOCS_WT
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: mapfile DOCS_WT</dev/null (glued redirection) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
mapfile DOCS_WT</dev/null
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: unset DOCS_WT[0] (array subscript) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
unset DOCS_WT[0]
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: unset 'DOCS_WT[0]' (quoted array subscript) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
unset 'DOCS_WT[0]'
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: unset \"\$TARGET\" (undecodable unset target) fails closed" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
unset \"\$TARGET\"
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: printf -vDOCS_WT (glued -v) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
printf -vDOCS_WT %s /nowhere
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: printf -v DOCS_WT[0] (subscripted -v target) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
printf -v DOCS_WT[0] %s /nowhere
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: printf -vDOCS_WT[0] (glued -v + subscript) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
printf -vDOCS_WT[0] %s /nowhere
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: getopts a DOCS_WT forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
getopts a DOCS_WT
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: select DOCS_WT in a b forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
select DOCS_WT in a b; do :; done </dev/null
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: f() { local DOCS_WT; git -C \"\$DOCS_WT\" ...; } forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
f() { local DOCS_WT; git -C \"\$DOCS_WT\" reset --hard origin/main; }
f" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: multiline f() with bare local DOCS_WT forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
f() {
  local DOCS_WT
  git -C \"\$DOCS_WT\" reset --hard origin/main
}
f" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: deferred function body does not trust outer \$VAR reassigned before call" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
f() {
  git -C \"\$DOCS_WT\" reset --hard origin/main
}
DOCS_WT=/tmp
f" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: declare -n DOCS_WT=OTHER (nameref) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
declare -n DOCS_WT=OTHER
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: DOCS_WT=/tmp >/dev/null (pure assignment with redirection) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
DOCS_WT=/tmp >/dev/null
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: DOCS_WT=(/tmp /other) (multi-word array literal) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
DOCS_WT=(/tmp /other)
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: if true; then DOCS_WT=/tmp; fi (compound-prefixed reassign) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
if true; then DOCS_WT=/tmp; fi
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: if read DOCS_WT</dev/null; then :; fi (if-prefixed read) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
if read DOCS_WT</dev/null; then :; fi
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: (( DOCS_WT = 0 )) (arithmetic assignment) forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
(( DOCS_WT = 0 ))
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: let DOCS_WT=0 forgets proven \$VAR" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
let DOCS_WT=0
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "an unrelated read and unchecked arithmetic leave checkout evidence unknown" \
    "DOCS_WT=\"$FORCE_DETACHED_WT\"
read -r OTHER</dev/null
(( COUNT++ ))
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"

# Path proofs on an attached feature branch. The harness passes this text to
# the hook as data. The dry-run push names no remote or refspec, so the hook
# must resolve the branch through the supplied directory.
force_path_check='git -C "$W" push --dry-run --force-with-lease'
dry_push='git push --dry-run --force-with-lease'
for binding in "W='$FORCE_ATTACHED_WT'" "export W='$FORCE_ATTACHED_WT'"; do
    assert_allow "conditional binding is available to the next && operand ($binding)" \
        "true && $binding && $force_path_check" "$FORCE_DETACHED_WT_REPO"
    assert_ask "conditional binding expires at a semicolon ($binding)" \
        "false && $binding; $force_path_check" "$FORCE_DETACHED_WT_REPO"
done
assert_ask "continued && assignment expires at the next list" \
    "false &&
W='$FORCE_ATTACHED_WT'
$force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "an || alternative can run after a skipped assignment" \
    "false && W='$FORCE_ATTACHED_WT' || $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "an independent binding survives the end of a conditional list" \
    "W='$FORCE_ATTACHED_WT'; false && OTHER=unused; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "the semicolon inside a cd/pwd capture stays inside the && operand" \
    "true && W=\$(cd '$FORCE_ATTACHED_WT'; pwd) && $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "the outer list boundary expires a conditional cd/pwd capture" \
    "false && W=\$(cd '$FORCE_ATTACHED_WT' && pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"

capture_file="$FORCE_ATTACHED_WT/path-capture"
file_check="cd '$FORCE_ATTACHED_WT'; W=\$(cat '$capture_file'); $force_path_check"
printf '%s\n\n\n' "$FORCE_ATTACHED_WT" > "$capture_file"
assert_allow "command substitution trims all trailing newlines" \
    "$file_check" "$FORCE_DETACHED_WT_REPO"

# The hook receives dry-run commands as data. With no refspec it must
# recover the checked-out branch through each directory proof.
check_commented_path() {
    local probe="$1" cwd="$2"
    assert_allow "unannotated worktree command: $probe" "$probe" "$cwd"
    assert_allow "trailing comment preserves the worktree: $probe" "$probe # preview" "$cwd"
    assert_allow "leading comment preserves the worktree: $probe" $'# preview\n'"$probe" "$cwd"
}
check_commented_path "cd . && $dry_push" "$FORCE_ATTACHED_WT"
check_commented_path "W=\$(pwd); $force_path_check" "$FORCE_ATTACHED_WT"
check_commented_path 'W="`pwd`"; '"$force_path_check" "$FORCE_ATTACHED_WT"
mkdir "$FORCE_ATTACHED_WT/café#copy"
check_commented_path "W='$FORCE_ATTACHED_WT'/café#copy; $force_path_check 2>&1" "$FORCE_DETACHED_WT_REPO"
for probe in "cd '$FORCE_ATTACHED_WT' && $dry_push" "W='$FORCE_ATTACHED_WT'; $force_path_check" \
    "W=\$(realpath '$FORCE_ATTACHED_WT'); $force_path_check" \
    "W=\$(cd '$FORCE_ATTACHED_WT' && pwd); $force_path_check" "$file_check"; do
    check_commented_path "$probe" "$FORCE_DETACHED_WT_REPO"
done
assert_allow "an inline comment preserves the following command and its cwd" \
    "cd '$FORCE_ATTACHED_WT' && # preview"$'\n'"$dry_push" "$FORCE_DETACHED_WT_REPO"
assert_ask "a comment preserves confirmation on the protected branch" \
    "cd . && $dry_push # preview" "$FORCE_DETACHED_WT_REPO"

# A quoted hash, escaped blank or masked argument is not proof that the
# scan retained the executable text. Check the directory-specific reason.
for annotation in ": 'value # data'" ': "$(printf " # data")"' ': value\ #data' \
    $': value\\\n#data' $': <<END\n# data\nEND' "echo 'masked argument' # preview"; do
    assert_ask_reason_matches "ambiguous or redacted text leaves the directory unknown: $annotation" \
        "cd . && $dry_push; $annotation" 'branch it acts on is unknown' "$FORCE_ATTACHED_WT"
done

assert_allow "export of a single stable file capture keeps its proven value" \
    "cd '$FORCE_ATTACHED_WT'; export W=\$(cat '$capture_file'); $force_path_check" "$FORCE_DETACHED_WT_REPO"

# Keep the hook's dependencies available while independently controlling
# command lookup for the two external captures. All submitted text is data.
capture_bin="$FORCE_DETACHED_WT_REPO/capture-bin"
mkdir "$capture_bin"
for tool in awk bash basename cmp dirname git grep head jq sed tr; do
    ln -s "$(type -P "$tool")" "$capture_bin/$tool"
done
realpath_check="W=\$(realpath '$FORCE_ATTACHED_WT'); $force_path_check"
assert_ask_env "an absent cat leaves a matching file capture unknown" \
    "PATH=$capture_bin" "$file_check" "$FORCE_DETACHED_WT_REPO"
assert_ask_env "an absent realpath leaves an existing directory capture unknown" \
    "PATH=$capture_bin" "$realpath_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "changing PATH before a realpath capture invalidates inherited lookup" \
    "export PATH='$capture_bin'; $realpath_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "a PATH prefix on a POSIX special builtin can persist" \
    "set -o posix; PATH='$capture_bin' :; $realpath_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "removing PATH before a realpath capture invalidates inherited lookup" \
    "unset PATH; $realpath_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "changing the shell command table invalidates inherited lookup" \
    "hash -p /dev/null realpath; $realpath_check" "$FORCE_DETACHED_WT_REPO"
replacement_bin="$FORCE_DETACHED_WT_REPO/replacement-bin"
mkdir "$replacement_bin"
for tool in cat realpath; do
    printf '%s\n' '#!/bin/sh' ': > "$0.ran"' > "$replacement_bin/$tool"
    chmod +x "$replacement_bin/$tool"
done
assert_ask_env "a replacement cat cannot prove the matching file capture" \
    "PATH=$replacement_bin:$capture_bin" "$file_check" "$FORCE_DETACHED_WT_REPO"
assert_ask_env "a replacement realpath cannot prove the directory capture" \
    "PATH=$replacement_bin:$capture_bin" "$realpath_check" "$FORCE_DETACHED_WT_REPO"
if [[ -e "$replacement_bin/cat.ran" || -e "$replacement_bin/realpath.ran" ]]; then
    echo "External capture lookup executed a replacement utility" >&2
    exit 1
fi
system_path=$(command -p getconf PATH)
for tool in cat realpath; do
    ln -s "$(PATH=$system_path; type -P "$tool")" "$capture_bin/$tool"
done
assert_allow_env "a restricted PATH containing system cat proves the file capture" \
    "PATH=$capture_bin" "$file_check" "$FORCE_DETACHED_WT_REPO"
assert_allow_env "a restricted PATH containing system realpath proves the directory capture" \
    "PATH=$capture_bin" "$realpath_check" "$FORCE_DETACHED_WT_REPO"
assert_ask_env "a cwd-dependent PATH leaves external lookup uncertain" \
    "PATH=.:$capture_bin" "$realpath_check" "$FORCE_DETACHED_WT_REPO"
assert_allow_env "a relative PATH entry after the selected utility cannot shadow it" \
    "PATH=$capture_bin:." "$realpath_check" "$FORCE_DETACHED_WT_REPO"

assert_ask "a write between cd and cat invalidates the preflight contents" \
    "cd '$FORCE_ATTACHED_WT'; : > '$capture_file'; W=\$(cat '$capture_file'); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "a later literal cd cannot erase an earlier write to the capture file" \
    ": > '$capture_file'; $file_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "another substitution in the assignment can change the capture file" \
    "cd '$FORCE_ATTACHED_WT'; A=\$(: > '$capture_file') W=\$(cat '$capture_file'); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "a shell function named cat cannot prove a file capture" \
    "cat() { :; }; $file_check" "$FORCE_DETACHED_WT_REPO"
printf 'another line' >> "$capture_file"
assert_ask "matching first line followed by more text leaves the path unknown" \
    "$file_check" "$FORCE_DETACHED_WT_REPO"

printf '%s\000extra' "$FORCE_ATTACHED_WT" > "$capture_file"
assert_ask "a NUL cannot hide trailing file content from the comparison" \
    "$file_check" "$FORCE_DETACHED_WT_REPO"

mkdir "$FORCE_ATTACHED_WT/sample directory"
# Only the parser's unknown-cwd result produces this reason. Exercise both
# assignment paths with the same RHS and dry-run input as the ordinary control.
for prefix in '' 'export '; do
    for name in RANDOM LINENO SECONDS _ BASH_COMMAND PIPESTATUS OPTIND status pipestatus ARGC; do
        assert_ask_reason_matches "${prefix}${name} cannot supply a directory" \
            "${prefix}$name='.'; git -C \"\$$name\" push --dry-run --force-with-lease" \
            'branch it acts on is unknown' "$FORCE_PROT_FEATURE"
    done
    assert_allow "${prefix}WORKTREE_DIR supplies the assigned directory" \
        "${prefix}WORKTREE_DIR='.'; git -C \"\$WORKTREE_DIR\" push --dry-run --force-with-lease" "$FORCE_PROT_FEATURE"
done
for name in PWD OLDPWD DIRSTACK dirstack; do
    assert_ask "cd cannot preserve an ordinary path binding for $name" \
        "$name='$FORCE_ATTACHED_WT'; cd '$FORCE_DETACHED_WT_REPO'; git -C \"\$$name\" push --dry-run --force-with-lease" "$FORCE_DETACHED_WT_REPO"
done
assert_ask "an unresolved cd cannot revive a prior OLDPWD assignment" \
    "OLDPWD='$FORCE_ATTACHED_WT'; cd \"\$unresolved_dir\"; git -C \"\$OLDPWD\" push --dry-run --force-with-lease" "$FORCE_DETACHED_WT_REPO"
for operand in "'$FORCE_ATTACHED_WT/sample directory'" "$FORCE_ATTACHED_WT/sample\\ directory"; do
    assert_allow "literal cd treats a space as part of one operand ($operand)" \
        "cd $operand; $dry_push" "$FORCE_DETACHED_WT_REPO"
done
assert_ask "a separate second cd operand still leaves the directory unknown" \
    "cd '$FORCE_ATTACHED_WT/sample directory' extra; $dry_push" "$FORCE_DETACHED_WT_REPO"

apostrophe_dir="$FORCE_ATTACHED_WT/O'Brien"
mkdir "$apostrophe_dir"
assert_allow "git -C uses the apostrophe in the assigned directory literally" \
    "W=\"$apostrophe_dir\"; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "cd checks the directory containing the literal apostrophe" \
    "W=\"$apostrophe_dir\"; cd \"\$W\"; $dry_push" "$FORCE_DETACHED_WT_REPO"
assert_ask "a missing directory containing an apostrophe is still unreached" \
    "W=\"$apostrophe_dir/missing\"; cd \"\$W\"; $dry_push" "$FORCE_DETACHED_WT_REPO"

assert_ask "pwd capture requires the standard pwd command" \
    "pwd() { :; }; cd '$FORCE_ATTACHED_WT'; W=\$(pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "realpath capture requires the standard realpath command" \
    "function realpath { :; }; W=\$(realpath '$FORCE_ATTACHED_WT'); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "a function declared after then also shadows the capture command" \
    "if true; then realpath() { :; }; fi; W=\$(realpath '$FORCE_ATTACHED_WT'); $force_path_check" "$FORCE_DETACHED_WT_REPO"
for name in cd pwd; do
    assert_ask "cd/pwd capture requires the standard $name command" \
        "$name() { :; }; W=\$(cd '$FORCE_ATTACHED_WT' && pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
done
assert_allow "an unrelated function leaves a literal realpath capture usable" \
    "unrelated() { :; }; W=\$(realpath '$FORCE_ATTACHED_WT'); $force_path_check" "$FORCE_DETACHED_WT_REPO"

assert_allow "escaped space in an assigned path reaches the feature worktree" \
    "W=.loom/worktrees/issue-3/sample\\ directory; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "a partly quoted assignment reaches the same directory through cd" \
    "W=.loom/worktrees/issue-3/sample\" directory\"; cd \"\$W\" && git push --dry-run --force-with-lease" "$FORCE_DETACHED_WT_REPO"
assert_ask "an unquoted reference can split an assigned path containing whitespace" \
    "W='$FORCE_ATTACHED_WT/sample directory'; git -C \$W push --dry-run --force-with-lease" "$FORCE_DETACHED_WT_REPO"

# Quote removal also applies once to the path argument inside a capture.
backslash_dir='.loom/worktrees/issue-3/back\slash'
mkdir "$FORCE_DETACHED_WT_REPO/$backslash_dir"
assert_allow "realpath capture preserves a quoted literal backslash" \
    "W=\$(realpath '$backslash_dir'); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "cd/pwd capture preserves a quoted literal backslash" \
    "W=\$(cd '$backslash_dir' && pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"

# The two initial AWK path inputs must survive escape sequences such as \n.
escaped_cwd="$FORCE_ATTACHED_WT/"'report\notes'
mkdir "$escaped_cwd"
assert_allow "pwd preserves a literal backslash-n in the starting directory" \
    "W=\$(pwd); $force_path_check" "$escaped_cwd"
assert_allow_env "tilde preserves a literal backslash-n in home" \
    "HOME=$escaped_cwd" "cd ~ && $dry_push" "$FORCE_DETACHED_WT_REPO"

# The shell sees special cd operands after quote removal and expansion.
# Real directories with those names make a mistaken literal lookup observable.
mkdir "$FORCE_ATTACHED_WT/-" "$FORCE_ATTACHED_WT/+1" "$FORCE_ATTACHED_WT/-P"
for operand in '-' '+1'; do
    assert_ask "cd of a variable containing $operand needs shell state" \
        "W='$operand'; cd \"\$W\"; $dry_push" "$FORCE_ATTACHED_WT"
    assert_ask "cd/pwd of a quoted $operand needs shell state" \
        "W=\$(cd '$operand' && pwd); $force_path_check" "$FORCE_ATTACHED_WT"
    assert_allow "cd/pwd resolves the explicit directory ./$operand" \
        "W=\$(cd './$operand' && pwd); $force_path_check" "$FORCE_ATTACHED_WT"
done
assert_ask "quoted dash still selects OLDPWD after --" \
    "cd -- '-'; $dry_push" "$FORCE_ATTACHED_WT"
assert_ask "an expanded cd option is not a directory operand" \
    "W=-P; cd \"\$W\"; $dry_push" "$FORCE_ATTACHED_WT"
assert_allow "cd after -- can use an expanded literal option name" \
    "W=-P; cd -- \"\$W\"; $dry_push" "$FORCE_ATTACHED_WT"
assert_allow "git -C resolves a literal dash as a directory" \
    "W=-; $force_path_check" "$FORCE_ATTACHED_WT"

# Bare cd, background AND/OR lists, declaration attributes/scope, and field
# splitting (review 7345151758).
assert_ask "bare cd from a managed worktree makes cwd unknown before pwd capture" \
    "cd; W=\$(pwd); $force_path_check" "$FORCE_ATTACHED_WT"
assert_ask "bare cd after cd to a managed worktree invalidates pwd capture" \
    "cd '$FORCE_ATTACHED_WT'; cd; W=\$(pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "bare cd chained with && invalidates pwd capture" \
    "cd && W=\$(pwd) && $force_path_check" "$FORCE_ATTACHED_WT"
assert_ask "cd inside a background AND/OR list does not update parent cwd" \
    "cd '$FORCE_ATTACHED_WT' && : & wait; W=\$(pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "cd inside a multiline if-block does not prove cwd after fi" \
    "if false; then
  cd '$FORCE_ATTACHED_WT'
fi
W=\$(pwd)
$force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "cd inside a multiline subshell does not prove cwd after closing paren" \
    "(
  cd '$FORCE_ATTACHED_WT'
)
W=\$(pwd)
$force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "cd ~ after HOME rebind makes cwd unknown" \
    "HOME=/tmp; cd ~; W=\$(pwd); $force_path_check" "$FORCE_ATTACHED_WT"

for bg_binding in "W='$FORCE_ATTACHED_WT'" "export W='$FORCE_ATTACHED_WT'" "declare W='$FORCE_ATTACHED_WT'"; do
    assert_ask "background AND/OR list keeps binding out of parent state ($bg_binding)" \
        "$bg_binding && : & wait; $force_path_check" "$FORCE_DETACHED_WT_REPO"
done
assert_ask "background AND/OR list containing a grouped command keeps binding out of parent state" \
    "W='$FORCE_ATTACHED_WT' && (echo a; echo b) & wait; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "background AND/OR list keeps cd/pwd capture out of parent state" \
    "W=\$(cd '$FORCE_ATTACHED_WT'; pwd) && : & wait; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "multiline subshell assignment does not leak into parent state" \
    "(
  W='$FORCE_ATTACHED_WT'
)
$force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "foreground binding separated by semicolon before background job stays proven" \
    "W='$FORCE_ATTACHED_WT'; : & wait; $force_path_check" "$FORCE_DETACHED_WT_REPO"

assert_ask "declare -u transforms assigned value and stays unknown" \
    "declare -u W='$FORCE_ATTACHED_WT'; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "declare -l transforms assigned value and stays unknown" \
    "declare -l W='$FORCE_ATTACHED_WT'; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "declare -i evaluates arithmetic and stays unknown" \
    "declare -i W=2+3; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "declare -i on a worktree path stays unknown" \
    "declare -i W='$FORCE_ATTACHED_WT'; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "sticky declare -u attribute poisons a subsequent pwd capture" \
    "declare -u W; cd '$FORCE_ATTACHED_WT' && W=\$(pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "top-level local declaration fails in bash and stays unknown" \
    "local W='$FORCE_ATTACHED_WT'; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "declare -p does not assign and stays unknown" \
    "declare -p W='$FORCE_ATTACHED_WT'; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "quoted value-transforming option declare \"-u\" stays unknown" \
    "declare \"-u\" W='$FORCE_ATTACHED_WT'; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "readonly variable poisons a subsequent realpath capture" \
    "readonly W=/tmp; W=\$(realpath '$FORCE_ATTACHED_WT'); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "export with quoted LHS poisons prior proven binding" \
    "W='$FORCE_ATTACHED_WT'; export \"W=/tmp\"; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "plain declare assignment stays proven" \
    "declare W='$FORCE_ATTACHED_WT'; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "declare -x assignment stays proven" \
    "declare -x W='$FORCE_ATTACHED_WT'; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "plain readonly assignment stays proven" \
    "readonly W='$FORCE_ATTACHED_WT'; $force_path_check" "$FORCE_DETACHED_WT_REPO"

colon_dir="$FORCE_ATTACHED_WT/left:right"
mkdir "$colon_dir"
assert_ask "unquoted -C expansion after IFS=: stays unknown (field splitting)" \
    "IFS=:; W='$colon_dir'; git -C \$W push --dry-run --force-with-lease" "$FORCE_DETACHED_WT_REPO"
assert_allow "quoted -C expansion after IFS=: resolves to the feature worktree (control)" \
    "IFS=:; W='$colon_dir'; git -C \"\$W\" push --dry-run --force-with-lease" "$FORCE_DETACHED_WT_REPO"
assert_ask "unquoted cd expansion after IFS=: stays unknown (field splitting)" \
    "IFS=:; W='$colon_dir'; cd \$W && git push --dry-run --force-with-lease" "$FORCE_DETACHED_WT_REPO"
assert_allow "quoted cd expansion after IFS=: resolves to the feature worktree (control)" \
    "IFS=:; W='$colon_dir'; cd \"\$W\" && git push --dry-run --force-with-lease" "$FORCE_DETACHED_WT_REPO"

# Exercise shell scope with inert command text passed to the hook.
binding="W='$FORCE_ATTACHED_WT'"
for prefix in '!' 'time' 'time -p' 'true && !'; do
    assert_ask "conditional binding under $prefix stays scoped" \
        "$prefix if false; then
$binding
fi; $force_path_check" "$FORCE_DETACHED_WT_REPO"
    assert_ask "subshell binding under $prefix stays scoped" \
        "$prefix (
$binding
); $force_path_check" "$FORCE_DETACHED_WT_REPO"
done
for compound in 'if false; then if true; then :; fi' \
                'if true; then :; else if true; then :; fi' \
                'if false; then :; elif if true; then false; fi; then :'; do
    assert_ask "inner fi leaves the enclosing conditional open ($compound)" \
        "$compound
$binding
fi; $force_path_check" "$FORCE_DETACHED_WT_REPO"
done
assert_ask "inner fi leaves the enclosing loop open" \
    "while false; do if true; then :; fi
$binding
done; $force_path_check" "$FORCE_DETACHED_WT_REPO"
for inner in 'a=(1)' 'a=(1 2)' 'x=$((1+2))' 'echo hi\)' 'echo ")"' 'case x in x) :;; esac'; do
    assert_ask "parentheses in subshell contents leave its binding scoped ($inner)" \
        "(
$inner
$binding
); $force_path_check" "$FORCE_DETACHED_WT_REPO"
done
assert_ask "a fresh literal binding after an unmodeled compound cannot refresh checkout evidence" \
    "time (if true; then :; fi); $binding; $force_path_check" "$FORCE_DETACHED_WT_REPO"

for tail in 'echo "$(echo a; echo b)"' 'echo $(echo a; echo b)' 'X=$(echo a; echo b)' \
            'echo `echo a; echo b`' 'echo "$(echo "$(echo a; echo b)")"'; do
    assert_ask "inner separators do not end a background list ($tail)" \
        "$binding && $tail & wait; $force_path_check" "$FORCE_DETACHED_WT_REPO"
    assert_allow "the foreground use before the substitution is outside the later background list ($tail)" \
        "$binding && $force_path_check && $tail; : & wait" "$FORCE_DETACHED_WT_REPO"
    assert_ask "checkout evidence after the unmodeled substitution is unknown ($tail)" \
        "$binding && $tail; : & wait; $force_path_check" "$FORCE_DETACHED_WT_REPO"
done

for writer in 'R=""' 'unset R' 'read R</dev/null'; do
    assert_ask "nameref write invalidates its proven target ($writer)" \
        "$binding; declare -n R=W; $writer; $force_path_check" "$FORCE_DETACHED_WT_REPO"
done
assert_ask "an earlier nameref also blocks new path proofs" \
    "typeset -xn R=W; $binding; R=''; $force_path_check" "$FORCE_DETACHED_WT_REPO"
for arith in ': $((W = 0))' 'X=$((W = 0))' ': $[W = 0]' ': "$((W++))"' \
             'X=$((1 +
(W = 0)))'; do
    assert_ask "inline arithmetic can rebind a path ($arith)" \
        "$binding; $arith; $force_path_check" "$FORCE_DETACHED_WT_REPO"
done
assert_ask "a multiline bracket arithmetic expansion can rebind a path" \
    "$binding; : \$[1 +
(W = 0)]; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "single-quoted arithmetic text is inert" \
    "$binding; : '\$((W = 0))'; $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "evaluating an unknown counter cannot prove the checkout is unchanged" \
    "$binding; : \$((COUNT++)); $force_path_check" "$FORCE_DETACHED_WT_REPO"

# Failed captures must remain unknown (never establish an unproven/empty path
# or let a failed cd fall through to pwd in the starting directory).
missing_out_of_tree="${TMPDIR:-/tmp}/repo-16496-missing-$$/sub"
assert_ask "realpath capture with missing intermediate directory stays unknown" \
    "W=\$(realpath '$FORCE_ATTACHED_WT/missing/sub'); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "realpath capture with missing out-of-tree intermediate directory does not bypass main checkout" \
    "W=\$(realpath '$missing_out_of_tree'); git -C \"\$W\" reset --hard HEAD~1" "$FORCE_DETACHED_WT_REPO"
assert_ask "realpath capture with missing leaf stays unknown" \
    "W=\$(realpath '$FORCE_ATTACHED_WT/missing-leaf'); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "cd/pwd capture with failed cd before semicolon stays unknown" \
    "W=\$(cd '$FORCE_ATTACHED_WT/missing'; pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "cd/pwd capture with failed out-of-tree cd before semicolon does not bypass main checkout" \
    "W=\$(cd '$missing_out_of_tree'; pwd); git -C \"\$W\" reset --hard HEAD~1" "$FORCE_DETACHED_WT_REPO"
assert_ask "cd/pwd capture with failed cd before newline stays unknown" \
    "W=\$(cd '$FORCE_ATTACHED_WT/missing'
pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "cd/pwd capture with failed out-of-tree cd before newline does not bypass main checkout" \
    "W=\$(cd '$missing_out_of_tree'
pwd); git -C \"\$W\" reset --hard HEAD~1" "$FORCE_DETACHED_WT_REPO"
assert_ask "cd/pwd capture with failed out-of-tree cd before && does not bypass main checkout" \
    "W=\$(cd '$missing_out_of_tree' && pwd); git -C \"\$W\" reset --hard HEAD~1" "$FORCE_DETACHED_WT_REPO"
assert_ask "cd/pwd capture rejects dot-dot across a missing directory" \
    "W=\$(cd '$FORCE_ATTACHED_WT/missing/..' && pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "cd/pwd capture rejects a regular file operand" \
    "W=\$(cd '$capture_file'; pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_allow "cd/pwd capture with an existing directory separated by a newline resolves" \
    "W=\$(cd '$FORCE_ATTACHED_WT'
pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"

# Inherited CDPATH alters relative cd lookup for operands not starting with /, ., or ...
cdpath_search="$FORCE_DETACHED_WT_REPO/cdpath-search"
mkdir -p "$cdpath_search/topic" "$FORCE_ATTACHED_WT/topic"
assert_ask_env "inherited CDPATH makes relative ordinary cd unknown" \
    "CDPATH=$cdpath_search" "cd topic && $dry_push" "$FORCE_ATTACHED_WT"
assert_ask_env "inherited CDPATH makes relative assigned cd unknown" \
    "CDPATH=$cdpath_search" "W=topic; cd \"\$W\" && $dry_push" "$FORCE_ATTACHED_WT"
assert_ask_env "inherited CDPATH makes relative cd/pwd capture unknown" \
    "CDPATH=$cdpath_search" "W=\$(cd topic && pwd); $force_path_check" "$FORCE_ATTACHED_WT"
assert_allow_env "inherited CDPATH does not affect ./ relative ordinary cd" \
    "CDPATH=$cdpath_search" "cd ./topic && $dry_push" "$FORCE_ATTACHED_WT"
assert_allow_env "inherited CDPATH does not affect ./ relative cd/pwd capture" \
    "CDPATH=$cdpath_search" "W=\$(cd ./topic && pwd); $force_path_check" "$FORCE_ATTACHED_WT"
assert_allow_env "empty inherited CDPATH leaves relative ordinary cd proven" \
    "CDPATH=" "cd topic && $dry_push" "$FORCE_ATTACHED_WT"
assert_allow_env "empty inherited CDPATH leaves relative cd/pwd capture proven" \
    "CDPATH=" "W=\$(cd topic && pwd); $force_path_check" "$FORCE_ATTACHED_WT"

# Logical cd semantics vs physical filesystem lookup across symlink + dot-dot.
# Assert both identities in both directions:
#   1) From main root, wt-link -> feature/child: logical cd wt-link/.. stays on
#      main (ask), while physical git -C / realpath reaches feature (allow).
#   2) From feature root, main-link -> main/main-child: logical cd main-link/..
#      stays on feature (allow), while physical git -C / realpath / cd -P /
#      set -P reaches or may reach main (ask).
mkdir -p "$FORCE_ATTACHED_WT/child" "$FORCE_DETACHED_WT_REPO/main-child"
ln -s "$FORCE_ATTACHED_WT/child" "$FORCE_DETACHED_WT_REPO/wt-link"
ln -s "$FORCE_DETACHED_WT_REPO/main-child" "$FORCE_ATTACHED_WT/main-link"

# The hook observes the filesystem before any command in the submitted list
# runs. A link lookup is provable only while that snapshot is still valid.
fs_change="mkdir '$TEST_REPO/new-dir'"
# A normal fetch updates remote refs. The hook only inspects configuration
# here; the fetch and the dry-run push are both submitted as text.
fetch_prefix='W=$(pwd); git -C "$W" fetch origin'
git -C "$FORCE_PROT_FEATURE" remote add origin https://example.invalid/fixture.git
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null assert_allow \
    "a plain fetch preserves the checkout for an immediate use of the saved cwd" \
    "$fetch_prefix; $force_path_check" "$FORCE_PROT_FEATURE"
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null assert_allow \
    "a comment between pwd and fetch preserves the saved checkout" \
    'W=$(pwd)
# fetch the remote refs
git -C "$W" fetch origin; '"$force_path_check" "$FORCE_PROT_FEATURE"
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null with_config_override 1 user.useConfigOnly true assert_allow \
    "a plain fetch preserves the checkout for an immediate use of the saved cwd with the dispatched GIT_CONFIG pair" \
    "$fetch_prefix; $force_path_check" "$FORCE_PROT_FEATURE"
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null with_config_override 0 '' '' assert_allow \
    "a plain fetch preserves the checkout for an immediate use of the saved cwd with GIT_CONFIG_COUNT=0" \
    "$fetch_prefix; $force_path_check" "$FORCE_PROT_FEATURE"
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null with_config_override 1 user.useConfigOnly true assert_allow \
    "a comment between pwd and fetch preserves the saved checkout with the dispatched GIT_CONFIG pair" \
    'W=$(pwd)
# fetch the remote refs
git -C "$W" fetch origin; '"$force_path_check" "$FORCE_PROT_FEATURE"
PATH="$system_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null with_config_override 0 '' '' assert_allow \
    "a comment between pwd and fetch preserves the saved checkout with GIT_CONFIG_COUNT=0" \
    'W=$(pwd)
# fetch the remote refs
git -C "$W" fetch origin; '"$force_path_check" "$FORCE_PROT_FEATURE"
# Control (repo#978): the alternate executable leaves the saved checkout unknown.
PATH="$alternate_git_path" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null assert_ask_reason_matches \
    "a Git executable ahead of the system Git cannot preserve the saved checkout" \
    "$fetch_prefix; $force_path_check" 'branch it acts on is unknown' "$FORCE_PROT_FEATURE"
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null assert_ask_reason_matches \
    "another command after fetch expires the saved cwd" \
    "$fetch_prefix; $fs_change; $force_path_check" 'branch it acts on is unknown' "$FORCE_PROT_FEATURE"
for config_key in credential.helper remote.origin.fetch; do
    git config --file "$color_config" "$config_key" fixture
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$color_config" assert_ask_reason_matches \
        "color.ui and a custom $config_key cannot preserve checkout evidence" \
        "$fetch_prefix; $force_path_check" 'branch it acts on is unknown' "$FORCE_PROT_FEATURE"
    git config --file "$color_config" --unset "$config_key"
done
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$color_config" with_config_override 1 credential.helper fixture assert_ask_reason_matches \
    "a fetch with credential.helper from a GIT_CONFIG pair cannot preserve checkout evidence" \
    "$fetch_prefix; $force_path_check" 'branch it acts on is unknown' "$FORCE_PROT_FEATURE"
git -C "$FORCE_PROT_FEATURE" config core.hooksPath custom-hooks
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$color_config" assert_ask_reason_matches \
    "a fetch with custom hooks cannot preserve checkout evidence" \
    "$fetch_prefix; $force_path_check" 'branch it acts on is unknown' "$FORCE_PROT_FEATURE"
# The path can stay bound while the evidence for its checkout expires.
for binding in "W='$FORCE_ATTACHED_WT'" 'W=$(realpath wt-link)' 'W=$(cd wt-link && pwd)'; do
    assert_allow "git -C can use $binding across a no-op" \
        "$binding; :; $force_path_check" "$FORCE_DETACHED_WT_REPO"
    assert_ask_reason_matches "git -C needs fresh checkout evidence after $binding" \
        "$binding; $fs_change; $force_path_check" 'branch it acts on is unknown' "$FORCE_DETACHED_WT_REPO"
done
binding="W='$FORCE_ATTACHED_WT'"
assert_allow "descriptor duplication preserves the saved checkout" \
    "$binding; $force_path_check 2>&1" "$FORCE_DETACHED_WT_REPO"
assert_ask_reason_matches "a file redirection on Git needs fresh checkout evidence" \
    "$binding; $force_path_check > '$TEST_REPO/transcript'" 'branch it acts on is unknown' "$FORCE_DETACHED_WT_REPO"
assert_ask_reason_matches "a sibling substitution on Git needs fresh checkout evidence" \
    "$binding; $force_path_check \"\$(pwd)\"" 'branch it acts on is unknown' "$FORCE_DETACHED_WT_REPO"
for cd_form in 'cd "$W"' 'cd "$W" && cd .'; do
    assert_allow "Git inherits a proven cwd after $cd_form and a no-op" \
        "$binding; $cd_form && : && $dry_push" "$FORCE_DETACHED_WT_REPO"
    assert_ask_reason_matches "Git needs fresh checkout evidence after $cd_form" \
        "$binding; $cd_form && $fs_change && $dry_push" 'branch it acts on is unknown' "$FORCE_DETACHED_WT_REPO"
done
for capture in '$(realpath wt-link)' '$(cd wt-link && pwd)'; do
    assert_allow "a stable prefix allows the directory capture $capture" \
        "cd .; W=$capture; $force_path_check" "$FORCE_DETACHED_WT_REPO"
    assert_ask "a filesystem-changing prefix invalidates $capture" \
        "$fs_change; cd .; W=$capture; $force_path_check" "$FORCE_DETACHED_WT_REPO"
    assert_ask "a sibling substitution invalidates $capture" \
        "OTHER=\$($fs_change) W=$capture; $force_path_check" "$FORCE_DETACHED_WT_REPO"
done
for cd_form in 'cd wt-link' 'cd -P wt-link'; do
    assert_allow "a stable prefix allows $cd_form" \
        "cd .; $cd_form; $dry_push" "$FORCE_DETACHED_WT_REPO"
    assert_ask "a filesystem-changing prefix invalidates $cd_form" \
        "$fs_change; $cd_form; $dry_push" "$FORCE_DETACHED_WT_REPO"
done

assert_ask "logical cd across symlink/.. returns to main root (asks)" \
    "cd wt-link/.. && $dry_push" "$FORCE_DETACHED_WT_REPO"
assert_ask "logical cd into symlink then cd .. returns to main root (asks)" \
    "cd wt-link && cd .. && $dry_push" "$FORCE_DETACHED_WT_REPO"
assert_ask "logical cd/pwd capture across symlink/.. returns main root (asks)" \
    "W=\$(cd wt-link/.. && pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "logical cd/pwd semicolon capture across symlink/.. returns main root (asks)" \
    "W=\$(cd wt-link/..; pwd); $force_path_check" "$FORCE_DETACHED_WT_REPO"
assert_ask "logical cd via variable across symlink/.. returns to main root (asks)" \
    "W='wt-link/..'; cd \"\$W\" && $dry_push" "$FORCE_DETACHED_WT_REPO"
assert_allow "physical git -C across symlink/.. reaches feature worktree (allows)" \
    "git -C wt-link/.. push --dry-run --force-with-lease" "$FORCE_DETACHED_WT_REPO"
assert_allow "realpath capture across symlink/.. resolves physically to feature worktree (allows)" \
    "W=\$(realpath wt-link/..); $force_path_check" "$FORCE_DETACHED_WT_REPO"

assert_allow "logical cd across symlink/.. from feature root returns to feature root (allows)" \
    "cd main-link/.. && $dry_push" "$FORCE_ATTACHED_WT"
assert_allow "logical cd into symlink then cd .. from feature root returns to feature root (allows)" \
    "cd main-link && cd .. && $dry_push" "$FORCE_ATTACHED_WT"
assert_allow "logical cd/pwd capture across symlink/.. from feature root returns feature root (allows)" \
    "W=\$(cd main-link/.. && pwd); $force_path_check" "$FORCE_ATTACHED_WT"
assert_ask "physical git -C across symlink/.. from feature root reaches main checkout (asks)" \
    "git -C main-link/.. push --dry-run --force-with-lease" "$FORCE_ATTACHED_WT"
assert_ask "realpath capture across symlink/.. from feature root reaches main checkout (asks)" \
    "W=\$(realpath main-link/..); $force_path_check" "$FORCE_ATTACHED_WT"
assert_ask "cd into realpath of symlink/.. reaches main checkout (asks)" \
    "W=\$(realpath main-link/..); cd \"\$W\" && $dry_push" "$FORCE_ATTACHED_WT"
assert_ask "cd into realpath(symlink)/.. reaches main checkout (asks)" \
    "W=\$(realpath main-link); cd \"\$W/..\" && $dry_push" "$FORCE_ATTACHED_WT"
assert_ask "logical cd into symlink then git -C .. resolves physically to main checkout (asks)" \
    "cd main-link && git -C .. push --dry-run --force-with-lease" "$FORCE_ATTACHED_WT"
assert_ask "cd -P into symlink then cd .. reaches main checkout (asks)" \
    "cd -P main-link && cd .. && $dry_push" "$FORCE_ATTACHED_WT"
assert_ask "set -P makes logical vs physical cd across symlink/.. ambiguous (asks)" \
    "set -P; cd main-link/.. && $dry_push" "$FORCE_ATTACHED_WT"

# The command is data: a substitution that WOULD create a file if run must
# leave no file behind, and its assignment must not count as a proven path.
FORCE_16496_MARK="$(mktemp -u "${TMPDIR:-/tmp}/repo-16496-executed.XXXXXX")"
assert_ask "repo#16496: command is data -- \$(touch ...) in an assignment is not executed and its value is not trusted" \
    "DOCS_WT=\$(touch $FORCE_16496_MARK; echo $FORCE_DETACHED_WT)
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
assert_ask "repo#16496: command is data -- \$(cd <dir> && touch ... && pwd) is not executed and not trusted" \
    "DOCS_WT=\$(cd $FORCE_DETACHED_WT && touch $FORCE_16496_MARK && pwd)
git -C \"\$DOCS_WT\" reset --hard origin/main" "$FORCE_DETACHED_WT_REPO"
TOTAL=$((TOTAL + 1))
if [[ ! -e "$FORCE_16496_MARK" ]]; then
    PASS=$((PASS + 1))
    echo -e "  ${GREEN}PASS${NC}: repo#16496: command is data -- the guard executed nothing from the command text"
else
    FAIL=$((FAIL + 1))
    echo -e "  ${RED}FAIL${NC}: repo#16496: command is data -- the guard executed a substitution from the command text ($FORCE_16496_MARK exists)"
    rm -f "$FORCE_16496_MARK"
fi

echo -e "${YELLOW}--- repo#952: leading sudo options in force-op branch scope ---${NC}"
assert_ask_env "#952 default(all): bare sudo git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): bare sudo git push --force asks" \
    "REPO_GUARD_ENGINE=bash" "sudo git push --force origin feature/x" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -n git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -n git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -E git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -E git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -nE git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -nE git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo --non-interactive git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo --non-interactive git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo --preserve-env git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo --preserve-env git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo --preserve-env=HOME git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo --preserve-env=HOME git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -u alice git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -u alice git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -ualice git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -ualice git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -nu alice git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -nu alice git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo --user alice git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo --user alice git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo --user=alice git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo --user=alice git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -u git git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -u git git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -p quoted prompt git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" 'sudo -p "Enter password: " git reset --hard HEAD~1' "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -- git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -- git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -- skips input redirection before git" \
    "REPO_GUARD_ENGINE=bash" "sudo -- < /dev/null git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -- skips input redirection after an environment assignment" \
    "REPO_GUARD_ENGINE=bash" "sudo -- FOO=1 < /dev/null git reset --hard HEAD~1" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -n git push --force origin feature/x asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -n git push --force origin feature/x" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -E git push --force-with-lease origin feature/x asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -E git push --force-with-lease origin feature/x" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -u alice git push --force origin feature/x asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -u alice git push --force origin feature/x" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -ualice git push -f origin feature/x asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -ualice git push -f origin feature/x" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo --user=alice git push --force origin feature/x asks" \
    "REPO_GUARD_ENGINE=bash" "sudo --user=alice git push --force origin feature/x" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo -n -- git push --force origin feature/x asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -n -- git push --force origin feature/x" "$FORCE_ALL_REPO"
assert_ask_env "#952 default(all): sudo --bogus git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo --bogus git reset --hard HEAD~1" "$FORCE_ALL_REPO"

assert_ask_env "#952 protected(main): sudo -n git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -n git reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"
assert_ask_env "#952 protected(main): sudo -E git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -E git reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"
assert_ask_env "#952 protected(main): sudo -u alice git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -u alice git reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"
assert_ask_env "#952 protected(main): sudo --user=alice git push --force origin HEAD asks" \
    "REPO_GUARD_ENGINE=bash" "sudo --user=alice git push --force origin HEAD" "$FORCE_PROT_DEFAULT"
assert_ask_env "#952 protected(main): sudo -- git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -- git reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"
assert_ask_env "#952 protected(main): nohup sudo -E git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "nohup sudo -E git reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"
assert_ask_env "#952 protected(main): sudo -n env git reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -n env git reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"
assert_ask_env "#952 protected(main): sudo cd feature && git reset --hard does not move parent cwd" \
    "REPO_GUARD_ENGINE=bash" "sudo cd \"$FORCE_PROT_FEATURE\" && git reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"
assert_ask_env "#952 protected(main): sudo -n cd feature && git reset --hard does not move parent cwd" \
    "REPO_GUARD_ENGINE=bash" "sudo -n cd \"$FORCE_PROT_FEATURE\" && git reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"
assert_ask_env "#952 protected(main): sudo -n export W=feature does not bind parent var" \
    "REPO_GUARD_ENGINE=bash" "sudo -n export W=\"$FORCE_PROT_FEATURE\"; git -C \"\$W\" reset --hard HEAD~1" "$FORCE_PROT_DEFAULT"

assert_allow_env "#952 protected(feature): sudo -n git reset --hard allows" \
    "REPO_GUARD_ENGINE=bash" "sudo -n git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_allow_env "#952 protected(feature): sudo -u alice git push --force origin feature/work allows" \
    "REPO_GUARD_ENGINE=bash" "sudo -u alice git push --force origin feature/work" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(worktree): sudo -n git -C main reset --hard asks" \
    "REPO_GUARD_ENGINE=bash" "sudo -n git -C \"$FORCE_DETACHED_WT_REPO\" reset --hard HEAD~1" "$FORCE_ATTACHED_WT"
assert_allow_env "#952 protected(feature): sudo -n git -C unrelated-scratch reset --hard allows" \
    "REPO_GUARD_ENGINE=bash" "sudo -n git -C \"$FORCE_PROT_DEFAULT\" reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -n continuation reparse with dynamic -C asks" \
    "REPO_GUARD_ENGINE=bash" 'sudo -n git -C "$(cd /tmp && pwd)" reset --hard HEAD~1' "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): GIT_DIR prefix before sudo -n stays uncertain and asks" \
    "REPO_GUARD_ENGINE=bash" "GIT_DIR=/tmp/x sudo -n git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo --bogus git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" "sudo --bogus git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -Z git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" "sudo -Z git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -D main git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" "sudo -D \"$FORCE_PROT_DEFAULT\" git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo --chdir=main git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" "sudo --chdir=\"$FORCE_PROT_DEFAULT\" git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -R /tmp git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" "sudo -R /tmp git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_allow_env "#952 protected(feature): sudo --chdir printf treats git words as arguments" \
    "REPO_GUARD_ENGINE=bash" "sudo --chdir=/tmp printf '%s\\n' git reset --hard" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -s git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" "sudo -s git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -s Git force check skips shell redirections" \
    "REPO_GUARD_ENGINE=bash" "sudo -s git < /dev/null reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -s quoted git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" 'sudo -s "git reset --hard HEAD~1"' "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -i git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" "sudo -i git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -h git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" "sudo -h git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo --user= incomplete git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" "sudo --user= git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -u -n incomplete git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" "sudo -u -n git reset --hard HEAD~1" "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo dynamic option git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" 'sudo "$OPT" git reset --hard HEAD~1' "$FORCE_PROT_FEATURE"
assert_ask_env "#952 protected(feature): sudo -u unquoted var git reset --hard fails closed" \
    "REPO_GUARD_ENGINE=bash" 'sudo -u $U git reset --hard HEAD~1' "$FORCE_PROT_FEATURE"
assert_allow_env "#952 protected(feature): sudo --bogus git status allows" \
    "REPO_GUARD_ENGINE=bash" "sudo --bogus git status" "$FORCE_PROT_FEATURE"

for force_repo in "$FORCE_ALL_REPO" "$FORCE_PROT_FEATURE"; do
    assert_allow_env "#952: unresolved sudo user keeps prompt text out of the force scan" \
        "REPO_GUARD_ENGINE=bash" 'sudo -u "$RUN_AS" -p "reset --hard" id' "$force_repo"
    assert_allow_env "#952: sudo shell mode keeps printf arguments out of the force scan" \
        "REPO_GUARD_ENGINE=bash" 'sudo -s printf "%s\n" "git reset --hard"' "$force_repo"
    assert_allow_env "#952: sudo shell mode keeps arguments after sh -c out of the force scan" \
        "REPO_GUARD_ENGINE=bash" 'sudo -s sh -c "printf %s" sh "git reset --hard"' "$force_repo"
    assert_allow_env "#952: sudo -s sh -c literal printf keeps force text as output" \
        "REPO_GUARD_ENGINE=bash" "sudo -s sh -c 'printf %s git reset --hard'" "$force_repo"
    assert_allow_env "#952: sudo -i bash -c literal echo keeps force text as output" \
        "REPO_GUARD_ENGINE=bash" "sudo -i bash -c 'echo git push --force'" "$force_repo"
    assert_ask_env "#952: sudo -s sh -c literal git force operation still asks" \
        "REPO_GUARD_ENGINE=bash" "sudo -s sh -c 'git reset --hard HEAD~1'" "$force_repo"
    assert_allow_env "#952: sudo quoted -u value then -l only queries a Git force operation" \
        "REPO_GUARD_ENGINE=bash" 'sudo -u "$RUN_AS" -l git reset --hard HEAD~1' "$force_repo"
    assert_allow_env "#952: sudo quoted -U value then --list only queries a Git force operation" \
        "REPO_GUARD_ENGINE=bash" 'sudo -U "$ACCOUNT" --list git reset --hard HEAD~1' "$force_repo"
    assert_allow_env "#952: sudo quoted -p value then -nl only queries a Git force operation" \
        "REPO_GUARD_ENGINE=bash" 'sudo -p "$PROMPT" -nl git reset --hard HEAD~1' "$force_repo"
    for ws in "  " "$(printf '\t')"; do
        assert_allow_env "#952: sudo -s sh -c indented printf keeps force text as output" \
            "REPO_GUARD_ENGINE=bash" "sudo -s sh -c '${ws}printf %s git reset --hard'" "$force_repo"
        assert_ask_env "#952: sudo -s sh -c indented git force operation still asks" \
            "REPO_GUARD_ENGINE=bash" "sudo -s sh -c '${ws}git reset --hard HEAD~1'" "$force_repo"
    done
    assert_ask_env "#952: sudo -s sh -c unrecognized first word stays conservative" \
        "REPO_GUARD_ENGINE=bash" "sudo -s sh -c 'if git reset --hard HEAD~1'" "$force_repo"
    for opt in '-u"$RUN_AS"' '--user="$RUN_AS"' '-nu"${RUN_AS}"' '-u "$1"' '--prompt="$P"'; do
        assert_allow_env "#952: sudo scalar $opt then -l only queries a Git force operation" \
            "REPO_GUARD_ENGINE=bash" "sudo $opt -l git reset --hard HEAD~1" "$force_repo"
    done
    for opt in '-u "$@"' '-u "${A[@]}"' '-u"$@"' '--user="${A[@]}"' '-u "${!R}"' '-p"$P"' '-n"$X"'; do
        assert_ask_env "#952: sudo multi-word $opt does not prove a policy query" \
            "REPO_GUARD_ENGINE=bash" "sudo $opt -l git reset --hard HEAD~1" "$force_repo"
    done
    assert_allow_env "#952: sudo -l only queries policy for a Git force operation" \
        "REPO_GUARD_ENGINE=bash" "sudo -l git reset --hard HEAD~1" "$force_repo"
    assert_allow_env "#952: sudo --list only queries policy for a Git force operation" \
        "REPO_GUARD_ENGINE=bash" "sudo --list -- git reset --hard HEAD~1" "$force_repo"
done

# Clean up force-scope temp repos.
rm -rf "$FORCE_DETACHED_WT_REPO"
for _force_dir in "$FORCE_ALL_REPO" "$FORCE_PROT_DEFAULT" "$FORCE_PROT_FEATURE" \
    "$FORCE_PROT_DETACHED" "$FORCE_OFF_REPO" "$FORCE_BAD_REPO" "$FORCE_BOGUS_REPO"; do
    [[ -n "$_force_dir" && "$_force_dir" != "/" && -d "$_force_dir/.loom" ]] && rm -rf "$_force_dir"
done

echo ""

# =========================================================================

print_summary
