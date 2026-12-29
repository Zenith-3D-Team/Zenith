#!/usr/bin/env python3
"""Real headless Factorio (2.1, Space Age): what the player's hands move stays what it was, and what the character makes
by hand is counted as it landed in the bag.

    python tools/live/hands_and_crafts.py [--mod-dir DIR] [--port 34520] [--scrap 100]

Starts a scratch server of its own on a new map (tools/scratch_server.py: own folder, own ports, no window), sends the
bridge the commands the 3D client sends and reads the world over RCON. `--mod-dir` runs the same against another copy of
the bridge mod, for figures before and after a change."""
from __future__ import annotations

import argparse
import json
import pathlib
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

import scratch_server  # noqa: E402
from live import live_lib  # noqa: E402

PRELUDE = """
local c = storage.f3d.puppet local s = c.surface local main = c.get_main_inventory()
local T = storage.hands_test or {}
local function clear()
  main.clear() c.get_inventory(defines.inventory.character_trash).clear()
  if T.chest then
    T.chest.get_inventory(1).clear() T.belt.get_transport_line(1).clear() T.belt.get_transport_line(2).clear()
    T.arm.held_stack.clear()
  end
  for _, e in pairs(s.find_entities_filtered({ type = "item-entity" })) do e.destroy() end
end
"""
SETUP = """
for _, e in pairs(s.find_entities_filtered({ position = c.position, radius = 24 })) do if e ~= c then e.destroy() end end
local tiles, p = {}, { x = math.floor(c.position.x), y = math.floor(c.position.y) }
for x = -16, 16 do for y = -16, 16 do tiles[#tiles + 1] = { name = "landfill", position = { p.x + x, p.y + y } } end end
s.set_tiles(tiles) s.destroy_decoratives({ area = { { p.x - 16, p.y - 16 }, { p.x + 16, p.y + 16 } } })
s.peaceful_mode = true
c.teleport({ p.x + 0.5, p.y + 0.5 })
T = { chest = s.create_entity({ name = "steel-chest", position = { p.x + 3.5, p.y + 0.5 }, force = c.force }),
  belt = s.create_entity({ name = "transport-belt", position = { p.x + 0.5, p.y + 3.5 }, direction = 4, force = c.force }),
  arm = s.create_entity({ name = "bulk-inserter", position = { p.x - 3.5, p.y + 0.5 }, force = c.force }) }
storage.hands_test = T
c.force.bulk_inserter_capacity_bonus = 11
local out = {}
for k, e in pairs(T) do pcall(function() e.active = false end) out[k] = { e.unit_number, e.position.x, e.position.y } end
out.me = { c.position.x, c.position.y }
rcon.print(helpers.table_to_json(out))
"""
FRUIT = '{ name = "yumako", count = %d, spoil_percent = 0.5 }'
START = {
    "bag": "main.insert(" + FRUIT % 10 + ")",
    "chest": "T.chest.insert(" + FRUIT % 10 + ")",
    "belt": "for l = 1, 2 do for k = 1, 2 do T.belt.get_transport_line(l).insert_at(0.1 + 0.4 * k, " + FRUIT % 4 + ", 4) end end",
    "hand": "T.arm.held_stack.set_stack(" + FRUIT % 6 + ")",
}
# {place: [[count, spoil], ...]} of every yumako there is
READ = """
local out = {}
local function look(where, st)
  if st.valid_for_read and st.name == "yumako" then
    out[where] = out[where] or {} table.insert(out[where], { st.count, st.spoil_percent })
  end
end
for i = 1, #main do look("bag", main[i]) end
local trash = c.get_inventory(defines.inventory.character_trash) for i = 1, #trash do look("trash", trash[i]) end
local box = T.chest.get_inventory(1) for i = 1, #box do look("chest", box[i]) end
for l = 1, 2 do local line = T.belt.get_transport_line(l) for i = 1, #line do look("belt", line[i]) end end
look("hand", T.arm.held_stack)
for _, e in pairs(s.find_entities_filtered({ type = "item-entity" })) do look("ground", e.stack) end
rcon.print(helpers.table_to_json(out))
"""


class World:
    def __init__(self, server, client):
        self.server, self.client = server, client
        self.hello = {"t": "hello", "v": 1, "sid": "hands", "w": 1}

    def lua(self, code):
        one_line = " ".join(line.strip() for line in (PRELUDE + code).splitlines())
        said = self.server.rcon(f"/silent-command __factorio-3d-bridge__ {one_line}", timeout=20).strip()
        if said.startswith("Cannot execute"):
            raise RuntimeError(said)
        return said

    def send(self, msg, wait=0.25):
        self.client.send(msg)
        return self.client.pump(wait, every=(1.0, self.hello))


