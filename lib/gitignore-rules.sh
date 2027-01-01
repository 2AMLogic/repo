#!/usr/bin/env bash
# The .gitignore rules install.sh adds to a consumer repo, and their removal on
# uninstall (repo#1438).
#
# WHY THIS FILE EXISTS: uninstall.sh removed the tool's entries from the other
# two merged files (.claude/settings.json, CLAUDE.md) and had no .gitignore
# handling at all. A copy install left rules that match nothing; a --dev install
# left `.claude/` ignored, which goes on hiding the consumer's OWN files under
# that directory from `git status` with nothing to say so.
#
# What marks a rule as the installer's: install.sh writes each one as a two-line
# block, a `# Repo Skills …` comment and then the rule. When the file already
# has content, the installer appends a newline before the comment. This can
# terminate the consumer's last line or form a blank separator. It skips rules
# the consumer already has. A rule is removed here only when
# the installer's own comment sits on the line directly above it. The same rule
# with no comment, or under any other comment, is the consumer's and stays.
#
# Sourced by uninstall.sh. bash 3.2 compatible: indexed arrays only, and no
# "${array[@]}" expansion of an array that may be empty (unbound under set -u).

# One entry per rule the installer has ever written: the comment line, a tab,
# the rule line. Append here whenever install.sh gains a .gitignore write
# (hooks/repo/tests/test-uninstall-gitignore-rules.sh fails when a comment
# install.sh writes is missing here), and keep an entry whose wording install.sh
# later changes, so an older install still uninstalls cleanly.
GITIGNORE_RULES_TABLE=(
  $'# Repo Skills machine-local install metadata (absolute source path + timestamp)\t.claude/skills/repo/.install-local.json'
  $'# Repo Skills Codex-side machine-local install metadata (never committed)\t.agents/skills/repo/.install-local.json'
  $'# Repo Skills loom-guard binary (--guard-engine=rust; downloaded, never committed)\t.claude/skills/repo/bin/'
  $'# Repo Skills dev-mode symlinks (machine-local, do not commit)\t.claude/'
  $'# Repo Skills dev-mode Codex surface (machine-local, do not commit)\t.agents/skills/repo/'
  $'# Repo Skills dev-mode per-command Codex skills (machine-local, do not commit)\t.agents/skills/repo-*/'
)

# Results of the last scan. GITIGNORE_RULES_FOUND holds the installer's rules in
# file order, GITIGNORE_RULES_FOUND_COUNT how many; read entries by index.
GITIGNORE_RULES_FOUND=()
GITIGNORE_RULES_FOUND_COUNT=0
GITIGNORE_RULES_ERROR=""

_GITIGNORE_RULES_CONTENTS=""
_GITIGNORE_RULES_LINES=()
_GITIGNORE_RULES_DROP=()
_GITIGNORE_RULES_LINE_COUNT=0
_GITIGNORE_RULES_BOM=""
_GITIGNORE_RULES_FINAL_NEWLINE=$'\n'

