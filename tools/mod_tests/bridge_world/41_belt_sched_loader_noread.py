# --- loaders' reads left out (`/f3d-bs sched_noread` + hello `spl`, belt-predict P4 client half) --------------------
# A client that runs the loaders itself (`sp` 1 and `spl` 1: its --belt-verify-loader) gets no read of a scheduled
# loader's lanes and the belt next to it at a check that hits: the check's sv (hit + 8) carries the puts a lane since the
# check before, both lanes' newest ids and where the newest is. Read as before: a client without `spl`, a loader's first
# LDR_NR_STEADY hits after (re)arming, a miss (and the steady hits after it), a loader or belt next to it an actor uses;
# a client that drops `spl` gets the reads back at the next check. Uses slice 36's Line / ld_* helpers.

fresh_world()
ld_bs = g.package.loaded["scripts.belt_sim"]
ld_mod = g.package.loaded["scripts.belt_sim_sched"]
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
LX, LY = 500.5, 300.5
# (slice 36's Lua helpers made again in this world's runtime)
ld_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                       "out[#out + 1] = {it.unique_id, it.position} end return out end")
ld_src_lua = lua.eval("function(u, k) local b = storage.f3d.bs; local e = b and b.src and b.src[u * 8 + k]; "
                      "if not e then return nil end; return {e.s, e.seq, e.rq or 0, e.N or 0, e.v or 0, e.pol and 1 or 0, "
                      "e.m and 1 or 0, e.nb or 0} end")
lines = []
NR_KEYS = ("sld_nr", "sld_nr_steady", "sld_nr_speed", "sld_nr_shared", "sld_hit", "sld_miss")


def nr_counts():
    c = ld_bs.counts
    return {k: int(c[k] or 0) for k in NR_KEYS}


