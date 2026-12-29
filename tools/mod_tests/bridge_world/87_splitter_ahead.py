# Bridge test slice 87_splitter_ahead.py
# splitter_ahead (belt_sim_ahead.lua): of the splitters outside the client's view only those that a lane inside it runs into are
# told of (packed rows), at most as many as said, the nearest first; 0 (as before): none. Checked: which ones (straight, round a
# curve, through an underground; not past another splitter, not over a side-load, not one whose lane begins outside), at every rate
# level, that nothing is searched while nothing changes, a belt of the lane mined, built again and turned, the view moving, two players
# with different views, one leaving and joining, a save loaded and a second peer's storage the same.

SA_X, SA_Y = 9000.5, 9000.5
SA_HELLO = {"t": "hello", "v": 1, "w": 1, "z": 1, "bl": 1, "bs": 1, "sxp": 1}
SA_QUIET = ("sxp_stand_sleep off", "split_learn off", "pflow off", "split_quiet_packed off", "det_split off", "sx_beat 60")
sa_uid = 70000


def sa_opt(text):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": text}))


def sa_built(e, event="script_raised_built"):
    F["raise"](event, lua.table_from({"entity": e, "player_index": 1}))
    return e


def sa_belts(spots, name="transport-belt"):
    """Belts at (dx, dy, direction), each leading into the next."""
    out = []
    for dx, dy, d in spots:
        e = spawn(name, SA_X + dx, SA_Y + dy, force="player", direction=d)
        if out:
            F.link_belts(out[-1], e)
            if out[-1].direction != d:
                e.belt_shape = "left"
        out.append(e)
    return out


def sa_splitter(dx, dy, feed=None):
    """A splitter whose lanes are full and stand (it gets packed rows when told of)."""
    global sa_uid
    e = spawn("splitter", SA_X + dx, SA_Y + dy, force="player", direction=4, lines=8)
    for line, first in ((1, 0.25), (3, 0.25), (5, 0.125), (7, 0.125)):
        for k in range(2):
            sa_uid += 1
            F.put_on_belt(e, line, "iron-plate", first + 0.25 * k, sa_uid)
    if feed is not None:
        F.link_belts(feed, e)
    return e


def sa_world(*options):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    for text in SA_QUIET + options:
        sa_opt(text)


def sa_scene():
    """Name -> splitter. The view: 24 tiles round (SA_X, SA_Y)."""
    s, b = {}, {}
    b["straight"] = sa_belts([(dx, 0, 4) for dx in range(10, 33)])
    s["straight"] = sa_splitter(33, 0, b["straight"][-1])
    b["curve"] = sa_belts([(dx, 4, 4) for dx in range(18, 29)] + [(29, 4, 8)] + [(29, 5, 4), (30, 5, 4)])
    s["curve"] = sa_splitter(31, 5, b["curve"][-1])
    b["under"] = sa_belts([(dx, 8, 4) for dx in range(18, 26)])
    ug = [spawn("underground-belt", SA_X + dx, SA_Y + 8, force="player", direction=4, type=t) for dx, t in ((26, "input"), (30, "output"))]
    F.pair_undergrounds(*ug)
    F.link_belts(b["under"][-1], ug[0])
    s["under"] = sa_splitter(31, 8, ug[1])
    b["outside"] = sa_belts([(dx, 12, 4) for dx in range(26, 33)])
    s["outside"] = sa_splitter(33, 12, b["outside"][-1])
    b["behind"] = sa_belts([(34, 0, 4), (35, 0, 4)])
    F.link_belts(s["straight"], b["behind"][0])
    s["behind"] = sa_splitter(36, 0, b["behind"][-1])  # (its lane begins at a splitter outside the view)
    b["side"] = sa_belts([(dx, 16, 4) for dx in range(27, 33)])
    side = sa_belts([(28, dy, 0) for dy in (20, 19, 18, 17)] )
    inside = sa_belts([(dx, 20, 4) for dx in range(18, 28)])
    F.link_belts(inside[-1], side[0])
    side[0].belt_shape = "left"
    F.link_belts(side[-1], b["side"][1])  # (onto a belt with one behind it: a side-load)
    s["side"] = sa_splitter(33, 16, b["side"][-1])
    s["inside"] = sa_splitter(6, 20)
    for e in F.surface.find_entities_filtered(lua.table_from({"type": lua.table_from(["transport-belt", "underground-belt", "splitter"])})).values():
        sa_built(e)
    return s, b


def sa_join(port=CLIENT_PORT, x=0, y=0, vr=24):
    send({**SA_HELLO, "sid": "sa%d" % port, "w": 0}, port=port)
    tick(1)
    sa_look(port, x, y, vr)


