# Bridge test slice 56_belt_edge_flow.py
# Edge flow (`/f3d-bs edge_flow`, belt_sim_edge.lua; downstream-takes plan phase 2): for a client whose hello says `ef`,
# the lanes leading out of its square that moved lately are sampled every tick and each run of movement is sent as one
# `ef` record [lane key, start tick, distance, ticks]. One scene: a belt inside the square feeding one outside it (so its
# lanes lead out), its line 1 packed and standing, let go in bursts of 2, 3 and 4 ticks (shorter than the 6-tick update,
# so the walls `ew` can't place them), one burst of 10 ticks (an open record first) and one flow of 90 ticks (handed back):
#   - a plain client, switch on, and an `ef` client, switch off: the reads and walls of the switch off, no `ef`;
#   - an `ef` client, switch on: one closed record a burst, its start the burst's first tick, its ticks the burst's,
#     its distance 1 + 64 (the front item leaving, the new front's advance), the long run open then closed, the flow
#     handed back (-2) at 60 ticks; the same reads and walls as the switch off;
#   - the pressure held at 6: no run sent, the lane handed back once;
#   - edge_flow_cap 1 with two lanes leading out: one lane's runs only (none sent of the other).

EF_X, EF_Y = 5200.5, 5200.5
EF_STEP = 8 / 256
EF_HELLO = {"t": "hello", "v": 1, "sid": "edge", "w": 1, "z": 0, "bl": 1, "bs": 1}
EF_COUNTS = ("ef_samples", "ef_runs", "ef_open", "ef_flows", "ef_handbacks", "ef_shed", "ef_bytes", "ef_lanes", "ef_capped", "ef_all", "ef_emptied", "idh_kept", "idh_wrong", "identity")


def ef_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


ef_opts = g.package.loaded["scripts.belt_sim_options"]
check(ef_opts.OPTIONS["edge_flow"] is True and int(ef_opts.OPTIONS["edge_flow_cap"]) == 512
      and ef_opts.OPTIONS["edge_flow_lean"] is True and int(ef_opts.OPTIONS["edge_flow_late"]) == 300
      and ef_opts.OPTIONS["edge_flow_flush_even"] is True
      and ef_opts.OPTIONS["edge_watch_lean"] is True and ef_opts.OPTIONS["edge_next_dirty"] is True,
      "edge_flow defaults: cap=512, edge_flow_lean=true, edge_flow_late=300, edge_flow_flush_even=true, edge_watch_lean=true, edge_next_dirty=true")


EF_LANE_SRC = ("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
               "out[#out + 1] = {it.unique_id, it.position} end return out end")
ef_lane_lua = None


class EdgeBelt:
    """A belt inside the square feeding one far outside it: line 1 packed with 4 items standing at the exit; burst(k)
    lets one item go over k ticks (the front taken off on the first, the rest moving 0.25 / k a tick), a new item put at
    the back when it ends. Stepped before each tick's on_tick."""
    uid = 56000

    START = (0.0, 0.25, 0.5, 0.75)
    REFILL = 0.75

    def __init__(self, x, y, far):
        self.a = spawn("transport-belt", x, y, force="player", direction=4)
        self.b = spawn("transport-belt", x + far, y, force="player", direction=4)
        F.link_belts(self.a, self.b)
        for ent in (self.a, self.b):
            F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
        for pos in self.START:
            self.put(pos)
        self.go = []  # [(first tick, ticks)]
        self.runs = []  # what happened: (first tick, ticks)
        self.cur = None

    def put(self, pos):
        EdgeBelt.uid += 1
        F.put_on_belt(self.a, 1, "iron-plate", pos, EdgeBelt.uid)

    def key(self):
        return int(self.a.unit_number) * 8 + 1

    def step(self, now):
        if self.cur is None:
            for t0, k in self.go:
                if t0 == now:
                    self.cur = [now, k, 0]
                    self.runs.append((now, k))
        if self.cur is not None and self.cur[1] >= 60:
            # (a flow: every item on at a transport belt's speed, off the end at 0, one more in at the back)
            t = ef_lane_lua(self.a, 1)
            items = sorted((float(t[i][2]), int(t[i][1])) for i in range(1, len(t) + 1))
            for p, u in items:
                if p - EF_STEP < 0:
                    F.take_from_belt(self.a, 1, u)
                else:
                    F.move_on_belt(self.a, 1, u, p - EF_STEP)
            if items and items[-1][0] - EF_STEP <= 0.5:
                self.put(self.REFILL)
            self.cur[2] += 1
            if self.cur[2] >= self.cur[1]:
                self.cur = None
                # (packed and standing again, as before the flow)
                for p, u in sorted((float(t[i][2]), int(t[i][1])) for t in [ef_lane_lua(self.a, 1)] for i in range(1, len(t) + 1)):
                    F.take_from_belt(self.a, 1, u)
                for pos in self.START:
                    self.put(pos)
        elif self.cur is not None:
            t0, k, done = self.cur
            t = ef_lane_lua(self.a, 1)
            items = sorted((float(t[i][2]), int(t[i][1])) for i in range(1, len(t) + 1))
            s = 0.25 / k
            for j, (p, u) in enumerate(items):
                if done == 0 and j == 0:
                    F.take_from_belt(self.a, 1, u)
                else:
                    F.move_on_belt(self.a, 1, u, max(0.0, p - s))
            done += 1
            self.cur[2] = done
            if done >= k:
                self.put(self.REFILL)
                self.cur = None


class EdgeDrain(EdgeBelt):
    """At each (tick, _) of `go` one item is put at the back if the lane is empty; all run on at the belt's speed and off the end."""

    def step(self, now):
        t = ef_lane_lua(self.a, 1)
        items = sorted((float(t[i][2]), int(t[i][1])) for i in range(1, len(t) + 1))
        if any(t0 == now for t0, _ in self.go) and not items:
            self.put(self.REFILL)
        elif now >= self.go[0][0]:
            for p, u in items:
                if p - EF_STEP < 0:
                    F.take_from_belt(self.a, 1, u)
                else:
                    F.move_on_belt(self.a, 1, u, p - EF_STEP)


