#!/usr/bin/env python3
"""Real headless Factorio (2.1, Space Age): what gives a machine another recipe loses no item and doubles none.

    python tools/live/paste_items.py [--mod-dir DIR] [--port 34540]

A blueprint over an assembling machine (the client's own `blueprint`), the same again by `redo`, pasted settings
(Shift+click) with their undo and redo, and a rocket silo whose recipe gets another quality. The machine is idle, in
mid-craft, or done with a craft that waits for room; the bag has room or is full. Every item is counted before and after:
in the machine (with its trash and what the craft under way took; a finished craft counts as its product), in the bag and
on the ground. Fluids don't count. Its own scratch server, as tools/live/hands_and_crafts.py."""
from __future__ import annotations

import argparse
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

import scratch_server  # noqa: E402
from live import live_lib  # noqa: E402
from live.hands_and_crafts import SETUP, World  # noqa: E402

LDS, FURNACE, LASER = "low-density-structure", "electric-furnace", "personal-laser-defense-equipment"
STATES = ("idle", "mid-craft", "done, the output full", "mid-craft, the bag full")

# count(): {"name/quality": n} of every item in the bag, the machine and on the ground; where each part is beside it.
COUNT = """
local P = storage.paste_test or {}
local function count()
  local all, ground, trash = {}, 0, 0
  local function add(name, q, n) local k = name .. "/" .. q all[k] = (all[k] or 0) + n end
  local function inv(i) for _, it in pairs(i and i.get_contents() or {}) do add(it.name, it.quality, it.count) end end
  for i = 1, c.get_max_inventory_index() do inv(c.get_inventory(i)) end
  for _, e in pairs(s.find_entities_filtered({ type = "item-entity" })) do
    add(e.stack.name, e.stack.quality.name, e.stack.count) ground = ground + e.stack.count
  end
  for _, e in pairs({ P.m, P.src }) do if e.valid then
    for i = 1, e.get_max_inventory_index() do inv(e.get_inventory(i)) end
    local t = e.get_inventory(e.type == "rocket-silo" and defines.inventory.rocket_silo_trash or defines.inventory.crafter_trash)
    trash = trash + (t and t.get_item_count() or 0)
    if e.is_crafting() then
      local r, q = e.get_recipe()
      for _, it in pairs(e.crafting_progress >= 1 and r.products or r.ingredients) do
        if it.type == "item" then add(it.name, q and q.name or "normal", it.amount) end
      end
    end
  end end
  local r, q = nil, nil if P.m and P.m.valid then r, q = P.m.get_recipe() end
  return { all = all, ground = ground, trash = trash, recipe = r and r.name .. "/" .. (q and q.name or "normal") or "-",
    crafting = P.m and P.m.valid and P.m.is_crafting() or false, progress = P.m and P.m.valid and P.m.crafting_progress or 0 }
end
"""


