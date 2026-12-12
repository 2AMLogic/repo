#!/usr/bin/env bash
# Regression test (repo#1145): the shared reference guides under
# skills/repo/references/ that command/skill bodies point at must be shipped to
# a consumer on BOTH runtime surfaces, restored by resync, and survive the
# Codex legacy-references migration on re-install.
#
# Usage: ./commands/repo/tests/test-install-references.sh
set -uo pipefail
ROOT="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
source "$(dirname "${BASH_SOURCE[0]}")/lib/git-fixture.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $1"; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/c"; git_fixture_init "$T/c" && git -C "$T/c" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i
SRC=()
for f in "$ROOT"/skills/repo/references/*.md; do SRC+=("$(basename "$f")"); done
[[ ${#SRC[@]} -gt 0 ]] || bad "source has no reference guides"

check_all() {  # <label>
  local d n missing=0
  for d in .claude/skills/repo/references .agents/skills/repo/references; do
    for n in "${SRC[@]}"; do [[ -f "$T/c/$d/$n" ]] || { missing=$((missing + 1)); echo "  missing $d/$n"; }
  done; done
  [[ $missing -eq 0 ]] && ok "$1: all ${#SRC[@]} guides present on both surfaces" || bad "$1: $missing guide(s) missing"
}

(cd "$T/c" && "$ROOT/install.sh" --yes . >/dev/null 2>&1) || bad "install exited non-zero"
check_all "fresh install"
(cd "$T/c" && "$ROOT/install.sh" --yes . >/dev/null 2>&1)
check_all "re-install (Codex migration keeps shipped guides)"
rm -rf "$T/c/.claude/skills/repo/references" "$T/c/.agents/skills/repo/references"
(cd "$T/c" && bash .claude/skills/repo/scripts/resync-installed.sh --source "$ROOT" >/dev/null 2>&1)
check_all "resync restores deleted guides"

# Every reference path named in a source skill/command resolves after install.
miss=0
while IFS= read -r p; do
  [[ -f "$T/c/$p" ]] || { miss=$((miss + 1)); echo "  unresolved pointer: $p"; }
done < <(grep -rhoE '\.(claude|agents)/skills/repo/references/[A-Za-z0-9._-]+\.md' "$ROOT/commands/repo"/*.md "$ROOT/skills/repo/SKILL.md" | sort -u)
[[ $miss -eq 0 ]] && ok "every referenced guide path resolves in the consumer" || bad "$miss pointer(s) unresolved"

printf '=========================================\n  Total:  %s\n  Passed: %s\n  Failed: %s\n=========================================\n' "$((PASS + FAIL))" "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
