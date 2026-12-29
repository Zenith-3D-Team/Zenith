# A hold without a packed row must also end when a splitter moves out of range.
def test_splitter_hold_leave(count=2, warmup=150):
    fresh_world()
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "let_repeat 0"}))
    # (let_repeat, the row said again: 87_told_again.py; here the rows themselves)
    belts = g.package.loaded["scripts.belt_sim"]
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
    hello = {"t": "hello", "v": 1, "sid": "sh-leave", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1}
    send(hello)
    x, y = 4000.5, 4000.5
    send({"t": "focus", "x": fixed(x), "y": fixed(y), "r": 48})
    sp = spawn("splitter", x + 24, y, force="player", direction=4, lines=8)
    unit = int(sp.unit_number)
    F["raise"]("script_raised_built", lua.table_from({"entity": sp}))
    for i, kind in [(1, "iron-plate"), (5, "copper-plate"), (7, "iron-plate")]:
        for k in range(count):
            F.put_on_belt(sp, i, kind, 0.125 + 0.25 * k, 10000 + 100 * i + k)

    changed = {}

    def observe(n):
        holds, rows = [], []
        for k in range(n):
            if k % 120 == 119:
                send(hello)
            tick(1)
            for msg in of_type(take(), "bs"):
                for key, (when, items) in bs_of([msg])["sl"].items():
                    changed[key - unit * 8] = (when, [item[0] for item in items])
                h = msg.get("sh", [])
                holds.extend(h[j + 1] for j in range(0, len(h), 2) if h[j] == unit * 8 + 1)
                s = msg.get("sx", [])
                rows.extend(s[j:j + 7] for j in range(0, len(s), 7) if s[j] == unit and s[j + 1] == 0)
        return holds, rows

    holds, rows = observe(warmup)
    check(bool(holds) and not any(r[3] == -1 for r in rows), "expected a near hold without a packed row")
    belts.option_command("splitter_near 16")
    try:
        # A downstream pickup moves one slot. Counts, positions and stack sizes
        # stay the same. Only the IDs on input and output change.
        F.move_on_belt(sp, 7, 10700, None)
        F.move_on_belt(sp, 1, 10100, None)
        if count == 2:
            F.move_on_belt(sp, 7, 10701, .125)
            F.move_on_belt(sp, 1, 10101, .125)
        at = .375 if count == 2 else .125
        F.put_on_belt(sp, 7, "iron-plate", at, 10100)
        F.put_on_belt(sp, 1, "iron-plate", at, 10102)
        changed.clear()
        t0 = int(g.game.tick)
        holds, rows = observe(180)
        expected = {1: [10101, 10102], 7: [10701, 10100]} if count == 2 else {1: [10102], 7: [10100]}
        check(rows and changed == {i: (rows[0][2], ids) for i, ids in expected.items()},
              f"expected pickup IDs with the release after {t0}, got {changed}")
        check(not holds and len(rows) == 1 and rows[0][3] == -1 and rows[0][5:] == [0, 0]
              and t0 < rows[0][2] <= t0 + 6 and rows[0][2] == rows[0][4],
              f"expected one timely release without backdating, got {holds}, {rows}")
    finally:
        belts.option_command("splitter_near default")


test_splitter_hold_leave()

# Handoff six ticks after the last near-tier ID check, before its 12-tick cooldown.
test_splitter_hold_leave(1, 157)
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "let_repeat default"}))
