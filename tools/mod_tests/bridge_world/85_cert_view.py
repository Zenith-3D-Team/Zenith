# Bridge test slice 85_cert_view.py
# cert_view (belt_sim_cert.lua view_step): the belts on screen (rings under focus.vr) are checked again once nothing was
# read from them for cert_view ticks, also while the work budget is spent; the other passes take the oldest of the whole
# area first and stop with the budget. Checked: with it every standing belt in view gets a `pc` or a read within
# cert_view ticks (twice that at a low budget) and an update's slack, off (0) some never; belts out of view aren't asked for by it; a few an update.

fresh_world()

cv_bs = g.package.loaded["scripts.belt_sim"]
cv_opts = g.package.loaded["scripts.belt_sim_options"]
cv_budget = g.package.loaded["scripts.budget"]
cv_hello = {"t": "hello", "v": 1, "sid": "cv-a", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1, "cr": 1}
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
cv_seen = {}


def cv_set(text):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": text}))


def cv_tick(n):
    for _ in range(n):
        if int(g.game.tick) % 120 == 0:
            send(cv_hello)
        tick(1)
        for item in F.take_sent().values():
            for msg in protocol.split_datagram(sent_data(item)):
                for problem in protocol.problems(msg):
                    check(False, f"cert_view protocol: {problem}")
                if msg.get("t") != "bs":
                    continue
                pc = msg.get("pc", [])
                for i in range(0, len(pc), 5):
                    cv_seen.setdefault(pc[i] // 8, []).append(pc[i + 1])
                sl, i = msg.get("sl", []), 0
                while i + 3 <= len(sl):
                    cv_seen.setdefault(sl[i] // 8, []).append(sl[i + 1])
                    i += 3 + 4 * sl[i + 2]


cv_x, cv_y = 8000.5, 8000.5
send(cv_hello)
send({"t": "focus", "x": fixed(cv_x), "y": fixed(cv_y), "r": 64, "vr": 20})
cv_near, cv_far = [], []
for dy in range(0, 5):
    for dx in range(-56, 57, 2):
        e = spawn("transport-belt", cv_x + dx, cv_y + 2 * dy, force="player", direction=0, lines=2)
        F.put_on_belt(e, 1, "iron-plate", 0.25, 50000 + 4 * len(cv_near + cv_far))
        F.put_on_belt(e, 1, "iron-plate", 0.75, 50001 + 4 * len(cv_near + cv_far))
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
        (cv_near if abs(dx) < 18 else cv_far).append(int(e.unit_number))
cv_tick(300)


def cv_run(every, ticks=660):
    """The longest time each belt in view went without a reading while the budget is spent; the checks it made."""
    cv_set(f"cert_view {every}")
    cv_seen.clear()
    t0, c0 = int(g.game.tick), int(cv_bs.counts.cert_view or 0)
    send({"t": "budget", "u": 30})
    cv_tick(ticks)
    t1 = int(g.game.tick)
    worst = {}
    for u in cv_near:
        at = [t0] + sorted(t for t in cv_seen.get(u, []) if t0 <= t <= t1) + [t1]
        worst[u] = max(b - a for a, b in zip(at, at[1:]))
    return worst, int(cv_bs.counts.cert_view or 0) - c0


check(int(cv_opts.OPTIONS.cert_view) == 300, f"cert_view: 300 ticks by default: {cv_opts.OPTIONS.cert_view}")
cv_can = cv_budget.can
cv_budget.can = lua.eval("function() return false end")  # (the budget spent by other work on every tick)
cv_off, cv_off_n = cv_run(0)
cv_on, cv_on_n = cv_run(120)
cv_budget.can = cv_can
check(cv_off_n == 0 and max(cv_off.values()) >= 600, f"cert_view 0: as before, a belt in view can go unread: longest {max(cv_off.values())}")
check(max(cv_on.values()) <= 240 + 12, f"cert_view 120: every belt in view is checked in time with the budget spent (twice as long apart then): longest {max(cv_on.values())}")
check(0 < cv_on_n <= len(cv_near) * 7, f"cert_view 120: a few an update, those in view alone: {cv_on_n} checks for {len(cv_near)} belts")

# (cert_whole) A belt full from end to end is sent whole at that check, not by its count: a hole in a full line in the client is
# filled by nothing else. Also at rate level 3 with the budget spent, where the checks by count are half as often. Belts that
# are not full, or out of view, aren't.
cv_full = []
for dx in (-6, 0, 6, 44):
    e = spawn("transport-belt", cv_x + dx, cv_y - 6, force="player", direction=0, lines=2)
    for q in range(4):
        F.put_on_belt(e, 1, "iron-plate", (13 + 64 * q) / 256, 60000 + 10 * len(cv_full) + q)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    cv_full.append(int(e.unit_number))


def cv_whole(on):
    """{belt: ticks at which its four items were sent whole} over 660 ticks at level 3, everything standing for a while before."""
    cv_set(f"cert_whole {on}")
    send({"t": "rate", "l": 3})
    send({"t": "budget", "u": 30})
    cv_tick(400)
    got, t0 = {}, int(g.game.tick)
    for _ in range(660):
        if int(g.game.tick) % 120 == 0:
            send(cv_hello)
        tick(1)
        for item in F.take_sent().values():
            for msg in protocol.split_datagram(sent_data(item)):
                sl, i = msg.get("sl", []) if msg.get("t") == "bs" else [], 0
                while i + 3 <= len(sl):
                    got.setdefault(sl[i] // 8, []).append((sl[i + 1] - t0, sl[i + 2]))
                    i += 3 + 4 * sl[i + 2]
    return got


cv_budget.can = lua.eval("function() return false end")
cv_w, cv_wo = cv_whole("on"), cv_whole("off")
cv_budget.can = cv_can
check(cv_opts.OPTIONS.cert_whole is False, "cert_whole: off by default (no gain with the real client)")
for u in cv_full[:3]:
    at = [0] + [t for t, n in cv_w.get(u, []) if n == 4] + [660]
    check(max(b - a for a, b in zip(at, at[1:])) <= 312, f"cert_whole: a full belt in view is sent whole every 300 ticks at level 3 too: {cv_w.get(u)}")
check(not cv_w.get(cv_full[3]), f"cert_whole: one out of view isn't: {cv_w.get(cv_full[3])}")
check(not any(cv_w.get(u) for u in cv_near), "cert_whole: nor belts that aren't full")
check(not any(cv_wo.get(u) for u in cv_full), f"cert_whole off: as before, by their count alone: {[cv_wo.get(u) for u in cv_full]}")
cv_set("cert_whole default")
check(cv_opts.O.cert_whole is False, "cert_whole default: off again")
send({"t": "rate", "l": 0})
cv_set("cert_view default")
