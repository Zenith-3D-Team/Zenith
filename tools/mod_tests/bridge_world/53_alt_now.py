# --- alt_now (/f3d-perf, on by default): Alt-mode chest icons follow a take or a fast replace at once ----------------
# Owner's play test: items taken out of a chest left its Alt-mode icon as it was until later, and a chest placed over
# one with items in it (wooden -> iron, contents kept) showed no icon until a later round. In Factorio both show at
# once. The rounds read the chests at most every CONTENTS_ROUND (60) ticks, stretched by the update rate; with
# alt_now the chest a known action touched is read on the next tick. Off: the next round, as before.

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
an_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
an_me = g.storage.f3d.puppet


def an_fill(entity, role, name, count):
    F.inventories[entity][role].insert(lua.table_from({"name": name, "count": count}))


def an_open(entity):
    return {"t": "open", "u": entity.unit_number, "p": an_eid[entity.name],
            "x": fixed(entity.position.x), "y": fixed(entity.position.y)}


an_perf = lua.eval('package.loaded["scripts.perf"]')
check(an_perf.OPTIONS.alt_now is True, "alt_now defaults to on")


def an_target(e):
    return {"u": e.unit_number, "p": an_eid[e.name], "x": fixed(e.position.x), "y": fixed(e.position.y)}


def an_rows(msgs, t="ac"):
    return [r for m in of_type(msgs, t) for r in m["l"]]


def an_until(unit, limit, t="ac"):
    """Ticks until an `ac` (or `am`) row for `unit` arrives (None if not within `limit`), and that row."""
    for n in range(1, limit + 1):
        tick(1)
        for r in an_rows(take(), t):
            if r[0] == unit:
                return n, r
    return None, None


def an_setup(g_alt):
    send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
    send({"t": "focus", "x": fixed(2), "y": fixed(2), "r": 32})
    send({"t": "sub", "c": [[0, 0]]})
    an_me.position = lua.table_from({"x": 0, "y": 0})
    tick(1)
    send({"t": "altc", "on": 1, "g": g_alt})
    tick(5)
    return {r[0]: r for r in an_rows(take())}


an_focus = to_py(g.storage.f3d.focus)


def an_case(on, g_alt):
    g.storage.f3d_perf = None if on else lua.table_from({"alt_now": False})
    chest = spawn("wooden-chest", 2.5, 2.5, force="player")
    an_fill(chest, "chest", "coal", 30)
    an_fill(chest, "chest", "iron-plate", 60)
    rows = an_setup(g_alt)
    first = rows.get(chest.unit_number)
    # 1. Ctrl+click with an empty hand takes everything out: the icon goes.
    send({"t": "fast", **an_target(chest), "half": 0})
    took, row = an_until(chest.unit_number, 200)
    res = {"first": first, "take": (took, row)}
    # 2. Through the chest's window: a take of one kind changes the icons.
    an_fill(chest, "chest", "stone", 10)
    an_fill(chest, "chest", "wood", 5)
    an_until(chest.unit_number, 200)  # (the round sees the fill)
    send(an_open(chest))
    tick(2)
    take()
    send({"t": "take", "u": chest.unit_number, "inv": "chest", "item": "stone", "n": 10})
    res["window"] = an_until(chest.unit_number, 200)
    send({"t": "close"})
    tick(1)
    take()
    # 3. A fast replace: the new chest holds the old one's contents when on_built_entity comes. (Factorio 2.1 raises
    # no mined event for the replaced chest, measured live: its row goes at the next round's end, its record at once.)
    an_fill(chest, "chest", "copper-plate", 40)
    an_until(chest.unit_number, 200)
    chest.destroy()
    iron = spawn("storage-chest", 2.5, 2.5, force="player")  # (the fake has no iron chest: another container)
    an_fill(iron, "chest", "copper-plate", 40)
    an_fill(iron, "chest", "wood", 5)
    F["raise"]("on_built_entity", lua.table_from({"entity": iron, "player_index": 1}))
    n_new, r_new = an_until(iron.unit_number, 200)
    # 4. It stays: the round under way and the next keep the new chest's icon (no [unit] then the icon again).
    tick(150)
    res["after"] = [r for r in an_rows(take()) if r[0] == iron.unit_number]
    # 5. Mined (on_player_mined_entity, the chest still valid): its row goes at once.
    F["raise"]("on_player_mined_entity", lua.table_from({"entity": iron, "player_index": 1}))
    mined_unit = iron.unit_number
    iron.destroy()
    gone = an_until(mined_unit, 200)[0]
    res["replace"] = (n_new, r_new, gone)
    # 6. A machine's modules taken through its window: `am` at once too.
    asm = spawn("assembling-machine-1", 6.5, 2.5, force="player")
    an_fill(asm, "modules", "speed-module", 2)
    an_until(asm.unit_number, 200, "am")
    send(an_open(asm))
    tick(2)
    take()
    send({"t": "take", "u": asm.unit_number, "inv": "modules", "item": "speed-module", "n": 2})
    res["modules"] = an_until(asm.unit_number, 200, "am")
    send({"t": "close"})
    send({"t": "altc", "on": 0})
    tick(2)
    take()
    asm.destroy()
    g.storage.f3d_perf = None
    return res