def sa_look(port=CLIENT_PORT, x=0, y=0, vr=24):
    send({"t": "focus", "x": fixed(SA_X + x), "y": fixed(SA_Y + y), "r": 64, "vr": vr}, port=port)


def sa_rows(n, ports=(CLIENT_PORT,), ticks=None):
    """n ticks: {port: {splitter: its packed rows' fronts, in order}}"""
    out = {p: {} for p in ports}
    for _ in range(n):
        if int(g.game.tick) % 120 == 0:
            for p in ports:
                send({**SA_HELLO, "sid": "sa%d" % p}, port=p)
        (ticks or tick)()
        for port, msgs in take_by_port().items():
            for m in of_type(msgs, "bs"):
                sx = m.get("sx", [])
                for i in range(0, len(sx), 7):
                    if sx[i + 3] == -1:
                        out.setdefault(port, {}).setdefault(sx[i], []).append((sx[i + 5], sx[i + 6]))
    return out


def sa_told(rows, s):
    """The names of the splitters a front was told of."""
    return {k for k, e in s.items() if any(f != (0, 0) for f in rows.get(int(e.unit_number), []))}


def sa_count(name):
    return int(g.package.loaded["scripts.belt_sim"].counts[name] or 0)


SA_WANT = {"straight", "curve", "under"}
check(int(g.package.loaded["scripts.belt_sim_options"].OPTIONS["splitter_ahead"]) == 0, "splitter_ahead: off (0) by default")

# 1. Which ones, at every rate level; off: none; as many as said, the nearest first; nothing searched while nothing changes.
sa_world()
sa_s, sa_b = sa_scene()
sa_join()
sa_rows(200)
got = sa_told(sa_rows(150)[CLIENT_PORT], sa_s)
check(got == {"inside"}, f"splitter_ahead 0: as before, only the splitter in view ({sorted(got)})")
check(g.storage.f3d.bs.sa is None, "splitter_ahead 0: nothing kept")
sa_opt("splitter_ahead 12")
sa_rows(60)
got = sa_told(sa_rows(150)[CLIENT_PORT], sa_s)
check(got == SA_WANT | {"inside"}, f"splitter_ahead: the splitters a lane in view runs into, no other ({sorted(got)})")
for level in (1, 2, 3):
    send({"t": "rate", "l": level})
    sa_rows(60)
    n0 = sa_count("sp_ahead_passes")
    got = sa_told(sa_rows(200)[CLIENT_PORT], sa_s)
    check(got >= SA_WANT and not got & {"outside", "behind", "side"}, f"splitter_ahead: the same at rate level {level} ({sorted(got)})")
send({"t": "rate", "l": 0})
sa_rows(60)
n0 = sa_count("sp_ahead_passes")
sa_rows(240)
check(sa_count("sp_ahead_passes") == n0, "splitter_ahead: nothing searched while no belt and no view changes")
sa_opt("splitter_ahead 1")
sa_rows(60)
got = sa_told(sa_rows(150)[CLIENT_PORT], sa_s)
check(got - {"inside"} == {"curve"}, f"splitter_ahead 1: the nearest alone ({sorted(got)})")
sa_opt("splitter_ahead 12")
sa_rows(60)

# 2. A belt of the lane outside the view mined: its splitter lets its fronts go; built again: told of again; turned away: gone again.
sa_u = int(sa_s["straight"].unit_number)
sa_m = sa_b["straight"][18]
sa_before, sa_after = sa_b["straight"][17], sa_b["straight"][19]
F.belt_links[sa_before].outputs, F.belt_links[sa_after].inputs = lua.table(), lua.table()
sa_built(sa_m, "script_raised_destroy")
sa_m.destroy()
got = sa_rows(60)[CLIENT_PORT].get(sa_u, [None])
check(got[-1] == (0, 0), f"splitter_ahead: the lane cut: its fronts are let go ({got})")
sa_n = spawn("transport-belt", SA_X + 28, SA_Y, force="player", direction=4)
F.link_belts(sa_before, sa_n)
F.link_belts(sa_n, sa_after)
sa_built(sa_n)
sa_rows(60)
got = sa_told(sa_rows(150)[CLIENT_PORT], sa_s)
check("straight" in got, f"splitter_ahead: the lane whole again: told of again ({sorted(got)})")
F.belt_links[sa_n].inputs, F.belt_links[sa_n].outputs = lua.table(), lua.table()
F.belt_links[sa_before].outputs, F.belt_links[sa_after].inputs = lua.table(), lua.table()
sa_n.direction = 0
sa_built(sa_n, "on_player_rotated_entity")
got = sa_rows(60)[CLIENT_PORT].get(sa_u, [None])
check(got[-1] == (0, 0), f"splitter_ahead: a belt of the lane turned away: let go ({got})")

