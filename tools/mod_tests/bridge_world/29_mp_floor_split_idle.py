# The shared budget and rates (mp.lua, docs/multiplayer/plan-4-players.md): with several clients each gets a slot, a
# rate floor by the client count (1 at 2 clients, 2 at 3+), level 3 while idle, and a share of one work budget.
# One client: none of it. All of it in storage (from on_tick and packets): a fresh peer's storage stays the same.
rate_mod = g.package.loaded["scripts.rate"]
P2, P3 = CLIENT_PORT + 17, CLIENT_PORT + 19


def by_port24():
    by = {}
    for item in F.take_sent().values():
        for msg in protocol.split_datagram(sent_data(item)):
            by.setdefault(item[1], []).append(msg)
    return by


def perf24(param):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


def st(port):
    return g.storage.f3d if port == CLIENT_PORT else g.storage.f3d_extra[port]


def lvl(port):
    return int(rate_mod.level_of(st(port)))


was_mp24 = F.multiplayer
F.multiplayer = True
g.storage.f3d_extra = lua.table()
take()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
tick(3)
by_port24()
check(g.storage.f3d.mp_floor is None and g.storage.f3d.mp_share is None and g.storage.f3d.mp_slot is None and lvl(CLIENT_PORT) == 0,
      "mp: one client: no slot, floor or share, level 0 as before")
send({"t": "hello", "v": 1, "sid": "mp-2", "w": 0}, port=P2)
tick(4)
by_port24()
check(lvl(CLIENT_PORT) == 1 and lvl(P2) == 1 and int(g.storage.f3d_mp.n) == 2,
      f"mp: two clients: both served at level 1 at least ({lvl(CLIENT_PORT)}, {lvl(P2)})")
check({int(st(CLIENT_PORT).mp_slot), int(st(P2).mp_slot)} == {0, 1} and int(st(CLIENT_PORT).mp_slot) == 0,
      "mp: each its own slot, the first client 0")
send({"t": "hello", "v": 1, "sid": "mp-3", "w": 0}, port=P3)
tick(4)
by_port24()
check(all(lvl(p) == 2 for p in (CLIENT_PORT, P2, P3)) and int(st(P3).mp_slot) == 2,
      f"mp: three clients: level 2 for each, the third slot 2 ({[lvl(p) for p in (CLIENT_PORT, P2, P3)]})")
# mp_item_max: with several clients a belt item distance over 32 tiles is cut to 32 (moving items and far icons).
send({"t": "bfar", "r": 144, "n": 96, "m": 6000}, port=P2)
tick(1)
near_cut = lua.eval("""(function()
  local o = package.loaded["scripts.belt_sim_options"]
  local bi = package.loaded["scripts.belt_items"]
  local r
  package.loaded["scripts.session"].serve(storage.f3d_extra[%d], function() r = o.wanted_radius() end)
  return r
end)()""" % P2)
check(int(near_cut) == 32 and int(st(P2).near_r) == 96,
      f"mp_item_max: three clients: a client's belt item distance 96 is served as 32 ({near_cut}), its own word kept")
send({"t": "rate", "l": 3}, port=P2)
tick(1)
check(lvl(P2) == 3 and lvl(CLIENT_PORT) == 2, "mp: a client's own higher level wins over the floor")
send({"t": "rate", "l": 0}, port=P2)
tick(1)
check(lvl(P2) == 2, "mp: and back to the floor when it asks for less")
check(st(CLIENT_PORT).mp_share is None, "mp_budget_split off by default: each client its own budget")
perf24("mp_budget_split on")
# Shares: one budget of 300 for all; a client that ran out takes the others' room.
# (Computed straight from mp.tick with no tick between: a client loading chunks runs out on its own.)
mp_mod = g.package.loaded["scripts.mp"]
for p in (CLIENT_PORT, P2, P3):
    st(p).bud.want_until = None
mp_mod.tick()
shares = [int(st(p).mp_share) for p in (CLIENT_PORT, P2, P3)]
check(shares == [100, 100, 100], f"mp: three clients, none short: 300 units split evenly: {shares}")
st(P3).bud.want_until = int(g.game.tick) + 60
mp_mod.tick()
shares = [int(st(p).mp_share) for p in (CLIENT_PORT, P2, P3)]
check(shares == [50, 50, 200], f"mp: the one that ran out gets what the others don't use, each at least 50: {shares}")
lua.execute("storage.f3d_extra[%d].bud.want_until = nil" % P3)
perf24("mp_budget_split default")
# Idle: no input for mp_idle_ticks -> level 3, back at its next input.
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "mp_idle_ticks 60"}))
for _ in range(70):
    if int(g.game.tick) % 20 == 0:
        send({"t": "hello", "v": 1, "sid": "s1", "w": 1})
        send({"t": "hello", "v": 1, "sid": "mp-3", "w": 1}, port=P3)
        send({"t": "walk", "d": 4}, port=P2)
    tick(1)
by_port24()
check(lvl(CLIENT_PORT) == 3 and lvl(P3) == 3 and lvl(P2) == 2,
      f"mp: idle clients (keepalives only) at level 3, the walking one at its floor: "
      f"{[lvl(p) for p in (CLIENT_PORT, P2, P3)]}")
send({"t": "walk", "d": 0}, port=P3)
tick(1)
check(lvl(P3) == 2, f"mp: an idle client's input brings it back at once: {lvl(P3)}")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "mp_idle_ticks default"}))
# The switches off: each client's own level and budget, as before.
perf24("mp_rate_floor off")
perf24("mp_idle off")
perf24("mp_budget_split off")
tick(2)
check(all(lvl(p) == 0 for p in (CLIENT_PORT, P2, P3)) and all(st(p).mp_share is None for p in (CLIENT_PORT, P2, P3)),
      "mp: mp_rate_floor, mp_idle and mp_budget_split off: every client at its own level 0 and its own budget")
for k in ("mp_rate_floor", "mp_idle", "mp_budget_split"):
    perf24(k + " default")
# `me` with several clients leaves on the client's send tick: odd (tick + slot).
send({"t": "walk", "d": 0}, port=P2)
mes = {CLIENT_PORT: [], P2: []}
for _ in range(20):
    tick(1)
    now = int(g.game.tick)
    for port, msgs in by_port24().items():
        if port in mes and of_type(msgs, "me"):
            mes[port].append(now)
slots = {p: int(st(p).mp_slot) for p in mes}
# (The first: the walk's own `me_now`, sent at once.)
check(all(len(ts) > 5 and all((t + slots[p]) % 2 == 1 for t in ts[1:]) for p, ts in mes.items()),
      f"mp_phase: each client's `me` arrives on its own odd (tick + slot): {mes}")
# Leaving: back to two, then one.
send({"t": "bye"}, port=P3)
tick(3)
check(lvl(CLIENT_PORT) == 1 and lvl(P2) == 1 and int(g.storage.f3d_mp.n) == 2, "mp: a client leaves: the floor follows the count")
send({"t": "bye"}, port=P2)
tick(3)
by_port24()
check(lvl(CLIENT_PORT) == 0 and g.storage.f3d.mp_slot is None and g.storage.f3d.mp_share is None,
      "mp: one client left: level 0, no slot or share")
F.multiplayer = was_mp24
take()
