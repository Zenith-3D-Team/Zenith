# --- drills' puts without their drop lane's read (`/f3d-bs sched_noread`, belt-predict P8; belt_sim_sched.lua) -------
# With sched + sched_send on and a client whose hello says it predicts the drills' puts (`sp` 1), a drill's put on
# schedule onto a belt only drills put on is no longer read (no sl of the drop lane, no tails): its check's sv, sent for
# every put, names the game's item (uid, position) for the client's prediction. Back to reads: two misses running,
# held past NOREAD_HOLD ticks, blocked, off, a belt something else puts on, a client that stops predicting (switched
# off live, a rejoin without `sp`), the switch off. Uses slice 34's Drill, run, counts, sched_of, sl_uids, src_of.

fresh_world()
sc_bs = g.package.loaded["scripts.belt_sim"]
nr_sched = g.package.loaded["scripts.belt_sim_sched"]
nr_opts = g.package.loaded["scripts.belt_sim_options"]
check(nr_opts.OPTIONS["sched_noread"] is True and nr_opts.OPTIONS["sched"] is True
      and nr_opts.OPTIONS["sched_send"] is True and nr_opts.OPTIONS["sched_world"] is True,
      "sched_noread defaults: sched, sched_send, sched_noread, sched_world all default to true")
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
drills = []
NX, NY = 340.5, 300.5


def nr_c(k):
    return int(sc_bs.counts[k] or 0)


