# --- the drills' schedule (`/f3d-bs sched`, `sched_send`; belt_sim_sched.lua; belt-predict P1 + P2) -----------------
# A drill's rate comes from two reads of its progress; it is then checked once a put, on the first read that can show
# the item (its progress and its drop lane), instead of every update, and its drop belt (only drills putting on it) is
# no longer watched every update. The client is told as before (the put's sl), and with `sched_send` and hello `ss`
# also the schedule (ss), the checks (sv) and the beat (sb). The drills here follow what Factorio 2.1 does (measured,
# belt_sim_sched.lua's header): progress up by its rate every tick, a wrap past 1 carrying the rest, the item on the
# belt at the read after the wrap, a drill whose spot is taken holding its item (status waiting_for_space).

fresh_world()
sc_bs = g.package.loaded["scripts.belt_sim"]
sc_mod = g.package.loaded["scripts.belt_sim_sched"]
sc_opts = g.package.loaded["scripts.belt_sim_options"]
ST = g.defines.entity_status

check(sc_opts.OPTIONS["sched"] is True and sc_opts.OPTIONS["sched_send"] is True
      and sc_opts.OPTIONS["sched_noread"] is True and sc_opts.OPTIONS["sched_observe"] is False
      and sc_opts.OPTIONS["sched_status_lazy"] is True and sc_opts.OPTIONS["sched_world"] is True
      and sc_opts.OPTIONS["sched_mach"] is False,
      "sched defaults: sched/sched_send/sched_noread/sched_status_lazy/sched_world=true, sched_observe/sched_mach=false")


def sc_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
SX, SY = 300.5, 300.5
SCALE = 2 ** 24


class Drill:
    """A drill as the game runs it, stepped before every tick's on_tick (state after the game's update)."""
    uid = 70000

    def __init__(self, x, y, rate=1 / 120, line=2, pos=0.47):
        self.e = spawn("electric-mining-drill", x, y, force="player")
        self.belt = spawn("transport-belt", x, y - 2, force="player", direction=4)
        self.e.drop_position = lua.table_from({"x": x, "y": y - 2 + 0.2})
        self.e.drop_target = self.belt
        self.e.status = ST.working
        self.rate, self.line, self.pos = rate, line, pos
        self.p = 0.0
        self.pending = False
        self.mode = "working"  # working | blocked | off
        self.puts = []
        for ent in (self.belt, self.e):
            F["raise"]("script_raised_built", lua.table_from({"entity": ent}))

    def step(self, now):
        if self.pending:
            if self.mode == "blocked":
                self.e.status = ST.waiting_for_space_in_destination
            else:
                Drill.uid += 1
                F.put_on_belt(self.belt, self.line, "iron-ore", self.pos, Drill.uid)
                self.puts.append((now, Drill.uid))
                self.pending = False
                self.e.status = ST.working
        if self.mode in ("working", "blocked") and not self.pending:
            self.p += self.rate
            if self.p > 1:
                self.p -= 1
                self.pending = True
        elif self.mode == "off":
            self.e.status = getattr(self, "off_status", ST.no_power)
        self.e.mining_progress = self.p


drills = []


def run(n, hello=None, port=None, every=100):
    for _ in range(n):
        now = int(g.game.tick) + 1
        for d in drills:
            d.step(now)
        if hello and now % every == 0:
            send(hello) if port is None else send(hello, port=port)
        tick(1)


def counts():
    c = sc_bs.counts
    return {k: int(c[k] or 0) for k in ("sched_hit", "sched_miss", "sched_checks", "sched_polls_skipped", "sched_arms",
                                       "sched_watch_skipped", "sched_carry", "sched_ss", "sched_sv")}


def sched_of(msgs):
    out = {"ss": [], "sv": [], "sb": []}
    for m in of_type(msgs, "bs"):
        for f, w in (("ss", 11), ("sv", 12), ("sb", 2)):
            flat = m.get(f, [])
            out[f] += [flat[i:i + w] for i in range(0, len(flat), w)]
    return out


def sl_uids(msgs):
    got = set()
    for m in of_type(msgs, "bs"):
        sl, i = m.get("sl", []), 0
        while i < len(sl):
            n = sl[i + 2]
            got |= {sl[i + 3 + 4 * j] for j in range(n)}
            i += 3 + 4 * n
    return got


src_lua = lua.eval("function(u, k) local b = storage.f3d.bs; local e = b and b.src and b.src[u * 8 + k]; "
                   "if not e then return nil end; return {e.s, e.seq, e.rq or 0, e.ln or 0, e.lp or -1, e.kk, e.m and 1 or 0} end")


def src_of(u, k):
    """[state, seq, rq, lane key, line pos, puts since t0, measuring] of source u * 8 + k, or None."""
    t = src_lua(u, k)
    return [t[i] for i in range(1, 8)] if t else None

