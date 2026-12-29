# Bridge test slice 56_edge_flow_end.py
# edge_flow_end (belt_sim_edge.lua): a lane leading out that ran for 60 ticks is handed back to the client (`ef` -2). When it
# stops, the bridge says so with a closed run; off (as before) nobody tells the client, whose front goes on about two items too
# far. Checked against what the lane really did, tick by tick: runs that end just before, at and after the hand-back, one that
# starts again a tick later, one that runs empty, the belt mined and turned under way, two players with different views, one
# leaving and joining, a save loaded while a run is open (and a second peer's storage the same), the cap.

EE_X, EE_Y = 5200.5, 5200.5
EE_STEP = 8 / 256
EE_HELLO = {"t": "hello", "v": 1, "sid": "ee", "w": 1, "z": 0, "bl": 1, "bs": 1, "ef": 1}
EE_LANE = "function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do out[#out + 1] = {it.unique_id, it.position} end return out end"
ee_lane = None
ee_uid = 56000


def ee_opt(text):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": text}))


def ee_built(e):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    return e


class EndBelt:
    """A full belt leading into one far outside the square. `go`: (first tick, ticks) it runs at a belt's speed, items coming in
    behind (feed False: none, it runs empty); else it stands. `moved`: tick -> how far its front went (1/256 tile), as `ef` counts."""

    def __init__(self, x, y, go, feed=True):
        self.a = ee_built(spawn("transport-belt", x, y, force="player", direction=4))
        self.b = ee_built(spawn("transport-belt", x + 300, y, force="player", direction=4))
        F.link_belts(self.a, self.b)
        self.go, self.feed, self.moved = go, feed, {}
        for pos in (0.0, 0.25, 0.5, 0.75):
            self.put(pos)

    def put(self, pos):
        global ee_uid
        ee_uid += 1
        F.put_on_belt(self.a, 1, "iron-plate", pos, ee_uid)

    def key(self):
        return int(self.a.unit_number) * 8 + 1

    def items(self):
        t = ee_lane(self.a, 1)
        return sorted((float(t[i][2]), int(t[i][1])) for i in range(1, len(t) + 1))

    def step(self, now):
        if not self.a.valid or not any(t0 <= now < t0 + k for t0, k in self.go):
            return
        old = self.items()
        for p, u in old:
            if p - EE_STEP < 0:
                F.take_from_belt(self.a, 1, u)
            else:
                F.move_on_belt(self.a, 1, u, p - EE_STEP)
        if self.feed and old and old[-1][0] - EE_STEP <= 0.75 + 1e-9:
            self.put(old[-1][0] - EE_STEP + 0.25)
        new = self.items()
        if old:
            left = old[0][1] != (new[0][1] if new else None)
            self.moved[now] = round(256 * (old[0][0] + 1 / 256 + (old[1][0] - new[0][0] if new else 0) if left else old[0][0] - new[0][0]))

    def ends(self):
        """The runs of 60 ticks and more: [(first tick, the tick it stood again)]."""
        out, first = [], None
        for t in range(min(self.moved), max(self.moved) + 2):
            if t in self.moved:
                first = t if first is None else first
            elif first is not None:
                if t - first >= 60:
                    out.append((first, t))
                first = None
        return out


def ee_world(on, *options):
    global ee_lane
    fresh_world()
    ee_lane = lua.eval(EE_LANE)
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
    if on:
        ee_opt("edge_flow_end on")
    for text in options:
        ee_opt(text)


def ee_join(port=CLIENT_PORT, x=EE_X, y=EE_Y, **more):
    send({**EE_HELLO, "sid": "ee%d" % port, "w": 0, **more}, port=port)
    send({"t": "focus", "x": fixed(x), "y": fixed(y), "r": 48}, port=port)
    send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=port)


def ee_sent(recs, now):
    for port, msgs in take_by_port().items():
        for m in of_type(msgs, "ef"):
            for i in range(0, len(m["l"]), 4):
                recs.setdefault(port, []).append((now, [int(v) for v in m["l"][i:i + 4]]))


