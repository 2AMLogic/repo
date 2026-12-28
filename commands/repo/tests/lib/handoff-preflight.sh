#!/usr/bin/env bash
# Shared helper (repo#1417): lift /repo:handoff's published step-0 checks out of
# commands/repo/handoff.md so test-handoff-preflight.sh (section 11) and
# test-linked-install.sh run the commands an operator's agent reads there — not
# a copy that can drift from them. test-handoff-preflight.sh 9b still lifts the
# copy-mode 2a program inline, as it has since repo#789; everything here is the
# same lift, shared, for the linked-mode branch.
#
# Usage: source "$(dirname "${BASH_SOURCE[0]}")/lib/handoff-preflight.sh"
#   handoff_lift_1b <handoff.md>           the "1b. Copy mode or linked?" block
#                                          (a linked consumer: sets LINKED, D)
#   handoff_lift_2l <handoff.md>           the 2L jq program (takes --arg d, --arg re)
#   handoff_lift_3l <handoff.md>           the 3L executability line (reads $D)
#   handoff_lift_2a <handoff.md>           the copy-mode 2a jq program (takes
#                                          --arg c, --arg abs)
#   handoff_lift_2b <handoff.md>           the copy-mode 2b jq program (same args)
#   handoff_lift_def <handoff.md> <name>   one 2L def by name: covers, managed
#                                          or foreign
#   handoff_lift_note_root <doc>           the NOTE_ROOT lines that name the
#                                          checkout holding the note (repo#1618):
#                                          identical in handoff.md check 4 and
#                                          the Antigravity block of
#                                          skills/repo/references/handoff-runtimes.md
# Each prints nothing when its piece is absent; the caller asserts on that.
#
# Sourcing contract: define nothing else, touch no global.

handoff_lift_1b() {
    awk '/^LINKED=false /{f=1} f{print} f && /^fi$/{exit}' "$1"
}

handoff_lift_2l() {
    awk '/^jq -e -r --arg d "\$D" --arg re /{f=1; next}
         f && /^    '"'"' \.claude\/settings\.json/{exit}
         f' "$1"
}

handoff_lift_3l() {
    sed -n '/^test -x "\$D" && /p' "$1"
}

handoff_lift_2a() {
    awk '/^jq -e --arg c "\$HOOK" --arg abs "\$ABS" '"'"'$/{f=1; next}
         f && /^    '"'"' \.claude\/settings\.json/{exit}
         f' "$1"
}

handoff_lift_2b() {
    awk '/^# 2b\./{f=1}
         f && /^jq -e --arg c "\$HOOK" --arg abs "\$ABS" '"'"'$/{g=1; next}
         g && /^    '"'"' \.claude\/settings\.json/{exit}
         g' "$1"
}

handoff_lift_def() {  # <handoff.md> <covers|managed|foreign>
    awk -v n="$2" '$0 ~ ("def " n "\\(") {f=1} f{print} f && /;[[:space:]]*$/ {exit}' "$1"
}

handoff_lift_note_root() {  # <handoff.md | handoff-runtimes.md>
    awk '/^NOTE_ROOT="\$\(git rev-parse --show-toplevel /{f=1}
         f{print}
         f && /^esac$/{exit}' "$1"
}
