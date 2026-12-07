# Bridge test slice 18: QOL-GAPS I1 and I3. Factorio's copy-inventory-filter / paste-inventory-filter
# (filter_copy, filter_paste: one slot's whole ItemFilter, between the main inventory and an open cargo
# wagon) and blueprint-library records on the quickbar (qb_set's `rec`, qb's `rec`; a player's own
# quickbar holds the game's records itself as QuickBarSlot {type = "record"}).

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
qf_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
qf_me = g.storage.f3d.puppet
qf_main = qf_me.get_main_inventory()


def qf_filter(inv, i):
    f = inv.get_filter(i)
    return None if f is None else (f["name"], f["quality"], f["comparator"])


def qf_fl():
    tick(2)
    sl = of_type(take(), "slots")
    return sl[-1].get("fl") if sl else None


# --- I1: copy and paste inventory filters ---------------------------------------------------------
qf_main.set_filter(3, lua.table_from({"name": "iron-plate", "quality": "rare", "comparator": "="}))
send({"t": "filter_paste", "inv": "main", "i": 5})
tick(2)
take()
check(qf_filter(qf_main, 5) is None, "I1: paste before any copy does nothing")
send({"t": "filter_copy", "inv": "main", "i": 3})
send({"t": "filter_paste", "inv": "main", "i": 5})
fl = qf_fl()
check(qf_filter(qf_main, 5) == ("iron-plate", "rare", "="), f"I1: the pasted filter keeps its quality and comparator: {qf_filter(qf_main, 5)}")
check(fl == [[3, "iron-plate"], [5, "iron-plate"]], f"I1: and the slots go to the client with it (fl): {fl}")
qf_main.set_filter(8, lua.table_from({"name": "coal"}))  # any quality
send({"t": "filter_copy", "inv": "main", "i": 8})
send({"t": "filter_paste", "inv": "main", "i": 9})
tick(2)
check(qf_filter(qf_main, 9) == ("coal", None, "="), f"I1: an any-quality filter pastes as any quality: {qf_filter(qf_main, 9)}")
send({"t": "filter_copy", "inv": "main", "i": 7})
send({"t": "filter_paste", "inv": "main", "i": 3})
fl = qf_fl()
check(qf_filter(qf_main, 3) is None and fl == [[5, "iron-plate"], [8, "coal"], [9, "coal"]],
      f"I1: a slot without a filter copies none, whose paste clears one: {fl}")
send({"t": "filter_copy", "inv": "main", "i": 5})
for bad in ({"inv": "trash", "i": 1}, {"inv": "main", "i": 0}, {"inv": "main", "i": 999}, {"inv": "cargo", "i": 1}):
    send({"t": "filter_paste", **bad})
tick(2)
check(all(qf_filter(qf_main, i) is None for i in (1, 2, 3, 4, 6, 7)), "I1: other inventories, bad slots and a wagon not open are refused")
# Between the main inventory and an open cargo wagon, both ways.
qf_x, qf_y = qf_me.position.x, qf_me.position.y
qf_wagon = spawn("cargo-wagon", qf_x + 3, qf_y, force="player")
qf_cargo = qf_wagon.get_inventory(g.defines.inventory.cargo_wagon)
send({"t": "open", "u": qf_wagon.unit_number, "p": qf_eid["cargo-wagon"], "x": fixed(qf_wagon.position.x), "y": fixed(qf_wagon.position.y)})
tick(2)
take()
send({"t": "filter_paste", "inv": "cargo", "i": 2, "u": qf_wagon.unit_number})
tick(2)
gui = [m for m in of_type(take(), "gui") if m["u"] == qf_wagon.unit_number]
check(qf_filter(qf_cargo, 2) == ("iron-plate", "rare", "=") and gui and gui[-1].get("wfl") == [[2, "iron-plate"]],
      f"I1: a main inventory slot's filter pastes into an open wagon's slot: {qf_filter(qf_cargo, 2)} {gui[-1].get('wfl') if gui else None}")
qf_cargo.set_filter(4, "stone")
send({"t": "filter_copy", "inv": "cargo", "i": 4, "u": qf_wagon.unit_number})
send({"t": "filter_paste", "inv": "main", "i": 10})
tick(2)
check(qf_filter(qf_main, 10) == ("stone", "normal", "="), f"I1: and a wagon's into the main inventory: {qf_filter(qf_main, 10)}")
send({"t": "close"})
tick(2)
take()
qf_wagon.destroy()
for i in (5, 8, 9, 10):
    qf_main.set_filter(i, None)
tick(12)
take()

# --- I3: library records on the quickbar (the bridge's own character: the mod keeps them) ----------
qf_mine = {"src": "mine", "path": [2, 0], "item": "blueprint", "label": "Smelter", "ic": [["item", "stone-furnace"]]}


