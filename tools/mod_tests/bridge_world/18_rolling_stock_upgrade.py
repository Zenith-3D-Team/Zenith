# Bridge test slice 18: QOL-GAPS B7 / TRAIN-GAPS R6, rolling stock and Factorio 2.1.7's "Rolling stock can now
# be manually fast-replaced" and "marked for upgrade with the upgrade planner". Measured in 2.1.24 (a headless
# server, by script): upgrade_area marks a locomotive or wagon its mappings cover, quality upgrades included, and
# cancel_upgrade_area unmarks it; create_entity with fast_replace at the old stock's position and orientation
# replaces it, keeping its train, schedule, colour, fuel and cargo, and hands the old one to `character`; a spot
# off its position builds nothing, and can_fast_replace answers false for rolling stock (fake_factorio does the
# same). The bridge: `build` with a locomotive or wagon over one of its fast-replace group replaces it
# (building.lua, /f3d-perf stock_replace), and `upgrade` marks stock through upgrade_area, undoably.

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
rs_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
rs_me = g.storage.f3d.puppet
rs_inv = rs_me.get_main_inventory()
rs_x, rs_y = math.floor(rs_me.position.x / 2) * 2 + 1, math.floor(rs_me.position.y / 2) * 2 + 1
for rs_cx in range(-3, 4):  # building and planners need the ground charted
    for rs_cy in range(-3, 4):
        F.charted[f"{math.floor(rs_x / 32) + rs_cx},{math.floor(rs_y / 32) + rs_cy}"] = True
for dx in range(-6, 8, 2):
    spawn("straight-rail", rs_x + 4 + dx, rs_y + 3, force="player", direction=4)
rs_loco = spawn("locomotive", rs_x + 2, rs_y + 3, force="player", orientation=0.75)
rs_wagon = spawn("cargo-wagon", rs_x + 9, rs_y + 3, force="player", orientation=0.75)
rs_inv.insert(lua.table_from({"name": "locomotive", "count": 2, "quality": "uncommon"}))
rs_inv.insert(lua.table_from({"name": "cargo-wagon", "count": 1, "quality": "rare"}))
rs_inv.insert(lua.table_from({"name": "fluid-wagon", "count": 1}))
rs_inv.insert(lua.table_from({"name": "upgrade-planner", "count": 1}))
take()


def rs_stock(name):
    return [e for e in F.surface.entities.values() if e.valid and e.name == name]


def rs_count(name, quality="normal"):
    return rs_inv.get_item_count(lua.table_from({"name": name, "quality": quality}))


def rs_said():
    return [m["text"] for m in of_type(take(), "msg")]


# The upgrade planner over a locomotive and a wagon: marked through upgrade_area (quality upgrades, as the base
# game's only rolling stock upgrades are), remembered for undo with the target's quality.
rs_size = lua.eval("function(t) return #t end")(rs_inv)  # Python's len() skips the __len metamethod
rs_slot = next(i for i in range(1, rs_size + 1) if rs_inv[i].valid_for_read and rs_inv[i].name == "upgrade-planner")
rs_up = rs_inv[rs_slot]
rs_up.set_mapper(1, "from", lua.table_from({"type": "entity", "name": "locomotive", "comparator": "="}))
rs_up.set_mapper(1, "to", lua.table_from({"type": "entity", "name": "locomotive", "quality": "uncommon"}))
rs_up.set_mapper(2, "from", lua.table_from({"type": "entity", "name": "cargo-wagon", "comparator": "="}))
rs_up.set_mapper(2, "to", lua.table_from({"type": "entity", "name": "cargo-wagon", "quality": "rare"}))
rs_area = {"x1": fixed(rs_x - 2), "y1": fixed(rs_y + 1), "x2": fixed(rs_x + 13), "y2": fixed(rs_y + 5)}
send({"t": "upgrade", "i": rs_slot, **rs_area})
tick(2)
rs_hist = of_type(take(), "hist")
check(F.upgrade_marks[rs_loco] is not None and F.upgrade_marks[rs_wagon] is not None
      and F.upgrade_qualities[rs_loco] == "uncommon" and F.upgrade_qualities[rs_wagon] == "rare"
      and rs_hist and rs_hist[-1]["what"] == "upgrade",
      f"B7: the upgrade planner marks the locomotive and the wagon for their quality upgrades, remembered: {rs_hist}")
send({"t": "undo", "h": rs_hist[-1]["h"] if rs_hist else 0})
tick(2)
check(F.upgrade_marks[rs_loco] is None and F.upgrade_marks[rs_wagon] is None, "B7: undo takes the rolling stock's upgrade marks away")
send({"t": "redo", "h": rs_hist[-1]["h"] if rs_hist else 0})
tick(2)
check(F.upgrade_marks[rs_loco] is not None and F.upgrade_qualities[rs_loco] == "uncommon" and F.upgrade_qualities[rs_wagon] == "rare",
      "B7: redo marks them again, to the same quality")
