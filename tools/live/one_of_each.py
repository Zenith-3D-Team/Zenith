#!/usr/bin/env python3
"""Real headless Factorio (2.1, Space Age): what the bridge builds, sets and pastes leaves every item in the world once.

    python tools/live/one_of_each.py [--mod-dir DIR] [--port 34560] [--only ground,wide,recipes,save,platform,capsules]

ground: things lie where a building goes up (belts, undergrounds, splitters, loaders, a chest; on bare ground, on its ghost,
on a ghost of another quality): all of them are there afterwards, once. recipes: a machine's recipe changed in reach and out
of it, by its window, pasted settings and a blueprint: what comes out is in the bag only when the character reaches the
machine. wide: a belt in the one gap of a field of belts and of a small island, things with data of their own (equipment,
blueprints, a book), a build that fails, and what a build costs among 6,241 loose things. save: the same counts after a save and a load. platform: nobody goes up without a rocket. capsules: their cooldown.
Its own scratch server, as tools/live/hands_and_crafts.py."""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

import scratch_server  # noqa: E402
from live import live_lib  # noqa: E402
from live.hands_and_crafts import SETUP, World  # noqa: E402

# census(): {"name/quality": n, ...} of every item there is, with the equipment they hold; and where. Magazines and repair
# packs by their rounds and what is left of them: the game makes one of two used ones that meet in the bag.
CENSUS = """
local function census()
  local all, where = {}, { bag = 0, ground = 0, belt = 0, machine = 0 }
  local function add(k, n) all[k] = (all[k] or 0) + n end
  local function look(st, at)
    if not st.valid_for_read then return end
    local k = st.name .. "/" .. st.quality.name
    where[at] = where[at] + st.count
    if st.type == "ammo" then add(k .. " rounds", (st.count - 1) * st.prototype.magazine_size + st.ammo)
    elseif st.type == "repair-tool" then add(k .. " wear", (st.count - 1) * 300 + math.floor(st.durability + 0.5))
    else add(k, st.count) end
    if st.spoil_percent > 0 then add(k .. " spoiling", st.count) end
    if st.is_blueprint or st.is_blueprint_book then add(k .. " " .. st.export_stack(), 1) end
    if st.grid then for _, eq in pairs(st.grid.equipment) do add(k .. " with " .. eq.name, 1) end end
  end
  for i = 1, c.get_max_inventory_index() do local v = c.get_inventory(i) for j = 1, v and #v or 0 do look(v[j], "bag") end end
  for _, sf in pairs(game.surfaces) do
    for _, e in pairs(sf.find_entities_filtered({ type = "item-entity" })) do look(e.stack, "ground") end
    for _, e in pairs(sf.find_entities_filtered({ type = { "transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "linked-belt", "lane-splitter" } })) do
      for i = 1, e.get_max_transport_line_index() do
        local line = e.get_transport_line(i) for j = 1, #line do look(line[j], "belt") end
      end
    end
    for _, e in pairs(sf.find_entities_filtered({ type = { "container", "assembling-machine" } })) do
      for i = 1, e.get_max_inventory_index() do local v = e.get_inventory(i) for j = 1, v and #v or 0 do look(v[j], "machine") end end
    end
  end
  return { all = all, where = where }
end
"""
WIPE = """
for _, sf in pairs({ s }) do for _, e in pairs(sf.find_entities_filtered({ position = c.position, radius = 14 })) do if e ~= c then e.destroy() end end end
storage.hands_test = nil for i = 1, c.get_max_inventory_index() do local v = c.get_inventory(i) if v then v.clear() end end
"""
KINDS = ("underground-belt", "express-underground-belt", "transport-belt", "splitter", "loader", "loader-1x1", "linked-belt", "lane-splitter",
         "steel-chest", "assembling-machine-2")
THINGS = ('{ name = "iron-plate", count = 1 }', '{ name = "firearm-magazine", count = 1, ammo = 4 }', '{ name = "yumako", count = 1, spoil_percent = 0.5 }',
          '{ name = "repair-pack", count = 1, durability = 30 }', '{ name = "copper-plate", count = 1, quality = "rare" }')


