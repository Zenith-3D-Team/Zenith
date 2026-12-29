#!/usr/bin/env python3
"""What building_joins.gd, mirrored_models.gd and ghosts.gd take from the game, asked of real Factorio without a window
(its own scratch server, no client): which records say `mi` and `wk`, the heat connections in `eprops`, whether the
joins they give are the game's own (`heat_neighbours`), and that the client's table of rail ends
(client/data/rail_extensions.json, building_joins.gd LEGACY_ENDS) is the game's for every kind and direction.

  python tools/live/building_joins_live.py --ports 37180
"""
import argparse
import json
import math
import pathlib
import re
import sys
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))
from scratch_server import ScratchServer  # noqa: E402

MOD = "/c __factorio-3d-bridge__ "
CHUNK = "package.loaded['__factorio-3d-bridge__/scripts/world_chunk.lua']"
SETUP = """local s = game.surfaces[1] s.request_to_generate_chunks({0,0}, 4) s.force_generate_chunk_requests()
for _, e in pairs(s.find_entities_filtered{area={{-110,-110},{110,110}}}) do if e.type ~= 'character' then e.destroy() end end
local t = {} for x=-110,110 do for y=-110,110 do t[#t+1] = {name='refined-concrete', position={x,y}} end end s.set_tiles(t)
game.forces.player.create_ghost_on_entity_death = true rcon.print('ok')"""

failed = []


def check(ok, what):
    print(("ok    " if ok else "FAIL  ") + what)
    if not ok:
        failed.append(what)


def turned(x, y, quarters):
    for _ in range(quarters % 4):
        x, y = -y, x
    return x, y


