- When Loom or another tool already guards Bash commands, `install.sh --dry-run`
  no longer reports that it will add a second `PreToolUse` guard. The preview
  still lists the `SessionStart` handoff hook (#1634).
