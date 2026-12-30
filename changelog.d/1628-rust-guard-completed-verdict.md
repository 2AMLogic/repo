- The opt-in Rust guard checks the executable against the pinned release before
  accepting a verdict, and runs the copy it checked. Bash answers on an
  unsupported binary, a failed or incomplete parse, or an invalid decision
  reason. A failed Rust download or verification
  leaves the Bash hook installed and registered, including on a fresh install.
  Copy and linked installs can set `guards.engine` in `.repo/config.json`.
  Bash remains the default after the comparison with `loom-guard` 0.2.0 (#1628).