def moves(at):
    """(name, where the fruit starts, whose window is open or None, the command, how many go)"""
    def of(k):
        return {"u": at[k][0], "x": round(at[k][1] * 256), "y": round(at[k][2] * 256)}

    def spot(k, dx=0.0, dy=0.0):
        x, y = at[k][-2:]
        return {"x": round((x + dx) * 256), "y": round((y + dy) * 256)}
    chest, belt, arm = of("chest"), of("belt"), of("arm")
    held = {"item": "yumako", "hs": 1}
    out = [
        ("Ctrl+click into a chest", "bag", None, {"t": "fast", **chest, **held, "n": 7, "half": 0}, 7),
        ("Ctrl+right-click into a chest", "bag", None, {"t": "fast", **chest, **held, "n": 10, "half": 1}, 5),
        ("Ctrl+click out of a chest", "chest", None, {"t": "fast", **chest, "half": 0}, 10),
        ("Ctrl+right-click out of a chest", "chest", None, {"t": "fast", **chest, "half": 1}, 5),
        ("Ctrl+click onto a belt", "bag", None, {"t": "fast", **belt, **held, "n": 2, "half": 0}, 2),
        ("Ctrl+click off a belt", "belt", None, {"t": "fast", **belt, "half": 0}, 16),
        ("Ctrl+right-click off a belt", "belt", None, {"t": "fast", **belt, "half": 1}, 8),
        ("Ctrl+click on an inserter", "hand", None, {"t": "fast", **arm, "half": 0}, 6),
        ("Ctrl+right-click on an inserter", "hand", None, {"t": "fast", **arm, "half": 1}, 3),
        ("Z over a chest", "bag", None, {"t": "drop", **held, **spot("chest")}, 1),
        ("Z over the ground", "bag", None, {"t": "drop", **held, **spot("me", 3, -3)}, 1),
        ("Z over a belt", "bag", None, {"t": "drop", **held, **spot("belt")}, 1),
    ]
    for k, n in (("stack", 10), ("half", 5), ("all", 10), ("allhalf", 5)):
        out += [
            (f"window, {k}: bag to chest", "bag", chest, {"t": "xfer", "from": "main", "fi": 1, "k": k, "u": chest["u"]}, n),
            (f"window, {k}: chest to bag", "chest", chest, {"t": "xfer", "from": "chest", "fi": 1, "k": k, "u": chest["u"]}, n),
            (f"belt window, {k}", "belt", belt, {"t": "xfer", "from": "belt_1", "fi": 1, "k": k, "u": belt["u"]},
             {"stack": 4, "half": 2, "all": 8, "allhalf": 4}[k]),
            (f"inserter window, {k}", "hand", arm, {"t": "xfer", "from": "hand", "fi": 1, "k": k, "u": arm["u"]},
             {"stack": 6, "half": 3, "all": 6, "allhalf": 3}[k]),
        ]
    return out + [
        ("take button, chest", "chest", chest, {"t": "take", "u": chest["u"], "item": "yumako", "n": 4}, 4),
        ("put button, chest", "bag", chest, {"t": "put", "u": chest["u"], "item": "yumako", "n": 4}, 4),
        ("take button, belt", "belt", belt, {"t": "take", "u": belt["u"], "item": "yumako", "n": 5}, 5),
        ("take button, inserter", "hand", arm, {"t": "take", "u": arm["u"], "item": "yumako", "n": 2}, 2),
        ("click, part of a stack: bag to chest", "bag", chest,
         {"t": "move", "from": "main", "fi": 1, "to": "chest", "ti": 3, "n": 4, "u": chest["u"]}, 4),
        ("click in the belt window", "belt", belt, {"t": "move", "from": "belt_1", "fi": 1, "to": "main", "ti": 2, "u": belt["u"]}, 4),
        ("click in the belt window, one of four", "belt", belt,
         {"t": "move", "from": "belt_1", "fi": 1, "to": "main", "ti": 2, "n": 1, "u": belt["u"]}, 1),
        ("click: inserter's hand to bag", "hand", arm, {"t": "move", "from": "hand", "fi": 1, "to": "main", "ti": 2, "u": arm["u"]}, 6),
        ("click: bag to inserter's hand", "bag", arm,
         {"t": "move", "from": "main", "fi": 1, "to": "hand", "ti": 1, "n": 2, "u": arm["u"]}, 2),
    ]


def check_moves(world, at):
    for name, start, window, msg, want in moves(at):
        if window:
            world.send({"t": "open", **window}, 0.1)
        world.lua("clear() " + START[start])
        before = json.loads(world.lua(READ))
        msgs = world.send(msg)
        after = json.loads(world.lua(READ))
        if window:
            world.send({"t": "close"}, 0.05)

        def count(state, place=None):
            return sum(n for k, rows in state.items() if place in (None, k) for n, _ in rows)
        gone = count(before, start) - count(after, start)
        moved = [sp for k, rows in after.items() if k != start for _, sp in rows]
        ok = gone == want and count(before) == count(after) and all(abs(sp - 0.5) < 0.02 for sp in moved)
        spoil = "/".join(sorted({f"{100 * sp:.0f} %" for sp in moved})) or "none"
        said = [m.get("text") for m in msgs if m.get("t") == "msg"]
        live_lib.report(ok, name, f"{gone} of {want} moved, {count(before)} -> {count(after)} in all, spoiled {spoil}"
                        + (f"; {said}" if said else ""))


