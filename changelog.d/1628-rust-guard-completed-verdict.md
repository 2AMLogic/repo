- With the opt-in Rust guard engine (`guards.engine: rust` or `shadow`), an
  allow now counts only when `loom-guard --verdict` reports that it parsed the
  command. A panic, unreadable input, a build without `--verdict` or an
  unparsed command used to pass as an allow; the bash guard now answers those.
  `guards.engine` is also read from `.repo/config.json`, so linked installs can
  set it there. The default engine is still `bash`: `loom-guard` 0.2.0 answers
  weaker than the bash guard (#1628).
