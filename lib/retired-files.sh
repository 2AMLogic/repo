#!/usr/bin/env bash
# retired-files.sh — installed paths this tool once shipped under fixed names and
# no longer does. Shared by install.sh and scripts/repo/resync-installed.sh so a
# reinstall and a resync retire exactly the same set (repo#765, repo#890).
#
# WHY A LIST — AND WHY OWNERSHIP CHECKS MATTER. resync-installed.sh "never
# uninstalls": an installed file with no source counterpart is only reported as
# left alone. For a file THIS tool installed under a fixed name and later
# retired, removing it keeps dead commands from lingering on every consumer —
# but ONLY after proving the on-disk entry actually came from Repo Skills:
#   - Regular files: SHA-256 matches a historically shipped payload for that
#     path (none of the retired /repo:remote files ever contained template
#     placeholders, so rendered copies are byte-identical to shipped blobs).
#   - Development symlinks (--dev): absolute target matches
#     <source-root>/<historical-source-rel> (current or recorded source clone).
#   - Per-command Codex skill directories: SKILL.md carries CODEX_MANAGED_MARKER.
#   - Codex paths (.agents/*) are considered only when the Codex surface is
#     managed by this run.
#   - Entries pinned in resync-ignore (C10) and any ambiguous or locally
#     authored file/link are preserved.
#   - Nothing reached through a symlinked directory below the target is owned
#     (repo#1699). A digest says which bytes a file holds, not which checkout
#     holds it: such a path resolves outside this one.

# /repo:remote was removed in repo#765.
RETIRED_CODEX_REFERENCE=".agents/skills/repo/references/remote.md"
RETIRED_CODEX_SKILL_DIR=".agents/skills/repo-remote"
RETIRED_INSTALLED_FILES=(
  ".claude/commands/repo/remote.md"
  ".claude/skills/repo/scripts/repo-remote.sh"
  "$RETIRED_CODEX_REFERENCE"
)

# Per-command Codex skill directories. Removed only when Codex is managed and
# the directory is marker-managed (codex_skill_is_managed).
RETIRED_CODEX_SKILL_DIRS=(
  "$RETIRED_CODEX_SKILL_DIR"
)

retired_path_is_codex() {
  case "$1" in
    .agents/*) return 0 ;;
    *) return 1 ;;
  esac
}

# installed_path_symlinked_parent <target> <target-relative-path>
# True (0) when a directory between <target> and the path is a symlink, with
# the nearest one left in SYMLINKED_PARENT_REL (target-relative). The path's own
# final component is never tested: a link there is a --dev payload link, which
# each caller handles itself. The result is a variable and not output so that
# install.sh, which asks once per payload file, starts no process to ask.
SYMLINKED_PARENT_REL=""
installed_path_symlinked_parent() {
  local target="$1" rel="$2"
  SYMLINKED_PARENT_REL=""
  while [[ "$rel" == */* ]]; do
    rel="${rel%/*}"
    if [[ -L "$target/$rel" ]]; then
      # shellcheck disable=SC2034 # Read by install_file in install.sh.
      SYMLINKED_PARENT_REL="$rel"
      return 0
    fi
  done
  return 1
}

# Historical source-relative path for each retired file (for --dev symlink
# ownership checks).
retired_historical_source_rel() {
  case "$1" in
    .claude/commands/repo/remote.md|"$RETIRED_CODEX_REFERENCE")
      printf '%s\n' "commands/repo/remote.md"
      ;;
    .claude/skills/repo/scripts/repo-remote.sh)
      printf '%s\n' "scripts/repo/repo-remote.sh"
      ;;
    *)
      return 1
      ;;
  esac
}

# Portable SHA-256 digest of a file's bytes (Linux sha256sum, macOS shasum, or
# openssl fallback). Redirects stdin so filenames with unusual characters never
# alter tool output. Fails closed (returns 1) if no hash tool is available.
_retired_file_sha256() {
  local file="$1" out digest=""
  if command -v sha256sum >/dev/null 2>&1; then
    out="$(sha256sum <"$file" 2>/dev/null)" || return 1
    digest="${out%% *}"
  elif command -v shasum >/dev/null 2>&1; then
    out="$(shasum -a 256 <"$file" 2>/dev/null)" || return 1
    digest="${out%% *}"
  elif command -v openssl >/dev/null 2>&1; then
    out="$(openssl dgst -sha256 <"$file" 2>/dev/null)" || return 1
    digest="${out##* }"
  else
    return 1
  fi
  [[ "$digest" =~ ^[0-9a-fA-F]{64}$ ]] || return 1
  printf '%s\n' "$digest" | tr 'A-F' 'a-f'
}

