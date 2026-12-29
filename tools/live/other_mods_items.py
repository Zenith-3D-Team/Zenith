#!/usr/bin/env python3
"""Real headless Factorio (2.1, Space Age): items and buildings with another mod's own data keep it in the character's
hands, with no player connected.

    python tools/live/other_mods_items.py [--mod-dir DIR] [--port 34530]

The other mod is a small one made here for the run, which works as Factorissimo does: its box is mined as an
item-with-tags that names what is inside, written by the mod when it hears of a player or a robot mining it, and read
when it hears of the box being placed. (Factorissimo itself: by hand, with the mod installed.)"""
from __future__ import annotations

import argparse
import json
import pathlib
import sys
import tempfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

import scratch_server  # noqa: E402
from live import live_lib  # noqa: E402
from live.hands_and_crafts import SETUP, World  # noqa: E402

NAME = "f3d-packed-box"
FULL = NAME + "-full"
INFO = {"name": NAME, "version": "0.0.1", "title": "Packed box", "author": "Zenith", "factorio_version": "2.1", "dependencies": ["base"]}
DATA = f"""
local box = table.deepcopy(data.raw.container["wooden-chest"])
box.name, box.minable = "{NAME}", {{ mining_time = 0.1, result = "{FULL}" }}
box.next_upgrade = nil
local item = table.deepcopy(data.raw.item["wooden-chest"])
item.type, item.name, item.place_result, item.stack_size, item.fuel_value, item.fuel_category = "item-with-tags", "{FULL}", "{NAME}", 1, nil, nil
data:extend({{ box, item }})
"""
CONTROL = f"""
local d = defines.events
local filter = {{ {{ filter = "name", name = "{NAME}" }} }}
script.on_init(function() storage.ids, storage.next = {{}}, 1000 end)
local function placed(e)
  local entity, items = e.entity, e.consumed_items
  local tags = e.tags or items and not items.is_empty() and items[1].valid_for_read and items[1].is_item_with_tags and items[1].tags
  if not (tags and tags.id) then
    storage.next = storage.next + 1
    tags = {{ id = storage.next }}
  end
  storage.ids[entity.unit_number] = tags.id
end
for _, id in pairs({{ d.on_built_entity, d.on_robot_built_entity, d.script_raised_built, d.script_raised_revive }}) do
  script.on_event(id, placed, filter)
end
local function mined(e)
  e.buffer[1].set_tag("id", storage.ids[e.entity.unit_number])
end
for _, id in pairs({{ d.on_player_mined_entity, d.on_robot_mined_entity }}) do script.on_event(id, mined, filter) end
remote.add_interface("{NAME}", {{ id = function(unit) return storage.ids[unit] end }})
"""


def write_mod(folder):
    mod = pathlib.Path(folder) / NAME
    mod.mkdir()
    for name, text in (("info.json", json.dumps(INFO)), ("data.lua", DATA), ("control.lua", CONTROL)):
        (mod / name).write_text(text, encoding="utf-8")
    return mod