class EdgeLoader(EdgeBelt):
    """(edge_flow_dead) The same bursts at a belt's end that is a loader with no belt after it (a loader into a chest):
    its lane items leave into nothing the bridge loads, as a sink loader's do (belt truth station E's fast row). The
    loader's lines are 0.5 long: two items."""
    START = (0.0, 0.25)
    REFILL = 0.25

    def __init__(self, x, y, far):
        self.a = spawn("loader", x, y, force="player", direction=4, type="input")
        F["raise"]("script_raised_built", lua.table_from({"entity": self.a}))
        for pos in self.START:
            self.put(pos)
        self.go = []
        self.runs = []
        self.cur = None


def ef_scene(on, extra=None, n=700, pin=None, cap=None, go=None, two=False, opn=1, loader=False, dead=None, lean=False, flush_even=None, hb=False, level=None, keep=None, vr=None, apart=4, elist=True, idh="on", ids=True, empty=True, cls=None):
    """Fresh world, edge_flow on or off, a client with hello EF_HELLO + extra. Returns sl reads, ew walls, ef records
    [(sent tick, [4 numbers])], counts (deltas), the belts."""
    global ef_lane_lua
    fresh_world()
    ef_lane_lua = lua.eval(EF_LANE_SRC)
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
    ef_opt("edge_flow " + ("on" if on else "off"))
    ef_opt("edge_flow_cap %d" % (0 if cap is None else cap))
    ef_opt("edge_flow_open %d" % opn)
    ef_opt("edge_flow_lean " + ("on" if lean else "off"))
    ef_opt("edge_watch_lean " + ("on" if lean else "off"))
    ef_opt("edge_heartbeat " + ("on" if hb else "off"))
    ef_opt("id_handles " + ("off" if idh == "off" else "on"))
    ef_opt("id_handles_check " + ("on" if idh == "check" else "off"))
    ef_opt("edge_flow_list " + ("on" if elist else "off"))
    ef_opt("edge_keep_ids " + ("on" if ids else "off"))
    ef_opt("edge_empty_free " + ("on" if empty else "off"))
    if dead is not None:
        ef_opt("edge_flow_dead " + ("on" if dead else "off"))
    if flush_even is not None:
        ef_opt("edge_flow_flush_even " + ("on" if flush_even else "off"))
    EdgeBelt.uid = 56000
    belts = [(cls or (EdgeLoader if loader else EdgeBelt))(EF_X, EF_Y, 300)]
    if two:
        belts.append(EdgeBelt(EF_X, EF_Y + apart, 300))
    belts[0].go = list(go if go is not None else EF_GO)
    if two:
        belts[1].go = [(t + 1, k) for t, k in belts[0].go]
    h = {**EF_HELLO, **(extra or {})}
    send({**h, "w": 0})
    send({"t": "focus", "x": fixed(EF_X), "y": fixed(EF_Y), "r": 48, **({"vr": vr} if vr else {})})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    if level is not None:
        send({"t": "rate", "l": level})
    if keep is not None:
        ef_opt("edge_keep %d" % keep)
    mp_was = F.multiplayer
    if pin is not None:
        F.multiplayer = True
        send({**EF_HELLO, "sid": "edge-other", "w": 0}, port=CLIENT_PORT + 44)
        send({"t": "focus", "x": fixed(EF_X + 2), "y": fixed(EF_Y + 2), "r": 48}, port=CLIENT_PORT + 44)
        send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=CLIENT_PORT + 44)
    bsm = g.package.loaded["scripts.belt_sim"]
    c0 = {k: int(bsm.counts[k] or 0) for k in EF_COUNTS}
    t_start = int(g.game.tick)
    lists0 = int(F.detailed_reads or 0)
    reads, walls, recs = [], [], []
    for step in range(n):
        now = int(g.game.tick) + 1
        for bt in belts:
            bt.step(now - t_start)
        if now % 100 == 0:
            send(h)
            if pin is not None:
                send({**EF_HELLO, "sid": "edge-other"}, port=CLIENT_PORT + 44)
        if pin is not None:
            lua.execute("storage.f3d_gov = { p = %d, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                        "last_rep = game.tick, since = game.tick }" % pin)
        tick(1)
        t = int(g.game.tick)
        if pin is not None:
            msgs = [m for item in F.take_sent().values() if int(item[1]) == CLIENT_PORT
                    for m in protocol.split_datagram(sent_data(item))]
        else:
            msgs = take()
        for m in of_type(msgs, "ef"):
            l, v = m["l"], [0, 0, 0, 0]
            for i in range(0, len(l), 4):
                # (a `z` client's records are delta-coded, each against the one before in the part)
                v = [v[j] + int(l[i + j]) for j in range(4)] if m.get("z") == 1 else [int(x) for x in l[i:i + 4]]
                recs.append((t, v))
        for m in of_type(msgs, "bs"):
            sl, i = m.get("sl", []), 0
            while i + 2 < len(sl):
                cnt = sl[i + 2]
                reads.append((t, sl[i], sl[i + 1], tuple(sl[i + 3 + 4 * j] for j in range(cnt))))
                i += 3 + 4 * cnt
            ew = m.get("ew", [])
            for i in range(0, len(ew), 4):
                walls.append((t, tuple(ew[i:i + 4])))
    counts = {k: int(bsm.counts[k] or 0) - c0[k] for k in EF_COUNTS}
    if pin is not None:
        send({"t": "bye"}, port=CLIENT_PORT + 44)
        tick(1)
        F.take_sent()
        F.multiplayer = mp_was
    # (ticks of the scene are relative to t_start: the records' ticks made relative too)
    recs = [(t - t_start, [r[0], r[1] - t_start if r[1] > 0 else r[1], r[2], r[3]]) for t, r in recs]
    return {"reads": reads, "walls": walls, "recs": recs, "counts": counts, "belts": belts, "t_start": t_start,
            "lists": int(F.detailed_reads or 0) - lists0}


