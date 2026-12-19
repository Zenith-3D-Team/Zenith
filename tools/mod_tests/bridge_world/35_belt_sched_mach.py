# --- machine chains on the schedule (`/f3d-bs sched_mach`, needs `sched`; belt_sim_sched.lua; belt-predict P5) ---------
# An inserter between a crafting machine and a belt is a source: kind 4 puts the machine's products on the belt, kind 5
# takes from the belt into the machine. Its next put or take is told from the machine's progress (and the hand's legs)
# and checked on that tick instead of the hand being polled every update. The chains here follow what Factorio 2.1
# does (measured, tools/belt_live/mach.py): progress up by its rate every tick and wrapping past 1, products in the
# output on the read of the wrap; a waiting hand picks the read after and puts one leg (12 ticks, a fast inserter) on;
# a hand back while the output has items picks at once; a take hand waiting at its belt takes the read after a finish.

fresh_world()
sm_bs = g.package.loaded["scripts.belt_sim"]
sm_mod = g.package.loaded["scripts.belt_sim_sched"]
SM_ST = g.defines.entity_status


def sm_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
MX, MY = 400.5, 300.5
SM_SCALE = 2 ** 24
SM_STEP = 8 / 256  # a transport belt's items a tick (tiles)


class PutChain:
    """A machine, a fast inserter taking its products and a belt it puts them on, stepped before each tick's on_tick."""
    uid = 81000

    def __init__(self, x, y, rate, ppc=1, line=2, pos=0.47):
        self.m = spawn("assembling-machine-1", x, y, force="player")
        self.belt = spawn("transport-belt", x, y + 3, force="player", direction=4)
        self.ins = spawn("fast-inserter", x, y + 2, force="player")
        self.ins.pickup_target, self.ins.drop_target = self.m, self.belt
        self.ins.pickup_position = lua.table_from({"x": x, "y": y + 1})
        self.ins.drop_position = lua.table_from({"x": x, "y": y + 3.2})
        self.ins.status = SM_ST.working
        self.x, self.y = x, y
        self.rate, self.ppc, self.line, self.pos = rate, ppc, line, pos
        self.p, self.pf = 0.0, 0
        self.mode = "working"  # working | low | starved | off
        self.phase, self.t = "wait", 0
        self.blocked = False
        self.lost = False
        self.puts = []
        self.L = 12
        F.set_hand(self.ins, x, y + 1, None)
        for ent in (self.belt, self.m, self.ins):
            F["raise"]("script_raised_built", lua.table_from({"entity": ent}))

    def out(self):
        return int(self.m.get_output_inventory().get_item_count())

    def drop(self, now):
        if not self.lost:
            PutChain.uid += 1
            F.put_on_belt(self.belt, self.line, "iron-plate", self.pos, PutChain.uid)
            self.puts.append((now, PutChain.uid))
        F.set_hand(self.ins, self.x, self.y + 3.2, None)
        self.ins.status = SM_ST.working
        self.phase, self.t = "back", now + self.L

    def step(self, now):
        # the hand, from the state the last tick left
        if self.phase == "back" and now >= self.t:
            self.phase = "wait"
        if self.phase == "wait":
            if self.out() >= 1:
                self.m.get_output_inventory().remove(lua.table_from({"name": "iron-plate", "count": 1}))
                F.set_hand(self.ins, self.x, self.y + 1, "iron-plate")
                self.ins.status = SM_ST.working
                self.phase, self.t = "go", now + self.L
            else:
                self.ins.status = SM_ST.waiting_for_source_items
        elif self.phase == "go" and now >= self.t:
            if self.blocked:
                self.phase = "hold"
                self.ins.status = SM_ST.waiting_for_space_in_destination
            else:
                self.drop(now)
        elif self.phase == "hold" and not self.blocked:
            self.drop(now)
        # the machine
        r = {"working": self.rate, "low": self.rate * 0.45}.get(self.mode, 0)
        self.m.status = {"working": SM_ST.working, "low": SM_ST.low_power, "starved": SM_ST.item_ingredient_shortage,
                         "off": SM_ST.no_power}[self.mode]
        if r > 0:
            self.p += r
            if self.p > 1:
                self.p -= 1
                self.pf += 1
                self.m.get_output_inventory().insert(lua.table_from({"name": "iron-plate", "count": self.ppc}))
        self.m.crafting_progress = self.p
        self.m.products_finished = self.pf
        # the belt moves its items on (off the end at 0)
        sm_move(self.belt)