def ee_run(belts, n, at=None, ports=(CLIENT_PORT,), tick1=None):
    """n ticks, the belts' own ticks counted from the first: {port: [(sent on, [lane, start, distance, ticks])]}, start from there too."""
    t0, recs = int(g.game.tick), {}
    for now in range(1, n + 1):
        for bt in belts:
            bt.step(now)
        if now % 100 == 0:
            for port in ports:
                send({**EE_HELLO, "sid": "ee%d" % port}, port=port)
        if at and now in at:
            at[now]()
        (tick1 or tick)()
        ee_sent(recs, now)
    return {p: [(t, [r[0], r[1] - t0, r[2], r[3]]) for t, r in v] for p, v in recs.items()}


def ee_closing(bt, recs, end):
    """The closed record that ends on the lane's own standing again at `end`: how far it says the front went and how far it did."""
    return [(t, r, sum(bt.moved.get(k, 0) for k in range(r[1], r[1] + r[3]))) for t, r in recs if r[0] == bt.key() and r[2] >= 0 and r[1] + r[3] == end]


check(g.package.loaded["scripts.belt_sim_options"].OPTIONS["edge_flow_end"] is False, "edge_flow_end: off by default")

# 1. Runs of every length round the hand-back (60 ticks), and longer ones; then one that starts again after one tick's standing.
EE_LONG = [58, 59, 60, 61, 62, 71, 72, 73, 90, 131, 200]
ee_go, ee_t = [], 40
for ee_k in EE_LONG:
    ee_go.append((ee_t, ee_k))
    ee_t += ee_k + 45
ee_go += [(ee_t, 80), (ee_t + 81, 80), (ee_t + 163, 5)]
ee_off = ee_on = None
for ee_sw in (False, True):
    ee_world(ee_sw)
    ee_b = EndBelt(EE_X, EE_Y, ee_go)
    ee_join()
    ee_recs = ee_run([ee_b], ee_t + 260)[CLIENT_PORT]
    ee_ends = ee_b.ends()
    check([e - s for s, e in ee_ends] == [k for k in EE_LONG if k >= 60] + [80, 80], f"edge_flow_end: the scene's long runs ({ee_ends})")
    ee_said = {e: ee_closing(ee_b, ee_recs, e) for _, e in ee_ends}
    if ee_sw:
        ee_on = ee_recs
        check(all(len(v) == 1 for v in ee_said.values()), f"edge_flow_end: each long run's end is told, once ({ee_said})")
        check(all(r[2] == true and r[3] <= 12 and t - e <= 2 for e, v in ee_said.items() for t, r, true in v),
              f"edge_flow_end: on the tick it stood, with the way its front went, within 2 ticks ({ee_said})")
        ee_n = int(g.package.loaded["scripts.belt_sim"].counts["ef_ends"] or 0)
        check(ee_n == len(ee_ends), f"edge_flow_end: counted ({ee_n})")
    else:
        ee_off = ee_recs
        check(not any(ee_said.values()), f"edge_flow_end off: as before, no long run's end is told ({ee_said})")
# (Before the one that starts again at once: the lane not yet followed again then, its second run isn't told of at all when off.)
ee_on, ee_off = ([r for r in x if r[0] < ee_t] for x in (ee_on, ee_off))
ee_new = [r for r in ee_on if r not in ee_off]
check(len(ee_new) == len(ee_ends) - 2 and all(r[1][2] >= 0 for r in ee_new) and all(r in ee_on for r in ee_off),
      f"edge_flow_end: nothing else sent changes: one record more a long run ({len(ee_off)} -> {len(ee_on)} records)")

# 2. Run empty (nothing stopped it): no end. Mined under way, turned into a belt inside the square under way: none, no error.
ee_world(True)
ee_b = EndBelt(EE_X, EE_Y, [(40, 95)])
ee_b2 = EndBelt(EE_X, EE_Y + 4, [(40, 95)])
ee_b3 = EndBelt(EE_X, EE_Y + 8, [(40, 95)])
ee_c = ee_built(spawn("transport-belt", EE_X, EE_Y + 9, force="player", direction=8))


def ee_mine():
    F["raise"]("script_raised_destroy", lua.table_from({"entity": ee_b2.a}))
    ee_b2.a.destroy()


def ee_turn():
    F.belt_links[ee_b3.a].outputs = lua.table_from([ee_c])
    F.belt_links[ee_c] = lua.table_from({"inputs": [ee_b3.a], "outputs": []}, recursive=True)
    F["raise"]("on_player_rotated_entity", lua.table_from({"entity": ee_b3.a, "player_index": 1}))


def ee_dry():
    ee_b.feed = False