# Bursts (scene tick, ticks): 2-4 ticks inside one 6-tick update, at every phase of it; a 10-tick one; a 90-tick flow.
EF_GO = [(101, 2), (140, 3), (175, 4), (213, 2), (250, 3), (287, 4), (330, 10), (420, 90), (560, 3)]

ef_off = ef_scene(False)
key0 = ef_off["belts"][0].key()
check(len(ef_off["belts"][0].runs) == len(EF_GO), f"edge flow: the scene let its bursts go ({len(ef_off['belts'][0].runs)})")
check(ef_off["recs"] == [], "edge flow: switch off, no ef record")
check(any(w[1][0] == key0 for w in ef_off["walls"]) or any(r[1] == key0 for r in ef_off["reads"]),
      "edge flow: the lane leads out of the square (its walls or reads are sent)")

# 1. A plain client, the switch on; an `ef` client, the switch off: nothing changes.
ef_plain = ef_scene(True)
check(ef_plain["reads"] == ef_off["reads"] and ef_plain["walls"] == ef_off["walls"] and ef_plain["recs"] == [],
      f"edge flow: switch on, a plain client (no ef): the same reads and walls, no ef ({len(ef_plain['reads'])} reads)")
check(ef_plain["counts"]["ef_samples"] == 0, "edge flow: ... and no lane sampled")
ef_cap0 = ef_scene(False, {"ef": 1})
check(ef_cap0["reads"] == ef_off["reads"] and ef_cap0["walls"] == ef_off["walls"] and ef_cap0["recs"] == [],
      "edge flow: switch off, a client saying ef: the same reads and walls, no ef")

# 2. An `ef` client, the switch on (edge_flow_open 6: the first version, open at 6 ticks, flushed every 4).
ef_on = ef_scene(True, {"ef": 1}, opn=6)
check(ef_on["reads"] == ef_off["reads"] and ef_on["walls"] == ef_off["walls"],
      "edge flow: switch on, an ef client: the reads and walls are unchanged (only ef added)")
mine = [r for _, r in ef_on["recs"] if r[0] == key0]
closed = [(r[1], r[2], r[3]) for r in mine if r[2] >= 0]
want = [(t0, 65, k) for t0, k in EF_GO if k < 60]
check(closed == want, f"edge flow: one closed record a burst, start = its first tick, distance 1 + 64, ticks its own: {closed} vs {want}")
opens = [(r[1], r[3]) for r in mine if r[2] == -1]
check(opens == [(330, 6), (420, 6)], f"edge flow: the 10-tick run and the flow sent open at 6 ticks: {opens}")
flows = [(r[1], r[3]) for r in mine if r[2] == -2]
check((420, 60) in flows, f"edge flow: the 90-tick flow handed back at 60 ticks: {flows}")
lat = [t - r[1] - r[3] for t, r in ef_on["recs"] if r[0] == key0 and r[2] >= 0]
check(lat and max(lat) <= 6, f"edge flow: closed records go within 6 ticks of the run's end (late by {lat})")
check(ef_on["counts"]["ef_runs"] == len(want) and ef_on["counts"]["ef_bytes"] > 0,
      f"edge flow: counted ({ef_on['counts']})")
# the walls alone (6-tick updates) can't place a 2-4 tick burst: at most one wall per update
short = [(t0, k) for t0, k in EF_GO if k <= 4]
check(all(k < 6 for _, k in short), "edge flow: the short bursts are each inside one update")

# 2b. The default, edge_flow_open 1: every run sent open on its first tick and flushed at once (the client's drawing
# is ~14 ticks behind: a run told after its end + the flush was drawn late), its closed record the tick after it ends.
ef_now = ef_scene(True, {"ef": 1})
mine1 = [(t, r) for t, r in ef_now["recs"] if r[0] == key0]
opens1 = [(r[1], r[3]) for _, r in mine1 if r[2] == -1]
check(opens1 == [(t0, 1) for t0, _ in EF_GO], f"edge flow, open 1: every run sent open at its first tick: {opens1}")
lat_o = [t - r[1] for t, r in mine1 if r[2] == -1]
lat_c = [t - r[1] - r[3] for t, r in mine1 if r[2] >= 0]
check(lat_o and max(lat_o) <= 1 and lat_c and max(lat_c) <= 1,
      f"edge flow, open 1: opens and closed records sent the tick they are known (late by {lat_o}, {lat_c})")
closed1 = [(r[1], r[2], r[3]) for _, r in mine1 if r[2] >= 0]
check(closed1 == want, f"edge flow, open 1: the same closed runs ({closed1})")
check(ef_now["reads"] == ef_off["reads"] and ef_now["walls"] == ef_off["walls"], "edge flow, open 1: reads and walls unchanged")

# 3. The pressure at 6, edge_keep 0 (as before it): no runs sent, handed back once.
ef_hot = ef_scene(True, {"ef": 1}, pin=6, keep=0)
runs_hot = [r for _, r in ef_hot["recs"] if r[2] >= 0 or r[2] == -1]
check(runs_hot == [] and ef_hot["counts"]["ef_samples"] == 0,
      f"edge flow: governor pressure 6: no lane sampled, no run sent ({runs_hot[:3]}, {ef_hot['counts']})")
ef_warm = ef_scene(True, {"ef": 1}, pin=5)
check(len([r for _, r in ef_warm["recs"] if r[2] >= 0]) == len(want), "edge flow: pressure 5: every run sent")

# 3b. (edge_keep) Rate levels 2 and 3 (call_pace) stopped the runs too. The client then went by its reads, took a full line
# that creeps for one that runs, and a hole opened in the middle of the view. With edge_keep (on: 128 lanes) every run is
# sent at every level and at that pressure; 0 = as before.
for lv in (2, 3):
    ef_cut = ef_scene(True, {"ef": 1}, level=lv, keep=0)
    check(ef_cut["recs"] == [] and ef_cut["counts"]["ef_samples"] == 0, f"edge flow, edge_keep 0: rate level {lv}: no run sent ({ef_cut['counts']})")
