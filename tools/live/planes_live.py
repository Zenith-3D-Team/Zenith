#!/usr/bin/env python3
"""Real headless Factorio (2.1, Space Age) with plane mods: what the bridge says of them (`eprops` `air`), and planes
flown round the character, their `mv` messages kept beside what the game has each tick (speed, whether it collides).

    python tools/live/planes_live.py --mods DIR [--record FILE] [--port 34560]

Starts a scratch server of its own on a new map (no window) twice: with AircraftRealism, whose own script swaps the
planes, and without it. DIR holds the mods' zips (Aircraft-space-age, AircraftRealism, lex-aircraft; HelicopterRevival
and cargo-ships as ones that must not count as planes); a zip that isn't there is left out. --record writes each run's
messages for client/tests/planes_test.gd (`-- --recording=FILE`)."""
from __future__ import annotations

import argparse
import json
import pathlib
import shutil
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

import scratch_server  # noqa: E402
from live import live_lib  # noqa: E402

HELLO = {"t": "hello", "v": 1, "sid": "planes", "w": 1}
OTHERS = ["HelicopterRevival", "cargo-ships", "cargo-ships-graphics", "Robot256Lib"]
SETUP = """
local c = storage.f3d.puppet local s = c.surface s.peaceful_mode = true
s.request_to_generate_chunks({ 0, 0 }, 4) s.force_generate_chunk_requests()
for _, e in pairs(s.find_entities_filtered({ area = { { -100, -100 }, { 100, 100 } } })) do if e ~= c then e.destroy() end end
local tiles = {}
for x = -96, 95 do for y = -96, 95 do tiles[#tiles + 1] = { name = "concrete", position = { x, y } } end end
s.set_tiles(tiles) c.teleport({ 0.5, 0.5 })
rcon.print("ok")
"""
# Each plane round the character on its own circle, near enough to be sent (`mv` reaches about 38 tiles): standing, faster to 2.5 times its take-off speed, held, and braked to a
# stand (creeping at first: the mod drops a plane that stands still from its list), at about the rates the mod's own planes have with a driver. The game's own car does the moving.
FLY = """
_G.P = {} _G.LOG = {} _G.T0 = game.tick
local s = game.surfaces[1]
for i, n in ipairs({ NAMES }) do if prototypes.entity[n] then
  local r = 14 + i * 5
  local e = s.create_entity({ name = n, position = { 0, -r }, force = "player" })
  e.orientation = 0.25
  local set = settings.global["transition-speed-" .. n]
  local v0 = REALISM and set.value / 216 or 0.4
  P[#P + 1] = { e = e, n = n, r = r, v0 = v0, v = 0 }
end end
rcon.print(#P)
"""
TICK = """
script.on_event(defines.events.on_tick, function()
  local t = game.tick - T0 local s = game.surfaces[1]
  for i, p in pairs(P) do
    if not p.e.valid then
      p.e = s.find_entities_filtered({ name = { p.n, p.n .. "-flying" }, position = p.at, radius = 6 })[1]
    end
    local e = p.e
    if e then
      p.at = e.position
      LOG[#LOG + 1] = { game.tick, e.unit_number, math.floor(e.speed * 10000) / 10000,
        next(e.prototype.collision_mask.layers) and 1 or 0, i, math.floor(e.position.x * 256), math.floor(e.position.y * 256) }
      local up = math.min(math.max(t - 60, 0) * 0.004, p.v0 * 2.5)
      local rise = 60 + p.v0 * 2.5 / 0.004 + 150
      p.v = t < rise and math.max(up, 0.01) or math.max(p.v0 * 2.5 - (t - rise) * 0.003, 0)
      e.speed = p.v
      e.orientation = (e.orientation + p.v / (2 * math.pi * p.r)) % 1
    end
  end
end)
rcon.print("ok")
"""
NAMES = "'gunship', 'jet', 'cargo-plane', 'flying-fortress'"


def one_line(code):
    return " ".join(line.strip() for line in code.splitlines())


def mods_in(folder, names):
    out = []
    for n in names:
        found = sorted(folder.glob(n + "_*.zip"))
        if found:
            out.append((n, found[-1]))
        else:
            print("      left out, no zip:", n)
    return out


