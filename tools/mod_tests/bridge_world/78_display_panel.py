# --- Display panels' message over the panel (base-game gap): `extra.dpm` and `aiu` dpm ----------------------------
# Factorio draws a display panel's icon over it, and its text when hovered or (with "Always show in Alt-mode") in
# Alt-mode. The bridge sends what the panel shows: [icon type, icon name, text, show 0/1] with the record, and its
# changes in `aiu` (alt_mode.lua's channels): a wired panel is in the Alt-mode watch (its messages' conditions change
# it with no event), the rest change through events (window closed, paste, the open screen's settings).

fresh_world()
dp_mod = lua.eval('package.loaded["scripts.display_panel"]')
dp_record = lua.eval('function(e) return package.loaded["scripts.world"].record(e) end')
dp_ids = g.defines.wire_connector_id


def dp_msg(e):
    return to_py(dp_mod.message(e))


def dp_sig(type_, name):
    return lua.table_from({"type": type_, "name": name})


def dp_cond(fulfilled):
    c = {"comparator": ">", "constant": 0, "first_signal": dp_sig("virtual", "signal-A")}
    if fulfilled is not None:
        c["fulfilled"] = fulfilled
    return lua.table_from(c)


def dp_records(e, rows):
    """rows: [(text, (type, name) or None, fulfilled or None), ...] as the panel's messages."""
    recs = []
    for text, icon, ful in rows:
        r = {"text": text, "condition": dp_cond(ful)}
        if icon:
            r["icon"] = dp_sig(*icon)
        recs.append(lua.table_from(r))
    e.get_or_create_control_behavior().records = lua.table_from(recs)


def dp_wire(e, on=True):
    F.networks[e] = lua.table_from({dp_ids.circuit_red: lua.table_from({"network_id": 41})}) if on else None


# 1. Static: the panel's own icon and text; show follows "Always show in Alt-mode".
dp_a = spawn("display-panel", 3.5, 3.5, force="player")
check(dp_msg(dp_a) is None, f"display panel: nothing set shows nothing: {dp_msg(dp_a)}")
dp_a.display_panel_icon = dp_sig("item", "iron-plate")
dp_a.display_panel_text = "Iron here"
check(dp_msg(dp_a) == ["item", "iron-plate", "Iron here", 0], f"display panel: static icon and text: {dp_msg(dp_a)}")
dp_a.display_panel_always_show = True
check(dp_msg(dp_a) == ["item", "iron-plate", "Iron here", 1], f"display panel: always show sets show 1: {dp_msg(dp_a)}")
dp_a.display_panel_icon = None
check(dp_msg(dp_a) == ["", "", "Iron here", 1], f"display panel: text only, no icon: {dp_msg(dp_a)}")
dp_a.display_panel_icon = lua.table_from({"name": "signal-check"})
dp_a.display_panel_text = ""
check(dp_msg(dp_a) == ["item", "signal-check", "", 1], f"display panel: a SignalID without type is an item's: {dp_msg(dp_a)}")
dp_a.display_panel_icon = dp_sig("virtual", "signal-check")
check(dp_msg(dp_a) == ["virtual", "signal-check", "", 1], f"display panel: virtual signal icon: {dp_msg(dp_a)}")
# Long text is cut to MAX_TEXT bytes on a UTF-8 boundary (an "e with acute" is two bytes).
dp_long = "a" + "é" * 150
dp_a.display_panel_text = dp_long
dp_cut = dp_msg(dp_a)[2]
check(len(dp_cut.encode("utf-8")) <= 200 and dp_long.startswith(dp_cut) and len(dp_cut) == 100,
      f"display panel: long text cut on a character boundary: {len(dp_cut.encode('utf-8'))} bytes, {len(dp_cut)} chars")
dp_a.display_panel_text = "Iron here"

# 2. Wired with messages: the first whose condition holds wins; none holding shows nothing.
dp_b = spawn("display-panel", 5.5, 3.5, force="player")
dp_b.display_panel_text = "static"
dp_b.display_panel_icon = dp_sig("item", "coal")
dp_records(dp_b, [("low", ("item", "iron-plate"), False), ("mid", ("virtual", "signal-B"), True), ("high", None, True)])
check(dp_msg(dp_b) == ["item", "coal", "static", 0], f"display panel: messages without a wire leave the static message: {dp_msg(dp_b)}")
dp_wire(dp_b)
check(dp_msg(dp_b) == ["virtual", "signal-B", "mid", 0], f"display panel: wired, the first message that holds: {dp_msg(dp_b)}")
dp_records(dp_b, [("low", ("item", "iron-plate"), False), ("mid", ("virtual", "signal-B"), False)])
check(dp_msg(dp_b) is None, f"display panel: wired, no condition holds: nothing shown: {dp_msg(dp_b)}")
# No `fulfilled` from the game: the entity's visible icon and text, as the control behaviour set them.
dp_records(dp_b, [("low", ("item", "iron-plate"), None)])
check(dp_msg(dp_b) == ["item", "coal", "static", 0], f"display panel: no fulfilled flags: the visible fields: {dp_msg(dp_b)}")
check(dp_msg(spawn("small-lamp", 9.5, 9.5, force="player")) is None, "display panel: other types have no message")

