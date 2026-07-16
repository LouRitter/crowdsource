"""Best-effort lookup of the current Git commit, for embedding in run manifests."""

from __future__ import annotations

import subprocess
from pathlib import Path


def current_git_commit(cwd: Path | None = None) -> str | None:
    """Return the short commit hash of the repo containing ``cwd``, or None outside a repo."""
    try:
        result = subprocess.run(
            ["git", "rev-parse", "--short", "HEAD"],
            cwd=cwd or Path(__file__).resolve().parent,
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0:
        return None
    return result.stdout.strip() or None
