# --- loaders on the schedule (`/f3d-bs sched_loader`, needs `sched`; belt_sim_sched.lua; belt-predict P4) --------------
# A loader is a source: kind 2 fills its belt from its chest, kind 3 drains its belt into the chest. Its puts follow its
# lane's speed (both lanes on one tick, each packed 64/256 behind the last item, put when that one is at 56 or less, at
# 120 - A); a drain takes whatever reaches its lane's end. Each is checked every few ticks (the new ids since the last
# check counted against the puts predicted; a drain's items all gone) instead of the loader and the belt next to it
# being watched every update. The loaders here follow what Factorio 2.1 does (measured, tools/belt_live/loaders.py).

fresh_world()
ld_bs = g.package.loaded["scripts.belt_sim"]
ld_mod = g.package.loaded["scripts.belt_sim_sched"]


def ld_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
LX, LY = 500.5, 300.5
LD_V = 8  # a yellow line: 8/256 a tick


ld_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                       "out[#out + 1] = {it.unique_id, it.position} end return out end")


def ld_lane(ent, ln):
    t = ld_lane_lua(ent, ln)
    return [(int(t[i][1]), float(t[i][2])) for i in range(1, len(t) + 1)]


class Line:
    """A loader and the belts by it, east: fill = chest, loader (output), belt b1, belt b2; drain = belt b2, belt b1,
    loader (input), chest. Every item moves LD_V a tick, off one piece onto the next (ids kept); stepped before each
    tick's on_tick (the state after the game's update)."""
    uid = 120000

    def __init__(self, x, y, fill=True, item="iron-plate"):
        self.fill = fill
        self.item = item
        self.mode = "working"  # working | empty | blocked | full | lost
        self.puts, self.takes = [], []
        if fill:
            self.chest = spawn("wooden-chest", x - 1.5, y, force="player")
            self.ld = spawn("loader", x, y, force="player", direction=4, type="output")
            self.b1 = spawn("transport-belt", x + 1, y, force="player", direction=4)
            self.b2 = spawn("transport-belt", x + 2, y, force="player", direction=4)
            F.link_belts(self.ld, self.b1)
            F.link_belts(self.b1, self.b2)
            self.chain = [self.ld, self.b1, self.b2]
            self.chest.insert(lua.table_from({"name": item, "count": 50}))
        else:
            self.b2 = spawn("transport-belt", x - 2, y, force="player", direction=4)
            self.b1 = spawn("transport-belt", x - 1, y, force="player", direction=4)
            self.ld = spawn("loader", x, y, force="player", direction=4, type="input")
            self.chest = spawn("wooden-chest", x + 1.5, y, force="player")
            F.link_belts(self.b2, self.b1)
            F.link_belts(self.b1, self.ld)
            self.chain = [self.b2, self.b1, self.ld]
        self.ld.loader_container = self.chest
        for ent in (self.chest, *self.chain):
            F["raise"]("script_raised_built", lua.table_from({"entity": ent}))

    def count(self):
        return int(self.chest.get_inventory(g.defines.inventory.chest).get_item_count())

    def move(self):
        v = LD_V / 256
        for k in range(len(self.chain) - 1, -1, -1):
            ent = self.chain[k]
            for ln in (1, 2):
                for uid, pos in ld_lane(ent, ln):
                    np = pos - v
                    if np >= 0:
                        F.move_on_belt(ent, ln, uid, np)
                        continue
                    F.take_from_belt(ent, ln, uid)
                    if k + 1 < len(self.chain):
                        nxt = self.chain[k + 1]
                        F.put_on_belt(nxt, ln, self.item, (0.5 if nxt.type == "loader" else 1) + np, uid)

    def step(self, now):
        if self.fill:
            if self.mode == "blocked":
                return
            self.move()
            if self.mode in ("working", "lost") and self.count() >= 2:
                put = False
                for ln in (1, 2):
                    items = ld_lane(self.ld, ln)
                    newest = max((p for _, p in items), default=None)
                    if newest is None or newest * 256 <= 56.01:
                        Line.uid += 1
                        pos = 120 / 256 if newest is None else min(120 / 256, newest + 64 / 256)
                        if self.mode == "lost" and ln == 2:
                            continue
                        F.put_on_belt(self.ld, ln, self.item, pos, Line.uid)
                        self.puts.append((now, Line.uid))
                        put = True
                if put:
                    self.chest.get_inventory(g.defines.inventory.chest).remove(lua.table_from({"name": self.item, "count": 2}))
                    if self.count() < 20 and self.mode != "empty":
                        self.chest.insert(lua.table_from({"name": self.item, "count": 30}))
        else:
            # the drain: what reaches the loader's end is taken (unless full: it stands there, the rest closing up
            # behind it); items come onto the back of b2 every 40 ticks
            v = LD_V / 256
            for ln in (1, 2):
                prev = None
                for uid, pos in sorted(ld_lane(self.ld, ln), key=lambda it: it[1]):
                    if self.mode == "working" and pos * 256 - LD_V < 0.01:
                        F.take_from_belt(self.ld, ln, uid)
                        self.takes.append((now, uid))
                        continue
                    np = pos - v if self.mode == "working" else max(pos - v, 0.0 if prev is None else prev + 0.25)
                    F.move_on_belt(self.ld, ln, uid, np)
                    prev = np
                back = max((p for _, p in ld_lane(self.ld, ln)), default=None)
                for uid, pos in sorted(ld_lane(self.b1, ln), key=lambda it: it[1]):
                    np = pos - v
                    if np < 0:
                        at = 0.5 + np
                        if back is not None and at < back + 0.25:
                            F.move_on_belt(self.b1, ln, uid, 0.0)
                            continue
                        F.take_from_belt(self.b1, ln, uid)
                        F.put_on_belt(self.ld, ln, self.item, at, uid)
                        back = at
                    else:
                        F.move_on_belt(self.b1, ln, uid, np)
                for uid, pos in sorted(ld_lane(self.b2, ln), key=lambda it: it[1]):
                    np = pos - v
                    if np < 0:
                        F.take_from_belt(self.b2, ln, uid)
                        F.put_on_belt(self.b1, ln, self.item, 1 + np, uid)
                    else:
                        F.move_on_belt(self.b2, ln, uid, np)
            if now % 40 == 0:
                for ln in (1, 2):
                    Line.uid += 1
                    F.put_on_belt(self.b2, ln, self.item, 0.9, Line.uid)

