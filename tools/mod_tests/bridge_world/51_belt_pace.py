# --- pace (/f3d-bs, on by default): the steady queue spread evenly over the update's ticks ---------------------------
# The queue's limit a tick (steady_units) came from the whole update's work, so the queue ran in the first ticks after
# the due one and the rest did nothing (laptop UPS round: belt_items 9-17 ms on the round's first tick, under 0.4 ms the
# three after it at -62,-26). With pace a tick takes what is left of the last update's queue work (x1.25) over the
# ticks left before the due one. Checks: the default; the queue's units by tick (the largest tick's share falls, every
# tick of the update works); the same `bs` messages sent with it on and off (a world that stands still); off keeps
# nothing in storage.


def _pace_opt(cmd):
    return lua.eval('function(c) return package.loaded["scripts.belt_sim"].option_command(c) end')(cmd)


check(lua.eval('package.loaded["scripts.belt_sim_options"]').OPTIONS.pace is True, "pace defaults to on")
check("pace on" in str(_pace_opt("")[1]), "/f3d-bs lists pace (on)")


def _pace_norm(m):
    m = dict(m)
    sl = m.get("sl")
    if isinstance(sl, list):
        out, i = [], 0
        while i + 2 < len(sl):
            n = int(sl[i + 2])
            out.append([sl[i], sl[i + 1], n] + [[sl[i + 3 + j * 4], sl[i + 5 + j * 4], sl[i + 6 + j * 4]] for j in range(n)])
            i += 3 + n * 4
        m["sl"] = out
    pc = m.get("pc")
    if isinstance(pc, list):
        # (A drift check's own tick, the second of its five: the tick it was made, which pace moves within the update.)
        m["pc"] = [0 if i % 5 == 1 else v for i, v in enumerate(pc)]
    pf = m.get("pf")
    if isinstance(pf, list):
        m["pf"] = [0 if i % 5 == 1 else v for i, v in enumerate(pf)]
    return json.dumps(m, sort_keys=True, default=str)


def _run_pace(on):
    fresh_world()
    bs_mod = lua.eval('package.loaded["scripts.belt_sim"]')
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
    _pace_opt("pace " + ("on" if on else "off"))
    _pace_opt("quiet_pc off")
    bs_mod.pc_every = 1  # every lane's drift check every update: a queue big enough to spread
    # (The steady limit well over an even share of the queue, as on the bus where it comes from the whole update's
    # work: here from the floor.)
    bs_mod.units_per_tick = 1000
    uid = 51000
    for row in range(6):
        belts = []
        for x in range(-30, 10):
            b = spawn("transport-belt", x + 0.5, row * 3 + 0.5, direction=4, force="player")
            for pos in (0.125, 0.625):
                uid += 1
                F.put_on_belt(b, 1, "iron-plate", pos, uid)
            belts.append(b)
        for i in range(len(belts) - 1):
            F.link_belts(belts[i], belts[i + 1])
    for x in range(-28, 8, 4):
        spawn("splitter", x + 0.5, 20.0, force="player", direction=4)
    send({"t": "hello", "v": 1, "sid": "pace", "w": 1, "z": 1, "bl": 1, "bs": 1})
    send({"t": "focus", "x": fixed(-10.5), "y": fixed(8.5), "r": 128})
    send({"t": "bfar", "r": 0, "n": 96, "m": 0})
    tick(240)  # loaded, a few updates made (b.qlast)
    take()
    log, per_tick = [], []
    for _ in range(120):
        q0 = int(bs_mod.counts.q_units or 0)
        tick(1)
        per_tick.append((int(g.game.tick), int(bs_mod.counts.q_units or 0) - q0, g.storage.f3d.bs.round is None))
        log.extend(_pace_norm(m) for m in of_type(take(), "bs"))
    qlast = g.storage.f3d.bs.qlast
    bs_mod.pc_every = 32
    bs_mod.units_per_tick = 600
    _pace_opt("pace on")
    _pace_opt("quiet_pc on")
    # By update (a due tick ends one: its round goes): the largest tick's share and the ticks that worked.
    shares, worked, total = [], [], 0
    cur = []
    for _t, u, ended in per_tick:
        cur.append(u)
        if ended:
            s = sum(cur)
            if s > 0 and len(cur) >= 4:
                shares.append(max(cur) / s)
                worked.append(sum(1 for v in cur if v > 0))
                total += s
            cur = []
    return {"log": log, "shares": shares, "worked": worked, "total": total, "qlast": qlast,
            "ticks": [u for _t, u, _e in per_tick[:24]]}


pace_off = _run_pace(False)
pace_on = _run_pace(True)
check(pace_off["shares"] and pace_on["shares"], f"pace: updates measured (off {len(pace_off['shares'])}, on {len(pace_on['shares'])})")
check(pace_off["total"] > 0 and abs(pace_on["total"] - pace_off["total"]) <= 0.02 * pace_off["total"],
      f"pace: the same queue work an update on and off ({pace_on['total']} vs {pace_off['total']})")
off_max, on_max = max(pace_off["shares"]), max(pace_on["shares"])
check(off_max >= 0.45, f"pace off: the queue bunched on few ticks (largest tick's share {off_max:.2f}; ticks {pace_off['ticks']})")
check(on_max <= 0.35 and on_max < off_max - 0.15,
      f"pace on: spread over the update (largest tick's share {on_max:.2f} vs off {off_max:.2f}; ticks {pace_on['ticks']})")
check(min(pace_on["worked"]) >= 4, f"pace on: at least 4 ticks of each update work the queue ({pace_on['worked']})")
check(pace_on["log"] == pace_off["log"] and len(pace_on["log"]) > 0,
      f"pace: the same bs messages sent on and off (but each drift check's own tick) ({len(pace_on['log'])} vs {len(pace_off['log'])})")
check(pace_off["qlast"] is None and pace_on["qlast"] is not None, "pace: b.qlast kept only with it on")
print(f"  pace: largest tick's share off {off_max:.2f} on {on_max:.2f}; ticks off {pace_off['ticks']} on {pace_on['ticks']}")