def qf_qb():
    tick(1)
    qb = of_type(take(), "qb")
    return qb[-1] if qb else {}


send({"t": "qb_set", "i": 4, "item": "", "rec": qf_mine})
qb = qf_qb()
check(qb.get("l", [None] * 4)[3] == "" and qb.get("rec") == [{"i": 4, **qf_mine}],
      f"I3: a record from the client's library pinned to slot 4 comes back in qb's rec: {qb.get('rec')}")
for bad in ({"src": "elsewhere", "path": [1], "item": "blueprint"}, {"src": "mine", "path": [], "item": "blueprint"},
            {"src": "mine", "path": [1], "item": "iron-plate"}, {"src": "game", "ix": 0, "item": "blueprint"},
            {"src": "mine", "path": [1, -2], "item": "blueprint"}, "blueprint"):
    send({"t": "qb_set", "i": 5, "item": "", "rec": bad})
tick(1)
check(not of_type(take(), "qb") and g.storage.f3d.quickbar.recs[5] is None, "I3: what isn't a record is refused")
send({"t": "qb_set", "i": 6, "item": "", "rec": {"src": "game", "ix": 2, "item": "blueprint-book", "label": "Rails"}})
qb = qf_qb()
check([r["i"] for r in qb.get("rec", [])] == [4, 6] and qb["rec"][1]["ix"] == 2 and qb["rec"][1]["src"] == "game",
      f"I3: a game library record too, by its index: {qb.get('rec')}")
send({"t": "qb_set", "i": 4, "item": "transport-belt"})
qb = qf_qb()
check(qb["l"][3] == "transport-belt" and [r["i"] for r in qb.get("rec", [])] == [6], f"I3: an item pinned over a record replaces it: {qb.get('rec')}")
send({"t": "qb_set", "i": 6, "item": ""})
qb = qf_qb()
check("rec" not in qb, f"I3: clearing the slot clears the record: {qb.get('rec')}")
send({"t": "qb_set", "i": 7, "item": "", "rec": qf_mine})
tick(1)
take()

# Hybrid: the player's own quickbar holds the game's records (as Factorio's window shows them).
qf_mall = F.make_record("blueprint", "Mall", "0eNqrrgUAAXUA+Q==")
F.game_blueprints[1] = F.make_record("deconstruction-planner", "", "0eNqrrgUAAXUA+Q==")
F.game_blueprints[2] = qf_mall
F.multiplayer = False
qf_player = F.make_player(qf_me)
send({"t": "hello", "v": 1, "sid": "sp", "w": 0})
tick(4)
qb = of_type(take(), "qb")
qb = qb[-1] if qb else {}
check([r["i"] for r in qb.get("rec", [])] == [7] and qb["rec"][0]["src"] == "mine",
      f"I3 hybrid: the client's own record the mod kept still shows: {qb.get('rec')}")
send({"t": "qb_set", "i": 12, "item": "", "rec": {"src": "game", "ix": 2, "item": "blueprint", "label": "Mall"}})
qb = qf_qb()
slot12 = qf_player.get_quick_bar_slot(2, 2)
qf_same = lua.eval("function(a, b) return rawequal(a, b) end")
check(slot12 is not None and slot12["type"] == "record" and qf_same(slot12["record"], qf_mall),
      "I3 hybrid: a game record goes into the player's own slot (set_quick_bar_slot with {type = record})")
rec12 = [r for r in qb.get("rec", []) if r["i"] == 12]
check(rec12 and rec12[0]["src"] == "game" and rec12[0]["ix"] == 2 and rec12[0]["label"] == "Mall"
      and rec12[0]["ic"] == [["item", "transport-belt"]] and g.storage.f3d.quickbar.recs[12] is None,
      f"I3 hybrid: and comes back from it, read as the game library's 2nd record with its icons: {rec12}")
qf_player.set_quick_bar_slot(3, 1, lua.table_from({"type": "record", "record": F.game_blueprints[1]}))
qf_player.set_quick_bar_slot(1, 7, "wood")
tick(31)
qb = of_type(take(), "qb")
qb = qb[-1] if qb else {}
got = sorted((r["i"], r["src"], r.get("ix")) for r in qb.get("rec", []))
check(got == [(12, "game", 2), (21, "game", 1)] and qb["l"][6] == "wood",
      f"I3 hybrid: a record pinned in the Factorio window is sent; an item there takes the slot from the client's record: {got}")
send({"t": "qb_set", "i": 12, "item": ""})
tick(1)
take()
check(qf_player.get_quick_bar_slot(2, 2) is None, "I3 hybrid: clearing the slot clears the player's")
F.multiplayer = True