# 3. The record carries it as extra.dpm; a panel with nothing has none.
dp_wire(dp_b, False)
dp_rec = to_py(dp_record(dp_a))
check(len(dp_rec) == 6 and dp_rec[5].get("dpm") == ["virtual", "signal-check", "Iron here", 1] and "ai" not in dp_rec[5],
      f"display panel: the record has extra.dpm (no Alt-mode icon): {dp_rec}")
dp_c = spawn("display-panel", 7.5, 3.5, force="player")
dp_rec_c = to_py(dp_record(dp_c))
check(len(dp_rec_c) == 5 or "dpm" not in dp_rec_c[5], f"display panel: an empty panel's record has no dpm: {dp_rec_c}")

# 4. Change detection with a client: the wired panel through the watch, the others through events.
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
dp_me = g.storage.f3d.puppet
dp_me.position = lua.table_from({"x": 1, "y": 1})
send({"t": "focus", "x": fixed(2), "y": fixed(2), "r": 32})
tick(4)
dp_eid = {rec[1]: rec[0] for m in of_type(take(), "protos") for rec in m["l"]}
F.connect(dp_b, dp_c, g.defines.wire_type.red)  # extra.r: the watch takes it
dp_wire(dp_b)
dp_records(dp_b, [("low", ("item", "iron-plate"), True), ("mid", ("virtual", "signal-B"), False)])
send({"t": "sub", "c": [[0, 0]]})
tick(3)
dp_sent = {}
for m in of_type(take(), "ents"):
    for rec in m["e"]:
        if isinstance(rec, list) and len(rec) == 6 and isinstance(rec[5], dict) and "dpm" in rec[5]:
            dp_sent[rec[0]] = rec[5]["dpm"]
check(dp_sent.get(dp_b.unit_number) == ["item", "iron-plate", "low", 0],
      f"display panel: the chunk's record carries the wired panel's message: {dp_sent}")
check(g.storage.f3d.altw is not None and g.storage.f3d.altw[dp_b.unit_number] is not None,
      "display panel: a wired panel is in the Alt-mode watch")
check(g.storage.f3d.altw[dp_a.unit_number] is None, "display panel: an unwired panel is not watched")


def dp_rows(msgs):
    return [r for m in of_type(msgs, "aiu") for r in (m.get("dpm") or [])]


def dp_until(unit, limit):
    for n in range(1, limit + 1):
        tick(1)
        for r in dp_rows(take()):
            if r[0] == unit:
                return n, r
    return None, None


tick(300)
check([r for r in dp_rows(take()) if r[0] == dp_b.unit_number] == [], "display panel: an unchanged message is not sent again")
# The condition changes with no event: the watch sends the new message, then none when nothing holds.
dp_records(dp_b, [("low", ("item", "iron-plate"), False), ("mid", ("virtual", "signal-B"), True)])
dp_n, dp_row = dp_until(dp_b.unit_number, 400)
check(dp_row == [dp_b.unit_number, "virtual", "signal-B", "mid", 0],
      f"display panel: a condition change reaches the client through the watch ({dp_n} ticks): {dp_row}")
dp_records(dp_b, [("low", ("item", "iron-plate"), False)])
dp_n2, dp_row2 = dp_until(dp_b.unit_number, 400)
check(dp_row2 == [dp_b.unit_number, ""], f"display panel: none holding sends [unit, \"\"] ({dp_n2} ticks): {dp_row2}")
# An unwired panel changed in Factorio's own window: sent when the window closes.
dp_a.display_panel_text = "Copper"
dp_a.display_panel_icon = dp_sig("item", "copper-plate")
dp_a.display_panel_always_show = False
F["raise"]("on_gui_closed", lua.table_from({"entity": dp_a, "player_index": 1}))
dp_n3, dp_row3 = dp_until(dp_a.unit_number, 3)
check(dp_row3 == [dp_a.unit_number, "item", "copper-plate", "Copper", 0],
      f"display panel: a change in Factorio's window is sent on close: {dp_row3}")
# Through Zenith's own panel screen: the open screen's check sends it.
send({"t": "open", "u": dp_c.unit_number, "p": dp_eid["display-panel"], "x": fixed(dp_c.position.x), "y": fixed(dp_c.position.y)})
tick(2)
take()
send({"t": "set_panel", "u": dp_c.unit_number, "text": "Hello", "icon": {"type": "virtual", "name": "signal-A"}, "show": 1})
dp_n4, dp_row4 = dp_until(dp_c.unit_number, 70)
check(dp_row4 == [dp_c.unit_number, "virtual", "signal-A", "Hello", 1],
      f"display panel: set_panel from the screen reaches the client ({dp_n4} ticks): {dp_row4}")
send({"t": "close"})
tick(2)
take()
print(f"  display panel: watch {dp_n} / {dp_n2} ticks, window close {dp_n3}, screen {dp_n4}")
for dp_e in (dp_a, dp_b, dp_c):
    dp_e.destroy()
tick(2)
take()
