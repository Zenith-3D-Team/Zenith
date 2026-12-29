# Bridge test slice 87_told_again.py
# Places where the client was told something once, or never, each with its switch on and off (off = before):
#   let_repeat: a splitter side's holds let go (a packed row with no fronts) are said again in the next 2 updates; a client
#     that lost the first row no longer holds the side. Not said again once the side is held anew, nor after a hint.
#   bre_keep_left: lanes the client asked for that a round ending early didn't come to are served by the next rounds.
#   bre_gone: a lane asked for that the bridge no longer has is answered with a `dl`.
#   prune_carry: the actors of chunks left, not yet forgotten when the next scan is taken, are forgotten after it.
#   edge_gap_tick: a full lane leading out that runs exactly one item spacing a tick counts as running.

fresh_world()
tg_opts = g.package.loaded["scripts.belt_sim_options"]
check([tg_opts.OPTIONS[k] for k in ("let_repeat", "bre_keep_left", "bre_gone", "prune_carry", "edge_gap_tick")] == [2, True, True, True, True],
      "told again: on by default")


def tg_set(text):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": text}))


def tg_count(name):
    return int(g.package.loaded["scripts.belt_sim"].counts[name] or 0)


def tg_world(sid, x, y, r=48, vr=None, **more):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": r})
    hello = {"t": "hello", "v": 1, "sid": sid, "w": 1, "z": 1, "bl": 1, "bs": 1, **more}
    focus = {"t": "focus", "x": fixed(x), "y": fixed(y), "r": r}
    if vr:
        focus["vr"] = vr
    send(hello)
    send(focus)
    return hello


def tg_tick(hello, n, seen=None):
    """n ticks; seen(message) for each `bs` message sent."""
    for _ in range(n):
        if int(g.game.tick) % 120 == 0:
            send(hello)
        tick(1)
        for item in F.take_sent().values():
            for msg in protocol.split_datagram(sent_data(item)):
                if msg.get("t") == "bs" and seen:
                    seen(msg)


# --- let_repeat ---
TG_LET = ("sxp_stand_sleep off", "split_learn off", "pflow off", "split_quiet_packed off", "det_split off", "sx_beat 60")


def tg_let(again, lose=1, back=False):
    """A packed splitter leaves the view; the first `lose` updates' rows of it are lost on the way. Returns (what the client
    holds at the end, the rows with no fronts [tick, since] sent)."""
    x, y = 9400.5, 9400.5
    hello = tg_world("tl", x, y, 64, 44, sxp=1)
    for text in TG_LET + (f"let_repeat {again}",):
        tg_set(text)
    e = spawn("splitter", x + 36, y, force="player", direction=4, lines=8)
    unit = int(e.unit_number)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    for line, base, first in ((1, 0, .25), (3, 10, .25), (5, 20, .125), (7, 30, .125)):
        for k in range(2):
            F.put_on_belt(e, line, "iron-plate", first + .25 * k, 71000 + base + k)
    held, lets, lost = {}, [], []

    def seen(msg):
        sx = msg.get("sx", [])
        rows = [sx[i:i + 7] for i in range(0, len(sx), 7) if sx[i] == unit and sx[i + 3] == -1]
        for row in rows:
            if row[5:] == [0, 0]:
                lets.append((row[1], row[2], row[4]))
        if leaving and rows and len(lost) < lose:
            lost.append(rows)
            return
        for row in rows:
            held[row[1]] = row[5:]

    leaving = False
    tg_tick(hello, 240, seen)
    before = dict(held)
    leaving = True
    focus = {"t": "focus", "x": fixed(x), "y": fixed(y), "r": 64, "vr": 24}
    send(focus)
    if back:
        tg_tick(hello, 7, seen)
        send({**focus, "vr": 44})
        tg_tick(hello, 60, seen)
    else:
        tg_tick(hello, 240, seen)
    for text in TG_LET + ("let_repeat",):
        tg_set(text.split()[0] + " default")
    return before, held, lets


before, held, lets = tg_let(0)
check(any(any(f) for f in before.values()) and held == before and lets,
      f"let_repeat 0 (as before): the row lost, the client goes on holding: {before} -> {held} {lets}")
before, held, lets = tg_let(2)
check(held and all(f == [0, 0] for f in held.values()), f"let_repeat: the row lost, the next one lets go: {held} {lets}")
sides = {s for s, _, _ in lets}
check(all(len([1 for s, _, _ in lets if s == side]) == 3 and len({since for s, _, since in lets if s == side}) == 1 for side in sides),
      f"let_repeat: 1 + 2 rows a side, the same since: {lets}")