send({"t": "upgrade", "i": rs_slot, "cancel": 1, **rs_area})
tick(2)
take()
check(F.upgrade_marks[rs_loco] is None and F.upgrade_marks[rs_wagon] is None, "B7: Shift+drag (cancel) unmarks the rolling stock")

# Fast replace: an uncommon locomotive built over the normal one replaces it where it stands, turned as it was;
# the old one goes to the character, the new one comes out of the hand.
rs_at = rs_loco.position
send({"t": "build", "item": "locomotive", "x": fixed(rs_at.x + 1.5), "y": fixed(rs_at.y + 0.5), "d": 4, "q": "uncommon"})
tick(2)
rs_msgs = rs_said()
rs_new = [e for e in rs_stock("locomotive") if e.quality.name == "uncommon"]
check(not rs_loco.valid and len(rs_new) == 1 and rs_new[0].position.x == rs_at.x and rs_new[0].position.y == rs_at.y
      and rs_new[0].orientation == 0.75 and rs_count("locomotive", "uncommon") == 1 and rs_count("locomotive") == 1
      and not rs_msgs,
      f"B7: a locomotive of another quality built over one replaces it in place, the old one to the character: "
      f"{[(e.quality.name, e.position.x, e.orientation) for e in rs_stock('locomotive')]} {rs_msgs}")
rs_loco = rs_new[0] if rs_new else rs_loco
# The same locomotive in the same quality over it replaces nothing (as before: the same entity there, left be).
send({"t": "build", "item": "locomotive", "x": fixed(rs_at.x), "y": fixed(rs_at.y), "d": 4, "q": "uncommon"})
tick(2)
rs_msgs = rs_said()
check(rs_loco.valid and rs_count("locomotive", "uncommon") == 1 and len(rs_stock("locomotive")) == 1,
      f"B7: the same locomotive in the same quality over it isn't a replacement: {rs_msgs}")
# Another fast-replace group (a fluid wagon over a cargo wagon) doesn't replace it.
rs_w_at = rs_wagon.position
send({"t": "build", "item": "fluid-wagon", "x": fixed(rs_w_at.x), "y": fixed(rs_w_at.y), "d": 4})
tick(2)
take()
check(rs_wagon.valid and rs_count("fluid-wagon") == 1, "B7: a fluid wagon doesn't replace a cargo wagon (another group)")
# Off the wagon's body (past its end) nothing is replaced.
send({"t": "build", "item": "cargo-wagon", "x": fixed(rs_w_at.x + 3.6), "y": fixed(rs_w_at.y), "d": 4, "q": "rare"})
tick(2)
take()
check(rs_wagon.valid and rs_count("cargo-wagon", "rare") == 1, "B7: a cursor past the wagon's end replaces nothing")
# /f3d-perf stock_replace off: as before, the wagon goes onto the nearest rail (where the old one stands: refused).
g.storage.f3d_perf = lua.table_from({"stock_replace": False})
send({"t": "build", "item": "cargo-wagon", "x": fixed(rs_w_at.x), "y": fixed(rs_w_at.y), "d": 4, "q": "rare"})
tick(2)
rs_msgs = rs_said()
check(rs_wagon.valid and rs_count("cargo-wagon", "rare") == 1 and rs_msgs,
      f"B7: stock_replace off: no replacement, as before: {rs_msgs}")
g.storage.f3d_perf = lua.table_from({})
send({"t": "build", "item": "cargo-wagon", "x": fixed(rs_w_at.x), "y": fixed(rs_w_at.y), "d": 4, "q": "rare"})
tick(2)
rs_msgs = rs_said()
rs_rare = [e for e in rs_stock("cargo-wagon") if e.quality.name == "rare"]
check(not rs_wagon.valid and len(rs_rare) == 1 and rs_rare[0].position.x == rs_w_at.x and rs_count("cargo-wagon", "rare") == 0
      and rs_count("cargo-wagon") == 1 and not rs_msgs,
      f"B7: a rare cargo wagon replaces the normal one: {[(e.quality.name, e.position.x) for e in rs_stock('cargo-wagon')]} {rs_msgs}")
# Out of reach: refused.
rs_far = spawn("locomotive", rs_x + 61, rs_y + 3, force="player", orientation=0.25)
send({"t": "build", "item": "locomotive", "x": fixed(rs_x + 61), "y": fixed(rs_y + 3), "d": 4, "q": "uncommon"})
tick(2)
check(rs_far.valid and "Out of reach" in rs_said(), "B7: a locomotive out of reach isn't replaced")
