#!/usr/bin/env bash
# Marker-bounded CLAUDE.md surgery, shared by install.sh and uninstall.sh.
#
# This file is *sourced*, never executed. Every rewrite of the REPO-SKILLS block
# in a consumer repo's CLAUDE.md must go through claude_md_block_rewrite() here.
#
# Why this exists (repo#38): both installers used to bound the block with awk
# whole-line equality —
#
#     $0 == begin { skip = 1; ... }
#     $0 == end   { skip = 0; next }
#     !skip       { print }
#
# — which silently destroys data when another tool's block is appended with no
# intervening newline. The physical line
#
#     <!-- END REPO-SKILLS --><!-- BEGIN LOOM ORCHESTRATION -->
#
# never compares equal to the end marker, so `skip` never clears and every byte
# from there to EOF is dropped. That deleted Loom's entire orchestration block
# in a consumer repo during a routine upgrade, printed "✓ Updated", and exited 0.
#
# The replacement below is anchored to the marker *strings*, so text sharing a
# physical line with a marker is preserved byte-for-byte, and it refuses to
# touch the file at all when the marker layout cannot be resolved unambiguously
# (rather than guessing — consuming another tool's content is destructive and
# must never happen silently).
#
# Contract:
#   claude_md_block_validate <file> <begin> <end>
#       0 -> the marker boundaries resolve unambiguously; the file's exact
#            bytes are left in _CLAUDE_MD_SLURPED
#       1 -> CLAUDE_MD_BLOCK_ERROR holds a human-readable reason; do not rewrite
#
#   claude_md_block_rewrite <file> <begin> <end> [block-file]
#       Validates, snapshots <file> (path left in CLAUDE_MD_BLOCK_BACKUP), then
#       replaces the marker span (markers inclusive) with <block-file>'s
#       contents — or removes the span entirely when <block-file> is omitted.
#       On failure returns 1 with CLAUDE_MD_BLOCK_ERROR set, having left <file>
#       byte-for-byte untouched. Callers decide how to report and whether to
#       abort (install.sh errors out; uninstall.sh warns and skips).
#
# The file is read exactly once, by claude_md_block_validate, and the rewrite
# slices that same text. A file Bash cannot hold intact — one with a NUL byte
# — is refused rather than written back a byte short, and so is a file that
# could not be read in full (repo#1698). Because the text written back comes
# from that one read, the file is compared with it again just before the
# rename: a save made in between is refused, never overwritten.

# Set by the functions below; read by callers after a non-zero return. (These
# are the file's public output channel, so shellcheck's unused-variable warning
# does not apply — this file is only ever sourced.)
# shellcheck disable=SC2034
CLAUDE_MD_BLOCK_ERROR=""
CLAUDE_MD_BLOCK_BACKUP=""

# The Repo Skills link as a pre-owner-move install.sh/resync wrote it, and as it
# reads now (#859). The legacy form is assembled from parts so the shipped-file
# stale-owner scan (test-no-stale-owner-slug.sh) does not flag this helper.
_CLAUDE_MD_LEGACY_OWNER="rjwalters"
_CLAUDE_MD_LEGACY_LINK="[Repo Skills](https://github.com/${_CLAUDE_MD_LEGACY_OWNER}/repo)"
_CLAUDE_MD_CURRENT_LINK="[Repo Skills](https://github.com/2AMLogic/repo)"

# Count non-overlapping occurrences of a fixed substring in text already read,
# so the count, the order check and the rewrite all see the same bytes. Markers
# cannot span lines, so counting across the whole text is exact — and unlike
# `grep -c` this counts occurrences rather than matching lines, which matters
# precisely in the adjacency case where two markers share one line.
#
# Call it inside `$(...)`: it sets LC_ALL=C so the lengths are bytes (a UTF-8
# locale makes bash's substitution scan much slower) and clears nocasematch,
# which pattern substitution honors but the `%%`/`#` slicing does not — a
# differently cased marker would be counted here and then not found there. The
# subshell keeps both settings off the caller.
_claude_md_count() {  # <text> <needle> -> count on stdout
  local LC_ALL=C text="$1" needle="$2" rest
  shopt -u nocasematch
  if [[ -z "$needle" ]]; then printf '0'; return 0; fi
  rest="${text//"$needle"/}"
  printf '%s' "$(( (${#text} - ${#rest}) / ${#needle} ))"
}