before, held, lets = tg_let(2, lose=0, back=True)
check(any(any(f) for f in held.values()) and held == before, f"let_repeat: held anew, no late row lets it go: {before} -> {held} {lets}")


# --- bre_keep_left ---
def tg_left(on, n=240, more=0):
    """n lanes asked for at once, the work budget small. Returns (lanes read within 60 ticks, lanes still waiting, the most that
    waited)."""
    x, y = 9600.5, 9600.5
    hello = tg_world("kl", x, y)
    tg_set(f"bre_keep_left {on}")
    keys = []
    for k in range(n):
        e = spawn("transport-belt", x - 20 + 2 * (k % 20), y - 20 + 2 * (k // 20), force="player", direction=4)
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
        for j in range(4):
            F.put_on_belt(e, 1, "iron-plate", 0.25 * j, 72000 + 10 * k + j)
        keys.append(int(e.unit_number) * 8 + 1)
    tg_tick(hello, 120)
    send({"t": "rate", "l": 3})
    send({"t": "budget", "u": 20})
    tg_tick(hello, 24)
    read, most = set(), 0
    v0 = [tg_count(c) for c in ("acc_watch_wanted", "acc_watch_left", "acc_drift_wanted", "acc_drift_left")]

    def seen(msg):
        read.update(k for k in bs_of([msg])["sl"] if k in keys)

    waiting = 0
    for t in range(max(60, more)):
        if t % 30 == 0 and t <= more:
            send({"t": "bre", "l": keys, "lv": [5] * len(keys)})
        tg_tick(hello, 1, seen)
        waiting = len(list(g.storage.f3d.bs.bre.keys()))
        most = max(most, waiting)
    send({"t": "rate", "l": 0})
    send({"t": "budget", "u": 300})
    tg_set("bre_keep_left default")
    return len(read), waiting, most, [tg_count(c) - v for c, v in zip(("acc_watch_wanted", "acc_watch_left", "acc_drift_wanted", "acc_drift_left"), v0)], tg_count("bre_put_back")


def tg_left_all():
    # Asked once: what the round didn't come to was forgotten. Asked again every 30 ticks (as the client does): the same nearest
    # lanes were read again and again, the rest never.
    for more, n in ((0, 1), (240, 9)):
        off, on = tg_left("off", more=more), tg_left("on", more=more)
        check(off[0] < 200 and off[1] == 0 and off[4] == 0, f"bre_keep_left off (as before), asked {n} times: lanes never read: {off}")
        check(on[0] == 240 and on[1] == 0 and on[2] <= 1536 and on[4] > 0, f"bre_keep_left, asked {n} times: all read, none left waiting: {on}")
        check(on[3][3] < on[3][2] / 2, f"bre_keep_left: most of the drift checks still done (wanted, left): {on[3][2:]}, off {off[3][2:]}")


tg_left_all()


# --- bre_gone ---
def tg_step_errors():
    return [str(p)[:200] for p in F.printed.values() if "ERROR in step" in str(p)]


def tg_gone(on, making=False):
    x, y = 9800.5, 9800.5
    hello = tg_world("gn", x, y)
    tg_set(f"bre_gone {on}")
    e = spawn("transport-belt", x, y, force="player", direction=4)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    F.put_on_belt(e, 1, "iron-plate", 0.5, 73000)
    tg_tick(hello, 60)
    dl = []
    ghost = (int(e.unit_number) + 5000) * 8 + 1
    if making:  # the next scan, a chunk a tick and begun anew each tick: it has no idx until it is through
        tg_errors = len(tg_step_errors())
        tg_set("scan_tick_cap 1")
    send({"t": "bre", "l": [ghost, int(e.unit_number) * 8 + 1], "lv": [5, 5]})
    met = 0
    for _ in range(60):
        if making:
            g.storage.f3d.bs.scanning = lua.table_from({"fx": x, "fy": y, "r": 48, "tick": g.game.tick, "chunks": lua.table(), "ci": 1, "by": lua.table(), "top": -1})
        tg_tick(hello, 1, lambda msg: dl.extend(msg.get("dl", [])))
        now = g.storage.f3d.bs.scanning
        met += now is not None and now.idx is None
    tg_set("bre_gone default")
    if making:
        tg_set("scan_tick_cap default")
        g.storage.f3d.bs.scanning = None
        check(met == 60, f"bre_gone: a scan was being made all the while: {met} of 60 ticks")
        check(tg_step_errors()[tg_errors:] == [], f"bre_gone: a lane asked for while a scan is being made is no error: {tg_step_errors()[tg_errors:]}")
        dl.clear()
        send({"t": "bre", "l": [ghost], "lv": [5]})
        tg_tick(hello, 60, lambda msg: dl.extend(msg.get("dl", [])))
    return [k == ghost for k in dl]


check(tg_gone("off") == [], "bre_gone off (as before): a lane the bridge no longer has gets no answer")
got = tg_gone("on")
check(got == [True] * 3, f"bre_gone: it is answered with its dl (and the 2 repeats), the loaded lane not: {got}")
got = tg_gone("on", making=True)
check(got == [True] * 3, f"bre_gone: asked again once the scan is through, it is answered: {got}")


# --- prune_carry ---
def tg_prune(on, stay=False):
    """150 actors of a chunk left behind, the next scan taken on the tick after the first: those still known at the end."""
    x, y = 10000.5, 10000.5
    hello = tg_world("pr", x, y)
    tg_set(f"prune_carry {on}")
    tg_tick(hello, 30)
    lua.globals().tg_stay = stay
    out = lua.eval("""function()
      local bs = package.loaded["scripts.belt_sim"]
      local b = storage.f3d.bs
      local ck = (0 + 32768) * 65536 + 32768
      local a = {}
      for i = 1, 900 do
        a[i] = 990000 + i
        b.actors[a[i]] = { valid = false }
        b.alist[#b.alist + 1] = a[i]
      end
      b.bt = b.bt or {}
      b.bt[ck] = { a = a, tick = 0, seen = 0 }
      return true
    end""")()
    rows = []
    for t in range(40):
        lua.execute("storage.f3d.bs.rescan = true")
        tg_tick(hello, 1)
        rows.append(lua.eval("(function() local n = 0 for u in pairs(storage.f3d.bs.actors) do if u >= 990000 then n = n + 1 end end return n end)()"))
    listed = lua.eval("(function() local n = 0 for _, u in ipairs(storage.f3d.bs.alist) do if u >= 990000 then n = n + 1 end end return n end)()")
    tg_set("prune_carry default")
    return rows[-1], listed, rows


left, listed, rows = tg_prune("off")
check(left > 0 and listed > 0 and rows[-1] == rows[-30], f"prune_carry off (as before): the rest known and checked for good: {left}, listed {listed}, {rows}")
left, listed, rows = tg_prune("on")
check(left == 0 and listed == 0, f"prune_carry: all forgotten, over several scans: {left}, listed {listed}, {rows}")
check(max(a - b for a, b in zip(rows, rows[1:])) <= 64, f"prune_carry: no more than 64 a tick, as before: {rows}")


# --- edge_gap_tick ---
def tg_gap(on, speed=0.25, run=(150, 10), idh="on", ends="default"):
    """A full lane leading out stands, runs one item spacing a tick for run[1] ticks, stands again. Returns the `ef` records
    [start, distance, ticks] from the run on."""
    x, y = 10200.5, 10200.5
    hello = tg_world("gp", x, y, 48, ef=1)
    proto = g.prototypes.entity["transport-belt"]
    was = proto.belt_speed
    proto.belt_speed = speed
    tg_set(f"edge_gap_tick {on}")
    tg_set(f"id_handles {idh}")
    tg_set(f"edge_flow_end {ends}")
    a = spawn("transport-belt", x, y, force="player", direction=4)
    far = spawn("transport-belt", x + 300, y, force="player", direction=4)
    F.link_belts(a, far)
    for ent in (a, far):
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
    for k in range(4):
        F.put_on_belt(a, 1, "iron-plate", 0.25 * k, 74000 + k)
    t0, front, recs = int(g.game.tick), 74000, []
    for t in range(1, 260):
        # (a first run at 100: a lane that long still is sampled only once the watch saw it move, belts of any speed)
        if 100 <= t < 110 or run[0] <= t < run[0] + run[1]:
            F.take_from_belt(a, 1, front)
            for k in range(1, 4):
                F.move_on_belt(a, 1, front + k, 0.25 * (k - 1))
            F.put_on_belt(a, 1, "iron-plate", 0.75, front + 4)
            front += 1
        if int(g.game.tick) % 120 == 0:
            send(hello)
        tick(1)
        for m in of_type(take(), "ef"):
            v = [0, 0, 0, 0]
            for i in range(0, len(m["l"]), 4):
                v = [v[j] + int(m["l"][i + j]) for j in range(4)] if m.get("z") == 1 else [int(n) for n in m["l"][i:i + 4]]
                if v[1] - t0 >= run[0]:
                    recs.append([v[1] - t0, v[2], v[3]])
    n = tg_count("ef_gap_ticks")
    proto.belt_speed = was
    tg_set("edge_gap_tick default")
    tg_set("id_handles default")
    tg_set("edge_flow_end default")
    return recs, n


got = tg_gap("off")
check(got == ([], 0), f"edge_gap_tick off (as before): the run is not seen: {got}")
for idh in ("on", "off"):
    got = tg_gap("on", idh=idh)
    check(got[1] >= 10 and [150, 640, 10] in got[0], f"edge_gap_tick: one run of 10 ticks, 640 long (id_handles {idh}): {got}")
got = tg_gap("on", run=(150, 1))
check(got[0][-1:] == [[150, 64, 1]], f"edge_gap_tick: a single tick's step: {got}")
got = tg_gap("on", speed=8 / 256)
check(got[1] == 0, f"edge_gap_tick: belts of any other speed as before, their ids not read: {got}")
# With edge_flow_end: a full lane that ran longer than a second is handed back, and then one thing is told: the tick it stands.
got = tg_gap("on", run=(150, 80), ends="on")[0]
after = got[[r[1] for r in got].index(-2) + 1:] if any(r[1] == -2 for r in got) else None
check(after == [[222, 512, 8]], f"edge_gap_tick with edge_flow_end: after the hand-back its end alone, at 230: {after} of {got}")
got = tg_gap("off", run=(150, 80), ends="on")
check(got == ([], 0), f"edge_gap_tick off with edge_flow_end: the run is not seen, as before: {got}")


# --- A peer that joins has none of the modules' own state: what is kept to be said again is in storage alone. ---
TG_KEEP = ("let", "bre", "bre_left", "bre_fit", "bre_n", "prune", "sxp")


def tg_peers(join_after):
    """A plays: a packed splitter leaves the view, lanes are asked for over a small budget. B joins `join_after` ticks later.
    Returns (the first difference in the belt state or None, the most kept at once)."""
    x, y = 10400.5, 10400.5
    fresh_world()
    tg_next, tg_pairs, tg_handlers = g.next, g.pairs, F.handlers
    lua.execute(src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    pa = g.F_load_peer(str(MOD / "control.lua"))
    F.handlers = pa.handlers
    pa.on_load()
    hello = {"t": "hello", "v": 1, "sid": "tg-2p", "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1}
    focus = {"t": "focus", "x": fixed(x), "y": fixed(y), "r": 64, "vr": 44}
    send(hello)
    send(focus)
    for text in TG_LET:
        tg_set(text)
    e = spawn("splitter", x + 36, y, force="player", direction=4, lines=8)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    for line, base, first in ((1, 0, .25), (3, 10, .25), (5, 20, .125), (7, 30, .125)):
        for k in range(2):
            F.put_on_belt(e, line, "iron-plate", first + .25 * k, 75000 + base + k)
    keys = []
    for k in range(240):
        b = spawn("transport-belt", x - 20 + 2 * (k % 20), y - 26 + 2 * (k // 20), force="player", direction=4)
        F["raise"]("script_raised_built", lua.table_from({"entity": b}))
        for j in range(4):
            F.put_on_belt(b, 1, "iron-plate", 0.25 * j, 76000 + 10 * k + j)
        keys.append(int(b.unit_number) * 8 + 1)
    tg_tick(hello, 240)
    for m in ({"t": "rate", "l": 3}, {"t": "budget", "u": 20}):
        send(m)
    tg_tick(hello, 24)
    send({**focus, "vr": 24})
    send({"t": "bre", "l": keys, "lv": [5] * len(keys)})
    seen = {"let": 0, "bre_left": 0}

    def look():
        bs = g.storage.f3d.bs
        for name in seen:
            seen[name] = max(seen[name], len(list(bs[name].keys())) if bs[name] is not None else 0)

    for _ in range(join_after):
        tick(1)
        look()
    pb = g.F_load_peer(str(MOD / "control.lua"))
    pa.storage, pb.storage = g.storage, g.F_deep_copy(g.storage)
    pb.on_load()
    diff = None
    for step in range(48):
        g.F_two_tick(pa, pb)
        look()
        for name in TG_KEEP:
            one, two = ({0: p.storage.f3d.bs[name]} for p in (pa, pb))
            one, two = (g.F_flatten(lua.table_from(v)) if v[0] is not None else None for v in (one, two))
            if one != two and diff is None:
                diff = f"{name} at step {step}"
    F.take_sent()
    F.handlers, g.next, g.pairs = tg_handlers, tg_next, tg_pairs
    return diff, seen


src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
most = {"let": 0, "bre_left": 0}
for join_after in range(1, 14):
    diff, seen = tg_peers(join_after)
    most = {k: max(most[k], seen[k]) for k in most}
    check(diff is None, f"a peer joining {join_after} ticks after the splitter left: the same kept on both ({diff})")
check(all(most.values()), f"two peers: there was something kept: {most}")
fresh_world()