def check_kept(world, at):
    """What else a name and a count lose."""
    chest = {"u": at["chest"][0], "x": round(at["chest"][1] * 256), "y": round(at["chest"][2] * 256)}
    world.lua('clear() main.insert({ name = "firearm-magazine", count = 10, ammo = 3 }) '
              'local a = c.get_inventory(defines.inventory.character_ammo) a.clear() main.clear() '
              'main[1].set_stack({ name = "firearm-magazine", count = 10, ammo = 3 })')
    world.send({"t": "fast", **chest, "item": "firearm-magazine", "hs": 1, "n": 10, "half": 1})
    got = world.lua('local a, b = main[1], T.chest.get_inventory(1)[1] '
                    'rcon.print(a.count .. "@" .. a.ammo .. " " .. b.count .. "@" .. b.ammo)')
    live_lib.report(got in ("5@10 5@3", "5@3 5@10"), "ten magazines, the top one with 3 rounds, halved: 93 rounds as before", got)
    world.lua('clear() main[1].set_stack({ name = "stone-furnace", count = 10, health = 0.5 })')
    world.send({"t": "fast", **chest, "item": "stone-furnace", "hs": 1, "n": 10, "half": 1})
    got = world.lua('local b = T.chest.get_inventory(1)[1] rcon.print(b.count .. " at " .. b.health)')
    live_lib.report(got == "5 at 0.5", "damaged furnaces stay damaged", got)

    spot = {"x": round((at["me"][0] - 0.5) * 256), "y": round((at["me"][1] - 5.5) * 256)}
    world.lua('clear() main[1].set_stack({ name = "tank", health = 0.5 }) main[1].create_grid().put({ name = "battery-equipment" })')
    said = world.send({"t": "build", "item": "tank", "hs": 1, "d": 0, **spot})
    got = world.lua('local e = s.find_entities_filtered({ name = "tank" })[1] '
                    'rcon.print(e and (e.get_health_ratio() .. " " .. e.grid.count()) or "none") if e then e.destroy() end')
    live_lib.report(got == "0.5 1", "a damaged tank with a battery in its grid, built: its health and equipment",
                    got + (f" {[m.get('text') for m in said if m.get('t') == 'msg']}" if got == "none" else ""))

    # Onto its own ghost (Shift+click, then a click), the grid went with the item. The tank left in the bag is the empty one.
    for name, eq in (("tank", "battery-equipment"), ("spidertron", "fission-reactor-equipment")):
        world.lua(f'clear() main[1].set_stack({{ name = "{name}", health = 0.5 }}) '
                  f'local put = main[1].create_grid().put({{ name = "{eq}" }}) if put.max_energy > 0 then put.energy = put.max_energy / 2 end '
                  f'main[2].set_stack({{ name = "{name}" }})')
        world.send({"t": "build", "item": name, "hs": 1, "d": 0, "ghost": 1, **spot})
        ghosts = world.lua(f'rcon.print(#s.find_entities_filtered({{ ghost_name = "{name}" }}))')
        world.send({"t": "build", "item": name, "hs": 1, "d": 0, **spot})
        got = world.lua(f'local e = s.find_entities_filtered({{ name = "{name}" }})[1] local left, k = main.find_item_stack("{name}") '
                        f'rcon.print(e and (e.get_health_ratio() .. " " .. e.grid.count("{eq}")) or "none") '
                        'rcon.print(k .. " " .. (left.grid and left.grid.count() or 0)) '
                        f'rcon.print(#s.find_entities_filtered({{ ghost_name = "{name}" }})) if e then e.destroy() end')
        live_lib.report(ghosts == "1" and got.split("\n") == ["0.5 1", "2 0", "0"],
                        f"a damaged {name} with equipment, built onto its own ghost: its health and equipment, the ghost gone",
                        f"{ghosts} ghost before; {got!r}")

    world.lua('clear() T.old = s.create_entity({ name = "stone-furnace", position = { %f, %f }, force = c.force }) '
              'T.old.health = T.old.max_health / 2 main[1].set_stack({ name = "steel-furnace", count = 1 })' % (
                  spot["x"] / 256, spot["y"] / 256))
    world.send({"t": "build", "item": "steel-furnace", "hs": 1, "d": 0, **spot})
    got = world.lua('local st = main.find_item_stack("stone-furnace") rcon.print(st and st.health or "none") '
                    'for _, e in pairs(s.find_entities_filtered({ type = "furnace" })) do e.destroy() end')
    live_lib.report(got == "0.5", "a damaged furnace replaced by a better one comes back damaged", got)

    bio = json.loads(world.lua(
        'clear() for _, n in pairs({ "yumako-processing", "nutrients-from-yumako-mash" }) do c.force.recipes[n].enabled = true end '
        'local e = s.create_entity({ name = "biochamber", position = { c.position.x - 1, c.position.y - 6 }, force = c.force }) '
        'e.set_recipe("yumako-processing") e.insert({ name = "yumako", count = 8, spoil_percent = 0.5 }) T.bio = e '
        "rcon.print(helpers.table_to_json({ e.unit_number, e.position.x, e.position.y }))"))
    world.send({"t": "open", "u": bio[0], "x": round(bio[1] * 256), "y": round(bio[2] * 256)}, 0.1)
    world.send({"t": "set_recipe", "u": bio[0], "recipe": "nutrients-from-yumako-mash"})
    got = json.loads(world.lua(READ))
    world.send({"t": "close"}, 0.05)
    world.lua("T.bio.destroy()")
    rows = got.get("bag", []) if isinstance(got, dict) else []
    live_lib.report(sum(n for n, _ in rows) == 8 and all(abs(sp - 0.5) < 0.02 for _, sp in rows),
                    "a biochamber's new recipe gives its fruit back half spoiled", str(rows))


# total(name): how many of an item there are, wherever: the bag, what stands round it, its belt lines, the ground.
# placed(name): the buildings of that name but this file's own.
TOTAL = """
local function placed(name)
  local list = {}
  for _, e in pairs(s.find_entities_filtered({ position = c.position, radius = 14, force = c.force, name = name })) do
    if e ~= c and e ~= T.chest and e ~= T.belt and e ~= T.arm then list[#list + 1] = e end
  end
  return list
end
local function total(name)
  local n = main.get_item_count({ name = name, quality = "normal" })
  for _, e in pairs(s.find_entities_filtered({ position = c.position, radius = 40 })) do
    if e.type == "item-entity" then
      if e.stack.name == name then n = n + e.stack.count end
    elseif e ~= c then
      local ok, last = pcall(function() return e.get_max_inventory_index() end)
      for i = 1, ok and last or 0 do
        local inv = e.get_inventory(i)
        n = n + (inv and inv.get_item_count(name) or 0)
      end
      local okl, lines = pcall(function() return e.get_max_transport_line_index() end)
      for i = 1, okl and lines or 0 do n = n + e.get_transport_line(i).get_item_count(name) end
    end
  end
  return n
end
"""
# (what, the old ones as {name, dx, dy, d, type}, what goes in: Lua with the old ones in `o`, the item built, its d,
#  the items that must all still be there with how many, the old buildings back)
REPLACED = [
    ("40 stacks in a steel chest, an iron chest over it", [("steel-chest", 0, 0, 0)],
     'o[1].insert({ name = "iron-plate", count = 4000 })', "iron-chest", 0, {"iron-plate": 4000}, {"steel-chest": 1}),
    ("20 stacks in an iron chest, a wooden chest over it", [("iron-chest", 0, 0, 0)],
     'o[1].insert({ name = "iron-plate", count = 2000 })', "wooden-chest", 0, {"iron-plate": 2000}, {"iron-chest": 1}),
    ("four modules in an assembling machine 3, a 2 over it", [("assembling-machine-3", 0, 0, 0)],
     'o[1].get_module_inventory().insert({ name = "speed-module", count = 4 })', "assembling-machine-2", 0,
     {"speed-module": 4}, {"assembling-machine-3": 1}),
    ("a burner inserter with coal, an inserter over it", [("burner-inserter", 0, 0, 0)],
     'o[1].get_fuel_inventory().insert({ name = "coal", count = 5 })', "inserter", 0, {"coal": 5}, {"burner-inserter": 1}),
    ("an underground pair with plates in it, a belt over its entrance",
     [("underground-belt", 0, 0, 4, "input"), ("underground-belt", 4, 0, 4, "output")],
     'for l = 1, 4 do o[1].get_transport_line(l).insert_at(0.1, { name = "iron-plate", count = 1 }) end N = total("iron-plate")',
     "transport-belt", 4, {"iron-plate": None}, {"underground-belt": 1}),
    ("two full belts, a splitter over them", [("transport-belt", 0, 0, 0), ("transport-belt", 1, 0, 0)],
     'for _, b in pairs(o) do for l = 1, 2 do for k = 0, 3 do b.get_transport_line(l).insert_at(0.125 + 0.25 * k, '
     '{ name = "iron-plate", count = 1 }) end end end N = total("iron-plate")',
     "splitter", 0, {"iron-plate": None}, {"transport-belt": 2}),
    ("an underground pair, a fast underground over its entrance",
     [("underground-belt", 0, 0, 4, "input"), ("underground-belt", 4, 0, 4, "output")],
     'for l = 1, 4 do o[1].get_transport_line(l).insert_at(0.1, { name = "iron-plate", count = 1 }) end N = total("iron-plate")',
     "fast-underground-belt", 4, {"iron-plate": None}, None),
]


