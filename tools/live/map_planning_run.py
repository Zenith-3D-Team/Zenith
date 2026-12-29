#!/usr/bin/env python3
"""Planning on the 2D map against the real game (Nauvis map-planning), on a scratch server of its own, about a minute:

    python tools/live/map_planning_run.py [--udp 37260 --game 37261 --rcon 37262 --client 37263]

A made-up forest far from the character is marked by one `decon` with a surface (`si`), in slices (area_jobs.lua), and
compared with what Factorio's own planner marks in the same area in one call: entities, and tiles in its "normal" tile
selection, with and without anything else in the area. Then its undo; the slowest tick of a drag over 1,000 x 1,000 bare
tiles, over crowded chunks (600 trees each), of an upgrade and of a copy; a ghost out of reach and its undo, one on
another planet; and the fog of war with a real radar, a copy of paved ground across the edge of what it sees too. What the game says of
its copy tools and the fog is printed (Factorio's own Ctrl+C there needs a window: area_jobs.lua "Copying and the fog").
Ticks are timed at full speed: at most LIMIT_MS each."""
from __future__ import annotations

import argparse
import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

import rcon  # noqa: E402
from live import live_lib  # noqa: E402
from live.live_lib import mod_lua, of_type, report  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

X, Y, SIDE = 1024, 1024, 320  # the plot: 10 x 10 chunks, a corner of each on a chunk's corner
LIMIT_MS = 16.0
AREA = f"{{ {{ {X}, {Y} }}, {{ {X + SIDE}, {Y + SIDE} }} }}"

SETUP = f"""
local s, f = game.surfaces[1], storage.f3d.puppet.force
s.request_to_generate_chunks({{ {X + SIDE // 2}, {Y + SIDE // 2} }}, {SIDE // 64 + 2}) s.force_generate_chunk_requests()
for _, e in pairs(s.find_entities_filtered({{ area = {AREA} }})) do e.destroy() end
local tiles = {{}}
for x = {X}, {X + SIDE - 1} do for y = {Y}, {Y + SIDE - 1} do
  tiles[#tiles + 1] = {{ name = (x < {X + 64} and y < {Y + 128}) and "stone-path" or "grass-1", position = {{ x, y }} }}
end end
s.set_tiles(tiles)
for x = {X + 1}, {X + SIDE - 2}, 5 do for y = {Y + 129}, {Y + SIDE - 2}, 5 do s.create_entity({{ name = "tree-01", position = {{ x + 0.5, y + 0.5 }} }}) end end
local function add(x0, y0, name, n, step) for i = 0, n - 1 do
  s.create_entity({{ name = name, position = {{ x0 + 0.5 + (i % 30) * step, y0 + 0.5 + math.floor(i / 30) * step }}, force = name == "transport-belt" and f or "neutral" }})
end end
add({X + 160}, {Y}, "tree-01", 600, 1) add({X + 192}, {Y}, "tree-01", 600, 1) add({X + 160}, {Y + 32}, "tree-01", 600, 1)
for i = 0, 3 do add({X + 256}, {Y + 32 * i}, "transport-belt", 600, 1) end
for i = 0, 9 do s.create_entity({{ name = "assembling-machine-1", position = {{ {X} + 32 * i, {Y + 160} }}, force = f }}) end
storage.f3d.explored = storage.f3d.explored or {{}}
storage.f3d.explored[1] = storage.f3d.explored[1] or {{}}
for cx = {X // 32}, {(X + SIDE) // 32 - 1} do
  storage.f3d.explored[1][cx] = storage.f3d.explored[1][cx] or {{}}
  for cy = {Y // 32}, {(Y + SIDE) // 32 - 1} do storage.f3d.explored[1][cx][cy] = true end
end
rcon.print(s.count_entities_filtered({{ area = {AREA}, type = "tree" }}))
"""

COUNT = """
local s, f = game.surfaces[1], storage.f3d.puppet.force
local e = s.count_entities_filtered({ area = BOX, to_be_deconstructed = true })
local t = 0
for _, tile in pairs(s.find_tiles_filtered({ area = BOX, name = "stone-path" })) do if tile.to_be_deconstructed(f) then t = t + 1 end end
rcon.print(e .. " " .. t)
"""

ONE_CALL = """
local s, f = game.surfaces[1], storage.f3d.puppet.force
WAY
"""


