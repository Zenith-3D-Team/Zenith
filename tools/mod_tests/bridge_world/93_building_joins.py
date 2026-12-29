# Bridge test slice 93_building_joins.py
# Nauvis review, group builds: which crafting machines stand flipped (`mi`), which ghosts a death left (`wk`, and that
# they are sent with their wreck), and heat connections (`hc`) in eprops.

fresh_world()

send({"t": "hello", "v": 1, "sid": "bj", "w": 0})
tick(5)
cl_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
cl_me = g.storage.f3d.puppet
send({"t": "ready"})
send({"t": "sub", "c": [[cx, cy] for cx in range(-2, 3) for cy in range(-2, 3)]})
tick(30)
take()
bj_record = lua.eval('function(e) return package.loaded["scripts.world_chunk"].record(e) end')
bj_x, bj_y = math.floor(cl_me.position.x), math.floor(cl_me.position.y)

# A furnace (a recycler's type) and an assembling machine say they stand flipped, as drills and inserters did.
bj_made = []
for bj_name, bj_at in (("stone-furnace", 12), ("assembling-machine-1", 16)):
    bj_e = spawn(bj_name, bj_x + bj_at, bj_y + 2, force="player")
    bj_made.append(bj_e)
    bj_plain = to_py(bj_record(bj_e))
    bj_e.mirroring = True
    bj_flipped = to_py(bj_record(bj_e))
    check((len(bj_plain) == 5 or "mi" not in bj_plain[5]) and len(bj_flipped) == 6 and bj_flipped[5].get("mi") == 1,
          f"builds: a flipped {bj_name}'s record carries mi, an unflipped one's doesn't: {bj_plain} {bj_flipped}")

# A ghost that a death left says its wreck lies there; one somebody placed, or whose wreck has gone, doesn't.
bj_wreck = spawn("small-remnants", bj_x + 20.5, bj_y + 2.5)
bj_ghost = spawn("entity-ghost", bj_x + 20.5, bj_y + 2.5, force="player", inner_name="wooden-chest")
bj_placed = to_py(bj_record(bj_ghost))
bj_ghost.created_by_corpse = bj_wreck
bj_left = to_py(bj_record(bj_ghost))
check("wk" not in bj_placed[5] and bj_left[5].get("wk") == 1, f"builds: only a destroyed building's ghost has wk: {bj_placed} {bj_left}")
take()
F["raise"]("on_post_entity_died", lua.table_from({"corpses": lua.table_from([bj_wreck]), "ghost": bj_ghost}))
tick(2)
bj_adds = [m["e"] for m in of_type(take(), "add")]
bj_units = [e[0] for e in bj_adds]
check(bj_ghost.unit_number in bj_units and any(len(e) > 5 and "rm" in e[5] for e in bj_adds)
      and [e for e in bj_adds if e[0] == bj_ghost.unit_number][0][5].get("wk") == 1,
      f"builds: a death's ghost is sent as it appears, with its wreck: {bj_adds}")
bj_wreck.destroy()
bj_faded = to_py(bj_record(bj_ghost))
check("wk" not in bj_faded[5], f"builds: its wreck gone, it is a ghost as any: {bj_faded}")

# Heat connections in eprops, from a heat buffer; none for what has no heat.
bj_ui = lua.eval('package.loaded["scripts.ui_actions"]')
take()
bj_ui.send_eprops()
tick(2)
bj_props = {rec[0]: rec[4] for m in of_type(take(), "eprops") for rec in m["l"] if len(rec) > 4}
bj_tower = bj_props.get(cl_eid["heating-tower"], {}).get("hc")
check(bj_tower == [[0, -1, 0], [1, 0, 4], [0, 1, 8], [-1, 0, 12]], f"builds: a heating tower's heat connections in eprops: {bj_tower}")
check("hc" not in bj_props.get(cl_eid["stone-furnace"], {}), "builds: a stone furnace has none")

# A pump says which of its ends the game has joined to elevated rails, and again when such a rail is built beside it.
bj_pump = spawn("pump", bj_x + 20.5, bj_y + 8, force="player")
tick(2)
take()
bj_ground = spawn("straight-rail", bj_x + 21, bj_y + 5, force="player")
bj_pump.pump_output_rail_targets = lua.table_from([bj_ground])
bj_rec = to_py(bj_record(bj_pump))
check(len(bj_rec) == 5 or "er" not in bj_rec[5], f"builds: a pump at a track on the ground says nothing of it: {bj_rec}")
bj_rail = spawn("elevated-straight-rail", bj_x + 21, bj_y + 11, force="player")
bj_pump.pump_input_rail_targets = lua.table_from([bj_ground, bj_rail])
check(to_py(bj_record(bj_pump))[5].get("er") == 2, f"builds: an elevated rail at its back: er 2: {to_py(bj_record(bj_pump))}")
F["raise"]("on_built_entity", lua.table_from({"entity": bj_rail}))
tick(3)
bj_upd = [m["e"] for m in of_type(take(), "upd") if m["e"][0] == bj_pump.unit_number]
check(bj_upd and bj_upd[-1][5].get("er") == 2, f"builds: the rail built beside it, the pump is sent again: {bj_upd}")
bj_pump.pump_output_rail_targets = lua.table_from([bj_rail])
check(to_py(bj_record(bj_pump))[5].get("er") == 3, "builds: at both ends: er 3")
# Its chunk's count goes up too, though the rail stands in the next one: a client that kept a copy of it gets it anew.
bj_edge = (math.floor(bj_x / 32) + 1) * 32
bj_pump2 = spawn("pump", bj_edge - 1.5, bj_y + 8, force="player")
bj_rail2 = spawn("elevated-straight-rail", bj_edge + 2.5, bj_y + 8, force="player")
bj_world = lua.eval('package.loaded["scripts.world"]')
bj_key = f"{int(bj_edge // 32) - 1},{math.floor((bj_y + 8) / 32)}"
bj_rev = bj_world.rev(1, bj_key)
F["raise"]("on_built_entity", lua.table_from({"entity": bj_rail2}))
tick(2)  # (many events of one tick wait for the next: tracker.lua's queue)
check(bj_world.rev(1, bj_key) > bj_rev, f"builds: the pump's own chunk counts the change: {bj_key}, {bj_rev}")
for bj_e in (*bj_made, bj_ghost, bj_pump, bj_ground, bj_rail, bj_pump2, bj_rail2):
    bj_e.destroy()
tick(2)
take()
