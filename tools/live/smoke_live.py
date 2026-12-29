#!/usr/bin/env python3
"""What the bridge's `smk` (scripts/smoke_data.lua) says of the real game's prototypes, and a steam engine's load, asked of
real Factorio without a window (its own scratch server, no client).

  python tools/live/smoke_live.py --ports 37190
"""
import argparse
import json
import pathlib
import sys
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))
import protocol  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

MOD = "/c __factorio-3d-bridge__ "
LOADED = "package.loaded['__factorio-3d-bridge__/scripts/%s.lua']"
failed = []


def check(ok, what):
    print(("ok    " if ok else "FAIL  ") + what)
    if not ok:
        failed.append(what)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--ports", type=int, default=37190, help="the first of three ports to use")
    ap.add_argument("--data", help="Factorio's data folder: also checks that every picture named is there")
    a = ap.parse_args()
    p = a.ports
    with ScratchServer(udp_port=p, game_port=p + 1, rcon_port=p + 2, seed=7) as srv:
        srv.rcon("/sc rcon.print(1)", timeout=20)

        def ask(lua):
            got = srv.rcon(MOD + " ".join(lua.split("\n")), timeout=30).strip()
            try:
                return json.loads(got)
            except ValueError:
                raise SystemExit(f"no answer to {lua[:200]!r}: {got[:600]}")

        smoke, registry = LOADED % "smoke_data", LOADED % "registry"
        n = ask(f"rcon.print(#{smoke}.messages({registry}))")
        parts = [ask(f"rcon.print(helpers.table_to_json({smoke}.messages({registry})[{i}]))") for i in range(1, n + 1)]
        sizes = [len(json.dumps(m, separators=(",", ":"))) for m in parts]
        check(n >= 1 and max(sizes) < 4096, f"{n} parts, {sum(sizes)} bytes in all, the largest {max(sizes)}")
        for m in parts:
            for problem in protocol.problems({**m, "k": 1, "r": 1}):
                check(False, problem)
        names = ask("local o = {} for n in pairs(prototypes.entity) do o[n] = %s.entity_id(n) end rcon.print(helpers.table_to_json(o))" % registry)
        by_id = {v: k for k, v in names.items()}
        rows = {k: [r for m in parts for r in (m.get(k) or [])] for k in ("an", "sm", "vs", "e", "wp", "v", "dv")}
        sources = {by_id[r[0]]: r[1] for r in rows["e"]}
        print("      sources:", ", ".join(sorted(sources)))
        for name, frequency in (("stone-furnace", 5000), ("steel-furnace", 10000), ("boiler", 15000), ("burner-mining-drill", 3000),
                                ("burner-inserter", 9000), ("steam-engine", 313), ("steam-turbine", 313)):
            check(sources.get(name, [[0, 0]])[0][1] == frequency, f"{name}: frequency {sources.get(name)}")
        for name in ("heat-exchanger", "oil-refinery", "nuclear-reactor", "car", "electric-furnace"):
            check(name not in sources, f"{name}: no source")
        check("chemical-plant" in {by_id[r[0]] for r in rows["wp"]}, "a chemical plant's smoke is a picture of its own")
        standing = {by_id[r[0]]: r for r in rows["v"]}
        print("      standing:", ", ".join(sorted(standing)))
        check(standing.get("crude-oil", [0, 0, 0])[2] == 1, "crude oil bubbles, not under a building")
        if "sulfuric-acid-geyser" in names:
            for name in ("sulfuric-acid-geyser", "fluorine-vent", "lithium-brine", "vulcanus-chimney", "vulcanus-chimney-faded", "vulcanus-chimney-cold",
                         "ashland-lichen-tree-flaming"):
                check(name in standing, f"{name}: has standing effects")
            check(len(rows["dv"]) >= 1, f"decoratives with effects: {len(rows['dv'])}")
        for file in sorted({r[0] for r in rows["an"]}) if a.data else ():
            check((pathlib.Path(a.data) / file).is_file(), f"picture {file}")

        # A steam engine that feeds one electric furnace: about a fifth of its 900 kW.
        ask("""local s = game.surfaces[1] s.request_to_generate_chunks({0,0}, 2) s.force_generate_chunk_requests()
          for _, e in pairs(s.find_entities_filtered{area={{-20,-20},{20,20}}}) do if e.type ~= 'character' then e.destroy() end end
          local t = {} for x=-20,20 do for y=-20,20 do t[#t+1] = {name='refined-concrete', position={x,y}} end end s.set_tiles(t)
          s.create_entity{name='steam-engine', position={0.5,0.5}, force='player'} s.create_entity{name='substation', position={5,0}, force='player'}
          local f = s.create_entity{name='electric-furnace', position={9.5,0.5}, force='player'} f.insert{name='iron-ore', count=100} rcon.print(1)""")
        got = []
        for _ in range(6):
            got.append(ask("""local e = game.surfaces[1].find_entities_filtered{name='steam-engine'}[1] e.insert_fluid{name='steam', amount=200, temperature=165}
              rcon.print(helpers.table_to_json({made=e.energy_generated_last_tick, most=e.prototype.get_max_power_output(e.quality)}))"""))
            time.sleep(0.4)
        share = got[-1]["made"] / got[-1]["most"]
        check(0.1 < share < 0.4, f"the engine's load: {share:.3f} of {got[-1]['most']} J a tick")
        # What the bridge takes for granted of burner generators, and what the look round the player costs.
        burner = ask("""local s = game.surfaces[1] local e = s.create_entity{name='burner-generator', position={-9.5,0.5}, force='player'}
          local ok, v = pcall(function() return e.energy_generated_last_tick end) e.destroy() rcon.print(helpers.table_to_json({ok, tostring(v)}))""")
        check(burner[0] is False, f"a burner generator's energy can't be read (else its load could be sent): {burner}")
        print("      a search for generators:", srv.rcon(MOD + " ".join("""local s = game.surfaces[1] local p = helpers.create_profiler() for i=1,200 do s.find_entities_filtered{type={'generator'}, area={{-64,-64},{64,64}}, limit=48} end
          p.stop() p.divide(200) rcon.print({'', p})""".split("\n")), timeout=30).strip())
        wind = ask("local s = game.surfaces[1] rcon.print(helpers.table_to_json({s.wind_orientation, s.wind_speed}))")
        check(0 <= wind[0] < 1 and 0 < wind[1] < 0.2, f"the wind: {wind}")
    print("smoke_live:", "PASS" if not failed else f"FAIL ({len(failed)})")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
