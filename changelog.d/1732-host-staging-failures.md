- `install.sh --host` now stops when a step of staging the version tree fails.
  A failed `chmod +x` or command listing used to be ignored, so the install
  could publish and activate a tree whose dispatcher was not executable or that
  had no commands. The run now exits 1, names the failed step, removes its
  staging directory and leaves existing trees and channels untouched (#1732).
