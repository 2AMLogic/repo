- The Bash guard no longer prints `echo: write error: Broken pipe` on stderr
  while it checks a command for force operations. The line could appear
  beside a correct decision when a multi-line command matched before its last
  line in a shell that ignores SIGPIPE. Decisions are unchanged (#1700).
