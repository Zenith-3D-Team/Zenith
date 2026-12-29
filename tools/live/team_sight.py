"""Live check of what a client is told about other teams (map_teams.lua, docs/decisions/VIEW-OTHER-FORCES.md and
MAP-OTHER-FORCES.md): two bases, a hostile team's and a friend's, out of the force's sight, then with one of its radars
beside them, then dark again."""
from __future__ import annotations

import json

import protocol  # noqa: F401  (live_lib's client checks every message with it)
import rcon

from .live_lib import mod_lua, of_type, report

BASES = {"zenith-red": (400, 0), "zenith-ally": (0, 400)}

# Unit numbers are pushed past any position (1/256 tile) and tick of the run first, so that one found anywhere in a
# message is the building and not a number that happens to be the same.
SETUP = """
local c = storage.f3d.puppet local s = c.surface
c.teleport({ 0, 0 })
local n = 0
while n < 200000 do
  local e = s.create_entity({ name = 'iron-chest', position = { 60, 60 }, force = c.force })
  n = e.unit_number e.destroy()
end
s.request_to_generate_chunks({ 400, 0 }, 2) s.request_to_generate_chunks({ 0, 400 }, 2) s.force_generate_chunk_requests()
local foe, ally = game.create_force('zenith-red'), game.create_force('zenith-ally')
c.force.set_friend(ally, true) ally.set_friend(c.force, true)
local out = {}
for name, at in pairs({ ['zenith-red'] = { 400, 0 }, ['zenith-ally'] = { 0, 400 } }) do
  local x, y = at[1], at[2]
  for _, e in pairs(s.find_entities_filtered({ area = { { x - 32, y - 32 }, { x + 32, y + 32 } } })) do
    if e.valid and e.type ~= 'character' then e.destroy() end
  end
  local t = {}
  for i = x - 32, x + 31 do for j = y - 32, y + 31 do t[#t + 1] = { name = 'grass-1', position = { i, j } } end end
  s.set_tiles(t)
  local list = {}
  local function mk(n, dx, dy, o)
    o = o or {} o.name = n o.position = { x + dx, y + dy } o.force = name
    local e = s.create_entity(o)
    list[n] = e.unit_number
    return e
  end
  mk('iron-chest', 2, 2).insert({ name = 'uranium-235', count = 7 })
  mk('electric-energy-interface', 6, 6) mk('substation', 9, 6)
  local a = mk('assembling-machine-1', 6, 1) a.set_recipe('iron-gear-wheel') a.insert({ name = 'iron-plate', count = 100 })
  mk('gun-turret', 10, 2).insert({ name = 'firearm-magazine', count = 5 })
  mk('car', 2, 8) mk('storage-tank', 2, 12).insert_fluid({ name = 'water', amount = 900 })
  local b = mk('transport-belt', 8, 12, { direction = defines.direction.east })
  b.get_transport_line(1).insert_at_back({ name = 'copper-plate' })
  s.create_entity({ name = 'item-on-ground', position = { x + 4, y + 9 }, stack = { name = 'coal' } })
  s.create_entity({ name = 'entity-ghost', inner_name = 'iron-chest', position = { x + 14, y + 2 }, force = name })
  out[name] = list
end
rcon.print(helpers.table_to_json(out))
"""


def numbers(msg):
    got, left = set(), [msg]
    while left:
        v = left.pop()
        if isinstance(v, int) and not isinstance(v, bool):
            got.add(v)
        elif isinstance(v, dict):
            left.extend(v.values())
        elif isinstance(v, list):
            left.extend(v)
    return got


def telling(msgs, units):
    """{message type: [what of the base it names]}."""
    by = {}
    for m in msgs:
        for u in numbers(m) & set(units):
            by.setdefault(m["t"], set()).add(units[u])
    return {t: sorted(v) for t, v in by.items()}


