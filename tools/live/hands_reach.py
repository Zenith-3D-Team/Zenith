#!/usr/bin/env python3
"""Real headless Factorio (2.1, Space Age): what the bridge's character may do is what Factorio's own may. How far it
mines and builds, which ore it takes, that its ore is counted, a wagon's seat, what a refused build or tile says, lava
swallowing what is dropped on it, and a landing pad's sight.

    python tools/live/hands_reach.py [--mod-dir DIR] [--port 34530]

Starts a scratch server of its own on a new map (no window) and sends the bridge the commands the 3D client sends.
`--mod-dir` runs the same against another copy of the bridge mod, for figures before and after a change."""
from __future__ import annotations

import argparse
import json
import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

import scratch_server  # noqa: E402
from live import live_lib  # noqa: E402

PRELUDE = "local c = storage.f3d.puppet local s = c.surface local main = c.get_main_inventory() local f = c.force "
SETUP = """
for _, e in pairs(s.find_entities_filtered({ area = { { -64, -64 }, { 64, 64 } } })) do if e ~= c then e.destroy() end end
local tiles = {}
for x = -48, 47 do for y = -48, 47 do tiles[#tiles + 1] = { name = "concrete", position = { x, y } } end end
for x = 4, 8 do for y = -8, -4 do tiles[#tiles + 1] = { name = "lava", position = { x, y } } end end
for x = -8, -4 do for y = -8, -4 do tiles[#tiles + 1] = { name = "water", position = { x, y } } end end
for x = 4, 8 do for y = 4, 8 do tiles[#tiles + 1] = { name = "ice-smooth", position = { x, y } } end end
s.set_tiles(tiles) s.peaceful_mode = true c.teleport({ 0.5, 0.5 })
f.manual_mining_speed_modifier = 9
rcon.print("ok")
"""


class World:
    def __init__(self, server, client):
        self.server, self.client = server, client
        self.hello = {"t": "hello", "v": 1, "sid": "reach", "w": 1}

    def lua(self, code):
        one_line = " ".join(line.strip() for line in (PRELUDE + code).splitlines())
        said = self.server.rcon(f"/silent-command __factorio-3d-bridge__ {one_line}", timeout=20).strip()
        if said.startswith("Cannot execute"):
            raise RuntimeError(said)
        return said

    def send(self, msg, wait=0.25):
        self.client.send(msg)
        return self.client.pump(wait, every=(1.0, self.hello))

    def said(self, msg, wait=0.25):
        return [m for m in self.send(msg, wait) if m.get("t") == "msg"]


def fixed(v):
    return round(v * 256)


def texts(msgs):
    return [m["text"] for m in msgs]


def check_mining(w):
    def mine(name, far, seconds):
        """The button held on ore whose edge is `far` tiles east of the character: how many it gave, what was said."""
        w.lua(f'for _, e in pairs(s.find_entities_filtered({{ type = "resource" }})) do e.destroy() end '
              f's.create_entity({{ name = "{name}", position = {{ 20.5, 20.5 }}, amount = 500 }}) c.teleport({{ {20.4 - far}, 20.5 }}) main.clear()')
        cmd = {"t": "mine", "u": 0, "p": w.client.proto_id(name), "x": fixed(20.5), "y": fixed(20.5)}
        w.client.send({"t": "mine_stop"})
        end, said = time.time() + seconds, []
        while time.time() < end:
            said += texts(w.said(cmd, 0.2))
        w.send({"t": "mine_stop"}, 0.1)
        return 500 - int(w.lua('rcon.print(s.find_entities_filtered({ type = "resource" })[1].amount)')), sorted(set(said))

    made = 'rcon.print(f.get_item_production_statistics(s).get_input_count("iron-ore"))'
    got = {far: mine("iron-ore", far, 1.0) for far in (2.6, 2.8, 3.4)}
    live_lib.report(got[2.6][0] > 0 and got[2.8] == got[3.4] == (0, ["Out of reach"]),
                    "ore is mined up to 2.7 tiles from its edge", str(got))
    before = int(w.lua(made))
    n, _ = mine("iron-ore", 1.0, 3.0)
    counted = int(w.lua(made)) - before
    live_lib.report(n >= 10 and counted == n, "ore mined by hand is counted as made, once", f"{n} mined, {counted} counted")
    got = {name: mine(name, 1.0, 5.0) for name in ("coal", "stone", "calcite", "tungsten-ore")}
    live_lib.report(all(got[k][0] > 0 for k in ("coal", "stone", "calcite")) and got["tungsten-ore"][0] == 0,
                    "tungsten isn't mined by hand; coal, stone and calcite are", str(got))


