"""Live check of nests a force has not seen yet (nests.lua, docs/decisions/NESTS-NOT-SEEN.md): real biters settle out of
its sight, twice; a radar sweeps the first base and the character walks up to the second."""
from __future__ import annotations

import time

import rcon

from .live_lib import mod_lua, of_type, report
from .team_sight import far_view, hover, look, telling

# Explored ground at `at`, bare, and a party told to settle there, in three places. (The bridge's own list of what its character explored
# stands in for Factorio's charting, which without a real player connected does nothing for a script.)
SETTLE = """
local x, y = %d, %d local s = game.surfaces[1]
s.request_to_generate_chunks({ x, y }, 3) s.force_generate_chunk_requests()
for _, e in pairs(s.find_entities_filtered({ area = { { x - 40, y - 40 }, { x + 40, y + 40 } } })) do
  if e.valid and e.type ~= 'character' then e.destroy() end
end
local t = {}
for i = x - 40, x + 39 do for j = y - 40, y + 39 do t[#t + 1] = { name = 'grass-1', position = { i, j } } end end
s.set_tiles(t)
local e = storage.f3d.explored or {} storage.f3d.explored = e e[1] = e[1] or {}
for cx = math.floor(x / 32) - 1, math.floor(x / 32) + 1 do
  e[1][cx] = e[1][cx] or {}
  for cy = math.floor(y / 32) - 1, math.floor(y / 32) + 1 do e[1][cx][cy] = true end
end
for k, at in pairs({ { 6, 6 }, { 26, 6 }, { 16, 26 } }) do
  local g = s.create_unit_group({ position = { x + at[1], y + at[2] }, force = 'enemy' })
  for i = 1, 5 do
    local b = s.create_entity({ name = i %% 2 == 0 and 'small-biter' or 'small-spitter', position = { x + at[1] + i - 3, y + at[2] }, force = 'enemy' })
    if b then g.add_member(b) end
  end
  g.set_command({ type = defines.command.build_base, destination = { x + at[1], y + at[2] }, distraction = defines.distraction.none, ignore_planner = true })
  g.start_moving()
end
rcon.print(1)
"""
BASE = ("local o = {} for _, e in pairs(game.surfaces[1].find_entities_filtered({ type = { 'unit-spawner', 'turret' }, force = 'enemy', "
        "area = { { %d - 40, %d - 40 }, { %d + 40, %d + 40 } } })) do o[#o + 1] = e.unit_number .. ' ' .. e.name .. ' ' .. math.floor(e.position.x) .. ' ' .. math.floor(e.position.y) end rcon.print(table.concat(o, ','))")
LISTED = "local b = (storage.f3d_nests or {})[storage.f3d.puppet.force.name] rcon.print(b and b.n or -1)"