check(int(ef_opts.OPTIONS["edge_keep"]) == 128, "edge_keep: 128 lanes by default")
for what, kept in (("rate level 2", ef_scene(True, {"ef": 1}, level=2)), ("rate level 3", ef_scene(True, {"ef": 1}, level=3)),
                   ("governor pressure 6", ef_scene(True, {"ef": 1}, pin=6))):
    kept_closed = [(r[1], r[2], r[3]) for _, r in kept["recs"] if r[0] == kept["belts"][0].key() and r[2] >= 0]
    check(kept_closed == want, f"edge_keep: {what}: the same closed runs as at level 0 ({kept_closed})")
# (edge_keep_ids) The runs go by the front's place: a hand's take or a side-load at the end counts as the belt moving. So a kept
# lane's end items are still checked at levels 2 and 3 and its wall names the front item; off, and at level 0, neither is done
# while the lane's runs are sent.
def ef_ids(level, ids):
    r = ef_scene(True, {"ef": 1}, level=level, ids=ids, lean=True)
    return [w[1] for w in r["walls"] if w[1][0] == r["belts"][0].key()], [(x[1], x[2], x[3]) for _, x in r["recs"] if x[2] >= 0]
for lv in (2, 3):
    ids_on, ids_off = ef_ids(lv, True), ef_ids(lv, False)
    check(len(ids_on[0]) > len(ids_off[0]) and all(w[2] > 0 for w in ids_on[0]),
          f"edge_keep_ids: rate level {lv}: the kept lane's wall names its front item ({len(ids_on[0])} walls, off {len(ids_off[0])})")
    check(ids_on[1] == ids_off[1] and len(ids_on[1]) > 3, f"edge_keep_ids: rate level {lv}: the same runs as without it")
check(ef_ids(0, True) == ef_ids(0, False), "edge_keep_ids: nothing changes at level 0")
# (edge_empty_free) A lane that runs empty hasn't stopped: its run is handed back as free. As a closed run (before; and still at a
# loader, which takes in bursts) it had the client hold the lane, and the next items belts away with it.
class EdgeDrainLoader(EdgeDrain, EdgeLoader):
    __init__ = EdgeLoader.__init__
for what, cls, empty, freed in (("a belt", EdgeDrain, True, True), ("a belt, off", EdgeDrain, False, False), ("a loader", EdgeDrainLoader, True, False)):
    r = ef_scene(True, {"ef": 1}, level=3, lean=True, n=400, go=[(101, 1), (200, 1), (260, 1)], cls=cls, empty=empty, dead=True)
    last = {}
    for _, x in r["recs"]:
        if x[2] != -1:
            last[x[1]] = x[2]
    ends = [last[k] for k in sorted(last)]
    check(len(ends) >= 3 and all((d == -2) == freed for d in ends) and (r["counts"]["ef_emptied"] > 0) == freed,
          f"edge_empty_free: {what} that runs empty is {'handed back free' if freed else 'a closed run, as before'} ({ends}, {r['counts']['ef_emptied']})")
ef_one = ef_scene(True, {"ef": 1}, level=3, two=True, keep=1)
check(len({r[0] for _, r in ef_one["recs"] if r[2] >= 0}) == 1, "edge_keep 1: rate level 3: runs of one lane only")
# (Which one: the lane along the view's own rows, though the other, 14 tiles south of the character and past a view of 12, moved last.)
ef_show = ef_scene(True, {"ef": 1}, level=3, two=True, keep=1, vr=12, apart=14)
check({r[0] for _, r in ef_show["recs"] if r[2] >= 0} == {ef_show["belts"][0].key()},
      f"edge_keep 1: the lane that shows is the one reported ({ {r[0] for _, r in ef_show['recs'] if r[2] >= 0} }, {ef_show['belts'][0].key()})")
# (A lane the watch reaches seldom, as those off screen are from level 1 on, is kept while it leads out.)
ef_seld = g.storage.f3d.bs
ef_seld_key = ef_one["belts"][0].key()
send({"t": "rate", "l": 1})
for keep, there in (("default", True), ("0", False)):
    ef_opt("edge_keep " + keep)
    ef_seld.ef.lanes[ef_seld_key][3] = int(g.game.tick) - 61
    g.package.loaded["scripts.belt_sim_edge"].tick(ef_seld)
    check((ef_seld.ef.lanes[ef_seld_key] is not None) == there, f"edge_keep {keep}: a lane not checked for 61 ticks is {'kept' if there else 'forgotten, as before'}")
ef_opt("edge_keep default")

# 4. edge_flow_cap 1 with two lanes leading out: one sampled.
ef_capped = ef_scene(True, {"ef": 1}, cap=1, two=True)
keys = {r[0] for _, r in ef_capped["recs"] if r[2] >= 0}
check(len(keys) == 1, f"edge flow: edge_flow_cap 1: runs of one lane only ({keys})")
ef_both = ef_scene(True, {"ef": 1}, two=True)
keys2 = {r[0] for _, r in ef_both["recs"] if r[2] >= 0}
check(len(keys2) == 2, f"edge flow: no cap: both lanes' runs ({keys2})")

# 4b. edge_flow_list: only the lanes with something to sample gone over between the whole passes. The same records at
# the same ticks, with and without the cap and the lean rules, in far fewer whole passes.
for ls_name, ls_kw in (("plain", {}), ("two lanes", {"two": True}), ("cap 1", {"two": True, "cap": 1}), ("lean", {"two": True, "lean": True})):
    ls_off = ef_scene(True, {"ef": 1}, elist=False, **ls_kw)
    ls_on = ef_scene(True, {"ef": 1}, **ls_kw)
    check(len(ls_off["recs"]) > 10 and ls_on["recs"] == ls_off["recs"] and ls_on["reads"] == ls_off["reads"]
          and ls_on["walls"] == ls_off["walls"],
          f"edge_flow_list, {ls_name}: the same records, reads and walls ({len(ls_on['recs'])} vs {len(ls_off['recs'])} records)")
    check(ls_on["counts"]["ef_samples"] == ls_off["counts"]["ef_samples"], f"edge_flow_list, {ls_name}: the same lanes sampled")
    check(ls_off["counts"]["ef_all"] > 600 and ls_on["counts"]["ef_all"] < ls_off["counts"]["ef_all"] / 2,
          f"edge_flow_list, {ls_name}: whole passes {ls_off['counts']['ef_all']} -> {ls_on['counts']['ef_all']}")

