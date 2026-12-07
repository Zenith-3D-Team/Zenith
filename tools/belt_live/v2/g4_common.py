#!/usr/bin/env python3
"""Shared scratch-server isolation helpers for G4 inserter measurements.

Imports tools/belt_live/det.py without modifying it and redirects data, state,
and ports to the isolated G4 scratch directory and ports 38130-38139.
"""
from __future__ import annotations

import pathlib
import subprocess
import sys

V2_DIR = pathlib.Path(__file__).resolve().parent
BELT_LIVE_DIR = V2_DIR.parent
REPO_ROOT = BELT_LIVE_DIR.parent.parent

if str(BELT_LIVE_DIR) not in sys.path:
    sys.path.insert(0, str(BELT_LIVE_DIR))

import det  # noqa: E402


def main_repo_root() -> pathlib.Path:
    """Return the main repository checkout root (where git-ignored art-src/ and server/saves/ live)."""
    try:
        common = subprocess.check_output(
            ["git", "rev-parse", "--git-common-dir"],
            cwd=str(REPO_ROOT),
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        if common:
            p = pathlib.Path(common)
            if not p.is_absolute():
                p = (REPO_ROOT / p).resolve()
            if p.name == ".git":
                return p.parent
    except (OSError, subprocess.SubprocessError):
        pass
    return REPO_ROOT


MAIN_ROOT = main_repo_root()
G4_ART = MAIN_ROOT / "art-src" / "belt-v2" / "G4"
SCRATCH_BASE = G4_ART / "scratch-data"

DEFAULT_GAME_PORT = 38130
DEFAULT_RCON_PORT = 38131
DEFAULT_UDP_PORT = 38132


def configure_det(
    game_port: int = DEFAULT_GAME_PORT,
    rcon_port: int = DEFAULT_RCON_PORT,
    udp_port: int | None = None,
    slot_name: str = "scratch-data",
) -> pathlib.Path:
    """Override det.py globals so all scratch server files and ports stay isolated to G4."""
    if not (38130 <= game_port <= 38139 and 38130 <= rcon_port <= 38139):
        raise ValueError(f"G4 ports must be in 38130-38139, got {game_port}/{rcon_port}")
    if udp_port is not None and not (38130 <= udp_port <= 38139):
        raise ValueError(f"G4 UDP port must be in 38130-38139, got {udp_port}")
    base = G4_ART / slot_name
    base.mkdir(parents=True, exist_ok=True)
    det.BASE = base
    det.DATA = base / "data"
    det.STATE = base / "server.json"
    det.GAME_PORT = game_port
    det.RCON_PORT = rcon_port
    det.BRIDGE_UDP = udp_port
    return base
