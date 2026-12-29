# Bridge test slice 105: a car's, tank's and spidertron's trunk takes slot filters (inv_filter, filter_copy, filter_paste);
# a vehicle just placed is told of (`esnd` `bt`), one that only comes along isn't;
# a dead character's corpse opens like a chest.

fresh_world()
send({"t": "hello", "v": 1, "sid": "tc1", "w": 1})
tick(4)
tc_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
tc_me = g.storage.f3d.puppet
tc_x, tc_y = math.floor(tc_me.position.x), math.floor(tc_me.position.y)


def tc_open(e, **extra):
    send({"t": "open", "u": e.unit_number or 0, "p": tc_eid[e.name], "x": fixed(e.position.x), "y": fixed(e.position.y), **extra})


def tc_gui(unit):
    """The open window's last state for `unit`, two ticks on."""
    tick(2)
    got = [m for m in of_type(take(), "gui") if m["u"] == unit]
    return got[-1] if got else {}


def tc_filter(inv, i):
    f = inv.get_filter(i)
    return None if f is None else f["name"]


# --- slot filters of a trunk -----------------------------------------------------------------------------
tc_car = spawn("car", tc_x + 3.5, tc_y + 0.5, force="player")
tc_trunk = tc_car.get_inventory(g.defines.inventory.car_trunk)
send({"t": "inv_filter", "u": tc_car.unit_number, "i": 1, "item": "coal"})
tick(1)
check(tc_filter(tc_trunk, 1) is None, "trunks: no filter in a car that isn't open")
tc_open(tc_car)
tc_got = tc_gui(tc_car.unit_number)
check(tc_got.get("kind") == "vehicle" and not tc_got.get("wfl") and "wfl" in tc_got and "bar" not in tc_got,
      f"trunks: an open car says its trunk has no filters, and no limit: {tc_got}")
send({"t": "inv_filter", "u": tc_car.unit_number, "i": 2, "item": "iron-plate"})
tc_got = tc_gui(tc_car.unit_number)
check(tc_filter(tc_trunk, 2) == "iron-plate" and tc_got.get("wfl") == [[2, "iron-plate"]], f"trunks: middle click filters a car's slot: {tc_got.get('wfl')}")
tc_fuel = tc_car.get_inventory(g.defines.inventory.fuel)
check(tc_fuel is None or tc_filter(tc_fuel, 1) is None, "trunks: the fuel slot is left alone")
send({"t": "filter_copy", "inv": "trunk", "u": tc_car.unit_number, "i": 2})
for tc_bad in (0, 99):
    send({"t": "inv_filter", "u": tc_car.unit_number, "i": tc_bad, "item": "coal"})
send({"t": "inv_filter", "u": tc_car.unit_number, "i": 2, "item": ""})
tc_got = tc_gui(tc_car.unit_number)
check(tc_filter(tc_trunk, 2) is None and not tc_got.get("wfl"), f"trunks: clicked again it clears, slots there aren't do nothing: {tc_got.get('wfl')}")
tc_spider = spawn("spidertron", tc_x - 3.5, tc_y + 0.5, force="player")
tc_open(tc_spider)
send({"t": "filter_paste", "inv": "trunk", "u": tc_spider.unit_number, "i": 3})
tc_got = tc_gui(tc_spider.unit_number)
check(tc_filter(tc_spider.get_inventory(g.defines.inventory.spider_trunk), 3) == "iron-plate" and tc_got.get("wfl") == [[3, "iron-plate"]],
      f"trunks: a copied filter pastes into a spidertron's trunk: {tc_got.get('wfl')}")
send({"t": "close"})
tick(2)
take()

# --- a vehicle was placed ----------------------------------------------------------------------------------


def tc_placed():
    return [[m["p"], m["x"], m["y"], m["o"]] for m in of_type(take(), "esnd") if m["c"] == "bt"]


tc_tank = spawn("car", tc_x + 5.5, tc_y + 5.5, force="player", orientation=0.375)
tick(10)
check(not tc_placed(), "placed: nothing for a car that is there without having been built")
for tc_event in ("on_built_entity", "on_robot_built_entity", "script_raised_built", "script_raised_revive"):
    F["raise"](tc_event, lua.table_from({"entity": tc_tank}))
    tc_got = tc_placed()
    check(tc_got == [[tc_eid["car"], fixed(tc_x + 5.5), fixed(tc_y + 5.5), 375]], f"placed: {tc_event} of a car says where and which way it faces: {tc_got}")
tc_wagon = spawn("cargo-wagon", tc_x + 8.5, tc_y + 8.5, force="player")
F["raise"]("on_built_entity", lua.table_from({"entity": tc_wagon}))
check([p[0] for p in tc_placed()] == [tc_eid["cargo-wagon"]], "placed: rolling stock too")
F["raise"]("on_entity_cloned", lua.table_from({"source": tc_tank, "destination": tc_tank}))
tc_chest = spawn("wooden-chest", tc_x + 6.5, tc_y - 5.5, force="player")
F["raise"]("on_built_entity", lua.table_from({"entity": tc_chest}))
tc_off = spawn("car", tc_x + 900.5, tc_y, force="player")
F["raise"]("on_built_entity", lua.table_from({"entity": tc_off}))
check(not tc_placed(), "placed: not for a clone (a vehicle a script moved), a building (its `add` says it) or a car far away")
for tc_e in (tc_tank, tc_wagon, tc_chest, tc_off):
    tc_e.destroy()
tick(2)
take()