def lua(code, **words):
    for k, v in words.items():
        code = code.replace(k, v)
    return mod_lua(code.replace(chr(10), " "))


def box(x1, y1, x2, y2):
    return f"{{ {{ {x1}, {y1} }}, {{ {x2}, {y2} }} }}"


def cmd(x1, y1, x2, y2, **more):
    return {"t": "decon", "i": 0, "cancel": 0, "si": 1, "x1": x1 * 256, "y1": y1 * 256, "x2": x2 * 256, "y2": y2 * 256, **more}


# What the bridge takes for seen, while the plots are out of everybody's sight: everything (area_jobs.lua asks map.lua).
SEE_ALL = """
for _, m in pairs(package.loaded) do if type(m) == "table" and rawget(m, "in_view") and rawget(m, "radars_known") then
  if ON then F3D_SIGHT = F3D_SIGHT or m.in_view m.in_view = function() return true end
  elseif F3D_SIGHT then m.in_view = F3D_SIGHT end
  rcon.print("found") return
end end rcon.print("no map module")
"""


def run_until_done(c, hello, limit=60.0):
    """Waits for the work to end, the game at full speed: (its messages, seconds, game ticks, the slowest tick, ms).
    Every answer over RCON is one tick or two after the last, so the time between them is what those ticks took."""
    mod_lua("game.speed = 1000")
    ask = "rcon.print((storage.f3d.area_jobs and #storage.f3d.area_jobs or 0) .. ' ' .. game.tick)"
    msgs, t0, worst = [], time.time(), 0.0
    start = tick = int(mod_lua(ask).split()[1])
    seen, polls = time.perf_counter(), 0
    while time.time() - t0 < limit:
        left, now = (int(v) for v in mod_lua(ask).split())
        at = time.perf_counter()
        if now > tick:
            worst = max(worst, (at - seen) / (now - tick) * 1000.0)
            tick, seen = now, at
        if left == 0:
            break
        polls += 1
        if polls % 40 == 0:  # (this stretch isn't timed: it is this script's own)
            msgs += c.pump(0.005, every=hello)
            tick, seen = int(mod_lua(ask).split()[1]), time.perf_counter()
    seconds, ticks = time.time() - t0, tick - start
    mod_lua("game.speed = 1")
    return msgs + c.pump(0.5, every=hello), seconds, ticks, worst


