#!/usr/bin/env python3
"""A thing thrown off a space platform reaches the client: real Factorio without a window, on its own scratch server.

  python tools/live/overboard_live.py [--ports 37320] [--mod <another copy of the bridge>]
"""
import argparse
import json
import math
import pathlib
import sys
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))
sys.path.insert(0, str(REPO / "tools" / "live"))
import live_lib  # noqa: E402
from scratch_server import DEFAULT_MOD_DIR, ScratchServer  # noqa: E402

MOD = "/c __factorio-3d-bridge__ "
SCENE = """local pl = game.forces.player.create_space_platform{name = 'overboard', planet = 'nauvis', starter_pack = 'space-platform-starter-pack'}
pl.apply_starter_pack() pl.paused = true
storage.f3d.puppet.teleport({0, 5}, pl.surface)
rcon.print(storage.f3d.puppet.surface.index == pl.surface.index and 'there' or 'not there')"""
THROW = """local pl for _, p in pairs(game.forces.player.platforms) do pl = p end
pl.eject_item({name = 'iron-plate', count = 1}, {13, 0}, {1, 0})
local e = pl.ejected_items local i = e[#e]
local m = i.movement
rcon.print(helpers.table_to_json{n = #e, pair = m[1] ~= nil, x = m.x or m[1], y = m.y or m[2]})"""


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--ports", type=int, default=37320, help="the first of four ports to use")
    ap.add_argument("--mod", type=pathlib.Path, default=DEFAULT_MOD_DIR)
    a = ap.parse_args()
    p, report = a.ports, live_lib.report
    with ScratchServer(udp_port=p, game_port=p + 1, rcon_port=p + 2, seed=7, mod_dir=a.mod) as srv:
        srv.rcon("/sc rcon.print(1)", timeout=20)

        def ask(lua):
            return srv.rcon(MOD + " ".join(lua.split("\n")), timeout=30).strip()

        c = live_lib.Client(p, p + 3)
        live_lib.handshake(c)
        hello = (1.0, {"t": "hello", "v": 1, "sid": c.sid, "w": 0})
        got = ask(SCENE)
        report(got == "there", "the character is on a platform", got)
        c.pump(3, every=hello)
        got = json.loads(ask(THROW))
        print("      Factorio gives the movement as", "a plain pair:" if got["pair"] else "x and y:", got["x"], got["y"])
        want = [math.floor(got[k] * 60 * 256 + 0.5) for k in ("x", "y")]
        # Two seconds of the game, however long a busy PC takes for them (at most a minute).
        rows, end, late = [], int(ask("rcon.print(game.tick)")) + 120, time.monotonic() + 60
        while not rows and time.monotonic() < late and int(ask("rcon.print(game.tick)")) < end:
            rows = [r for m in live_lib.of_type(c.pump(0.5, until=lambda m: m.get("t") == "pej", every=hello), "pej") for r in m["l"]]
        report(got["n"] == 1 and bool(rows) and rows[0][3:5] == want, "the client is told of the iron plate and its movement a second", f"{rows[:2]}, expected {want}")
        status = srv.rcon("/f3d-status", timeout=20)
        report("ERROR: step" not in status, "no step of the bridge failed", " | ".join(x for x in status.splitlines() if "ERROR: step" in x)[:400])
    sys.exit(0 if all(live_lib.results) else 1)


if __name__ == "__main__":
    main()
