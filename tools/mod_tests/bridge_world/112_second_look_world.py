# Bridge test slice 112_second_look_world.py
# A train is hurried only for a client on its planet that isn't slowed down (trains.lua); who deleted a platform is
# forgotten with the platform (platforms.lua); foundation lost unseen raises every client's counts (world.lua); and
# machine_state.lua: what is kept for a client goes with it, a roboport that comes back near, a beacon that got its
# modules while it had no power, a machine a mod moved.

SL_KEPT = ("mst", "mst_turn", "mst_power", "mst_slow", "mst_left", "mst_worms")
fresh_world()


def sl_run(n, *ports):
    """n ticks with a client on each port: what each was sent."""
    got = {p: [] for p in ports}
    for _ in range(n):
        if int(g.game.tick) % 50 == 0:
            sl_hello(*ports)
        tick(1)
        for p, msgs in take_by_port().items():
            got.setdefault(p, []).extend(msgs)
    return got


def sl_hello(*ports):
    for p in ports:
        send({"t": "hello", "v": 1, "sid": f"sl{p}", "w": 1, "lv": 1}, port=p)


# 1. A platform with foundation, client A looking at it, client B on Nauvis.
sl_force = g.game.forces.player
for _ in range(2):
    sl_force.create_space_platform(lua.table_from({"planet": "nauvis", "starter_pack": "space-platform-starter-pack"})).apply_starter_pack()
sl_two = sl_force.platforms[2]
sl_si = sl_two.surface.index
sl_both = (CLIENT_PORT, PORT_B)
sl_hello(*sl_both)
sl_run(30, *sl_both)
sl_a, sl_b = g.storage.f3d, g.storage.f3d_extra[PORT_B]
sl_world = g.package.loaded["scripts.world"]


def sl_counts(s):
    """The counts a client has of the platform's chunk 0, 0 and of the far view's region with it."""
    def of(t):
        t = t[sl_si] if t is not None else None
        return int((t["0,0"] if t is not None else None) or 0)
    return of(s.revs), of(s.lod_revs)


def sl_look(port):
    send({"t": "view", "si": sl_si, "x": 0, "y": 0}, port=port)
    sl_run(5, *sl_both)
    send({"t": "focus", "x": 0, "y": 0, "r": 64}, port=port)
    send({"t": "sub", "c": [[0, 0]]}, port=port)
    return sl_run(200, *sl_both)


sl_look(CLIENT_PORT)
check(sl_a.hull is not None and sl_a.hull["0,0"] is not None and sl_b.surface_index != sl_si, "hull: one client has the platform's chunk, the other is elsewhere")
sl_was = sl_counts(sl_b)
sl_two.surface.set_tile(7, 7, "empty-space")
got = sl_run(60, *sl_both)
check(len(of_type(got[CLIENT_PORT], "chunk")) == 1 and not of_type(got[PORT_B], "chunk"), "hull: the chunk goes again to the one that has it")
sl_now = sl_counts(sl_b)
check(sl_now[0] > sl_was[0] and sl_now[1] > sl_was[1], f"hull: and the counts of the one elsewhere go up too: {sl_was} {sl_now}")

# Both look at it: each gets the chunk once, and the far view is out of date once.
sl_look(PORT_B)
sl_bumps = int(sl_world.counts.lod_bumps)
sl_two.surface.set_tile(6, 7, "empty-space")
got = sl_run(120, *sl_both)
check([len(of_type(got[p], "chunk")) for p in sl_both] == [1, 1], "hull: both looking: the chunk once to each")
sl_bumps = int(sl_world.counts.lod_bumps) - sl_bumps
check(sl_bumps == 2, f"hull: and the region's count up once for each: {sl_bumps}")

# An entity made and foundation lost at once, neither with an event: both hear of it, whichever look finds it first.
sl_two.surface.set_tile(5, 7, "empty-space")
sl_two.surface.create_entity(lua.table_from({"name": "stone-furnace", "position": lua.table_from({"x": 3.0, "y": 3.0}), "force": sl_force}))
got = sl_run(300, *sl_both)
check(all(len(of_type(got[p], "chunk")) >= 1 for p in sl_both), "hull: an entity and a tile at once: the chunk to both")