# Known SHA-256 digests of every historical commands/repo/remote.md blob
# shipped by Repo Skills (used for .claude/commands/repo/remote.md and legacy
# pre-#676 .agents/skills/repo/references/remote.md).
_retired_remote_md_sha256_is_known() {
  case "$1" in
    00947079bd71c59a4fc2863606886a416ab04d51d3fd64c446c0b80c18e5a631|\
    0d8e4ca7d02bf7ab7602e53200b2ff48eff503874ef9a1c6cf0213027c5cfbfe|\
    112d68da53a416c96ab2b0a83217e4c30957d3cc6d0be4b78c75e7b967e57c95|\
    2063384456c0eef280a097903a00f5cec9af0c319cae5d276460986c4fd04f4a|\
    20d6e39061bb767a5fae9537632eb589a6d033e579857ef648727ea6b5368cae|\
    2296d49b6a7ad6905ddb6506b6e17b650db4073f2ceeb1568bb70b4fa25f6818|\
    2893068f33c08ade6ca96487ce5b910b92b257a64ca5ae046e6cc36fc0bb9fd7|\
    29f215ede472864f9ccc19305a3fbde4c18f8652f06337f36ff80f8050ca3845|\
    2d214312faa839bf645a24c8e4bee283fbab43639c5abd044c4cae6f8f2f478c|\
    34c4db4a0f97c0fbc8902c64a9bce37dff51c200b3b342281ff39a575c335f44|\
    35fc20ae386598031ed7a6f4e34f6bfb17834e2287bcc72ed7725e10b75747d9|\
    4092e119781891be1d645ba0d378950e99f389d70a44faf26cb7c38534c8038e|\
    4654feee6c99b6d1ae72105a1e2fa1f84e9dc191da5e940e6382c252b2864052|\
    4b47fd86713b854ed970e142aece305a40e1105cc25f4a6f74e00b2a707a767a|\
    551aec828041f18e8d2815eb87924c8955b139237bdfd4f33c452f51cfa87dd8|\
    55320178ca87380d1c4aac6de4283460292299c456cb4b08fe57c1706b1f67b1|\
    676ff69aaa1fae440c22829603c51717b918c2bf72fe317b1a43af46d3408cf6|\
    6add6754e153e780e5547c17ecc68892e2cf157318f13d566de9a00ec3f4e9c4|\
    6babbb3faadee830fb141668a360c1a16d6ac7d3f6f8b8a86f8b4816e7ce68c9|\
    6c4e1fda27da1f2d8fdf7fb399849fbde6731cd1b898522f3e25d720a5d6e0dc|\
    7048add9b3698a07b0ddc49f9b680c8fc7ad91beeb6f550ac0fd688f85eb4917|\
    7164cc3212a90bd63760084d5d1d34719021d0b2cb88679055c1170a4e359fc1|\
    7a151c0c3e210dd5a6cd30ac3bbe7f49f60c8e84fd9b5f72e35904c70f4819db|\
    7e7c46732f6c624c308416d4e72f9fd6844a7e804c00b615d1d8fb14a2950af0|\
    8041570c9f922625cb214868ca379c500ed2158f828a616b8e1eb9cc7b15cc3a|\
    8534810b4b34cc860d341ca74623e02e4f2d5d7823fe6b327d54fd1d3d989a02|\
    88782d5f81a01333b0c21711e80139f7d5bd4091c6c920975a816240cd0268e1|\
    965925ea535db0bdb97fe598193b74ce2d36c148e89846f9666c26c256335b4d|\
    a26e99f075f31f014870e9b775e68ba295e6620b276d076311eef22afda38cd5|\
    af9f77cf98d77799ef2e94c307fb67bd3e392c2fc5cdf34e3f8d4cb8f900933a|\
    ba9f3ebeced2b7397c68363cd1e77ead91dab5576a6717da65b227209dbaffa9|\
    bf26e26ea8bc93c3a9a48d1f8c496c64d2fcfe7d0170b6343300ec15ef9dfa78|\
    c18797376d11f7f8a5bd396703e7b8b300bed98a09c6f5f23c597986a8aa0ee8|\
    c944b74656e75f490ca5384c91259aeea64833063b0d667967acbd2ac315a7f6|\
    ca54ae66d4b2a3f841bf5aad653ae8468338de00d3c268f59eca8457b458c0d7|\
    cd552fe240e3e9f736c5d403fc5872707842e8bdf167b0e67e96b090d1e6f907|\
    d10b6ca9f42c3d06d5e372f951beda7a6f97697f37e7e502bda3469e4a38146e|\
    d75aae07a88158fff8ebea69cb09163577bbe3c23f52c30a96fd2e62ef8277e4|\
    ea0d50c7040241d9766cec24fd5a8304252798c13a8975efd2d5f4e8e433862c|\
    f1e649f6a4b1619940dd2e47990893b554cd1af3379ccb0cffe11b919cd9b2bf)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

