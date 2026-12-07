#!/usr/bin/env python3
"""Isolated scratch Factorio 2.1 harness for Task G3 (ports 38120-38121).

Imports tools/belt_live/det.py without modifying it, redirecting its scratch
data and ports to <main_repo>/art-src/belt-v2/G3 and ports 38120/38121.
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
BELT_LIVE = HERE.parent
REPO = BELT_LIVE.parent.parent
sys.path.insert(0, str(BELT_LIVE))

import det  # noqa: E402


def resolve_main_repo() -> pathlib.Path:
    """Resolve the main repository root (even when invoked inside a git worktree)."""
    env_dir = os.environ.get("G3_DATA_DIR")
    if env_dir:
        return pathlib.Path(env_dir)
    try:
        out = subprocess.check_output(
            ["git", "rev-parse", "--git-common-dir"],
            cwd=str(REPO),
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
        common = pathlib.Path(out)
        if not common.is_absolute():
            common = (REPO / common).resolve()
        return common.parent
    except Exception:
        return REPO


def configure_det(game_port: int = 38120, rcon_port: int = 38121) -> pathlib.Path:
    """Point det.py at the isolated G3 directory and port range 38120-38129."""
    if not (38120 <= game_port <= 38129 and 38120 <= rcon_port <= 38129):
        raise ValueError("G3 ports must stay within 38120-38129")
    main_repo = resolve_main_repo()
    base = main_repo / "art-src" / "belt-v2" / "G3"
    base.mkdir(parents=True, exist_ok=True)
    det.BASE = base
    det.DATA = base / "scratch-data"
    det.STATE = base / "server.json"
    det.GAME_PORT = game_port
    det.RCON_PORT = rcon_port
    return base


G3_BASE = configure_det()


def server() -> det.Server:
    return det.Server()


def run_scene(
    scene_lua: str,
    ticks: int,
    out_path: str | os.PathLike,
    *,
    pre: str = "",
    warm: int = 0,
    speed: float = 40.0,
    fresh_server: bool = False,
) -> pathlib.Path:
    """Ensure scratch server is running, run scene_lua, write recording to out_path."""
    s = server()
    if fresh_server and s.alive():
        s.stop()
    if not s.alive():
        s.start(fresh=fresh_server)
    return s.scene(scene_lua, ticks, out_path, speed=speed, warm=warm, pre=pre)


def main():
    ap = argparse.ArgumentParser(description="G3 isolated scratch server control")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("start")
    p.add_argument("--fresh", action="store_true")
    sub.add_parser("stop")
    sub.add_parser("status")
    p = sub.add_parser("suite")
    p.add_argument("--names", default="sp_outprio,net_backed,net_sparse")
    p.add_argument("--ticks", type=int, default=6000)
    a = ap.parse_args()

    s = server()
    if a.cmd == "start":
        s.start(fresh=a.fresh)
        print(f"G3 server up: game={det.GAME_PORT} rcon={det.RCON_PORT} data={det.DATA}")
    elif a.cmd == "stop":
        s.stop()
        print("G3 server stopped")
    elif a.cmd == "status":
        print(json.dumps({"alive": s.alive(), "base": str(G3_BASE), "game_port": det.GAME_PORT, "rcon_port": det.RCON_PORT}))
    elif a.cmd == "suite":
        cases = json.loads((BELT_LIVE / "suite.json").read_text())
        out_dir = G3_BASE / "recs"
        out_dir.mkdir(parents=True, exist_ok=True)
        if not s.alive():
            s.start(fresh=True)
        for name in [n.strip() for n in a.names.split(",") if n.strip()]:
            c = cases[name]
            scene_lua = (BELT_LIVE / "scenes" / (c["scene"] + ".lua")).read_text()
            rec_path = out_dir / f"{name}.jsonl"
            s.scene(scene_lua, a.ticks, rec_path, warm=c.get("warm", 500), pre="P = " + c["P"])
            print(f"recorded {name} -> {rec_path}")


if __name__ == "__main__":
    main()
