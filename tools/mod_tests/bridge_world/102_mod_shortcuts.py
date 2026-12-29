# Bridge test slice 102_mod_shortcuts.py
# Mods' shortcut buttons and hotkeys (`mshort`, `mshst`: mod_shortcuts.lua), and what a minimap, camera and entity-preview
# in a mod's window show (`mgui` po, sf, zm, ent, u, of: mod_gui.lua).

fresh_world()
lua.execute("""
F.add_shortcut({ name = "ms-late", mod = "ms-mod", action = "lua", order = "z", toggleable = true, associated_control_input = "ms-key" })
F.add_shortcut({ name = "ms-print", mod = "ms-mod", action = "spawn-item", order = "a", item_to_spawn = { name = "blueprint" },
  technology_to_unlock = { name = "automation" }, localised_name = { "", "Print" } })
F.add_shortcut({ name = "ms-hidden", mod = "ms-mod", action = "lua", hidden = true })
F.add_shortcut({ name = "give-blueprint", mod = "base", action = "spawn-item" })
F.add_custom_input({ name = "ms-key", mod = "ms-mod", key_sequence = "CONTROL + G" })
F.add_custom_input({ name = "ms-linked", mod = "ms-mod", key_sequence = "", linked_game_control = "rotate" })
F.add_custom_input({ name = "ms-off", mod = "ms-mod", key_sequence = "H", enabled = false })
F.add_custom_input({ name = "f3d-show-3d", mod = "factorio-3d-bridge", key_sequence = "CONTROL + F9" })
F.add_custom_input({ name = "give-blueprint", mod = "base", key_sequence = "ALT + B" })
""")
send({"t": "hello", "v": 1, "sid": "ms1", "w": 1})
tick(8)
got = take()
ms = of_type(got, "mshort")
check(len(ms) == 1 and ms[0]["part"] == ms[0]["parts"] == 1
      and ms[0]["s"] == [["ms-print", "spawn-item", "blueprint", "automation", 0, ["", "Print"], ""],
                         ["ms-late", "lua", "", "", 1, ["shortcut-name.ms-late"], "ms-key"]],
      f"mshort: the mods' shortcuts in Factorio's order, the base game's and hidden ones left out: {ms}")
check(ms and ms[0]["hk"] == [["ms-key", "CONTROL + G", "", ["custom-input-name.ms-key"]],
                             ["ms-linked", "", "rotate", ["custom-input-name.ms-linked"]]],
      f"mshort: the mods' hotkeys, not the base game's, the bridge's own or a switched off one: {ms}")
tick(130)
check(not of_type(take(), "mshst"), "mshst: nothing without a real player")

# With the player: once, then on a change, again every 10 s, and once more empty when they are gone.
F.multiplayer = False
ms_me = g.storage.f3d.puppet
F.make_player(ms_me)
send({"t": "hello", "v": 1, "sid": "ms2", "w": 0})
tick(70)
st = of_type(take(), "mshst")
check(len(st) == 1 and st[0]["l"] == [["ms-late", 1, 0]], f"mshst: what the player's own-script shortcuts say: {st}")
lua.execute('F.shortcut_state["ms-late"] = { true, true }')
tick(60)
st = of_type(take(), "mshst")
check(len(st) == 1 and ["ms-late", 1, 1] in st[0]["l"], f"mshst: one switched on is told: {st}")
lua.execute('F.shortcut_state["ms-late"] = { false, false }')
send({"t": "hello", "v": 1, "sid": "ms2", "w": 1})
tick(60)
st = of_type(take(), "mshst")
check(len(st) == 1 and ["ms-late", 0, 0] in st[0]["l"], f"mshst: one made unavailable is told: {st}")
tick(480)
check(not of_type(take(), "mshst"), "mshst: nothing while nothing changes")
send({"t": "hello", "v": 1, "sid": "ms2", "w": 1})
tick(125)
check(len(of_type(take(), "mshst")) == 1, "mshst: said again after 10 s, since it may have been lost")

# A mod's window with the three.
ms_car = spawn("car", 40.25, -10.75, force="player")
gui = F.player_gui.screen
win = gui.add(lua.table_from({"type": "frame", "name": "ms_views"}))
at = lua.table_from({"x": 12.5, "y": -3.25})
other = lua.table_from({"player": lua.table_from({"force": lua.table_from({"name": "player"})})})
win.add(lua.table_from({"type": "minimap", "name": "mini", "position": at, "surface_index": 1, "zoom": 2, "force": "enemy", "gui": other}))
cam = win.add(lua.table_from({"type": "camera", "name": "cam", "position": at, "surface_index": 1, "zoom": 0.5}))
cam.add(lua.table_from({"type": "label", "name": "on_it", "caption": "Over the picture"}))
follow = win.add(lua.table_from({"type": "camera", "name": "follow", "position": at, "surface_index": 1, "zoom": 1, "entity": ms_car}))
win.add(lua.table_from({"type": "entity-preview", "name": "look", "entity": ms_car}))
tick(31)


def ms_views():
    out = [m["l"][0]["e"]["a"] for m in of_type(take(), "mgui") if m["l"] and m["l"][0]["i"] == win.index]
    return {e["n"]: e for e in out[-1]} if out else {}


v = ms_views()
check(v and v["mini"]["po"] == [3200, -832] and v["mini"]["sf"] == 1 and v["mini"]["zm"] == 2 and v["mini"].get("of") is True,
      f"mgui: a minimap's place, zoom, and that it is another force's: {v.get('mini')}")
check(v and v["cam"]["po"] == [3200, -832] and v["cam"]["zm"] == 0.5 and "u" not in v["cam"] and "of" not in v["cam"]
      and v["cam"]["a"][0]["c"] == "Over the picture", f"mgui: a camera's, with what the mod put on it: {v.get('cam')}")
check(v and v["follow"]["po"] == [40 * 256 + 128, -11 * 256 + 128] and v["follow"]["u"] == ms_car.unit_number and v["follow"]["ent"] == "car",
      f"mgui: one following an entity is at the entity's tile: {v.get('follow')}")
check(v and v["look"]["ent"] == "car" and "po" not in v["look"], f"mgui: an entity-preview says which: {v.get('look')}")
ms_car.teleport(lua.table_from({"x": 40.75, "y": -10.25}))
tick(30)
v = ms_views()  # (all windows are sent every 300 ticks)
check(not v or v["follow"]["po"] == [40 * 256 + 128, -11 * 256 + 128], f"mgui: moving inside its tile changes nothing: {v.get('follow')}")
ms_car.teleport(lua.table_from({"x": 41.25, "y": -10.25}))
tick(30)
v = ms_views()
check(v and v["follow"]["po"] == [41 * 256 + 128, -11 * 256 + 128], f"mgui: the next tile does: {v.get('follow')}")
ms_car.destroy()
tick(30)
v = ms_views()
check(v and "ent" not in v["look"] and v["follow"]["po"] == [3200, -832], f"mgui: an entity that is gone isn't named: {v}")
fresh_world()
