"""Shared helpers for belt v2 measurement scripts (Task G1)."""
from __future__ import annotations

import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
BELT_LIVE = HERE.parent
TOOLS = BELT_LIVE.parent
REPO = TOOLS.parent


def main_checkout() -> pathlib.Path:
    """Return the main repository root (even when run from a git worktree)."""
    try:
        common = subprocess.run(
            ["git", "-C", str(REPO), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True,
            text=True,
            check=False,
        ).stdout.strip()
        if common:
            return pathlib.Path(common).parent
    except OSError:
        pass
    return REPO


def configure_g1_det(game_port: int = 38100, rcon_port: int = 38101):
    """Import det.py and isolate all paths and ports to art-src/belt-v2/G1/ and 38100-38109."""
    if str(BELT_LIVE) not in sys.path:
        sys.path.insert(0, str(BELT_LIVE))
    if str(TOOLS) not in sys.path:
        sys.path.insert(0, str(TOOLS))
    import det  # noqa: E402

    if not (38100 <= game_port <= 38109 and 38100 <= rcon_port <= 38109):
        raise ValueError("G1 ports must stay within 38100-38109")
    g1_base = main_checkout() / "art-src" / "belt-v2" / "G1"
    g1_base.mkdir(parents=True, exist_ok=True)
    det.BASE = g1_base
    det.DATA = g1_base / "scratch-data"
    det.STATE = g1_base / "server.json"
    det.GAME_PORT = game_port
    det.RCON_PORT = rcon_port
    det.BRIDGE_UDP = None
    return det
