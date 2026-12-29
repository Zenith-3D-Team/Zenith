# Bridge test slice 97_combinator_two_clients.py
# Two clients watch one combinator: whichever sets its operation (set_cb), both get its record with the new symbol.

fresh_world()


def tc_alive():
    send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
    send({"t": "hello", "v": 1, "sid": "b", "w": 1, "z": 1}, port=PORT_B)


tc_alive()
tick(4)
tc_me = g.storage.f3d.puppet
tc_x, tc_y = math.floor(tc_me.position.x), math.floor(tc_me.position.y)
g.storage.f3d_extra[PORT_B].puppet.teleport(lua.table_from({"x": tc_x + 0.5, "y": tc_y + 1.5}))
tc_chunks = [[tc_x // 32 + dx, tc_y // 32 + dy] for dx in (-1, 0, 1) for dy in (-1, 0, 1)]
for tc_cx, tc_cy in tc_chunks:
    F.charted[f"{tc_cx},{tc_cy}"] = True
for tc_port in (CLIENT_PORT, PORT_B):
    send({"t": "sub", "c": tc_chunks}, port=tc_port)
tick(90)
tc_alive()
tc_comb = spawn("arithmetic-combinator", tc_x + 3.5, tc_y + 3.0, force="player")
tick(2)
take_by_port()


def tc_set(port, operation):
    """The `op` of the records each client is sent when the one on `port` sets it."""
    send(open_cmd(tc_comb), port=port)
    tick(2)
    take_by_port()
    send({"t": "set_cb", "u": tc_comb.unit_number, "cb": {
        "first_signal": {"type": "item", "name": "iron-plate"}, "second_constant": 2, "operation": operation,
        "output_signal": {"type": "item", "name": "iron-plate"}}}, port=port)
    tick(2)
    return tc_ops()


def tc_ops():
    """The `op` of the combinator's records each client was sent."""
    by = take_by_port()
    return {p: [m["e"][5].get("op") for m in of_type(by.get(p, []), "upd") if m["e"][0] == tc_comb.unit_number]
            for p in (CLIENT_PORT, PORT_B)}


got = tc_set(CLIENT_PORT, "+")
check(got == {CLIENT_PORT: [1], PORT_B: [1]}, f"set by the first client, both get the record once: {got}")
got = tc_set(PORT_B, "-")
check(got == {CLIENT_PORT: [2], PORT_B: [2]}, f"set by the second, both too: {got}")
got = tc_set(PORT_B, "-")
check(got == {CLIENT_PORT: [], PORT_B: []}, f"the same operation again: neither: {got}")
# Pasted settings, as by a character no player is connected to: no event says so.
tc_from = spawn("arithmetic-combinator", tc_x + 6.5, tc_y + 3.0, force="player")
tc_from.get_control_behavior().parameters = lua.table_from({"operation": "XOR"})
g.settings["global"]["f3d-act-as-player"]["value"] = False
tick(2)
take_by_port()
tc_at = open_cmd(tc_from)
send({**open_cmd(tc_comb), "t": "paste_settings", "f": [tc_at[k] for k in ("u", "p", "x", "y")]}, port=PORT_B)
tick(2)
got = tc_ops()
check(got == {CLIENT_PORT: [11], PORT_B: [11]}, f"pasted by the second, both get it: {got}")
g.settings["global"]["f3d-act-as-player"]["value"] = True
# A constant combinator's signals, its Alt-mode icon: both are told, once.
tc_const = spawn("constant-combinator", tc_x + 3.5, tc_y - 1.5, force="player")
tick(2)
send(open_cmd(tc_const), port=PORT_B)
tick(2)
take_by_port()
send({"t": "set_cb", "u": tc_const.unit_number, "cb": {"enabled": True, "sections": [
    {"g": "", "on": 1, "m": 1, "s": [["virtual", "signal-A", 1]]}]}}, port=PORT_B)
tick(60)
by = take_by_port()
got = {p: [r[1:] for m in of_type(by.get(p, []), "aiu") for r in m["l"] if r[0] == tc_const.unit_number] for p in (CLIENT_PORT, PORT_B)}
check(got == {CLIENT_PORT: [["virtual", "signal-A"]], PORT_B: [["virtual", "signal-A"]]}, f"a constant combinator's new signals: both are told once: {got}")
tc_const.destroy()
tc_from.destroy()
tc_comb.destroy()
tick(2)
take_by_port()