an_on = an_case(True, 11)
an_off = an_case(False, 12)
print(f"  alt_now: ticks to the icon on / off: take {an_on['take'][0]} / {an_off['take'][0]}, "
      f"window {an_on['window'][0]} / {an_off['window'][0]}, replace {an_on['replace'][0]} / {an_off['replace'][0]}, "
      f"mined {an_on['replace'][2]} / {an_off['replace'][2]}, modules {an_on['modules'][0]} / {an_off['modules'][0]}")
check(an_on["first"] is not None and an_on["first"][1] == "iron-plate", f"alt_now: the chest's icon is sent first: {an_on['first']}")
check(an_on["take"][0] is not None and an_on["take"][0] <= 2 and an_on["take"][1] == [an_on["first"][0]],
      f"alt_now: Ctrl+click taking everything clears the chest's icon within 2 ticks: {an_on['take']}")
check(an_off["take"][0] is not None and an_off["take"][0] > 2,
      f"alt_now off: as before, the icon waits for the next round: {an_off['take']}")
check(an_on["window"][0] is not None and an_on["window"][0] <= 2 and an_on["window"][1][1:] == ["wood"],
      f"alt_now: a take through the chest's window changes its icons within 2 ticks: {an_on['window']}")
check(an_off["window"][0] is not None and an_off["window"][0] > 2, f"alt_now off: the window take waits: {an_off['window']}")
check(an_on["replace"][0] is not None and an_on["replace"][0] <= 2
      and an_on["replace"][1][1:] == ["copper-plate", ["wood"]] and an_on["replace"][2] is not None and an_on["replace"][2] <= 2,
      f"alt_now: a fast-replaced chest shows the contents it took over within 2 ticks, a mined chest's row goes as fast: {an_on['replace']}")
check(an_off["replace"][0] is not None and an_off["replace"][0] > 2,
      f"alt_now off: the replaced chest's icon waits for a round: {an_off['replace']}")
check(an_on["after"] == [], f"alt_now: the new chest's icon stays through the next rounds (no [unit] and again): {an_on['after']}")
check(an_on["modules"][0] is not None and an_on["modules"][0] <= 2,
      f"alt_now: modules taken out of a machine's window change its `am` icons within 2 ticks: {an_on['modules']}")

# Hybrid (Factorio's own window): its fast transfer names the chest; an inventory change with a chest open touches it.
an_hy = spawn("wooden-chest", 4.5, 2.5, force="player")
an_fill(an_hy, "chest", "coal", 30)
an_setup(13)
F.inventories[an_hy]["chest"].remove(lua.table_from({"name": "coal", "count": 30}))
F["raise"]("on_player_fast_transferred", lua.table_from({"entity": an_hy, "player_index": 1, "from_player": True}))
an_hy_take = an_until(an_hy.unit_number, 200)
check(an_hy_take[0] is not None and an_hy_take[0] <= 2 and an_hy_take[1] == [an_hy.unit_number],
      f"alt_now: Factorio's own fast transfer (hybrid) clears the icon within 2 ticks: {an_hy_take}")
an_fill(an_hy, "chest", "stone", 3)
an_hp = F.make_player(an_me)
an_hp.opened = an_hy
take()
F["raise"]("on_player_main_inventory_changed", lua.table_from({"player_index": 1}))
an_hy_put = an_until(an_hy.unit_number, 200)
check(an_hy_put[0] is not None and an_hy_put[0] <= 2 and an_hy_put[1] == [an_hy.unit_number, "stone"],
      f"alt_now: an inventory change with the chest open in Factorio's window reads it within 2 ticks: {an_hy_put}")
an_hp.opened = None
send({"t": "altc", "on": 0})
tick(2)
take()
an_hy.destroy()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
send({"t": "focus", "x": fixed(an_focus["x"]), "y": fixed(an_focus["y"]), "r": int(an_focus["r"])})
tick(1)
take()