def nr_join(sid, sp):
    """A new session: bye, hello (sp or not), focus, bfar. Returns the hello to repeat."""
    send({"t": "bye"})
    tick(2)
    take()
    h = {"t": "hello", "v": 1, "sid": sid, "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1}
    if sp:
        h["sp"] = 1
    send({**h, "w": 0})
    send({"t": "focus", "x": fixed(NX), "y": fixed(NY), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    return h


def nr_run(n, h):
    msgs = []
    for _ in range(n // 60):
        run(60, h)
        msgs += take()
    run(n % 60, h)
    return msgs + take()


def puts_in(d, t0):
    return {u for t, u in d.puts if t > t0}


def sv_of(msgs, sid):
    return [r for r in sched_of(msgs)["sv"] if r[0] == sid]


sc_opt("sched_world off")
sc_opt("sched on")
sc_opt("sched_send on")
sc_opt("sched_observe on")
h = nr_join("nr1", sp=False)
d = Drill(NX, NY)
drills.append(d)
nsid = int(d.e.unit_number) * 8 + 1
nr_run(600, h)

# 1. The switch on, but a client that doesn't predict (no `sp`): every put still read, as before.
sc_opt("sched_noread on")
t0 = int(g.game.tick)
m = nr_run(1200, h)
p1 = puts_in(d, t0)
check(len(p1) >= 9 and len(sl_uids(m) & p1) >= len(p1) - 1 and nr_c("sched_noread") == 0,
      f"sched_noread without hello sp: every put still read (sl {len(sl_uids(m) & p1)} of {len(p1)}, unread {nr_c('sched_noread')})")

# 2. A predicting client (hello sp): after NOREAD_STEADY hits no sl of the drop lane at a put, and every put's sv names
# the game's item (its uid, its position) as a hit.
h = {**h, "sp": 1}
run(240, h)
take()
t0 = int(g.game.tick)
u0 = nr_c("sched_noread")
m = nr_run(1800, h)
p2 = puts_in(d, t0)
unread = nr_c("sched_noread") - u0
sl2 = sl_uids(m) & p2
sv2 = sv_of(m, nsid)
sv_uids = {r[6] for r in sv2 if r[3] % 4 == 1}
check(len(p2) >= 14 and len(sl2) == 0 and unread >= len(p2) - 1,
      f"sched_noread with sp: the drop lane isn't read at the puts (sl {len(sl2)} of {len(p2)} puts, unread {unread})")
check(p2 <= sv_uids | {u for t, u in d.puts if t > int(g.game.tick) - 12},
      f"sched_noread: every put's sv is a hit naming the game's item ({len(sv_uids & p2)} of {len(p2)})")
check(sum(1 for r in sv2 if r[3] == 5) >= len(p2) - 2,
      f"sched_noread: a steady put's sv says the next put goes unread (hit 5): {sorted({r[3] for r in sv2})}")
check(all(r[7] == round(d.pos * 256) for r in sv2 if r[3] % 4 == 1),
      f"sched_noread: the sv gives the game's item's position: {sorted({r[7] for r in sv2})}")
# (Bytes a put: the sv record against the drop lane's sl it replaces, as JSON numbers.)
sv_b = sum(len(json.dumps(r)) for r in sv2) / max(1, len(sv2))
nr_c0 = nr_c("sched_put_reads")
sc_opt("sched_noread off")
t1 = int(g.game.tick)
moff = nr_run(600, h)
sl_recs = []
for mm in of_type(moff, "bs"):
    sl, i = mm.get("sl", []), 0
    while i < len(sl):
        n = sl[i + 2]
        if sl[i] == int(d.belt.unit_number) * 8 + d.line:
            sl_recs.append(sl[i:i + 3 + 4 * n])
        i += 3 + 4 * n
sl_b = sum(len(json.dumps(r)) for r in sl_recs) / max(1, len(sl_recs))
print(f"  sched_noread bytes a put (JSON): sv {sv_b:.0f} vs the drop lane's sl {sl_b:.0f} "
      f"(its lane held {sum(r[2] for r in sl_recs) / max(1, len(sl_recs)):.0f} items)")
check(nr_c("sched_put_reads") > nr_c0 and len(sl_uids(moff) & puts_in(d, t1)) >= 1,
      "sched_noread switched off: the puts are read again")
sc_opt("sched_noread on")
nr_run(600, h)

# 3. A put held past NOREAD_HOLD ticks (its spot taken): read, and its belt read a while; steady again after.
b0 = nr_c("sched_nr_back_held")
while not d.pending:
    run(1, h)
d.mode = "blocked"
run(14, h)
d.mode = "working"
t0 = int(g.game.tick)
m = nr_run(300, h)
check(nr_c("sched_nr_back_held") > b0 and len(sl_uids(m) & puts_in(d, t0 - 20)) >= 1,
      f"sched_noread: a put held 14 ticks is read and its belt goes back to reads ({nr_c('sched_nr_back_held') - b0})")
# (A short hold, a few ticks: told by its sv alone.)
nr_run(900, h)
u0 = nr_c("sched_noread")
while not d.pending:
    run(1, h)
d.mode = "blocked"
run(4, h)
d.mode = "working"
t0 = int(g.game.tick)
m = nr_run(200, h)
check(nr_c("sched_noread") > u0 and nr_c("sched_nr_back_held") == b0 + 1,
      f"sched_noread: a put held 4 ticks is still told by its sv alone (unread +{nr_c('sched_noread') - u0})")

# 4. Blocked (spot taken for long): back to reads ("blocked"); freed, read for NOREAD_QUIET ticks, then unread again.
b0 = nr_c("sched_nr_back_blocked")
d.mode = "blocked"
run(400, h)
d.mode = "working"
t0 = int(g.game.tick)
m = nr_run(500, h)
check(nr_c("sched_nr_back_blocked") > b0 and len(sl_uids(m) & puts_in(d, t0)) >= 2,
      f"sched_noread: blocked: its belt read again after (back {nr_c('sched_nr_back_blocked') - b0}, sl {len(sl_uids(m) & puts_in(d, t0))})")
nr_run(400, h)
t0 = int(g.game.tick)
m = nr_run(600, h)
check(len(sl_uids(m) & puts_in(d, t0)) == 0, "sched_noread: steady again after NOREAD_QUIET: unread again")

# 5. Two misses running (the rate changed twice): back to reads ("miss").
b0 = nr_c("sched_nr_back_miss")
d.rate = 1 / 75
nr_run(130, h)
d.rate = 1 / 50
nr_run(130, h)
d.rate = 1 / 90
nr_run(200, h)
check(nr_c("sched_nr_back_miss") > b0, f"sched_noread: two misses running put its belt back on reads ({nr_c('sched_nr_back_miss') - b0})")
d.rate = 1 / 120

# 6. Off (no power): back to reads ("off").
b0 = nr_c("sched_nr_back_off")
d.mode = "off"
run(400, h)
d.mode = "working"
d.e.status = g.defines.entity_status.working
nr_run(1200, h)
check(nr_c("sched_nr_back_off") > b0, f"sched_noread: a drill off goes back to reads ({nr_c('sched_nr_back_off') - b0})")

# 7. The client stops predicting (hello without sp, live): reads at once, every drop belt read once (the sweep).
t0 = int(g.game.tick)
w0 = nr_c("sched_nr_sweeps")
u0 = nr_c("sched_noread")
h_np = {k: v for k, v in h.items() if k != "sp"}
m = nr_run(600, h_np)
check(nr_c("sched_nr_sweeps") > w0 and nr_c("sched_noread") <= u0 + 1 and len(sl_uids(m) & puts_in(d, t0 + 100)) >= 3,
      f"sched_noread: hello without sp: reads back at once (sweeps +{nr_c('sched_nr_sweeps') - w0}, unread +{nr_c('sched_noread') - u0})")
nr_run(600, h)

# 8. Rejoin without sp: reads; rejoin with sp: unread again after NOREAD_STEADY hits.
h = nr_join("nr2", sp=False)
t0 = int(g.game.tick)
u0 = nr_c("sched_noread")
m = nr_run(900, h)
check(nr_c("sched_noread") == u0 and len(sl_uids(m) & puts_in(d, t0 + 60)) >= 4,
      f"sched_noread: a rejoin without sp gets the reads (unread +{nr_c('sched_noread') - u0})")
h = nr_join("nr3", sp=True)
nr_run(1200, h)  # (the rejoin loads and arms the drill again: steady after its first hits)
t0 = int(g.game.tick)
r0, u0 = nr_c("sched_put_reads"), nr_c("sched_noread")
m = nr_run(900, h)
# (Counted by the bridge's own counters: the rejoin's first full load of the lanes reads the belt once, not a put's read.)
check(nr_c("sched_put_reads") == r0 and nr_c("sched_noread") - u0 >= len(puts_in(d, t0)) - 1,
      f"sched_noread: a rejoin with sp: unread again (put reads +{nr_c('sched_put_reads') - r0}, unread +{nr_c('sched_noread') - u0}, puts {len(puts_in(d, t0))})")

# 9. Something else putting on the drop belt (an inserter): the belt is always read ("shared").
s0 = nr_c("sched_nr_shared")
ins = spawn("fast-inserter", NX + 1, NY - 2, force="player")
ins.drop_target = d.belt
ins.drop_position = lua.table_from({"x": NX + 0.2, "y": NY - 2 + 0.2})
F["raise"]("script_raised_built", lua.table_from({"entity": ins}))
nr_run(300, h)
t0 = int(g.game.tick)
m = nr_run(900, h)
check(nr_c("sched_nr_shared") > s0 and len(sl_uids(m) & puts_in(d, t0)) >= 4,
      f"sched_noread: a belt an inserter also drops on is read at every put (shared +{nr_c('sched_nr_shared') - s0})")
F["raise"]("script_raised_destroy", lua.table_from({"entity": ins}))
ins.destroy()
nr_run(600, h)

# 10. Determinism: a joining peer from a copy of storage keeps the same schedule and fallbacks (b.src, b.srnr) while
# drills block, change rate and the client drops `sp` and takes it again.
d2 = Drill(NX + 8, NY)
drills.append(d2)
nr_run(600, h)
src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
nr_raw_next, nr_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
pa = lua.table_from({"handlers": F.handlers})
pa.storage = g.storage
pb = g.F_load_peer(str(MOD / "control.lua"))
pb.storage = g.F_deep_copy(g.storage)
pb.on_load()
nr_diff = None
nr_flat = lua.eval("function(st) local b = st.f3d and st.f3d.bs; return {b and b.src or {}, b and b.srq or {}, "
                   "b and b.srcb or {}, b and b.srnr or {}, b and b.src_nr or false, b and b.src_rdq or {}} end")
for step in range(900):
    now = int(g.game.tick) + 1
    for dd in drills:
        dd.step(now)
    hh = h_np if 300 <= step < 450 else h
    if now % 50 == 0:
        g.F_two_packet(pa, pb, json.dumps(hh), CLIENT_PORT)
    if step == 150:
        d2.mode = "blocked"
    if step == 250:
        d2.mode = "working"
    if step == 500:
        d.rate = 1 / 80
    g.F_two_tick(pa, pb)
    if step % 20 == 19:
        ta, tb = g.F_flatten(nr_flat(pa.storage)), g.F_flatten(nr_flat(pb.storage))
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            nr_diff = f"tick {now}: only A {sorted(la - lb)[:4]} only B {sorted(lb - la)[:4]}"
            break
F.take_sent()
check(nr_diff is None, f"two peers: the noread fallbacks in storage stay identical on a joiner (b.srnr, b.src_nr): {nr_diff}")
g.storage = pa.storage
g.next, g.pairs = nr_raw_next, nr_raw_pairs
d.rate = 1 / 120

# 11. The `/f3d-bs sched` line says it.
line = str(nr_sched.report(g.storage.f3d.bs))
check("noread=true" in line and "puts unread=" in line, f"/f3d-bs sched reports noread: {line[-200:]}")
sc_opt("sched_observe default")
sc_opt("sched_noread default")
sc_opt("sched_send default")
sc_opt("sched_world default")
sc_opt("sched default")
tick(2)
send({"t": "bye"})
tick(2)
take()
drills = []