class Pastes:
    def __init__(self, world, at):
        self.world, (self.x, self.y) = world, at["me"]
        self.q = 0

    def lua(self, code):
        return self.world.lua(COUNT + code)

    def count(self):
        return json.loads(self.lua("rcon.print(helpers.table_to_json(count()))"))

    def place(self, name, dy):
        """The machine under test with power round it, and what a blueprint of it is taken from. Its middle."""
        self.my = self.y - dy
        self.lua(f"""
for _, e in pairs(s.find_entities_filtered({{ position = c.position, radius = 30 }})) do if e ~= c then e.destroy() end end
storage.hands_test = {{}} local x, y = {self.x}, {self.my}
s.create_entity({{ name = "substation", position = {{ x + 7.5, y + 5.5 }}, force = c.force }})
s.create_entity({{ name = "electric-energy-interface", position = {{ x + 9.5, y + 5.5 }}, force = c.force }})
for _, r in pairs(c.force.recipes) do r.enabled = true end
local m = s.create_entity({{ name = "{name}", position = {{ x, y }}, force = c.force, raise_built = true }})
storage.paste_test = {{ m = m }} rcon.print(m.unit_number)""")
        self.world.client.pump(0.5, every=(1.0, self.world.hello))

    def blueprint(self, name, recipe, quality="normal", arm=3):
        """The exchange string of the machine with that recipe between two chests (their ghosts put the paste into the history)."""
        return self.lua(f"""
local x, y = {self.x}, {self.my}
P.m.teleport({{ x + 200, y }})
local m = s.create_entity({{ name = "{name}", position = {{ x, y }}, force = c.force }}) m.set_recipe("{recipe}", "{quality}")
local a = s.create_entity({{ name = "iron-chest", position = {{ x - {arm}, y }}, force = c.force }})
local b = s.create_entity({{ name = "iron-chest", position = {{ x + {arm}, y }}, force = c.force }})
local inv = game.create_inventory(1) inv[1].set_stack("blueprint")
inv[1].create_blueprint({{ surface = s, force = c.force, area = {{ {{ x - {arm} - 0.4, y - 1 }}, {{ x + {arm} + 0.4, y + 1 }} }} }})
rcon.print(inv[1].export_stack()) inv.destroy() m.destroy() a.destroy() b.destroy() P.m.teleport({{ x, y }})""")

    def load(self, recipe, state, quality="normal", which="m"):
        """The machine emptied, then with that recipe in that state, four modules in it. What was counted."""
        self.lua(f"""
clear() local m = P.{which}
for _, g in pairs(s.find_entities_filtered({{ type = "entity-ghost" }})) do g.destroy() end
m.set_recipe(nil) for i = 1, m.get_max_inventory_index() do local v = m.get_inventory(i) if v then v.clear() end end
m.set_recipe("{recipe}", "{quality}")
local r = m.get_recipe() local input = m.get_inventory(m.type == "rocket-silo" and defines.inventory.rocket_silo_input or defines.inventory.crafter_input)
for i, it in pairs(r.ingredients) do if it.type == "item" then
  local n = {"it.amount > 1 and it.amount - 1 or i > 1 and 1 or 0" if state == "idle" else "it.amount * 2 + 1"}
  if n > 0 then input.insert({{ name = it.name, quality = "{quality}", count = n }}) end end end
m.get_module_inventory().insert({{ name = "speed-module", count = 4 }})
local out = m.get_output_inventory() if m.type ~= "rocket-silo" then out.insert({{ name = r.products[1].name, quality = "{quality}", count = 3 }}) end
main[1].set_stack({{ name = "iron-plate", count = 7 }})""")
        if state != "idle":
            for _ in range(40):
                self.world.client.pump(0.05)
                if self.count()["crafting"]:
                    break
            if state.startswith("done"):
                self.lua("local o, r = P.m.get_output_inventory(), P.m.get_recipe() local n = r.products[1].name "
                         f"o[1].set_stack({{ name = n, quality = '{quality}', count = prototypes.item[n].stack_size }}) P.m.crafting_progress = 0.99")
                for _ in range(40):
                    self.world.client.pump(0.1)
                    if self.count()["progress"] >= 1:
                        break
            else:
                self.lua(f"P.{which}.crafting_progress = 0.05")
        if state.endswith("bag full"):
            self.lua("for i = 2, #main do main[i].set_stack({ name = 'wood', count = 100 }) end")
        got = self.count()
        ok = got["crafting"] == (state != "idle") and (got["progress"] >= 1) == state.startswith("done")
        if not ok:
            live_lib.report(False, f"(the machine could be made {state} with {recipe})", str(got))
        return got

    def compare(self, what, was, wanted, bag_only=True):
        self.world.client.pump(0.4, every=(1.0, self.world.hello))
        now = self.count()
        keys = sorted({*was["all"], *now["all"]})
        differ = {k: (was["all"].get(k, 0), now["all"].get(k, 0)) for k in keys if was["all"].get(k, 0) != now["all"].get(k, 0)}
        live_lib.report(not differ and now["recipe"] == wanted, f"{what}: every item is still there, none doubled",
                        f"before, after of what differs: {differ}; recipe {was['recipe']} -> {now['recipe']} (wanted {wanted}); on the ground {now['ground']}, in its trash {now['trash']}")
        if bag_only:
            live_lib.report(now["ground"] == 0 and now["trash"] == 0, "  and what the machine doesn't take is in the bag", f"on the ground {now['ground']}, in its trash {now['trash']}")
        else:
            live_lib.report(now["ground"] > 0, "  and what the full bag doesn't take lies on the ground", f"on the ground {now['ground']}, in its trash {now['trash']}")
        return now

    def send(self, msg, kind, wait=0.6):
        msgs = self.world.send(msg, wait)
        return [m for m in msgs if m.get("t") == kind]

    def hold(self, string):
        self.q += 1
        ok = self.send({"t": "bp_set", "q": self.q, "i": -1, "s": string}, "bp_ok", 1.0)
        if not ok:
            live_lib.report(False, "(the blueprint is in the hand)", "no bp_ok")

    def paste(self):
        hist = self.send({"t": "blueprint", "i": -1, "x": round(self.x * 256), "y": round(self.my * 256), "d": 0}, "hist")
        return hist[-1]["h"] if hist else None


