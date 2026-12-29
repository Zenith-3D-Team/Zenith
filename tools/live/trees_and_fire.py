#!/usr/bin/env python3
"""Each tree's own look (`tv`) and trees on fire, against real Factorio without a window.

    python tools/live/trees_and_fire.py --port-base 37140 [--only looks|cost|pollution|fire]

Its own scratch server (tools/scratch_server.py). looks: from which number the game counts pictures, colours and
stages, and every tree's `tv` against the tree. cost: a chunk of 1,000 trees read without and with `tv`, by the game's
own clock. pollution: a polluted wood, what the client is told against the trees, near and past the nearest 81 chunks. fire: a wood as in the review's
picture `fire-3`: when each fire comes and goes, and its tree's stage, health and death, against what the client is told.
Exit code 1 when a check fails."""
from __future__ import annotations

import argparse
import json
import pathlib
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE))
import live_lib  # noqa: E402
import rcon  # noqa: E402
import scratch_server  # noqa: E402

FIELD = ("local s = game.surfaces[1] s.request_to_generate_chunks({0, 0}, 4) s.force_generate_chunk_requests() s.peaceful_mode = true "
         "for _, e in pairs(s.find_entities_filtered({ area = {{-96, -96}, {96, 96}} })) do if e.type ~= 'character' then e.destroy() end end "
         "local t = {} for y = -72, 72 do for x = -72, 72 do t[#t + 1] = { name = 'grass-1', position = {x, y} } end end s.set_tiles(t, true, true, true, false) rcon.print('ok')")
CLEAR = "for _, e in pairs(game.surfaces[1].find_entities_filtered({ type = { 'tree', 'fire', 'corpse' } })) do e.destroy() end "
# Every tree as "x,y name variation colour stage grey", the last two as shares of their most in fifteenths.
TREES = ("local o = {} for _, e in pairs(game.surfaces[1].find_entities_filtered({ type = 'tree', area = %s })) do "
         "local f = function(v, m) return math.floor((v - B) * 15 / math.max(m - B, 1) + 0.5) end "
         "local B0, n = nil, e.prototype.tree_color_count B = n and n > 0 and e.tree_color_index_max - n + 1 or 0 "
         "o[#o + 1] = n and n > 0 and table.concat({ math.floor(e.position.x * 256 + 0.5), math.floor(e.position.y * 256 + 0.5), e.graphics_variation - 1, "
         "e.tree_color_index - B, f(e.tree_stage_index, e.tree_stage_index_max), f(e.tree_gray_stage_index, e.tree_gray_stage_index_max) }, ',') or nil end rcon.print(table.concat(o, ';'))")


def lua(code):
    return rcon.mod_lua(code, timeout=30.0)


