#!/usr/bin/env bash
# Shared helper (repo#1230, repo#1248): /repo:followups, /repo:links,
# /repo:update-tools and /repo:optimize-ci keep their long
# per-step detail in skills/repo/references/*.md and point at it from the step
# that needs it ("**Read before running this step:** `.claude/skills/repo/
# references/<name>.md` ..."). The tests assert on the documented surface, so
# they read the command with each referenced guide spliced back in at the end
# of the pointer paragraph — keeping every step's text inside that step's own
# heading range for the section-slicing tests.
#
# Usage: build_doc_surface <command.md> <references-dir> <out-file>

build_doc_surface() {
    local cmd="$1" refdir="$2" out="$3"
    awk -v refdir="$refdir" '
        function flush(   l) {
            if (pending != "") {
                while ((getline l < pending) > 0) print l
                close(pending); pending = ""
            }
        }
        /^\*\*Read before/ && match($0, /references\/[a-z0-9-]+\.md/) {
            name = substr($0, RSTART, RLENGTH)
            sub(/^references\//, "", name)
            pending = refdir "/" name
        }
        /^[[:space:]]*$/ { if (pending != "") { print ""; flush() } }
        { print }
        END { flush() }
    ' "$cmd" > "$out"
}