lines = []


def ld_run(n, hello=None, every=100):
    for _ in range(n):
        now = int(g.game.tick) + 1
        for c in lines:
            c.step(now)
        if hello and now % every == 0:
            send(hello)
        tick(1)


LD_KEYS = ("sld_hit", "sld_miss", "sld_checks", "sld_arms", "sld_found", "sld_polled", "sld_seek_reads", "sld_takes",
           "sched_loader_watch_skipped", "sld_miss_empty", "sld_miss_blocked", "sld_miss_full", "sld_miss_filter",
           "sld_miss_item", "sld_miss_lost", "sld_miss_late", "sld_miss_early", "sld_polled_empty", "sld_polled_blocked",
           "sld_polled_full", "sld_polled_filter", "sld_polled_misses")


def ld_counts():
    c = ld_bs.counts
    return {k: int(c[k] or 0) for k in LD_KEYS}


def ld_d(a, b, k):
    return b[k] - a[k]


ld_src_lua = lua.eval("function(u, k) local b = storage.f3d.bs; local e = b and b.src and b.src[u * 8 + k]; "
                      "if not e then return nil end; return {e.s, e.seq, e.rq or 0, e.N or 0, e.v or 0, e.pol and 1 or 0, "
                      "e.m and 1 or 0, e.nb or 0} end")


def ld_src(u, k):
    """[state, seq, rq, check interval, v, polled, seeking, neighbour unit] of source u * 8 + k, or None."""
    t = ld_src_lua(u, k)
    return [t[i] for i in range(1, 9)] if t else None


def ld_sl_uids(msgs):
    got = set()
    for m in of_type(msgs, "bs"):
        sl, i = m.get("sl", []), 0
        while i < len(sl):
            n = sl[i + 2]
            got |= {sl[i + 3 + 4 * j] for j in range(n)}
            i += 3 + 4 * n
    return got


def ld_sched_of(msgs):
    out = {"ss": [], "sv": [], "sb": []}
    for m in of_type(msgs, "bs"):
        for f, w in (("ss", 11), ("sv", 12), ("sb", 2)):
            flat = m.get(f, [])
            out[f] += [flat[i:i + w] for i in range(0, len(flat), w)]
    return out