# Known SHA-256 digests of every historical scripts/repo/repo-remote.sh blob
# shipped by Repo Skills.
_retired_repo_remote_sh_sha256_is_known() {
  case "$1" in
    051c25defad4e1f6c3d3f3a1c1e6dab4dd784df5475a7bb3512d2f902e530aa7|\
    0ccdcf95abcc5a3272e1be5802c0e505296144ff3816e49c766a7b85993c3f87|\
    0d35e2fd9994f75c0652a7cabc3c5ad91cee83e94025361e210e6db55e659df7|\
    1f9d691e446531351cc6c196ee08b391d908522cbbe77dc60dd36d296bce911c|\
    211fbcff94da39c455741dad47d8735573d283a1158d57cba82452b49d22f09f|\
    32004a9b8a849afcf7b76ab0a3a109e0af81177de1ea011e9d38cf023cc6d486|\
    38234292400862a6a1c1a2f85f0d8ed7bae5c2e3b83f4e000d5d4b85faefd86c|\
    41ce01f2f19001b5e7ed6fdb643287e77a2bdc45f89472eca4ff8a28a634da3f|\
    4607b02d49b6d19005de754523807b3bede59eec2cf76b1c0b1b7afd55c12a32|\
    4b7836dc504f5e03a280bcb3c761d674a6ef22b52a3e1e7809a192cfa222b041|\
    4cdc31b22145c91a72300d88f11b3ed37471346914b7c5cec918b2289109bfce|\
    4d8af60fa8772c16275b3bcf28787ce97c3d5d4be764fcb34f618a9cd2e48bba|\
    57382bdc50e25ba28f38c4fc269503b7978121a2654e87b2f0d2f1c99809d503|\
    5b313f44f0e8a0ef889af978bb8373a06f5abf8984bcb6141cb8dc924e646894|\
    5b9ce4dba8eac9653e1f5e9c577f4899a45f2d511f87f2a479c87fea92c7f122|\
    60bcb0a2ccd8adf91da885a699cf38e660ac46b62b5f8141a5dd8bed0443f0d6|\
    61f66f05594d3dfe981ebc178857e1153f1efd0413bf3ce453bbe5540991b73f|\
    65ddaeb909af2437a9d7cac48dd87b8a9481fad06ed6766e475ed2269432757e|\
    6626f111b2c2e7b48009b546f0e00f82ed0d0a1e72c163086f679109926f5230|\
    6b84adecf866a9e1df1e0e19092d421e1bd2c4e8b3331c8f46321a973774ff6a|\
    6f5197a07193090a68aae98d046b4c88d84ffe34cb2716bb251a1efb380241bb|\
    73573b63a308764353af2549cd6c9d5a1f35e7edb0691a591b972a5a0f2b7aaf|\
    754c5406625d04921ead51eeb7505e027625e6cf6e4dc21521151d9a1de6fb3c|\
    7de2751f8beb3e3b7fb306d89fb6f79b72ad3b063dfd789c76ac641ac0d969aa|\
    88268d7999edf317aefcab97db1ddf6cb2cd58ffe4e807fd07beb7fee8f3fb49|\
    8c4285d4c1b59cf3331886373a44211434c9b811e4bc850c10c7dd05c40b487f|\
    8f6eb26be42ded43e1a6c965081e1bb498aa51c40fb671cc962c1e3d68cccee1|\
    921bebfe36f55dec9a765541d5e24a252fca4354b4c7bfe6553e9193bcd16162|\
    9ade71a4ec805c95dd926a7ac8400e079f8c5dd5f60d1d2eb92bc1d09fb6b6d8|\
    a2f458297c5c16faf24fec1462892a68f5706e755e7bf7edee40acee49580c8a|\
    ba5e2f91a2d1d4372edf31f21492ffbdc696406b04a9d6cd931867d0232e4dc8|\
    c6f7f0bb4b05afe44218328562b32b905e7f581f269e6e41d4187d5d2026ca92|\
    ce9d53a820caaa52aaf42932d78392d3a7c4576377d0a254d2fc6207c5cb76c8|\
    cedb4fca2ba0aa5f58929016ead2ccc24c904db05f242afcd93f62536c919fdd|\
    cfd67d25e194bc36b9f9ecf5c6f8e2012881a1ceebcfc66e4d7bb3f6d33558f4|\
    d32ad634f51720aa7cafd770f49b80870660a8427290a9349da1ed05a1036534|\
    d4fb059177bfae86544b653df13180611dfbe85d7b5222f050d94658d1c03bf6|\
    d5bcb325468dbd53afb31bd83710570be05f20d8874d478a34baa4c5f08b0b13|\
    da8acaa811edde7cd4a5bf501d0e2108e8ed7ce776776969f4190e91de1d19be|\
    e5e78c9fedde1ccd0d7a42196882a3206a71372066a4a09ac88580e1af5609dd|\
    e6e33f4ef698892f41ec53b2b56c919237849c6dc2e985e8c84c48063fd21494|\
    f35ce9607ab3114d8774202a6b898e734e4145d5bcd8307586fdd80d9efcdb07|\
    f9a602132c078821dbd5ec5e248ad4749d93897a5e837ab9a91bb004c906695c|\
    fc2914049ec1ea5cc585fc60c0c8edce9d7026ecb19eb649c3fb531344d8b40b)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