def check_kinds(w):
    """Which reach the game measures each kind of thing with, to its collision box: the client's rule (player_input.gd GATHERED)."""
    kinds = {"iron-ore": 1, "tree-01": 1, "big-rock": 1, "jellystem": 1, "stone-furnace": 0, "wooden-chest": 0, "fish": None}
    said = {}
    for name in kinds:
        said[name] = w.lua(
            'for _, e in pairs(s.find_entities_filtered({ area = { { -40, 10 }, { 40, 40 } } })) do if e ~= c then e.destroy() end end '
            f'local e = s.create_entity({{ name = "{name}", position = {{ 20.5, 24.5 }}, amount = 10, force = "neutral" }}) '
            'if not e then rcon.print("not made") return end '
            'local b, far = e.prototype.collision_box, 0 '
            'for i = 0, 130 do c.teleport({ e.position.x + b.left_top.x - i / 10, e.position.y }) if c.can_reach_entity(e) then far = i / 10 end end '
            'rcon.print(far) e.destroy()')
    wrong = {n: said[n] for n, near in kinds.items() if near is not None and (said[n] == "not made" or abs(float(said[n]) - (2.7 if near else 10)) > 0.11)}
    live_lib.report(not wrong, "ore, trees, plants and rocks are reached 2.7 tiles to their edge, buildings 10", f"{said}")


def check_reach(w):
    def built(item, x, y):
        said = texts(w.said({"t": "build", "item": item, "x": fixed(x), "y": fixed(y), "d": 0}))
        n = int(w.lua(f'local n = 0 for _, e in pairs(s.find_entities_filtered({{ position = {{ {x}, {y} }} }})) do '
                      'if e.type ~= "character" then n = n + 1 e.destroy() end end rcon.print(n)'))
        return n, said
    w.lua('for _, e in pairs(s.find_entities_filtered({ type = "resource" })) do e.destroy() end '
          'main.clear() c.teleport({ 0.25, 20.5 }) main.insert({ name = "wooden-chest", count = 20 }) main.insert({ name = "stone-brick", count = 20 })')
    got = {x: built("wooden-chest", x + 0.5, 20.5) for x in (9, 10, 11)}
    live_lib.report(got[9][0] == got[10][0] == 1 and got[11] == (0, ["Out of reach"]),
                    "a chest is built up to 10 tiles off to its edge (9.75, not 10.75)", str(got))
    tiles = {}
    for x in (9, 10, 11):
        said = texts(w.said({"t": "tile", "item": "stone-brick", "x": fixed(x + 0.5), "y": fixed(20.5), "n": 1}))
        tiles[x] = (w.lua(f"rcon.print(s.get_tile({x}, 20).name)"), said)
    live_lib.report([tiles[x][0] for x in (9, 10, 11)] == ["stone-path", "stone-path", "concrete"] and tiles[11][1] == ["Out of reach"],
                    "tiles the same", str(tiles))


def check_seat(w):
    w.lua('for i = -4, 4 do s.create_entity({ name = "straight-rail", position = { 31, 1 + i * 2 }, force = f }) end '
          'storage.hr_w = s.create_entity({ name = "cargo-wagon", position = { 31, 1 }, force = f }) c.teleport({ 28.5, 1 })')
    said = texts(w.said({"t": "enter"}))
    seated = w.lua("rcon.print(tostring(c.vehicle == storage.hr_w))")
    w.send({"t": "drive", "a": 1, "s": 0}, 0.5)
    w.lua("storage.hr_w.train.speed = 0.1 rcon.print(1)")
    w.client.pump(0.4, every=(1.0, w.hello))
    rode = w.lua("local p, q = c.position, storage.hr_w.position rcon.print(tostring(c.vehicle == storage.hr_w and q.y ~= 1 and p.y == q.y) .. ' ' .. q.y)")
    w.send({"t": "enter"})
    out = w.lua("rcon.print(tostring(c.vehicle == nil)) storage.hr_w.destroy() storage.hr_w = nil "
                'for _, e in pairs(s.find_entities_filtered({ type = "straight-rail" })) do e.destroy() end')
    live_lib.report(seated == "true" and rode.startswith("true") and out.startswith("true"),
                    "Enter beside a wagon gets in, rides along, gets out", f"in {seated}, rode {rode}, out {out} {said}")


