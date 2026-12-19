# --- machine chains' reads left out (`/f3d-bs sched_noread` + hello `spm`, belt-predict P5 client half) -------------
# With sched, sched_send, sched_mach and sched_noread on and a client whose hello says it predicts the machine chains
# (`sp` 1 and `spm` 1: its --belt-verify-mach), a chain's put or take on schedule is no longer read (no sl of its belt):
# every such event's sv, a hit, names the game's item (a put's new item, a take's taken one). Read as before: a client
# without `spm`, a source not NOREAD_STEADY hits on, a belt another actor also uses, two misses running, a put held past
# NOREAD_HOLD ticks, a chain back on polling; a client that drops `spm` (live or by a rejoin) has every belt read at once.
# The bridge also counts whether the client's take rule (the 4th from the front on a packed lane, else the front one)
# names the item the game took (sm_rule_same / sm_rule_other). Uses slice 35's PutChain, TakeChain, sm_* helpers.

fresh_world()
# (Slice 35's helpers hold Lua objects of its world's runtime: made again in this one.)
sm_bs = g.package.loaded["scripts.belt_sim"]
sm_mod = g.package.loaded["scripts.belt_sim_sched"]
SM_ST = g.defines.entity_status
sm_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                       "out[#out + 1] = {it.unique_id, it.position} end return out end")
sm_src_lua = lua.eval("function(u, k) local b = storage.f3d.bs; local e = b and b.src and b.src[u * 8 + k]; "
                      "if not e then return nil end; return {e.s, e.seq, e.rq or 0, e.f or 0, e.L or 0, e.pol and 1 or 0, "
                      "(e.m or e.sk) and 1 or 0, e.ln or 0} end")
mn_bs = g.package.loaded["scripts.belt_sim"]
mn_sched = g.package.loaded["scripts.belt_sim_sched"]
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
NMX, NMY = 520.5, 300.5
chains = []


def mn_c(k):
    return int(mn_bs.counts[k] or 0)


