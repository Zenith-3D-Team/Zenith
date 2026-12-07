# Two clients in one spot (multiplayer: storage.f3d is swapped per client).
# ins_per_client: inserters.lua keeps each client's hands, so both get them; with one set for all, made again whenever
# another client was served, the square's search began again every tick and neither client got a hand
# (docs/multiplayer/mp-share-area.md). spool_clients: belt_sim's waiting `bs` parts are each client's own, so every
# client gets whole updates; one spool for all sent a client's parts to whichever client was served next.
ins_mod = g.package.loaded["scripts.inserters"]
bs_mod = g.package.loaded["scripts.belt_sim"]
PORT_I = CLIENT_PORT + 11


def by_port():
    """Everything sent, by port (reliable numbering is each client's own, so not checked here)."""
    by = {}
    for item in F.take_sent().values():
        for msg in protocol.split_datagram(sent_data(item)):
            for problem in protocol.problems(msg):
                check(False, f"protocol: {problem}")
            by.setdefault(item[1], []).append(msg)
    return by


def perf(param):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


def bs_opt(param):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


was_mp = F.multiplayer
F.multiplayer = True
g.storage.f3d_extra = lua.table()
take()
OX, OY = 3000.5, 3000.5
ins_field = []
for i in range(12):
    e = spawn("inserter", OX + (i % 4) * 2, OY + (i // 4) * 2, force="player", direction=4)
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    F.set_hand(e, OX + (i % 4) * 2 + 0.4, OY + (i // 4) * 2 - 0.4, "iron-plate")
    ins_field.append(e)
units = {e.unit_number for e in ins_field}


def hands_per_port(ticks):
    """{port: units seen in `ih`} and the chunk searches made, over `ticks` ticks, both clients on the field."""
    for port, sid in ((CLIENT_PORT, "s1"), (PORT_I, "ins-b")):
        send({"t": "hello", "v": 1, "sid": sid, "w": 1 if port == CLIENT_PORT else 0}, port=port)
    tick(3)
    for port in (CLIENT_PORT, PORT_I):
        send({"t": "focus", "x": fixed(OX), "y": fixed(OY), "r": 48}, port=port)
    tick(5)
    by_port()
    searches_were = int(ins_mod.counts.searches)
    seen = {CLIENT_PORT: set(), PORT_I: set()}
    for _ in range(ticks):
        tick(1)
        for port, msgs in by_port().items():
            for m in of_type(msgs, "ih"):
                l = m["l"]
                seen.setdefault(port, set()).update(l[i] for i in range(0, len(l), 4))
    send({"t": "bye"}, port=PORT_I)
    tick(2)
    by_port()
    return seen, int(ins_mod.counts.searches) - searches_were


perf("ins_per_client off")
ins_mod.reset_all()
old_seen, old_searches = hands_per_port(90)
perf("ins_per_client default")
ins_mod.reset_all()
new_seen, new_searches = hands_per_port(90)
check(not (old_seen[CLIENT_PORT] & units) and not (old_seen[PORT_I] & units) and old_searches > 60,
      f"ins_per_client off (as before): with two clients neither gets a hand and the square is searched again "
      f"every tick: {len(old_seen[CLIENT_PORT] & units)}, {len(old_seen[PORT_I] & units)} hands, {old_searches} searches")
check(units <= new_seen[CLIENT_PORT] and units <= new_seen[PORT_I],
      f"ins_per_client: both clients in one spot get every hand: {len(new_seen[CLIENT_PORT] & units)}, "
      f"{len(new_seen[PORT_I] & units)} of {len(units)}")
check(new_searches <= 12, f"ins_per_client: the chunks are searched once, not every tick: {new_searches} searches in 90 ticks")

# One client's bye leaves the other's hands.
send({"t": "hello", "v": 1, "sid": "ins-b", "w": 0}, port=PORT_I)
tick(3)
send({"t": "focus", "x": fixed(OX), "y": fixed(OY), "r": 48}, port=PORT_I)
tick(30)
by_port()
send({"t": "bye"}, port=PORT_I)
tick(2)
by_port()
left = set()
for _ in range(40):
    tick(1)
    for m in of_type(by_port().get(CLIENT_PORT, []), "ih"):
        l = m["l"]
        left.update(l[i] for i in range(0, len(l), 4))
check(units <= left, f"ins_per_client: the other client's bye leaves the first client's hands: {len(left & units)} of {len(units)}")
for e in ins_field:
    e.destroy()

# --- belt_sim's spool, two simulating clients far apart, a small send_cap so updates wait ---------------------------
BX = {CLIENT_PORT: 3400.5, PORT_I: 3600.5}
belt_field = []
for port, bx in BX.items():
    for row in range(6):
        for col in range(24):
            b = spawn("transport-belt", bx + col, OX + row * 2, force="player", direction=4)
            F["raise"]("script_raised_built", lua.table_from({"entity": b}))
            belt_field.append(b)


def spooled_by_port(ticks):
    """{port: {update k: (parts, parts got)}} over `ticks` ticks with both clients simulating belts."""
    bs_opt("send_cap 300")
    bs_opt("walk_load 100000")
    for port, sid in ((CLIENT_PORT, "s1"), (PORT_I, "bs-b")):
        send({"t": "hello", "v": 1, "sid": sid, "w": 1 if port == CLIENT_PORT else 0, "z": 1, "bl": 1, "bs": 1}, port=port)
    tick(3)
    for port, bx in BX.items():
        send({"t": "focus", "x": fixed(bx + 12), "y": fixed(OY + 6), "r": 48}, port=port)
    tick(2)
    by_port()
    got = {CLIENT_PORT: {}, PORT_I: {}}
    for _ in range(ticks):
        tick(1)
        for port, msgs in by_port().items():
            for m in of_type(msgs, "bs"):
                k = got.setdefault(port, {}).setdefault(m["k"], [m.get("parts", 1), set()])
                k[1].add(m.get("part", 1))
    send({"t": "bye"}, port=PORT_I)
    tick(2)
    by_port()
    bs_opt("send_cap default")
    bs_opt("walk_load default")
    return got


def broken(got):
    """Updates a port got only some parts of (its first may have begun before the window, its last two may still
    be on the way)."""
    out = {}
    for port, ks in got.items():
        late = set(sorted(ks)[-2:] + sorted(ks)[:1])
        out[port] = sorted(k for k, (parts, have) in ks.items() if len(have) != parts and k not in late)
    return out


bs_opt("spool_clients off")
old_bs = spooled_by_port(60)
bs_opt("spool_clients default")
new_bs = spooled_by_port(60)
old_broken, new_broken = broken(old_bs), broken(new_bs)
check(all(new_bs.get(p) for p in BX) and not any(new_broken.values()),
      f"spool_clients: each client gets every part of its own updates: {[len(new_bs.get(p, {})) for p in BX]} updates, "
      f"broken {new_broken}")
check(any(old_broken.values()), f"spool_clients off (as before): a client's waiting parts reach the other client: broken {old_broken}")
for b in belt_field:
    b.destroy()
take()

# --- dg_stride: with two clients each client's datagram every second tick, nothing lost ---------------------------
transport_mod = g.package.loaded["scripts.transport"]
session_mod = g.package.loaded["scripts.session"]
PORT_S = CLIENT_PORT + 15


def datagrams(ticks):
    """{port: [ticks a datagram left]}, {port: [reliable r]}, {port: messages} over `ticks` ticks, two clients."""
    for port, sid in ((CLIENT_PORT, "s1"), (PORT_S, "stride-b")):
        send({"t": "hello", "v": 1, "sid": sid, "w": 1 if port == CLIENT_PORT else 0, "b": 1}, port=port)
    tick(3)
    for port in (CLIENT_PORT, PORT_S):
        send({"t": "focus", "x": fixed(OX), "y": fixed(OY), "r": 48}, port=port)
    tick(20)
    by_port()
    at, rs, msgs = {}, {}, {}
    for _ in range(ticks):
        tick(1)
        now = int(g.game.tick)
        for item in F.take_sent().values():
            port = item[1]
            at.setdefault(port, []).append(now)
            for msg in protocol.split_datagram(sent_data(item)):
                msgs.setdefault(port, []).append(msg)
                if "r" in msg:
                    rs.setdefault(port, []).append(msg["r"])
    return at, rs, msgs


perf("dg_stride off")
off_at, off_r, off_msgs = datagrams(60)
perf("dg_stride default")
on_at, on_r, on_msgs = datagrams(60)
for port in (CLIENT_PORT, PORT_S):
    n_off, n_on = len(off_at.get(port, [])), len(on_at.get(port, []))
    # (With mp_phase the client's jobs and `me` already share its odd ticks, so off sends on most of those and a few
    # more; on, a datagram leaves only on its own ticks, at most one tick in two, the priority lane aside.)
    parity = [t % 2 for t in on_at.get(port, [])]
    own = max(parity.count(0), parity.count(1))
    check(n_on <= 33 and own >= n_on - 3 and n_on <= n_off,
          f"dg_stride: with two clients port {port} gets a datagram at most every second tick, on its own parity "
          f"({n_off} -> {n_on} in 60 ticks, {own} on its parity)")
    r_on = on_r.get(port, [])
    check(r_on == list(range(r_on[0], r_on[0] + len(r_on))) if r_on else True,
          f"dg_stride: port {port}'s reliable numbers stay without gaps: {r_on[:12]}")
    me_off = len(of_type(off_msgs.get(port, []), "me"))
    me_on = len(of_type(on_msgs.get(port, []), "me"))
    check(abs(me_off - me_on) <= 2, f"dg_stride: every `me` still arrives on port {port}: {me_off} -> {me_on}")
alt = sorted(set(on_at.get(CLIENT_PORT, [])) & set(on_at.get(PORT_S, [])))
check(len(alt) <= 6, f"dg_stride: the two clients mostly send on alternate ticks (both on {len(alt)} ticks)")

# A priority-lane message (a reply) leaves on its own tick even on the client's off tick.
state_s = g.storage.f3d_extra[PORT_S]
got_now = []
for _ in range(2):
    lua.execute("""
      local s = package.loaded["scripts.session"]
      local t = package.loaded["scripts.transport"]
      s.serve(storage.f3d_extra[%d], function()
        t.send_reliable_priority({ t = "guns", sel = 1, l = {}, v = 0 })
      end)
    """ % PORT_S)
    tick(1)
    got_now.append(any(m.get("t") == "guns" for m in by_port().get(PORT_S, [])))
check(all(got_now), f"dg_stride: a priority-lane reply leaves on the tick it is made, on either parity: {got_now}")
for port in (PORT_S,):
    send({"t": "bye"}, port=port)
tick(2)
by_port()
take()
F.multiplayer = was_mp