def run(args, realism, record):
    names = ["Aircraft-space-age", "lex-aircraft"] + (["AircraftRealism"] + OTHERS if realism else [])
    mods = mods_in(args.mods, names)
    settings = json.loads((scratch_server.REPO / "server/server-settings.json").read_text())
    settings["auto_pause"] = False
    with tempfile.TemporaryDirectory() as tmp:
        path = pathlib.Path(tmp) / "server-settings.json"
        path.write_text(json.dumps(settings))
        srv = scratch_server.ScratchServer(server_settings=path, udp_port=args.port, game_port=args.port + 1, rcon_port=args.port + 2)
        srv.mods_dir.mkdir(parents=True, exist_ok=True)
        for _, z in mods:
            shutil.copy2(z, srv.mods_dir / z.name)
        on = ["base", "elevated-rails", "quality", "recycler", "space-age", "factorio-3d-bridge"] + [n for n, _ in mods]
        (srv.mods_dir / "mod-list.json").write_text(json.dumps({"mods": [{"name": n, "enabled": True} for n in on]}))
        try:
            srv.start(wait_timeout=240)
            c = live_lib.Client(args.port, args.port + 3)
            c.send(HELLO)
            c.pump(20, until=lambda m: m.get("t") == "me", every=(1.0, HELLO))
            for _ in range(2):
                srv.rcon("/sc rcon.print(1)", timeout=60)

            def sc(code, mod=None):
                return srv.rcon("/sc " + (f"__{mod}__ " if mod else "") + one_line(code), timeout=60).strip()
            sc_ok = sc(SETUP, "factorio-3d-bridge")
            live_lib.report(sc_ok == "ok", "the world is ready", sc_ok[:300])
            c.pump(8, until=lambda m: c.eprops_count and len(c.eprops_parts) == c.eprops_count, every=(1.0, HELLO))
            air = {c.protos[i][0]: r[3]["air"] for i, r in (c.eprops or {}).items() if len(r) > 3 and isinstance(r[3], dict) and "air" in r[3]}
            for n, a in sorted(air.items()):
                print("      air", n, a, "->", c.protos.get(a[3], ("",))[0])
            check_air(sc, c, air, realism)
            made = sc(FLY.replace("NAMES", NAMES).replace("REALISM", "true" if realism else "false"))
            live_lib.report(made == "4", "planes made", made[:300])
            sc(TICK)
            if realism:  # (its script looks at planes nobody is in only from this list)
                sc("storage.updateList = game.surfaces[1].find_entities_filtered({ name = { " + NAMES + " } })", "AircraftRealism")
            got = [m for m in c.pump(21, every=(1.0, HELLO)) if m.get("t") == "mv"]
            sc("script.on_event(defines.events.on_tick, nil) helpers.write_file('planes.json', helpers.table_to_json(LOG))")
            c.pump(0.5)
            log = json.loads((srv.data_dir / "script-output/planes.json").read_text())
            check_flight(c, got, log, realism)
            if record:
                log = [r for r in log if r[4] <= (2 if realism else 1)]  # (enough for the test, and small)
                units = {r[1] for r in log}
                ids = {r[1] for m in got for r in m["l"] if r[0] in units}
                record["realism" if realism else "alone"] = {
                    "protos": [c.proto_recs[i] for i in sorted(ids)],
                    "eprops": [[i] + c.eprops[i] for i in sorted(ids) if i in c.eprops],
                    "mv": [[m["k"], m.get("p", 2), [r for r in m["l"] if r[0] in units]] for m in got], "log": log}
            live_lib.report(not c.invalid, "every message as the protocol says", str(c.invalid[:3]))
            c.sock.close()
        finally:
            srv.cleanup()


def check_air(sc, c, air, realism):
    """What `air` says against the mods' own prototypes and settings."""
    names = {n.strip(" '") for n in NAMES.split(",")}
    if realism:
        live_lib.report(all(n + "-flying" in air and n not in air for n in names), "the airborne ones fly, the grounded don't", str(sorted(air)))
        at = json.loads(sc("local o = {} for _, n in pairs({ " + NAMES + " }) do o[n] = settings.global['transition-speed-' .. n].value / 216 end "
                           "rcon.print(helpers.table_to_json(o))"))
        live_lib.report(all(abs(air[n + "-flying"][0] - v) < 0.0002 and c.protos[air[n + "-flying"][3]][0] == n for n, v in at.items()),
                        "their take-off speeds are the map's settings', their twins the grounded ones", str(at))
    else:
        live_lib.report(all(air.get(n) == [0, 0, 0, 0] for n in names), "planes nothing ever stops: no speeds known", str(air))
    wrong = [n for n in air if n in ("car", "tank", "spidertron") or "boat" in n or "ship" in n and "gunship" not in n and "lex" not in n]
    live_lib.report(not wrong, "no ground vehicle, spidertron or ship counts as a plane", str(wrong))


def check_flight(c, got, log, realism):
    sent = {}
    for m in got:
        for r in m["l"]:
            sent.setdefault(r[0], []).append(m["k"])
    for i in sorted({r[4] for r in log}):
        rows = [r for r in log if r[4] == i]
        units = list(dict.fromkeys(r[1] for r in rows))
        swaps = [(a[2], b[2], b[0]) for a, b in zip(rows, rows[1:]) if a[1] != b[1]]
        live_lib.report(len(units) == (3 if realism else 1), f"plane {i}: takes off and lands", f"{len(units)} cars, speeds and ticks at the changes {swaps}")
        gaps = [sent[b][0] - tick for (_, _, tick), b in zip(swaps, units[1:]) if b in sent]
        if realism:
            live_lib.report(len(gaps) == len(swaps) and all(g <= 3 for g in gaps), f"plane {i}: its other car is sent at once", f"ticks after the change: {gaps}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--mods", type=pathlib.Path, required=True)
    ap.add_argument("--record", type=pathlib.Path)
    ap.add_argument("--port", type=int, default=34560)
    args = ap.parse_args()
    record = {} if args.record else None
    for realism in (True, False):
        print("  with AircraftRealism" if realism else "  without it")
        if record is not None:
            record.setdefault("v", 1)
        run(args, realism, record)
    if args.record:
        args.record.write_text(json.dumps(record, separators=(",", ":")))
    print(f"{sum(live_lib.results)} of {len(live_lib.results)} passed")
    return 0 if all(live_lib.results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