# Read a whole file into the global _CLAUDE_MD_SLURPED, trailing newlines
# included. A Bash variable cannot hold a NUL, so NUL is the delimiter: a read
# that stops there found one, and the file is refused instead of losing the
# byte. Only a read that reached EOF (status 1) holds the whole file, and cmp
# confirms those bytes — a read cut short would otherwise look exactly like a
# shorter file — as lib/gitignore-rules.sh does. Command substitution is no
# substitute: it drops NUL bytes, and a sentinel appended after a failed read
# masks the failure (repo#1698).
_CLAUDE_MD_SLURPED=""
_claude_md_slurp() {  # <file> -> sets _CLAUDE_MD_SLURPED; 1 = CLAUDE_MD_BLOCK_ERROR set
  local rc=0
  _CLAUDE_MD_SLURPED=""
  # LC_ALL=C reads bytes: in a UTF-8 locale bash 5.2 can drop a \x01 that follows
  # an incomplete sequence, and cmp would then refuse a file that is intact.
  IFS= LC_ALL=C read -r -d '' _CLAUDE_MD_SLURPED <"$1" || rc=$?
  if [[ $rc -eq 0 ]]; then
    CLAUDE_MD_BLOCK_ERROR="$1 contains a NUL byte, which a rewrite cannot preserve; remove it by hand and re-run"
    return 1
  fi
  if [[ $rc -ne 1 ]] || ! cmp -s "$1" <(printf '%s' "$_CLAUDE_MD_SLURPED"); then
    CLAUDE_MD_BLOCK_ERROR="could not read $1 in full"
    return 1
  fi
  return 0
}

claude_md_block_validate() {  # <file> <begin> <end>
  local file="$1" begin="$2" end="$3" n_begin n_end n_early content prefix
  CLAUDE_MD_BLOCK_ERROR=""

  if [[ ! -f "$file" ]]; then
    CLAUDE_MD_BLOCK_ERROR="$file does not exist"
    return 1
  fi

  # The one read of the file. claude_md_block_rewrite slices
  # _CLAUDE_MD_SLURPED rather than reading again: a second read that failed
  # used to pass for an empty file, and the rewrite then wrote back only the
  # replacement block, dropping the consumer's notes on both sides of it.
  _claude_md_slurp "$file" || return 1
  content="$_CLAUDE_MD_SLURPED"

  # A count whose subshell failed prints nothing, and a numeric test reads
  # nothing as zero, which is the answer the order check wants: reversed markers
  # then passed, and the overlapping slices wrote the text between them twice.
  # So every count must succeed, and is compared as a string.
  prefix="${content%%"$begin"*}"
  if ! n_begin="$(_claude_md_count "$content" "$begin")" ||
     ! n_end="$(_claude_md_count "$content" "$end")" ||
     ! n_early="$(_claude_md_count "$prefix" "$end")"; then
    CLAUDE_MD_BLOCK_ERROR="could not count the markers in $file"
    return 1
  fi

  if [[ "$n_begin" != 1 ]]; then
    CLAUDE_MD_BLOCK_ERROR="found $n_begin occurrences of '$begin' (expected exactly 1)"
    return 1
  fi
  if [[ "$n_end" != 1 ]]; then
    CLAUDE_MD_BLOCK_ERROR="found $n_end occurrences of '$end' (expected exactly 1)"
    return 1
  fi
  if [[ "$n_early" != 0 ]]; then
    CLAUDE_MD_BLOCK_ERROR="'$end' appears before '$begin' (markers are out of order)"
    return 1
  fi

  return 0
}

