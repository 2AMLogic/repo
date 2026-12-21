#!/usr/bin/env bash
# Exercise the published Phase 5 case arm before a fixture release commit/tag.
set -eu -o pipefail

test_dir="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/assert.sh
source "$test_dir/lib/assert.sh"
# shellcheck source=lib/git-fixture.sh
source "$test_dir/lib/git-fixture.sh"
git_fixture_scrub_env
scratch="$(alloc_scratch)" || exit 1
trap 'rm -rf "$scratch"' EXIT

# The other arms contain illustrative <level> placeholders. Lift just this arm,
# removing the Markdown list's three-space indent as a renderer would.
arm="$(awk '/^     cargo-workspace\)/ { active=1 }
    active { sub(/^   /, ""); print; if (/;;[[:space:]]*$/) exit }' "$test_dir/../release.md")"
[[ -n "$arm" ]] || { echo "Cargo workspace case arm missing" >&2; exit 1; }
{
    echo 'case cargo-workspace in'
    printf '%s\n' "$arm"
    echo 'esac'
    cat <<'RELEASE'
git add Cargo.toml Cargo.lock && git commit --allow-empty -qm release && git tag "v$NEW"
RELEASE
} > "$scratch/apply.sh"

# Record the exact manifest Cargo sees when it refreshes the lockfile.
mkdir "$scratch/bin"
cat > "$scratch/bin/cargo" <<'CARGO'
#!/usr/bin/env bash
[[ "$*" == 'update --workspace' ]] || exit 2
cp Cargo.toml seen-by-cargo
printf 'refreshed\n' > Cargo.lock
CARGO
# A system-first PATH can hide a Python with TOML support behind one without it.
cat > "$scratch/bin/python3" <<'PYTHON'
#!/usr/bin/env bash
echo "fixture python3 has no TOML parser" >&2
exit 1
PYTHON
chmod +x "$scratch/bin/cargo" "$scratch/bin/python3"
export PATH="$scratch/bin:$PATH"
export NEW=1.2.4

manifest() {
    cat <<'TOML'
[workspace.dependencies.serde]
version = "1.0.0"

[workspace.metadata.docs]
version = "3.0"
example = """
[workspace.package]
version = "1.2.3"
"""

[workspace.package]
edition = "2021"
TOML
    if [[ -n "$1" ]]; then printf 'version = "%s"  # shared\n' "$1"; fi
    case "${2:-}" in
        duplicate) echo "version = '1.2.3'" ;;
        invalid)   echo 'version = { major = 1 }' ;;
    esac
    cat <<'TOML'

[workspace.dependencies.other]
version = "1.2.3"
TOML
}

for scenario in bump missing duplicate invalid; do
    git_fixture_init "$scratch/$scenario" -b main
    cd "$scratch/$scenario"
    git config user.name "Release Test"
    git config user.email "release@example.invalid"
    case "$scenario" in
        bump)      manifest 1.2.3 > Cargo.toml ;;
        missing)   manifest '' > Cargo.toml ;;
        duplicate) manifest 1.2.3 duplicate > Cargo.toml ;;
        invalid)   manifest '' invalid > Cargo.toml ;;
    esac
    echo original > Cargo.lock
    git add Cargo.toml Cargo.lock
    git commit -qm baseline
    before="$(git rev-parse HEAD)"
    rc=0
    bash "$scratch/apply.sh" > "$scratch/release.log" 2>&1 || rc=$?
    if [[ "$scenario" == bump ]]; then
        manifest "$NEW" > expected
        if [[ "$rc" == 0 ]]; then
            ok "valid bump succeeds"
        else
            no "valid bump succeeds" "exit $rc: $(cat "$scratch/release.log")"
        fi
        if cmp -s expected Cargo.toml && cmp -s expected seen-by-cargo; then
            ok "only workspace.package.version changed before cargo update"
        else
            no "only workspace.package.version changed before cargo update"
        fi
        assert_eq "release tag names the bumped commit" "$(git rev-parse HEAD)" "$(git rev-list -n1 "v$NEW")"
    else
        if [[ "$rc" -ne 0 ]]; then ok "$scenario exits nonzero"; else no "$scenario exits nonzero"; fi
        if git diff --quiet "$before" -- Cargo.toml Cargo.lock && [[ ! -e seen-by-cargo ]]; then
            ok "$scenario preserves both files and skips cargo update"
        else
            no "$scenario preserves both files and skips cargo update"
        fi
        assert_eq "$scenario skips the release commit" "$before" "$(git rev-parse HEAD)"
        assert_eq "$scenario creates no tag" "" "$(git tag -l)"
    fi
done

printf '  Passed: %s\n  Failed: %s\n' "$PASS" "$FAIL"
[[ "$FAIL" == 0 ]]