def check_replaced(world, at):
    """Building over something: what the new one can't hold comes to the player, with a full bag it lies on the ground."""
    x, y = at["me"][0], at["me"][1] - 5
    for full in (False, True):
        for what, olds, fill, item, d, kept, back in REPLACED:
            rows = ", ".join(f'{{ "{o[0]}", {o[1]}, {o[2]}, {o[3]}, {json.dumps(o[4]) if len(o) > 4 else "nil"} }}' for o in olds)
            first = json.loads(world.lua(TOTAL + f"""
clear() for _, e in pairs(placed(nil)) do e.destroy() end
local o, N = {{}}, nil
for i, r in pairs({{ {rows} }}) do
  o[i] = s.create_entity({{ name = r[1], position = {{ {x} + r[2], {y} + r[3] }}, direction = r[4], type = r[5], force = c.force, raise_built = true }})
end
{fill}
main[1].set_stack({{ name = "{item}", count = 5 }})
if {"true" if full else "false"} then for i = 2, #main do main[i].set_stack({{ name = "wood", count = 100 }}) end end
local u = {{}} for i, e in pairs(o) do u[i] = e.unit_number end
rcon.print(helpers.table_to_json({{ n = N or -1, x = o[1].position.x, y = o[1].position.y, u = u }}))"""))
            bx = first["x"] + (0.5 if item == "splitter" else 0)
            msgs = world.send({"t": "build", "item": item, "hs": 1, "d": d, "x": round(bx * 256), "y": round(first["y"] * 256)}, 1.0)
            names = [*kept, *{o[0] for o in olds}, item]
            got = json.loads(world.lua(TOTAL + "local out = {} for _, n in pairs({ " + ", ".join(f'"{n}"' for n in names) + " }) do "
                                       f"out[n] = total(n) end out.built, out.left = #placed('{item}'), #placed('{olds[0][0]}') "
                                       "out.u = {} for i, e in pairs(placed(nil)) do out.u[i] = e.unit_number end "
                                       "rcon.print(helpers.table_to_json(out))"))
            ok = got["built"] >= 1 and all(got[n] == (first["n"] if k is None else k) for n, k in kept.items())
            # Every new building was paid for, every old one gone came back.
            ok = ok and got[item] + got["built"] == 5 and got[olds[0][0]] + got["left"] == len(olds)
            ok = ok and (back is None or all(got[n] == k for n, k in back.items()))
            live_lib.report(ok, f"{what}{', the bag full' if full else ''}: nothing lost, nothing doubled",
                            f"{got}, before {first['n']}")
            # (With an underground its other end too, should the game replace both.)
            gone, new = set(first["u"]) - set(got["u"]), set(got["u"]) - set(first["u"])
            dels = {m["u"] for m in live_lib.of_type(msgs, "del")}
            adds = {m["e"][0] for m in live_lib.of_type(msgs, "add")}
            live_lib.report(gone <= dels and new <= adds, "  and the client hears of each old one going and each new one",
                            f"gone {gone}, del {dels}; new {new}, add {adds}")
    world.lua(TOTAL + "clear() for _, e in pairs(placed(nil)) do e.destroy() end")


def check_ghost_quality(world, at):
    """A ghost of one quality filled by hand with another: what was in the hand stands there, set as the ghost was."""
    x, y = at["me"][0], at["me"][1] - 5
    spot = {"x": round(x * 256), "y": round(y * 256)}
    # (An assembling machine: its recipe, a wire and a module request. The others have no fast replace: a biolab with a
    # module request, a display panel and a rocket turret on a wire.)
    for name, recipe, modules, wired in (("assembling-machine-2", "iron-gear-wheel", "crafter_modules", True),
                                         ("biolab", None, "lab_modules", False), ("display-panel", None, None, True),
                                         ("rocket-turret", None, None, True)):
        for gq, q in (("normal", "legendary"), ("legendary", "normal")):
            world.lua(TOTAL + f"""
clear() for _, e in pairs(placed(nil)) do e.destroy() end
local pole = s.create_entity({{ name = "medium-electric-pole", position = {{ {x} + 3, {y} }}, force = c.force }})
local g = s.create_entity({{ name = "entity-ghost", inner_name = "{name}", position = {{ {x}, {y} }}, quality = "{gq}", force = c.force, raise_built = true }})
{f'g.set_recipe("{recipe}")' if recipe else ''}
{f'g.insert_plan = {{ {{ id = {{ name = "speed-module" }}, items = {{ in_inventory = {{ {{ inventory = defines.inventory.{modules}, stack = 0, count = 1 }} }} }} }} }}' if modules else ''}
if {"true" if wired else "false"} then
  g.get_wire_connector(defines.wire_connector_id.circuit_red, true).connect_to(pole.get_wire_connector(defines.wire_connector_id.circuit_red, true))
end
main[1].set_stack({{ name = "{name}", count = 2, quality = "{q}", health = 0.5 }})""")
            world.send({"t": "build", "item": name, "hs": 1, "q": q, "d": 0, **spot})
            got = world.lua(TOTAL + f"""
local list = placed("{name}") local e = list[1]
local r = e and e.type == "assembling-machine" and e.get_recipe()
local proxy = e and e.item_request_proxy
local red = e and e.get_wire_connector(defines.wire_connector_id.circuit_red, false)
rcon.print(#list .. " " .. (e and e.quality.name .. " " .. e.get_health_ratio() or "-") .. " " .. (r and r.name or "-") .. " "
  .. (proxy and proxy.item_requests[1] and proxy.item_requests[1].name or "-") .. " " .. (red and red.connection_count or 0) .. " "
  .. main.get_item_count({{ name = "{name}", quality = "{q}" }}) .. " " .. main.get_item_count({{ name = "{name}", quality = "{gq}" }}) .. " "
  .. #s.find_entities_filtered({{ ghost_name = "{name}" }}))""")
            want = f"1 {q} 0.5 {recipe or '-'} {'speed-module' if modules else '-'} {1 if wired else 0} 1 0 0"
            live_lib.report(got == want, f"a {q} {name} onto a {gq} ghost: that one, with the ghost's settings, one paid", f"{got}; wanted {want}")
    world.lua(TOTAL + "clear() for _, e in pairs(placed(nil)) do e.destroy() end")


