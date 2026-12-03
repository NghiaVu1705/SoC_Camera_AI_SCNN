#!/usr/bin/env python3
"""Serialize local Gowin launches across build directories and check external jobs."""

import fcntl
import os
from pathlib import Path
import subprocess
import sys


def main(argv):
    if not argv:
        return 2
    # Keep the inode after release. Unlinking permits racing processes to lock
    # different files. Kernel locks are released automatically after a crash.
    path = Path("/tmp") / f".eits_gowin_{os.getuid()}.lock"
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("BLOCKED: another EyeInTheSky Gowin launch holds the lock", file=sys.stderr)
            return 75
        # Exact process name avoids matching parent shells with gw_sh in argv.
        running = subprocess.run(["pgrep", "-lx", "gw_sh"], capture_output=True, text=True)
        if running.returncode == 0:
            print(f"BLOCKED: gw_sh already running: {running.stdout.strip()}", file=sys.stderr)
            return 75
        if running.returncode != 1:
            print(f"BLOCKED: pgrep could not check gw_sh: {running.stderr.strip()}", file=sys.stderr)
            return 4
        rc = subprocess.run(argv).returncode
        return rc if rc >= 0 else 128 - rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