ld_hello = {"t": "hello", "v": 1, "sid": "ldr1", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "spm": 1, "spl": 1}
send({"t": "bye"})
tick(1)
take()
send({**ld_hello, "w": 0})
send({"t": "focus", "x": fixed(LX), "y": fixed(LY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
fl = Line(LX, LY, fill=True)
dr = Line(LX, LY + 6, fill=False)
lines += [fl, dr]
ld_run(240, ld_hello)
take()
fu, du = int(fl.ld.unit_number), int(dr.ld.unit_number)

# 1. sched on, sched_loader off (the default): no loader sources, the loaders' belts watched as before.
ld_opt("sched_world off")
ld_opt("sched on")
ld_opt("sched_send off")
ld_opt("sched_noread off")
ld_opt("sched_loader off")
tick(2)
take()
c0 = ld_counts()
ld_run(300, ld_hello)
off_msgs = take()
c1 = ld_counts()
check(ld_src(fu, 2) is None and ld_src(du, 3) is None and ld_d(c0, c1, "sched_loader_watch_skipped") == 0,
      f"sched_loader off (the default): no loader kept, nothing skipped: {c1}")
check(len(ld_sl_uids(off_msgs) & {u for _, u in fl.puts}) >= 10, "sched_loader off: the fill's puts reach the client in sl")
ln = str(ld_mod.report_loader(g.storage.f3d.bs))
check("sched_loader=false" in ln and "fills=0" in ln, f"/f3d-bs sched: the loaders' line says off, none: {ln}")
print(f"  puts so far {len(fl.puts)}, takes {len(dr.takes)}")

# 2. On: both found (v measured, a check interval from the belt), then checks all hits; the watch skips them.
ld_opt("sched_loader on")
ld_run(120, ld_hello)
take()
sf, sd = ld_src(fu, 2), ld_src(du, 3)
check(sf and sf[0] == 0 and not sf[6] and sf[4] == LD_V and sf[2] == LD_V * 2 ** 18 and sf[7] == int(fl.b1.unit_number),
      f"sched_loader: the fill found, v {LD_V}, rq v * 2^18, its belt in front: {sf}")
check(sf and sf[3] == (56 + 256) // LD_V - 1, f"sched_loader: the fill's check interval from the next belt: {sf and sf[3]}")
check(sd and sd[0] == 0 and not sd[6] and sd[3] == -(-128 // LD_V) + 2, f"sched_loader: the drain found, interval len / v + 2: {sd}")
c0 = ld_counts()
n_puts0, n_takes0 = len(fl.puts), len(dr.takes)
ld_run(1200, ld_hello)
on_msgs = take()
c1 = ld_counts()
hits, misses = ld_d(c0, c1, "sld_hit"), ld_d(c0, c1, "sld_miss")
print(f"  loaders steady: puts {len(fl.puts) - n_puts0}, takes {len(dr.takes) - n_takes0}, hits {hits}, misses {misses}, "
      f"checks {ld_d(c0, c1, 'sld_checks')}, watch skipped {ld_d(c0, c1, 'sched_loader_watch_skipped')}")
check(hits >= 50 and misses == 0, f"sched_loader: steady loaders all hits (hits {hits}, misses {misses})")
check(ld_d(c0, c1, "sched_loader_watch_skipped") > 300, "sched_loader: the loaders and their belts no longer watched every update")
check(ld_d(c0, c1, "sld_checks") <= 1200 // 38 + 1200 // 18 + 6, f"sched_loader: one check an interval ({ld_d(c0, c1, 'sld_checks')})")
check(ld_d(c0, c1, "sld_takes") >= 10, f"sched_loader: the drain's takes seen at its checks ({ld_d(c0, c1, 'sld_takes')})")
new_puts = {u for t, u in fl.puts if t > int(g.game.tick) - 1150}
check(len(ld_sl_uids(on_msgs) & new_puts) >= len(new_puts) * 0.9,
      f"sched_loader: the puts still reach the client in sl (at the checks): {len(ld_sl_uids(on_msgs) & new_puts)} of {len(new_puts)}")
check(not any(ld_sched_of(on_msgs).values()), "sched_loader without sched_send: no ss / sv / sb")

# 3. sched_send: ss kinds 2 and 3 in the drills' form; the fill's puts on the ticks that form gives.
ld_opt("sched_send on")
send({"t": "bye"})
tick(2)
take()
ld_hello = {**ld_hello, "sid": "ldr2"}
send({**ld_hello, "w": 0})
send({"t": "focus", "x": fixed(LX), "y": fixed(LY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
ld_run(600, ld_hello)
sent = ld_sched_of(take())
sidf, sidd = fu * 8 + 2, du * 8 + 3
ssf = [r for r in sent["ss"] if r[0] == sidf]
ssd = [r for r in sent["ss"] if r[0] == sidd]
check(ssf and ssf[-1][1] == 2 and ssf[-1][2] == fu * 8 + 1 and ssf[-1][3] == 120 and ssf[-1][10] == 0 and ssf[-1][6] == LD_V * 2 ** 18,
      f"sched_send: the fill's ss: kind 2, its own lane, put spot 120, rate v * 2^18, running: {ssf[-1:]}")
check(ssd and ssd[-1][1] == 3 and ssd[-1][10] == 0, f"sched_send: the drain's ss: kind 3, running: {ssd[-1:]}")
if ssf:
    r0 = ssf[-1]
    want = {r0[8] + (k * 2 ** 24 - r0[7]) // r0[6] + 2 for k in range(1, 200)}
    seen = {t for t, u in fl.puts if t > r0[8] + 2}
    check(seen and seen <= want, f"ss: every put after t0 on a tick the drills' formula gives: {sorted(seen - want)[:4]}")
svf = [r for r in sent["sv"] if r[0] == sidf and r[3] == 1]
check(svf, "sv: the fill's hits sent (1st, 2nd, 4th ...)")

# 4. The chest runs empty: a miss counted empty, back to the watch (state 2); items again: armed after its back-off.
c0 = ld_counts()
fl.mode = "empty"
inv = fl.chest.get_inventory(g.defines.inventory.chest)
inv.remove(lua.table_from({"name": fl.item, "count": int(inv.get_item_count())}))
ld_run(200, ld_hello)
c1 = ld_counts()
s = ld_src(fu, 2)
check(ld_d(c0, c1, "sld_miss_empty") + ld_d(c0, c1, "sld_polled_empty") >= 1 and s and s[0] == 2 and s[5] == 1,
      f"sched_loader: an empty chest: a miss counted empty, back to the watch (state 2): {s}")
c0 = ld_counts()
ld_run(120, ld_hello)
check(ld_d(c0, ld_counts(), "sched_loader_watch_skipped") == 0 or ld_src(fu, 2)[5] == 1, "sched_loader: a polled loader is watched again")
fl.mode = "working"
fl.chest.insert(lua.table_from({"name": fl.item, "count": 50}))
ld_run(900, ld_hello)
take()
s = ld_src(fu, 2)
check(s and s[0] == 0 and s[5] == 0, f"sched_loader: items again: armed after its back-off and running: {s}")

# 5. The belt in front stops (backed up): a miss counted blocked (state 1).
c0 = ld_counts()
fl.mode = "blocked"
ld_run(200, ld_hello)
c1 = ld_counts()
s = ld_src(fu, 2)
check(ld_d(c0, c1, "sld_miss_blocked") >= 1 and s and s[0] == 1, f"sched_loader: a backed-up belt: a miss counted blocked: {s}")
fl.mode = "working"
ld_run(1500, ld_hello)
take()

# 6. Another item from the chest (its filter or what the chest holds): a miss counted item, found again with it.
c0 = ld_counts()
fl.item = "copper-plate"
fl.chest.insert(lua.table_from({"name": "copper-plate", "count": 50}))
ld_run(400, ld_hello)
c1 = ld_counts()
s = ld_src(fu, 2)
check(ld_d(c0, c1, "sld_miss_item") >= 1 and s and s[0] == 0 and ld_d(c0, c1, "sld_hit") >= 3,
      f"sched_loader: another item: a miss counted item, then hits again: {s}, {c1}")

# 7. Puts missing on one lane: misses (late), after LDR_MISS_MAX in a row back to the watch.
c0 = ld_counts()
fl.mode = "lost"
ld_run(400, ld_hello)
c1 = ld_counts()
check(ld_d(c0, c1, "sld_miss_late") >= 1 and ld_d(c0, c1, "sld_polled") >= 1,
      f"sched_loader: a lane not put on: misses, then the watch: {ld_src(fu, 2)}, {c1}")
fl.mode = "working"
ld_run(1500, ld_hello)
take()
check(ld_src(fu, 2)[0] == 0, "sched_loader: running again after its back-off")

# 8. The drain's chest full: items stand at its end, a miss counted full (state 1); a filter that doesn't pass the
# item: counted filter.
c0 = ld_counts()
dr.mode = "full"
ld_run(120, ld_hello)
c1 = ld_counts()
check(ld_d(c0, c1, "sld_miss_full") >= 1 and ld_src(du, 3)[0] == 1, f"sched_loader: a full chest: a miss counted full: {ld_src(du, 3)}")
dr.mode = "working"
ld_run(1500, ld_hello)
take()
check(ld_src(du, 3)[0] == 0, f"sched_loader: room again: the drain running: {ld_src(du, 3)}")
c0 = ld_counts()
lua.execute("function F_set_filter(e, n) F.loader_filters[e] = n end")
g.F_set_filter(dr.ld, "copper-plate")
dr.mode = "full"
ld_run(120, ld_hello)
check(ld_d(c0, ld_counts(), "sld_miss_filter") >= 1, "sched_loader: a filter the item doesn't pass: a miss counted filter")
g.F_set_filter(dr.ld, None)
dr.mode = "working"
ld_run(1500, ld_hello)
take()

# 9. Rejoin: every loader's ss again, hits again.
send({"t": "bye"})
tick(2)
take()
ld_hello = {**ld_hello, "sid": "ldr-again"}
send({**ld_hello, "w": 0})
send({"t": "focus", "x": fixed(LX), "y": fixed(LY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
c0 = ld_counts()
rj = []
for _ in range(10):
    ld_run(60, ld_hello)
    rj += take()
c1 = ld_counts()
rj_ss = {r[0] for r in ld_sched_of(rj)["ss"] if r[0] in (sidf, sidd)}
check(rj_ss == {sidf, sidd}, f"rejoin: the loaders' ss come again: {sorted(rj_ss)}")
check(ld_d(c0, c1, "sld_hit") >= 10, f"rejoin: hits again ({ld_d(c0, c1, 'sld_hit')}, misses {ld_d(c0, c1, 'sld_miss')})")

# 10. Flipped (output -> input) and loaded again: the fill dropped (gone); no drain (no belt feeds it).
fl.ld.loader_type = "input"
lines.remove(fl)
F["raise"]("script_raised_built", lua.table_from({"entity": fl.ld}))
fl_flip = []
for _ in range(4):
    ld_run(60, ld_hello)
    fl_flip += take()
gss = [r for r in ld_sched_of(fl_flip)["ss"] if r[0] == sidf]
check(ld_src(fu, 2) is None and gss and gss[-1][10] == 4, f"sched_loader: a flipped loader's fill source gone (state 4): {gss[-1:]}")
check(ld_src(fu, 3) is None, f"sched_loader: ... and no drain for it (no belt feeds it): {ld_src(fu, 3)}")

# 11. Determinism: a joining peer (fresh modules) from a copy of storage keeps the same schedule.
src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
ld_raw_next, ld_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
pa = lua.table_from({"handlers": F.handlers})
pa.storage = g.storage
pb = g.F_load_peer(str(MOD / "control.lua"))
pb.storage = g.F_deep_copy(g.storage)
pb.on_load()
ld_diff = None
ld_flat = lua.eval("function(st) local b = st.f3d and st.f3d.bs; return {b and b.src or {}, b and b.srq or {}, b and b.srcl or {}, "
                   "b and b.srcb or {}, b and b.srcln or {}} end")
for step in range(400):
    now = int(g.game.tick) + 1
    for c in lines:
        c.step(now)
    if now % 100 == 0:
        g.F_two_packet(pa, pb, json.dumps(ld_hello), CLIENT_PORT)
    if step == 200:
        dr.mode = "full"
    g.F_two_tick(pa, pb)
    if step % 20 == 19:
        ta, tb = g.F_flatten(ld_flat(pa.storage)), g.F_flatten(ld_flat(pb.storage))
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            ld_diff = f"tick {now}: only A {sorted(la - lb)[:4]} only B {sorted(lb - la)[:4]}"
            break
F.take_sent()
check(ld_diff is None, f"two peers: the loaders' schedule in storage stays identical on a joiner: {ld_diff}")
g.storage = pa.storage
g.next, g.pairs = ld_raw_next, ld_raw_pairs
dr.mode = "working"

# 12. Removed: the drain's loader gone, its source dropped, said gone (one handed back to the watch at its next look,
# its back-off).
lines.remove(dr)
F["raise"]("script_raised_destroy", lua.table_from({"entity": dr.ld}))
dr.ld.destroy()
gone = []
for _ in range(25):
    ld_run(60, ld_hello)
    gone += take()
gss = [r for r in ld_sched_of(gone)["ss"] if r[0] == sidd]
check(ld_src(du, 3) is None and gss and gss[-1][10] == 4, f"sched_loader: a removed loader's source dropped, said gone: {gss[-1:]}")

# 13. sched_loader off: the loaders dropped (gone), watched again; sched off clears the rest.
ld_opt("sched_loader off")
ld_run(30, ld_hello)
check(not g.storage.f3d.bs.srcln, "sched_loader off: the loaders' state dropped at the next tick")
c0 = ld_counts()
ld_run(120, ld_hello)
check(ld_d(c0, ld_counts(), "sched_loader_watch_skipped") == 0, "sched_loader off: nothing left to the schedule")
F.take_sent()
ld_opt("sched off")
tick(2)
check(g.storage.f3d.bs.src is None, "sched off: the schedule dropped")
ld_opt("sched_noread default")
ld_opt("sched_send default")
ld_opt("sched_loader default")
ld_opt("sched_world default")
ld_opt("sched default")