# _gitignore_rules_scan <file> — read <file> and mark the installer's blocks.
# A trailing CR is ignored when comparing and kept when writing, so a file
# checked out with CRLF endings is recognised and its other lines keep theirs.
_gitignore_rules_scan() {
  local file="$1" line="" bare next entry matched i n=0
  local LC_ALL=C bom=$'\357\273\277'

  GITIGNORE_RULES_ERROR=""
  GITIGNORE_RULES_FOUND=()
  GITIGNORE_RULES_FOUND_COUNT=0
  _GITIGNORE_RULES_CONTENTS=""
  _GITIGNORE_RULES_LINES=()
  _GITIGNORE_RULES_DROP=()
  _GITIGNORE_RULES_LINE_COUNT=0
  _GITIGNORE_RULES_BOM=""
  _GITIGNORE_RULES_FINAL_NEWLINE=$'\n'

  if [[ ! -f "$file" || ! -r "$file" ]]; then
    GITIGNORE_RULES_ERROR="could not read $file"
    return 1
  fi
  # Bash variables cannot hold a NUL. With NUL as the delimiter, read succeeds
  # on the first one. Only parse the snapshot when read reached EOF instead.
  if IFS= read -r -d '' _GITIGNORE_RULES_CONTENTS <"$file"; then
    GITIGNORE_RULES_ERROR=".gitignore contains NUL bytes"
    return 1
  elif [[ $? -ne 1 ]]; then
    GITIGNORE_RULES_ERROR="could not read $file"
    return 1
  fi

  while IFS= read -r line; do
    _GITIGNORE_RULES_LINES[n]="$line"
    n=$((n + 1))
  done < <(printf '%s' "$_GITIGNORE_RULES_CONTENTS")
  # `read` fails on a last line with no trailing newline but still fills $line.
  if [[ -n "$line" ]]; then
    _GITIGNORE_RULES_LINES[n]="$line"
    n=$((n + 1))
    _GITIGNORE_RULES_FINAL_NEWLINE=""
  fi
  _GITIGNORE_RULES_LINE_COUNT=$n

  # The BOM belongs to the file even when the first comment is removed.
  if [[ $n -gt 0 && "${_GITIGNORE_RULES_LINES[0]}" == "$bom"* ]]; then
    _GITIGNORE_RULES_BOM="$bom"
    _GITIGNORE_RULES_LINES[0]="${_GITIGNORE_RULES_LINES[0]#"$bom"}"
  fi

  i=0
  while [[ $i -lt $((n - 1)) ]]; do
    bare="${_GITIGNORE_RULES_LINES[i]%$'\r'}"
    next="${_GITIGNORE_RULES_LINES[i+1]%$'\r'}"
    matched=false
    for entry in "${GITIGNORE_RULES_TABLE[@]}"; do
      if [[ "$bare" == "${entry%%$'\t'*}" && "$next" == "${entry#*$'\t'}" ]]; then
        matched=true
        break
      fi
    done
    if [[ "$matched" != true ]]; then
      i=$((i + 1))
      continue
    fi
    _GITIGNORE_RULES_DROP[i]=1
    _GITIGNORE_RULES_DROP[i+1]=1
    # The one blank line the installer put above its block.
    if [[ $i -gt 0 && -z "${_GITIGNORE_RULES_LINES[i-1]%$'\r'}" ]]; then
      _GITIGNORE_RULES_DROP[i-1]=1
    fi
    GITIGNORE_RULES_FOUND[GITIGNORE_RULES_FOUND_COUNT]="$next"
    GITIGNORE_RULES_FOUND_COUNT=$((GITIGNORE_RULES_FOUND_COUNT + 1))
    i=$((i + 2))
  done
  return 0
}

# _gitignore_rules_emit — the scanned file without the marked lines, byte for
# byte: every kept line keeps its own ending, including a last line that had no
# trailing newline.
_gitignore_rules_emit() {
  local i=0 last=$((_GITIGNORE_RULES_LINE_COUNT - 1))
  printf '%s' "$_GITIGNORE_RULES_BOM" || return 1
  while [[ $i -le $last ]]; do
    if [[ -z "${_GITIGNORE_RULES_DROP[i]:-}" ]]; then
      if [[ $i -eq $last ]]; then
        printf '%s%s' "${_GITIGNORE_RULES_LINES[i]}" "$_GITIGNORE_RULES_FINAL_NEWLINE" || return 1
      else
        printf '%s\n' "${_GITIGNORE_RULES_LINES[i]}" || return 1
      fi
    fi
    i=$((i + 1))
  done
  return 0
}