claude_md_block_rewrite() {  # <file> <begin> <end> [block-file]
  local file="$1" begin="$2" end="$3" block="${4:-}"
  local original content prefix suffix rest_of_line body backup tmp

  CLAUDE_MD_BLOCK_BACKUP=""
  # A symlinked CLAUDE.md (commonly CLAUDE.md -> AGENTS.md) is rewritten
  # THROUGH the link. The `mv` into place below would otherwise replace the
  # link with a regular file, forking the instructions into two copies that
  # drift apart (2AMLogic/2am#4508). Follow the chain to the real file, and
  # refuse a dangling or looping one rather than guess.
  local link hops=0
  while [[ -L "$file" ]]; do
    if ! link="$(readlink "$file")"; then
      CLAUDE_MD_BLOCK_ERROR="could not read the symlink $file"
      return 1
    fi
    case "$link" in
      /*) file="$link" ;;
      *)  file="$(dirname "$file")/$link" ;;
    esac
    hops=$((hops + 1))
    if [[ $hops -gt 8 ]]; then
      CLAUDE_MD_BLOCK_ERROR="symlink chain too deep (or looping) resolving CLAUDE.md"
      return 1
    fi
  done
  claude_md_block_validate "$file" "$begin" "$end" || return 1

  # Everything before the begin marker, and everything after the end marker.
  # Anything sharing those physical lines with a marker lands in one of these
  # two halves and survives verbatim — that is the whole point of the fix.
  # Both halves are cut from the text validate read, never from a second read.
  # `original` outlives _CLAUDE_MD_SLURPED, which the block file's read replaces.
  original="$_CLAUDE_MD_SLURPED"
  prefix="${original%%"$begin"*}"
  suffix="${original#*"$end"}"

  if [[ -n "$block" ]]; then
    if [[ ! -f "$block" ]]; then
      CLAUDE_MD_BLOCK_ERROR="replacement block file $block does not exist"
      return 1
    fi
    # The block file is newline-terminated; the span it replaces ends at the end
    # marker itself, so drop that one trailing newline to avoid inserting a line
    # break the original layout did not have. A block file that could not be
    # read is an error, not an empty body that silently removes the block.
    _claude_md_slurp "$block" || return 1
    body="${_CLAUDE_MD_SLURPED%$'\n'}"
    # A pre-move consumer script renders the block with its own embedded
    # owner (it updates itself only after this sourced file ran), so correct
    # the Repo Skills link in the replacement. Only `body` is touched: the
    # consumer's text outside the markers keeps any historical link verbatim.
    body="${body//"$_CLAUDE_MD_LEGACY_LINK"/$_CLAUDE_MD_CURRENT_LINK}"
    content="$prefix$body$suffix"
  else
    # Removal. When the begin marker started its own line, the newline that
    # terminated the end marker's line is also part of the block's footprint —
    # consuming it removes whole lines (the historical behavior) instead of
    # leaving a blank one behind. When the begin marker shares a line with
    # earlier text, that same newline is what terminates the surviving line, so
    # it must stay.
    if [[ -z "$prefix" || "$prefix" == *$'\n' ]]; then
      rest_of_line="${suffix%%$'\n'*}"
      if [[ -z "${rest_of_line//[[:space:]]/}" ]]; then
        if [[ "$suffix" == *$'\n'* ]]; then
          suffix="${suffix#*$'\n'}"
        else
          suffix=""
        fi
      fi
    fi
    content="$prefix$suffix"
  fi

  # Defense in depth: snapshot before touching the file, so even a botched
  # rewrite is recoverable without git (CLAUDE.md may be gitignored, or the
  # repo may have no commit yet).
  if ! backup="$(mktemp "${TMPDIR:-/tmp}/$(basename "$file").backup.XXXXXX")"; then
    CLAUDE_MD_BLOCK_ERROR="could not create a backup snapshot"
    return 1
  fi
  if ! cp "$file" "$backup"; then
    CLAUDE_MD_BLOCK_ERROR="could not write the backup snapshot to $backup"
    return 1
  fi
  CLAUDE_MD_BLOCK_BACKUP="$backup"

  # The temporary file sits next to the real target, so the `mv` below is a
  # same-directory (atomic) rename. It is seeded with `cp -p` so it carries the
  # target's mode: a bare mktemp file is 0600, and the rename would otherwise
  # leave CLAUDE.md (or the file it links to) readable by its owner only.
  # Writing the new content truncates the copy, keeping that mode.
  if ! tmp="$(mktemp "$(dirname "$file")/.$(basename "$file").XXXXXX")"; then
    CLAUDE_MD_BLOCK_ERROR="could not create a temporary file next to $file"
    return 1
  fi
  if ! cp -p "$file" "$tmp"; then
    rm -f "$tmp"
    CLAUDE_MD_BLOCK_ERROR="could not prepare the temporary file $tmp"
    return 1
  fi
  if ! printf '%s' "$content" >"$tmp"; then
    rm -f "$tmp"
    CLAUDE_MD_BLOCK_ERROR="could not write the rewritten CLAUDE.md"
    return 1
  fi
  # An editor or another installer may have saved the file since it was read.
  # Compare the live bytes with the text this rewrite was built from just
  # before renaming, as lib/gitignore-rules.sh does.
  if [[ ! -f "$file" || -L "$file" || ! "$1" -ef "$file" ]] ||
     ! cmp -s "$file" <(printf '%s' "$original"); then
    rm -f "$tmp"
    CLAUDE_MD_BLOCK_ERROR="$file changed while it was being rewritten, or could not be verified; re-run to pick up the new content"
    return 1
  fi
  if ! mv "$tmp" "$file"; then
    rm -f "$tmp"
    CLAUDE_MD_BLOCK_ERROR="could not move the rewritten file into place (backup: $backup)"
    return 1
  fi

  return 0
}
