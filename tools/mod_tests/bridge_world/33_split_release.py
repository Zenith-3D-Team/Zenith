# A stationary one-input packed splitter changes from packed rows to output hints
# after a downstream take. The empty sibling must not backdate the release.
def test_splitter_packed_release(earlier_half=None, advanced=False, warmup=420):
    fresh_world()
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "let_repeat 0"}))
    # (let_repeat, the row said again: 87_told_again.py; here the rows themselves)
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "split_learn off"}))
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "pflow off"}))
    hello = {"t": "hello", "v": 1, "sid": "row-release", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1}
    send(hello)
    x, y = 4000.5, 4000.5
    send({"t": "focus", "x": fixed(x), "y": fixed(y), "r": 48})
    sp = spawn("splitter", x + 24, y, force="player", direction=4, lines=8)
    unit = int(sp.unit_number)
    F["raise"]("script_raised_built", lua.table_from({"entity": sp}))
    for i in ((1, 5, 7) if earlier_half is None else (1, 3, 5, 7)):
        for k in range(2):
            F.put_on_belt(sp, i, "iron-plate", (.25 if i < 5 else .125) + .25 * k, 10000 + 100 * i + k)

    changed = {}

    def observe(n):
        rows = []
        for _ in range(n):
            if int(g.game.tick) % 120 == 0:
                send(hello)
            tick(1)
            for msg in of_type(take(), "bs"):
                for key, (when, items) in bs_of([msg])["sl"].items():
                    changed[key - unit * 8] = (when, [item[0] for item in items])
                sx = msg.get("sx", [])
                rows.extend(sx[j:j + 7] for j in range(0, len(sx), 7) if sx[j] == unit and sx[j + 1] == 0)
        return rows

    observe(warmup)
    held = g.storage.f3d.bs.sxp[unit * 2]
    if earlier_half is not None:
        # Under the read budget, one input can have been verified one update before its sibling.
        # Emulate that history, then move the splitter out of the near tier to release both.
        check(held is not None and held[1] == 10100 and held[2] == 10300 and held[3] == held[4],
              "expected both splitter inputs to be held and freshly sampled")
        held[3 + earlier_half] -= 6
        earlier = int(held[3 + earlier_half])
        later = int(held[4 - earlier_half])
        remaining = [0, 10300] if earlier_half == 0 else [10100, 0]
        bs = g.package.loaded["scripts.belt_sim"]
        bs.option_command("splitter_near 16")
        try:
            moved_at = int(g.game.tick)
            # A one-slot pickup at handoff changes only IDs. A lingering
            # quiet timer must not postpone the two affected lane reads.
            changed.clear()
            F.move_on_belt(sp, 7, 10700, None)
            F.move_on_belt(sp, 7, 10701, .125)
            F.put_on_belt(sp, 7, "iron-plate", .375, 10100)
            F.move_on_belt(sp, 1, 10100, None)
            F.move_on_belt(sp, 1, 10101, .25)
            F.put_on_belt(sp, 1, "iron-plate", .5, 10102)
            rows = observe(60)
            check(rows and changed == {1: (rows[0][2], [10101, 10102]), 7: (rows[0][2], [10701, 10100])},
                  f"expected pickup on the same visit as release after {moved_at}, got {changed!r}")
            check(len(rows) == 2 and moved_at < rows[0][2] <= moved_at + 6 and rows[0][2] == rows[1][2]
                  and rows[0][3:] == [-1, earlier, *remaining] and rows[1][3:] == [-1, later, 0, 0],
                  f"expected both releases on the first far visit after {moved_at}, earlier input {earlier_half}, got {rows!r}")
        finally:
            bs.option_command("splitter_near default")
        return

    check(held is not None and held[1] == 10100 and held[2] == 0 and held[3] > held[4],
          "expected only the first splitter input to be held")
    previous = held[3]
    if advanced:
        F.move_on_belt(sp, 1, 10100, None)
    F.move_on_belt(sp, 5, 10500, None)
    rows = observe(96)
    releases = [row for row in rows if row[3] == -1 and row[5:] == [0, 0]]
    # If the input also moved, first retire the old held item at its own last observation.
    if advanced:
        check(rows[0][3:] == [-1, previous, 10101, 0], f"changed front {rows!r}")
    hinted = [row for row in rows if row[3] >= 0]
    last = hinted[0][2] if hinted else -1
    check(hinted and len(releases) == 1 and releases[0][4] == last,
          f"expected release at the held front's last observation {last}, got {rows!r}")


test_splitter_packed_release()
test_splitter_packed_release(advanced=True)
# Move to the far tier in each phase of the default three-update skip.
for warmup_ticks in (408, 414, 420):
    test_splitter_packed_release(0, warmup=warmup_ticks)
    test_splitter_packed_release(1, warmup=warmup_ticks)
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "split_learn default"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "pflow default"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "let_repeat default"}))
