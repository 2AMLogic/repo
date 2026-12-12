# Checking Antigravity worktree ownership

Run this read-only check for the shared Antigravity worktree directory. A
`stale` result requires two observations from the owning repository. Its
accessible worktree registry lacks the entry named by the candidate's Git
pointer, and its worktree list omits the candidate directory. A live entry,
a malformed pointer, or an inaccessible owner stays report-only.

```bash
python3 - <<'PY'
import os
import subprocess
from pathlib import Path

def stale(wt):
    marker = wt / ".git"
    if wt.is_symlink() or (wt / "target").is_symlink() or marker.is_symlink() or not marker.is_file():
        return False
    line = marker.read_bytes().rstrip(b"\r\n")
    if not line.startswith(b"gitdir: ") or b"\n" in line or b"\0" in line:
        return False
    # Git resolves a relative pointer from the directory containing .git.
    gitdir = wt / os.fsdecode(line[len(b"gitdir: "):])
    registry = gitdir.parent
    if registry.name != "worktrees" or not os.access(registry, os.R_OK | os.X_OK):
        return False
    try:
        gitdir.lstat()  # An entry, even a dangling symlink, needs investigation.
        return False
    except FileNotFoundError:
        pass
    listing = subprocess.check_output(
        ["git", "--git-dir", str(registry.parent), "worktree", "list", "--porcelain", "-z"],
        stderr=subprocess.DEVNULL)
    paths = [field[len(b"worktree "):] for field in listing.split(b"\0")
             if field.startswith(b"worktree ")]
    return bool(paths) and all(not os.path.samefile(path, wt) for path in paths)

for wt in (Path.home() / ".gemini/antigravity-cli/worktrees").glob("*"):
    try:
        if not (wt / "target").is_dir():
            continue
        label = "stale" if stale(wt) else "report-only"
    except (OSError, subprocess.CalledProcessError):
        label = "report-only"
    print(f"{label}: {wt}")
PY
```