def check_assembler(p):
    p.place("assembling-machine-3", 6)
    for new, how in ((FURNACE, "steel in both"), (LASER, "the old product goes into the new one")):
        p.hold(p.blueprint("assembling-machine-3", new))
        for state in STATES:
            full = state.endswith("full") and "bag" in state
            what = f"{state}: {LDS} to {new} ({how})"
            was = p.load(LDS, state)
            h = p.paste()
            p.compare(f"blueprint, {what}", was, new + "/normal", not full)
            if h is None:
                live_lib.report(False, f"redo, {what}", "the paste isn't in the history")
                continue
            p.send({"t": "undo", "h": h}, "hist")
            was = p.load(LDS, state)
            p.send({"t": "redo", "h": h}, "hist")
            p.compare(f"redo, {what}", was, new + "/normal", not full)


def check_settings(p):
    """Shift+click from a machine with another recipe, its undo and its redo, each time with the machine in the middle of a craft."""
    p.place("assembling-machine-3", 6)
    ids = json.loads(p.lua(f"""P.src = s.create_entity({{ name = "assembling-machine-3", position = {{ {p.x} - 4, {p.my} }}, force = c.force, raise_built = true }})
storage.paste_test = P P.src.set_recipe("{FURNACE}") local function id(e) return {{ e.unit_number, e.position.x, e.position.y }} end
rcon.print(helpers.table_to_json({{ m = id(P.m), src = id(P.src) }}))"""))
    p.world.client.pump(0.5, every=(1.0, p.world.hello))
    kind = next(k for k, v in p.world.client.protos.items() if v[0] == "assembling-machine-3")
    (u, x, y), (su, sx, sy) = ids["m"], ids["src"]
    for state in ("mid-craft", "mid-craft, the bag full", "done, the output full"):
        full = "bag" in state
        was = p.load(LDS, state)
        hist = p.send({"t": "paste_settings", "f": [su, kind, round(sx * 256), round(sy * 256)], "u": u, "p": kind,
                       "x": round(x * 256), "y": round(y * 256)}, "hist")
        p.compare(f"Shift+click, {state}", was, FURNACE + "/normal", not full)
        if not hist:
            live_lib.report(False, f"undo of pasted settings, {state}", "they aren't in the history")
            continue
        h = hist[-1]["h"]
        was = p.load(FURNACE, state)
        p.send({"t": "undo", "h": h}, "hist")
        p.compare(f"undo of pasted settings, {state}", was, LDS + "/normal", not full)
        was = p.load(LDS, state)
        p.send({"t": "redo", "h": h}, "hist")
        p.compare(f"redo of pasted settings, {state}", was, FURNACE + "/normal", not full)


def check_silo(p):
    p.place("rocket-silo", 8)
    p.hold(p.blueprint("rocket-silo", "rocket-part", "uncommon", arm=6))
    for state in ("idle", "mid-craft", "mid-craft, the bag full"):
        was = p.load("rocket-part", state)
        p.paste()
        p.compare(f"blueprint over a rocket silo, {state}: rocket parts to uncommon ones", was, "rocket-part/uncommon", "bag" not in state)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mod-dir", type=pathlib.Path, default=scratch_server.DEFAULT_MOD_DIR)
    ap.add_argument("--port", type=int, default=34540, help="first of the four ports it uses")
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
        p = Pastes(world, at)
        check_assembler(p)
        check_settings(p)
        check_silo(p)
        status = server.rcon("/f3d-status")
        live_lib.report("ERROR: step" not in status, "no step of the bridge failed",
                        " | ".join(line for line in status.splitlines() if "ERROR: step" in line)[:500])
    finally:
        server.cleanup()
    print(f"{sum(live_lib.results)} of {len(live_lib.results)} passed")
    return 0 if all(live_lib.results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