_retired_recorded_source() {
  local target="$1" f src=""
  for f in "$target/.claude/skills/repo/.install-local.json" \
           "$target/.claude/skills/repo/install-metadata.json"; do
    [[ -f "$f" ]] || continue
    if command -v jq >/dev/null 2>&1; then
      src="$(jq -r 'if (.source? | type) == "string" then .source else empty end' "$f" 2>/dev/null || true)"
    else
      src="$(sed -n 's/.*"source"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$f" | head -n1)"
    fi
    if [[ -n "$src" ]]; then
      printf '%s\n' "$src"
      return 0
    fi
  done
  return 1
}

_retired_root_matches() {
  local link_root="$1" expected_root="$2" link_phys="" expected_phys=""
  [[ -n "$link_root" && -n "$expected_root" ]] || return 1
  expected_root="${expected_root%/}"
  [[ "$link_root" == "$expected_root" ]] && return 0
  if [[ -d "$link_root" && -d "$expected_root" ]]; then
    link_phys="$(cd -P -- "$link_root" 2>/dev/null && pwd -P)" || link_phys=""
    expected_phys="$(cd -P -- "$expected_root" 2>/dev/null && pwd -P)" || expected_phys=""
    [[ -n "$link_phys" && "$link_phys" == "$expected_phys" ]] && return 0
  fi
  return 1
}

