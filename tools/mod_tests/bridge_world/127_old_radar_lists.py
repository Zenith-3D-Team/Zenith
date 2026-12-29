# Bridge test slice 127_old_radar_lists.py
# A world an older bridge played holds lists of a surface's radars (storage.f3d_radars, map.lua) without what later bridges
# keep there: up to 0.3.0 no `vehicles`, before that no `pads`. Only a surface that is looked at gets them (radar_registry);
# the others' lists are gone through all the same: what explores by itself, and every 600 ticks what is gone. In the
# owner's world that raised an error every ten seconds and ended the map's step.

fresh_world()
send({"t": "hello", "v": 1, "sid": "old-radars", "w": 1})
tick(5)
or_pads = F.make_surface(70, "or-pads")
F.make_surface(71, "or-bare")
or_pad, or_gone = (or_pads.create_entity(lua.table_from(
    {"name": "cargo-landing-pad", "position": {"x": x, "y": 16.0}, "force": "player"}, recursive=True)) for x in (16.0, 80.0))
or_unit, or_gone_unit = or_pad.unit_number, or_gone.unit_number
or_radars = g.storage.f3d_radars
or_radars[70] = lua.table_from({"list": {}, "pads": {or_unit: or_pad, or_gone_unit: or_gone}, "went": {or_gone_unit: {1: 2, 2: 0, 3: 0}},
                                "ring": 1, "i": 0, "empty": True, "done": True, "done_tick": int(g.game.tick)}, recursive=True)
or_radars[71] = lua.table_from({"list": {}, "went": {5: {1: 0, 2: 0, 3: 0}}, "ring": 1, "i": 0, "empty": True, "done": True,
                                "done_tick": int(g.game.tick)}, recursive=True)
or_gone.destroy()
for _ in range(7):  # past a look for what is gone, with the client heard all the time
    send({"t": "hello", "v": 1, "sid": "old-radars", "w": 1})
    tick(100)
check(or_radars[70].vehicles is None and or_radars[71].vehicles is None, "(nobody looked at those surfaces, so their lists are still the old ones)")
check(or_radars[70].pads[or_gone_unit] is None and or_radars[70].went[or_gone_unit] is None and or_radars[70].pads[or_unit] is not None,
      "one that is gone leaves the list, the other stays")
check(or_radars[71].went[5] is None, "a list without pads and vehicles is gone through too: what it remembers of a place nobody stands at goes")
g.package.loaded["scripts.map"].watch_radars(or_pads)
check(or_radars[70].vehicles is not None and or_radars[70].pads[or_unit] is not None and not or_radars[70].done,
      "looked at, the surface gets the list of vehicles and is looked through again")
