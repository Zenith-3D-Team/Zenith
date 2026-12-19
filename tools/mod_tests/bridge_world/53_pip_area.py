# Q28: the focus's optional `pa` [x, y, r] (the locomotive window's camera on a train away from the character):
# movers in that square are sent with the focus's (/f3d-perf pip_movers, on); without `pa`, with a malformed
# one, or with the option off, only the focus square's, as before. `r` is clamped to 8..64.
sess = g.package.loaded["scripts.session"]
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(3)
take()
far_loco = spawn("locomotive", 300.5, 0.5, force="player")


def sent_units(focus):
    send({"t": "focus", "x": 0, "y": 0, "r": 48, **focus})
    tick(40)
    return {rec[0] for m in of_type(take(), "mv") for rec in m["l"]}


u = far_loco.unit_number
check(u not in sent_units({}), "no pa: a locomotive 300 tiles out is not in mv")
check(u in sent_units({"pa": [300 * 256, 0, 40]}), "pa round it: the locomotive is in mv")
pa = g.storage.f3d.focus.pa
check(pa is not None and pa.x == 300 and pa.y == 0 and pa.r == 40, f"pa stored in storage.f3d.focus: {pa and (pa.x, pa.y, pa.r)}")
check(u not in sent_units({"pa": [200 * 256, 0, 40]}), "pa elsewhere: not in mv")
check(u not in sent_units({"pa": "x"}) and g.storage.f3d.focus.pa is None, "malformed pa: no area")
send({"t": "focus", "x": 0, "y": 0, "r": 48, "pa": [0, 0, 500]})
tick(1)
check(g.storage.f3d.focus.pa.r == sess.PIP_MAX, f"pa r clamped to {sess.PIP_MAX}: {g.storage.f3d.focus.pa.r}")
send({"t": "focus", "x": 0, "y": 0, "r": 48, "pa": [0, 0, 2]})
tick(1)
check(g.storage.f3d.focus.pa.r == 8, f"pa r raised to 8: {g.storage.f3d.focus.pa.r}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "pip_movers off"}))
check(u not in sent_units({"pa": [300 * 256, 0, 40]}), "pip_movers off: not in mv")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "pip_movers default"}))
check(u in sent_units({"pa": [300 * 256, 0, 40]}), "pip_movers back on: in mv again")
far_loco.destroy()
send({"t": "focus", "x": 0, "y": 0, "r": 48})
tick(2)
take()