_retired_symlink_is_owned() {
  local target="$1" rel="$2" source_root="${3:-}" path src_rel link_target link_root recorded_src
  path="$target/$rel"
  [[ -L "$path" ]] || return 1
  src_rel="$(retired_historical_source_rel "$rel")" || return 1
  link_target="$(readlink "$path" 2>/dev/null)" || return 1
  # install.sh --dev writes absolute links directly to "$SOURCE_ROOT/<src_rel>"
  # with no traversal segments. Relative or non-matching links are preserved.
  [[ "$link_target" == /* ]] || return 1
  case "$link_target" in
    */../*|*/..) return 1 ;;
  esac
  [[ "$link_target" == *"/$src_rel" ]] || return 1
  link_root="${link_target%"/$src_rel"}"
  [[ -n "$link_root" ]] || return 1
  if [[ -n "$source_root" ]] && _retired_root_matches "$link_root" "$source_root"; then
    return 0
  fi
  recorded_src="$(_retired_recorded_source "$target" || true)"
  if [[ -n "$recorded_src" ]] && _retired_root_matches "$link_root" "$recorded_src"; then
    return 0
  fi
  return 1
}

# retired_file_is_owned <target> <rel> [source-root]
# True (0) only when <target>/<rel> is proven to be a Repo Skills-installed
# payload or --dev symlink for <rel>. Fails closed on locally authored files,
# modified copies, directories, special files, ambiguous symlinks, and any entry
# below a symlinked directory.
retired_file_is_owned() {
  local target="$1" rel="$2" source_root="${3:-${SOURCE_ROOT:-}}" path digest
  installed_path_symlinked_parent "$target" "$rel" && return 1
  path="$target/$rel"
  if [[ -L "$path" ]]; then
    _retired_symlink_is_owned "$target" "$rel" "$source_root"
    return $?
  fi
  [[ -f "$path" ]] || return 1
  digest="$(_retired_file_sha256 "$path")" || return 1
  case "$rel" in
    .claude/commands/repo/remote.md|"$RETIRED_CODEX_REFERENCE")
      _retired_remote_md_sha256_is_known "$digest"
      ;;
    .claude/skills/repo/scripts/repo-remote.sh)
      _retired_repo_remote_sh_sha256_is_known "$digest"
      ;;
    *)
      return 1
      ;;
  esac
}

# retired_codex_reference_should_keep <target> [source-root]
# True (0) when RETIRED_CODEX_REFERENCE exists on disk and must be preserved
# across codex_migrate_references() — either because it is pinned or because
# it is not proven to be a Repo Skills-installed copy.
retired_codex_reference_should_keep() {
  local target="$1" source_root="${2:-${SOURCE_ROOT:-}}"
  [[ -e "$target/$RETIRED_CODEX_REFERENCE" || -L "$target/$RETIRED_CODEX_REFERENCE" ]] || return 1
  if resync_ignore_is_pinned "$RETIRED_CODEX_REFERENCE"; then
    return 0
  fi
  ! retired_file_is_owned "$target" "$RETIRED_CODEX_REFERENCE" "$source_root"
}

report_pending_retirement() {
  local backup="$1" rel="$2" recorded legacy
  if [[ -e "$backup" || -L "$backup" ]]; then
    if [[ -d "$backup" && ! -L "$backup" && -O "$backup" &&
          -f "$backup/target" && ! -L "$backup/target" ]] &&
       IFS= read -r recorded <"$backup/target" && [[ "$recorded" == "$rel" ]]; then
      printf 'Pending retirement for %s. Inspect the recovery state at %s before retrying.\n' "$rel" "$backup" >&2
    else
      printf 'Cannot verify retirement recovery for %s at %s. Inspect it before retrying.\n' "$rel" "$backup" >&2
    fi
    return 0
  fi

  # Older staging directories used six random characters and saved no target.
  # Report an owned marker backup, but never infer what directory it authorizes.
  for legacy in "${backup%/*}"/.repo-skills-retirement.??????; do
    [[ -d "$legacy" && ! -L "$legacy" ]] || continue
    [[ -L "$legacy/SKILL.md" ]] || codex_skill_is_managed "$legacy/SKILL.md" || continue
    printf 'Unbound retirement recovery at %s. Inspect it before retrying.\n' "$legacy" >&2
    return 0
  done
  return 1
}

clear_retirement_backup() {
  local backup="$1"
  [[ -d "$backup" && ! -L "$backup" ]] &&
    rm -f -- "$backup/SKILL.md" "$backup/target" && rmdir -- "$backup"
}