def main():
    ap = argparse.ArgumentParser()
    for name, port in (("udp", 37260), ("game", 37261), ("rcon", 37262), ("client", 37263)):
        ap.add_argument("--" + name, type=int, default=port)
    a = ap.parse_args()
    with ScratchServer(udp_port=a.udp, game_port=a.game, rcon_port=a.rcon) as server:
        rcon.PORT, rcon.PASSWORD = a.rcon, server.rcon_password
        c = live_lib.Client(a.udp, a.client)
        hello = (1.0, {"t": "hello", "v": 1, "sid": c.sid, "w": 1, "ha": 1})
        first = c.pump(30, until=lambda m: m.get("t") == "ready", every=hello)
        report(of_type(first, "welcome") and of_type(first, "welcome")[0].get("psi") == 1, "the welcome has psi")
        c.pump(1, every=hello)
        trees = int(lua(SETUP))
        report(lua(SEE_ALL, ON="true") == "found", "the plots are taken for seen")
        idle = run_until_done(c, hello, limit=0.0)
        base = []
        for _ in range(200):
            t = time.perf_counter()
            mod_lua("rcon.print(1)")
            base.append((time.perf_counter() - t) * 1000.0)
        print(f"INFO an answer over RCON takes {sorted(base)[100]:.1f} ms, at most {max(base):.1f} ms, at normal speed ({idle[2]} ticks waited)")
        print(f"INFO {trees} trees, 10 assemblers, {64 * 128} tiles of path on {SIDE} x {SIDE} tiles")
        whole, paved = (X, Y, X + SIDE, Y + SIDE), (X, Y, X + 64, Y + 128)
        for what, spot in (("a forest beside a paved yard", whole), ("a paved yard alone", paved)):
            b = box(*spot)
            truth = {}
            ways = {"a new planner": "local i = game.create_inventory(1) i[1].set_stack({ name = 'deconstruction-planner', count = 1 }) "
                                     f"i[1].deconstruct_area({{ surface = s, force = f, area = {b} }}) i.destroy()",
                    "no planner": f"s.deconstruct_area({{ force = f, area = {b} }})"}
            for way, code in ways.items():
                lua(ONE_CALL, WAY=code)
                truth[way] = lua(COUNT, BOX=b)
                lua(ONE_CALL, WAY=f"s.cancel_deconstruct_area({{ force = f, area = {b} }}) for _, t in pairs(s.find_tiles_filtered({{ area = {b}, "
                    "name = 'stone-path' })) do t.cancel_deconstruction(f) end")
            print(f"INFO {what}: Factorio in one call marks (entities, tiles) {truth}; left after cancelling {lua(COUNT, BOX=b)}")
            c.pump(1, every=hello)
            c.send(cmd(*spot))
            msgs, seconds, ticks, worst = run_until_done(c, hello)
            ours = lua(COUNT, BOX=b)
            hist = of_type(msgs, "hist")
            print(f"INFO ours: {ours} in {seconds:.1f} s, {ticks} ticks, slowest {worst:.0f} ms a tick; hist {hist[-1:]}")
            report(ours == truth["no planner"], f"{what}: marked as Factorio's own shortcut marks it", f"{ours} against {truth}")
            report(worst <= LIMIT_MS, f"{what}: no tick over {LIMIT_MS:.0f} ms", f"{worst:.1f} ms")
            report(len({h['h'] for h in hist}) == 1 and hist[-1]["n"] == sum(int(v) for v in ours.split()), f"{what}: one undo of all of it", str(hist))
            if hist:
                c.send({"t": "undo", "h": hist[-1]["h"]})
                _, seconds, ticks, worst = run_until_done(c, hello)
                report(lua(COUNT, BOX=b) == "0 0", f"{what}: undo takes it all back", lua(COUNT, BOX=b))
                report(worst <= LIMIT_MS, f"{what}: its undo, no tick over {LIMIT_MS:.0f} ms", f"{worst:.1f} ms, {ticks} ticks")
        for what, spot in (("a drag over 1,000 x 1,000 bare tiles", (X + 2000, Y, X + 3000, Y + 1000)),
                           ("three crowded chunks, 600 trees each", (X + 160, Y, X + 224, Y + 64))):
            if what.startswith("a drag"):
                lua("local s = game.surfaces[1] s.request_to_generate_chunks({ XC, YC }, 17) s.force_generate_chunk_requests() "
                    "for _, e in pairs(s.find_entities_filtered({ area = BOX })) do e.destroy() end "
                    "storage.f3d.explored[1] = storage.f3d.explored[1] or {} rcon.print(1)",
                    XC=str(X + 2500), YC=str(Y + 500), BOX=box(*spot))
                c.pump(2, every=hello)
            c.send(cmd(*spot))
            msgs, seconds, ticks, worst = run_until_done(c, hello)
            print(f"INFO {what}: {lua(COUNT, BOX=box(*spot))} in {seconds:.1f} s, {ticks} ticks")
            report(ticks > 1 and worst <= LIMIT_MS, f"{what}: no tick over {LIMIT_MS:.0f} ms", f"{worst:.1f} ms")
            c.send({**cmd(*spot), "cancel": 1})
            run_until_done(c, hello)
        belts = (X + 250, Y, X + 300, Y + 128)
        slot = lua("local st = storage.f3d.puppet.get_main_inventory() local s, i = st.find_empty_stack() "
                   "s.set_stack({ name = 'upgrade-planner', count = 1 }) rcon.print(i)")
        c.send({**cmd(*belts), "t": "upgrade", "i": int(slot)})
        msgs, seconds, ticks, worst = run_until_done(c, hello)
        n = lua("rcon.print(game.surfaces[1].count_entities_filtered({ area = BOX, to_be_upgraded = true }))", BOX=box(*belts))
        report(n == "2400" and of_type(msgs, "hist")[-1:] and of_type(msgs, "hist")[-1]["n"] == 2400, "2,400 belts marked for upgrade, one undo", n)
        report(worst <= LIMIT_MS, f"the upgrade: no tick over {LIMIT_MS:.0f} ms", f"{worst:.1f} ms, {ticks} ticks")
        area = {k: v for k, v in cmd(*belts).items() if k in ("x1", "y1", "x2", "y2", "si")}
        c.send({"t": "copy", "cut": 0, "bp": 0, **area})
        msgs, seconds, ticks, worst = run_until_done(c, hello)
        rows = [r for m in of_type(msgs, "clip") for r in m["l"]]
        whole_bp = lua("rcon.print(storage.f3d.clipboard[1].get_blueprint_entity_count())")
        report(len(rows) == 2400 and whole_bp == "2400" and len({(r[1], r[2]) for r in rows}) == 2400,
               "2,400 belts copied: the client's rows and the blueprint agree", f"{len(rows)} {whole_bp}")
        report(worst <= LIMIT_MS, f"the copy: no tick over {LIMIT_MS:.0f} ms", f"{worst:.1f} ms, {ticks} ticks")
        # A ghost over a corner of four chunks: once upgraded, not once for each.
        lua("game.surfaces[1].create_entity({ name = 'entity-ghost', inner_name = 'assembling-machine-1', position = { PX, PY }, force = storage.f3d.puppet.force }) rcon.print(1)",
            PX=str(X + 128 + 0.5), PY=str(Y + 32 + 0.5))
        c.send({**cmd(X + 90, Y, X + 159, Y + 100), "t": "upgrade", "i": int(slot)})
        run_until_done(c, hello)
        n = lua("local e = game.surfaces[1].find_entities_filtered({ area = BOX, type = 'entity-ghost' })[1] rcon.print(e and e.ghost_name or 'none') if e then e.destroy() end",
                BOX=box(X + 126, Y + 30, X + 131, Y + 35))
        report(n == "assembling-machine-2", "a ghost on four chunks is upgraded once", n)
        ghosts = f"rcon.print(#game.surfaces[1].find_entities_filtered({{ area = {box(X + 200, Y, X + 260, Y + 60)}, type = 'entity-ghost' }}))"
        c.send({"t": "build", "item": "wooden-chest", "x": (X + 210) * 256 + 128, "y": (Y + 10) * 256 + 128, "d": 0, "si": 1, "st": 5})
        got = c.pump(1, every=hello)
        report(mod_lua(ghosts) == "1" and of_type(got, "hist"), "a chest from the map is a ghost, far out of reach, and undo knows it",
               f"{mod_lua(ghosts)} {of_type(got, 'hist')} {of_type(got, 'msg')}")
        for h in of_type(got, "hist"):
            c.send({"t": "undo", "h": h["h"]})
            c.pump(0.5, every=hello)
            gone = mod_lua(ghosts)
            c.send({"t": "redo", "h": h["h"]})
            c.pump(0.5, every=hello)
            at = mod_lua(f"local e = game.surfaces[1].find_entities_filtered({{ area = {box(X + 200, Y, X + 260, Y + 60)}, type = 'entity-ghost' }})[1] "
                         "rcon.print(e and e.position.x .. ' ' .. e.position.y or 'none')")
            report(gone == "0" and at == f"{X + 210.5} {Y + 10.5}", "undo takes the ghost away, redo puts it back in its place", f"{gone}, {at}")
        there = mod_lua("local p = game.planets and game.planets.vulcanus local s = p and p.create_surface() if not s then rcon.print('none') return end "
                        "s.request_to_generate_chunks({ 0, 0 }, 2) s.force_generate_chunk_requests() "
                        "local t = {} for x = 0, 9 do for y = 0, 9 do t[#t + 1] = { name = 'volcanic-ash-flats', position = { x, y } } end end s.set_tiles(t) "
                        "for _, e in pairs(s.find_entities_filtered({ area = { { 0, 0 }, { 10, 10 } } })) do e.destroy() end "
                        "storage.f3d.explored[s.index] = { [0] = { [0] = true } } rcon.print(s.index)")
        if there == "none":
            print("NOT RUN: no other planet (no Space Age)")
        else:
            c.send({"t": "build", "item": "stone-furnace", "x": 5 * 256, "y": 5 * 256, "d": 0, "si": int(there)})
            got = c.pump(1, every=hello)
            n = mod_lua(f"rcon.print(#game.surfaces[{there}].find_entities_filtered({{ type = 'entity-ghost' }}) .. ' ' .. #game.surfaces[1].find_entities_filtered({{ type = 'entity-ghost', ghost_name = 'stone-furnace' }}))")
            report(n == "1 0", "another planet's map: the ghost is there, not here", f"{n} {of_type(got, 'msg')}")
        # The fog of war as it is: nobody sees the forest, until a radar with power stands there.
        lua(SEE_ALL, ON="false")
        c.pump(1, every=hello)
        lot = (X + 100, Y + 200, X + 110, Y + 210)
        c.send(cmd(*lot))
        got = c.pump(1.5, every=hello)
        report(any("fog of war" in m["text"] for m in of_type(got, "msg")) and lua(COUNT, BOX=box(*lot)).startswith("0 "),
               "charted, but nobody looks there: nothing is marked, and why", str(of_type(got, "msg")))
        lua("local s, f = game.surfaces[1], storage.f3d.puppet.force "
            "for _, w in pairs({ { 'electric-energy-interface', 4, 0 }, { 'substation', 0, 0 }, { 'radar', -4, 0 } }) do "
            "s.create_entity({ name = w[1], position = { PX + w[2], PY + w[3] }, force = f, raise_built = true }) end rcon.print(1)",
            PX=str(X + 140), PY=str(Y + 100))
        c.pump(3, every=hello)
        c.send(cmd(*lot))
        got = c.pump(1.5, every=hello)
        report(not lua(COUNT, BOX=box(*lot)).startswith("0 "), "with a radar at work there the same drag marks", f"{lua(COUNT, BOX=box(*lot))} {of_type(got, 'msg')}")
        # The radar (chunk 36) sees 3 chunks round it: the yard's paving from x = 1056 on, not the column before.
        edge = X + 32
        lua("local s, f = game.surfaces[1], storage.f3d.puppet.force for _, dx in pairs({ -5.5, 2.5, 4.5 }) do "
            "s.create_entity({ name = 'wooden-chest', position = { EX + dx, PY + 0.5 }, force = f, raise_built = true }) end rcon.print(1)",
            EX=str(edge), PY=str(Y + 5))
        c.send({"t": "copy", "cut": 0, "bp": 0, "si": 1, "x1": (edge - 10) * 256, "y1": Y * 256, "x2": (edge + 10) * 256, "y2": (Y + 10) * 256})
        got = c.pump(2, every=hello)
        n = lua("local b = storage.f3d.clipboard[1] if not (b.valid_for_read and b.is_blueprint_setup()) then rcon.print('none') return end "
                "local e, t = b.get_blueprint_entities() or {}, b.get_blueprint_tiles() or {} local ex, tx = 1e9, 1e9 "
                "for _, v in pairs(e) do ex = math.min(ex, v.position.x) end for _, v in pairs(t) do tx = math.min(tx, v.position.x) end "
                "rcon.print(#e .. ' ' .. (ex - tx))")
        tiles = lua("rcon.print(#(storage.f3d.clipboard[1].get_blueprint_tiles() or {}))")
        report(n == "2 2.5" if tiles != "0" else n.startswith("2 "), "a copy across the fog's edge holds what is in sight, chests and paving as they lie",
               f"{n} (chests, the first one's middle from the paving's edge), {tiles} tiles, {of_type(got, 'msg')}")
        if tiles == "0":
            print("INFO the game copies no paving where there is anything else: its place beside the chests wasn't shown")
        flags = mod_lua("local out = {} for _, n in pairs({ 'copy-paste-tool', 'cut-paste-tool', 'blueprint', 'deconstruction-planner', 'upgrade-planner' }) do "
                        "local p = prototypes.item[n] out[#out + 1] = n .. '=' .. tostring(p and p.skip_fog_of_war) end rcon.print(table.concat(out, ' '))")
        print(f"INFO tools that skip the fog of war, by the game's own word: {flags}. If the copy tools say false, copying is likely free over charted "
              "land: look in a window (Factorio alone, M, Ctrl+C over charted land out of sight), and see area_jobs.lua \"Copying and the fog\"")
        c.send(cmd(X + 4000, Y, X + 4300, Y + 300))
        got = c.pump(1, every=hello)
        report(any("uncharted" in m["text"] for m in of_type(got, "msg")), "land nobody has charted is refused", str(of_type(got, "msg")))
        live_lib.report_step_errors()
        report(not c.invalid, "every message as docs/PROTOCOL.md says", str(c.invalid[:3]))
    return 0 if all(live_lib.results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
