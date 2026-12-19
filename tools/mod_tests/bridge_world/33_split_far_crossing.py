# A distant splitter receives no crossing hints. One full-slot advance after a
# downstream pickup can preserve every count, stack size and item position.
def test_splitter_crossing(other_kind, count=2, distance=70, split_learn=False):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "split_learn " + ("on" if split_learn else "off")}))
    hello = {"t": "hello", "v": 1, "sid": "far-crossing", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1}
    send(hello)
    x, y = 4000.5, 4000.5
    send({"t": "focus", "x": fixed(x), "y": fixed(y), "r": 96})
    sp = spawn("splitter", x + distance, y, force="player", direction=4, lines=8)
    unit = int(sp.unit_number)
    F["raise"]("script_raised_built", lua.table_from({"entity": sp}))
    incoming = "copper-plate" if count == 1 else "iron-plate"
    for i, kind in [(1, incoming), (5, other_kind), (7, "iron-plate")]:
        for k in range(count):
            F.put_on_belt(sp, i, kind, (.25 if i == 1 else .125) + .25 * k, 10000 + 100 * i + k)

    def observe(ticks):
        send(hello)
        tick(ticks)
        # Only lane snapshots and crossing records are relevant to this check.
        return bs_of([{k: m[k] for k in ("t", "k", "fx", "fy", "fr", "sl", "sh", "sx") if k in m}
                      for m in of_type(take(), "bs")])

    for _ in range(7):
        observe(120)
    settled = observe(60)
    key = unit * 8
    check(g.storage.f3d.bs.lanes[key + 1][10] == 10100 and not settled["sl"],
          "a standing splitter has its old front and sends no repeated full lanes")
    F.move_on_belt(sp, 7, 10700, None)
    F.move_on_belt(sp, 1, 10100, None)
    if count == 2:
        F.move_on_belt(sp, 7, 10701, .125)
        F.move_on_belt(sp, 1, 10101, .25)
    F.put_on_belt(sp, 7, incoming, .125 + .25 * (count - 1), 10100)
    F.put_on_belt(sp, 1, incoming, .25 * count, 10100 + count)
    # Allow a quiet interval plus a far-tier turn and packet flush (or checkpoint interval when split_learn=True).
    update = observe(400 if split_learn else 78)
    moved = {k - key: [it[0] for it in row] for k, (_, row) in update["sl"].items()}
    expected = {1: [10101, 10102], 7: [10701, 10100]} if count == 2 else {1: [10101], 7: [10100]}
    check(moved == expected, f"splitter crossing at {distance} tiles ({count}, {other_kind}, learn={split_learn}), got {moved}")
    if count == 1 and moved == expected:
        output_item = update["sl"][key + 7][1][0]
        check(output_item[1] == update["sl"][key + 1][1][0][1] and output_item[2] == 32,
              "the output now carries copper at the old iron plate's position")
    if distance == 70:
        check(not update["sx"] and not update["sh"], "far splitters send no hints or holds")
    elif not split_learn:
        sx = [v for row in update["sx"] for v in row]
        check(sx[:2] == [unit, 0] and sx[3:] == [10500, 10100, 10101, 0],
              f"near crossing sends the changed output and fresh input front, got {sx}")
    check(not observe(78)["sl"], "a stationary splitter does not resend the corrected lanes")


test_splitter_crossing("iron-plate")
test_splitter_crossing("copper-plate")
# A single copper plate replaces an iron plate at the same position.
test_splitter_crossing("iron-plate", count=1)
test_splitter_crossing("iron-plate", count=1, distance=20)
# Verify split_learn ST_BLOCKED backoff wakes via lightweight checkpoint and detects same-pos swap.
test_splitter_crossing("copper-plate", count=2, distance=70, split_learn=True)
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "split_learn default"}))