# The one elsewhere again: an entity alone raises its counts, and a far view of the chunk it has half made starts over.
send({"t": "view", "si": 0}, port=PORT_B)
sl_run(5, *sl_both)
sl_was = sl_counts(sl_b)
sl_told = []
sl_listen = lua.eval("function(note) return function(si, cx, cy) note(storage.f3d.client.port, si, cx, cy) end end")(
    lambda *at: sl_told.append(at))
sl_world.hull_listeners[len(sl_world.hull_listeners) + 1] = sl_listen
sl_two.surface.create_entity(lua.table_from({"name": "stone-furnace", "position": lua.table_from({"x": 6.0, "y": 3.0}), "force": sl_force}))
sl_run(300, *sl_both)
sl_now = sl_counts(sl_b)
check(sl_now[0] > sl_was[0] and sl_now[1] > sl_was[1], f"unseen entity: the counts of the client elsewhere go up too: {sl_was} {sl_now}")
check(sorted(sl_told) == [(p, sl_si, 0, 0) for p in sorted(sl_both)], f"unseen: the pictures of the chunk are dropped for each client: {sl_told}")

# 2. Who deleted a platform: kept while it is being deleted, forgotten once it is gone.
send({"t": "plat_del", "i": 1})
sl_run(70, *sl_both)
check(g.storage.f3d_deleted_by["1:1"] is not None, "platforms: who had it deleted is kept while the time runs")
g.storage.f3d_deleted_by["99:1"] = "Another force"
sl_force.platforms[1] = None
sl_run(70, *sl_both)
check(g.storage.f3d_deleted_by["1:1"] is None, "platforms: gone, and so is who had it deleted")
check(g.storage.f3d_deleted_by["99:1"] == "Another force", "platforms: another force's list is its own")

# 3. A train on Nauvis leaving a stop: hurried for a client near it, not for one at the same place of another surface.
sl_wait = int(g.defines.train_state.wait_station)
sl_loco = spawn("locomotive", 10.5, 10.5, force="player")


def sl_leaves():
    for s in (sl_a, sl_b):
        s.trains_now = None
    F["raise"]("on_train_changed_state", lua.table_from({"train": sl_loco.train, "old_state": sl_wait}))
    return sl_a.trains_now, sl_b.trains_now


for sl_port in sl_both:
    send({"t": "focus", "x": fixed(10.5), "y": fixed(10.5), "r": 48}, port=sl_port)
sl_run(2, *sl_both)
check(sl_a.surface_index == sl_si and sl_b.surface_index == sl_loco.surface_index, "trains: one client looks at the platform, one at Nauvis")
got = sl_leaves()
check(got == (None, True), f"trains: hurried on its own surface only: {got}")
sl_run(2, *sl_both)
send({"t": "rate", "l": 2}, port=PORT_B)
sl_run(2, *sl_both)
got = sl_leaves()
check(got == (None, None) and sl_b.trains_dirty is True, f"trains: a client slowed down hears of it in its turn: {got}")

# 4. What machine_state.lua keeps for a client.
fresh_world()
sl_es = g.defines.entity_status
sl_flow = lua.eval("""{ object_name = "LuaElectricSubNetwork", id = 1, parent_network = { object_name = "LuaElectricNetwork",
  flow_last_tick = { secondary_demand_usage = 0.5 } } }""")