# Keep the ownership marker through child cleanup and restore it if the final
# directory removal fails. Development symlinks are removed as links.
retire_managed_skill_dir() (
  local dir="$1" rel="$2" marker_backup="$3" entry
  if [[ -L "$dir" ]]; then
    rm -f -- "$dir"
    return
  fi
  cd -P -- "$dir" || return 1
  [[ . -ef "$dir" && ! -L "$dir" ]] && codex_skill_is_managed ./SKILL.md || return 1

  # Reserve the exact target's private staging path before changing the skill.
  # A retry can identify an unfinished operation without assuming a replacement
  # directory belongs to the tool.
  mkdir -m 700 -- "$marker_backup" || return 1
  if ! printf '%s\n' "$rel" >"$marker_backup/target"; then
    clear_retirement_backup "$marker_backup"
    return 1
  fi

  shopt -s dotglob nullglob
  for entry in ./*; do
    [[ "$entry" == ./SKILL.md ]] && continue
    if ! rm -rf -- "$entry"; then
      clear_retirement_backup "$marker_backup"
      return 1
    fi
  done

  if ! mv -- ./SKILL.md "$marker_backup/"; then
    if [[ ! -e "$marker_backup/SKILL.md" && ! -L "$marker_backup/SKILL.md" ]]; then
      clear_retirement_backup "$marker_backup"
    fi
    return 1
  fi

  if [[ . -ef "$dir" && ! -L "$dir" ]] && rmdir -- "$dir"; then
    clear_retirement_backup "$marker_backup"
    return
  fi

  # The working directory pins the original directory even if its old name
  # now resolves elsewhere. Never put the ownership marker in a replacement.
  if [[ . -ef "$dir" && ! -L "$dir" ]] &&
     mv -n -- "$marker_backup/SKILL.md" ./ && [[ . -ef "$dir" && ! -L "$dir" ]] &&
     [[ ! -e "$marker_backup/SKILL.md" && ! -L "$marker_backup/SKILL.md" ]]; then
    clear_retirement_backup "$marker_backup"
  else
    printf 'Could not restore the retirement marker for %s at its expected path. Inspect %s.\n' "$dir" "$marker_backup" >&2
  fi
  return 1
)

# retire_owned_installed_files <target> <dry-run:true|false> [codex-managed:true|false] [source-root]
# Prints one "<verb>\t<target-relative-path>" line per entry acted on, where verb
# is "would drop", "removed", or "failed". Returns 1 if any removal failed.
# Silent when nothing is present or owned. `rm -f` on a verified dev symlink
# removes just the link.
#
# When <codex-managed> is omitted (e.g. an older installed resync-installed.sh
# sourcing this file), infer it from whether the umbrella Codex skill carries
# our managed marker.
retire_owned_installed_files() {
  local target="$1" dry="$2" codex_managed="${3:-}" source_root="${4:-${SOURCE_ROOT:-}}"
  local rel dir backup failed=0
  if [[ -z "$codex_managed" ]]; then
    if codex_skill_is_managed "$target/${CODEX_SKILL_REL:-.agents/skills/repo}/SKILL.md"; then
      codex_managed=true
    else
      codex_managed=false
    fi
  fi
  for rel in "${RETIRED_INSTALLED_FILES[@]}"; do
    if retired_path_is_codex "$rel" && [[ "$codex_managed" != true ]]; then
      continue
    fi
    [[ -e "$target/$rel" || -L "$target/$rel" ]] || continue
    resync_ignore_is_pinned "$rel" && continue
    retired_file_is_owned "$target" "$rel" "$source_root" || continue
    if [[ "$dry" == true ]]; then
      printf 'would drop\t%s\n' "$rel"
    elif rm -f -- "$target/$rel"; then
      printf 'removed\t%s\n' "$rel"
    else
      printf 'failed\t%s\n' "$rel"
      failed=1
    fi
  done
  if [[ "$codex_managed" == true ]]; then
    for rel in "${RETIRED_CODEX_SKILL_DIRS[@]}"; do
      dir="$target/$rel"
      backup="${dir%/*}/.repo-skills-retirement.${dir##*/}"
      if report_pending_retirement "$backup" "$rel"; then
        printf 'failed\t%s/\n' "$rel"
        failed=1
        continue
      fi
      [[ -d "$dir" ]] || continue
      codex_skill_is_managed "$dir/SKILL.md" --include-pinned || continue
      resync_ignore_is_pinned "$rel/SKILL.md" && continue
      if [[ "$dry" == true ]]; then
        printf 'would drop\t%s/\n' "$rel"
      elif retire_managed_skill_dir "$dir" "$rel" "$backup"; then
        printf 'removed\t%s/\n' "$rel"
      else
        printf 'failed\t%s/\n' "$rel"
        failed=1
      fi
    done
  fi
  return "$failed"
}

# Older installed updaters call the original entry point with two arguments.
retire_installed_files() { retire_owned_installed_files "$@"; }