hello = {"t": "hello", "v": 1, "sid": "sched1", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "spm": 1, "spl": 1}
send({"t": "bye"})
tick(1)
take()
send({**hello, "w": 0})
send({"t": "focus", "x": fixed(SX), "y": fixed(SY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
d1 = Drill(SX, SY)
drills.append(d1)
run(60, hello)
take()

# 1. Off: the drill polled as before, no schedule kept or sent. (sched_world off to test per-client b.src.)
sc_opt("sched_world off")
sc_opt("sched off")
sc_opt("sched_send off")
sc_opt("sched_noread off")
tick(2)
take()
c0 = counts()
run(240, hello)
off_msgs = take()
check(g.storage.f3d.bs.src is None and not any(sched_of(off_msgs).values()) and counts()["sched_polls_skipped"] == c0["sched_polls_skipped"],
      f"sched off: nothing kept or sent, the drill polled: {counts()}")
check(len(sl_uids(off_msgs) & {u for _, u in d1.puts}) >= 1, "sched off: the drill's puts reach the client in sl as before")

# 2. On, a steady drill: one arm, then one check a put, every one a hit; its puts still reach the client in sl.
sc_opt("sched on")
sc_opt("sched_send off")
sc_opt("sched_noread off")
c0 = counts()
puts0 = len(d1.puts)
run(1200, hello)
on_msgs = take()
c1 = counts()
hits, misses = c1["sched_hit"] - c0["sched_hit"], c1["sched_miss"] - c0["sched_miss"]
new_puts = {u for _, u in d1.puts[puts0:]}
check(hits >= 9 and misses == 0, f"sched: a steady drill's puts are all predicted (hits {hits}, misses {misses}, puts {len(new_puts)})")
check(c1["sched_polls_skipped"] > c0["sched_polls_skipped"], "sched: the drill is no longer polled every update")
checks = c1["sched_checks"] - c0["sched_checks"]
# (Its productivity bar, off without productivity, is looked at backed off: at most every 180 ticks.)
check(checks <= len(new_puts) + 1 + 1200 // 180 + 4, f"sched: one check a put (checks {checks}, puts {len(new_puts)})")
check(len(sl_uids(on_msgs) & new_puts) >= len(new_puts) - 1,
      f"sched: every put still reaches the client in sl: {len(sl_uids(on_msgs) & new_puts)} of {len(new_puts)}")
check(not any(sched_of(on_msgs).values()), "sched without sched_send: no ss / sv / sb")
s = src_of(int(d1.e.unit_number), 1)
check(s is not None and s[0] == 0 and s[3] == int(d1.belt.unit_number) * 8 + 2 and abs(s[2] - SCALE / 120) <= 2,
      f"sched: the drill's source running, its lane learned, its rate measured: {s}")
check(c1["sched_watch_skipped"] > c0["sched_watch_skipped"], "sched: the drop belt only drills put on isn't watched every update")

# 3. sched_send: ss with the lane, sv on the 1st, 2nd, 4th ... events, the beat.
sc_opt("sched_send on")
sc_opt("sched_noread off")
send({"t": "bye"})
tick(2)
take()
send({**hello, "sid": "sched2", "w": 0})
send({"t": "focus", "x": fixed(SX), "y": fixed(SY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
hello = {**hello, "sid": "sched2"}
run(2400, hello)
sent = sched_of(take())
sid = int(d1.e.unit_number) * 8 + 1
ss1 = [r for r in sent["ss"] if r[0] == sid]
sv1 = [r for r in sent["sv"] if r[0] == sid]
check(ss1 and ss1[-1][1] == 1 and ss1[-1][2] == int(d1.belt.unit_number) * 8 + 2 and ss1[-1][10] == 0,
      f"sched_send: the drill's ss after a rejoin (with its belt's lm), its lane and state: {ss1[-1:]}")
check(sv1 and all(r[3] == 1 for r in sv1) and 1 <= len(sv1) <= 5, f"sched_send: hits told on the 1st, 2nd, 4th ... 16th: {len(sv1)}")
check(any(r[0] == sid for r in sent["sb"]), "sched_send: the beat [id, seq]")
if sv1 and ss1:
    r = sv1[0]
    pt = g.package.loaded["scripts.belt_sim_sched"].put_tick
    want = [ss1[-1][8] + (k * SCALE - ss1[-1][7]) // ss1[-1][6] + 2 for k in range(1, 40)]
    check(r[2] in want, f"sv: the put's tick is one the ss predicts (client formula): {r[2]} in {want[:4]}...")
bonus = [r for r in sent["ss"] if r[0] == int(d1.e.unit_number) * 8 + 6]
check(bonus and bonus[-1][10] == 3, f"sched: the productivity bar is a source of its own, off without productivity: {bonus[-1:]}")

# 4. Faster after a module: one miss, the rate measured again, hits again.
c0 = counts()
d1.rate = 1 / 75
run(1200, hello)
c1 = counts()
sent = sched_of(take())
check(c1["sched_miss"] - c0["sched_miss"] >= 1 and c1["sched_hit"] - c0["sched_hit"] >= 10,
      f"sched: a module (faster) is a miss, then hits at the new rate: {c1['sched_miss'] - c0['sched_miss']} / {c1['sched_hit'] - c0['sched_hit']}")
s = src_of(int(d1.e.unit_number), 1)
check(s and abs(s[2] - SCALE / 75) < SCALE / 75 * 0.02, f"sched: the new rate measured from the game: {s[2] if s else None} vs {SCALE / 75:.0f}")
miss_sv = [r for r in sent["sv"] if r[0] == sid and r[3] == 0]
check(len(miss_sv) >= 3, f"sched_send: a miss's sv sent again in two more updates: {len(miss_sv)}")

# 5. Blocked on its belt: held, state 1, the lane's count watched; freed, running again.
d1.mode = "blocked"
run(400, hello)
s = src_of(int(d1.e.unit_number), 1)
check(s and s[0] == 1, f"sched: a drill whose spot is taken is blocked (state 1): {s[0] if s else None}")
d1.mode = "working"
run(600, hello)
take()
s = src_of(int(d1.e.unit_number), 1)
check(s and s[0] == 0, f"sched: freed, running again: {s[0] if s else None}")

# 5b. A put held a moment (its spot taken a few ticks, as on a busy belt): found the tick it comes, not a miss (the hold
# rule: the cycle goes on from that put), and the puts after it hits again.
c0 = counts()
held0 = int(sc_bs.counts.sched_held or 0)
for _ in range(6):
    while not d1.pending:
        run(1, hello)
    d1.mode = "blocked"
    run(12, hello)
    d1.mode = "working"
    run(40, hello)
run(300, hello)
c1 = counts()
take()
held = int(sc_bs.counts.sched_held or 0) - held0
check(held >= 5 and c1["sched_miss"] - c0["sched_miss"] <= 1 and c1["sched_hit"] - c0["sched_hit"] >= 2,
      f"sched: puts held 12 ticks by their spot are found when they come (held {held}), "
      f"no misses ({c1['sched_miss'] - c0['sched_miss']}), hits after ({c1['sched_hit'] - c0['sched_hit']})")

# 6. Off (no power / no ore): state 3 and backed off; on again, measured and running.
c0 = counts()
d1.mode = "off"
run(1200, hello)
c1 = counts()
s = src_of(int(d1.e.unit_number), 1)
check(s and s[0] == 3 and c1["sched_checks"] - c0["sched_checks"] <= 20,
      f"sched: no power: off (state 3), checked backed off ({c1['sched_checks'] - c0['sched_checks']} checks in 1200 ticks)")
d1.mode = "working"
d1.e.status = ST.working
run(600, hello)
take()
s = src_of(int(d1.e.unit_number), 1)
check(s and s[0] == 0, f"sched: power back: running again: {s[0] if s else None}")

# 7. Over the per-tick cap: six drills putting on the same ticks, sched_cap 2: carried on, still on time by progress.
for k in range(5):
    dk = Drill(SX + 6 + 4 * k, SY)
    dk.p, dk.rate = d1.p, d1.rate
    drills.append(dk)
run(120, hello)
sc_opt("sched_cap 2")
c0 = counts()
run(1200, hello)
c1 = counts()
take()
check(c1["sched_carry"] > c0["sched_carry"] and c1["sched_hit"] - c0["sched_hit"] >= 40 and c1["sched_miss"] - c0["sched_miss"] <= 6,
      f"sched_cap: checks over the cap carried to the next tick, puts still hits: carry {c1['sched_carry'] - c0['sched_carry']} "
      f"hits {c1['sched_hit'] - c0['sched_hit']} misses {c1['sched_miss'] - c0['sched_miss']}")
sc_opt("sched_cap default")

# 8. Research finished: every source measured again.
# (Legacy: the tick re-measures every source on a research_n bump, sched_research. circuit_ev_034 off, the "Zenith
# (belt v1)" launch file's setting. With it on (0.3.3 default) the research is classified and drills/machines are
# invalidated by kind (apply_research_effect): checked after, and per kind in slice 72 Case 4b.)
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "circuit_ev_034 off"}))
c0 = counts()
F["raise"]("on_research_finished", lua.table_from({"research": None, "by_script": True}))
run(60, hello)
check(counts()["sched_checks"] > c0["sched_checks"] and int(sc_bs.counts.sched_research or 0) >= 1,
      "sched: research finished re-arms the sources (measured again)")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "circuit_ev_034 default"}))
c0 = counts()
F["raise"]("on_research_finished", lua.table_from({"research": None, "by_script": True}))
run(60, hello)
rs_seen = lua.eval("function() local b = storage.f3d.bs; local rn = storage.f3d_research_n or 0; "
                   "return rn > 0 and b.effect_rn == rn and b.src_rn == rn end")()
check(g.storage.f3d_research_kind == "all" and bool(rs_seen) and counts()["sched_checks"] > c0["sched_checks"],
      f"sched + circuit_ev_034: an unknown research (kind {g.storage.f3d_research_kind}) reaches the sources "
      f"(effect_rn/src_rn stamped {rs_seen}) and they are checked again")

# 8b. Ore run out (status no_minable_resources, progress standing): off, backed off; the drill mined: its sources gone.
dz = Drill(SX + 40, SY)
dz.off_status = ST.no_minable_resources
drills.append(dz)
run(400, hello)
take()
s = src_of(int(dz.e.unit_number), 1)
check(s and s[0] == 0, f"sched: a new drill is armed and running: {s[0] if s else None}")
c0 = counts()
dz.mode = "off"
run(1200, hello)
c1 = counts()
s = src_of(int(dz.e.unit_number), 1)
check(s and s[0] == 3 and c1["sched_checks"] - c0["sched_checks"] <= 400,
      f"sched: ore run out: off (state 3): {s[0] if s else None}")
c0 = counts()
run(1200, hello)
dz_checks = (counts()["sched_checks"] - c0["sched_checks"]) - 2 * 1200 // 120 * (len(drills) - 1)
check(dz_checks <= 30, f"sched: a drill out of ore is looked at backed off (about {dz_checks} checks of its own in 1200 ticks)")
dz_unit = int(dz.e.unit_number)
drills.remove(dz)
take()
F["raise"]("script_raised_destroy", lua.table_from({"entity": dz.e}))
dz.e.destroy()
gone_msgs = []
for _ in range(8):
    run(60, hello)
    gone_msgs += take()
gone_ss = [r for r in sched_of(gone_msgs)["ss"] if r[0] == dz_unit * 8 + 1]
check(src_of(dz_unit, 1) is None and src_of(dz_unit, 6) is None, "sched: a mined drill's sources are dropped")
check(gone_ss and gone_ss[-1][10] == 4, f"sched_send: a mined drill's ss says gone (state 4): {gone_ss[-1:]}")

# 8c. Rejoin (bye, then a hello that has no welcome yet): the schedule starts again for the new session, every source's
# ss sent again, its puts hits again.
send({"t": "bye"})
tick(2)
take()
send({**hello, "sid": "sched1-again", "w": 0})
send({"t": "focus", "x": fixed(SX), "y": fixed(SY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
hello = {**hello, "sid": "sched1-again"}
c0 = counts()
rejoin_msgs = []
for _ in range(10):
    run(60, hello)
    rejoin_msgs += take()
c1 = counts()
rj = sched_of(rejoin_msgs)
d1_sid = int(d1.e.unit_number) * 8 + 1
rj_ss = [r for r in rj["ss"] if r[0] == d1_sid]
check(rj_ss and rj_ss[-1][10] == 0, f"rejoin: the drill's ss comes again, running: {rj_ss[-1:]}")
check(c1["sched_hit"] - c0["sched_hit"] >= 3 * len(drills) and c1["sched_miss"] - c0["sched_miss"] <= len(drills),
      f"rejoin: puts are hits again (hits {c1['sched_hit'] - c0['sched_hit']}, misses {c1['sched_miss'] - c0['sched_miss']})")

# 8d. A drill with productivity whose two bars wrap on the same read (measured on Factorio 2.1.24, tools/belt_live
# scenes/drills.lua): one item comes on the next read, the drill waits for space for that one tick with both bars
# standing, the other item comes the read after and the bars go on from there.


class DrillP(Drill):
    def __init__(self, x, y, rate, brate):
        super().__init__(x, y, rate=rate)
        self.brate, self.b = brate, 0.0
        self.pend = []

    def step(self, now):
        if self.pend:
            kind = self.pend.pop(0)
            Drill.uid += 1
            F.put_on_belt(self.belt, self.line, "iron-ore", self.pos, Drill.uid)  # (the fake belt doesn't move: the same place)
            self.puts.append((now, Drill.uid))
            if self.pend:
                self.e.status = ST.waiting_for_space_in_destination
                self.e.mining_progress, self.e.bonus_mining_progress = self.p, self.b
                return
            self.e.status = ST.working
        self.p += self.rate
        self.b += self.brate
        if self.p > 1:
            self.p -= 1
            self.pend.append("ore")
        if self.b > 1:
            self.b -= 1
            self.pend.append("bonus")
        self.e.mining_progress, self.e.bonus_mining_progress = self.p, self.b


dp = DrillP(SX + 30, SY, 0.01, 0.003)
drills.append(dp)
run(300, hello)
take()
c0 = counts()
n0 = len(dp.puts)
held0 = int(sc_bs.counts.sched_held or 0)
run(3000, hello)
c1 = counts()
take()
dp_puts = len(dp.puts) - n0
all_puts = sum(1 for d in drills for t, u in d.puts if t > int(g.game.tick) - 3000)
all_hits = c1["sched_hit"] - c0["sched_hit"]
dp_held = int(sc_bs.counts.sched_held or 0) - held0
dp_miss = c1["sched_miss"] - c0["sched_miss"]
print(f"  productivity measured: its puts {dp_puts} (three reads on which both bars wrap); every drill's puts {all_puts}, "
      f"hits {all_hits}, held {dp_held}, misses {dp_miss}")
check(dp_puts >= 38 and dp_miss <= 4 and all_hits + dp_held >= all_puts - 6,
      f"sched: a drill with productivity: both bars' puts predicted, one miss at most a read both wrap on (its puts {dp_puts}; "
      f"all puts {all_puts}, hits {all_hits}, held {dp_held}, misses {dp_miss})")

# 8e-8g test the legacy drill scheduler (drop lane/position learned from where the first item appears, find_new):
# drill_sched_034 off, the "Zenith (belt v1)" launch file's setting. With it on (0.3.3 default) a drill's drop spot
# comes from the game's insert-position query and holds/blocks use can_insert_at: covered by slice 72 Case 3a/3b
# (lp from the query, hold without a dropped item -> sched_lost, can_insert_at false keeps BLOCKED, freed spot wakes).
sc_opt("drill_sched_034 off")
# 8e. sched_hold_prog: e.hold and M.BLOCKED on a full n == 4 lane where lane count stays 4 while mining_progress moves.
src_extra_lua = lua.eval("function(u, k) local b = storage.f3d.bs; local e = b and b.src and b.src[u * 8 + k]; "
                         "if not e then return nil end; return {e.s, e.hold or 0, e.ux or 0, e.lp or -1, e.bn or -1, e.ev or 0} end")


def src_extra(u, k):
    t = src_extra_lua(u, k)
    return [t[i] for i in range(1, 7)] if t else None


def clear_lane(belt, line):
    contents = belt.get_transport_line(line).get_detailed_contents()
    uids = [int(contents[i].unique_id) for i in range(1, len(contents) + 1)]
    for u in uids:
        F.take_from_belt(belt, line, u)


def pack_lane_to(belt, line, count, base_pos=0.05, step_pos=0.10):
    clear_lane(belt, line)
    placed = []
    for k in range(count):
        Drill.uid += 1
        F.put_on_belt(belt, line, "iron-ore", base_pos + k * step_pos, Drill.uid)
        placed.append(Drill.uid)
    return placed


for hold_prog_on in (True, False):
    sc_opt("sched_status_lazy off")
    sc_opt("sched_hold_prog " + ("on" if hold_prog_on else "off"))
    dh = Drill(SX + 16, SY + 16 + (0 if hold_prog_on else 6), rate=1 / 40, pos=0.44)
    drills.append(dh)
    dh_u = int(dh.e.unit_number)
    dh_sid = dh_u * 8 + 1
    run(160, hello)
    take()
    s0 = src_of(dh_u, 1)
    check(s0 is not None and s0[0] == 0 and s0[3] > 0,
          f"sched_hold_prog={hold_prog_on}: drill armed and running: {s0}")
    # Enter e.hold with lane packed to n == 4 (all positions < dh.pos = 0.44 so belt stays front-first sorted)
    while not dh.pending:
        run(1, hello)
    dh.mode = "blocked"
    packed = pack_lane_to(dh.belt, dh.line, 4)
    run(4, hello)
    take()
    ex = src_extra(dh_u, 1)
    check(ex is not None and ex[1] > 0 and ex[4] == 4,
          f"sched_hold_prog={hold_prog_on}: entered e.hold with bn=4: {ex}")
    # Drop one new item while removing one old item so lane count stays 4 and mining_progress advances
    F.take_from_belt(dh.belt, dh.line, packed[0])
    dh.mode = "working"
    puts_before = len(dh.puts)
    run(10, hello)
    msgs = take()
    dropped_uid = dh.puts[puts_before][1]
    ex_after = src_extra(dh_u, 1)
    sv_uids = {r[6] for r in sched_of(msgs)["sv"] if r[0] == dh_sid}
    if hold_prog_on:
        check(ex_after is not None and ex_after[1] == 0 and (dropped_uid in sv_uids or dropped_uid in sl_uids(msgs)),
              f"sched_hold_prog=on: e.hold wakes on progress with n==4 (ex={ex_after}, uid={dropped_uid}, sv={sv_uids})")
    else:
        check(ex_after is not None and ex_after[1] > 0 and dropped_uid not in sv_uids,
              f"sched_hold_prog=off: e.hold stays asleep with n==4 (ex={ex_after}, sv={sv_uids})")
    # Now enter M.BLOCKED with n == 4 (hold for > HOLD_TICKS = 60)
    while not dh.pending:
        run(1, hello)
    dh.mode = "blocked"
    packed2 = pack_lane_to(dh.belt, dh.line, 4)
    run(75, hello)
    take()
    ex_b = src_extra(dh_u, 1)
    check(ex_b is not None and ex_b[0] == 1 and ex_b[4] == 4,
          f"sched_hold_prog={hold_prog_on}: transitioned to M.BLOCKED with bn=4: {ex_b}")
    F.take_from_belt(dh.belt, dh.line, packed2[0])
    dh.mode = "working"
    puts_before2 = len(dh.puts)
    run(14, hello)
    msgs2 = take()
    dropped_uid2 = dh.puts[puts_before2][1]
    ex_b2 = src_extra(dh_u, 1)
    sv_uids2 = {r[6] for r in sched_of(msgs2)["sv"] if r[0] == dh_sid}
    if hold_prog_on:
        check(ex_b2 is not None and ex_b2[0] == 0 and (dropped_uid2 in sv_uids2 or dropped_uid2 in sl_uids(msgs2)),
              f"sched_hold_prog=on: M.BLOCKED wakes on progress with n==4 (ex={ex_b2}, uid={dropped_uid2}, sv={sv_uids2})")
    else:
        check(ex_b2 is not None and ex_b2[0] == 1 and dropped_uid2 not in sv_uids2,
              f"sched_hold_prog=off: M.BLOCKED stays asleep with n==4 (ex={ex_b2}, sv={sv_uids2})")
    drills.remove(dh)
    F["raise"]("script_raised_destroy", lua.table_from({"entity": dh.e}))
    dh.e.destroy()
sc_opt("sched_hold_prog default")
sc_opt("sched_status_lazy default")

# 8f. sched_find_newest in find_new(): passing item at e.lp (d = 0) + pushed-back drop (d > 96), same-kind and mixed-kind.
def wait_pow2_put(drill, unit, base_pos):
    """Advance normal puts at base_pos until the next put's ev+1 is a power of 2 <= 16 (so sv is emitted)."""
    drill.pos = base_pos
    for _ in range(20):
        ev_n = src_extra(unit, 1)[5]
        nxt = ev_n + 1
        if nxt <= 16 and (nxt & (nxt - 1)) == 0:
            break
        while not drill.pending:
            run(1, hello)
        clear_lane(drill.belt, drill.line)
        run(10, hello)
        take()
    while not drill.pending:
        run(1, hello)


for find_newest_on in (True, False):
    sc_opt("sched_status_lazy off")
    sc_opt("sched_find_newest " + ("on" if find_newest_on else "off"))
    df = Drill(SX + 26, SY + 16 + (0 if find_newest_on else 6), rate=1 / 40, pos=0.25)
    drills.append(df)
    df_u = int(df.e.unit_number)
    df_sid = df_u * 8 + 1
    run(160, hello)
    take()
    ex0 = src_extra(df_u, 1)
    check(ex0 is not None and ex0[0] == 0 and ex0[3] == 64,
          f"sched_find_newest={find_newest_on}: drill learned lp=64: {ex0}")
    # Case 1: same-kind iron-ore passing at lp (0.25, d=0, older uid) while drill drops pushed back at 0.70 (pos=179, d=115 > 96)
    wait_pow2_put(df, df_u, 0.25)
    clear_lane(df.belt, df.line)
    Drill.uid += 1
    u_pass = Drill.uid
    F.put_on_belt(df.belt, df.line, "iron-ore", 0.25, u_pass)
    df.pos = 0.70
    puts_b = len(df.puts)
    run(10, hello)
    msgs = take()
    u_drill = df.puts[puts_b][1]
    picked = [r[6] for r in sched_of(msgs)["sv"] if r[0] == df_sid]
    if find_newest_on:
        check(u_drill in picked and u_pass not in picked,
              f"sched_find_newest=on same-kind: picked newest pushed-back drop {u_drill} over passing {u_pass} ({picked})")
    else:
        check(u_pass in picked and u_drill not in picked,
              f"sched_find_newest=off same-kind: reproduced passing pick {u_pass} over {u_drill} ({picked})")
    # Case 2: mixed-kind copper-plate at lp (0.25, d=0, HIGHER uid) + drill's iron-ore at 0.70 (d=115 > 96)
    wait_pow2_put(df, df_u, 0.25)
    clear_lane(df.belt, df.line)
    u_copper = Drill.uid + 100
    F.put_on_belt(df.belt, df.line, "copper-plate", 0.25, u_copper)
    df.pos = 0.70
    puts_b2 = len(df.puts)
    run(10, hello)
    msgs2 = take()
    u_drill2 = df.puts[puts_b2][1]
    Drill.uid = max(Drill.uid, u_copper)
    picked2 = [r[6] for r in sched_of(msgs2)["sv"] if r[0] == df_sid]
    if find_newest_on:
        check(u_drill2 in picked2 and u_copper not in picked2,
              f"sched_find_newest=on mixed-kind: filtered by itn, picked iron-ore {u_drill2} over higher-uid copper {u_copper} ({picked2})")
    else:
        check(u_copper in picked2 and u_drill2 not in picked2,
              f"sched_find_newest=off mixed-kind: reproduced copper pick {u_copper} over {u_drill2} ({picked2})")
    # Case 3: no passing item, only pushed-back iron-ore at 0.70 (d=115 > 96) -> off misses completely, on hits
    wait_pow2_put(df, df_u, 0.25)
    clear_lane(df.belt, df.line)
    df.pos = 0.70
    puts_b3 = len(df.puts)
    run(10, hello)
    msgs3 = take()
    u_drill3 = df.puts[puts_b3][1]
    picked3 = [r[6] for r in sched_of(msgs3)["sv"] if r[0] == df_sid]
    if find_newest_on:
        check(u_drill3 in picked3,
              f"sched_find_newest=on d>96: hit pushed-back drop {u_drill3} ({picked3})")
    else:
        check(u_drill3 not in picked3,
              f"sched_find_newest=off d>96: reproduced d>96 miss for {u_drill3} ({picked3})")
    drills.remove(df)
    F["raise"]("script_raised_destroy", lua.table_from({"entity": df.e}))
    df.e.destroy()

# 8g. sched_find_newest wrapped + blocked: passing u > e.ux item while waiting_for_space_in_destination.
for find_newest_on in (True, False):
    sc_opt("sched_status_lazy off")
    sc_opt("sched_find_newest " + ("on" if find_newest_on else "off"))
    dw = Drill(SX + 36, SY + 16 + (0 if find_newest_on else 6), rate=1 / 40, pos=0.44)
    drills.append(dw)
    dw_u = int(dw.e.unit_number)
    dw_sid = dw_u * 8 + 1
    run(160, hello)
    take()
    wait_pow2_put(dw, dw_u, 0.44)
    dw.mode = "blocked"
    clear_lane(dw.belt, dw.line)
    ux_before = src_extra(dw_u, 1)[2]
    Drill.uid += 1
    u_pass_w = Drill.uid
    F.put_on_belt(dw.belt, dw.line, "iron-ore", 0.44, u_pass_w)
    run(10, hello)
    msgs_w = take()
    ex_w = src_extra(dw_u, 1)
    sv_w = [r for r in sched_of(msgs_w)["sv"] if r[0] == dw_sid]
    if find_newest_on:
        check(ex_w is not None and ex_w[1] > 0 and ex_w[2] == ux_before and all(r[6] != u_pass_w for r in sv_w),
              f"sched_find_newest=on wrapped+blocked: entered e.hold without false hit or ux bump (ex={ex_w}, ux0={ux_before}, sv={sv_w})")
    else:
        check(ex_w is not None and ex_w[1] == 0 and ex_w[2] >= u_pass_w and any(r[6] == u_pass_w for r in sv_w),
              f"sched_find_newest=off wrapped+blocked: reproduced false hit on passing item (ex={ex_w}, sv={sv_w})")
    drills.remove(dw)
    F["raise"]("script_raised_destroy", lua.table_from({"entity": dw.e}))
    dw.e.destroy()
sc_opt("sched_find_newest default")
sc_opt("sched_status_lazy default")
sc_opt("drill_sched_034 default")

# 8h. sched_status_lazy (default on): steady hits defer ent.status until `not bu` (zero .status reads on steady wrapped hits),
# while Belt v1 (`ss=1` without `sp`/`spm`/`spl`) pays zero schedule overhead under sched_observe=false.
slz_d = Drill(SX + 42, SY + 16, rate=1 / 40, pos=0.25)
drills.append(slz_d)
run(160, hello)
take()
slz_reads = lua.eval("""
function(d_u)
  local raw_e = storage.f3d.bs.actors[d_u][1]
  local mt = getmetatable(raw_e)
  local n = 0
  local wrap = setmetatable({}, {
    __index = function(_, k)
      if k == "status" then n = n + 1 end
      return raw_e[k]
    end,
    __newindex = function(_, k, v) raw_e[k] = v end,
  })
  storage.f3d.bs.actors[d_u][1] = wrap
  return function(reset)
    local cur = n
    if reset then n = 0 end
    return cur
  end, function()
    storage.f3d.bs.actors[d_u][1] = raw_e
  end
end
""")
slz_cnt, slz_restore = slz_reads(int(slz_d.e.unit_number))
sc_opt("sched_status_lazy on")
slz_cnt(True)
run(180, hello)
take()
lazy_status_reads = slz_cnt(True)
sc_opt("sched_status_lazy off")
run(180, hello)
take()
eager_status_reads = slz_cnt(True)
slz_restore()
sc_opt("sched_status_lazy default")
check(lazy_status_reads == 0 and eager_status_reads >= 3,
      f"sched_status_lazy: steady hits skip ent.status reads (lazy={lazy_status_reads} vs eager={eager_status_reads})")
drills.remove(slz_d)
F["raise"]("script_raised_destroy", lua.table_from({"entity": slz_d.e}))
slz_d.e.destroy()

# 9. Two clients: each its own schedule; the second without `ss` gets none.
PORT2 = CLIENT_PORT + 21
hello2 = {"t": "hello", "v": 1, "sid": "sched-b", "w": 0, "z": 1, "bl": 1, "bs": 1, "sp": 1, "spm": 1, "spl": 1}
send(hello2, port=PORT2)
send({"t": "focus", "x": fixed(SX), "y": fixed(SY), "r": 64}, port=PORT2)
send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=PORT2)
sent2 = []
for _ in range(600):
    now = int(g.game.tick) + 1
    for d in drills:
        d.step(now)
    if now % 100 == 0:
        send(hello)
        send({**hello2, "w": 1}, port=PORT2)
    tick(1)
    for item in F.take_sent().values():
        for m in protocol.split_datagram(sent_data(item)):
            sent2.append((item[1], m))
a_sched = sched_of([m for p, m in sent2 if p == CLIENT_PORT])
b_sched = sched_of([m for p, m in sent2 if p == PORT2])
b_bs = [m for p, m in sent2 if p == PORT2 and m.get("t") == "bs"]
check(b_bs and not any(b_sched.values()) and any(a_sched.values()),
      f"two clients: the one whose hello says ss gets the schedule, the other none: {len(b_bs)} bs, {sum(map(len, a_sched.values()))}")
extra = g.storage.f3d_extra
b_state = extra and extra[PORT2]
check(b_state is not None and b_state.bs is not None and b_state.bs.src is not None,
      "two clients: the second keeps a schedule of its own (its storage's bs.src)")
send({"t": "bye"}, port=PORT2)
tick(2)
F.take_sent()

# 10. Determinism: a joining peer (fresh modules) from a copy of storage keeps the same schedule over 600 ticks.
src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
sc_raw_next, sc_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
control_path = str(MOD / "control.lua")
# (A: the host, the modules that ran so far; B: a joiner, every module fresh, from a copy of storage.)
pa = lua.table_from({"handlers": F.handlers})
pa.storage = g.storage
pb = g.F_load_peer(control_path)
pb.storage = g.F_deep_copy(g.storage)
pb.on_load()
sc_diff = None
flat_src = lua.eval("function(st) local b = st.f3d and st.f3d.bs; return {b and b.src or {}, b and b.srq or {}, b and b.srcl or {}, b and b.srcb or {}} end")
for step in range(600):
    now = int(g.game.tick) + 1
    for d in drills:
        d.step(now)
    if now % 100 == 0:
        g.F_two_packet(pa, pb, json.dumps(hello), CLIENT_PORT)
    if step == 300:
        drills[1].rate = 1 / 60
    g.F_two_tick(pa, pb)
    if step % 20 == 19:
        ta, tb = g.F_flatten(flat_src(pa.storage)), g.F_flatten(flat_src(pb.storage))
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            sc_diff = f"tick {now}: only A {sorted(la - lb)[:4]} only B {sorted(lb - la)[:4]}"
            break
F.take_sent()
check(sc_diff is None, f"two peers: the schedule in storage stays identical on a joiner (b.src, b.srq): {sc_diff}")
g.storage = pa.storage
g.next, g.pairs = sc_raw_next, sc_raw_pairs

# 11. Off again: the schedule dropped, the drills polled.
sc_opt("sched off")
tick(2)
check(g.storage.f3d.bs.src is None, "sched off: the schedule dropped at the next tick")
sc_opt("sched_noread default")
sc_opt("sched_send default")
sc_opt("sched_world default")
sc_opt("sched default")
