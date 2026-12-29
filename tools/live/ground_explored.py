"""Live check that what the bridge sends follows the force's chart (map_teams.lua, docs/decisions/GROUND-NOT-EXPLORED.md):
ground far away is sent and generated once the character is there, or a radar of the force."""
from __future__ import annotations

import rcon

from .live_lib import mod_lua, of_type, report

FAR = (1600, 1600)     # nobody has been there, and it isn't generated
RADAR = (0, -800)      # generated, with a chest on it, not explored
ASKED = (-800, 0)      # generated, then a script has it charted


def chunk_of(at):
    return [at[0] // 32, at[1] // 32]


def generated(at):
    return mod_lua("rcon.print(tostring(storage.f3d.puppet.surface.is_chunk_generated({ %d, %d })))" % tuple(chunk_of(at))).strip() == "true"


def look(c, hello, at, seconds, until=None):
    """The camera to the place and its chunk asked for afresh; the messages."""
    c.send({"t": "sub", "c": []})
    c.pump(0.3)
    c.send({"t": "focus", "x": at[0] * 256, "y": at[1] * 256, "r": 32})
    c.send({"t": "sub", "c": [chunk_of(at)]})
    return c.pump(seconds, every=hello, until=until)


def ground(msgs, at):
    """The last `chunk` about the place: "none", "tiles" or None."""
    said = [m for m in of_type(msgs, "chunk") if [m["cx"], m["cy"]] == chunk_of(at)]
    return None if not said else "none" if said[-1].get("none") else "tiles"


def check_ground_explored(c, hello):
    rcon.run("/f3d-perf launch chart_gate on")
    mod_lua("storage.f3d.puppet.teleport({ 0, 0 }) rcon.print(1)")
    msgs = c.pump(1.0, every=hello)
    c.send({"t": "focus", "x": 0, "y": 0, "r": 32})
    c.send({"t": "sub", "c": [[x, y] for x in range(-2, 3) for y in range(-2, 3)]})
    msgs = c.pump(8.0, every=hello)
    here = {(m["cx"], m["cy"]) for m in of_type(msgs, "chunk") if not m.get("none")}
    report(len(here) == 25, "the 5 x 5 chunks round the character come", f"{len(here)}")

    got = look(c, hello, FAR, 5.0)
    report(ground(got, FAR) == "none" and not of_type(got, "ents"), "ground far away is `none`", str(ground(got, FAR)))
    report(not generated(FAR), "and is not generated for the camera")
    mod_lua("storage.f3d.puppet.teleport({ %d, %d }) rcon.print(1)" % FAR)
    got = c.pump(15.0, every=hello, until=lambda m: m.get("t") == "chunk" and not m.get("none"))
    report(ground(got, FAR) == "tiles", "once the character is there it comes, without being asked for again")
    mod_lua("storage.f3d.puppet.teleport({ 0, 0 }) rcon.print(1)")
    c.pump(1.0, every=hello)
    report(ground(look(c, hello, FAR, 3.0), FAR) == "tiles", "and it stays explored after it left")

    x, y = RADAR
    unit = int(mod_lua(
        "local s = storage.f3d.puppet.surface s.request_to_generate_chunks({ %d, %d }, 1) s.force_generate_chunk_requests() "
        "local t = {} for i = %d, %d do for j = %d, %d do t[#t + 1] = { name = 'grass-1', position = { i, j } } end end s.set_tiles(t) "
        "local e = s.create_entity({ name = 'iron-chest', position = { %d, %d }, force = 'neutral', raise_built = true }) "
        "rcon.print(e.unit_number)" % (x, y, x - 8, x + 8, y - 8, y + 8, x, y)))
    got = look(c, hello, RADAR, 3.0)
    c.send({"t": "hinfo", "q": 1, "u": unit, "p": c.proto_id("iron-chest"), "x": x * 256 + 128, "y": y * 256 + 128})
    hover = of_type(c.pump(1.5, every=hello, until=lambda m: m.get("t") == "hinfo"), "hinfo")
    report(ground(got, RADAR) == "none" and hover and "hp" not in hover[0], "ground a script generated is `none` until explored",
           f"{ground(got, RADAR)}, {hover}")
    mod_lua("local s, f = storage.f3d.puppet.surface, storage.f3d.puppet.force "
            "for i, e in pairs({ { 'radar', %d, %d }, { 'substation', %d, %d }, { 'electric-energy-interface', %d, %d } }) do "
            "s.create_entity({ name = e[1], position = { e[2], e[3] }, force = f, raise_built = true }) end rcon.print(1)"
            % (x + 5, y, x + 5, y + 4, x + 5, y - 5))
    got = c.pump(10.0, every=hello, until=lambda m: m.get("t") == "ents" and any(r[0] == unit for r in m["e"]))
    report(any(r[0] == unit for m in of_type(got, "ents") for r in m["e"]), "a radar of the force brings it, with what stands there")

    # On a server without a player from Factorio a chart asked for is never made: does Factorio say it was asked for?
    mod_lua("local s = storage.f3d.puppet.surface s.request_to_generate_chunks({ %d, %d }, 1) s.force_generate_chunk_requests() rcon.print(1)" % ASKED)
    got = look(c, hello, ASKED, 3.0)
    report(ground(got, ASKED) == "none", "ground nobody had charted is `none`", str(ground(got, ASKED)))
    says = mod_lua("local c = storage.f3d.puppet local s, f, at = c.surface, c.force, { %d, %d } "
                   "local function say() return tostring(f.is_chunk_requested_for_charting(s, at)) .. '/' .. tostring(f.is_chunk_charted(s, at)) end "
                   "local before = say() f.chart(s, { { %d, %d }, { %d, %d } }) rcon.print(before .. ' ' .. say())"
                   % (*chunk_of(ASKED), ASKED[0] + 1, ASKED[1] + 1, ASKED[0] + 30, ASKED[1] + 30)).strip()
    got = c.pump(10.0, every=hello, until=lambda m: m.get("t") == "chunk" and not m.get("none"))
    report(ground(got, ASKED) == "tiles", "ground a script has charted comes", f"asked for / charted, before and after: {says}")

    rcon.run("/f3d-perf launch chart_gate off")
    beyond = (-1600, 1600)
    got = look(c, hello, beyond, 15.0, until=lambda m: m.get("t") == "chunk" and not m.get("none"))
    report(ground(got, beyond) == "tiles", "with the switch off `sub` alone decides")
    mod_lua("for _, e in pairs(storage.f3d.puppet.surface.find_entities_filtered({ area = { { %d, %d }, { %d, %d } } })) do "
            "if e.name == 'radar' or e.name == 'substation' or e.name == 'electric-energy-interface' or e.name == 'iron-chest' then e.destroy() end end "
            "rcon.print(1)" % (x - 12, y - 12, x + 12, y + 12))