def mn_join(sid, spm):
    """A new session: bye, hello (sp and maybe spm), focus, bfar. Returns the hello to repeat."""
    send({"t": "bye"})
    tick(2)
    take()
    h = {"t": "hello", "v": 1, "sid": sid, "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1}
    if spm:
        h["spm"] = 1
    send({**h, "w": 0})
    send({"t": "focus", "x": fixed(NMX), "y": fixed(NMY), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    return h


def mn_run(n, h):
    msgs = []
    for _ in range(n // 60):
        sm_run(60, h, every=50)
        msgs += take()
    sm_run(n % 60, h, every=50)
    return msgs + take()


def mn_puts(c, t0):
    return {u for t, u in c.puts if t > t0}


def mn_takes(c, t0):
    return {u for t, u in c.takes if t > t0}


def mn_sl_lanes(msgs, key):
    """sl records of lane `key` in msgs."""
    out = []
    for mm in of_type(msgs, "bs"):
        sl, i = mm.get("sl", []), 0
        while i < len(sl):
            n = sl[i + 2]
            if sl[i] == key:
                out.append(sl[i:i + 3 + 4 * n])
            i += 3 + 4 * n
    return out


class BackTake(TakeChain):
    """A take chain whose hand takes the hindmost item of its lane, as Factorio 2.1's does (docs/BELT-DETERMINISM.md
    section 10); TakeChain's takes the front one."""

    def step(self, now):
        if self.phase == "wait" and self.ready:
            items = sorted(sm_lane(self.belt, 2), key=lambda it: -it[1])
            if items:
                uid = items[0][0]
                F.take_from_belt(self.belt, 2, uid)
                self.feed()
                self.takes.append((now, uid))
                F.set_hand(self.ins, self.x, self.y, "iron-plate")
                self.ins.status = SM_ST.working
                self.phase, self.t = "go", now + 10
                self.ready = False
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
            return
        TakeChain.step(self, now)


sm_opt("sched_world off")
sm_opt("sched on")
sm_opt("sched_send on")
sm_opt("mach_anchor off")
sm_opt("sched_mach on")
sm_opt("sched_noread on")
h = mn_join("mn1", spm=False)
mp = PutChain(NMX, NMY, 1 / 96)           # machine-paced puts, a put a craft
mt = BackTake(NMX + 8, NMY, 1 / 60)       # 3 items: the hand takes the hindmost, as the game's (the client's rule)
mt4 = TakeChain(NMX + 16, NMY, 1 / 70)    # 4 items 64 apart: the hand takes the front one (not the game's way)
mt4.feed()
chains += [mp, mt, mt4]
mn_run(900, h)
put_sid, take_sid = int(mp.ins.unit_number) * 8 + 4, int(mt.ins.unit_number) * 8 + 5
put_key = int(mp.belt.unit_number) * 8 + mp.line
take_key = int(mt.belt.unit_number) * 8 + 2

# 1. sched_noread on, a client predicting the drills only (sp, no spm): every chain event still read.
t0 = int(g.game.tick)
n0, r0 = mn_c("sm_nr_put") + mn_c("sm_nr_take"), mn_c("sm_rd_put") + mn_c("sm_rd_take")
m = mn_run(1200, h)
p1 = mn_puts(mp, t0)
# ((belt-all2) sched_plain_reads: without spm the chains aren't taken off the polls; the polls read them, not the schedule.)
check(len(p1) >= 10 and mn_c("sm_nr_put") + mn_c("sm_nr_take") == n0,
      f"chains noread without hello spm: nothing left unread (unread +{mn_c('sm_nr_put') + mn_c('sm_nr_take') - n0}, puts {len(p1)})")
check(len(sm_sl_uids(m) & p1) >= len(p1) - 1, f"chains noread without spm: the puts reach the client in sl ({len(sm_sl_uids(m) & p1)} of {len(p1)})")
check(not mn_sched.mach_noread_on(), "chains noread: not in force without spm")

# 2. hello spm: after NOREAD_STEADY hits no sl of the put's drop lane or the take's pickup lane at their events, and
# every event's sv is a hit naming the game's item.
h = {**h, "spm": 1}
mn_run(600, h)
check(bool(mn_sched.mach_noread_on()), "chains noread: in force with hello sp + spm")
t0 = int(g.game.tick)
nu0, nt0 = mn_c("sm_nr_put"), mn_c("sm_nr_take")
m = mn_run(1800, h)
p2, k2 = mn_puts(mp, t0), mn_takes(mt, t0)
sv = sm_sched_of(m)["sv"]
sv_put = {r[6] for r in sv if r[0] == put_sid and r[3] == 1}
sv_take = {r[6] for r in sv if r[0] == take_sid and r[3] == 1}
check(len(p2) >= 15 and mn_c("sm_nr_put") - nu0 >= len(p2) - 1,
      f"chains noread: puts unread ({mn_c('sm_nr_put') - nu0} of {len(p2)})")
check(len(k2) >= 25 and mn_c("sm_nr_take") - nt0 >= len(k2) - 1,
      f"chains noread: takes unread ({mn_c('sm_nr_take') - nt0} of {len(k2)})")
check(len(sm_sl_uids(m) & p2) <= 1 and len(mn_sl_lanes(m, put_key)) <= 1,
      f"chains noread: the drop lane not read at the puts (sl records {len(mn_sl_lanes(m, put_key))}, puts in sl {len(sm_sl_uids(m) & p2)})")
check(len(mn_sl_lanes(m, take_key)) <= 1, f"chains noread: the pickup lane not read at the takes ({len(mn_sl_lanes(m, take_key))} sl)")
late = {u for t, u in mp.puts if t > int(g.game.tick) - 14}
check(p2 <= sv_put | late, f"chains noread: every put's sv is a hit naming the game's item ({len(sv_put & p2)} of {len(p2)})")
late_k = {u for t, u in mt.takes if t > int(g.game.tick) - 8}
check(k2 <= sv_take | late_k, f"chains noread: every take's sv is a hit naming the item taken ({len(sv_take & k2)} of {len(k2)})")
# (The client's take rule against the hand's take: the hindmost-taking hand's are the rule's, the front-taking one's
# not; the first rule (front of a sparse lane) the other way round.)
check(mn_c("sm_rule_same") >= 20 and mn_c("sm_rule_other") >= 10 and mn_c("sm_rule_old_other") >= 20,
      f"take rule: the hindmost-taking hand's takes are the rule's, the front-taking one's not ({mn_c('sm_rule_same')} same, "
      f"{mn_c('sm_rule_other')} other, unsure {mn_c('sm_rule_unsure')}, first rule other {mn_c('sm_rule_old_other')})")
line = str(mn_sched.report_mach(g.storage.f3d.bs))
check("noread (chains) in force true" in line and "unread puts=" in line, f"/f3d-bs sched: the chains' noread said: {line[-260:]}")

# 3. Another actor on the drop belt (an inserter from a chest): that belt read at every put ("shared"); the take's not.
s0 = mn_c("sm_nr_shared")
other = spawn("fast-inserter", NMX + 1, NMY + 4, force="player")
other.drop_target = mp.belt
other.drop_position = lua.table_from({"x": NMX + 0.2, "y": NMY + 3.2})
F["raise"]("script_raised_built", lua.table_from({"entity": other}))
mn_run(700, h)
t0 = int(g.game.tick)
nt0 = mn_c("sm_nr_take")
m = mn_run(900, h)
check(mn_c("sm_nr_shared") > s0 and len(sm_sl_uids(m) & mn_puts(mp, t0)) >= 4,
      f"chains noread: a belt another inserter uses is read at every put (shared +{mn_c('sm_nr_shared') - s0}, "
      f"in sl {len(sm_sl_uids(m) & mn_puts(mp, t0))} of {len(mn_puts(mp, t0))})")
check(mn_c("sm_nr_take") > nt0, "chains noread: the take chain's own belt stays unread")
F["raise"]("script_raised_destroy", lua.table_from({"entity": other}))
other.destroy()
mn_run(1300, h)
t0 = int(g.game.tick)
m = mn_run(900, h)
check(len(sm_sl_uids(m) & mn_puts(mp, t0)) <= 1, "chains noread: that inserter gone, the puts unread again")

# 4. A put held past NOREAD_HOLD ticks: read, and its belt read a while ("held"); a short hold told by its sv alone.
b0 = mn_c("sm_nr_back_held")
while mp.phase != "go":
    sm_run(1, h)
mp.blocked = True
while mp.phase != "hold":
    sm_run(1, h)
sm_run(20, h)
mp.blocked = False
t0 = int(g.game.tick)
m = mn_run(400, h)
check(mn_c("sm_nr_back_held") > b0 and len(sm_sl_uids(m) & mn_puts(mp, t0 - 30)) >= 1,
      f"chains noread: a put held 20 ticks is read, its belt back on reads ({mn_c('sm_nr_back_held') - b0})")
mn_run(1200, h)
u0 = mn_c("sm_nr_put")
while mp.phase != "go":
    sm_run(1, h)
mp.blocked = True
while mp.phase != "hold":
    sm_run(1, h)
sm_run(3, h)
mp.blocked = False
mn_run(200, h)
check(mn_c("sm_nr_put") > u0 and mn_c("sm_nr_back_held") == b0 + 1,
      f"chains noread: a put held 3 ticks still told by its sv alone (unread +{mn_c('sm_nr_put') - u0})")

# 5. Two misses running (the machine's rate changed twice): its belt back on reads ("miss").
b0 = mn_c("sm_nr_back_miss")
mp.rate = 1 / 60
mn_run(200, h)
mp.rate = 1 / 110
mn_run(400, h)
mp.rate = 1 / 96
mn_run(400, h)
check(mn_c("sm_nr_back_miss") > b0, f"chains noread: two misses running put its belt back on reads ({mn_c('sm_nr_back_miss') - b0})")

# 6. Back to polling (no ingredients: starved): its belt read a while ("polled"); running again, unread again.
b0 = mn_c("sm_nr_back_polled")
mp.mode = "starved"
mn_run(500, h)
mp.mode = "working"
check(mn_c("sm_nr_back_polled") > b0, f"chains noread: a chain back on polling reads its belt ({mn_c('sm_nr_back_polled') - b0})")
mn_run(3000, h)
t0 = int(g.game.tick)
u0 = mn_c("sm_nr_put")
m = mn_run(900, h)
check(mn_c("sm_nr_put") > u0 and len(sm_sl_uids(m) & mn_puts(mp, t0)) <= 1,
      f"chains noread: running again, unread again (+{mn_c('sm_nr_put') - u0})")

# 7. The client stops predicting the chains (hello without spm, live): read at once, every source's belt read (sweep).
w0 = mn_c("sched_nr_sweeps")
u0 = mn_c("sm_nr_put") + mn_c("sm_nr_take")
t0 = int(g.game.tick)
h_np = {k: v for k, v in h.items() if k != "spm"}
send(h_np)  # (at once: the next hello says it)
m = mn_run(900, h_np)
check(mn_c("sched_nr_sweeps") > w0 and mn_c("sm_nr_put") + mn_c("sm_nr_take") <= u0 + 1
      and len(sm_sl_uids(m) & mn_puts(mp, t0 + 100)) >= 3,
      f"chains noread: hello without spm: reads back at once (sweeps +{mn_c('sched_nr_sweeps') - w0}, "
      f"unread +{mn_c('sm_nr_put') + mn_c('sm_nr_take') - u0})")
mn_run(600, h)

# 8. Rejoin without spm: reads; with spm: unread again after NOREAD_STEADY hits.
h = mn_join("mn2", spm=False)
t0 = int(g.game.tick)
u0 = mn_c("sm_nr_put") + mn_c("sm_nr_take")
m = mn_run(900, h)
check(mn_c("sm_nr_put") + mn_c("sm_nr_take") == u0 and len(sm_sl_uids(m) & mn_puts(mp, t0 + 60)) >= 4,
      f"chains noread: a rejoin without spm gets the reads (unread +{mn_c('sm_nr_put') + mn_c('sm_nr_take') - u0})")
h = mn_join("mn3", spm=True)
mn_run(900, h)
t0 = int(g.game.tick)
m = mn_run(900, h)
check(len(sm_sl_uids(m) & mn_puts(mp, t0)) <= 1 and mn_c("sm_nr_put") + mn_c("sm_nr_take") > u0,
      "chains noread: a rejoin with spm: unread again")

# 9. Determinism: a joining peer from a copy of storage keeps the same chains, fallbacks and user counts (b.src,
# b.srnr, b.srnu, b.src_nrm) while a put is held, the rate changes and the client drops spm and takes it again.
src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
mn_raw_next, mn_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
pa = lua.table_from({"handlers": F.handlers})
pa.storage = g.storage
pb = g.F_load_peer(str(MOD / "control.lua"))
pb.storage = g.F_deep_copy(g.storage)
pb.on_load()
mn_diff = None
mn_flat = lua.eval("function(st) local b = st.f3d and st.f3d.bs; return {b and b.src or {}, b and b.srq or {}, "
                   "b and b.srcb or {}, b and b.srnr or {}, b and b.srnu or {}, b and b.src_nrm or false, b and b.src_rdq or {}} end")
for step in range(900):
    now = int(g.game.tick) + 1
    for c in chains:
        c.step(now)
    hh = h_np if 300 <= step < 450 else h
    if now % 50 == 0:
        g.F_two_packet(pa, pb, json.dumps(hh), CLIENT_PORT)
    if step == 150:
        mp.blocked = True
    if step == 175:
        mp.blocked = False
    if step == 500:
        mp.rate = 1 / 80
    g.F_two_tick(pa, pb)
    if step % 20 == 19:
        ta, tb = g.F_flatten(mn_flat(pa.storage)), g.F_flatten(mn_flat(pb.storage))
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            mn_diff = f"tick {now}: only A {sorted(la - lb)[:4]} only B {sorted(lb - la)[:4]}"
            break
F.take_sent()
check(mn_diff is None, f"two peers: the chains' noread state in storage stays identical on a joiner: {mn_diff}")
g.storage = pa.storage
g.next, g.pairs = mn_raw_next, mn_raw_pairs
mp.rate = 1 / 96

sm_opt("sched_noread default")
sm_opt("mach_anchor default")
sm_opt("sched_mach default")
sm_opt("sched_world default")
sm_opt("sched_send default")
sm_opt("sched default")
tick(2)
send({"t": "bye"})
tick(2)
take()
chains = []