def watch(c, hello, at, seconds):
    """The camera to the base, with every chunk biters may settle in: something built is told of only in chunks asked for."""
    msgs = look(c, hello, at, 0.2)
    c.send({"t": "sub", "c": [[at[0] // 32 + dx, at[1] // 32 + dy] for dx in range(-2, 3) for dy in range(-2, 3)]})
    return msgs + c.pump(seconds, every=hello)


def settle(c, hello, at):
    """Biters settle at `at`: {unit number: name} of what they built, where one stands, and what the client was sent."""
    mod_lua((SETTLE % at).replace("\n", " "))
    msgs, base, spot, began = [], {}, None, time.time()
    while time.time() - began < 60:
        msgs += c.pump(1.0, every=hello)
        rows = [e.split(" ") for e in mod_lua(BASE % (at * 2)).strip().split(",") if e]
        was, base = base, {int(e[0]): e[1] for e in rows}
        spot = rows and (int(rows[0][0]), int(rows[0][2]), int(rows[0][3]))
        if len(base) >= 3 and was == base:
            break
    return base, spot, msgs


def check_nests_seen(c, hello):
    was = "off" if "nests_seen=off" in rcon.run("/f3d-perf").replace(" ", "") else "on"
    rcon.run("/f3d-perf nests_seen on")
    # (Unit numbers pushed past any position or count, as team_sight.py does: one found in a message is the nest.)
    mod_lua("local c = storage.f3d.puppet c.teleport({ 0, 0 }) local n = 0 while n < 200000 do local e = c.surface.create_entity({ "
            "name = 'iron-chest', position = { 60, 60 }, force = c.force }) n = e.unit_number e.destroy() end rcon.print(n)")
    c.pump(1.0, every=hello)

    # 1. Biters settle out of sight.
    near, far = (384, 0), (0, 396)
    watch(c, hello, near, 1.0)
    base, spot, msgs = settle(c, hello, near)
    report(len(base) >= 2, "biters settle", f"{len(base)}: {sorted(set(base.values()))}")
    if not base:
        return
    listed = int(mod_lua(LISTED))
    report(listed == len(base), "each nest and worm is noted as not seen", f"{listed} of {len(base)}")
    said = telling(msgs + watch(c, hello, near, 3.0), base)
    report(not said, "none of them is in any message", str(said))
    shown = far_view(c, hello, [12, 0])
    report(shown is not None and not shown & set(base.values()), "nor in the far view", str(shown))
    got = hover(c, hello, *spot)
    report(got and set(got[0]) <= {"t", "q", "u", "k"}, "hovering one says nothing of it", str(got)[:200])

    # 2. A radar of the force's own: sent within a second or two, like something just built.
    watch(c, hello, near, 0.5)
    mod_lua("local s, f = game.surfaces[1], game.forces.player "
            "for i, e in pairs({ { 'radar', 340, 60 }, { 'substation', 336, 60 }, { 'electric-energy-interface', 336, 64 } }) do "
            "s.create_entity({ name = e[1], position = { e[2], e[3] }, force = f, raise_built = true }) end")
    began, units = time.time(), set()
    while time.time() - began < 10 and units < set(base):
        units |= {m["e"][0] for m in of_type(c.pump(0.2, every=hello), "add")} & set(base)
    report(units == set(base), "a radar's sweep shows them all", f"{len(units)} of {len(base)} after {time.time() - began:.1f} s")
    report(int(mod_lua(LISTED)) == 0, "and none is left on the list")
    shown = far_view(c, hello, [12, 0])
    report(shown is not None and shown & set(base.values()), "the far view has them", str(shown))

    # 3. Walking up to a second base.
    watch(c, hello, far, 1.0)
    base, _, msgs = settle(c, hello, far)
    said = telling(msgs, base)
    report(len(base) >= 2 and not said, "a second base out of sight is not told of", f"{len(base)}, {said}")
    chunk = {int(e[0]): (int(e[2]) // 32, int(e[3]) // 32) for e in (r.split(" ") for r in mod_lua(BASE % (far * 2)).strip().split(",") if r)}
    units = set()
    # (Two chunks each way are explored round the character: from y = 340, chunk 10, up to y = 416. The third party settles beyond.)
    for y, says in ((340, "from two chunks away, what stands in the 5 x 5 chunks round the character is sent"), (353, "walked up to, it is all sent")):
        mod_lua("storage.f3d.puppet.teleport({ 16, %d }) rcon.print(1)" % y)
        units |= {m["e"][0] for m in of_type(c.pump(1.5, every=hello), "add")} & set(base)
        near = {u for u in base if abs(chunk[u][0]) <= 2 and abs(chunk[u][1] - y // 32) <= 2}
        report(units == near and (y < 353 or near == set(base)), says, f"{len(units)} sent, {len(near)} near, {len(base)} in all, chunks {sorted(chunk.values())}")
    mod_lua("storage.f3d.puppet.teleport({ 0, 0 }) for _, e in pairs(game.surfaces[1].find_entities_filtered({ force = 'enemy', "
            "area = { { -60, -60 }, { 460, 460 } } })) do e.destroy() end "
            # (The radar and its power too: what comes after on this map would be in its sight.)
            "for _, e in pairs(game.surfaces[1].find_entities_filtered({ force = 'player', area = { { 330, 50 }, { 350, 70 } } })) do "
            "e.destroy() end rcon.print(1)")
    rcon.run(f"/f3d-perf nests_seen {was}")
