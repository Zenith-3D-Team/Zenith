# Bridge test slice 91_whose_trash.py
# "trash" with a building open is two things: the building's trash slots and the character's own. The client says which
# (`fc`, `tc`). Checked: a stack held from the character's own trash goes where it was clicked, in a chest without trash
# slots and in a requester chest that has something in its own; a stack of the building's goes into the character's; the
# building's own still come out; a client from before the flags works in a building without trash; nothing is made or lost.
# And from the remote view: no delivery is ordered into a machine's result slot, which only gives.

fresh_world()

send({"t": "hello", "v": 1, "sid": "wt", "w": 1})
tick(30)
take()
wt_c = g.storage.f3d.puppet
wt_main = wt_c.get_main_inventory()
wt_own = wt_c.get_inventory(g.defines.inventory.character_trash)
wt_chest = spawn("wooden-chest", 3.5, 0.5, force="player")
wt_req = spawn("requester-chest", 3.5, 2.5, force="player")
wt_far = spawn("space-platform-hub", 400.0, 400.0, force="player")
wt_box = wt_chest.get_inventory(g.defines.inventory.chest)
wt_req_box, wt_req_trash = F.inventories[wt_req]["chest"], F.inventories[wt_req]["trash"]
wt_all = {"bag": wt_main, "own": wt_own, "chest": wt_box, "req": wt_req_box, "req trash": wt_req_trash}
wt_clear = lua.eval("function(inv) for i = 1, #inv do inv[i].clear() end end")


def wt_has():
    out = {}
    for name, inv in wt_all.items():
        for item in ("iron-plate", "copper-plate", "wood"):
            n = inv.get_item_count(item)
            if n:
                out[(name, item)] = n
    return out


def wt_case(name, building, msg, want, own=("iron-plate", 20), theirs=("copper-plate", 7), chest=None):
    for inv in wt_all.values():
        wt_clear(inv)
    wt_own[1].set_stack(lua.table_from({"name": own[0], "count": own[1]}))
    wt_req_trash[1].set_stack(lua.table_from({"name": theirs[0], "count": theirs[1]}))
    if chest:
        inv, item, n = chest
        inv[1].set_stack(lua.table_from({"name": item, "count": n}))
    send({"t": "close"})
    send(open_cmd(building))
    tick(2)
    take()
    send({**msg, "u": building.unit_number})
    tick(1)
    said = [m.get("text") for m in of_type(take(), "msg")]
    check(wt_has() == want, f"whose trash, {name}: {wt_has()}, not {want}; {said}")


wt_move = {"t": "move", "from": "trash", "fi": 1, "to": "chest", "ti": 2}
wt_case("own stack into a chest without trash slots", wt_chest, {**wt_move, "fc": 1},
        {("chest", "iron-plate"): 20, ("req trash", "copper-plate"): 7})
wt_case("one of it", wt_chest, {**wt_move, "n": 1, "fc": 1},
        {("own", "iron-plate"): 19, ("chest", "iron-plate"): 1, ("req trash", "copper-plate"): 7})
wt_case("own stack into a requester chest with something in its trash", wt_req, {**wt_move, "fc": 1},
        {("req", "iron-plate"): 20, ("req trash", "copper-plate"): 7})
wt_case("own stack onto another item in the requester chest: those two swap", wt_req, {**wt_move, "ti": 1, "fc": 1},
        {("req", "iron-plate"): 20, ("own", "wood"): 5, ("req trash", "copper-plate"): 7}, chest=(wt_req_box, "wood", 5))
wt_case("own stack into the building's trash slot of the same number", wt_req,
        {"t": "move", "from": "trash", "fi": 1, "to": "trash", "ti": 1, "fc": 1},
        {("req trash", "iron-plate"): 27}, theirs=("iron-plate", 7))
wt_case("the requester chest's stack into the character's trash", wt_req,
        {"t": "move", "from": "chest", "fi": 1, "to": "trash", "ti": 2, "tc": 1},
        {("own", "iron-plate"): 20, ("own", "wood"): 5, ("req trash", "copper-plate"): 7}, chest=(wt_req_box, "wood", 5))
wt_case("the building's own trash still comes out", wt_req, {"t": "move", "from": "trash", "fi": 1, "to": "main", "ti": 3},
        {("own", "iron-plate"): 20, ("bag", "copper-plate"): 7})
wt_case("a client from before the flags, a chest without trash slots", wt_chest, wt_move,
        {("chest", "iron-plate"): 20, ("req trash", "copper-plate"): 7})
wt_case("Shift+click on the character's trash", wt_req, {"t": "xfer", "from": "trash", "fi": 1, "k": "stack", "fc": 1},
        {("req", "iron-plate"): 20, ("req trash", "copper-plate"): 7})
wt_case("Shift+click on the building's trash", wt_req, {"t": "xfer", "from": "trash", "fi": 1, "k": "stack"},
        {("own", "iron-plate"): 20, ("bag", "copper-plate"): 7})
wt_case("Shift+click on the character's trash, a client from before the flags, a chest without trash slots", wt_chest,
        {"t": "xfer", "from": "trash", "fi": 1, "k": "stack"}, {("chest", "iron-plate"): 20, ("req trash", "copper-plate"): 7})

# A platform hub's own two inventories move from any distance; the character's trash never goes along that way.
wt_all.update({"hub": F.inventories[wt_far]["chest"], "hub trash": F.inventories[wt_far]["trash"]})
for wt_flags in ({"fc": 1}, {}):
    for wt_inv in wt_all.values():
        wt_clear(wt_inv)
    wt_own[1].set_stack(lua.table_from({"name": "iron-plate", "count": 20}))
    F.inventories[wt_far]["trash"][1].set_stack(lua.table_from({"name": "wood", "count": 5}))
    g.storage.f3d.screen = lua.table_from({"entity": wt_far, "unit": wt_far.unit_number, "sent": 0, "due": 0, "remote": True})
    send({**wt_move, "u": wt_far.unit_number, **wt_flags})
    check(wt_has() == ({("own", "iron-plate"): 20, ("hub trash", "wood"): 5} if wt_flags else {("own", "iron-plate"): 20, ("hub", "wood"): 5}),
          f"whose trash, a hub out of reach {wt_flags}: {wt_has()}")
    take()
send({"t": "close"})
wt_far.destroy()

# A delivery asked for from afar (`modreq`): never into a machine's result slot, as with a move by hand.
wt_furnace = spawn("stone-furnace", 6.5, 6.0, force="player")
g.defines.inventory.crafter_output = 3  # 2.1's name, which the stub's defines leave out
for wt_role in ("output", "fuel"):
    g.storage.f3d.screen = lua.table_from({"entity": wt_furnace, "unit": wt_furnace.unit_number, "sent": 0, "due": 0, "remote": True})
    take()
    send({"t": "modreq", "role": wt_role, "item": "coal", "n": 5, "s": 1, "u": wt_furnace.unit_number})
    wt_said = [m.get("text") for m in of_type(take(), "msg")]
    wt_asked = F.proxies[wt_furnace] is not None
    check(wt_asked == (wt_role == "fuel") and (wt_asked or wt_said == ["Can't put that there"]),
          f"a delivery into a furnace's {wt_role} slot: {'ordered' if wt_asked else 'not ordered'}, {wt_said}")
g.defines.inventory.crafter_output = None
send({"t": "close"})
wt_furnace.destroy()