def check_carriage_ghosts(world, at):
    """A pasted train filled in by hand, carriage by carriage: it is the train the blueprint was made of. (Carriages have a
    grid where main() gave them one, as some mods do.)"""
    world.lua("clear() T.rail_y = math.floor((c.position.y - 6) / 2) * 2 + 1 T.rail_x = math.floor(c.position.x / 2) * 2 + 1 "
              'for i = -7, 7 do s.create_entity({ name = "straight-rail", position = { T.rail_x + 2 * i, T.rail_y }, direction = 4, force = c.force }) end')
    # What there is to know of the train on the track (its carriages from the west) and the ghosts left.
    read = """
local area = { { T.rail_x - 14, T.rail_y - 2 }, { T.rail_x + 14, T.rail_y + 2 } }
local out, stock = {}, s.find_entities_filtered({ area = area, type = { "locomotive", "cargo-wagon" } })
table.sort(stock, function(a, b) return a.position.x < b.position.x end)
for i, e in ipairs(stock) do
  local r = { e.name, e.orientation, e.color and math.floor(e.color.g * 100) or -1 }
  if e.type == "cargo-wagon" then
    local inv = e.get_inventory(defines.inventory.cargo_wagon)
    local f = inv.get_filter(3)
    r[4], r[5] = f and f.name or "-", inv.get_bar()
  else
    local sch = e.train.get_schedule()
    r[4], r[5], r[6], r[7] = sch.group, #(sch.get_records() or {}), #sch.get_interrupts(), #e.train.carriages
    r[9] = e.train.manual_mode
    r[8] = e.item_request_proxy and e.item_request_proxy.item_requests[1] and e.item_request_proxy.item_requests[1].name or "-"
  end
  out[i] = r
end
local ghosts = {}
for _, g in pairs(s.find_entities_filtered({ area = area, type = "entity-ghost" })) do ghosts[#ghosts + 1] = { g.ghost_name, g.position.x, g.position.y } end
rcon.print(helpers.table_to_json({ train = out, ghosts = ghosts }))"""
    paste = """
local bp = game.create_inventory(1)
bp[1].set_stack("blueprint")
if T.train_bp then bp[1].import_stack(T.train_bp) else
  local loco = s.create_entity({ name = "locomotive", position = { T.rail_x - 4, T.rail_y }, orientation = 0.75, force = c.force })
  local wagon = s.create_entity({ name = "cargo-wagon", position = { T.rail_x + 3, T.rail_y }, orientation = 0.75, force = c.force })
  loco.color = { 0, 1, 0, 1 }
  loco.train.group = "by hand"
  local sch = loco.train.get_schedule()
  sch.add_record({ station = "A", wait_conditions = { { type = "full" } } }) sch.add_record({ station = "B" })
  sch.add_interrupt({ name = "fuel", conditions = { { type = "empty" } }, targets = { { station = "F" } } })
  local inv = wagon.get_inventory(defines.inventory.cargo_wagon)
  inv.set_filter(3, "iron-plate") inv.set_bar(11)
  loco.get_fuel_inventory().insert({ name = "coal", count = 5 })
  local area = { { T.rail_x - 9, T.rail_y - 2 }, { T.rail_x + 8, T.rail_y + 2 } }
  bp[1].create_blueprint({ surface = s, force = c.force, area = area, include_trains = true, include_fuel = true })
  T.train_bp = bp[1].export_stack()
  loco.destroy() wagon.destroy()
end
local area = { { T.rail_x - 14, T.rail_y - 2 }, { T.rail_x + 14, T.rail_y + 2 } }
for _, e in pairs(s.find_entities_filtered({ area = area, type = { "locomotive", "cargo-wagon", "entity-ghost" } })) do e.destroy() end
bp[1].build_blueprint({ surface = s, force = c.force, position = { T.rail_x, T.rail_y }, build_mode = defines.build_mode.forced })
bp.destroy()
"""
    world.lua(paste)
    world.lua('for _, g in pairs(s.find_entities_filtered({ type = "entity-ghost", force = c.force })) do g.revive({ raise_revive = true }) end')
    want = json.loads(world.lua(read))  # (as robots build it)
    live_lib.report(len(want["train"]) == 2 and not want["ghosts"], "a blueprint's train built as robots build it: a locomotive and a wagon", str(want))
    for q in ("normal", "legendary"):
        world.lua(paste)
        ghosts = json.loads(world.lua(read))["ghosts"]
        world.lua(f'clear() for _, n in pairs({{ "locomotive", "cargo-wagon" }}) do main.insert({{ name = n, count = 2, quality = "{q}" }}) end')
        # (A wagon held over the locomotive's ghost, on the same rails: the ghost must outlive it.)
        loco = next(g for g in ghosts if g[0] == "locomotive")
        for name, x, y in ghosts:
            world.send({"t": "build", "item": name, "q": q, "d": 4, "x": round((x + 1.7) * 256), "y": round(y * 256)})
        got = json.loads(world.lua(read))
        left = world.lua(f'rcon.print(main.get_item_count({{ name = "locomotive", quality = "{q}" }}) .. " " .. main.get_item_count({{ name = "cargo-wagon", quality = "{q}" }}))')
        live_lib.report(got["train"] == want["train"] and not got["ghosts"] and left == "1 1",
                        f"{q} carriages built by hand on a pasted train's ghosts: the same train, one of each paid",
                        f"{got}, left {left}; robots built {want}")
        world.lua(paste)
        world.send({"t": "build", "item": "cargo-wagon", "q": q, "d": 4, "x": round(loco[1] * 256), "y": round(loco[2] * 256)})
        got = json.loads(world.lua(read))
        live_lib.report(any(g[0] == "locomotive" for g in got["ghosts"]), f"a {q} wagon built over the locomotive's ghost leaves the ghost", str(got))
    # With a used battery in the carriage's item.
    for q in ("normal", "legendary"):
        world.lua(paste)
        world.lua(f"""clear() for i, n in pairs({{ "locomotive", "cargo-wagon" }}) do
  main[i].set_stack({{ name = n, quality = "{q}" }})
  main[i].create_grid().put({{ name = "battery-equipment", quality = "rare", position = {{ 1, 0 }} }}).energy = 12345
end""")
        for name, x, y in json.loads(world.lua(read))["ghosts"]:
            world.send({"t": "build", "item": name, "q": q, "hs": 1 if name == "locomotive" else 2, "d": 4, "x": round(x * 256), "y": round(y * 256)})
        got = json.loads(world.lua(read))
        grids = world.lua("""local out = {}
for _, e in pairs(s.find_entities_filtered({ position = c.position, radius = 24, type = { "locomotive", "cargo-wagon" } })) do
  local own = {}
  for _, eq in pairs(e.grid and e.grid.equipment or {}) do own[#own + 1] = eq.name .. " " .. eq.quality.name .. " " .. math.floor(eq.energy) .. " " .. eq.position.x end
  out[#out + 1] = e.quality.name .. " " .. table.concat(own, "+")
end
rcon.print(table.concat(out, ", ") .. "; left " .. main.get_item_count("locomotive") + main.get_item_count("cargo-wagon") .. " " .. main.get_item_count("battery-equipment"))""")
        one = f"{q} battery-equipment rare 12345 1"
        live_lib.report(got["train"] == want["train"] and not got["ghosts"] and grids == f"{one}, {one}; left 0 0",
                        f"{q} carriages with a battery in their items on a pasted train's ghosts: the same train, their batteries in them",
                        f"{got}, {grids}; robots built {want}")
    # Rails laid under a pasted train, by hand on their ghosts in another quality and by the rail planner.
    for how in ("a legendary rail on a rail's ghost", "the rail planner's rail"):
        world.lua(paste)
        left = world.lua("""clear()
local rail = s.find_entities_filtered({ name = "straight-rail", position = { T.rail_x - 4, T.rail_y } })[1]
T.at = { x = rail.position.x, y = rail.position.y, d = rail.direction } rail.destroy()
main.insert({ name = "rail", count = 5 }) main.insert({ name = "rail", count = 5, quality = "legendary" })
rcon.print(helpers.table_to_json(T.at))""")
        spot = json.loads(left)
        fx, fy = round(spot["x"] * 256), round(spot["y"] * 256)
        if "planner" in how:
            world.send({"t": "rails", "item": "rail", "l": [["straight-rail", fx, fy, spot["d"]]]})
        else:
            world.lua('s.create_entity({ name = "entity-ghost", inner_name = "straight-rail", position = T.at, direction = T.at.d, force = c.force })')
            world.send({"t": "build", "item": "rail", "q": "legendary", "d": spot["d"], "x": fx, "y": fy})
        got = json.loads(world.lua(read))
        laid = world.lua('local r = s.find_entities_filtered({ name = "straight-rail", position = T.at }) rcon.print(#r .. " " .. (r[1] and r[1].quality.name or "-"))')
        live_lib.report(sorted(g[0] for g in got["ghosts"]) == ["cargo-wagon", "locomotive"] and laid == ("1 normal" if "planner" in how else "1 legendary"),
                        f"{how} under a pasted train leaves its ghosts", f"{got['ghosts']}, rails there: {laid}")
        world.lua('for _, r in pairs(s.find_entities_filtered({ name = "straight-rail", position = T.at })) do r.destroy() end '
                  's.create_entity({ name = "straight-rail", position = T.at, direction = T.at.d, force = c.force })')
    world.lua('clear() for _, e in pairs(s.find_entities_filtered({ position = c.position, radius = 24, '
              'type = { "locomotive", "cargo-wagon", "entity-ghost", "straight-rail", "item-request-proxy" } })) do e.destroy() end')


