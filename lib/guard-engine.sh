#!/usr/bin/env bash
# The opt-in Rust guard engine (2AMLogic/loom#17177): fetch, verify and place
# the standalone `loom-guard` binary for `install.sh --guard-engine=rust`.
#
# hooks/repo/guard-destructive.sh hands a call to this binary only when
# guards.engine (or REPO_GUARD_ENGINE) is "rust" or "shadow" and the binary is
# present, so installing it changes nothing by itself. The steps below are the
# ones loom-guard's README "Install" section defines: map the host to a release
# target, download that target's archive and the release's SHA256SUMS, check
# the archive against its line, extract `loom-guard`.
#
# Sourced by install.sh; needs its error/success/info helpers.

# The ONE place the loom-guard release is pinned: the version and, below it,
# each target's two digests — the archive's, and the digest of the `loom-guard`
# binary inside it. Bump them together to adopt a release: copy the archive
# digests from that release's SHA256SUMS, then take each binary's from the
# verified archive itself (`tar -xzOf <archive> loom-guard | sha256sum`), which
# lists nothing about its contents. The fetch refuses an archive whose binary
# is not the one pinned beside it.
#
# The download must match the pinned digest, and also its line in the
# release's own SHA256SUMS (a second check). The SHA256SUMS check alone would
# prove only that the download is intact, not that it is the archive that was
# pinned, so the pinned digest is what makes this a pin.
# REPO_LOOM_GUARD_RELEASE_BASE moves where the files come from (tests use a
# stub file:// release); it never relaxes the digest check. A version
# containing "unreleased" is refused unless that override is set.
LOOM_GUARD_VERSION="0.1.1"
guard_engine_pinned_sha256() {  # <target> -> the pinned archive digest
  case "$1" in
    x86_64-unknown-linux-musl)  echo 2afa96225da6fb1d41c7c7c92b8558aba41f0723e22652441c7ce3658e0b9bb7 ;;
    aarch64-unknown-linux-musl) echo 166ba12edb5f06097b7ee8bdd6e5d6d60dba3986d82c3a6334f5ca0ce725f254 ;;
    aarch64-apple-darwin)       echo 26958285b21bd4d531960e02389e65633efd321d4396b01a7079a3f9acdebe3a ;;
    *) return 1 ;;
  esac
}

# The archive digest says nothing about the file extracted from it, so on its
# own it could not tell an installed loom-guard of an older release from the
# pinned one — the binary reports no version (`loom-guard --version` prints
# nothing and exits 0). This second digest is what an installed binary is
# compared against instead, by guard_engine_is_current, with no download.
guard_engine_pinned_binary_sha256() {  # <target> -> the pinned digest of the binary inside the archive
  case "$1" in
    x86_64-unknown-linux-musl)  echo 13cb16848fa5f4b90b5a8f7cda765bb0de2b06281200804148f5d535f8cc846a ;;
    aarch64-unknown-linux-musl) echo 15b67ce5306552ff8569239b1957445c02fbc509d16dcf6c794eea452f1cea7a ;;
    aarch64-apple-darwin)       echo f1cb8b4e01e8c6661a1ccd60c0fbf75f1c67d7813b2016e961931b3470a29c94 ;;
    *) return 1 ;;
  esac
}
LOOM_GUARD_RELEASE_BASE="${REPO_LOOM_GUARD_RELEASE_BASE:-https://github.com/2AMLogic/loom-guard/releases/download/v$LOOM_GUARD_VERSION}"

# Where the binary lands in the consumer, relative to its root. The guard looks
# for it at <hooks dir>/../bin/loom-guard, which is this path.
GUARD_ENGINE_BIN_REL=".claude/skills/repo/bin/loom-guard"

# guard_engine_error <message> — fail the run. install.sh's error() exits 1
# before anything is written; resync-installed.sh routes it to its own die().
guard_engine_error() { error "${GUARD_ENGINE_WHY:---guard-engine=rust}: $*"; }

# guard_engine_target -> the release target for this host, or nonzero.
guard_engine_target() {
  case "$(uname -s)/$(uname -m)" in
    Linux/x86_64)              echo x86_64-unknown-linux-musl ;;
    Linux/aarch64|Linux/arm64) echo aarch64-unknown-linux-musl ;;
    Darwin/arm64)              echo aarch64-apple-darwin ;;
    *) return 1 ;;
  esac
}

# guard_engine_sha256 <file> -> the lowercase hex digest.
guard_engine_sha256() {
  local out
  if command -v sha256sum >/dev/null 2>&1; then
    out="$(sha256sum <"$1")" || return 1
  elif command -v shasum >/dev/null 2>&1; then
    out="$(shasum -a 256 <"$1")" || return 1
  else
    return 1
  fi
  printf '%s' "${out%% *}" | tr 'A-F' 'a-f'
}

# guard_engine_is_current <target-root> -> 0 when loom-guard is installed at
# <target-root> and is exactly the pinned binary. A hash of the local file, so
# it never downloads: this is what lets a reinstall or a resync skip the fetch,
# and what makes a pin bump, a deleted binary or a replaced one fetch again.
guard_engine_is_current() {
  local target installed
  [[ -f "$1/$GUARD_ENGINE_BIN_REL" ]] || return 1
  target="$(guard_engine_target)" || return 1
  installed="$(guard_engine_sha256 "$1/$GUARD_ENGINE_BIN_REL")" || return 1
  [[ "$installed" == "$(guard_engine_pinned_binary_sha256 "$target")" ]]
}

