#!/usr/bin/env bash
# The on-disk shape of the two install-metadata files, shared by install.sh and
# scripts/repo/resync-installed.sh.
#
# WHY THIS FILE EXISTS: requirements C5 and C6 of INSTALLER-CONTRACT.md are a
# SPLIT — the tracked `install-metadata.json` must contain only fields that are
# identical on every machine at a given version, and everything machine-local
# (absolute source path, timestamps) must live in the gitignored
# `.install-local.json` sidecar. Two writers of that split (the installer and the
# resync) would eventually disagree about which field goes where, and the
# resulting bug is the one repo#96 already cost this project once: a
# machine-local value in a tracked file, wrong on every machine but one. One
# emitter, two callers.
#
# Both functions write JSON to stdout; the caller decides where it lands (and
# resync stages + renames rather than writing in place).

# Bumped when the on-disk layout of an install changes in a way a consumer must
# notice — a moved destination, a renamed/removed metadata field, a changed
# meaning. Additive fields do NOT bump it. Consumers compare the installed
# `layout_version` against the source's to decide whether a plain resync is
# enough or the installer has to be re-run.
#
# 1 -> 2 (repo#285): the install gained a second destination root, the Codex
# skill surface at `.agents/skills/repo/`. A resync deliberately will not create
# it (it refreshes what is installed; it does not adopt new surfaces), so an
# install still at layout 1 needs the installer re-run to pick it up — which is
# exactly what the mismatch warning tells the operator.
REPO_SKILLS_LAYOUT_VERSION=2

# The linked mode's layout (INSTALLER-CONTRACT.md L3, repo#880), versioned
# SEPARATELY from the copy layout above on purpose: the two modes' on-disk
# shapes evolve independently, so sharing one counter would make a linked
# consumer warn about a copy-layout change it never had, and vice versa.
#
# Bumped only when the SET OF LINKS changes — a link added, renamed or
# removed. Adding, renaming or removing a shipped FILE never bumps it: under
# a link the file arrives with the channel pointer, which is the whole point
# of the mode. A linked consumer's `.repo/install-metadata.json` records the
# value it was linked at, and resync-installed.sh compares it with the
# channel's `layout_version` file (L7) to decide between "nothing to refresh"
# and "re-link".
#
# 1 (repo#880): `.claude/commands/repo`, `.claude/skills/repo` and
# `.agents/skills/repo` are directory symlinks into the channel.
REPO_SKILLS_LINKED_LAYOUT_VERSION=1

# metadata_linked_json <link_root> <channel> <min_version> [guard_hook_policy]
#
# NOT carried: `guardEngineBinary` (repo#1118). The loom-guard binary is a
# copy-mode feature; install.sh --link refuses --guard-engine=rust, so a linked
# file never records the opt-in (the binary would have to live under the
# channel symlink, in the shared immutable tree).
#
# The TRACKED file of a LINKED consumer, written to the repo-owned
# `.repo/install-metadata.json` (L5) because every directory a copy install
# keeps it in is a symlink there. Shape, from the contract:
#   mode           "linked"
#   link_root      the link root the links were written for
#   channel        the channel the links name
#   layout_version REPO_SKILLS_LINKED_LAYOUT_VERSION
#   min_version    the oldest tool version this repo is known to work with
# and `"guardHook": "disabled"` only when the operator opted out (--no-guard),
# same policy-vs-outcome rule as metadata_tracked_json.
#
# It deliberately records NEITHER `version` NOR `commit`: the version in force
# is whatever the channel points at on this machine, read at runtime from
# <link_root>/<channel>/VERSION, so a copy of it here would go stale on the
# next --activate. `link_root` is the one absolute path allowed in a tracked
# file — the contract fixes it as identical on every machine that opens the
# repo (the committed links embed it anyway). No C6 sidecar exists in linked
# mode: there is no source clone to point at.
metadata_linked_json() {
  local link_root="$1" channel="$2" min_version="$3" guard_hook_policy="${4:-}"
  jq -n --arg root "$link_root" --arg channel "$channel" --arg min "$min_version" \
    --argjson layout "$REPO_SKILLS_LINKED_LAYOUT_VERSION" --arg policy "$guard_hook_policy" '
    {mode:"linked", link_root:$root, channel:$channel, layout_version:$layout}
    + (if $policy == "disabled" then {guardHook:$policy} else {} end)
    + {min_version:$min}'
}