class Trees:
    """What the client is told of the trees: place -> tv."""

    def __init__(self, c):
        self.c, self.tv, self.said, self.told, self.chunks = c, {}, [], [], 0

    def run(self, seconds):
        msgs = self.c.pump(seconds, every=(1.0, self.c.hello))
        kinds = {i for i, (_, t) in self.c.protos.items() if t == "tree"}
        for m in msgs:
            t = m.get("t")
            if t == "chunk" and "same" not in m:
                self.tv = {p: v for p, v in self.tv.items() if (p[0] // 8192, p[1] // 8192) != (m["cx"], m["cy"])}
            for r in m["e"] if t == "ents" else [m["e"]] if t in ("add", "upd") else []:
                if r[1] in kinds:
                    self.tv[(r[2], r[3])] = (r[5] if len(r) > 5 else {}).get("tv")
                    if t == "upd":
                        self.said.append((r[2], r[3], self.tv[(r[2], r[3])]))
            if t == "tv":
                self.told.append(m)
                states = {(m["cx"] * 8192 + x, m["cy"] * 8192 + y): v for x, y, v in zip(*[iter(m["l"])] * 3)}
                for p, v in self.tv.items():
                    if (p[0] // 8192, p[1] // 8192) == (m["cx"], m["cy"]) and v is not None and m["b"] >> (p[1] % 8192 // 1024) & 1:
                        self.tv[p] = v & 8191 | states.get(p, 0) << 13
            if t == "chunk":
                self.chunks += 1
            if t == "del" and m.get("p") in kinds:
                self.tv.pop((m["x"], m["y"]), None)
        return msgs


def truth(area="{{-64, -64}, {64, 64}}"):
    text = lua("local B " + TREES % area)
    rows = [tuple(int(v) for v in r.split(",")) for r in text.split(";") if r]
    return {(r[0], r[1]): r[2:] for r in rows}


def parts(tv):
    return None if tv is None else (tv & 31, tv >> 5 & 255, tv >> 13 & 15, tv >> 17 & 15)


def looks(w):
    lua(CLEAR + "for i = 1, 9 do for v = 0, 7 do game.surfaces[1].create_entity({ name = 'tree-0' .. i, position = { -20 + i * 3, -20 + v * 3 } }) end end "
        "for _, n in ipairs({ 'dead-tree-desert', 'dry-tree', 'dead-grey-trunk' }) do game.surfaces[1].create_entity({ name = n, position = { 20, _ * 3 } }) end")
    print("    a fresh tree:", lua(
        "local o = {} for i = 1, 9 do local e = game.surfaces[1].find_entities_filtered({ name = 'tree-0' .. i, limit = 1 })[1] "
        "o[#o + 1] = e.name .. ' colours ' .. tostring(e.prototype.tree_color_count) .. ' index ' .. e.tree_color_index .. ' of ' .. e.tree_color_index_max "
        ".. ', stage ' .. e.tree_stage_index .. ' of ' .. e.tree_stage_index_max .. ', grey ' .. e.tree_gray_stage_index .. ' of ' .. e.tree_gray_stage_index_max .. ', picture ' .. e.graphics_variation end "
        "rcon.print(table.concat(o, '; '))"))
    print("    the least a stage, a grey and a colour can be written:", lua(
        "local e = game.surfaces[1].find_entities_filtered({ name = 'tree-01', limit = 1 })[1] local o = {} "
        "for _, k in ipairs({ 'tree_stage_index', 'tree_gray_stage_index', 'tree_color_index', 'graphics_variation' }) do local was = e[k] "
        "for v = 0, 5 do local ok = pcall(function() e[k] = v end) o[#o + 1] = k .. '=' .. v .. ' ' .. (ok and tostring(e[k]) or 'refused') end e[k] = was end rcon.print(table.concat(o, '; '))"))
    print("    dead trees:", lua(
        "local o = {} for _, n in ipairs({ 'dead-tree-desert', 'dry-tree' }) do local e = game.surfaces[1].find_entities_filtered({ name = n, limit = 1 })[1] "
        "local ok, v = pcall(function() return e.tree_color_index end) o[#o + 1] = n .. ' colours ' .. tostring(e.prototype.tree_color_count) .. ', index ' .. tostring(v) end rcon.print(table.concat(o, '; '))"))
    w.run(4)
    game = truth()
    got = {p: parts(v) for p, v in w.tv.items()}
    wrong = [(p, v, got.get(p)) for p, v in game.items() if got.get(p) != v]
    live_lib.report(len(game) == 72 and not wrong, "every tree's tv is the tree's own picture, colour, leaves and grey", f"{len(game)} trees, {len(wrong)} wrong: {wrong[:3]}")
    live_lib.report(sum(1 for v in w.tv.values() if v is None) == 3, "dead trees have none")
    # A stage of each, set by hand.
    lua("for i, e in pairs(game.surfaces[1].find_entities_filtered({ name = 'tree-05' })) do pcall(function() e.tree_stage_index = i % 4 + 1 e.tree_gray_stage_index = math.floor(i / 2) + 1 end) end "
        "for i = -1, 0 do for j = -1, 0 do game.surfaces[1].set_pollution({ i * 32 + 16, j * 32 + 16 }, 200) end end storage.f3d.tree_rest = nil")
    w.run(12)
    game = truth()
    got = {p: parts(v) for p, v in w.tv.items()}
    wrong = [(p, v, got.get(p)) for p, v in game.items() if got.get(p) != v]
    sick = sum(1 for v in game.values() if v[2] or v[3])
    live_lib.report(sick >= 5 and not wrong, "after some lost leaves and greyed: told so", f"{sick} not whole, {len(wrong)} wrong: {wrong[:3]}")
    lua("game.surfaces[1].clear_pollution()")


def cost(w):
    lua(CLEAR + "for i = 0, 999 do game.surfaces[1].create_entity({ name = 'tree-0' .. (i % 9 + 1), position = { 0.5 + i % 32, 0.5 + math.floor(i / 32) } }) end")
    for on in ("false", "true", "false", "true"):
        ms = lua("local s, world = storage.f3d, package.loaded['__factorio-3d-bridge__/scripts/world.lua'] local was = s.client.tv s.client.tv = " + on +
                 " local l = game.surfaces[1].find_entities_filtered({ type = 'tree', area = {{0, 0}, {32, 32}} }) local p = helpers.create_profiler(true) p.restart() "
                 "for _ = 1, 10 do for i = 1, #l do world.record(l[i]) end end p.stop() p.divide(10) s.client.tv = was rcon.print({ '', #l, ' trees: ', p })")
        print(f"    the records of a chunk, tv {on}: {ms}")
    print("    a look at 64 of them:", lua(
        "local looks = package.loaded['__factorio-3d-bridge__/scripts/tree_looks.lua'] local s = game.surfaces[1] local p = helpers.create_profiler(true) p.restart() "
        "for _ = 1, 40 do local sums = {} for _, e in pairs(s.find_entities_filtered({ type = 'tree', area = {{0, 0}, {32, 2}} })) do local p = e.position looks.add(sums, looks.state(e) or 0, p.x * 256, p.y * 256) end end "
        "p.stop() p.divide(40) rcon.print({ '', p })"))


def pollution(w):
    lua(CLEAR + "for i = 0, 143 do game.surfaces[1].create_entity({ name = 'tree-0' .. (i % 9 + 1), position = { -30 + (i % 12) * 2.5, -30 + math.floor(i / 12) * 2.5 } }) end "
        "game.speed = 8")
    w.told.clear()
    w.chunks, t0 = 0, int(lua("rcon.print(game.tick)"))
    for _ in range(12):
        lua("game.surfaces[1].set_pollution({ -16, -16 }, 5000)")
        w.run(1.0)
    lua("game.speed = 1")
    lua("storage.f3d.tree_rest = nil")
    w.run(12)
    game = truth()
    wrong = [p for p, v in game.items() if parts(w.tv.get(p)) != v]
    sick = [v for v in game.values() if v[2] or v[3]]
    print("    how sick they got (leaves lost, grey in fifteenths -> trees):", {k: sum(1 for v in sick if v[2:] == k) for k in sorted({v[2:] for v in sick})})
    hours = (int(lua("rcon.print(game.tick)")) - t0) / 216000
    size = sum(len(json.dumps(m, separators=(",", ":"))) for m in w.told)
    print(f"    in {hours * 60:.1f} minutes of the game: {len(w.told)} `tv` messages, {size} bytes ({len(w.told) / hours:.0f} and {size / hours / 1e6:.2f} MB an hour), {w.chunks} chunks sent")
    live_lib.report(len(w.told) / hours <= 1900, "at most 1,800 messages an hour")
    live_lib.report(bool(sick) and len(wrong) <= len(game) // 20, "a polluted wood: the client knows what the game's trees look like", f"{len(sick)} of {len(game)} sick, {len(wrong)} not told right")
    lua("game.surfaces[1].clear_pollution()")
    # A wood in the last chunk of a view of 11 x 11, as pollution would leave it.
    c = w.c
    lua("local s = game.surfaces[1] s.request_to_generate_chunks({ 176, 176 }, 1) s.force_generate_chunk_requests() for _, e in pairs(s.find_entities_filtered({ type = 'tree', area = {{160, 160}, {192, 192}} })) do e.destroy() end "
        "for i = 0, 99 do s.create_entity({ name = 'tree-02', position = { 161.5 + (i % 10) * 3, 161.5 + math.floor(i / 10) * 3 } }) end")
    c.send({"t": "sub", "c": [[x, y] for x in range(-5, 6) for y in range(-5, 6)]})
    w.run(15)
    lua("local s = game.surfaces[1] s.set_pollution({ 176, 176 }, 300) for i, e in pairs(s.find_entities_filtered({ type = 'tree', area = {{160, 160}, {192, 192}} })) do if i % 3 == 0 then e.tree_stage_index = e.tree_stage_index_max end end")
    lua("storage.f3d.tree_rest = nil")
    w.run(25)
    far = truth("{{160, 160}, {192, 192}}")
    wrong = [p for p, v in far.items() if parts(w.tv.get(p)) != v]
    live_lib.report(len(far) == 100 and len(wrong) <= 5, "a wood far off: told too", f"{len(far)} trees, {len(wrong)} wrong")
    lua("game.surfaces[1].clear_pollution()")
    c.send({"t": "sub", "c": [[x, y] for x in range(-2, 2) for y in range(-2, 2)]})


def fire(w):
    lua(CLEAR + "for i = -5, 5 do for j = -3, 3 do game.surfaces[1].create_entity({ name = 'tree-0' .. (1 + (i + j + 20) % 5), position = { i * 2.5, j * 2.5 } }) end end")
    w.run(3)
    w.said.clear()
    lua("for i = -2, 2 do game.surfaces[1].create_entity({ name = 'fire-flame', position = { i * 4, 0 }, initial_ground_flame_count = 20 }) end")
    t0 = int(lua("rcon.print(game.tick)"))
    seen, trees = {}, {}
    code = ("local o, t = {}, game.tick for _, e in pairs(game.surfaces[1].find_entities_filtered({ type = 'fire' })) do o[#o + 1] = 'F,' .. script.register_on_object_destroyed(e) .. ',' .. e.name .. ',' .. e.position.x .. ',' .. e.position.y end "
            "for _, e in pairs(game.surfaces[1].find_entities_filtered({ type = 'tree' })) do o[#o + 1] = 'T,' .. e.position.x .. ',' .. e.position.y .. ',' .. e.tree_stage_index .. ',' .. e.tree_gray_stage_index .. ',' .. string.format('%.1f', e.health) end "
            "rcon.print(t .. ';' .. table.concat(o, ';'))")
    end = time.time() + 75
    off = 0
    while time.time() < end:
        w.run(0.5)
        rows = lua(code).split(";")
        t = int(rows[0]) - t0
        for r in rows[1:]:
            r = r.split(",")
            if r[0] == "F":
                e = seen.setdefault(r[1], [r[2], float(r[3]), float(r[4]), t, t])
                e[4] = t
            elif r[0] == "T":
                trees.setdefault((float(r[1]), float(r[2])), []).append((t, int(r[3]), int(r[4]), float(r[5])))
    ground = [e for e in seen.values() if e[0] == "fire-flame"]
    on = [e for e in seen.values() if e[0] == "fire-flame-on-tree"]
    print("    ground fires, ticks from first to last seen:", sorted(e[4] - e[3] for e in ground))
    print(f"    {len(on)} fires on trees, ticks each was there:", sorted(e[4] - e[3] for e in on))
    first = {}
    for e in on:
        near = min(trees, key=lambda p: (p[0] - e[1]) ** 2 + (p[1] - e[2]) ** 2)
        d = ((near[0] - e[1]) ** 2 + (near[1] - e[2]) ** 2) ** 0.5
        off = max(off, d)
        first[near] = min(first.get(near, 10 ** 9), e[3])
    print(f"    farthest a fire lies from its tree: {off:.2f} tiles")
    shown = 0
    for p, at in sorted(first.items(), key=lambda v: v[1]):
        steps, last = [], None
        for t, stage, grey, health in trees[p]:
            if (stage, grey) != last:
                steps.append(f"{t - at}: stage {stage} grey {grey} health {health}")
                last = (stage, grey)
        if shown < 14:
            print(f"    tree {p} on fire at {at}: " + "; ".join(steps) + f"; last seen {trees[p][-1][0] - at} after with {trees[p][-1][3]}")
        shown += 1
    live_lib.report(bool(on) and off < 0.75, "a fire on a tree lies at the tree", f"{off:.2f} tiles at most")
    out = [e[4] - e[3] for e in on if e[4] < t - 60]
    print("    REDESIGN CHECK: does a fire outlive its flames (400 ticks)?", "yes" if out and max(out) > 460 else "no: tree_fire.gd takes the other way" if out else "none went out in 75 s",
          "; the longest:", max(out, default=0))
    w.run(20)
    game = truth()
    wrong = [p for p, v in game.items() if parts(w.tv.get(p)) != v]
    live_lib.report(bool(on) and not wrong, "after the fire: the client knows the leaves the trees that live have lost", f"{len(game)} left, {len(wrong)} wrong: {[(p, game[p], w.tv.get(p)) for p in wrong[:3]]}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port-base", type=int, required=True)
    ap.add_argument("--only", choices=("looks", "cost", "pollution", "fire"))
    a = ap.parse_args()
    b = a.port_base
    live_lib.utf8_output()
    with scratch_server.ScratchServer(udp_port=b, game_port=b + 2, rcon_port=b + 3, seed=7) as s:
        rcon.PORT, rcon.PASSWORD = s.rcon_port, s.rcon_password
        lua("rcon.print('warm')")
        print("   ", lua(FIELD))
        c = live_lib.Client(b, b + 1)
        c.hello = {"t": "hello", "v": 1, "sid": c.sid, "w": 1, "tv": 1}
        c.send(c.hello)
        msgs = c.pump(6, until=lambda m: m.get("t") == "ready", every=(1.0, dict(c.hello, w=0)))
        live_lib.report(bool(live_lib.of_type(msgs, "ready")), "handshake")
        c.send({"t": "focus", "x": 0, "y": 0, "r": 48})
        c.send({"t": "sub", "c": [[x, y] for x in range(-2, 2) for y in range(-2, 2)]})
        w = Trees(c)
        for name, fn in (("looks", looks), ("cost", cost), ("pollution", pollution), ("fire", fire)):
            if a.only in (None, name):
                print(name)
                fn(w)
        live_lib.report(not c.invalid, "every message as docs/PROTOCOL.md has it", json.dumps(c.invalid[:3]))
        live_lib.report_step_errors()
    bad = live_lib.results.count(False)
    print(f"{len(live_lib.results) - bad} passed, {bad} failed")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