class Checks:
    def __init__(self, world, at):
        self.world, (self.x, self.y) = world, at["me"]

    def lua(self, code):
        return self.world.lua(CENSUS + code)

    def census(self):
        return json.loads(self.lua("rcon.print(helpers.table_to_json(census()))"))

    def fx(self, dx, dy):
        return {"x": round((self.x + dx) * 256), "y": round((self.y + dy) * 256)}

    def same(self, what, was, but=()):
        now = self.census()
        a, b = ({k: v for k, v in c["all"].items() if k.split("/")[0] not in but} for c in (was, now))
        differ = {k: (a.get(k, 0), b.get(k, 0)) for k in sorted({*a, *b}) if a.get(k, 0) != b.get(k, 0)}
        plain = [sum(v for k, v in c.items() if " " not in k) for c in (a, b)]
        live_lib.report(not differ, f"{what}: {plain[0]} items before, {plain[1]} after", f"{now['where']}; differ (before, after): {differ}")
        return now

    def lie(self, stacks, dx, dy):
        """These stacks on the ground close round that spot."""
        self.lua(f"""local n = 0 for _, st in ipairs({{ {', '.join(stacks)} }}) do
local px, py = {self.x + dx} + (n % 3 - 1) * 0.3, {self.y + dy} + (math.floor(n / 3) - 1) * 0.3 n = n + 1
local e = s.create_entity({{ name = "item-on-ground", position = {{ px, py }}, stack = st }}) end""")

    def ground(self):
        for kind in KINDS:
            if self.lua(f'rcon.print(prototypes.entity["{kind}"] and prototypes.item["{kind}"] and 1 or 0)') != "1":
                print(f"  ({kind}: not in this game)")
                continue
            for ghost, quality in ((None, "normal"), ("normal", "normal"), ("legendary", "normal"), ("normal", "uncommon")):
                for heap in (False, True):
                    self.lua(WIPE)
                    self.lua(f'main[1].set_stack({{ name = "{kind}", count = 2, quality = "{quality}" }})')
                    # (a splitter and other even ones stand between two tiles)
                    if ghost:
                        self.lua(f"""s.create_entity({{ name = "entity-ghost", inner_name = "{kind}", position = {{ {self.x + 4}, {self.y - 3} }},
direction = 0, force = c.force, quality = "{ghost}", raise_built = true }})""")
                    at = self.lua(f"""local g = s.find_entities_filtered({{ type = "entity-ghost" }})[1]
rcon.print((g and g.position.x - c.position.x or 4) .. " " .. (g and g.position.y - c.position.y or -3))""")
                    dx, dy = (float(v) for v in at.split())
                    self.lie(['{ name = "iron-plate", count = 100 }', '{ name = "coal", count = 50 }', THINGS[1].replace("count = 1", "count = 9")] if heap else [*THINGS, *THINGS[:4]], dx, dy)
                    self.world.client.pump(0.1, every=(1.0, self.world.hello))
                    was = self.census()
                    self.world.send({"t": "build", "item": kind, "q": quality, "d": 0, "hs": 1, **self.fx(dx, dy)}, 0.3)
                    made = self.lua(f'rcon.print(s.count_entities_filtered({{ name = "{kind}", quality = "{quality}" }}))')
                    self.same(f"{quality} {kind} on {ghost + ' ghost' if ghost else 'bare ground'}, {'heaps' if heap else 'single things'}"
                              + ("" if made == "1" else f" (NOT BUILT: {made})"), was, but=(kind,))

    def armour(self):
        self.lua(WIPE + """main[1].set_stack({ name = "underground-belt", count = 1 })
s.create_entity({ name = "entity-ghost", inner_name = "underground-belt", position = { c.position.x + 4, c.position.y - 3 }, force = c.force, quality = "rare" })
main[2].set_stack({ name = "power-armor-mk2", count = 1 }) main[2].grid.put({ name = "fission-reactor-equipment" }) main[2].grid.put({ name = "battery-equipment" })
local lying = s.spill_item_stack({ position = { c.position.x + 4, c.position.y - 3 }, stack = main[2] }) main[2].clear()
lying[1].teleport({ c.position.x + 4, c.position.y - 3 }) rcon.print(#lying)""")
        was = self.census()
        self.world.send({"t": "build", "item": "underground-belt", "d": 0, "hs": 1, **self.fx(4, -3)}, 0.3)
        self.same("an armour with equipment under an underground belt", was, but=("underground-belt",))

    def pairs(self):
        """The new end joins one that has things on it, or stands between two that are joined."""
        for between, kind in ((False, "output"), (True, "output"), (True, "input")):
            self.lua(WIPE + f"""main[1].set_stack({{ name = "underground-belt", count = 1 }})
local x, y = {self.x + 4}, {self.y - 3}
local a = s.create_entity({{ name = "underground-belt", position = {{ x, y + 2 }}, direction = 0, type = "input", force = c.force }})
{f'local b = s.create_entity({{ name = "underground-belt", position = {{ x, y - 2 }}, direction = 0, type = "output", force = c.force }})' if between else ''}
for i = 1, a.get_max_transport_line_index() do local line = a.get_transport_line(i)
for k = 0, 8 do line.insert_at(k * 0.25 + 0.05, {{ name = "iron-plate", count = 1 }}, 1) end end
s.create_entity({{ name = "entity-ghost", inner_name = "underground-belt", position = {{ x, y }}, direction = 0, type = "{kind}", force = c.force, quality = "rare" }})""")
            self.lie(THINGS, 4, -3)
            was = self.census()
            self.world.send({"t": "build", "item": "underground-belt", "d": 0, "hs": 1, **self.fx(4, -3)}, 0.3)
            self.same(f"an underground belt {'between two joined ones' if between else 'joining one'} with plates on it, as {kind}", was, but=("underground-belt",))
        # Belts all round: what the new one doesn't take is pushed past them, however far; it isn't lost then, nor given.
        self.lua(WIPE + f'''main[1].set_stack({{ name = "underground-belt", count = 1 }}) local x, y = {self.x + 4}, {self.y - 3}
for i = -11, 7 do for j = -11, 11 do if (i ~= 0 or j ~= 0) and not (math.abs(i + 4) < 2 and math.abs(j - 3) < 2) then
s.create_entity({{ name = "transport-belt", position = {{ x + i, y + j }}, force = c.force }}) end end end
s.create_entity({{ name = "entity-ghost", inner_name = "underground-belt", position = {{ x, y }}, force = c.force, quality = "rare" }})''')
        self.lie([*THINGS, *THINGS[:4]], 4, -3)
        was = self.census()
        self.world.send({"t": "build", "item": "underground-belt", "d": 0, "hs": 1, **self.fx(4, -3)}, 0.3)
        self.same("an underground belt in a field of belts", was, but=("underground-belt",))

    def replace(self):
        """A splitter over a belt with things on it, and things on the ground beside that one."""
        self.lua(WIPE + f'''main[1].set_stack({{ name = "splitter", count = 1 }}) local x, y = {self.x + 4}, {self.y - 3}
local b = s.create_entity({{ name = "transport-belt", position = {{ x, y }}, force = c.force }})
for i = 1, 2 do for k = 0, 3 do b.get_transport_line(i).insert_at(k * 0.25 + 0.05, {{ name = "iron-plate", count = 1 }}, 1) end end''')
        self.lie([*THINGS, *THINGS[:4]], 5, -3)
        was = self.census()
        self.world.send({"t": "build", "item": "splitter", "d": 0, "hs": 1, **self.fx(4.5, -3)}, 0.3)
        self.same("a splitter over a full belt and things beside it", was, but=("splitter", "transport-belt"))

    def wide(self):
        for field in (36, 9):  # (the island: 19 x 19, water round it)
            for ghost in (None, "rare"):
                for heap in (1, 50):
                    self.clean(field if field == 9 else 48)
                    self.lua(f'''main[1].set_stack({{ name = "transport-belt", count = 1 }}) local x, y = {self.x + 4}, {self.y - 3}
for i = -{field}, {field} do for j = -{field}, {field} do local at = {{ math.floor(c.position.x) + i + 0.5, math.floor(c.position.y) + j + 0.5 }}
if at[1] ~= math.floor(x) + 0.5 or at[2] ~= math.floor(y) + 0.5 then s.create_entity({{ name = "transport-belt", position = at, force = c.force }}) end end end
{f's.create_entity({{ name = "entity-ghost", inner_name = "transport-belt", position = {{ x, y }}, force = c.force, quality = "{ghost}" }})' if ghost else ''}''')
                    self.lie([f'{{ name = "coal", count = {heap} }}'] * 4 if heap > 1 else [*THINGS, *THINGS[:4]], 4, -3)
                    was = self.census()
                    self.world.send({"t": "build", "item": "transport-belt", "d": 0, "hs": 1, **self.fx(4, -3)}, 0.5)
                    self.same(f"a belt in the one gap of {'a field of belts, 36 tiles each way' if field > 9 else 'a small island full of belts'}, on "
                              f"{ghost + ' ghost' if ghost else 'bare ground'}, {'heaps' if heap > 1 else 'single things'}", was, but=("transport-belt",))
        self.clean(48)
        for kind in ("transport-belt", "steel-chest"):
            self.lua(WIPE + f'''main[1].set_stack({{ name = "{kind}", count = 1 }})
local inv = game.create_inventory(6) inv[1].set_stack("power-armor-mk2") inv[1].grid.put({{ name = "fission-reactor-equipment" }})
inv[2].set_stack("power-armor-mk2") inv[2].grid.put({{ name = "battery-equipment" }}) inv[3].set_stack("blueprint")
inv[3].set_blueprint_entities({{ {{ entity_number = 1, name = "wooden-chest", position = {{ 0, 0 }} }} }}) inv[3].label = "one"
inv[4].set_stack("blueprint") inv[5].set_stack("blueprint-book") inv[5].get_inventory(defines.inventory.item_main).insert(inv[3]) inv[6].set_stack("spidertron")
for i = 1, 6 do local e = s.create_entity({{ name = "item-on-ground", position = {{ {self.x + 4} + (i % 3 - 1) * 0.3, {self.y - 3} + (i > 3 and 0.15 or -0.15) }},
stack = {{ name = "wood" }} }}) e.stack.swap_stack(inv[i]) end inv.destroy()''')
            was = self.census()
            self.world.send({"t": "build", "item": kind, "d": 0, "hs": 1, **self.fx(4, -3)}, 0.3)
            now = self.same(f"things with data of their own under a {kind}", was, but=(kind,))
            place = "belt" if kind == "transport-belt" else "bag"
            live_lib.report(now["where"][place] == 6, f"  and all six are on the {place}", str(now["where"]))
        # Nothing built, or a step that fails: all as it was, marks for the robots too. Beside a chest: left where it lies.
        for how, act in (("nothing built", "return nil"), ("an error", "error('no')"), ("a chest beside it", "return s.create_entity({ name = 'steel-chest', position = at, force = c.force })")):
            self.lua(WIPE)
            self.lie([THINGS[1], '{ name = "iron-plate", count = 77 }', THINGS[2]], *((5, -2.4) if "chest" in how else (4, -3)))
            listing = '''local function listed() local out = {} for _, e in pairs(s.find_entities_filtered({ type = "item-entity" })) do
out[#out + 1] = table.concat({ e.stack.name, e.stack.count, e.position.x, e.position.y, tostring(e.to_be_deconstructed()), tostring(e.to_be_looted), e.stack.spoil_tick }, " ") end
table.sort(out) return table.concat(out, ", ") end'''
            out = self.lua(listing + f''' for i, e in pairs(s.find_entities_filtered({{ type = "item-entity" }})) do if i ~= 2 then e.order_deconstruction(c.force) else e.to_be_looted = true end end
local at = {{ {self.x + 4}, {self.y - 3} }} local was = listed()
local ok = pcall(package.loaded["__factorio-3d-bridge__/scripts/under_buildings.lua"].keep, s, {{ {{ at[1] - 0.5, at[2] - 0.5 }}, {{ at[1] + 0.5, at[2] + 0.5 }} }}, c, function() {act} end)
rcon.print(tostring(was == listed()) .. " " .. tostring(ok) .. " " .. listed())''')
            live_lib.report(out.startswith("true ") and out.count(",") == 2 and out.split()[1] == ("false" if "error" in how else "true"), f"{how}: what lay there lies as it did", out)
        # 6,241 loose things round it: what a build costs.
        for kind in ("transport-belt", "steel-chest"):
            self.clean(48)
            self.lua(f'''main[1].set_stack({{ name = "{kind}", count = 1 }}) for i = -39, 39 do for j = -39, 39 do
s.create_entity({{ name = "item-on-ground", position = {{ {self.x + 4} + i * 0.4, {self.y - 3} + j * 0.4 }}, stack = {{ name = "coal" }} }}) end end''')
            was = self.census()
            took = self.lua(f'''local p = helpers.create_profiler() package.loaded["__factorio-3d-bridge__/scripts/building.lua"].build({{ t = "build", item = "{kind}", d = 0, hs = 1,
x = {round((self.x + 4) * 256)}, y = {round((self.y - 3) * 256)} }}) p.stop() rcon.print({{ "", p }})''')
            ms = float(re.search(r"([\d.]+)\s*ms", took)[1])
            made = self.lua(f'rcon.print(s.count_entities_filtered({{ name = "{kind}" }}))')
            self.same(f"a {kind} among {was['where']['ground']} loose things", was, but=(kind,))
            live_lib.report(made == "1" and ms < 10, f"  built in under 10 ms: {ms:.2f} ms", f"{made} built")
        self.clean(48)

    def clean(self, island):
        """Everything within 60 tiles gone, and land for `island` tiles each way, water beyond."""
        self.lua(WIPE + f'''for _, e in pairs(s.find_entities_filtered({{ position = c.position, radius = 90 }})) do if e.valid and e ~= c then e.destroy() end end
s.request_to_generate_chunks(c.position, 3) s.force_generate_chunk_requests()
local t, x, y = {{}}, math.floor(c.position.x), math.floor(c.position.y) for i = -52, 52 do for j = -52, 52 do
t[#t + 1] = {{ name = math.max(math.abs(i), math.abs(j)) <= {island} and "landfill" or "water", position = {{ x + i, y + j }} }} end end s.set_tiles(t)
for _, e in pairs(s.find_entities_filtered({{ position = c.position, radius = 90 }})) do if e.valid and e ~= c then e.destroy() end end''')

    def machine(self, far, what, d=90, tile="landfill", room=12):
        """The machine (7 plates, 5 gears, 4 belts in it) and its source on `tile`; far: `d` tiles away. Its recipe changed by `what`."""
        d = d if far else 4
        self.lua(WIPE + f"""local x, y = {self.x + d}, {self.y - 3}
s.request_to_generate_chunks({{ x, y }}, 2) s.force_generate_chunk_requests()
local t = {{}} for i = -1, {room} do for j = -1, {min(room, 6)} do t[#t + 1] = {{ name = "{tile}", position = {{ x + i, y + j }} }} end end s.set_tiles(t)
for _, e in pairs(s.find_entities_filtered({{ position = {{ x, y }}, radius = 12 }})) do if e ~= c then e.destroy() end end
c.force.chart(s, {{ {{ x - 20, y - 20 }}, {{ x + 20, y + 20 }} }})
c.force.recipes["copper-cable"].enabled = true c.force.recipes["transport-belt"].enabled = true
local m = s.create_entity({{ name = "assembling-machine-2", position = {{ x, y }}, force = c.force, raise_built = true }}) m.set_recipe("transport-belt")
local input = m.get_inventory(defines.inventory.crafter_input)
input.insert({{ name = "iron-plate", count = 7 }}) input.insert({{ name = "iron-gear-wheel", count = 5 }}) m.get_output_inventory().insert({{ name = "transport-belt", count = 4 }})
local src = s.create_entity({{ name = "assembling-machine-2", position = {{ x + 5, y }}, force = c.force, raise_built = true }}) src.set_recipe("copper-cable")
storage.paste_test = {{ m = m, src = src }}""")
        self.world.client.pump(0.6, every=(1.0, self.world.hello))
        ids = json.loads(self.lua("""local P = storage.paste_test local function id(e) return { e.unit_number, e.position.x, e.position.y } end
rcon.print(helpers.table_to_json({ m = id(P.m), src = id(P.src), ghost = 0 }))"""))
        was = self.census()
        (u, x, y), (su, sx, sy) = ids["m"], ids["src"]
        spot = {"u": u, "p": 0, "x": round(x * 256), "y": round(y * 256)}
        if what == "window":
            self.world.send({"t": "open", **spot, "rv": 1, "si": int(self.lua("rcon.print(s.index)"))}, 0.3)
            self.world.send({"t": "set_recipe", "u": u, "recipe": "copper-cable"}, 0.3)
        elif what == "paste":
            self.world.send({"t": "paste_settings", "f": [su, 0, round(sx * 256), round(sy * 256)], **spot}, 0.3)
        else:
            string = self.lua(f"""local P = storage.paste_test local inv = game.create_inventory(1) inv[1].set_stack("blueprint")
inv[1].create_blueprint({{ surface = s, force = c.force, area = {{ {{ {sx} - 1, {sy} - 1 }}, {{ {sx} + 1, {sy} + 1 }} }} }}) rcon.print(inv[1].export_stack()) inv.destroy()""")
            self.world.send({"t": "bp_set", "q": 77, "i": -1, "s": string}, 0.6)
            self.world.send({"t": "blueprint", "i": -1, "x": spot["x"], "y": spot["y"], "d": 0}, 0.4)
        recipe = self.lua("local r = storage.paste_test.m.get_recipe() rcon.print(r and r.name or '-')")
        place = "out of reach" if far else "in reach"
        now = self.same(f"recipe by {what}, {place} ({recipe})", was)
        where = now["where"]
        live_lib.report(recipe == "copper-cable" and (where["bag"] == 0 and where["ground"] == was["where"]["ground"] + 16 if far else where["bag"] == 16 and where["ground"] == 0),
                        f"  and what came out is {'at the machine, nothing in the bag' if far else 'in the bag'}", str(where))
        if far:
            print("   ", self.lua("""local n, marked, d = 0, 0, 0 local m = storage.paste_test.m for _, e in pairs(s.find_entities_filtered({ type = "item-entity" })) do
n = n + 1 if e.to_be_deconstructed(c.force) then marked = marked + 1 end d = math.max(d, math.abs(e.position.x - m.position.x), math.abs(e.position.y - m.position.y)) end
rcon.print(n .. " things on the ground, " .. marked .. " marked for robots, at most " .. d .. " tiles from the machine")"""))

    def recipes(self):
        for far in (False, True):
            for what in ("window", "paste", "blueprint"):
                self.machine(far, what)

    def platform(self):
        self.world.server.rcon("/f3d-platform new")
        self.world.client.pump(1.0, every=(1.0, self.world.hello))
        i = self.lua("local i for _, p in pairs(c.force.platforms) do i = p.index end rcon.print(i)")
        msgs = self.world.send({"t": "plat_board", "i": int(i)}, 1.0)
        said = [m["text"] for m in msgs if m.get("t") == "msg"]
        on = self.lua("rcon.print(s.name)")
        live_lib.report(on == "nauvis" and bool(said), f"plat_board without a rocket: the character is on {on}", str(said))
        self.world.server.rcon(f"/f3d-platform board {i}")
        self.world.client.pump(1.0, every=(1.0, self.world.hello))
        on = self.lua("rcon.print(s.name)")
        live_lib.report(on.startswith("platform"), f"/f3d-platform board: on {on}")
        self.machine(True, "window", 40, "space-platform-foundation", 6)
        self.world.send({"t": "plat_board", "i": 0}, 1.5)
        on = self.lua("rcon.print(s.name)")
        live_lib.report(on == "nauvis", f"plat_board 0: down to the planet it is stopped at ({on})")

    def capsules(self):
        self.lua(WIPE + 'main[1].set_stack({ name = "raw-fish", count = 20 }) main[2].set_stack({ name = "grenade", count = 20 })')
        for item in ("raw-fish", "grenade"):
            self.world.client.pump(1.0, every=(1.0, self.world.hello))
            for _ in range(10):
                self.world.client.send({"t": "throw", "item": item, **self.fx(12, 0)})
            self.world.client.pump(0.2, every=(1.0, self.world.hello))
            left = int(self.lua(f'rcon.print(main.get_item_count("{item}"))'))
            live_lib.report(left == 19, f"ten {item} at once: one is used", f"{20 - left} used")
        self.lua('main.insert({ name = "raw-fish", count = 1 })')
        self.world.client.pump(1.0, every=(1.0, self.world.hello))
        for _ in range(6):  # (the client's own pace: one every half second)
            self.world.client.send({"t": "throw", "item": "raw-fish", **self.fx(12, 0)})
            self.world.client.pump(0.5, every=(1.0, self.world.hello))
        left = int(self.lua('rcon.print(main.get_item_count("raw-fish"))'))
        live_lib.report(left == 14, "six fish at the client's pace: all are used", f"{20 - left} used")

    def save(self):
        """An underground built over things, saved and loaded: as many as before."""
        self.lua(WIPE + f"""main[1].set_stack({{ name = "underground-belt", count = 1 }})
s.create_entity({{ name = "entity-ghost", inner_name = "underground-belt", position = {{ {self.x + 4}, {self.y - 3} }}, force = c.force, quality = "rare" }})""")
        self.lie([*THINGS, *THINGS[:4]], 4, -3)
        was = self.census()
        self.world.send({"t": "build", "item": "underground-belt", "d": 0, "hs": 1, **self.fx(4, -3)}, 0.3)
        self.same("before the save", was, but=("underground-belt",))
        now = self.census()
        self.world.server.stop(timeout=60)  # (/quit writes the world it was started on)
        self.world.server.start(wait_timeout=90)
        self.world.server.rcon("/silent-command rcon.print(1)")
        self.world.client.pump(15, until=lambda m: m.get("t") == "me", every=(1.0, self.world.hello))
        self.same("after a save and a load", now)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mod-dir", type=pathlib.Path, default=scratch_server.DEFAULT_MOD_DIR)
    ap.add_argument("--port", type=int, default=34560, help="first of the four ports it uses")
    ap.add_argument("--only", default="ground,wide,recipes,save,platform,capsules")
    args = ap.parse_args()
    server = scratch_server.ScratchServer(udp_port=args.port, game_port=args.port + 1, rcon_port=args.port + 2,
                                          mod_dir=args.mod_dir, seed=7)
    try:
        server.start(wait_timeout=90)
        world = World(server, live_lib.Client(args.port, args.port + 3))
        server.rcon("/silent-command rcon.print(1)")  # (the first one only warns)
        world.client.pump(15, until=lambda m: m.get("t") == "me", every=(1.0, world.hello))
        at = json.loads(world.lua(SETUP))
        world.client.pump(1.0, every=(1.0, world.hello))
        c = Checks(world, at)
        for part in args.only.split(","):
            if part == "ground":
                c.ground()
                c.armour()
                c.pairs()
                c.replace()
            else:
                getattr(c, part)()
        status = server.rcon("/f3d-status")
        live_lib.report("ERROR: step" not in status, "no step of the bridge failed",
                        " | ".join(line for line in status.splitlines() if "ERROR: step" in line)[:500])
    finally:
        server.cleanup()
    print(f"{sum(live_lib.results)} of {len(live_lib.results)} passed")
    return 0 if all(live_lib.results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
