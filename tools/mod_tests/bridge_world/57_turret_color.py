# Bridge test slice 57: P8 turret colour emission, priority resolution, headless build stamp/cleanup,
# live updates on set_char_color, and /f3d-perf turret_color toggle.

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(6)
tc_msgs = take()
tc_eid = {rec[1]: rec[0] for m in of_type(tc_msgs, "protos") for rec in m["l"]}
tc_me = g.storage.f3d.puppet
tc_x, tc_y = tc_me.position.x, tc_me.position.y
send({"t": "sub", "c": [[0, 0], [1, 0], [-1, 0], [0, -1], [-1, -1]]})
tick(6)
take()

# 1. Headless build stamps placing character's colour for all 4 turret types when last_user is nil.
send({"t": "set_char_color", "c": [30, 144, 255]})
tick(2)
take()
tc_inv = tc_me.get_main_inventory()
for item_name in ("gun-turret", "laser-turret", "flamethrower-turret", "artillery-turret"):
    tc_inv.insert(lua.table_from({"name": item_name, "count": 2}))

built_units = {}
offsets = [
    ("gun-turret", 2.5, 2.5),
    ("laser-turret", 6.5, 2.5),
    ("flamethrower-turret", -2.5, 2.5),
    ("artillery-turret", -6.5, 2.5),
]
for name, dx, dy in offsets:
    send({"t": "build", "item": name, "x": fixed(tc_x + dx), "y": fixed(tc_y + dy), "d": 0})
    tick(2)
    adds = [m for m in of_type(take(), "add") if m["e"][1] == tc_eid[name]]
    col_got = adds[-1]["e"][5].get("col") if adds and len(adds[-1]["e"]) >= 6 and isinstance(adds[-1]["e"][5], dict) else None
    check(col_got == [30, 144, 255], f"P8: headless build of {name} emits character colour x.col={col_got}")
    if adds:
        built_units[name] = adds[-1]["e"][0]

check(all(u in g.storage.f3d.turret_colors for u in built_units.values()),
      f"P8: storage.f3d.turret_colors stamped for headless built turrets: {list(built_units.values())}")

# 2. Live-update on set_char_color emits `upd` with the new colour for stamped turrets.
send({"t": "set_char_color", "c": [200, 40, 90]})
tick(3)
upds = {m["e"][0]: m["e"][5].get("col") for m in of_type(take(), "upd") if len(m["e"]) >= 6 and isinstance(m["e"][5], dict)}
check(all(upds.get(u) == [200, 40, 90] for u in built_units.values()),
      f"P8: set_char_color live-updates built turrets via upd: {upds}")

def find_by_unit(unit):
    for e in tc_me.surface.find_entities_filtered(lua.table_from({"force": "player"})).values():
        if getattr(e, "unit_number", None) == unit:
            return e
    return None


# 3. Priority order: last_user.color > storage.f3d.turret_colors[unit] > force.color > omitted.
record_of_tc = lua.eval('function(e) return package.loaded["scripts.world"].record(e) end')
old_force_col = g.game.forces.player.color
g.game.forces.player.color = lua.table_from({"r": 0.0, "g": 0.8, "b": 0.2, "a": 1.0})

gun_ent = find_by_unit(built_units["gun-turret"])
other_user = lua.table_from({"color": lua.table_from({"r": 1.0, "g": 1.0, "b": 0.0, "a": 1.0})})
gun_ent.last_user = other_user
rec_lu = to_py(record_of_tc(gun_ent))
check(len(rec_lu) >= 6 and rec_lu[5].get("col") == [255, 255, 0],
      f"P8: last_user.color overrides turret_colors and force.color: {rec_lu}")
gun_ent.last_user = None
rec_tc = to_py(record_of_tc(gun_ent))
check(len(rec_tc) >= 6 and rec_tc[5].get("col") == [200, 40, 90],
      f"P8: turret_colors overrides force.color when last_user is nil: {rec_tc}")

bare_turret = spawn("laser-turret", tc_x + 2.5, tc_y + 6.5, force="player")
rec_fc = to_py(record_of_tc(bare_turret))
check(len(rec_fc) >= 6 and rec_fc[5].get("col") == [0, 204, 51],
      f"P8: force.color used when both last_user and turret_colors are absent: {rec_fc}")

g.game.forces.player.color = None
rec_none = to_py(record_of_tc(bare_turret))
check(len(rec_none) == 5 or "col" not in (rec_none[5] or {}),
      f"P8: x.col omitted when no last_user, turret_colors, or force.color: {rec_none}")

# 4. /f3d-perf turret_color off suppresses x.col on turrets, without affecting train-stop.
stop_ent = spawn("train-stop", tc_x + 2.5, tc_y + 10.5, force="player")
stop_ent.color = lua.table_from({"r": 0.5, "g": 0.1, "b": 0.9, "a": 1.0})
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "turret_color off"}))
rec_perf_off = to_py(record_of_tc(gun_ent))
rec_stop_off = to_py(record_of_tc(stop_ent))
check((len(rec_perf_off) == 5 or "col" not in (rec_perf_off[5] or {}))
      and len(rec_stop_off) >= 6 and rec_stop_off[5].get("col") == [128, 26, 230],
      f"P8: /f3d-perf turret_color off omits turret col while train-stop keeps col: turret={rec_perf_off} stop={rec_stop_off}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "turret_color default"}))
rec_perf_on = to_py(record_of_tc(gun_ent))
check(len(rec_perf_on) >= 6 and rec_perf_on[5].get("col") == [200, 40, 90],
      f"P8: /f3d-perf turret_color default restores turret col: {rec_perf_on}")

# 5. Cleanup on destroy and headless mine removes storage.f3d.turret_colors[unit].
destroyed_u = built_units["laser-turret"]
find_by_unit(destroyed_u).destroy(lua.table_from({"raise_destroy": True}))
tick(2)
take()
check(destroyed_u not in g.storage.f3d.turret_colors,
      f"P8: destroying a turret cleans storage.f3d.turret_colors[{destroyed_u}]")

mined_u = built_units["flamethrower-turret"]
mined_ent = find_by_unit(mined_u)
for _ in range(6):
    if not mined_ent.valid:
        break
    send({"t": "mine", "u": mined_u, "p": tc_eid["flamethrower-turret"], "x": fixed(mined_ent.position.x), "y": fixed(mined_ent.position.y)})
    tick(10)
take()
check(not mined_ent.valid and mined_u not in g.storage.f3d.turret_colors,
      f"P8: headless mining a turret cleans storage.f3d.turret_colors[{mined_u}]")

# Restore force colour and destroy test entities.
g.game.forces.player.color = old_force_col
bare_turret.destroy()
stop_ent.destroy()
for name, u in built_units.items():
    e = find_by_unit(u)
    if e and e.valid:
        e.destroy()
tick(1)
take()
