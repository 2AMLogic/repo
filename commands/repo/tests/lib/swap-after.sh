#!/usr/bin/env bash
# Replace a path at an exact step of a command under test. Sourced, after
# assert.sh, by the suites that check what an installer does when a directory
# changes underneath it. The caller defines SCRATCH and FAKE_HOME.

# swap_after <tool> <suffix> <path> <replacement> <command...> — run <command>,
# and move <replacement> to <path> as soon as <tool> has handled an argument list
# ending in <suffix>. What was at <path> goes to <path>.aside. A shim on PATH does
# it, so the change lands at an exact step rather than after a delay.
swap_after() {
    local bin="$SCRATCH/swap-bin" tool="$1"
    rm -rf "$bin"; mkdir "$bin"
    cat >"$bin/$tool" <<'SHIM'
#!/usr/bin/env bash
"$SWAP_REAL" "$@"; rc=$?
if [[ "${!#}" == *"$SWAP_SUFFIX" && -e "$SWAP_IN" ]]; then
    mv "$SWAP_PATH" "$SWAP_PATH.aside" && mv "$SWAP_IN" "$SWAP_PATH"
fi
exit "$rc"
SHIM
    chmod +x "$bin/$tool"
    SWAP_REAL="$(command -v "$tool")" SWAP_SUFFIX="$2" SWAP_PATH="$3" SWAP_IN="$4" HOME="$FAKE_HOME" PATH="$bin:$PATH" "${@:5}"
}
assert_swapped() {  # <path> — the change above did happen, so the case is not vacuous
    if [[ -e "$1.aside" || -L "$1.aside" ]]; then ok "fixture: ${1##*/} was replaced during the run"; else no "fixture: ${1##*/} was replaced during the run"; fi
}
