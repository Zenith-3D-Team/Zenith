# Bridge test slice 113: a constant combinator's first signals as its Alt-mode icon (`extra.ai`, `aiu`; alt_mode.lua).

fresh_world()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(4)
take()
wc_record = lua.eval('function(e) return package.loaded["scripts.world"].record(e) end')
wc_me = g.storage.f3d.puppet
wc_x, wc_y = math.floor(wc_me.position.x), math.floor(wc_me.position.y)
wc_chunks = [[x, y] for x in range(wc_x // 32 - 1, wc_x // 32 + 2) for y in range(wc_y // 32 - 1, wc_y // 32 + 2)]
for wc_cx, wc_cy in wc_chunks:
    F.charted[f"{wc_cx},{wc_cy}"] = True
send({"t": "sub", "c": wc_chunks})
tick(120)
take()


def wc_icon(e):
    rec = to_py(wc_record(e))
    return rec[5].get("ai") if len(rec) == 6 else None


def wc_filters(section, *signals):
    section.filters = lua.table_from([{"value": {"type": t, "name": n, "quality": "normal", "comparator": "="}, "min": 1}
                                      for t, n in signals], recursive=True)


def wc_told(e):
    """The icon in each `aiu` row for the entity since the last take()."""
    return [r[1:] for m in of_type(take(), "aiu") for r in m["l"] if r[0] == e.unit_number]


wc_const = spawn("constant-combinator", wc_x + 3.5, wc_y + 3.5, force="player")
wc_b = wc_const.get_control_behavior()
check(wc_icon(wc_const) is None, f"constant combinator: without signals no icon: {wc_icon(wc_const)}")
wc_filters(wc_b.get_section(1), ("virtual", "signal-A"), ("item", "iron-plate"), ("fluid", "water"))
got = wc_icon(wc_const)
check(got == ["virtual", "signal-A", ["iron-plate", "water"]], f"constant combinator: three signals, three icons in their order: {got}")
wc_filters(wc_b.add_section(None), ("item", "iron-plate"), ("item", "coal"), ("item", "stone"))
got = wc_icon(wc_const)
check(got == ["virtual", "signal-A", ["iron-plate", "water", "coal"]], f"constant combinator: the first four different ones: {got}")
wc_b.get_section(1).active = False
got = wc_icon(wc_const)
check(got == ["item", "iron-plate", ["coal", "stone"]], f"constant combinator: a section switched off is left out: {got}")
wc_nil = lua.table_from([{"value": {"name": "coal", "quality": "normal"}, "min": 1}], recursive=True)
wc_b.get_section(2).filters = wc_nil
got = wc_icon(wc_const)
check(got == ["item", "coal"], f"constant combinator: a signal without a type is an item: {got}")

# Changed in Factorio's window, and by a paste: told at once.
take()
wc_filters(wc_b.get_section(2), ("item", "stone"))
F["raise"]("on_gui_closed", lua.table_from({"entity": wc_const, "player_index": 1}))
tick(2)
got = wc_told(wc_const)
check(got and got[-1] == ["item", "stone"], f"constant combinator: its window closed in Factorio sends the icon: {got}")
wc_filters(wc_b.get_section(2))
F["raise"]("on_entity_settings_pasted", lua.table_from({"destination": wc_const, "source": wc_const, "player_index": 1}))
tick(2)
got = wc_told(wc_const)
check(got and got[-1] == [""], f"constant combinator: emptied by a paste, it shows none: {got}")

# Zenith's own window.
send(open_cmd(wc_const))
tick(2)
take()
send({"t": "set_cb", "u": wc_const.unit_number, "cb": {"enabled": True, "sections": [
    {"g": "", "on": 1, "m": 1, "s": [["fluid", "water", 5], ["item", "coal", 2]]}]}})
tick(60)
got = wc_told(wc_const)
check(got == [["fluid", "water", ["coal"]]], f"constant combinator: set in Zenith's window: {got}")

# A chest's requests still are its items alone.
wc_chest = spawn("requester-chest", wc_x + 7.5, wc_y + 3.5, force="player")
check(wc_icon(wc_chest) is None, f"requester chest: empty, no icon: {wc_icon(wc_chest)}")
for e in (wc_const, wc_chest):
    e.destroy()
tick(2)
take()