def check_other_seat(w):
    """Somebody else at the wheel, another force's car and one that is there for nobody: whose seat Enter takes and leaves."""
    for name in ("car", "tank", "spidertron"):
        w.lua(f'c.teleport({{ 28.5, 1 }}) storage.hr_v = s.create_entity({{ name = "{name}", position = {{ 31, 1 }}, force = f }}) '
              'storage.hr_o = s.create_entity({ name = "character", position = { 31, 8 }, force = f }) storage.hr_v.set_driver(storage.hr_o)')
        state = ("local v = storage.hr_v rcon.print(tostring(v.get_driver() == storage.hr_o) .. ' ' .. tostring(v.get_passenger() == c) "
                 ".. ' ' .. tostring(c.vehicle == v))")
        said = texts(w.said({"t": "enter"}))
        inside = w.lua(state)
        w.send({"t": "enter"})
        outside = w.lua(state)
        w.lua("storage.hr_v.set_driver(nil) storage.hr_v.destroy() storage.hr_o.destroy()")
        live_lib.report(inside == "true true true" and outside == "true false false",
                        f"a {name} somebody drives: the second seat, and out again with the driver still there",
                        f"driver there, seated, in it: {inside}; after leaving {outside} {said}")
    w.lua('c.teleport({ 28.5, 1 }) storage.hr_v = s.create_entity({ name = "car", position = { 31, 1 }, force = "enemy" })')
    said = texts(w.said({"t": "enter"}))
    raw = w.lua("c.driving = true rcon.print(tostring(c.vehicle ~= nil)) if c.vehicle then storage.hr_v.set_driver(nil) end storage.hr_v.destroy()")
    live_lib.report(said == ["That vehicle belongs to someone else"], "another force's car isn't entered", f"{said}; the game itself would let a script in: {raw}")


def check_words(w):
    items = ("wooden-chest", "stone-furnace", "rail-signal", "train-stop", "pumpjack", "cargo-landing-pad", "electric-mining-drill",
             "inserter", "offshore-pump", "pipe", "transport-belt", "locomotive", "stone-brick", "landfill")
    w.lua("main.clear() c.teleport({ 0.5, 0.5 }) " + " ".join(f'main.insert({{ name = "{i}", count = 5 }})' for i in items)
          + ' s.create_entity({ name = "wooden-chest", position = { 3.5, 0.5 }, force = f }) s.create_entity({ name = "tree-01", position = { -3.5, 0.5 } })'
            ' s.create_entity({ name = "big-rock", position = { -6.5, 1 } }) s.create_entity({ name = "cargo-landing-pad", position = { 30, 30 }, force = f })')
    here = w.lua('rcon.print(s.find_entities_filtered({ name = "wooden-chest" })[1] ~= nil and "chest" or "none")')
    for name, item, x, y, want in (
            ("a furnace on a chest", "stone-furnace", 3, 1, "Wooden chest is in the way"),
            ("a chest on a chest", "wooden-chest", 3.5, 0.5, "Wooden chest is in the way"),
            ("a chest on water", "wooden-chest", -5.5, -5.5, "Cannot build on Water"),
            ("a chest on lava", "wooden-chest", 5.5, -5.5, "Cannot build on Lava"),
            ("an inserter on smooth ice", "inserter", 5.5, 5.5, "Cannot build on Ice smooth"),
            ("a chest on a tree", "wooden-chest", -3.5, 0.5, "Tree 01 is in the way"),
            ("a chest on a rock", "wooden-chest", -6.5, 0.5, "Big rock is in the way"),
            ("a signal away from rails", "rail-signal", 0.5, 5.5, "Rail signals must be built next to rails"),
            ("a stop away from rails", "train-stop", 0, 6, "Train stop must be built next to rails"),
            ("a pumpjack without oil", "pumpjack", 0.5, -5.5, "Pumpjack can only be built on resources"),
            ("a drill without ore", "electric-mining-drill", 0.5, -5.5, "Electric mining drill can only be built on resources"),
            ("a locomotive off the rails", "locomotive", 0.5, -5.5, "Locomotive must be built on rails"),
            ("a second landing pad", "cargo-landing-pad", 0, -5, "You can only build 1 cargo landing pad per surface.")):
        said = w.said({"t": "build", "item": item, "x": fixed(x), "y": fixed(y), "d": 0})
        ls = said[0].get("ls") if said else None
        live_lib.report(texts(said) == [want] and isinstance(ls, list) and ls[0].startswith("cant-build-reason."), name,
                        f"{texts(said)} {json.dumps(ls)}" + ("" if here == "chest" else " (no chest there)"))
    for name, item, x, want in (("stone path on lava", "stone-brick", 5.5, "Cannot build on Lava"),
                                ("landfill on lava", "landfill", 5.5, "Cannot build on Lava")):
        said = w.said({"t": "tile", "item": item, "x": fixed(x), "y": fixed(-5.5), "n": 1, "st": 5})
        again = w.said({"t": "tile", "item": item, "x": fixed(x), "y": fixed(-5.5), "n": 1, "st": 5})
        w.said({"t": "tile", "item": item, "x": fixed(x), "y": fixed(-5.5), "n": 1, "st": 6})
        live_lib.report(texts(said) == [want] and not again, name, f"{texts(said)}, again in the same drag {texts(again)}")