# --- a corpse's window -------------------------------------------------------------------------------------
for tc_cx in range(tc_x // 32 - 2, tc_x // 32 + 3):
    for tc_cy in range(tc_y // 32 - 2, tc_y // 32 + 3):
        F.charted[f"{tc_cx},{tc_cy}"] = True
send({"t": "sub", "c": [[tc_cx, tc_cy] for tc_cx in range(tc_x // 32 - 1, tc_x // 32 + 2) for tc_cy in range(tc_y // 32 - 1, tc_y // 32 + 2)]})
tick(30)
take()
tc_main = tc_me.get_main_inventory()
tc_have = tc_main.get_item_count("coal")


def tc_body(x, y, **things):
    """A corpse holding `things`, sent as the character dies; and the number its window goes by."""
    c = spawn("character-corpse", x, y)
    inv = c.get_inventory(g.defines.inventory.character_corpse)
    for name, count in things.items():
        inv.insert(lua.table_from({"name": name.replace("_", "-"), "count": count}))
    F["raise"]("on_post_entity_died", lua.table_from({
        "prototype": g.prototypes.entity["character"], "position": lua.table_from({"x": x, "y": y}),
        "surface_index": 1, "corpses": lua.table_from([])}))
    tick(2)
    return c, inv, protocol.corpse_window(fixed(x), fixed(y))


tc_dead, tc_inv, tc_wid = tc_body(tc_x + 2.5, tc_y + 1.5, coal=30, iron_plate=50)
check(int(g.package.loaded["scripts.corpses"].window_id(tc_dead)) == tc_wid, "corpses: the bridge's number for the window is protocol.py's")
take()
tc_open(tc_dead, rv=1, si=1)
check(not tc_gui(tc_wid), "corpses: not from the remote view, near or not")
tc_open(tc_dead)
tc_got = tc_gui(tc_wid)
check(tc_got.get("kind") == "container" and tc_got.get("p") == tc_eid["character-corpse"] and tc_got.get("inv") == {"chest": [["coal", 30], ["iron-plate", 50]]}
      and tc_got["slots"]["chest"][:3] == [["coal", 30], ["iron-plate", 50], 0], f"corpses: a corpse opens like a chest, neutral as it is: {tc_got}")
send({"t": "take", "u": tc_wid, "item": "coal", "n": 10})
tc_got = tc_gui(tc_wid)
check(tc_main.get_item_count("coal") == tc_have + 10 and tc_inv.get_item_count("coal") == 20, f"corpses: some of one thing is taken: {tc_got.get('inv')}")
tc_main.insert(lua.table_from({"name": "wood", "count": 5}))
tc_at = next(i for i in range(1, 40) if tc_main[i].valid_for_read and tc_main[i].name == "wood")
send({"t": "put", "u": tc_wid, "item": "wood", "n": 5})
send({"t": "xfer", "u": tc_wid, "from": "main", "fi": tc_at, "k": "stack"})
send({"t": "move", "u": tc_wid, "from": "main", "fi": tc_at, "to": "chest", "ti": 5})
send({"t": "move", "u": tc_wid, "from": "chest", "fi": 1, "to": "main", "ti": tc_at})
tick(2)
check(tc_inv.get_item_count("wood") == 0 and tc_inv.get_item_count("coal") == 20, "corpses: nothing goes into one, a swap's other half neither")
take()
send({"t": "xfer", "u": tc_wid, "from": "chest", "fi": 1, "k": "stack"})
tc_got = tc_gui(tc_wid)
check(tc_main.get_item_count("coal") == tc_have + 30 and tc_got.get("inv") == {"chest": [["iron-plate", 50]]}, f"corpses: Shift+click takes the stack: {tc_got}")
send({"t": "take", "u": tc_wid, "item": "iron-plate", "n": 50})
tick(3)
tc_got = take()
check(not tc_dead.valid and [m for m in of_type(tc_got, "gui") if m["u"] == tc_wid and m.get("closed")]
      and [m for m in of_type(tc_got, "del") if m.get("p") == tc_eid["character-corpse"]],
      "corpses: with its last thing the corpse goes and the window closes")
# The last thing taken and the window closed at once; and a second corpse where the first lay.
tc_dead, tc_inv, tc_wid = tc_body(tc_x + 2.5, tc_y + 1.5, coal=1)
tc_two, tc_inv2, _ = tc_body(tc_x + 2.5, tc_y + 1.5, stone=7)
tc_open(tc_dead)
tick(1)
send({"t": "take", "u": tc_wid, "item": "coal", "n": 1})
send({"t": "take", "u": tc_wid, "item": "stone", "n": 7})
send({"t": "close"})
tick(2)
check(not tc_dead.valid and tc_two.valid and tc_inv2.get_item_count("stone") == 7, "corpses: closed at once it still goes; the one under it keeps its things")
take()
tc_open(tc_two)
check(tc_gui(tc_wid).get("inv") == {"chest": [["stone", 7]]}, "corpses: that one opens then")
# Walked away from, and one out of reach.
tc_me.teleport(lua.table_from({"x": tc_x + 60.5, "y": tc_y + 0.5}))
tick(32)
check([m for m in of_type(take(), "gui") if m["u"] == tc_wid and m.get("closed")], "corpses: out of reach the window closes")
send({"t": "take", "u": tc_wid, "item": "stone", "n": 7})
tc_open(tc_two)
check(not tc_gui(tc_wid) and tc_inv2.get_item_count("stone") == 7, "corpses: one out of reach neither opens nor gives anything")
tc_two.destroy()
tick(2)
take()