# 4c. id_handles: a packed lane's ends asked of their own stacks: the bursts move it on a whole gap between two checks (the
# same count and places, other items), so a missed one would leave out a wall. The same reads and walls, a fraction of the lists.
ih = {v: ef_scene(True, {"ef": 1}, two=True, lean=True, idh=v) for v in ("off", "on", "check")}
for v in ("on", "check"):
    check(len(ih["off"]["walls"]) + len(ih["off"]["reads"]) > 10 and all(ih[v][k] == ih["off"][k] for k in ("reads", "walls", "recs")),
          f"id_handles {v}: the same reads, walls and records ({len(ih[v]['walls'])} vs {len(ih['off']['walls'])} walls)")
    check(ih[v]["counts"]["identity"] == ih["off"]["counts"]["identity"], f"id_handles {v}: as many checks by ids")
check(ih["off"]["counts"]["idh_kept"] == 0 and ih["check"]["counts"]["idh_kept"] > 50 and ih["check"]["counts"]["idh_wrong"] == 0,
      f"id_handles: no answer other than the list's ({ih['check']['counts']})")
# (The scene reads lists too, to move its items: only the difference is the bridge's.)
check(ih["off"]["lists"] - ih["on"]["lists"] >= ih["on"]["counts"]["idh_kept"] * 0.9 > 45, f"id_handles: lists read {ih['off']['lists']} -> {ih['on']['lists']}")

# 5. A `z` client: the records delta-coded, the same runs.
ef_z = ef_scene(True, {"ef": 1, "z": 1})
closed_z = [(r[1], r[2], r[3]) for _, r in ef_z["recs"] if r[0] == ef_z["belts"][0].key() and r[2] >= 0]
check(closed_z == want, f"edge flow: a z client: the same closed runs ({closed_z})")

