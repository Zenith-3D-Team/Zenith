#!/usr/bin/env python3
"""Belt v2 side-load pairs (track round 4): both lanes of a side belt onto one main lane, measured on Factorio 2.1.

A side belt runs south into the side of an east-going main belt, so its two lanes join the main's north lane a
little apart. Every tier pair (side tier x main tier), the main lane empty, sparse or packed, the side lanes packed
or sparse. Recorded on an isolated scratch server (art-src/belt-v2/G8, ports 38180-38181, never server/) in the
G2 corpus format, so tools/belt_live/lines_replay.py replays them through v2 and model.py:

    python tools/belt_live/v2/g8_sideload_pair.py [--only <names>] [--fresh] [--list]
    python tools/belt_live/lines_replay.py art-src/belt-v2/G8/pair/*.jsonl [--set join_pair=off]
"""
from __future__ import annotations

import argparse
import json
import pathlib
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE.parents[1]))

import corpus  # noqa: E402
import det  # noqa: E402
import record_corpus  # noqa: E402
import scenes  # noqa: E402

GAME_PORT = 38180
RCON_PORT = 38181
TIER_NAMES = ("yellow", "fast", "express", "turbo")
MAIN_MODES = ("empty", "sparse", "packed")
SIDE_MODES = ("packed", "sparse")


def _pair_lua(side: str, main: str, main_mode: str, side_mode: str) -> str:
    ts, tm = scenes.TIERS[side], scenes.TIERS[main]
    main_rate = {"empty": 0, "sparse": 15, "packed": 100}[main_mode]
    side_rate = {"packed": 100, "sparse": 35}[side_mode]
    return scenes._loader_io_helpers(tm) + f"""
    run(1, 0, 12, "e", "{tm["belt"]}", "main")
    put_sink_void(13, 0)
    run(5, -6, 6, "s", "{ts["belt"]}", "sd1")
    every(1, [[
      for l = 1, 2 do
        if {main_rate} >= 100 or ({main_rate} > 0 and rnd("mm" .. l, 100) < {main_rate}) then feed(E.main, l, "iron-plate") end
        if {side_rate} >= 100 or rnd("s1" .. l, 100) < {side_rate} then feed(E.sd1, l, l == 1 and "copper-plate" or "steel-plate") end
      end
    ]])
    """


def catalog() -> dict[str, scenes.SceneSpec]:
    out: dict[str, scenes.SceneSpec] = {}
    for side in TIER_NAMES:
        for main in TIER_NAMES:
            for mm in MAIN_MODES:
                for sm in SIDE_MODES:
                    name = f"pair_{side}_onto_{main}_{mm}_main_{sm}_side"
                    out[name] = scenes.SceneSpec(
                        name=name, category="side_pair", tier=main, ticks=600, warm=120,
                        description=f"Both lanes of a {sm} {side} side belt onto a {mm} {main} main lane",
                        lua=_pair_lua(side, main, mm, sm))
    return out


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--only", default="", help="comma-separated scene names (or substrings)")
    ap.add_argument("--speed", type=float, default=60.0)
    ap.add_argument("--fresh", action="store_true")
    ap.add_argument("--list", action="store_true")
    a = ap.parse_args()
    cat = catalog()
    keys = [k.strip() for k in a.only.split(",") if k.strip()]
    todo = [n for n in cat if not keys or any(k in n for k in keys)]
    if a.list:
        print("\n".join(todo))
        return
    base = corpus.main_checkout() / "art-src" / "belt-v2" / "G8"
    out_dir = base / "pair"
    out_dir.mkdir(parents=True, exist_ok=True)
    det.BASE = base
    det.DATA = base / "scratch-data"
    det.STATE = base / "server.json"
    det.GAME_PORT = GAME_PORT
    det.RCON_PORT = RCON_PORT
    det.BRIDGE_UDP = None
    s = det.Server()
    s.start(fresh=a.fresh)
    index = []
    try:
        for name in todo:
            t0 = time.monotonic()
            entry = record_corpus._record_one(s, cat[name], out_dir / f"{name}.jsonl", speed=a.speed)
            entry["file"] = f"art-src/belt-v2/G8/pair/{name}.jsonl"
            index.append(entry)
            print(f"{name:52s} items={entry['unique_items']:4d} it_ticks={entry['item_ticks']:6d} ({time.monotonic() - t0:.1f}s)", flush=True)
    finally:
        s.stop()
    (base / "pair_index.json").write_text(json.dumps({"scenes": index}, indent=1) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