def sm_move(belt):
    for ln in (1, 2):
        lst = sm_lane(belt, ln)
        for uid, pos in lst:
            if pos - SM_STEP < 0:
                F.take_from_belt(belt, ln, uid)
            else:
                F.move_on_belt(belt, ln, uid, pos - SM_STEP)


sm_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                       "out[#out + 1] = {it.unique_id, it.position} end return out end")


def sm_lane(belt, ln):
    t = sm_lane_lua(belt, ln)
    return [(int(t[i][1]), float(t[i][2])) for i in range(1, len(t) + 1)]


class TakeChain:
    """A belt with items on its line 2 (standing: the fake's belts don't move them), a fast inserter waiting there for
    room in the machine it feeds: it takes the read after each finish, drops into the machine 10 ticks on, back 12 on."""
    uid = 91000

    def __init__(self, x, y, rate):
        self.belt = spawn("transport-belt", x, y, force="player", direction=4)
        self.ins = spawn("fast-inserter", x, y + 1, force="player")
        self.m = spawn("assembling-machine-1", x, y + 3, force="player")
        self.ins.pickup_target, self.ins.drop_target = self.belt, self.m
        self.ins.pickup_position = lua.table_from({"x": x, "y": y})
        self.ins.drop_position = lua.table_from({"x": x, "y": y + 2.2})
        self.ins.status = SM_ST.waiting_for_space_in_destination
        self.x, self.y = x, y
        self.rate = rate
        self.p, self.pf = 0.0, 0
        self.mode = "working"
        self.phase, self.t = "wait", 0
        self.ready = False
        self.takes = []
        F.set_hand(self.ins, x, y, None)
        for k in range(3):
            self.feed()
        for ent in (self.belt, self.m, self.ins):
            F["raise"]("script_raised_built", lua.table_from({"entity": ent}))

    def feed(self):
        TakeChain.uid += 1
        have = sm_lane(self.belt, 2)
        pos = 0.3 if not have else max(p for _, p in have) + 0.25
        F.put_on_belt(self.belt, 2, "iron-plate", pos, TakeChain.uid)

    def step(self, now):
        if self.phase == "back" and now >= self.t:
            self.phase = "wait"
            self.ins.status = SM_ST.waiting_for_space_in_destination
        if self.phase == "wait" and self.ready:
            items = sorted(sm_lane(self.belt, 2), key=lambda it: it[1])
            if items:
                uid = items[0][0]
                F.take_from_belt(self.belt, 2, uid)
                for u2, p2 in items[1:]:
                    F.move_on_belt(self.belt, 2, u2, p2 - 0.25)
                self.feed()
                self.takes.append((now, uid))
                F.set_hand(self.ins, self.x, self.y, "iron-plate")
                self.ins.status = SM_ST.working
                self.phase, self.t = "go", now + 10
                self.ready = False
        elif self.phase == "go" and now >= self.t:
            F.set_hand(self.ins, self.x, self.y + 2.2, None)
            self.phase, self.t = "back", now + 12
        r = self.rate if self.mode == "working" else 0
        self.m.status = SM_ST.working if r > 0 else SM_ST.item_ingredient_shortage
        if r > 0:
            self.p += r
            if self.p > 1:
                self.p -= 1
                self.pf += 1
                self.ready = True
        self.m.crafting_progress = self.p
        self.m.products_finished = self.pf


chains = []


def sm_run(n, hello=None, every=100):
    for _ in range(n):
        now = int(g.game.tick) + 1
        for c in chains:
            c.step(now)
        if hello and now % every == 0:
            send(hello)
        tick(1)


SM_KEYS = ("sm_hit", "sm_miss", "sm_held", "sm_checks", "sched_mach_polls_skipped", "sm_arms", "sm_polled", "sm_replans",
           "sm_miss_early", "sm_miss_late", "sm_miss_slow", "sm_miss_low_power", "sm_miss_starved", "sm_miss_blocked",
           "sm_miss_off", "sm_miss_lost", "actors", "sm_seek_reads", "sm_hold_checks")


def sm_counts():
    c = sm_bs.counts
    return {k: int(c[k] or 0) for k in SM_KEYS}


def sm_d(a, b, k):
    return b[k] - a[k]


def sm_sched_of(msgs):
    out = {"ss": [], "sv": [], "sb": []}
    for m in of_type(msgs, "bs"):
        for f, w in (("ss", 11), ("sv", 12), ("sb", 2)):
            flat = m.get(f, [])
            out[f] += [flat[i:i + w] for i in range(0, len(flat), w)]
    return out