def check_lava(w):
    w.lua('main.clear() main.insert({ name = "iron-plate", count = 10 })')
    ground = 'rcon.print(main.get_item_count("iron-plate") .. " " .. #s.find_entities_filtered({ type = "item-entity" }))'
    msgs = w.send({"t": "drop", "item": "iron-plate", "x": fixed(5.5), "y": fixed(-5.5)})
    burnt = w.lua(ground)
    w.send({"t": "drop", "item": "iron-plate", "x": fixed(0.5), "y": fixed(3.5)})
    lying = w.lua(ground)
    puffs = [m for m in msgs if m.get("t") == "esnd" and m.get("c") == "bd"]
    live_lib.report(burnt == "9 0" and lying == "8 1" and len(puffs) == 1, "an item dropped on lava is gone, on concrete it lies",
                    f"held and lying after lava {burnt}, after concrete {lying}, puffs {len(puffs)}")


def check_pad(w):
    """A chest a landing pad sees, 6 chunks from the character, opened from the remote view."""
    at = json.loads(w.lua(
        's.request_to_generate_chunks({ 320, 0 }, 7) s.force_generate_chunk_requests() f.chart(s, { { 150, -160 }, { 540, 160 } }) '
        'for _, e in pairs(s.find_entities_filtered({ name = "cargo-landing-pad" })) do e.destroy({ raise_destroy = true }) end '
        'local out = {} for k, x in pairs({ near = 320 + 4 * 32 + 8.5, far = 320 + 5 * 32 + 8.5 }) do '
        's.set_tiles({ { name = "concrete", position = { x, 8 } } }) '
        'for _, o in pairs(s.find_entities_filtered({ position = { x, 8.5 }, radius = 2 })) do o.destroy() end '
        'local e = s.create_entity({ name = "wooden-chest", position = { x, 8.5 }, force = f }) out[k] = { e.unit_number, x } end '
        "rcon.print(helpers.table_to_json(out))"))

    def opens(k):
        msgs = w.send({"t": "open", "u": at[k][0], "p": w.client.proto_id("wooden-chest"), "x": fixed(at[k][1]), "y": fixed(8.5), "rv": 1}, 0.5)
        w.send({"t": "close"}, 0.1)
        return any(m.get("t") == "gui" and m.get("u") == at[k][0] and not m.get("closed") for m in msgs)

    w.send({"t": "mtr"}, 1.0)
    before = opens("near")
    w.lua('local t = {} for x = 316, 327 do for y = -4, 7 do t[#t + 1] = { name = "concrete", position = { x, y } } end end s.set_tiles(t) '
          'for _, o in pairs(s.find_entities_filtered({ area = { { 315, -5 }, { 329, 9 } } })) do o.destroy() end '
          's.create_entity({ name = "cargo-landing-pad", position = { 322, 2 }, force = f, raise_built = true })')
    msgs = w.send({"t": "mtr"}, 1.5)
    cov = [m.get("cov") for m in msgs if m.get("t") == "mtr" and "cov" in m]
    after, far = opens("near"), opens("far")
    live_lib.report(not before and after and not far, "a lone landing pad opens the remote view 4 chunks round it, not 5",
                    f"without it {before}, 4 chunks off {after}, 5 off {far}; cov {cov[-1:]}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mod-dir", type=pathlib.Path, default=scratch_server.DEFAULT_MOD_DIR)
    ap.add_argument("--port", type=int, default=34530, help="first of the four ports it uses")
    args = ap.parse_args()
    server = scratch_server.ScratchServer(udp_port=args.port, game_port=args.port + 1, rcon_port=args.port + 2,
                                          mod_dir=args.mod_dir, seed=7)
    try:
        server.start(wait_timeout=90)
        world = World(server, live_lib.Client(args.port, args.port + 3))
        server.rcon("/silent-command rcon.print(1)")  # (the first one only warns)
        world.client.pump(15, until=lambda m: m.get("t") == "ready", every=(1.0, world.hello))
        world.lua(SETUP)
        world.client.pump(1.0, every=(1.0, world.hello))
        for check in (check_mining, check_kinds, check_reach, check_seat, check_other_seat, check_words, check_lava, check_pad):
            try:
                check(world)
            except (RuntimeError, ValueError, StopIteration) as e:
                live_lib.report(False, check.__name__, repr(e)[:400])
        live_lib.report(not world.client.invalid, "every message keeps to the protocol", str(world.client.invalid[:3]))
        status = server.rcon("/f3d-status")
        live_lib.report("ERROR: step" not in status, "no step of the bridge failed",
                        " | ".join(line for line in status.splitlines() if "ERROR: step" in line)[:500])
    finally:
        server.cleanup()
    print(f"{sum(live_lib.results)} of {len(live_lib.results)} passed")
    return 0 if all(live_lib.results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