# gitignore_rules_installed <gitignore> — print each rule in <gitignore> that
# install.sh wrote, one per line in file order. Prints nothing when there is
# none or the file is absent. Warns on stderr if the file cannot be scanned.
# Reads only; always returns 0.
gitignore_rules_installed() {
  local i=0
  [[ -f "$1" ]] || return 0
  if ! _gitignore_rules_scan "$1"; then
    printf 'Warning: leaving %s untouched (%s).\n' "$1" "$GITIGNORE_RULES_ERROR" >&2
    return 0
  fi
  while [[ $i -lt $GITIGNORE_RULES_FOUND_COUNT ]]; do
    printf '%s\n' "${GITIGNORE_RULES_FOUND[i]}"
    i=$((i + 1))
  done
  return 0
}

# gitignore_rules_remove <gitignore> — remove every block install.sh wrote.
#
# Returns 0 when the file is as it should be: rewritten, with the removed rules
# in GITIGNORE_RULES_FOUND, or left untouched because it holds none
# (GITIGNORE_RULES_FOUND_COUNT is 0). Returns 1 with GITIGNORE_RULES_ERROR set
# when a rewrite was due and could not be made; the file is then unchanged.
#
# A file the removal leaves empty stays in place as an empty file.
gitignore_rules_remove() {
  local file="$1" link hops=0 tmp

  GITIGNORE_RULES_ERROR=""
  GITIGNORE_RULES_FOUND=()
  GITIGNORE_RULES_FOUND_COUNT=0

  # Rewrite THROUGH a symlinked .gitignore: the `mv` into place below would
  # otherwise replace the link with a regular file. Same handling, and the same
  # refusal of a dangling or looping chain, as lib/claude-md-block.sh.
  # Keep the parent path intact even when it ends in a newline (repo#1676).
  [[ "$file" == */* ]] || file="./$file"
  while [[ -L "$file" ]]; do
    # GNU and macOS readlink differ when the destination ends in a newline.
    # Use -n for the exact path and a dot to protect it from $(...) (repo#1676).
    if ! link="$(readlink -n "$file" && printf '.')"; then
      GITIGNORE_RULES_ERROR="could not read the symlink $file"
      return 1
    fi
    link="${link%.}"
    case "$link" in
      /*) file="$link" ;;
      *)  file="${file%/*}/$link" ;;
    esac
    hops=$((hops + 1))
    if [[ $hops -gt 8 ]]; then
      GITIGNORE_RULES_ERROR="symlink chain too deep (or looping) resolving .gitignore"
      return 1
    fi
  done

  [[ -f "$file" ]] || return 0
  _gitignore_rules_scan "$file" || return 1
  [[ $GITIGNORE_RULES_FOUND_COUNT -gt 0 ]] || return 0

  # A temporary file next to the target makes the `mv` a same-directory (atomic)
  # rename, and `cp -p` seeds it with the target's mode: a bare mktemp file is
  # 0600 and would leave .gitignore readable by its owner only.
  if ! tmp="$(mktemp "$file.XXXXXX")"; then
    GITIGNORE_RULES_ERROR="could not create a temporary file next to $file"
    return 1
  fi
  if ! cp -p "$file" "$tmp"; then
    rm -f "$tmp"
    GITIGNORE_RULES_ERROR="could not prepare the temporary file $tmp"
    return 1
  fi
  if ! _gitignore_rules_emit >"$tmp"; then
    rm -f "$tmp"
    GITIGNORE_RULES_ERROR="could not write the rewritten .gitignore"
    return 1
  fi
  # An editor may have saved new rules while we prepared the replacement.
  # Compare the live bytes to the exact input of the scan just before renaming.
  if [[ ! -f "$file" || -L "$file" || ! "$1" -ef "$file" ]] ||
     ! cmp -s "$file" <(printf '%s' "$_GITIGNORE_RULES_CONTENTS"); then
    rm -f "$tmp"
    GITIGNORE_RULES_ERROR=".gitignore changed during uninstall or could not be verified"
    return 1
  fi
  if ! mv "$tmp" "$file"; then
    rm -f "$tmp"
    GITIGNORE_RULES_ERROR="could not move the rewritten file into place"
    return 1
  fi
  return 0
}