def sl_hear(n):
    """What `mst` said over n ticks: unit -> [(status, second byte), ...]."""
    got = {}
    for _ in range(n):
        alive(1)
        for m in of_type(take(), "mst"):
            for u, v in zip(m["l"][::2], m["l"][1::2]):
                got.setdefault(u, []).append((v % 256, v // 256))
    return got


def sl_focus(x=0):
    send({"t": "focus", "x": fixed(x), "y": 0, "r": 64})


def sl_held():
    s = g.storage.f3d
    return [k for k in SL_KEPT if s[k] is not None]


sl_asm = spawn("assembling-machine-1", 20.5, -14.5, force="player")
sl_asm.electric_network = sl_flow
sl_asm.status = sl_es.low_power
sl_port_e = spawn("roboport", 6.0, -14.0, force="player")
sl_port_e.status, sl_port_e.energy = sl_es.working, 100e6
sl_worm = spawn("small-worm-turret", 40.0, 30.0, force="enemy")
say(mst=1)
sl_focus()
sl_hear(400)
check(sl_held() == list(SL_KEPT), f"mst: all of it in use: {sl_held()}")
g.package.loaded["scripts.session"].retire_surface_state(g.storage.f3d, g.storage.f3d.surface_index, False)
check(sl_held() == [], f"mst: a surface cleared: nothing kept: {sl_held()}")
sl_hear(400)
say(mst=1, sid="s2")
tick(1)
take()
check(g.storage.f3d.client.sid == "s2" and sl_held() == [], f"mst: a new client: nothing kept: {sl_held()}")
sl_focus()
sl_hear(400)
check(sl_held() == list(SL_KEPT), f"mst: in use again: {sl_held()}")

# A roboport running down (30 of the 40 MJ it needs to start) leaves the area and comes back: still only low on power.
sl_u = sl_port_e.unit_number
sl_port_e.status, sl_port_e.energy = sl_es.low_power, 30e6
got = sl_hear(60)
check(got.get(sl_u) == [(7, 16)], f"mst: a roboport running down: {got}")
sl_focus(400)
sl_away = sl_hear(120)
sl_focus()
got = sl_hear(120)
check(not sl_away and got.get(sl_u) == [(7, 16)], f"mst: said again as it was when it comes back: {sl_away} {got}")
sl_focus(400)
sl_hear(1200)
check(g.storage.f3d.mst_left[sl_u] is None and g.storage.f3d.mst_slow[sl_asm.unit_number] is None,
      "mst: one that stays away is forgotten altogether")
sl_focus()
sl_hear(400)

# Beacons without modules and without power get modules, then power: never said to work with none.
sl_beacons = [spawn("beacon", 6.5 + 4 * i, 14.5, force="player") for i in range(4)]
for b in sl_beacons:
    b.status = sl_es.no_power
got = sl_hear(400)
check(all(got.get(b.unit_number) == [(6, 0)] for b in sl_beacons), f"mst: beacons without power or modules: {got}")
for b in sl_beacons:
    b.get_module_inventory().insert(lua.table_from({"name": "speed-module", "count": 1}))
    b.status = sl_es.working
got = sl_hear(400)
check(all(len(got.get(b.unit_number, [])) == 1 and got[b.unit_number][0][1] > 0 for b in sl_beacons),
      f"mst: with their colours at once: {got}")

# A mod moves a machine: the client gets its `del` and its record, and hears again what it does.
for sl_switch in ("opt_034_master on", "circuit_ev_034 on"):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": sl_switch}))
send({"t": "sub", "c": [[0, -1]]})
sl_hear(120)
sl_at = (sl_asm.position.x, sl_asm.position.y)
sl_asm.position = lua.table_from({"x": sl_at[0] + 3, "y": sl_at[1]})
F["raise"]("script_raised_teleported", lua.table_from({
    "entity": sl_asm, "old_position": lua.table_from({"x": sl_at[0], "y": sl_at[1]}), "old_surface_index": 1}))
sl_msgs = []
for _ in range(60):
    alive(1)
    sl_msgs += take()
sl_a = sl_asm.unit_number
sl_del = [i for i, m in enumerate(sl_msgs) if m["t"] == "del" and m.get("u") == sl_a]
sl_said = [i for i, m in enumerate(sl_msgs) if m["t"] == "mst" and sl_a in m["l"][::2]]
check(len(sl_del) == 1 and len(sl_said) == 1 and sl_said[0] > sl_del[0], f"mst: a machine a mod moved is said again: {sl_del} {sl_said}")

# The client leaves: nothing of it stays in the save.
tick(700)
take()
check(g.storage.f3d.client is None and sl_held() == [], f"mst: the client left: nothing kept: {sl_held()}")