# 3. The view moves: a splitter whose lane leaves it is let go, one that comes into view itself stays told of. Then the switch off.
sa_v = int(sa_s["under"].unit_number)
sa_look(x=-20)
got = sa_rows(90)[CLIENT_PORT]
check(got.get(sa_v, [None])[-1] == (0, 0), f"splitter_ahead: its lane out of view: let go ({got.get(sa_v)})")
sa_look(x=12)
sa_rows(90)
got = sa_told(sa_rows(150)[CLIENT_PORT], sa_s)
check({"under", "curve", "outside"} <= got, f"splitter_ahead: in view: told of as any ({sorted(got)})")
sa_look()
sa_rows(150)
sa_opt("splitter_ahead 0")
got = sa_rows(60)[CLIENT_PORT]
check(got.get(sa_v, [None])[-1] == (0, 0) and g.storage.f3d.bs.sa is None, f"splitter_ahead 0 again: let go, nothing kept ({got.get(sa_v)})")

# 4. Two players: each is told of what its own view's lanes run into; one leaves and joins again.
sa_world("splitter_ahead 12")
F.multiplayer = True
sa_s, sa_b = sa_scene()
sa_p2 = CLIENT_PORT + 44
sa_both = (CLIENT_PORT, sa_p2)
sa_join()
sa_join(sa_p2, x=2, vr=26)  # (a view that holds the start of the lane that lies outside the first's)
sa_rows(250, sa_both)
got = {p: sa_told(r, sa_s) - {"inside"} for p, r in sa_rows(200, sa_both).items()}
check(got == {CLIENT_PORT: SA_WANT, sa_p2: SA_WANT | {"outside", "side"}}, f"splitter_ahead: two players, each by its own view ({got})")
send({"t": "bye"}, port=sa_p2)
sa_rows(40)
got = {p: sa_told(r, sa_s) - {"inside"} for p, r in sa_rows(150).items()}
check(got.get(CLIENT_PORT) == SA_WANT and not got.get(sa_p2), f"splitter_ahead: the other left: the first's as before ({got})")
sa_join(sa_p2, x=2, vr=26)
sa_rows(250, sa_both)
got = sa_told(sa_rows(200, sa_both)[sa_p2], sa_s) - {"inside"}
check(got == SA_WANT | {"outside", "side"}, f"splitter_ahead: joined again: told again ({sorted(got)})")
F.multiplayer = False

# 5. A save loaded: a second peer from a copy of the storage, its tables gone through the other way round, keeps the same.
sa_world("splitter_ahead 2")
sa_next, sa_pairs, sa_handlers = g.next, g.pairs, F.handlers
sa_src = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(sa_src.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
sa_a = g.F_load_peer(str(MOD / "control.lua"))
F.handlers = sa_a.handlers
sa_a.on_load()
sa_s, sa_b = sa_scene()
sa_join()
sa_rows(200)
sa_two = g.F_load_peer(str(MOD / "control.lua"))
sa_a.storage = g.storage
sa_two.storage = g.F_deep_copy(g.storage)
sa_two.on_load()
sa_first = len(list(sa_two.storage.f3d.bs.sa.list.values()))
lua.execute("""
F_asc = pairs
function F_desc(t)
  local ks = {}
  for k in F_asc(t) do ks[#ks + 1] = k end
  local i = #ks + 1
  return function() i = i - 1 if ks[i] ~= nil then return ks[i], t[ks[i]] end end
end
""")
sa_x, sa_apart, sa_got = [0.0], None, {"a": {}, "b": {}}
for sa_k in range(300):
    if sa_k % 40 == 20:
        # (walking: each peer hears it)
        sa_x[0] += 1.5
        g.F_two_packet(sa_a, sa_two, json.dumps({"t": "focus", "x": fixed(SA_X + sa_x[0]), "y": fixed(SA_Y), "r": 64, "vr": 24}), CLIENT_PORT)
    g.game.tick = g.game.tick + 1
    for sa_name, sa_p in (("a", sa_a), ("b", sa_two)):
        g.storage = sa_p.storage
        g.pairs = g.F_desc if sa_name == "b" else g.F_asc
        sa_p.handlers[g.defines.events.on_tick](lua.table_from({"name": g.defines.events.on_tick, "tick": g.game.tick}))
        g.pairs = g.F_asc
        sa_p.storage = g.storage
    F.take_sent()
    if sa_apart is None and g.F_flatten(sa_a.storage.f3d.bs.sa) != g.F_flatten(sa_two.storage.f3d.bs.sa):
        sa_apart = sa_k
check(sa_apart is None and sa_first == 2 and len(list(sa_two.storage.f3d.bs.sa.list.values())) == 1,
      f"splitter_ahead: a save loaded, two peers keep the same choice (apart at {sa_apart})")
g.storage, F.handlers, g.next, g.pairs = sa_a.storage, sa_handlers, sa_next, sa_pairs
