#!/usr/bin/env bash
# Print the published Phase 5 step 3 shell block for the release-tool suites.
release_lift_apply() {
    sed -n '/^3\. \*\*Show version-bearing files\*\*/,/^   ```$/p' "$1" \
        | sed -n '/^   ```bash$/,/^   ```$/p' \
        | sed -e '1d' -e '$d' -e 's/^   //'
}