def sm_sl_uids(msgs):
    got = set()
    for m in of_type(msgs, "bs"):
        sl, i = m.get("sl", []), 0
        while i < len(sl):
            n = sl[i + 2]
            got |= {sl[i + 3 + 4 * j] for j in range(n)}
            i += 3 + 4 * n
    return got


sm_src_lua = lua.eval("function(u, k) local b = storage.f3d.bs; local e = b and b.src and b.src[u * 8 + k]; "
                      "if not e then return nil end; return {e.s, e.seq, e.rq or 0, e.f or 0, e.L or 0, e.pol and 1 or 0, "
                      "(e.m or e.sk) and 1 or 0, e.ln or 0} end")


def sm_src(u, k):
    """[state, seq, rq, form, leg ticks, polled, measuring/seeking, lane key] of source u * 8 + k, or None."""
    t = sm_src_lua(u, k)
    return [t[i] for i in range(1, 9)] if t else None


sm_hello = {"t": "hello", "v": 1, "sid": "mach1", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "spm": 1, "spl": 1}
send({"t": "bye"})
tick(1)
take()
send({**sm_hello, "w": 0})
send({"t": "focus", "x": fixed(MX), "y": fixed(MY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
pa1 = PutChain(MX, MY, 1 / 96)          # machine-paced: a put a craft, 13 ticks after it
pa2 = PutChain(MX + 8, MY, 1 / 20, 2)   # hand-paced: two products a craft, a put every two legs
tk1 = TakeChain(MX + 16, MY, 1 / 60)    # a take the read after each finish
chains += [pa1, pa2, tk1]
sm_run(120, sm_hello)
take()

# 1. sched on, sched_mach off: no chain sources, the hands polled as before. (mach_anchor off / sched_world off to test legacy sched_mach.)
sm_opts = g.package.loaded["scripts.belt_sim_options"]
check(sm_opts.OPTIONS["mach_anchor"] is True and sm_opts.OPTIONS["sched_mach"] is False,
      "mach_anchor defaults to true and deprecated sched_mach defaults to false")
sm_opt("sched_world off")
sm_opt("sched on")
sm_opt("sched_send off")
sm_opt("sched_noread off")
sm_opt("mach_anchor on")
sm_opt("sched_mach on")
sm_run(60, sm_hello)
take()
check(sm_src(int(pa1.ins.unit_number), 4) is None, "mach_anchor on blocks sched_mach chains")
sm_opt("mach_anchor off")
sm_opt("sched_mach off")
tick(2)
take()
c0 = sm_counts()
sm_run(300, sm_hello)
off_msgs = take()
c1 = sm_counts()
check(sm_src(int(pa1.ins.unit_number), 4) is None and sm_d(c0, c1, "sched_mach_polls_skipped") == 0 and sm_d(c0, c1, "actors") > 0,
      f"sched_mach off (the default): no chain kept, the hands polled: {c1}")
check(len(sm_sl_uids(off_msgs) & {u for c in (pa1, pa2) for _, u in c.puts}) >= 3, "sched_mach off: the chains' puts reach the client in sl")
sm_line = str(sm_mod.report_mach(g.storage.f3d.bs))
check("sched_mach=false" in sm_line and "puts=0" in sm_line, f"/f3d-bs sched: the chains' line says off, none: {sm_line}")
print(f"  puts so far {[len(pa1.puts), len(pa2.puts), len(tk1.takes)]}")

# 2. On: the chains found (kinds 4 and 5), measured, their first event sought, then one check an event, on time.
sm_opt("sched_mach on")
sm_run(600, sm_hello)
take()
s1, s2, s3 = sm_src(int(pa1.ins.unit_number), 4), sm_src(int(pa2.ins.unit_number), 4), sm_src(int(tk1.ins.unit_number), 5)
check(s1 and s2 and s3 and s1[0] == 0 and s2[0] == 0 and s3[0] == 0 and not s1[6] and not s3[6],
      f"sched_mach: the put and take chains found and running: {s1} {s2} {s3}")
check(s1 and s1[4] == 12, f"sched_mach: a fast inserter's leg from its prototype (inserters.lua leg_ticks): {s1 and s1[4]}")
check(s1 and s1[3] == 1 and s2 and s2[3] == 2, f"sched_mach: the slow machine's chain machine-paced (form 1), the fast one's hand-paced (2): {s1 and s1[3]} {s2 and s2[3]}")
c0 = sm_counts()
p0 = {id(c): len(c.puts if hasattr(c, "puts") else c.takes) for c in chains}
sm_run(1440, sm_hello)
on_msgs = take()
c1 = sm_counts()
events = sum(len(c.puts if hasattr(c, "puts") else c.takes) - p0[id(c)] for c in chains)
hits, misses = sm_d(c0, c1, "sm_hit"), sm_d(c0, c1, "sm_miss")
print(f"  machine chains steady: {events} events, hits {hits}, misses {misses}, checks {sm_d(c0, c1, 'sm_checks')}, "
      f"polls skipped {sm_d(c0, c1, 'sched_mach_polls_skipped')}")
check(events >= 60 and hits >= events - 2 and misses == 0, f"sched_mach: steady chains' events all predicted to the tick (events {events}, hits {hits}, misses {misses})")
check(sm_d(c0, c1, "sched_mach_polls_skipped") > 100, "sched_mach: the chains' hands no longer polled every update")
check(sm_d(c0, c1, "sm_checks") <= 2 * events + 20, f"sched_mach: about one check a put, two a take ({sm_d(c0, c1, 'sm_checks')} for {events})")
new_puts = {u for c in (pa1, pa2) for t, u in c.puts if t > int(g.game.tick) - 1400}
check(len(sm_sl_uids(on_msgs) & new_puts) >= len(new_puts) - 2,
      f"sched_mach: every put still reaches the client in sl: {len(sm_sl_uids(on_msgs) & new_puts)} of {len(new_puts)}")
check(not any(sm_sched_of(on_msgs).values()), "sched_mach without sched_send: no ss / sv / sb")

# 3. sched_send: ss for kinds 4 and 5 by the drills' fields; sv of hits whose tick the ss's formula gives; a take's sv
# names the taken item.
sm_opt("sched_send on")
send({"t": "bye"})
tick(2)
take()
sm_hello = {**sm_hello, "sid": "mach2"}
send({**sm_hello, "w": 0})
send({"t": "focus", "x": fixed(MX), "y": fixed(MY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
sm_run(1500, sm_hello)
sent = sm_sched_of(take())
sid1, sid3 = int(pa1.ins.unit_number) * 8 + 4, int(tk1.ins.unit_number) * 8 + 5
ss1 = [r for r in sent["ss"] if r[0] == sid1]
sv1 = [r for r in sent["sv"] if r[0] == sid1 and r[3] == 1]
ss3 = [r for r in sent["ss"] if r[0] == sid3]
sv3 = [r for r in sent["sv"] if r[0] == sid3 and r[3] == 1]
check(ss1 and ss1[-1][1] == 4 and ss1[-1][2] == int(pa1.belt.unit_number) * 8 + 2 and ss1[-1][10] == 0,
      f"sched_send: the put chain's ss: kind 4, its drop lane, running: {ss1[-1:]}")
check(ss3 and ss3[-1][1] == 5 and ss3[-1][2] == int(tk1.belt.unit_number) * 8 + 2, f"sched_send: the take chain's ss: kind 5, its pickup lane: {ss3[-1:]}")
if ss1 and sv1:
    r0 = ss1[-1]
    want = [r0[8] + (k * SM_SCALE - r0[7]) // r0[6] + 2 for k in range(1, 40)]
    check(sv1[0][2] in want, f"sv: a chain's put on a tick its ss gives (the drills' formula): {sv1[0][2]} in {want[:4]}...")
check(sv1 and set(r[2] for r in sv1) <= {t for t, u in pa1.puts}, "sv: the put chain's hits name ticks the hand put on")
taken = {u for t, u in tk1.takes}
check(sv3 and all(r[6] in taken for r in sv3), f"sv: a take's hit names the item it took: {[r[6] for r in sv3][:3]}")

# 4. Low power: slower progress, a miss counted as low_power, then planned again from the game: hits again.
c0 = sm_counts()
pa1.mode = "low"
sm_run(400, sm_hello)
pa1.mode = "working"
sm_run(900, sm_hello)
c1 = sm_counts()
take()
check(sm_d(c0, c1, "sm_miss_low_power") >= 1, f"sched_mach: a brownout is a miss counted low_power: {sm_d(c0, c1, 'sm_miss_low_power')}")
check(sm_src(int(pa1.ins.unit_number), 4)[0] == 0 and sm_d(c0, c1, "sm_hit") >= 20, "sched_mach: after the brownout the chain runs and hits again")

# 5. Faster (a module): early, planned again.
c0 = sm_counts()
pa1.rate = 1 / 60
sm_run(600, sm_hello)
c1 = sm_counts()
take()
check(sm_d(c0, c1, "sm_miss_early") >= 1 and sm_d(c0, c1, "sm_hit") >= 10,
      f"sched_mach: a faster machine is a miss counted early, then hits at the new rate: early {sm_d(c0, c1, 'sm_miss_early')}, hits {sm_d(c0, c1, 'sm_hit')}")
# 5b. Slower while working (a recipe change): late, planned again.
c0 = sm_counts()
pa1.rate = 1 / 110
sm_run(900, sm_hello)
c1 = sm_counts()
take()
check(sm_d(c0, c1, "sm_miss_late") + sm_d(c0, c1, "sm_miss_slow") >= 1 and sm_d(c0, c1, "sm_hit") >= 10,
      f"sched_mach: a recipe change (slower) is a miss counted late or slow, then hits: {c1}")

# 6. Its spot taken a moment: the hand waits above the belt, the put found the tick room comes (held, not a miss); a
# spot taken for good: blocked, back to polling (state 1).
c0 = sm_counts()
for _ in range(3):
    while pa1.phase != "go":
        sm_run(1, sm_hello)
    pa1.blocked = True
    while pa1.phase != "hold":
        sm_run(1, sm_hello)
    sm_run(15, sm_hello)
    pa1.blocked = False
    sm_run(120, sm_hello)
c1 = sm_counts()
take()
check(sm_d(c0, c1, "sm_held") >= 2 and sm_d(c0, c1, "sm_miss") <= 1 and sm_d(c0, c1, "sm_hold_checks") >= 20,
      f"sched_mach: puts held by their spot found when room comes (held {sm_d(c0, c1, 'sm_held')}, misses {sm_d(c0, c1, 'sm_miss')})")
pa1.blocked = True
sm_run(500, sm_hello)
s = sm_src(int(pa1.ins.unit_number), 4)
check(s and s[0] == 1 and s[5] == 1, f"sched_mach: a spot taken for good: blocked, handed back to polling: {s}")
c0 = sm_counts()
sm_run(200, sm_hello)
check(sm_d(c0, sm_counts(), "actors") > 0, "sched_mach: a polled chain's hand is polled by the actors again")
pa1.blocked = False
sm_run(1500, sm_hello)
take()
s = sm_src(int(pa1.ins.unit_number), 4)
check(s and s[0] == 0 and s[5] == 0, f"sched_mach: room again: armed again after its back-off and running: {s}")

# 7. Starved (no ingredients) and off (no power): misses by cause, handed back to polling (state 2 / 3).
c0 = sm_counts()
pa1.mode = "starved"
sm_run(400, sm_hello)
c1 = sm_counts()
s = sm_src(int(pa1.ins.unit_number), 4)
check(sm_d(c0, c1, "sm_miss_starved") >= 1 and s and s[0] == 2 and s[5] == 1,
      f"sched_mach: no ingredients: a miss counted starved, polled (state 2): {s}, {sm_d(c0, c1, 'sm_miss_starved')}")
pa1.mode = "working"
sm_run(1500, sm_hello)
c0 = sm_counts()
pa2.mode = "off"
# (Its output emptied: with products left the hand goes on putting them, on time, whatever the machine does.)
n_out = pa2.out()
if n_out:
    pa2.m.get_output_inventory().remove(lua.table_from({"name": "iron-plate", "count": n_out}))
sm_run(400, sm_hello)
c1 = sm_counts()
s = sm_src(int(pa2.ins.unit_number), 4)
check(sm_d(c0, c1, "sm_polled") >= 1 and s and s[0] == 3,
      f"sched_mach: no power: back to polling, off (state 3): {s}, off misses {sm_d(c0, c1, 'sm_miss_off')}, polled {sm_d(c0, c1, 'sm_polled')}")
pa2.mode = "working"
sm_run(2400, sm_hello)
take()
s = sm_src(int(pa2.ins.unit_number), 4)
check(s and s[0] == 0, f"sched_mach: power back: running again: {s}")

# 8. Lost: the hand empties without a put on the lane (it went elsewhere): a miss counted lost, then back to
# polling after MACH_MISS_MAX of them; armed again later.
c0 = sm_counts()
pa1.lost = True
sm_run(900, sm_hello)
c1 = sm_counts()
s = sm_src(int(pa1.ins.unit_number), 4)
check(sm_d(c0, c1, "sm_miss_lost") >= 1 and sm_d(c0, c1, "sm_polled") >= 1,
      f"sched_mach: puts not on the lane: misses counted lost, the chain backed off to polling: {s}, {sm_d(c0, c1, 'sm_miss_lost')}")
pa1.lost = False
sm_run(2400, sm_hello)
take()
check(sm_src(int(pa1.ins.unit_number), 4)[0] == 0, "sched_mach: lost no more: running again after its back-off")

# 9. Rejoin: every chain's ss again, its events hits again.
send({"t": "bye"})
tick(2)
take()
sm_hello = {**sm_hello, "sid": "mach-again"}
send({**sm_hello, "w": 0})
send({"t": "focus", "x": fixed(MX), "y": fixed(MY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
c0 = sm_counts()
rj = []
for _ in range(16):
    sm_run(60, sm_hello)
    rj += take()
c1 = sm_counts()
rj_ss = [r for r in sm_sched_of(rj)["ss"] if r[0] in (sid1, sid3)]
check({r[0] for r in rj_ss} == {sid1, sid3}, f"rejoin: the chains' ss come again: {sorted({r[0] for r in rj_ss})}")
check(sm_d(c0, c1, "sm_hit") >= 30, f"rejoin: hits again ({sm_d(c0, c1, 'sm_hit')}, misses {sm_d(c0, c1, 'sm_miss')})")

# 10. The machine removed: the chain's source dropped, said gone.
sm_run(300, sm_hello)
take()
m_unit = int(tk1.ins.unit_number)
chains.remove(tk1)
F["raise"]("script_raised_destroy", lua.table_from({"entity": tk1.m}))
tk1.m.destroy()
gone = []
for _ in range(8):
    sm_run(60, sm_hello)
    gone += take()
gss = [r for r in sm_sched_of(gone)["ss"] if r[0] == sid3]
check(sm_src(m_unit, 5) is None, "sched_mach: a removed machine's chain is dropped")
check(gss and gss[-1][10] == 4, f"sched_send: its ss says gone (state 4): {gss[-1:]}")

# 11. Determinism: a joining peer (fresh modules) from a copy of storage keeps the same schedule.
src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
sm_raw_next, sm_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
pa = lua.table_from({"handlers": F.handlers})
pa.storage = g.storage
pb = g.F_load_peer(str(MOD / "control.lua"))
pb.storage = g.F_deep_copy(g.storage)
pb.on_load()
sm_diff = None
sm_flat = lua.eval("function(st) local b = st.f3d and st.f3d.bs; return {b and b.src or {}, b and b.srq or {}, b and b.srcl or {}, b and b.srcb or {}} end")
for step in range(600):
    now = int(g.game.tick) + 1
    for c in chains:
        c.step(now)
    if now % 100 == 0:
        g.F_two_packet(pa, pb, json.dumps(sm_hello), CLIENT_PORT)
    if step == 300:
        pa1.rate = 1 / 80
    g.F_two_tick(pa, pb)
    if step % 20 == 19:
        ta, tb = g.F_flatten(sm_flat(pa.storage)), g.F_flatten(sm_flat(pb.storage))
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            sm_diff = f"tick {now}: only A {sorted(la - lb)[:4]} only B {sorted(lb - la)[:4]}"
            break
F.take_sent()
check(sm_diff is None, f"two peers: the chains' schedule in storage stays identical on a joiner: {sm_diff}")
g.storage = pa.storage
g.next, g.pairs = sm_raw_next, sm_raw_pairs

# 12. sched_mach off: the chains dropped (gone), the hands polled again; sched off clears the rest.
sm_opt("sched_mach off")
sm_run(60, sm_hello)
check(sm_src(int(pa1.ins.unit_number), 4) is None and sm_src(int(pa2.ins.unit_number), 4) is None,
      "sched_mach off: the chains dropped at the next tick")
c0 = sm_counts()
sm_run(120, sm_hello)
check(sm_d(c0, sm_counts(), "sched_mach_polls_skipped") == 0, "sched_mach off: no hand left to the schedule")
F.take_sent()
sm_opt("sched off")
tick(2)
check(g.storage.f3d.bs.src is None, "sched off: the schedule dropped")
sm_opt("mach_anchor default")
sm_opt("sched_world default")
sm_opt("sched_noread default")
sm_opt("sched_send default")
sm_opt("sched_mach default")
sm_opt("sched default")