# guard_engine_fetch -> sets GUARD_ENGINE_STAGED to a verified binary in a
# temp dir (caller places it with guard_engine_place). Fails through
# guard_engine_error() on any failure, before anything is written to the
# target; an EXIT trap removes the temp dir however the installer ends.
GUARD_ENGINE_STAGED=""
GUARD_ENGINE_TMP=""
guard_engine_fetch() {
  if [[ "$LOOM_GUARD_VERSION" == *unreleased* && -z "${REPO_LOOM_GUARD_RELEASE_BASE:-}" ]]; then
    guard_engine_error "no loom-guard release is pinned yet (LOOM_GUARD_VERSION $LOOM_GUARD_VERSION in lib/guard-engine.sh names no release)"
  fi
  local target asset tmp expected actual pinned pinned_binary binary
  target="$(guard_engine_target)" \
    || guard_engine_error "no loom-guard release binary for $(uname -s) $(uname -m)"
  pinned="$(guard_engine_pinned_sha256 "$target")" && [[ "$pinned" =~ ^[0-9a-f]{64}$ ]] \
    || guard_engine_error "lib/guard-engine.sh pins no digest for $target"
  pinned_binary="$(guard_engine_pinned_binary_sha256 "$target")" && [[ "$pinned_binary" =~ ^[0-9a-f]{64}$ ]] \
    || guard_engine_error "lib/guard-engine.sh pins no binary digest for $target"
  command -v curl >/dev/null 2>&1 || guard_engine_error "needs curl"
  asset="loom-guard-$target.tar.gz"
  tmp="$(mktemp -d)" || guard_engine_error "cannot create a temp directory"
  GUARD_ENGINE_TMP="$tmp"
  trap 'rm -rf "$GUARD_ENGINE_TMP"' EXIT
  curl -fsSL "$LOOM_GUARD_RELEASE_BASE/$asset" -o "$tmp/$asset" \
    || guard_engine_error "download failed: $LOOM_GUARD_RELEASE_BASE/$asset"
  curl -fsSL "$LOOM_GUARD_RELEASE_BASE/SHA256SUMS" -o "$tmp/SHA256SUMS" \
    || guard_engine_error "download failed: $LOOM_GUARD_RELEASE_BASE/SHA256SUMS"
  # sha256sum format: "<hex>  <name>" (or "<hex> *<name>" in binary mode).
  # Compare digests ourselves rather than piping the asset's line into
  # `sha256sum -c`: macOS's BSD sha256sum exits 0 on empty input, so a missing
  # line would pass. Exactly one 64-hex match is required.
  expected="$(awk -v f="$asset" '$2 == f || $2 == "*" f { print tolower($1) }' "$tmp/SHA256SUMS")"
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] \
    || guard_engine_error "SHA256SUMS has no single entry for $asset"
  actual="$(guard_engine_sha256 "$tmp/$asset")" \
    || guard_engine_error "no sha256sum or shasum to verify $asset"
  [[ "$actual" == "$pinned" ]] \
    || guard_engine_error "checksum mismatch for $asset: got $actual, lib/guard-engine.sh pins $pinned"
  [[ "$actual" == "$expected" ]] \
    || guard_engine_error "checksum mismatch for $asset: got $actual, the release's SHA256SUMS says $expected"
  tar -xzf "$tmp/$asset" -C "$tmp" loom-guard 2>/dev/null && [[ -f "$tmp/loom-guard" ]] \
    || guard_engine_error "$asset holds no loom-guard binary"
  # The binary must be the one pinned beside its archive, or the pin is wrong:
  # placed, it would read as stale and be fetched again on every run.
  binary="$(guard_engine_sha256 "$tmp/loom-guard")" \
    || guard_engine_error "no sha256sum or shasum to verify the loom-guard inside $asset"
  [[ "$binary" == "$pinned_binary" ]] \
    || guard_engine_error "$asset holds a loom-guard that is not the pinned binary: got $binary, lib/guard-engine.sh pins $pinned_binary"
  chmod 0755 "$tmp/loom-guard"
  GUARD_ENGINE_STAGED="$tmp/loom-guard"
  info "loom-guard $LOOM_GUARD_VERSION ($target) downloaded; matches the pinned digest and SHA256SUMS"
}

# guard_engine_place <target-root> — move the staged binary into place.
guard_engine_place() {
  local dest="$1/$GUARD_ENGINE_BIN_REL"
  mkdir -p "${dest%/*}"
  mv -f "$GUARD_ENGINE_STAGED" "$dest" || guard_engine_error "Could not install $GUARD_ENGINE_BIN_REL"
  rm -rf "${GUARD_ENGINE_STAGED%/*}"
  success "Installed $GUARD_ENGINE_BIN_REL (select it with guards.engine \"rust\" or \"shadow\", or REPO_GUARD_ENGINE)"
}
