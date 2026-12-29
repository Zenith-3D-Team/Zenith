"""Real-game check, no window: a new server world gets Factorio's crash site once, a world with a building near the
spawn none, and the bridge's character its name (takeover.lua, name_tag.lua). Starts its own scratch servers:

    python -m live.new_worlds        (in tools/; ports 34650 to 34653)
"""
from __future__ import annotations

import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

from live import live_lib  # noqa: E402
from live.live_lib import of_type, report  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

UDP, GAME, RCON, CLIENT = 34650, 34651, 34652, 34653

LOOK = """
local s, c = game.surfaces[1], storage.f3d.puppet
local out = { ships = 0, wrecks = 0, fires = 0, ship_ammo = 0, plates = 0, flag = tostring(storage.f3d_crash_site) }
for _, e in pairs(s.find_entities_filtered({ position = { 0, 0 }, radius = 100 })) do
  if e.name == 'crash-site-spaceship' then
    out.ships = out.ships + 1 out.at = { e.position.x, e.position.y }
    out.ship_ammo = out.ship_ammo + e.get_item_count('firearm-magazine')
  elseif e.name:find('crash-site-spaceship-wreck', 1, true) then
    out.wrecks = out.wrecks + 1
    if e.get_output_inventory() then out.plates = out.plates + e.get_item_count('iron-plate') end
  elseif e.name:find('crash-site-fire', 1, true) then out.fires = out.fires + 1 end
end
out.ammo, out.kit_plates, out.health = c.get_item_count('firearm-magazine'), c.get_item_count('iron-plate'), c.health
out.off = remote.call('freeplay', 'get_disable_crashsite') == true
out.ran = remote.call('freeplay', 'get_init_ran') == true
local t = storage.f3d.tag
if t and t.o.valid then out.tag, out.tag_forces = t.o.text, #t.o.forces end
out.texts = #rendering.get_all_objects('factorio-3d-bridge')
out.ground, out.asked = 0, 0
for x = -7, 6 do for y = -7, 6 do
  if s.is_chunk_generated({ x, y }) then out.ground = out.ground + 1 end
  if c.force.is_chunk_charted(s, { x, y }) or c.force.is_chunk_requested_for_charting(s, { x, y }) then out.asked = out.asked + 1 end
end end
rcon.print(helpers.table_to_json(out))
"""


def world(seed, before=None):
    """A new map: (what stands there after a client joined, after it came back, its messages, the server's Lua)."""
    server = ScratchServer(udp_port=UDP, game_port=GAME, rcon_port=RCON, seed=seed)
    try:
        server.start(wait_timeout=120)

        def lua(code):
            return server.rcon(f"/c {live_lib.MOD} " + " ".join(code.split("\n")), timeout=30).strip()

        lua("rcon.print(1)")
        if before:
            lua(before)
        client = live_lib.Client(UDP, CLIENT)
        try:
            hello = {"t": "hello", "v": 1, "sid": "new-1", "w": 1, "pn": "[color=red]tester[/color]"}
            client.pump(20, until=lambda m: m.get("t") == "ready", every=(1.0, hello))
            client.pump(3, every=(1.0, hello))
            first = json.loads(lua(LOOK))
            client.send({"t": "sub", "c": [[x, y] for x in (-1, 0) for y in (-1, 0)]})
            msgs = client.pump(4, every=(1.0, hello))
            seen = {client.protos[r[1]][0] for m in of_type(msgs, "ents") for r in m["e"] if r[1] in client.protos}
            hello = dict(hello, sid="new-2")
            client.pump(20, until=lambda m: m.get("t") == "ready", every=(1.0, hello))
            client.pump(3, every=(1.0, hello))
            second = json.loads(lua(LOOK))
            for _ in range(20):  # (Factorio generates what was asked for a few chunks a tick, in its own time.)
                if second["ground"] == 196:
                    break
                client.pump(2, every=(1.0, hello))
                second = json.loads(lua(LOOK))
            lua("settings.global['f3d-name-tag'] = { value = false }")
            client.pump(0.5, every=(1.0, hello))
            off = json.loads(lua(LOOK))
            return first, second, off, seen
        finally:
            client.sock.close()
    finally:
        server.cleanup()


def main():
    first, second, off, seen = world(20260)
    report(first["ships"] == 1 and first["wrecks"] >= 9 and first["flag"] == "true", "new world: one ship and its wrecks", first)
    report(first["ship_ammo"] == 8 and first["plates"] == 8, "their loot lies in them")
    report(first["ammo"] == 2 and first["kit_plates"] == 0, "and is gone from the character's kit")
    report(first["off"] and not first["ran"], "freeplay makes no ship when a player joins later")
    report("crash-site-spaceship" in seen, "the client is told of the ship", sorted(n for n in seen if n.startswith("crash")))
    report(second["ships"] == 1 and second["wrecks"] == first["wrecks"] and second["ammo"] == 2, "a client that comes back: no second ship", second)
    report(first.get("tag") == "tester (Zenith)" and first["tag_forces"] == 1 and second["texts"] == 1,
           "one name over the character, for one force", first.get("tag"))
    report(second["ground"] == 196 and second["asked"] == 196, "the start, 200 tiles round the spawn: generated and charted (of 196 chunks)",
           {k: (first[k], second[k]) for k in ("ground", "asked")})
    report("tag" not in off and off["texts"] == 0, "none with the map setting off")

    first, second, _, _ = world(20260, "game.surfaces[1].create_entity({ name = 'iron-chest', position = { 20.5, 20.5 }, force = 'player' })")
    report(first["ships"] == 0 and first["wrecks"] == 0 and first["flag"] == "false" and first["off"], "a building near the spawn: no crash site", first)
    report(first["ammo"] == 10 and first["kit_plates"] == 8, "and the whole kit")
    report(second["ships"] == 0, "nor when the client comes back")
    return 0 if all(live_lib.results) else 1


if __name__ == "__main__":
    sys.exit(main())