ee_keys = [bt.key() for bt in (ee_b, ee_b2, ee_b3)]
ee_join()
ee_recs = ee_run([ee_b, ee_b2, ee_b3], 220, {101: ee_dry, 110: ee_mine, 112: ee_turn})[CLIENT_PORT]
for ee_i, ee_what in enumerate(("run empty", "mined", "turned to a belt inside")):
    ee_mine_recs = [r for _, r in ee_recs if r[0] == ee_keys[ee_i]]
    check(any(r[2] == -2 and r[3] > 0 for r in ee_mine_recs), f"edge_flow_end: {ee_what}: the lane was handed back first")
    ee_after = [r for r in ee_mine_recs if r[1] + r[3] > 100 and r[2] >= 0]
    check(ee_after == [], f"edge_flow_end: {ee_what}: no end is told ({ee_after})")

# 3. Two players, each with a lane of its own in view and one in both views; the second leaves while its lanes run and joins again.
ee_world(True)
F.multiplayer = True
ee_p2 = CLIENT_PORT + 44
ee_b = EndBelt(EE_X, EE_Y, [(40, 100), (240, 200)])  # both
ee_b2 = EndBelt(EE_X - 50, EE_Y, [(40, 100)])        # the first's
ee_b3 = EndBelt(EE_X + 50, EE_Y, [(40, 100)])        # the second's
ee_join(x=EE_X - 25)
ee_join(ee_p2, x=EE_X + 25)
ee_recs = ee_run([ee_b, ee_b2, ee_b3], 480, {310: lambda: send({"t": "bye"}, port=ee_p2), 316: lambda: ee_join(ee_p2, x=EE_X + 25)}, (CLIENT_PORT, ee_p2))
ee_has = {(p, i): bool(ee_closing(bt, ee_recs.get(p, []), 140)) for p in (CLIENT_PORT, ee_p2) for i, bt in enumerate((ee_b, ee_b2, ee_b3))}
check(ee_has == {(CLIENT_PORT, 0): True, (CLIENT_PORT, 1): True, (CLIENT_PORT, 2): False, (ee_p2, 0): True, (ee_p2, 1): False, (ee_p2, 2): True},
      f"edge_flow_end: two players: each is told the ends of its own lanes ({ee_has})")
ee_late = {p: ee_closing(ee_b, ee_recs[p], 440) for p in (CLIENT_PORT, ee_p2)}
check(all(len(v) == 1 and v[0][1][2] == v[0][2] for v in ee_late.values()), f"edge_flow_end: one left and joined under way: both are told the end ({ee_late})")
F.multiplayer = False

# 4. Over the cap (one lane, taken by one that stops and goes): the flow's end isn't told, all that is sent is as with the switch off.
ee_said = []
for ee_sw in (False, True):
    ee_world(ee_sw, "edge_flow_cap 1")
    ee_b = EndBelt(EE_X, EE_Y, [(40, 100)])
    ee_b2 = EndBelt(EE_X, EE_Y + 4, [(110 + 6 * k, 2) for k in range(12)])
    ee_join()
    ee_said.append(ee_run([ee_b, ee_b2], 200)[CLIENT_PORT])
    check(ee_closing(ee_b, ee_said[-1], 140) == [], "edge_flow_end: over the cap a flow gives way: its end isn't told")
check(ee_said[0] == ee_said[1] and len([r for _, r in ee_said[1] if r[0] == ee_b2.key() and r[2] >= 0]) >= 10,
      f"edge_flow_end: over the cap the other lane's runs are as before ({len(ee_said[0])}, {len(ee_said[1])})")

# 5. The lane is looked at once more by the watch after the end (what the client had wrong of the free run is put right).
ee_world(True, "edge_keep_ids off")
ee_b = EndBelt(EE_X, EE_Y, [(40, 100)])
ee_join()
ee_edge = g.package.loaded["scripts.belt_sim_edge"]
ee_owned = []
ee_run([ee_b], 160, {t: (lambda: ee_owned.append(bool(ee_edge.owns(g.storage.f3d.bs, ee_b.key())))) for t in range(130, 160)})
check(ee_owned[11] is False and ee_owned[-1] is True, f"edge_flow_end: owned again only once the watch has looked ({ee_owned})")