# 6. Two peers: the joiner's storage stays the host's (slice 16's way, as slice 47), an ef client and a plain one.
fresh_world()
ef_lane_lua = lua.eval(EF_LANE_SRC)
ef_raw_next, ef_raw_pairs = g.next, g.pairs
ef_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(ef_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
ef_control = str(MOD / "control.lua")
ef_a = g.F_load_peer(ef_control)
ef_handlers0 = F.handlers
F.handlers = ef_a.handlers
ef_a.on_load()
ef_mp_was = F.multiplayer
F.multiplayer = True
ef_port2 = CLIENT_PORT + 45
ef_h1 = {**EF_HELLO, "sid": "edge-one", "ef": 1}
ef_h2 = {**EF_HELLO, "sid": "edge-two"}
ef_peers = [ef_a]


def ef_all(fn):
    if len(ef_peers) == 1:
        fn()
        return
    for p in ef_peers:
        g.storage = p.storage
        fn()
        p.storage = g.storage
    g.storage = ef_peers[0].storage


def ef_pkt(msg, port=CLIENT_PORT):
    if len(ef_peers) == 1:
        send(msg) if port == CLIENT_PORT else send(msg, port=port)
    else:
        g.F_two_packet(ef_peers[0], ef_peers[1], json.dumps(msg), port)


send({"t": "bye"})
tick(1)
take()
ef_all(lambda: ef_opt("edge_flow on"))
send({**ef_h1, "w": 0})
send({"t": "focus", "x": fixed(EF_X), "y": fixed(EF_Y), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
send({**ef_h2, "w": 0}, port=ef_port2)
send({"t": "focus", "x": fixed(EF_X + 2), "y": fixed(EF_Y + 2), "r": 48}, port=ef_port2)
send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=ef_port2)
EdgeBelt.uid = 56000
ef_belt = EdgeBelt(EF_X, EF_Y, 300)
ef_belt.go = [(t + 40, k) for t, k in EF_GO]
ef_t0 = int(g.game.tick)
ef_first, ef_what, ef_pin = None, "before the joiner", None
for step in range(760):
    now = int(g.game.tick) + 1
    if step == 60:
        F.take_sent()
        ef_b = g.F_load_peer(ef_control)
        ef_a.storage = g.storage
        ef_b.storage = g.F_deep_copy(g.storage)
        ef_b.on_load()
        ef_peers.append(ef_b)
        ef_what = "running"
    elif step == 300:
        ef_what = "the pressure high (handed back)"
        ef_all(lambda: ef_opt("edge_keep 0"))
        ef_pin = 7
    elif step == 380:
        ef_what = "the pressure low again"
        ef_all(lambda: ef_opt("edge_keep default"))
        ef_pin = 1
    elif step == 600:
        ef_what = "edge_flow off"
        ef_pin = None
        ef_all(lambda: ef_opt("edge_flow off"))
    elif step == 680:
        ef_what = "edge_flow on again"
        ef_all(lambda: ef_opt("edge_flow on"))
    if ef_pin is not None:
        ef_all(lambda: lua.execute("storage.f3d_gov = { p = %d, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, "
                                   "last_rep = game.tick, since = game.tick }" % ef_pin))
    ef_belt.step(now - ef_t0)
    if now % 100 == 0:
        ef_pkt(ef_h1)
        ef_pkt(ef_h2, ef_port2)
    if len(ef_peers) == 1:
        tick(1)
    else:
        g.F_two_tick(ef_peers[0], ef_peers[1])
        if step % 5 == 4 or step == 759:
            a_text, b_text = g.F_flatten(ef_a.storage), g.F_flatten(ef_b.storage)
            if a_text != b_text:
                a_l, b_l = set(a_text.split("\n")), set(b_text.split("\n"))
                ef_first = (f"during '{ef_what}', tick {int(g.game.tick)}: only in the host {sorted(a_l - b_l)[:6]}; "
                            f"only in the joiner {sorted(b_l - a_l)[:6]}")
                break
F.take_sent()
check(ef_first is None, f"two peers, edge flow: a joiner's storage stays identical to the host's with edge_flow on, an ef client and "
      f"a plain one, the pressure high and low, the switch off and on: {ef_first}")
ef_n = [int(p.loaded["scripts.belt_sim"].counts.ef_samples or 0) for p in (ef_a, ef_b)]
check(min(ef_n) >= 100, f"two peers, edge flow: both peers sampled the lane ({ef_n})")
g.F_two_packet(ef_a, ef_b, json.dumps({"t": "bye"}), ef_port2)
g.F_two_tick(ef_a, ef_b)
F.take_sent()
ef_peers[:] = [ef_a]
g.storage = ef_a.storage
F.handlers = ef_handlers0
g.next, g.pairs = ef_raw_next, ef_raw_pairs
F.on_load()
for name in ("edge_flow", "edge_flow_cap", "edge_flow_open"):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": name + " default"}))
tick(2)
F.multiplayer = ef_mp_was
F.take_sent()

# 5. (edge_flow_dead) a lane of a loader with nothing after it (a sink loader, belt truth station E's fast row) is not a
# lane leading out as the bridge counted them: no runs. With the key on it is one: its bursts are runs as a belt's.
ef_ld_off = ef_scene(True, {"ef": 1}, loader=True, dead=False)
key_l = ef_ld_off["belts"][0].key()
check([r for _, r in ef_ld_off["recs"] if r[0] == key_l] == [], "edge flow, dead end loader, edge_flow_dead off: no run of the loader lane (as before)")
ef_ld_on = ef_scene(True, {"ef": 1}, loader=True, dead=True)
mine_l = [r for _, r in ef_ld_on["recs"] if r[0] == key_l]
closed_l = [(r[1], r[2], r[3]) for r in mine_l if r[2] >= 0]
# (the 90-tick flow of the scene cannot run on a loader's two items: it is a short run there, 420)
want_l = [w for w in want if w[0] != 420]
check([c for c in closed_l if c[0] != 420] == want_l and any(c[0] == 420 for c in closed_l),
      f"edge flow, dead end loader, edge_flow_dead on: one closed run a burst: {closed_l} vs {want_l}")
ef_ld_plain = ef_scene(True, loader=True, dead=True)
check(ef_ld_plain["recs"] == [], "edge flow, dead end loader, edge_flow_dead on, a plain client: no ef")
ef_ld_belt = ef_scene(True, {"ef": 1}, dead=True)
check(ef_ld_belt["reads"] == ef_on["reads"] or ef_ld_belt["recs"] == ef_now["recs"], "edge flow, edge_flow_dead on: a belt leading out is as before")

# 7. Lean mode (defaults: edge_flow_lean on, edge_watch_lean on, edge_flow_cap 128, edge_flow_late 300):
#    - edge_flow_lean skips sample() on empty standing lanes (before bursts start at tick 101 -> far fewer ef_samples)
#    - edge_watch_lean suppresses redundant ew and forced identity_edge when edge.owns() holds, while keeping sl when came
#    - owns() returns true when active and false when shed / capped / FLOW / stale
#    - sorted-key determinism in belt_sim_edge.M.tick: two peers with opposite pairs() key order keep identical ef.q
ef_lean = ef_scene(True, {"ef": 1}, lean=True)
check(ef_lean["counts"]["ef_samples"] < ef_now["counts"]["ef_samples"],
      f"edge_flow_lean: skips samples when empty/FLOW ({ef_lean['counts']['ef_samples']} vs {ef_now['counts']['ef_samples']})")
check(len(ef_lean["walls"]) < len(ef_now["walls"]),
      f"edge_watch_lean: suppresses redundant ew on edge_owned lanes ({len(ef_lean['walls'])} vs {len(ef_now['walls'])})")
lean_closed = [(r[1], r[2], r[3]) for _, r in ef_lean["recs"] if r[0] == ef_lean["belts"][0].key() and r[2] >= 0]
check(lean_closed[-5:] == want[-5:], f"edge_flow_lean: emits closed runs cleanly once awake ({lean_closed} vs {want})")
ef_lean_grace = ef_scene(True, {"ef": 1}, n=160, go=[(20, 2), (50, 3)], lean=True)
grace_closed = [(r[1], r[2], r[3]) for _, r in ef_lean_grace["recs"] if r[0] == ef_lean_grace["belts"][0].key() and r[2] >= 0]
check(grace_closed == [(20, 65, 2), (50, 65, 3)], f"edge_flow_lean: bursts inside GRACE emit exact closed runs ({grace_closed})")
# Verify M.owns() reflects unowned standing lane vs active run-owned vs idle timeout/shed.
fresh_world()
ef_edge_mod = g.package.loaded["scripts.belt_sim_edge"]
ef_lane_lua = lua.eval(EF_LANE_SRC)
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
ef_opt("edge_flow default")
ef_opt("edge_flow_lean on")
ef_opt("edge_watch_lean on")
ef_opt("edge_flow_cap 128")
ef_opt("edge_flow_late 40")
EdgeBelt.uid = 56900
ob1 = EdgeBelt(EF_X, EF_Y + 20, 300)
send({**EF_HELLO, "ef": 1, "w": 0})
send({"t": "focus", "x": fixed(EF_X), "y": fixed(EF_Y + 20), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
for _ in range(12):
    tick(1)
    F.take_sent()
check(bool(ef_edge_mod.owns(g.storage.f3d.bs, ob1.key())) is False,
      "edge.owns: unowned standing lane returns false before any ef run")
F.take_from_belt(ob1.a, 1, int(ef_lane_lua(ob1.a, 1)[1][1]))
for _ in range(8):
    tick(1)
    F.take_sent()
check(bool(ef_edge_mod.owns(g.storage.f3d.bs, ob1.key())) is True,
      "edge.owns: active non-flowing edge lane returns true once a run is sent")
for _ in range(50):
    tick(1)
    F.take_sent()
check(bool(ef_edge_mod.owns(g.storage.f3d.bs, ob1.key())) is False,
      "edge.owns: idle lane past edge_flow_late is no longer owned")
F.take_from_belt(ob1.a, 1, int(ef_lane_lua(ob1.a, 1)[1][1]))
for _ in range(10):
    tick(1)
    F.take_sent()
F.take_from_belt(ob1.a, 1, int(ef_lane_lua(ob1.a, 1)[1][1]))
for _ in range(6):
    tick(1)
    F.take_sent()
check(bool(ef_edge_mod.owns(g.storage.f3d.bs, ob1.key())) is True,
      "edge.owns: re-armed on new burst after idle")
ob_mp_was = F.multiplayer
F.multiplayer = True
ef_opt("edge_keep 0")
send({**EF_HELLO, "sid": "edge-shed", "w": 0}, port=CLIENT_PORT + 46)
send({"t": "focus", "x": fixed(EF_X), "y": fixed(EF_Y + 20), "r": 48}, port=CLIENT_PORT + 46)
send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=CLIENT_PORT + 46)
lua.execute("storage.f3d_gov = { p = 6, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, last_rep = game.tick, since = game.tick }")
tick(1)
F.take_sent()
check(bool(ef_edge_mod.owns(g.storage.f3d.bs, ob1.key())) is False,
      "edge.owns: shed lane returns false")
ef_opt("edge_keep default")
send({"t": "bye"}, port=CLIENT_PORT + 46)
tick(1)
F.take_sent()
F.multiplayer = ob_mp_was
lua.execute("storage.f3d_gov = nil")
# Verify sorted-key determinism even when Lua pairs() iterates ef.lanes in opposite order on host vs joiner.
fresh_world()
ef_handlers2 = F.handlers
ef_lane_lua = lua.eval(EF_LANE_SRC)
ef_raw_next2, ef_raw_pairs2 = g.next, g.pairs
lua.execute(ef_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
lua.execute("""
local asc_pairs = pairs
function F_two_tick_rev(peer_a, peer_b)
  game.tick = game.tick + 1
  local queue = F.destroyed_queue
  F.destroyed_queue = {}
  local function run_peer(p, use_rev)
    storage = p.storage
    if use_rev then
      pairs = function(t)
        local ks = {}
        for k in asc_pairs(t) do ks[#ks + 1] = k end
        table.sort(ks, function(a, b) return tostring(a) > tostring(b) end)
        local i = 0
        return function()
          i = i + 1
          local k = ks[i]
          if k ~= nil then return k, t[k] end
        end
      end
    else
      pairs = asc_pairs
    end
    local h_des = p.handlers[defines.events.on_object_destroyed]
    if h_des then
      for _, n in ipairs(queue) do
        h_des({ name = defines.events.on_object_destroyed, tick = game.tick, registration_number = n, useful_id = 0, type = 1 })
      end
    end
    local h_tick = p.handlers[defines.events.on_tick]
    if h_tick then h_tick({ name = defines.events.on_tick, tick = game.tick }) end
    pairs = asc_pairs
    p.storage = storage
  end
  run_peer(peer_a, false)
  run_peer(peer_b, true)
  storage = peer_a.storage
end
""")
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 4})
ef_pa = g.F_load_peer(ef_control)
F.handlers = ef_pa.handlers
ef_pa.on_load()
send({"t": "bye"})
tick(1)
take()
ef_opt("edge_flow on")
ef_opt("edge_flow_lean on")
ef_opt("edge_watch_lean on")
send({**EF_HELLO, "sid": "ef-det", "ef": 1, "w": 0})
send({"t": "focus", "x": fixed(EF_X), "y": fixed(EF_Y), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
EdgeBelt.uid = 56800
det_b1 = EdgeBelt(EF_X, EF_Y, 300)
det_b2 = EdgeBelt(EF_X, EF_Y + 4, 300)
det_b1.go = [(30, 3), (80, 90)]
det_b2.go = [(30, 3), (80, 90)]
det_t0 = int(g.game.tick)
for _ in range(25):
    det_b1.step(int(g.game.tick) + 1 - det_t0)
    det_b2.step(int(g.game.tick) + 1 - det_t0)
    tick(1)
F.take_sent()
ef_pb = g.F_load_peer(ef_control)
ef_pa.storage = g.storage
ef_pb.storage = g.F_deep_copy(g.storage)
ef_pb.on_load()
ef_det_diff = None
for step in range(180):
    now = int(g.game.tick) + 1
    det_b1.step(now - det_t0)
    det_b2.step(now - det_t0)
    g.F_two_tick_rev(ef_pa, ef_pb)
    if step % 10 == 9:
        ta = g.F_flatten(ef_pa.storage.f3d.bs.ef)
        tb = g.F_flatten(ef_pb.storage.f3d.bs.ef)
        if ta != tb:
            ef_det_diff = f"tick {now}: ef mismatch between peers"
            break
F.take_sent()
check(ef_det_diff is None, f"edge_flow sorted-key determinism: two peers with multi-lane ef.q stay identical ({ef_det_diff})")
g.storage = ef_pa.storage
F.handlers = ef_handlers2
g.next, g.pairs = ef_raw_next2, ef_raw_pairs2
F.on_load()
for name in ("edge_flow", "edge_flow_cap", "edge_flow_open", "edge_flow_dead", "edge_flow_lean", "edge_flow_late", "edge_flow_flush_even", "edge_watch_lean"):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": name + " default"}))
tick(2)
F.take_sent()

# 8. edge_flow_flush_even: default on batches odd-tick opens until the even tick; off flushes on odd ticks too.
ef_fe_on = ef_scene(True, {"ef": 1}, n=170, go=[(101, 2), (140, 3)], lean=False, flush_even=True)
ef_fe_off = ef_scene(True, {"ef": 1}, n=170, go=[(101, 2), (140, 3)], lean=False, flush_even=False)
fe_key = ef_fe_on["belts"][0].key()
odd_starts = [t0 for t0 in (101, 140) if (ef_fe_on["t_start"] + t0) % 2 == 1]
check(len(odd_starts) == 1, f"edge_flow_flush_even: one burst starts on an odd game.tick ({odd_starts})")
t_odd = odd_starts[0]
on_open = [(t, r[1]) for t, r in ef_fe_on["recs"] if r[0] == fe_key and r[2] == -1 and r[1] == t_odd]
off_open = [(t, r[1]) for t, r in ef_fe_off["recs"] if r[0] == ef_fe_off["belts"][0].key() and r[2] == -1 and r[1] == t_odd]
check(on_open == [(t_odd + 1, t_odd)],
      f"edge_flow_flush_even on: odd-tick open batched until even tick ({on_open}, t_odd={t_odd})")
check(off_open == [(t_odd, t_odd)],
      f"edge_flow_flush_even off: odd-tick open flushed immediately on odd tick ({off_open}, t_odd={t_odd})")
check(all((ef_fe_on["t_start"] + t) % 2 == 0 for t, r in ef_fe_on["recs"] if r[0] == fe_key),
      f"edge_flow_flush_even on: all ef records flushed on even game.ticks ({[(ef_fe_on['t_start'] + t, r) for t, r in ef_fe_on['recs'] if r[0] == fe_key]})")
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "edge_flow_flush_even default"}))

# 9. cert_v2 never starves END_SINK / b.ef.lanes FLOW -> note_still handback recovery.
fresh_world()
ef_lane_lua = lua.eval(EF_LANE_SRC)
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
for o in ("edge_flow on", "edge_flow_lean on", "edge_watch_lean on", "edge_flow_dead on",
          "cert_reads on", "cert_v2 on", "cert_confirm 6", "cert_ceil default"):
    ef_opt(o)
EdgeBelt.uid = 56950
cv_sink = EdgeLoader(EF_X, EF_Y + 30, 300)
cv_edge = EdgeBelt(EF_X, EF_Y + 34, 300)
# Schedule a short burst + 72-tick continuous flow on cv_edge (enters FLOW -> -2 handback), stop past SEEN_MAX (60t), then a 3-tick burst.
cv_sink.go = [(20, 3), (140, 3)]
cv_edge.go = [(20, 72), (140, 3)]
cv_hello = {**EF_HELLO, "ef": 1, "cr": 1, "sp": 1, "spl": 1, "w": 0}
send(cv_hello)
send({"t": "focus", "x": fixed(EF_X), "y": fixed(EF_Y + 32), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
tick(6)
take()
cv_t0 = int(g.game.tick)
cv_recs = []
cv_flow_seen = False
cv_rearmed = False
for step in range(180):
    now = int(g.game.tick) + 1
    cv_sink.step(now - cv_t0)
    cv_edge.step(now - cv_t0)
    if now % 60 == 0:
        send({**cv_hello, "w": 1})
    if step == 95:
        # Force high certainty (cov=1, score=950) on both units right as FLOW stops to verify skip_watch never blinds them!
        lua.eval("""function(u1, u2)
          local b = storage.f3d.bs; local cert = b and b.cert
          if not cert then return end
          for _, u in ipairs({u1, u2}) do
            local s = cert.sub[-u]
            if s then s.cov = 1; s.score = 950; s.fail_streak = 0; s.dirty_t = 0; s.pend_t = nil end
          end
        end""")(int(cv_sink.a.unit_number), int(cv_edge.a.unit_number))
    tick(1)
    t = int(g.game.tick)
    for m in of_type(take(), "ef"):
        l, v = m["l"], [0, 0, 0, 0]
        for i in range(0, len(l), 4):
            v = [v[j] + int(l[i + j]) for j in range(4)] if m.get("z") == 1 else [int(x) for x in l[i:i + 4]]
            cv_recs.append((t - cv_t0, v))
    st_flow = lua.eval("""function(k2)
      local ef = storage.f3d.bs and storage.f3d.bs.ef
      local r2 = ef and ef.lanes and ef.lanes[k2]
      return r2 ~= nil and r2[13] == true
    end""")(cv_edge.key())
    if step < 95 and st_flow:
        cv_flow_seen = True
    if 95 <= step < 140 and not st_flow:
        cv_rearmed = True

sink_closed_after = [r for _, r in cv_recs if r[0] == cv_sink.key() and r[2] >= 0 and r[1] - cv_t0 >= 140]
edge_closed_after = [r for _, r in cv_recs if r[0] == cv_edge.key() and r[2] >= 0 and r[1] - cv_t0 >= 140]
check(cv_flow_seen and cv_rearmed,
      f"cert_v2 + edge_flow_lean: FLOW entered and note_still re-armed without starvation (flow={cv_flow_seen}, rearmed={cv_rearmed})")
check(len(sink_closed_after) == 1 and sink_closed_after[0][3] == 3
      and len(edge_closed_after) == 1 and edge_closed_after[0][3] == 3,
      f"cert_v2 + END_SINK / r_edges emit post-FLOW burst cleanly: sink={sink_closed_after}, edge={edge_closed_after}")
for name in ("edge_flow", "edge_flow_lean", "edge_watch_lean", "edge_flow_dead", "cert_reads", "cert_v2", "cert_confirm", "cert_ceil"):
    ef_opt(name + " default")

# 10. edge_heartbeat (default on): 12-tick contiguous segment-closing heartbeats + LONG=60 handback on sustained flows,
#     while short bursts (< 12t) stay identical.
check(ef_opts.OPTIONS["edge_heartbeat"] is True, "edge_heartbeat default is True")
ef_hb = ef_scene(True, {"ef": 1}, opn=6, hb=True)
mine_hb = [r for _, r in ef_hb["recs"] if r[0] == key0]
hb_closed = [(r[1], r[2], r[3]) for r in mine_hb if r[2] >= 0]
hb_short = [c for c in hb_closed if c[0] < 420 or c[0] >= 560]
hb_flow_segs = [(r[1], r[3]) for r in mine_hb if r[2] >= 0 and 420 <= r[1] < 468]
hb_flows = [(r[1], r[3]) for r in mine_hb if r[2] == -2]
check(hb_short == want, f"edge_heartbeat on: short bursts unchanged ({hb_short} vs {want})")
check(hb_flow_segs == [(420, 12), (432, 12), (444, 12), (456, 12)],
      f"edge_heartbeat on: 90-tick flow emits contiguous 12t segments ({hb_flow_segs})")
check((468, 12) in hb_flows, f"edge_heartbeat on: LONG=60 handback fires on 5th segment ({hb_flows})")
ef_opt("edge_heartbeat default")
