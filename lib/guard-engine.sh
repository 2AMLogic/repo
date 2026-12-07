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
# each target archive's sha256. Bump them together to adopt a release, copying
# the digests from that release's SHA256SUMS.
#
# The download must match the pinned digest, and also its line in the
# release's own SHA256SUMS (a second check). The SHA256SUMS check alone would
# prove only that the download is intact, not that it is the archive that was
# pinned, so the pinned digest is what makes this a pin.
# REPO_LOOM_GUARD_RELEASE_BASE moves where the files come from (tests use a
# stub file:// release); it never relaxes the digest check. A version
# containing "unreleased" is refused unless that override is set.
LOOM_GUARD_VERSION="0.1.0"
guard_engine_pinned_sha256() {  # <target> -> the pinned archive digest
  case "$1" in
    x86_64-unknown-linux-musl)  echo 728896072b87f45897560c4637b5abc66ced22deaf0ddda7352fc2da58b6b4f4 ;;
    aarch64-unknown-linux-musl) echo 56e2716809643ba869b019d39da51a57b329774b9f72ec86b77772292af21689 ;;
    aarch64-apple-darwin)       echo 09dd8b4f8a6c6063db7a26d6eade7b7b4b72369f2367de303f417d91593a6ef9 ;;
    *) return 1 ;;
  esac
}
LOOM_GUARD_RELEASE_BASE="${REPO_LOOM_GUARD_RELEASE_BASE:-https://github.com/2AMLogic/loom-guard/releases/download/v$LOOM_GUARD_VERSION}"

# Where the binary lands in the consumer, relative to its root. The guard looks
# for it at <hooks dir>/../bin/loom-guard, which is this path.
GUARD_ENGINE_BIN_REL=".claude/skills/repo/bin/loom-guard"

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

# guard_engine_fetch -> sets GUARD_ENGINE_STAGED to a verified binary in a
# temp dir (caller places it with guard_engine_place). Exits through error()
# on any failure, before anything is written to the target; an EXIT trap
# removes the temp dir however the installer ends.
GUARD_ENGINE_STAGED=""
GUARD_ENGINE_TMP=""
guard_engine_fetch() {
  if [[ "$LOOM_GUARD_VERSION" == *unreleased* && -z "${REPO_LOOM_GUARD_RELEASE_BASE:-}" ]]; then
    error "--guard-engine=rust: no loom-guard release is pinned yet (LOOM_GUARD_VERSION $LOOM_GUARD_VERSION in lib/guard-engine.sh names no release)"
  fi
  local target asset tmp expected actual pinned
  target="$(guard_engine_target)" \
    || error "--guard-engine=rust: no loom-guard release binary for $(uname -s) $(uname -m)"
  pinned="$(guard_engine_pinned_sha256 "$target")" && [[ "$pinned" =~ ^[0-9a-f]{64}$ ]] \
    || error "--guard-engine=rust: lib/guard-engine.sh pins no digest for $target"
  command -v curl >/dev/null 2>&1 || error "--guard-engine=rust needs curl"
  asset="loom-guard-$target.tar.gz"
  tmp="$(mktemp -d)" || error "--guard-engine=rust: cannot create a temp directory"
  GUARD_ENGINE_TMP="$tmp"
  trap 'rm -rf "$GUARD_ENGINE_TMP"' EXIT
  curl -fsSL "$LOOM_GUARD_RELEASE_BASE/$asset" -o "$tmp/$asset" \
    || error "--guard-engine=rust: download failed: $LOOM_GUARD_RELEASE_BASE/$asset"
  curl -fsSL "$LOOM_GUARD_RELEASE_BASE/SHA256SUMS" -o "$tmp/SHA256SUMS" \
    || error "--guard-engine=rust: download failed: $LOOM_GUARD_RELEASE_BASE/SHA256SUMS"
  # sha256sum format: "<hex>  <name>" (or "<hex> *<name>" in binary mode).
  # Compare digests ourselves rather than piping the asset's line into
  # `sha256sum -c`: macOS's BSD sha256sum exits 0 on empty input, so a missing
  # line would pass. Exactly one 64-hex match is required.
  expected="$(awk -v f="$asset" '$2 == f || $2 == "*" f { print tolower($1) }' "$tmp/SHA256SUMS")"
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] \
    || error "--guard-engine=rust: SHA256SUMS has no single entry for $asset"
  actual="$(guard_engine_sha256 "$tmp/$asset")" \
    || error "--guard-engine=rust: no sha256sum or shasum to verify $asset"
  [[ "$actual" == "$pinned" ]] \
    || error "--guard-engine=rust: checksum mismatch for $asset: got $actual, lib/guard-engine.sh pins $pinned"
  [[ "$actual" == "$expected" ]] \
    || error "--guard-engine=rust: checksum mismatch for $asset: got $actual, the release's SHA256SUMS says $expected"
  tar -xzf "$tmp/$asset" -C "$tmp" loom-guard 2>/dev/null && [[ -f "$tmp/loom-guard" ]] \
    || error "--guard-engine=rust: $asset holds no loom-guard binary"
  chmod 0755 "$tmp/loom-guard"
  GUARD_ENGINE_STAGED="$tmp/loom-guard"
  info "loom-guard $LOOM_GUARD_VERSION ($target) downloaded; matches the pinned digest and SHA256SUMS"
}

# guard_engine_place <target-root> — move the staged binary into place.
guard_engine_place() {
  local dest="$1/$GUARD_ENGINE_BIN_REL"
  mkdir -p "${dest%/*}"
  mv -f "$GUARD_ENGINE_STAGED" "$dest" || error "Could not install $GUARD_ENGINE_BIN_REL"
  rm -rf "${GUARD_ENGINE_STAGED%/*}"
  success "Installed $GUARD_ENGINE_BIN_REL (select it with guards.engine \"rust\" or \"shadow\", or REPO_GUARD_ENGINE)"
}