# What a vehicle or its ghost is set to: its name, the trunk's first filter, its requests, its equipment, the wished for.
VEHICLE = """
local function set_to(e)
  local out = {}
  local function add(f) local ok, v = pcall(f) out[#out + 1] = ok and v and tostring(v) or "-" end
  add(function() return e.entity_label end)
  add(function() local f = e.get_inventory(defines.inventory[e.type == "car" and "car_trunk" or "spider_trunk"]).get_filter(1) return f and (type(f.name) == "string" and f.name or f.name.name) end)
  add(function()
    local n = 0
    for _, sec in pairs(e.get_logistic_sections().sections) do for _, f in pairs(sec.filters) do n = n + (f.min or 0) end end
    return n
  end)
  local own, wished = 0, 0
  pcall(function() for _, eq in pairs(e.grid.equipment) do
    if eq.type == "equipment-ghost" then wished = wished + 1 else own = own + 1 end
  end end)
  out[4], out[5] = own, wished
  return table.concat(out, " ")
end
"""


def check_vehicle_ghosts(world, at):
    """A tank or spidertron onto a pasted ghost with a trunk filter, requests and equipment: its item's own stays, what the
    item lacks is the ghost's. What the ghost is set to is read off a second one the game itself revives: a ghost shows
    neither its trunk nor its grid. Ghosts stand where the vehicle stood: where the bridge builds one, or anywhere."""
    # (The bridge puts a tank on x whole, y half and a spidertron on x and y whole.)
    for off, where in ((None, ""), ((0.3, 0.2), " that stands between the tiles")):
        check_vehicle_ghosts_at(world, at, off, where)


