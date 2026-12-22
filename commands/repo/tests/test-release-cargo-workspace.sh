#!/usr/bin/env bash
# Exercise the published Phase 5 case arm before a fixture release commit/tag,
# under bash and, when installed, zsh.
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
export STUB_PYTHON3_TRIED="$scratch/stub-python3-tried"
cat > "$scratch/bin/python3" <<'PYTHON'
#!/usr/bin/env bash
echo tried >> "$STUB_PYTHON3_TRIED"
echo "fixture python3 has no TOML parser" >&2
exit 1
PYTHON
chmod +x "$scratch/bin/cargo" "$scratch/bin/python3"
export NEW=1.2.4
fallback_path="$scratch/bin:$PATH"
# No Python with TOML support is reachable: the stubs, then only the bash the
# arm's enumeration and the stub shebangs need.
bash_bin="$(command -v bash)"
mkdir "$scratch/tools"
ln -s "$bash_bin" "$scratch/tools/bash"
no_toml_path="$scratch/bin:$scratch/tools"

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

assert_aborted() {
    if git diff --quiet "$before" -- Cargo.toml Cargo.lock && [[ ! -e seen-by-cargo ]]; then
        ok "$1 preserves both files and skips cargo update"
    else
        no "$1 preserves both files and skips cargo update"
    fi
    assert_eq "$1 skips the release commit" "$before" "$(git rev-parse HEAD)"
    assert_eq "$1 creates no tag" "" "$(git tag -l)"
}

shells=(bash)
if zsh_bin="$(command -v zsh)"; then
    shells+=(zsh)
else
    skip "zsh: bump, missing, duplicate, invalid and no-TOML-python scenarios" "zsh is not installed"
fi

for shell in "${shells[@]}"; do
    for scenario in bump missing duplicate invalid no-toml; do
        git_fixture_init "$scratch/$shell-$scenario" -b main
        cd "$scratch/$shell-$scenario"
        git config user.name "Release Test"
        git config user.email "release@example.invalid"
        case "$scenario" in
            bump | no-toml) manifest 1.2.3 > Cargo.toml ;;
            missing)        manifest '' > Cargo.toml ;;
            duplicate)      manifest 1.2.3 duplicate > Cargo.toml ;;
            invalid)        manifest '' invalid > Cargo.toml ;;
        esac
        echo original > Cargo.lock
        git add Cargo.toml Cargo.lock
        git commit -qm baseline
        before="$(git rev-parse HEAD)"
        : > "$STUB_PYTHON3_TRIED"
        path="$fallback_path"
        if [[ "$scenario" == no-toml ]]; then path="$no_toml_path"; fi
        rc=0
        # Each shell runs by absolute path: a PATH= prefix also governs the lookup.
        case "$shell" in
            bash) PATH="$path" "$bash_bin" "$scratch/apply.sh" > "$scratch/release.log" 2>&1 || rc=$? ;;
            zsh)  PATH="$path" "$zsh_bin" -f "$scratch/apply.sh" > "$scratch/release.log" 2>&1 || rc=$? ;;
        esac
        case "$scenario" in
            bump)
                manifest "$NEW" > expected
                if [[ "$rc" == 0 ]]; then
                    ok "$shell: valid bump succeeds"
                else
                    no "$shell: valid bump succeeds" "exit $rc: $(cat "$scratch/release.log")"
                fi
                if [[ -s "$STUB_PYTHON3_TRIED" ]]; then
                    ok "$shell: unsuitable python3 ahead on PATH is tried and passed over"
                else
                    no "$shell: unsuitable python3 ahead on PATH is tried and passed over" "the stub was never consulted"
                fi
                if cmp -s expected Cargo.toml && cmp -s expected seen-by-cargo; then
                    ok "$shell: only workspace.package.version changed before cargo update"
                else
                    no "$shell: only workspace.package.version changed before cargo update"
                fi
                assert_eq "$shell: release tag names the bumped commit" "$(git rev-parse HEAD)" "$(git rev-list -n1 "v$NEW")"
                ;;
            no-toml)
                if [[ "$rc" -ne 0 ]]; then
                    ok "$shell: no python3 with TOML support exits nonzero"
                else
                    no "$shell: no python3 with TOML support exits nonzero"
                fi
                assert_contains "$shell: no python3 with TOML support names what is missing" \
                    "$(cat "$scratch/release.log")" "Cargo workspace bump requires a python3 on PATH with tomllib or tomli"
                if [[ -s "$STUB_PYTHON3_TRIED" ]]; then
                    ok "$shell: no python3 with TOML support still consults the interpreter on PATH"
                else
                    no "$shell: no python3 with TOML support still consults the interpreter on PATH" "the stub was never consulted"
                fi
                assert_aborted "$shell: no python3 with TOML support"
                ;;
            *)
                if [[ "$rc" -ne 0 ]]; then
                    ok "$shell: $scenario exits nonzero"
                else
                    no "$shell: $scenario exits nonzero"
                fi
                assert_aborted "$shell: $scenario"
                ;;
        esac
    done
done

printf '  Passed: %s\n  Failed: %s\n  Skipped: %s\n' "$PASS" "$FAIL" "$SKIP"
[[ "$FAIL" == 0 ]]