def check_placed(world, x, y):
    """(what, the item's tags, the ghost's or None for no ghost, the item's quality, the id the box must have; None: a new one)"""
    spot = {"x": round(x * 256), "y": round(y * 256)}
    for what, tags, ghost, quality, want in (
            ("on free ground", "{ id = 7 }", None, "normal", 7),
            ("on a ghost of another's", "{ id = 7 }", "{ id = 1 }", "normal", 7),
            ("in another quality on a ghost", "{ id = 7 }", "{ id = 1 }", "legendary", 7),
            ("with no data on a ghost with some", "nil", "{ id = 1 }", "normal", 1),
            ("with no data in another quality on a ghost with some", "nil", "{ id = 1 }", "legendary", 1),
            ("with no data on free ground", "nil", None, "normal", None)):
        world.lua(f"""
clear() for _, e in pairs(s.find_entities_filtered({{ position = {{ {x}, {y} }}, radius = 1 }})) do if e ~= c then e.destroy() end end
main[1].set_stack({{ name = "{FULL}", quality = "{quality}" }})
local tags, ghost = {tags}, {ghost or "nil"}
if tags then main[1].tags = tags end
if ghost then
  s.create_entity({{ name = "entity-ghost", inner_name = "{NAME}", position = {{ {x}, {y} }}, force = c.force }}).tags = ghost
end""")
        world.send({"t": "build", "item": FULL, "hs": 1, "q": quality, "d": 0, **spot})
        got = world.lua(f"""
local list = s.find_entities_filtered({{ name = "{NAME}", position = {{ {x}, {y} }}, radius = 1 }})
local e = list[1]
rcon.print(#list .. " " .. (e and e.quality.name or "-") .. " " .. (e and tostring(remote.call("{NAME}", "id", e.unit_number)) or "-")
  .. " " .. main.get_item_count({{ name = "{FULL}", quality = "{quality}" }}))""").split()
        ok = got[:2] == ["1", quality] and got[3] == "0" and (got[2] == str(want) if want else int(got[2]) > 1000)
        live_lib.report(ok, f"a packed box placed {what}: the box is the one it was, the item spent",
                        f"boxes, quality, id, left: {got}; wanted id {want or 'a new one'}")


def check_mined(world, x, y):
    """By hand with nobody the mod could hear from: refused, the box and its inside stay. (After check_placed: a box stands there.)"""
    box = json.loads(world.lua(f"""
clear() local e = s.find_entities_filtered({{ name = "{NAME}", position = {{ {x}, {y} }}, radius = 1 }})[1]
rcon.print(helpers.table_to_json({{ e.unit_number, e.position.x, e.position.y }}))"""))
    spot = {"u": box[0], "x": round(box[1] * 256), "y": round(box[2] * 256)}
    msgs = []
    for _ in range(8):
        msgs += world.send({"t": "mine", **spot}, 0.2)
    world.send({"t": "mine_stop"}, 0.05)
    world.lua('main[1].set_stack({ name = "steel-chest", count = 2 })')
    msgs += world.send({"t": "build", "item": "steel-chest", "hs": 1, "d": 0, "x": spot["x"], "y": spot["y"]})
    got = world.lua(f'rcon.print(#s.find_entities_filtered({{ name = "{NAME}" }}) .. " " .. main.get_item_count("{FULL}") .. " " .. main.get_item_count("steel-chest"))')
    said = {m.get("text") for m in live_lib.of_type(msgs, "msg")}
    live_lib.report(got == "1 0 2" and any("Another mod" in str(t) for t in said),
                    "a box with another mod's data is neither mined bare nor built over, and the player is told", f"{got}; {said}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mod-dir", type=pathlib.Path, default=scratch_server.DEFAULT_MOD_DIR)
    ap.add_argument("--port", type=int, default=34530, help="first of the four ports it uses")
    args = ap.parse_args()
    with tempfile.TemporaryDirectory(prefix="zenith-packed-box-") as folder:
        server = scratch_server.ScratchServer(udp_port=args.port, game_port=args.port + 1, rcon_port=args.port + 2,
                                              mod_dir=args.mod_dir, extra_mods=[write_mod(folder)], seed=7)
        try:
            server.start(wait_timeout=90)
            world = World(server, live_lib.Client(args.port, args.port + 3))
            server.rcon("/silent-command rcon.print(1)")  # (the first one only warns)
            world.client.pump(15, until=lambda m: m.get("t") == "me", every=(1.0, world.hello))
            at = json.loads(world.lua(SETUP))
            world.client.pump(1.0, every=(1.0, world.hello))
            x, y = at["me"][0], at["me"][1] - 5
            check_placed(world, x, y)
            check_mined(world, x, y)
        finally:
            server.cleanup()
    print(f"{sum(live_lib.results)} of {len(live_lib.results)} passed")
    return 0 if all(live_lib.results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