def check_vehicle_ghosts_at(world, at, off, where):
    items = (("with a battery in its grid", "", 'main[1].create_grid().put({ name = "battery-equipment" })'),
             ("with a name, mined", "Ann", None), ("of another quality, with nothing of its own", "", ""))
    for name in ("tank", "spidertron"):
        x, y = int(at["me"][0]), int(at["me"][1]) - 5
        if off:
            x, y = x + off[0], y + off[1]
        elif name == "tank":
            y += 0.5
        for what, label, equip in items:
            if label and name == "tank":
                continue
            q = "rare" if equip == "" else "normal"
            before = json.loads(world.lua(TOTAL + VEHICLE + f"""
clear() for _, e in pairs(placed(nil)) do e.destroy() end
local spot = {{ {x}, {y} }}
local v = s.create_entity({{ name = "{name}", position = spot, force = c.force }})
v.get_inventory(defines.inventory[v.type == "car" and "car_trunk" or "spider_trunk"]).set_filter(1, "iron-plate")
v.grid.put({{ name = "energy-shield-equipment" }})
pcall(function()
  local secs = v.get_logistic_sections() local sec = secs.get_section(1) or secs.add_section()
  sec.set_slot(1, {{ value = {{ type = "item", name = "iron-plate", quality = "normal" }}, min = 50 }})
end)
local inv = game.create_inventory(1) inv[1].set_stack({{ name = "blueprint" }})
inv[1].create_blueprint({{ surface = s, force = c.force, area = {{ {{ {x} - 1, {y} - 1 }}, {{ {x} + 1, {y} + 1 }} }} }})
v.destroy()
local function paste() return inv[1].build_blueprint({{ surface = s, force = c.force, position = spot, build_mode = defines.build_mode.forced }})[1] end
local _, by_game = paste().revive() local set = set_to(by_game) by_game.destroy()
local g = paste()
inv.destroy()
if {"true" if label else "false"} then
  local e = s.create_entity({{ name = "{name}", position = {{ {x} + 6, {y} }}, force = c.force }})
  e.entity_label = "{label}" c.mine_entity(e, true)
else
  main[1].set_stack({{ name = "{name}", quality = "{q}" }}) {equip or ""}
end
rcon.print(helpers.table_to_json(g and {{ x = g.position.x, y = g.position.y, set = set }} or {{}}))"""))
            if not before:
                live_lib.report(False, f"a {name} {what}, onto a pasted ghost{where}", "no ghost was pasted")
                continue
            world.send({"t": "build", "item": name, "q": q, "d": 0, "x": round(before["x"] * 256), "y": round(before["y"] * 256)})
            got = world.lua(TOTAL + VEHICLE + f'local e = placed("{name}")[1] rcon.print(e and e.quality.name .. " " .. set_to(e) or "none") '
                            f'rcon.print(#s.find_entities_filtered({{ ghost_name = "{name}" }}) .. " " .. main.get_item_count({{ name = "{name}", quality = "{q}" }}) .. " " .. #placed("{name}"))')
            want = before["set"].split(" ")
            if label:
                want[0] = label
            if equip:
                want[3], want[4] = "1", "0"
            live_lib.report(got.split("\n") == [" ".join([q, *want]), "0 0 1"], f"a {name} {what}, onto a pasted ghost{where}: its own, and else the ghost's",
                            f"{got!r}; the ghost {before['set']!r}, wanted {' '.join(want)!r}")
    world.lua(TOTAL + "clear() for _, e in pairs(placed(nil)) do e.destroy() end")


def check_under(world, at):
    """What lies on the ground where something is built: still there or with the player, once."""
    x, y = at["me"][0], at["me"][1] - 5
    for what, name, q, fill, ghost in (
            ("a tank with a battery onto its ghost", "tank", "normal", 'main[1].create_grid().put({ name = "battery-equipment" })', True),
            ("a rare display panel onto a normal ghost", "display-panel", "rare", "", True),
            ("an assembling machine onto its ghost", "assembling-machine-2", "normal", "", True),
            ("an assembling machine on free ground", "assembling-machine-2", "normal", "", False)):
        before = json.loads(world.lua(TOTAL + f"""
clear() for _, e in pairs(placed(nil)) do e.destroy() end
main[1].set_stack({{ name = "{name}", quality = "{q}" }}) {fill}
local g = {"true" if ghost else "false"} and s.create_entity({{ name = "entity-ghost", inner_name = "{name}", position = {{ {x}, {y} }}, force = c.force, raise_built = true }})
local at = g and g.position or {{ x = {x}, y = {y} }}
for i = 0, 2 do s.create_entity({{ name = "item-on-ground", position = {{ at.x - 0.2 + 0.2 * i, at.y }}, stack = {{ name = "iron-plate", count = 1 }} }}) end
rcon.print(helpers.table_to_json({{ n = total("iron-plate"), x = at.x, y = at.y }}))"""))
        world.send({"t": "build", "item": name, "hs": 1, "q": q, "d": 0, "x": round(before["x"] * 256), "y": round(before["y"] * 256)})
        got = world.lua(TOTAL + f'rcon.print(#placed("{name}") .. " " .. total("iron-plate") .. " " .. main.get_item_count("iron-plate"))').split(" ")
        live_lib.report(before["n"] > 0 and got[:2] == ["1", str(before["n"])], f"{what}, plates lying there: none lost, none doubled",
                        f"{before['n']} before; built, plates, of them in the bag: {got}")
    world.lua(TOTAL + "clear() for _, e in pairs(placed(nil)) do e.destroy() end")


