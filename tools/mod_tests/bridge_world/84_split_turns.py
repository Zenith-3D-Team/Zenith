# Bridge test slice 84_split_turns.py
# sx_turns (belt_sim_watch.lua sxp_turns): when the splitters' front reads want more than their share of an update
# (sx_units, cut further while the work budget is low), the sides take turns: one read last time waits until the
# others were read, keeping its fronts. Checked: with turns every splitter's front is read within a few updates and a
# crossing at the farthest one is told; off (0), as before, the nearest take the share on every update and the farthest
# are never read; the reads an update don't grow; with room for all, nobody waits. The same for the update's queue itself.

fresh_world()

tu_bs = g.package.loaded["scripts.belt_sim"]
tu_opts = g.package.loaded["scripts.belt_sim_options"]
tu_hello = {"t": "hello", "v": 1, "sid": "tu-a", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1}
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})


def tu_set(text):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": text}))


# (let_repeat 0: a row said again would count here as a crossing told.)
for text in ("let_repeat 0", "sxp_stand_sleep off", "sxp_stand_skip off", "split_learn off", "pflow off", "split_quiet_packed off", "det_split off"):
    tu_set(text)
tu_rows = []


def tu_tick(n):
    for _ in range(n):
        if int(g.game.tick) % 120 == 0:
            send(tu_hello)
        tick(1)
        for item in F.take_sent().values():
            for msg in protocol.split_datagram(sent_data(item)):
                for problem in protocol.problems(msg):
                    check(False, f"sx_turns protocol: {problem}")
                if msg.get("t") == "bs":
                    sx = msg.get("sx", [])
                    tu_rows.extend(sx[i:i + 7] for i in range(0, len(sx), 7) if sx[i + 3] == -1)


TU_N = 12
tu_x, tu_y = 6000.5, 6000.5
send(tu_hello)
send({"t": "focus", "x": fixed(tu_x), "y": fixed(tu_y), "r": 48})
tu_sp = []
for k in range(TU_N):
    e = spawn("splitter", tu_x + 3 * k, tu_y, force="player", direction=4, lines=8)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    for line, base in ((1, 0), (3, 10)):
        F.put_on_belt(e, line, "iron-plate", 0.25, 40000 + 100 * k + base)
        F.put_on_belt(e, line, "iron-plate", 0.5, 40000 + 100 * k + base + 1)
    for line, base in ((5, 20), (7, 30)):
        F.put_on_belt(e, line, "iron-plate", 0.125, 40000 + 100 * k + base)
        F.put_on_belt(e, line, "iron-plate", 0.375, 40000 + 100 * k + base + 1)
    tu_sp.append(e)
tu_tick(240)


def tu_cross(k, step):
    """Splitter k's half 0 crosses one item, `step` counting its crossings from 0; the tick and the item that crossed."""
    e, b0 = tu_sp[k], 40000 + 100 * k
    line1 = [b0, b0 + 1] + [b0 + 50 + i for i in range(step + 1)]
    line5 = [b0 + 20, b0 + 21] + line1
    F.move_on_belt(e, 5, line5[step], None)
    F.move_on_belt(e, 5, line5[step + 1], 0.125)
    F.put_on_belt(e, 5, "iron-plate", 0.375, line1[step])
    F.move_on_belt(e, 1, line1[step], None)
    F.move_on_belt(e, 1, line1[step + 1], 0.25)
    F.put_on_belt(e, 1, "iron-plate", 0.5, b0 + 50 + step)
    return int(g.game.tick), line1[step]


def tu_round(turns, units, step):
    """Five times, 24 ticks apart, every splitter crosses one item. Returns the ticks until each splitter's crossings
    were told, a row without the item that left (24: not before the next one), the reads an update, and how many unread fronts were let go."""
    tu_set(f"sx_turns {turns}")
    tu_set(f"sx_units {units}")
    tu_tick(48)  # (settled: the turns count from each side's last read)
    c = tu_bs.counts
    r0, s0 = int(c.sxp_reads or 0), int(c.sxp_stale or 0)
    told = {k: [] for k in range(TU_N)}
    for n in range(5):
        tu_rows.clear()
        want = {k: tu_cross(k, step + n) for k in range(TU_N)}
        tu_tick(24)
        for k, (t0, front) in want.items():
            hit = [r[2] - t0 for r in tu_rows if r[0] == int(tu_sp[k].unit_number) and r[1] == 0 and r[5] != front and r[2] >= t0]
            told[k].append(min(hit) if hit else 24)
    return told, (int(c.sxp_reads or 0) - r0) / 20, int(c.sxp_stale or 0) - s0


def tu_late(told):
    return sum(v >= 24 for vs in told.values() for v in vs)


check(int(tu_opts.OPTIONS.sx_turns) == 6, f"sx_turns: 6 by default: {tu_opts.OPTIONS.sx_turns}")
tu_all, tu_all_reads, tu_all_stale = tu_round(6, 3000, 0)
check(tu_late(tu_all) == 0 and int(tu_bs.counts.sxp_turn_skips or 0) == 0 and tu_all_stale == 0,
      f"sx_turns: with room for every side nobody waits: told after {tu_all}, let go {tu_all_stale}")
# (A side here is two inputs of two items: 22 units; 120 an update is about five sides of the twelve.)
tu_off, tu_off_reads, tu_off_stale = tu_round(0, 120, 5)
check(tu_off_stale > 20, f"sx_turns 0: as before, the sides past the share let their fronts go unread: {tu_off_stale}")
tu_on, tu_on_reads, tu_on_stale = tu_round(6, 120, 10)
check(tu_late(tu_on) * 2 <= tu_late(tu_off) and tu_on_stale == 0,
      f"sx_turns 6: the farthest splitters' crossings are told too, no front let go unread: {tu_on} (off: {tu_off}), "
      f"let go {tu_on_stale} (off: {tu_off_stale})")
check(int(tu_bs.counts.sxp_turn_skips or 0) > 0 and tu_on_reads <= tu_off_reads,
      f"sx_turns 6: no more reads than without: {tu_on_reads} an update against {tu_off_reads}")
# The update's queue cut short (steady_cap: a starved tick): it goes on where it stopped, so the farthest splitters are
# checked too; off, it starts from the nearest every time.
tu_set("pace off")
tu_bs.steady_cap = 12
tu_qoff, _, _ = tu_round(0, 3000, 15)
tu_t0 = int(tu_bs.counts.watch_turns or 0)
tu_qon, _, _ = tu_round(6, 3000, 20)
tu_bs.steady_cap = None
check(tu_t0 == 0 and sum(tu_qoff[TU_N - 1]) == 24 * 5, f"sx_turns 0, a queue cut short: as before, the farthest splitter goes without: {tu_qoff}")
check(int(tu_bs.counts.watch_turns or 0) > 0 and tu_late(tu_qon) * 2 <= tu_late(tu_qoff) and min(tu_qon[TU_N - 1]) < 24,
      f"sx_turns 6, a queue cut short: it goes on where it stopped: {tu_qon} (off: {tu_qoff})")
tu_set("pace default")
for text in ("let_repeat", "sx_turns", "sx_units", "sxp_stand_sleep", "sxp_stand_skip", "split_learn", "pflow", "split_quiet_packed", "det_split"):
    tu_set(text + " default")
