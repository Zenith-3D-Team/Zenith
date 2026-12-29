# Bridge test slice 81_loader_shape_early_pick.py
# 1. belt_sim_read geom_cache key: a loader filling a belt and one draining it have the same name, direction and lines but
#    their lanes on opposite halves; without `loader_type` in the key the second read got the first one's shape, so its lane
#    ended 1.5 tiles off the belt it feeds and the client never joined them.
# 2. /f3d-ih early_pick (default off; turned on here): a hand coming to a belt takes an item the tick before its speeds say it has arrived; looked at only
#    then, the pick was told one tick late as certain (`c` 0) and the client took the wrong item off the belt.

fresh_world()

LSX, LSY = 7600.5, 7600.5
LS_HELLO = {"t": "hello", "v": 1, "sid": "loader-shape-79", "w": 1, "z": 1, "bl": 1, "bs": 1, "ie": 2}
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "geom_cache on"}))

ls_in = spawn("loader", LSX, LSY, force="player", direction=4, type="input")
ls_out = spawn("loader", LSX, LSY + 3, force="player", direction=4, type="output")
for ent in (ls_in, ls_out):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
send(LS_HELLO)
send({"t": "focus", "x": fixed(LSX), "y": fixed(LSY), "r": 48})
send({"t": "bfar", "r": 0, "n": 16, "m": 0})
ls_lm = {}
for _ in range(24):
    tick(1)
    for m in of_type(take(), "bs"):
        arr = m.get("lm", [])
        for i in range(0, len(arr), 12):
            ls_lm[int(arr[i])] = [int(v) for v in arr[i + 1:i + 12]]


def _ls_span(ent):
    """The lane's x at its front and back ends, in 1/256 tile from the loader's middle."""
    r = ls_lm.get(int(ent.unit_number) * 8 + 1)
    line = ent.get_transport_line(1)
    want = [round((line.get_line_item_position(p).x - ent.position.x) * 256) for p in (0, line.line_length)]
    got = sorted({v - fixed(LSX) for v in (r or []) if abs(v - fixed(LSX)) <= 256})
    return want, got


for ent, name in ((ls_in, "input"), (ls_out, "output")):
    want_, got_ = _ls_span(ent)
    check(all(w in got_ for w in want_), f"loader shape: the {name} loader's lane ends where its own line does: want {want_}, sent {got_}")

# --- early_pick
PKX, PKY = LSX + 12, LSY
pk_belt = spawn("transport-belt", PKX - 1, PKY, force="player", direction=4)
pk_ins = spawn("inserter", PKX, PKY, force="player", direction=12)
pk_ins.pickup_position = lua.table_from({"x": PKX - 1, "y": PKY})
pk_ins.drop_position = lua.table_from({"x": PKX + 1.2, "y": PKY})
pk_ins.pickup_target = pk_belt
for ent in (pk_belt, pk_ins):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
pk_u = int(pk_ins.unit_number)


def _pk_records(msgs, kind):
    out = {}
    for m in of_type(msgs, "ie"):
        row = [0] * 9
        for i in range(0, len(m["l"]), 9):
            rec = [int(v) for v in m["l"][i:i + 9]]
            row = [a + b for a, b in zip(row, rec)] if m.get("z") == 1 else rec
            if row[0] == kind and row[1] == pk_u:
                out[row[2]] = list(row)
    return [out[k] for k in sorted(out)]


PK_LEG = 35  # ticks of a half turn at the fake inserter's 0.014 turns a tick, as the mod works it out


def _pk_hand(at_belt, item, on_tick):
    """The hand as it stands from tick `on_tick` on; the messages up to then dropped."""
    tick(on_tick - 1 - int(g.game.tick))
    take()
    F.set_hand(pk_ins, PKX - 1 if at_belt else PKX + 1.2, PKY, item)


def _pk_swings():
    """Swings of the hand, each end reached PK_LEG ticks after the other was told, the pick -1..+8 ticks from then: (the
    tick the hand filled, that offset, the record's tick, its c), None when not told."""
    # (from rest: dropped, back over the belt and waiting there)
    F.set_hand(pk_ins, PKX + 1.2, PKY, None)
    send(LS_HELLO)
    tick(80)
    F.set_hand(pk_ins, PKX - 1, PKY, None)
    tick(80)
    take()
    F.set_hand(pk_ins, PKX - 1, PKY, "iron-plate")
    tick(12)
    told = _pk_records(take(), 1)[-1][2]
    res = []
    for off in list(range(-1, 9)) + [-1, 0]:
        # (a client that says no hello for 10 s is dropped)
        send(LS_HELLO)
        _pk_hand(False, "iron-plate", told + PK_LEG // 2)
        _pk_hand(False, None, told + PK_LEG)
        tick(10)
        dropped = _pk_records(take(), 2)[-1][2]
        _pk_hand(True, None, dropped + PK_LEG // 2)
        _pk_hand(True, "iron-plate", dropped + PK_LEG + off)
        picked = int(g.game.tick) + 1
        tick(12)
        recs = _pk_records(take(), 1)
        res.append((picked, off, recs[-1][2], recs[-1][5]) if recs else (picked, off, None, None))
        told = recs[-1][2] if recs else picked
    return res


F.commands["f3d-ih"](lua.table_from({"name": "f3d-ih", "parameter": "early_pick on"}))
pk_on = _pk_swings()
F.commands["f3d-ih"](lua.table_from({"name": "f3d-ih", "parameter": "early_pick off"}))
pk_off = _pk_swings()
F.commands["f3d-ih"](lua.table_from({"name": "f3d-ih", "parameter": "early_pick default"}))
told_on, told_off = [r for r in pk_on if r[2] is not None], [r for r in pk_off if r[2] is not None]
wrong_on = [r for r in told_on if not r[2] - r[3] <= r[0] <= r[2]]
check(len(told_on) == len(pk_on) and not wrong_on,
      f"early_pick: every pick told, its true tick inside [tick - c, tick]: {len(told_on)} of {len(pk_on)}, wrong {wrong_on[:4]}")
at_on, at_off = [r for r in told_on if r[1] == -1], [r for r in told_off if r[1] == -1]
check(at_on and all(r[2] == r[0] and r[3] == 0 for r in at_on),
      f"early_pick: a pick on the tick before arrival is told on its own tick as certain: {at_on}")
check(at_off and all(r[2] == r[0] + 1 and r[3] == 0 for r in at_off),
      f"early_pick off: as before, the same pick is told one tick late as certain: {at_off}")
on0 = [r for r in told_on if r[1] == 0]
check(on0 and all(r[2] == r[0] and r[3] == 0 for r in on0), f"early_pick: a pick on arrival is told on its own tick: {on0}")