def check_scrap(world, at, scrap, full=False):
    """`full`: with a full bag, where a craft that is done waits with its product until there is room."""
    chest = {"u": at["chest"][0], "x": round(at["chest"][1] * 256), "y": round(at["chest"][2] * 256)}
    world.lua('clear() local f = c.force f.recipes["scrap-recycling"].enabled = true local t = f.technologies["holmium-processing"] '
              "for _, p in pairs(t.prerequisites) do p.researched = true end t.researched = false "
              f'main.insert({{ name = "scrap", count = {scrap} }}) '
              'T.chest.insert({ name = "iron-gear-wheel", count = 30 }) main.insert({ name = "stone", count = 30 })')
    if full:
        world.lua('for i = 1, #main do if not main[i].valid_for_read then main[i].set_stack({ name = "wood", count = 100 }) end end')
    # {"b": bag and chest, "m": counted as made, "u": counted as used, "q": crafts to go, "h": holmium researched}
    read = """
local names, out = { "scrap" }, { b = {}, m = {}, u = {}, q = 0, h = c.force.technologies["holmium-processing"].researched }
for _, p in pairs(prototypes.recipe["scrap-recycling"].products) do names[#names + 1] = p.name end
local st = c.force.get_item_production_statistics(s)
for _, n in pairs(names) do
  out.b[n] = c.get_item_count(n) + T.chest.get_item_count(n)
  out.m[n] = st.get_input_count(n) out.u[n] = st.get_output_count(n)
end
for _, q in pairs(c.crafting_queue or {}) do out.q = out.q + q.count end
rcon.print(helpers.table_to_json(out))
"""
    first = json.loads(world.lua(read))
    world.send({"t": "craft", "recipe": "scrap-recycling", "n": scrap}, 0.1)
    early, now, turn = False, first, 0
    while turn < scrap * 2:
        now = json.loads(world.lua(read))
        if now["h"] and now["b"]["holmium-ore"] == 0:
            early = True
        if now["q"] == 0 and turn:
            break
        if full:  # a stack of wood goes every second or so
            if turn % 8 == 7:
                world.lua("main.remove({ name = 'wood', count = 100 })")
            world.client.pump(0.12, every=(1.0, world.hello))
            turn += 1
            continue
        # The player moves the same things about while it goes on.
        world.send([{"t": "fast", **chest, "half": 1}, {"t": "fast", **chest, "item": "stone", "n": 3, "half": 0},
                    {"t": "fast", **chest, "item": "iron-gear-wheel", "n": 5, "half": 0}][turn % 3], 0.12)
        turn += 1
    world.client.pump(0.3)
    now = json.loads(world.lua(read))
    landed = {n: now["b"][n] - first["b"][n] for n in now["b"] if n != "scrap"}
    made = {n: now["m"][n] - first["m"][n] for n in landed}
    used = now["u"]["scrap"] - first["u"]["scrap"]
    live_lib.report(made == landed and used == scrap, f"{scrap} scrap by hand{', the bag full' if full else ''}: counted as made what landed in the bag",
                    f"landed {landed}; counted {made}; scrap used {used}; {turn} moves meanwhile")
    if full:
        return
    live_lib.report(not early and now["h"] == (now["b"]["holmium-ore"] > 0),
                    "Holmium processing opens with the first real holmium ore, not before",
                    f"researched {now['h']}, ore in the bag {now['b']['holmium-ore']}, open before any ore: {early}")


def grid_mod(folder):
    """A mod that gives locomotives and wagons an equipment grid, as several do."""
    mod = pathlib.Path(folder) / "f3d-carriage-grids"
    mod.mkdir()
    info = {"name": mod.name, "version": "0.0.1", "title": "Carriage grids", "author": "Zenith", "factorio_version": "2.1", "dependencies": ["base"]}
    (mod / "info.json").write_text(json.dumps(info), encoding="utf-8")
    (mod / "data.lua").write_text("".join(f'data.raw["{t}"]["{t}"].equipment_grid = "medium-equipment-grid"\n' for t in ("locomotive", "cargo-wagon")),
                                  encoding="utf-8")
    return mod


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mod-dir", type=pathlib.Path, default=scratch_server.DEFAULT_MOD_DIR)
    ap.add_argument("--port", type=int, default=34520, help="first of the four ports it uses")
    ap.add_argument("--scrap", type=int, default=100)
    args = ap.parse_args()
    with tempfile.TemporaryDirectory(prefix="zenith-carriage-grids-") as folder:
        server = scratch_server.ScratchServer(udp_port=args.port, game_port=args.port + 1, rcon_port=args.port + 2,
                                              mod_dir=args.mod_dir, extra_mods=[grid_mod(folder)], seed=7)
        try:
            server.start(wait_timeout=90)
            world = World(server, live_lib.Client(args.port, args.port + 3))
            server.rcon("/silent-command rcon.print(1)")  # (the first one only warns)
            world.client.pump(15, until=lambda m: m.get("t") == "me", every=(1.0, world.hello))
            at = json.loads(world.lua(SETUP))
            world.client.pump(1.0, every=(1.0, world.hello))
            # (The chunks round the character are watched, or no `add` and no `del` is for this client.)
            me = at["me"]
            live_lib.report(live_lib.watch_around(world.client, (1.0, world.hello), me[0], me[1]), "the chunks round the character arrive")
            check_moves(world, at)
            check_kept(world, at)
            check_replaced(world, at)
            check_ghost_quality(world, at)
            check_carriage_ghosts(world, at)
            check_vehicle_ghosts(world, at)
            check_under(world, at)
            check_scrap(world, at, args.scrap)
            check_scrap(world, at, 40, full=True)
            status = server.rcon("/f3d-status")
            live_lib.report("ERROR: step" not in status, "no step of the bridge failed",
                            " | ".join(line for line in status.splitlines() if "ERROR: step" in line)[:500])
        finally:
            server.cleanup()
    print(f"{sum(live_lib.results)} of {len(live_lib.results)} passed")
    return 0 if all(live_lib.results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