def look(c, hello, at, seconds):
    """The camera to the base, its chunks asked for afresh."""
    x, y = at
    chunks = [[(x + dx) // 32, (y + dy) // 32] for dx in (-8, 8) for dy in (-8, 8)]
    c.send({"t": "sub", "c": []})
    c.pump(0.3)
    c.send({"t": "focus", "x": (x + 6) * 256, "y": (y + 6) * 256, "r": 32, "rv": 1})
    c.send({"t": "sub", "c": chunks})
    c.send({"t": "alt", "on": 1})
    return c.pump(seconds, every=hello)


def records(msgs, c, x, y, name):
    """The different records of it there (a chunk may be sent again on its turn in the refresh round)."""
    pid, out = c.proto_id(name), []
    for r in (r for m in of_type(msgs, "ents") for r in m["e"]):
        if r[1] == pid and abs(r[2] - x * 256) <= 256 and abs(r[3] - y * 256) <= 256 and r not in out:
            out.append(r)
    return out


def far_view(c, hello, chunk):
    """The names of the buildings the far view shows in the chunk; None when it takes the chunk for uncharted."""
    out = set()
    for res in (2, 8, 32):
        c.send({"t": "lod_sub", "act": "want", "si": 1, "res": res, "c": [chunk]})
        for m in of_type(c.pump(2.0, every=hello, until=lambda m: m.get("t") == "lod"), "lod"):
            if m.get("none"):
                return None
            out |= {c.protos[m["el"][i]][0] for i in range(0, len(m.get("el", [])), 3) if m["el"][i] in c.protos}
    return out


def wall(c, hello):
    """The hostile team builds a wall in its base, then takes it away: what of it is told."""
    u = int(mod_lua("local e = game.surfaces[1].create_entity({ name = 'stone-wall', position = { 404, 4 }, force = 'zenith-red', "
                    "raise_built = true }) rcon.print(e.unit_number)"))
    msgs = c.pump(0.8, every=hello)
    mod_lua("for _, e in pairs(game.surfaces[1].find_entities_filtered({ name = 'stone-wall', force = 'zenith-red' })) do "
            "e.destroy({ raise_destroy = true }) end")
    msgs += c.pump(0.8, every=hello)
    return telling(msgs, {u: "stone-wall"})


def stop_and_go(c, hello, unit):
    """The hostile team's machine is stopped, then goes on: the states told of it. (One that goes on as it was is told of
    only every 5 s, `st_working_slice`: a state to wait for has to be caused. In 2.1 `active` can't be written.)"""
    def states(msgs):
        return [m["l"][i + 1] for m in of_type(msgs, "st") for i in range(0, len(m["l"]), 2) if m["l"][i] == unit]

    told = []
    for on in (0, 1):
        mod_lua("for _, e in pairs(game.surfaces[1].find_entities_filtered({ name = 'assembling-machine-1', force = 'zenith-red' })) do "
                f"e.disabled_by_script = {'false' if on else 'true'} end")
        told += states(c.pump(2.0, every=hello, until=lambda m: on in states([m])))
    return told


def hover(c, hello, unit, x, y):
    c.send({"t": "hinfo", "q": 1, "u": unit, "p": c.proto_id("iron-chest"), "x": x * 256 + 128, "y": y * 256 + 128})
    return of_type(c.pump(1.5, every=hello, until=lambda m: m.get("t") == "hinfo"), "hinfo")


def check_team_sight(c, hello):
    was = "off" if "team_sight=off" in rcon.run("/f3d-perf").replace(" ", "") else "on"
    rcon.run("/f3d-perf team_sight on")
    made = json.loads(mod_lua(SETUP.replace("\n", " ")))
    names = {force: {u: n for n, u in list(units.items())} for force, units in made.items()}
    # The far view shows charted chunks alone, and with no real player connected Factorio charts nothing for a script:
    # the bridge's own list of what its character explored stands in.
    mod_lua("local s = storage.f3d s.explored = s.explored or {} s.explored[1] = s.explored[1] or {} "
            "s.explored[1][12] = s.explored[1][12] or {} s.explored[1][12][0] = true")

    # 1. Out of sight: nothing at all.
    for force, at in BASES.items():
        said = telling(look(c, hello, at, 2.5), names[force])
        report(not said, f"{force}: a base out of sight is in no message", str(said))
    told = wall(c, hello)
    report(not told, "nor a wall built and taken away there", str(told))
    red = made["zenith-red"]
    got = hover(c, hello, red["iron-chest"], 402, 2)
    report(got and set(got[0]) <= {"t", "q", "u", "k"}, "hovering its chest says nothing of it", str(got)[:200])
    seen = far_view(c, hello, [12, 0])
    report(seen == set(), "nor does the far view", str(seen))

    # 2. A radar of the force's own beside it: everything, live.
    look(c, hello, BASES["zenith-red"], 0.5)
    mod_lua("local s, f = game.surfaces[1], game.forces.player "
            "for i, e in pairs({ { 'radar', 420, 20 }, { 'substation', 416, 20 }, { 'electric-energy-interface', 416, 24 } }) do "
            "s.create_entity({ name = e[1], position = { e[2], e[3] }, force = f, raise_built = true }) end")
    msgs = c.pump(10.0, every=hello, until=lambda m: m.get("t") == "ents" and m["cx"] == 12 and m["cy"] == 0)
    report(of_type(msgs, "ents"), "a radar of the force's own has the chunk sent again, unasked")
    msgs = look(c, hello, BASES["zenith-red"], 3.0)
    said = telling(msgs, names["zenith-red"])
    shown = set(said.get("ents", [])) | set(said.get("mv", []))
    report(shown >= set(red), "in a radar's sight all of it is there", f"missing {sorted(set(red) - shown)}; told by {sorted(said)}")
    told = stop_and_go(c, hello, red["assembling-machine-1"])
    report("mv" in said and 0 in told and told[-1] == 1, "and lives: its machine, stopped and going on again, is told of",
           f"{sorted(said)}, states {told}")
    told = wall(c, hello)
    report({"add", "del"} <= set(told), "a wall built and taken away there is told of", str(told))
    got = hover(c, hello, red["iron-chest"], 402, 2)
    report(got and len(got[0]) > 4, "so is what its chest holds, hovered", str(got)[:200])
    seen = far_view(c, hello, [12, 0])
    report({"assembling-machine-1", "storage-tank"} & (seen or set()), "the far view shows it", str(seen))
    said = telling(look(c, hello, BASES["zenith-ally"], 2.0), names["zenith-ally"])
    report(not said, "the friend's base, still dark and with no chart shared, is not", str(said))

    # 3. Dark again: the buildings as last seen, without a word of what goes on.
    look(c, hello, BASES["zenith-red"], 1.0)
    mod_lua("for _, e in pairs(game.surfaces[1].find_entities_filtered({ name = 'radar', force = 'player' })) do e.destroy() end")
    c.pump(2.5, every=hello)  # (the radars are read once a second)
    mod_lua("for _, e in pairs(game.surfaces[1].find_entities_filtered({ name = 'storage-tank', force = 'zenith-red' })) do "
            "e.destroy({ raise_destroy = true }) end")
    told = wall(c, hello)
    report(not told, "dark again: a wall built and taken away is not told of", str(told))
    told = stop_and_go(c, hello, red["assembling-machine-1"])
    report(not told, "nor its machine, stopped and going on again", str(told))
    msgs = look(c, hello, BASES["zenith-red"], 2.5)
    said = telling(msgs, names["zenith-red"])
    report(not said, "nor is any of its things named", str(said))
    tank, machine = records(msgs, c, 402, 12, "storage-tank"), records(msgs, c, 406, 1, "assembling-machine-1")
    report(len(tank) == 1 and tank[0][0] == 0 and len(machine) == 1 and machine[0][0] == 0,
           "its tank, gone since, and its machine stand as last seen", f"{tank} {machine}")
    report(not records(msgs, c, 402, 8, "car"), "its car, which moves, does not")
    seen = far_view(c, hello, [12, 0])
    report({"assembling-machine-1", "storage-tank"} & (seen or set()), "and the far view keeps them", str(seen))

    # 4. The switch off: as before, all of it live.
    rcon.run("/f3d-perf team_sight off")
    said = telling(look(c, hello, BASES["zenith-ally"], 2.5), names["zenith-ally"])
    report(set(said.get("ents", [])) >= set(made["zenith-ally"]) - {"car"}, "the switch off: a base out of sight is sent", str(said)[:300])
    rcon.run(f"/f3d-perf team_sight {was}")