def nr_join(sid, spl):
    h = {"t": "hello", "v": 1, "sid": sid, "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1}
    if spl:
        h["spl"] = 1
    send({"t": "bye"})
    tick(2)
    take()
    send({**h, "w": 0})
    send({"t": "focus", "x": fixed(LX), "y": fixed(LY), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    return h


def nr_sv(msgs, sid):
    return [r for r in ld_sched_of(msgs)["sv"] if r[0] == sid]


for o in ("sched_world off", "sched on", "sched_send on", "sched_loader on", "sched_noread on", "sched_observe on"):
    ld_opt(o)
h = nr_join("lnr1", spl=False)
fl = Line(LX, LY, fill=True)
dr = Line(LX, LY + 6, fill=False)
lines += [fl, dr]
ld_run(600, h)
take()
fu, du = int(fl.ld.unit_number), int(dr.ld.unit_number)
sidf, sidd = fu * 8 + 2, du * 8 + 3
check(ld_src(fu, 2) and ld_src(fu, 2)[0] == 0 and ld_src(du, 3) and ld_src(du, 3)[0] == 0, "loader noread: both loaders running")

# 1. sched_noread on, a client predicting drills only (sp, no spl): every loader check still read.
c0 = nr_counts()
n0 = len(fl.puts)
ld_run(600, h)
m = take()
c1 = nr_counts()
p1 = {u for _, u in fl.puts[n0 + 4:]}
check(c1["sld_nr"] == c0["sld_nr"] and not ld_mod.ldr_noread_on(), f"loader noread without spl: not in force, nothing unread ({c1})")
check(len(ld_sl_uids(m) & p1) >= len(p1) * 0.9, f"loader noread without spl: the puts reach the client in sl ({len(ld_sl_uids(m) & p1)} of {len(p1)})")
check(not any(r[3] & 8 for r in nr_sv(m, sidf) + nr_sv(m, sidd)), "loader noread without spl: no unread sv")

# 2. hello spl: after LDR_NR_STEADY hits the checks go unread (no sl of the loader's lanes and the belt next to it), the
# sv of each such check compact: the puts a lane since the check before, lane 1's and lane 2's newest ids.
h = {**h, "spl": 1}
send(h)
c0 = nr_counts()
n0 = len(fl.puts)
ld_run(900, h)
m = take()
c1 = nr_counts()
check(ld_mod.ldr_noread_on(), "loader noread: in force with sp + spl, sched_loader, sched_send")
unread = c1["sld_nr"] - c0["sld_nr"]
check(unread >= 20 and c1["sld_miss"] == c0["sld_miss"], f"loader noread: hits unread ({unread}), no misses")
svs = [r for r in nr_sv(m, sidf) if r[3] & 8]
check(len(svs) >= 15 and all(r[3] == 9 for r in svs), f"loader noread: the fill's checks told by compact sv (hit 1 + 8): {len(svs)}")
late = {u for t, u in fl.puts[n0:] if t > svs[0][2] + 2} if svs else set()
got = ld_sl_uids(m) & late
check(late and len(got) <= len(late) * 0.05, f"loader noread: the fill's puts not read after (sl has {len(got)} of {len(late)})")
ok_n = ok_id = 0
for a, b in zip(svs, svs[1:]):
    # (two puts a tick, lane 1 first: by Line.step's order; the puts since the check before, a lane)
    put = [(t, u) for t, u in fl.puts if a[2] < t <= b[2]]
    ok_n += 1 if b[4] * 2 == len(put) else 0
    if put:
        ok_id += 1 if b[6] == put[-2][1] and b[5] == put[-1][1] else 0
check(ok_n >= len(svs) - 2, f"loader noread: sv lane count = the puts a lane since the check before ({ok_n} of {len(svs) - 1})")
check(ok_id >= len(svs) - 3, f"loader noread: sv new uid / front pos = lane 1's / lane 2's newest put ({ok_id})")
dsv = [r for r in nr_sv(m, sidd) if r[3] & 8]
check(dsv and all(r[3] == 9 for r in dsv), f"loader noread: the drain's checks told by compact sv too ({len(dsv)})")
ln = str(ld_mod.report_loader(g.storage.f3d.bs))
check("noread (loaders) in force true" in ln, f"/f3d-bs sched: the loaders' line has the noread part: {ln[-160:]}")

# 3. A miss (puts missing on lane 2): read again (sl, the client told), then LDR_NR_STEADY read hits before unread again.
c0 = nr_counts()
fl.mode = "lost"
ld_run(60, h)
m = take()
fl.mode = "working"
c1 = nr_counts()
check(c1["sld_miss"] > c0["sld_miss"], f"loader noread: lost puts are misses ({c1['sld_miss'] - c0['sld_miss']})")
check(any(r[0] == sidf and not (r[3] & 8) and (r[3] & 3) == 0 for r in ld_sched_of(m)["sv"]), "loader noread: a miss's sv is not unread")
check(ld_sl_uids(m) & {u for _, u in fl.puts[-12:]}, "loader noread: a miss reads the lanes (sl)")
c0 = nr_counts()
ld_run(600, h)
take()
c1 = nr_counts()
check(c1["sld_nr_steady"] > c0["sld_nr_steady"] and c1["sld_nr"] > c0["sld_nr"],
      f"loader noread: after a miss steady hits read first, then unread again ({c1['sld_nr_steady'] - c0['sld_nr_steady']}, {c1['sld_nr'] - c0['sld_nr']})")

# 4. An actor on the belt next to the fill (an inserter picking from it): read.
ins = spawn("fast-inserter", LX + 1, LY + 1, force="player")
ins.drop_target = fl.b1
ins.drop_position = lua.table_from({"x": LX + 1.2, "y": LY + 0.2})
F["raise"]("script_raised_built", lua.table_from({"entity": ins}))
c0 = nr_counts()
ld_run(900, h)
take()
c1 = nr_counts()
shared = c1["sld_nr_shared"] - c0["sld_nr_shared"]
sf = ld_src(fu, 2)
check(shared > 0 or not sf or sf[5] == 1, f"loader noread: a belt an actor uses is read (shared {shared}, source {sf})")
F["raise"]("script_raised_destroy", lua.table_from({"entity": ins}))
ins.destroy()
ld_run(700, h)
take()

# 5. The client drops spl (live): the next check reads again.
h2 = {k: v for k, v in h.items() if k != "spl"}
send(h2)
n0 = len(fl.puts)
ld_run(300, h2)
m = take()
check(not ld_mod.ldr_noread_on(), "loader noread: a hello without spl: not in force")
p5 = {u for _, u in fl.puts[n0 + 12:]}
check(len(ld_sl_uids(m) & p5) >= len(p5) * 0.9, f"loader noread: spl dropped: the puts read again ({len(ld_sl_uids(m) & p5)} of {len(p5)})")

# 6. Rejoin with spl: the join's lanes come whole, then unread again.
h = nr_join("lnr2", spl=True)
ld_run(60, h)
m = take()
on_lanes = {u for _, u in fl.puts[-6:]}
seen = set()
for mm in of_type(m, "bs"):
    for v in mm.values():
        if isinstance(v, list):
            seen |= {x for x in v if isinstance(x, int)}
check(on_lanes & seen, f"loader noread: a rejoin gets the loader's lanes whole ({len(on_lanes & seen)} of the last puts)")
c0 = nr_counts()
ld_run(600, h)
take()
check(nr_counts()["sld_nr"] > c0["sld_nr"], "loader noread: unread again after the rejoin")

# 7. Two peers with spl: the schedule's noread state in storage stays the same on a joiner.
src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
nr_raw_next, nr_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
pa = lua.table_from({"handlers": F.handlers})
pa.storage = g.storage
pb = g.F_load_peer(str(MOD / "control.lua"))
pb.storage = g.F_deep_copy(g.storage)
pb.on_load()
nr_diff = None
nr_flat = lua.eval("function(st) local b = st.f3d and st.f3d.bs; return {b and b.src or {}, b and b.srq or {}, b and b.srcl or {}, "
                   "b and b.srcln or {}} end")
for step in range(400):
    now = int(g.game.tick) + 1
    for c in lines:
        c.step(now)
    if now % 100 == 0:
        g.F_two_packet(pa, pb, json.dumps(h), CLIENT_PORT)
    if step == 150:
        fl.mode = "lost"
    if step == 170:
        fl.mode = "working"
    g.F_two_tick(pa, pb)
    if step % 20 == 19:
        ta, tb = g.F_flatten(nr_flat(pa.storage)), g.F_flatten(nr_flat(pb.storage))
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            nr_diff = f"tick {now}: only A {sorted(la - lb)[:4]} only B {sorted(lb - la)[:4]}"
            break
F.take_sent()
check(nr_diff is None, f"two peers: the loaders' noread state in storage stays identical on a joiner: {nr_diff}")
g.storage = pa.storage
g.next, g.pairs = nr_raw_next, nr_raw_pairs

for o in ("sched_observe default", "sched_noread default", "sched_send default", "sched_loader default", "sched_world default", "sched default"):
    ld_opt(o)
send({"t": "bye"})
tick(2)
take()
lines = []