def client_ends(kind, dir_):
    """building_joins.gd ends_of, from the same data."""
    table = json.loads((REPO / "client" / "data" / "rail_extensions.json").read_text(encoding="utf8"))
    if kind.startswith("legacy-"):
        text = (REPO / "client" / "scripts" / "world" / "building_joins.gd").read_text(encoding="utf8")
        row = json.loads(re.search(rf'"{kind}": (\[\[\[.*\]\]\]),?\s', text).group(1))
        if dir_ % 2:
            return None
        return [(*turned(x, y, dir_ // 4), (d + dir_ - dir_ % 4) % 16, 0) for x, y, d in row[(dir_ % 4) // 2]]
    if kind == "rail-ramp":
        return None if dir_ % 4 else [(*turned(e[0], e[1], dir_ // 4), (e[2] + dir_) % 16, e[3]) for e in table["ramp"]]
    base = kind.removeprefix("elevated-")
    ends = table["ends"].get(f"{base}/{dir_}")
    return ends and [(e[0], e[1], e[2], 1 if kind != base else 0) for e in ends]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--ports", type=int, default=37180, help="the first of three ports to use")
    p = ap.parse_args().ports
    with ScratchServer(udp_port=p, game_port=p + 1, rcon_port=p + 2, seed=7) as srv:
        srv.rcon("/sc rcon.print(1)", timeout=20)

        def ask(lua):
            # A command is one line; its answer JSON.
            got = srv.rcon(MOD + " ".join(lua.split("\n")), timeout=30).strip()
            try:
                return json.loads(got)
            except ValueError:
                raise SystemExit(f"no answer to {lua[:200]!r}: {got[:600]}")

        srv.rcon("/sc " + " ".join(SETUP.split("\n")), timeout=60)

        # --- flipped ---
        for name in ("pumpjack", "burner-mining-drill", "recycler", "chemical-plant", "oil-refinery", "assembling-machine-3", "steel-chest",
                     "boiler", "storage-tank", "heat-exchanger", "pump", "flamethrower-turret"):
            got = ask(f"""local s = game.surfaces[1] local out = {{}} if not prototypes.entity['{name}'] then rcon.print('[]') return end
              if '{name}' == 'pumpjack' then s.create_entity{{name='crude-oil', position={{0.5,0.5}}, amount=100000}} end
              local e = s.create_entity{{name='{name}', position={{0.5,0.5}}, force='player'}}
              out.before = {CHUNK}.record(e)[6] or {{}} local ok, r = pcall(function() return e.flip{{horizontal=true}} end) out.did = ok and r or tostring(r)
              out.mirroring = e.mirroring out.dir = e.direction out.after = {CHUNK}.record(e)[6] or {{}} e.destroy()
              for _, o in pairs(s.find_entities_filtered{{name='crude-oil'}}) do o.destroy() end rcon.print(helpers.table_to_json(out))""")
            if got == []:
                print("      no", name)
                continue
            says = isinstance(got["after"], dict) and got["after"].get("mi") == 1
            check(says == bool(got["mirroring"]), f"{name}: mirroring {got['mirroring']} (flip: {got['did']}, dir {got['dir']}), its record's mi {says}")

        # --- wrecks under ghosts ---
        got = ask(f"""local s = game.surfaces[1] local out = {{}}
          for i, n in ipairs({{'gun-turret','steel-chest','assembling-machine-2','stone-wall','roboport','transport-belt'}}) do
            local e = s.create_entity{{name=n, position={{i*8, 30}}, force='player'}} local at = e.position e.die()
            local g = s.find_entities_filtered{{type='entity-ghost', area={{{{i*8-3,27}},{{i*8+3,33}}}}}}[1]
            local c = s.find_entities_filtered{{type='corpse', area={{{{i*8-3,27}},{{i*8+3,33}}}}}}[1]
            local r = g and {CHUNK}.record(g)[6] or {{}}
            out[n] = {{ghost = g ~= nil, wk = r.wk, at = {{at.x, at.y}}, g = g and {{g.position.x, g.position.y}}, c = c and {{c.position.x, c.position.y}},
              corpse = c and c.name}}
            if c then c.destroy() end r = g and {CHUNK}.record(g)[6] or {{}} out[n].faded = r.wk
          end
          local p = s.create_entity{{name='entity-ghost', inner_name='gun-turret', position={{60,30}}, force='player'}}
          out.placed = {{wk = {CHUNK}.record(p)[6].wk}} rcon.print(helpers.table_to_json(out))""")
        placed = got.pop("placed")
        check(not placed, f"a placed ghost has no wk: {placed}")
        for n, g in got.items():
            check(g["ghost"] and (g.get("wk") == 1) == (g.get("c") is not None) and "faded" not in g, f"{n}: {g}")
            check(g.get("c") is None or max(abs(a - b) for a, b in zip(g["c"], g["g"])) <= 0.25, f"{n}: its wreck lies where the ghost stands")

        # --- heat: the client's rule (two connections leading onto each other) against heat_neighbours ---
        got = ask("""local ui = package.loaded['__factorio-3d-bridge__/scripts/ui_actions.lua'] local s = game.surfaces[1] local out = {hc = {}, e = {}}
          for _, n in ipairs({'heat-pipe','nuclear-reactor','heat-exchanger','heating-tower','steam-turbine'}) do
            local pr = prototypes.entity[n] if pr then local from = pr.heat_buffer_prototype or pr.heat_energy_source_prototype
              local l = {} for _, c in pairs(from and from.connections or {}) do l[#l+1] = {c.position.x or c.position[1], c.position.y or c.position[2], c.direction} end out.hc[n] = l end end
          local function put(n, x, y, d) if prototypes.entity[n] then local e = s.create_entity{name=n, position={x,y}, direction=d or 0, force='player'}
            if e then out.e[#out.e+1] = {n=n, u=e.unit_number, x=e.position.x, y=e.position.y, d=e.direction, m=e.mirroring} end return e end end
          local all = {} local function add(...) all[#all+1] = put(...) end
          add('nuclear-reactor',-50.5,-50.5) add('nuclear-reactor',-45.5,-50.5) add('nuclear-reactor',-50.5,-45.5)
          for x=-42.5,-30.5 do add('heat-pipe',x,-50.5) end add('heat-exchanger',-38.5,-52) add('heat-exchanger',-34.5,-49,8) add('heat-exchanger',-29,-50.5,4)
          add('heating-tower',-30.5,-40.5) add('heat-pipe',-28.5,-40.5) add('heat-pipe',-28.5,-39.5)
          for i, e in ipairs(all) do local l = {} for _, o in pairs(e.heat_neighbours) do l[#l+1] = o.unit_number end out.e[i].n8 = l end
          rcon.print(helpers.table_to_json(out))""")
        ports = {}
        for e in got["e"]:
            for i, (x, y, way) in enumerate(got["hc"][e["n"]]):
                x, y = turned(-x if e["m"] else x, y, e["d"] // 4)
                w = ((16 - way if e["m"] else way) + e["d"]) % 16
                own = (math.floor(e["x"] + x), math.floor(e["y"] + y))
                step = {0: (0, -1), 4: (1, 0), 8: (0, 1), 12: (-1, 0)}[w]
                ports[(own, (own[0] + step[0], own[1] + step[1]))] = e["u"]
        for e in got["e"]:
            mine = {ports[(b, a)] for (a, b), u in ports.items() if u == e["u"] and (b, a) in ports}
            check(mine == set(e["n8"]), f"{e['n']} at {e['x']},{e['y']} facing {e['d']}: joins {len(mine)}, the game {len(set(e['n8']))}")
        sent = ask("""local got = {} for _, n in ipairs({'heat-pipe','nuclear-reactor','heat-exchanger','steam-turbine'}) do
            local f = package.loaded['__factorio-3d-bridge__/scripts/ui_actions.lua'].overlay_of got[n] = f and (f(prototypes.entity[n]) or {}).hc or {} end
            rcon.print(helpers.table_to_json(got))""")
        for n in ("heat-pipe", "nuclear-reactor", "heat-exchanger"):
            check(sent[n] == got["hc"][n], f"eprops hc of {n}: {len(sent[n])} connections")
        check(not sent["steam-turbine"], "and none for a steam turbine")

        # --- rail ends ---
        kinds = ["straight-rail", "half-diagonal-rail", "curved-rail-a", "curved-rail-b", "legacy-straight-rail", "legacy-curved-rail",
                 "elevated-straight-rail", "elevated-half-diagonal-rail", "elevated-curved-rail-a", "elevated-curved-rail-b", "rail-ramp"]
        ends = ask("""local s = game.surfaces[1] local out = {} for _, n in ipairs({'%s'}) do if prototypes.entity[n] then for d=0,15 do
            local ok, e = pcall(function() return s.create_entity{name=n, position={61,61}, direction=d, force='player'} end)
            if ok and e then local l = {} for _, w in ipairs({'front','back'}) do local at = e.get_rail_end(defines.rail_direction[w]).location
              l[#l+1] = {at.position.x - e.position.x, at.position.y - e.position.y, at.direction, at.rail_layer == defines.rail_layer.elevated and 1 or 0} end
              out[n..'/'..d] = {d=e.direction, x=e.position.x, y=e.position.y, l=l} e.destroy() end end end end rcon.print(helpers.table_to_json(out))""" % "','".join(kinds))
        for kind in kinds:
            mine = {k: v for k, v in ends.items() if k.split("/")[0] == kind}
            wrong = []
            for key, v in mine.items():
                want = client_ends(kind, v["d"])
                if want is None or sorted(tuple(map(float, e)) for e in want) != sorted(tuple(map(float, e)) for e in v["l"]):
                    wrong.append((key, v, want))
            check(mine and not wrong, f"{kind}: {len(mine)} directions, ends as the client has them" + (f": {wrong[:3]}" if wrong else ""))

        # --- where a flipped recycler drops ---
        got = ask("""local e = game.surfaces[1].create_entity{name='recycler', position={0,0}, direction=0, force='player'} local p, v = e.position, e.drop_position
          local out = {plain={v.x-p.x, v.y-p.y}} e.mirroring = true v = e.drop_position out.flipped = {v.x-p.x, v.y-p.y} e.destroy() rcon.print(helpers.table_to_json(out))""")
        check(got["plain"][0] == -got["flipped"][0] != 0 and got["plain"][1] == got["flipped"][1], f"a flipped recycler drops on the other side: {got}")

        # --- pumps beside a standing fluid wagon, reaching out all four ways, to it (their front) and from it (their back) ---
        places = []  # [way, mode, x, y of the wagon, pumps' places]
        for w, (ox, oy) in enumerate(((0, 2), (-2, 0), (0, -2), (2, 0))):
            for mode in (0, 1):
                cx, cy = -81 + 54 * w, 61 + 24 * mode if w % 2 == 0 else 41 + 40 * mode
                pumps = [(cx + ox + (i - 5.5 if w % 2 == 0 else 0), cy + oy + (0 if w % 2 == 0 else i - 5.5)) for i in range(12)]
                places.append((w, mode, cx, cy, pumps))
        for w, mode, cx, cy, pumps in places:
            srv.rcon(MOD + " ".join(f"""local s = game.surfaces[1] for i=-7,7 do s.create_entity{{name='straight-rail', force='player',
              position={{{cx}+({'2*i' if w % 2 == 0 else '0'}),{cy}+({'0' if w % 2 == 0 else '2*i'})}}, direction={4 if w % 2 == 0 else 0}}} end
              s.create_entity{{name='fluid-wagon', position={{{cx},{cy}}}, direction={4 if w % 2 == 0 else 0}, force='player'}}
              for _, p in ipairs({{{','.join('{%s,%s}' % p for p in pumps)}}}) do s.create_entity{{name='pump', position=p, direction={(w * 4 + mode * 8) % 16}, force='player'}} end
              s.create_entity{{name='substation', position={{{cx}+({'0' if w % 2 == 0 else (-6 if w == 1 else 6)}),{cy}+({(6 if w == 0 else -6) if w % 2 == 0 else '0'})}}, force='player'}}
              s.create_entity{{name='electric-energy-interface', position={{{cx}+({'4' if w % 2 == 0 else (-9 if w == 1 else 9)}),{cy}+({(9 if w == 0 else -9) if w % 2 == 0 else '4'})}}, force='player'}}""".split("\n")), timeout=30)
        ran = {}
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:  # pumps to a wagon kept full, those from one kept empty: one that reaches it moves fluid
            got = ask("""local s = game.surfaces[1] local out = {p={}, w={}} for _, w in pairs(s.find_entities_filtered{name='fluid-wagon'}) do
                out.w[#out.w+1] = {w.position.x, w.position.y, w.orientation} if (w.position.y > 70) then w.insert_fluid{name='water', amount=50000} else w.clear_fluid_inside() end end
              for _, p in pairs(s.find_entities_filtered{name='pump'}) do if p.pumped_last_tick > 0 then out.p[#out.p+1] = {p.position.x, p.position.y} end
                if p.position.y > 70 then p.clear_fluid_inside() else p.insert_fluid{name='water', amount=400} end end rcon.print(helpers.table_to_json(out))""")
            for at in got["p"]:
                ran[tuple(at)] = True
            time.sleep(0.3)
        pivots = ((0, -2.4), (1.185, -1.4), (0, -0.8), (-1.2, -1.4))  # wagon_arms.gd PIVOTS, VALVE_UP, VALVE_GAPS, REACH
        for w, mode, cx, cy, pumps in places:
            wagon = min(got["w"], key=lambda v: math.hypot(v[0] - cx, v[1] - cy))
            across = w % 2 == 0
            reach = [p for p in pumps if min(math.hypot(wagon[0] + (2 * k if across else 0) - p[0] - pivots[w][0],
                     wagon[1] + (0 if across else 1.775 * k) - (1.375 if across else 0.65) - p[1] - pivots[w][1]) for k in (-1, 0, 1)) <= 2.22]
            mine = [p for p in pumps if p in ran]
            check(mine == reach, f"pumps reaching out {'north east south west'.split()[w]}, {'from' if mode else 'to'} a wagon at {wagon[:2]}: "
                  f"the game's {[p[0 if across else 1] for p in mine]}, the client's {[p[0 if across else 1] for p in reach]}")

        # --- pumps at a fluid wagon up on elevated rails: which the game joins to them, and whether they pump ---
        got = ask("""if not prototypes.entity['elevated-straight-rail'] then rcon.print('null') return end
          local s = game.surfaces[1] for _, e in pairs(s.find_entities_filtered{area={{-60,-60},{0,0}}}) do if e.type ~= 'character' then e.destroy() end end
          for i=-6,6 do s.create_entity{name='elevated-straight-rail', position={-31+2*i,-31}, direction=4, force='player'} end
          local ok, w = pcall(function() return s.create_entity{name='fluid-wagon', position={-31,-31}, direction=4, force='player'} end)
          s.create_entity{name='electric-energy-interface', position={-31,-48}, force='player'} s.create_entity{name='substation', position={-31,-45}, force='player'} s.create_entity{name='substation', position={-31,-19}, force='player'}
          for i, d in ipairs({-6,-5,-4,-3,-2,2,3,4,5,6}) do for k, dir in ipairs({0,8}) do s.create_entity{name='pump', position={-41.5+2*i+(k-1),-31+d}, direction=dir, force='player'} end end
          rcon.print(helpers.table_to_json({wagon = ok and w ~= nil}))""")
        if got is None:
            print("      no elevated rails in this game")
        else:
            print("      a fluid wagon stands on the elevated rails:", got["wagon"])
            time.sleep(1.0)
            rows = ask("""local s = game.surfaces[1] local out = {} for _, w in pairs(s.find_entities_filtered{name='fluid-wagon', area={{-60,-60},{0,0}}}) do w.insert_fluid{name='water', amount=20000} end
              for _, p in pairs(s.find_entities_filtered{name='pump', area={{-60,-60},{0,0}}}) do local n = {}
                for i, rails in ipairs({p.pump_output_rail_targets, p.pump_input_rail_targets}) do n[i] = 0 for _, r in pairs(rails) do if r.type:sub(1,9) == 'elevated-' then n[i] = n[i] + 1 end end end
                local rec = %s.record(p) out[#out+1] = {x=p.position.x+31, y=p.position.y+31, d=p.direction, o=n[1], i=n[2], er=rec[6] and rec[6].er or 0, moved=p.pumped_last_tick} end
              rcon.print(helpers.table_to_json(out))""" % CHUNK)
            wrong = [r for r in rows if r["er"] != (1 if r["o"] else 0) + (2 if r["i"] else 0)]
            check(rows and not wrong, f"er of {len(rows)} pumps round it is the game's own word: {wrong[:3]}")
            joined = [r for r in rows if r["er"]]
            print(f"      joined by the game: {[(r['x'], r['y'], r['d'], r['er'], r['moved']) for r in joined] or 'none: Factorio has no arm up there, and Zenith draws none'}")
    print("building_joins_live:", "PASS" if not failed else f"FAIL ({len(failed)})")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
