#!/usr/bin/env bash
# Run the published Phase 1 block against a local release remote (repo#1453).
set -euo pipefail

TEST_DIR="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$TEST_DIR/lib/assert.sh"
source "$TEST_DIR/lib/git-fixture.sh"
git_fixture_scrub_env

scratch="$(alloc_scratch)"
trap 'rm -rf "$scratch"' EXIT
preflight="$scratch/preflight.sh"
awk '/^## Phase 1 — Pre-flight$/ {phase=1; next}
     phase && /^```bash$/ {block=1; next}
     block && /^```$/ {exit}
     block {print}' "$TEST_DIR/../release.md" > "$preflight"

# A clean fixture with no CI and an empty response to the open-PR query.
mkdir "$scratch/bin"
cat > "$scratch/bin/gh" <<'EOF'
#!/bin/sh
echo "ran gh $1" >&2
EOF
chmod +x "$scratch/bin/gh"
export PATH="$scratch/bin:$PATH"
origin="$scratch/origin.git"
git_fixture_init "$origin" --bare -b trunk
git_fixture_init "$scratch/checkout" -b trunk
cd "$scratch/checkout"
git -c user.name="Release Test" -c user.email=test@example.invalid commit -qm base --allow-empty
git remote add origin "$origin"
git push -qu origin trunk
git remote set-head origin trunk

run_preflight() {
    rc=0
    output="$(bash "$preflight" 2>&1)" || rc=$?
}

assert_stopped() {
    local label="$1"
    if (( rc != 0 )); then ok "$label stops the release"; else no "$label passed preflight" "$output"; fi
    assert_not_contains "$label stops before the open-PR query" "$output" "ran gh api"
}

run_preflight
assert_eq "the nonstandard default passes preflight" 0 "$rc"
assert_contains "the default reaches the open-PR query" "$output" "ran gh api"

git switch -qc topic
git -c user.name="Release Test" -c user.email=test@example.invalid commit -qm topic --allow-empty
run_preflight
assert_stopped "topic checkout"
assert_contains "mismatch names the checked-out branch" "$output" "topic"
assert_contains "mismatch names the required branch" "$output" "trunk"

git switch -q --detach trunk
run_preflight
assert_stopped "detached checkout"
assert_matches "detached checkout reports how to recover" "$output" '[Ss]witch|[Cc]heck out'

git switch -q trunk
# Leave the cached origin/HEAD at trunk while the remote points nowhere.
git -C "$origin" symbolic-ref HEAD refs/heads/missing
run_preflight
assert_stopped "unresolved remote HEAD"
assert_contains "unresolved default identifies the remote" "$output" "origin"
assert_contains "unresolved default identifies the setting to check" "$output" "default branch"

# An additional push destination can have a different default from the fetch URL.
git -C "$origin" symbolic-ref HEAD refs/heads/trunk
publish="$scratch/publish.git"
git_fixture_init "$publish" --bare -b stable
git push -q "$publish" trunk:stable
git remote set-url --add --push origin "$origin"
git remote set-url --add --push origin "$publish"
run_preflight
assert_stopped "mismatched push destination"
assert_contains "push destination reports its advertised default" "$output" "stable"

# With pushInsteadOf alone, HEAD lookup still reaches the publisher.
git config --unset-all remote.origin.pushurl
git config "url.$publish.pushInsteadOf" "$origin"
run_preflight
assert_stopped "pushInsteadOf destination"
assert_contains "pushInsteadOf destination reports the publisher's default" "$output" "stable"

# A fetch-side rewrite would send the same lookup back to the trunk mirror.
git config "url.$origin.insteadOf" "$publish"
run_preflight
assert_stopped "publisher redirected to the fetch mirror"
assert_contains "redirected lookup identifies the URL rewrite to check" "$output" "insteadOf"

printf '\n  Total:  %s\n  Passed: %s\n  Failed: %s\n' "$TOTAL" "$PASS" "$FAIL"
(( FAIL == 0 ))