# 6. Saved and loaded while a run is open (handed back at tick 100, loaded at 120, standing at 140): the game loaded tells the end too, and a
# peer that joined there keeps the same storage as the one that went on.
ee_world(True)
ee_next, ee_pairs, ee_handlers = g.next, g.pairs, F.handlers
ee_src = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(ee_src.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
ee_a = g.F_load_peer(str(MOD / "control.lua"))
F.handlers = ee_a.handlers
ee_a.on_load()
ee_b = EndBelt(EE_X, EE_Y, [(40, 100), (150, 90)])
ee_join()
ee_peers = [ee_a]
ee_recs = {}
ee_apart = None
ee_t0 = int(g.game.tick)
for ee_now in range(1, 300):
    ee_b.step(ee_now)
    if ee_now == 120:
        ee_two = g.F_load_peer(str(MOD / "control.lua"))
        ee_a.storage = g.storage
        ee_two.storage = g.F_deep_copy(g.storage)
        ee_two.on_load()
        ee_peers.append(ee_two)
    if len(ee_peers) == 1:
        tick()
        ee_sent(ee_recs.setdefault("a", {}), ee_now)
        continue
    # (Each peer's tick by itself on the same world: what each sends, kept apart.)
    g.game.tick = g.game.tick + 1
    for ee_name, ee_p in zip("ab", ee_peers):
        g.storage = ee_p.storage
        ee_p.handlers[g.defines.events.on_tick](lua.table_from({"name": g.defines.events.on_tick, "tick": g.game.tick}))
        ee_p.storage = g.storage
        ee_sent(ee_recs.setdefault(ee_name, {}), ee_now)
    if ee_apart is None and g.F_flatten(ee_a.storage.f3d.bs.ef) != g.F_flatten(ee_two.storage.f3d.bs.ef):
        ee_apart = ee_now
g.storage, F.handlers, g.next, g.pairs = ee_a.storage, ee_handlers, ee_next, ee_pairs
check(ee_apart is None, f"edge_flow_end: two peers keep the same storage (apart at {ee_apart})")
for ee_name, ee_what in (("a", "played on"), ("b", "loaded")):
    ee_l = [(t, [r[0], r[1] - ee_t0, r[2], r[3]]) for t, r in ee_recs[ee_name][CLIENT_PORT]]
    ee_said = [ee_closing(ee_b, ee_l, e) for e in (140, 240)]
    check(all(len(v) == 1 and v[0][1][2] == v[0][2] for v in ee_said), f"edge_flow_end: a save made while a run is open, {ee_what}: the end is told ({ee_said})")


# 7. A loader with no belt after it (it takes in bursts: held between them, edge_empty_free leaves it out) run empty, and any lane with
# edge_empty_free off: its end is told within 2 ticks of its last item, not first by the hand-back 300 ticks later. A run under 60 ticks
# has that with the switch off too; one handed back as a flow only with it.
class EndLoader(EndBelt):
    """The same at a loader (its lines half a belt long)."""

    def __init__(self, x, y, go, feed=True):
        self.a = ee_built(spawn("loader", x, y, force="player", direction=4, type="input"))
        self.go, self.feed, self.moved = go, feed, {}
        for pos in (0.0, 0.25):
            self.put(pos)


for ee_cls, ee_opts in ((EndLoader, ()), (EndBelt, ("edge_empty_free off",))):
    for ee_sw in (False, True):
        ee_got = {}
        for ee_dry_at in (47, 61, 75, 82, 89, 103, 117):
            ee_world(ee_sw, *ee_opts)
            ee_b = ee_cls(EE_X, EE_Y, [(40, 400)])
            ee_join()
            ee_recs = ee_run([ee_b], 200, {ee_dry_at: lambda: setattr(ee_b, "feed", False)})[CLIENT_PORT]
            ee_last = max(ee_b.moved)
            ee_said = ee_closing(ee_b, ee_recs, ee_last + 1)
            ee_got[ee_last - 39] = len(ee_said) == 1 and ee_said[0][0] <= ee_last + 2 and ee_said[0][1][2] == ee_said[0][2]
        check(any(k < 60 for k in ee_got) and any(k >= 60 for k in ee_got) and ee_got == {k: ee_sw or k < 60 for k in ee_got},
              f"edge_flow_end {'on' if ee_sw else 'off'}: {ee_cls.__name__} run empty: told of its end, by the ticks it ran ({ee_got})")