# metadata_tracked_json <version> <commit> <dev> <filtered> <commands-newline-list> [guard_hook_installed] [guard_hook_policy] [tag] [guard_engine_binary]
#
# The TRACKED file. Every field here is a property of the release + the selected
# command set (or, for `filtered`/`guardHookInstalled`, a deliberate decision
# made once at install time that a later resync must keep respecting — see
# INSTALLER-CONTRACT.md C7), so two machines installing the same version with
# the same options produce byte-identical output and consumer history stays
# clean. Never add a path, hostname, or timestamp to this function.
#
# `guardHookInstalled` (repo#490): whether hooks/repo/guard-destructive.sh was
# actually copied into the target, or the install deferred to a
# destructive-command guard some OTHER tool already wired into
# .claude/settings.json (Loom, most commonly). Defaults to true — the historical
# behavior — so a pre-repo#490 call site (or a metadata read with the field
# absent) is treated as "the guard was installed", matching what every install
# before this field existed actually did.
#
# `guardHook` (repo#557): the operator's explicit guard POLICY, distinct from
# `guardHookInstalled` (the OUTCOME of one install run). Emitted only when the
# policy is "disabled" (`install.sh --no-guard`), so it is purely additive:
# every install without an opt-out stays byte-identical to what this emitter
# produced before the field existed. A recorded "disabled" policy is what makes
# a later plain `install.sh` / resync keep the guard out; `guardHookInstalled:
# false` alone never does, because it also means "deferred to another tool's
# guard", which is re-evaluated on every install. Re-enabling is deleting this
# one line from `.claude/skills/repo/install-metadata.json` and re-running
# install.sh.
#
# `tag` (repo#669): the release tag (`vX.Y.Z`) the source clone's HEAD sits
# exactly on, so a consumer can pin a release instead of a bare commit. Emitted
# only when non-empty, so it is purely additive: an install from an untagged
# commit stays byte-identical to what this emitter produced before the field
# existed. It is a function of the commit alone, so the C5 machine-independence
# guarantee holds.
#
# `guardEngineBinary` (repo#1118): the operator's opt-in to the loom-guard
# binary, written only as "rust" (`install.sh --guard-engine=rust`, or an
# earlier run's saved field). A policy like `guardHook`, and additive the same
# way: an install without the opt-in emits nothing. It is what makes a plain
# reinstall and the resync fetch the binary pinned in lib/guard-engine.sh
# whenever it is missing or is not the pinned one — the binary is gitignored,
# so a clone that has to remember the flag never gets a pin bump. The binary
# itself is machine-local and never recorded here; only the intent is.
# Opting out is deleting this line and re-running install.sh.
#
# The ninth argument is that opt-in ("rust", or empty).
metadata_tracked_json() {
  local version="$1" commit="$2" dev="$3" filtered="$4" commands="$5" \
        guard_hook_installed="${6:-true}" guard_hook_policy="${7:-}" tag="${8:-}" \
        guard_engine_binary commands_json
  guard_engine_binary="${9:-}"
  commands_json="$(printf '%s\n' "$commands" | sed '/^$/d; s/.*/"&"/' | paste -sd, -)"
  echo "{"
  echo "  \"version\": \"$version\","
  echo "  \"commit\": \"$commit\","
  [[ -n "$tag" ]] && echo "  \"tag\": \"$tag\","
  echo "  \"layout_version\": $REPO_SKILLS_LAYOUT_VERSION,"
  echo "  \"dev\": $dev,"
  echo "  \"filtered\": $filtered,"
  echo "  \"guardHookInstalled\": $guard_hook_installed,"
  [[ "$guard_hook_policy" == disabled ]] && echo "  \"guardHook\": \"disabled\","
  [[ "$guard_engine_binary" == rust ]] && echo "  \"guardEngineBinary\": \"rust\","
  echo "  \"commands\": [$commands_json]"
  echo "}"
}

# metadata_sidecar_json <source-root> <installed_at> [last_resync]
#
# The MACHINE-LOCAL sidecar (gitignored). The absolute path of the source clone
# and the timestamps mean nothing in any other checkout. `last_resync` is
# emitted only when a resync produced it.
metadata_sidecar_json() {
  local source_root="$1" installed_at="$2" last_resync="${3:-}"
  echo "{"
  echo "  \"source\": \"$source_root\","
  if [[ -n "$last_resync" ]]; then
    echo "  \"installed_at\": \"$installed_at\","
    echo "  \"last_resync\": \"$last_resync\""
  else
    echo "  \"installed_at\": \"$installed_at\""
  fi
  echo "}"
}
