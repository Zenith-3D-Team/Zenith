# --- whole lane groups read on one tick (`/f3d-bs grp_read`, belt_sim_group_read.lua; belt-predict P7) -------------
# With `grp`, `grp_sum` and `grp_read` on, a client whose hello says `lg`, `gs` and `gr` asks for groups (`gre`
# {l: [gid, ...]}) and gets each read whole on one tick at the next summaries' step: `bs` gr [gid, tick, lanes, seq,
# key, n, (uid, item, pos, stack) x n] a lane. Under grp_sum_units (the first group of an update always); a dissolved
# group dropped; nothing for a client without `gr` or with the switch off; the queue in storage the same on a peer.

fresh_world()
gr_bs = g.package.loaded["scripts.belt_sim"]


def gr_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def gr_of(msgs):
    """The gr records of the bs messages in msgs: [(gid, tick, lanes, seq, key, [(uid, item, pos, stack)])]."""
    out = []
    for m in of_type(msgs, "bs"):
        r = list(m.get("gr", []))
        i = 0
        while i + 6 <= len(r):
            n = r[i + 5]
            its = [tuple(r[i + 6 + 4 * j:i + 10 + 4 * j]) for j in range(n)]
            out.append((r[i], r[i + 1], r[i + 2], r[i + 3], r[i + 4], its))
            i += 6 + 4 * n
    return out


def lg_keys(msgs):
    out = {}
    for m in of_type(msgs, "bs"):
        lg = list(m.get("lg", []))
        i = 0
        while i < len(lg):
            out[lg[i]] = list(lg[i + 3:i + 3 + lg[i + 2]])
            i += 3 + lg[i + 2]
    return out


GX, GY = 700.5, 300.5
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
g.storage.f3d_bs = lua.table_from({"ins_driven": False})


def east(x, y):
    return spawn("transport-belt", x, y, force="player", direction=4)


runs = []
for r in range(3):
    run = [east(GX + k, GY + 3 * r) for k in range(4)]
    for a, b in zip(run, run[1:]):
        F.link_belts(a, b)
    for e in run:
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    runs.append(run)
U = lambda e: int(e.unit_number)
K = lambda e, i: U(e) * 8 + i
uid = [70000]
placed = {}
for run in runs:
    for e in reversed(run):
        for line in (1, 2):
            uid[0] += 1
            F.put_on_belt(e, line, "iron-plate", 0.25, uid[0])
            placed.setdefault(K(e, line), []).append(uid[0])

hello = {"t": "hello", "v": 1, "sid": "gr1", "w": 1, "z": 1, "bl": 1, "bs": 1, "lg": 1, "gs": 1, "gr": 1}
send({"t": "bye"})
tick(1)
take()
send({**hello, "w": 0})
send({"t": "focus", "x": fixed(GX), "y": fixed(GY + 3), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
gr_opt("grp on")
gr_opt("grp_sum on")
groups = {}
for _ in range(6):
    send(hello)
    tick(12)
    groups.update(lg_keys(take()))
check(len(groups) == 6, f"grp_read: six groups (three runs, two lanes): {sorted(groups)}")
gids = sorted(groups)


def ask_and_read(ids, hello_msg=hello, updates=3):
    send({"t": "gre", "l": ids})
    got = []
    for _ in range(updates):
        send(hello_msg)
        tick(6)
        got += gr_of(take())
    return got


# 1. Off (the default): a gre is ignored, nothing kept or sent.
off = ask_and_read([gids[0]])
check(not off and (g.storage.f3d.bs.grp.grq is None or len(list(g.storage.f3d.bs.grp.grq.values())) == 0),
      f"grp_read off: no gr, nothing queued: {off[:1]}")

# 2. On: the group read whole on one tick, its lanes in order with their items.
gr_opt("grp_read on")
got = ask_and_read([gids[0]])
mine = [r for r in got if r[0] == gids[0]]
keys = groups[gids[0]]
check(len(mine) == len(keys) and {r[1] for r in mine} and len({r[1] for r in mine}) == 1,
      f"grp_read: every lane of the group, all on one tick: {[(r[1], r[3], r[4]) for r in mine]}")
check([r[4] for r in sorted(mine, key=lambda r: r[3])] == keys and all(r[2] == len(keys) for r in mine),
      f"grp_read: lanes front first by seq, lanes = the read's size: {[(r[3], r[4], r[2]) for r in mine]} want {keys}")
check(all([it[0] for it in r[5]] == placed.get(r[4], []) and all(it[3] == 1 for it in r[5]) for r in mine),
      f"grp_read: each lane's items as the game has them: {[(r[4], r[5]) for r in mine]}")
check(int(gr_bs.counts.gr_served or 0) == 1, f"grp_read: counted served: {gr_bs.counts.gr_served}")

# 3. Under the units: three groups asked with a small budget come one an update, oldest first; once each.
gr_opt("grp_sum_units 4")
send({"t": "gre", "l": [gids[1], gids[2], gids[3], gids[1]]})
order = []
for _ in range(5):
    send(hello)
    tick(6)
    recs = gr_of(take())
    order.append(sorted({r[0] for r in recs}))
check(order[:3] == [[gids[1]], [gids[2]], [gids[3]]] and not any(order[3:]),
      f"grp_read: one group an update under the units, in the order asked, once each: {order}")
gr_opt("grp_sum_units default")

# 4. A group dissolved before it is read is dropped (the front belt of run 2 removed).
front = runs[2][3]
dead = [K(front, 1), K(front, 2)]
check(all(d in groups for d in dead), "grp_read: run 2's front lanes are groups")
send({"t": "gre", "l": dead})
F["raise"]("script_raised_destroy", lua.table_from({"entity": front}))
front.destroy()
d0 = int(gr_bs.counts.gr_dead or 0)
after = []
for _ in range(4):
    send(hello)
    tick(6)
    after += gr_of(take())
check(not [r for r in after if r[0] in dead] and int(gr_bs.counts.gr_dead or 0) - d0 == 2,
      f"grp_read: a dissolved group's read dropped: {[r[0] for r in after]} dead {int(gr_bs.counts.gr_dead or 0) - d0}")

# 5. A client whose hello doesn't say gr (or binary below 8): nothing.
nogr = {**hello}
del nogr["gr"]
send(nogr)
tick(12)
take()
none = ask_and_read([gids[0]], nogr)
check(not none, f"grp_read: no gr to a client whose hello doesn't say gr: {none[:1]}")
v7 = ask_and_read([gids[0]], {**hello, "bin": 7})
check(not v7, f"grp_read: no gr to a binary client of wire version 7: {v7[:1]}")

# 5b. grp_nopc / grp_norun (belt-predict P7 round 2): for a client whose hello says `vl`, belts inside a settled group
# get no drift checks; the groups' end belts keep theirs; a group asked for is unsettled for SETTLE ticks.
gq = g.package.loaded["scripts.belt_sim_group_read"]
vl = {**hello, "vl": 1}
send(vl)
tick(12)
take()
mid, end_ = runs[0][1], runs[0][3]
gr_opt("grp_read on")


def pc_units(msgs):
    out = set()
    for m in of_type(msgs, "bs"):
        pc = list(m.get("pc", []))
        for i in range(0, len(pc), 5):
            out.add(pc[i] // 8)
    return out


base_pc = set()
for _ in range(40):
    send(vl)
    tick(6)
    base_pc |= pc_units(take())
gr_opt("grp_nopc on")
gr_opt("grp_norun on")
mids = {U(r[1]) for r in runs[:2]} | {U(r[2]) for r in runs[:2]}
for _ in range(110):  # (past SETTLE since the asks above)
    send(vl)
    tick(6)
    take()
s0 = int(gr_bs.counts.pc_grp_skipped or 0)
on_pc = set()
for _ in range(40):
    send(vl)
    tick(6)
    on_pc |= pc_units(take())
quiet = [u for u in mids if gq.quiet_unit(g.storage.f3d.bs, u, int(g.game.tick))]
check(quiet and not (on_pc & set(quiet)) and int(gr_bs.counts.pc_grp_skipped or 0) > s0,
      f"grp_nopc: no drift checks for belts inside settled groups: quiet {sorted(quiet)} checked {sorted(on_pc & set(quiet))}")
check(not gq.quiet_unit(g.storage.f3d.bs, U(runs[0][0]), int(g.game.tick)) and not gq.quiet_unit(g.storage.f3d.bs, U(end_), int(g.game.tick)),
      "grp_nopc: a group's end belts keep their checks")
send({"t": "gre", "l": [K(end_, 1)]})
send(vl)
tick(6)
take()
check(not gq.quiet_unit(g.storage.f3d.bs, U(mid), int(g.game.tick)), "grp_nopc: a group asked for is unsettled, its belts checked")
# (A group the client holds unsettled, `gre` u 1: not read, but unsettled here too.)
q1 = runs[1][1]
check(gq.quiet_unit(g.storage.f3d.bs, U(q1), int(g.game.tick)), "grp_nopc: run 1's middle belt quiet before")
s1 = int(gr_bs.counts.gr_served or 0)
send({"t": "gre", "l": [K(runs[1][3], 1), K(runs[1][3], 2)], "u": 1})
got_u = []
for _ in range(3):
    send(vl)
    tick(6)
    got_u += gr_of(take())
check(not got_u and int(gr_bs.counts.gr_served or 0) == s1 and not gq.quiet_unit(g.storage.f3d.bs, U(q1), int(g.game.tick)),
      f"gre u 1: nothing read, the groups unsettled (their belts checked again): {got_u[:1]}")
send(hello)
tick(6)
take()
check(not gq.quiet_unit(g.storage.f3d.bs, U(runs[1][1]), int(g.game.tick)), "grp_nopc: nothing quiet for a client not saying vl")
gr_opt("grp_nopc off")
gr_opt("grp_norun off")

# 6. Rejoin: a new client asking gets its read.
send({"t": "bye"})
tick(2)
take()
hello2 = {**hello, "sid": "gr2"}
send({**hello2, "w": 0})
send({"t": "focus", "x": fixed(GX), "y": fixed(GY + 3), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
for _ in range(6):
    send(hello2)
    tick(12)
    take()
again = ask_and_read([gids[0]], hello2)
check(len([r for r in again if r[0] == gids[0]]) == len(groups[gids[0]]), f"grp_read: after a rejoin a read comes: {again[:1]}")

# 7. Determinism: the asked queue and its serving the same on a joining peer (fresh modules) over 200 ticks.
src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
gr_raw_next, gr_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
control_path = str(MOD / "control.lua")
pa = lua.table_from({"handlers": F.handlers})
pa.storage = g.storage
pb = g.F_load_peer(control_path)
pb.storage = g.F_deep_copy(g.storage)
pb.on_load()
gr_diff = None
flat_gr = lua.eval("function(st) local g = st.f3d and st.f3d.bs and st.f3d.bs.grp or {}; "
                   "return {g.grq or {}, g.grqs or {}, g.ring or {}, g.gsig or {}, g.glastgre or {}} end")
for step in range(200):
    if step % 50 == 0:
        g.F_two_packet(pa, pb, json.dumps(hello2), CLIENT_PORT)
    if step % 40 == 10:
        g.F_two_packet(pa, pb, json.dumps({"t": "gre", "l": gids[:2]}), CLIENT_PORT)
    g.F_two_tick(pa, pb)
    if step % 10 == 9:
        ta, tb = g.F_flatten(flat_gr(pa.storage)), g.F_flatten(flat_gr(pb.storage))
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            gr_diff = f"step {step}: only A {sorted(la - lb)[:4]} only B {sorted(lb - la)[:4]}"
            break
F.take_sent()
check(gr_diff is None, f"two peers: the group reads' queue in storage stays identical on a joiner: {gr_diff}")
g.storage = pa.storage
g.next, g.pairs = gr_raw_next, gr_raw_pairs

gr_opt("grp_read off")
gr_opt("grp_sum off")
gr_opt("grp off")
send({"t": "bye"})
tick(2)
g.storage.f3d_bs = None
take()

# HRUN instant lossless decompression on `gre`: active HRUN drops to state=0 and emits atomic `gr` with genuine UIDs.
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
gr_opt("grp on")
gr_opt("grp_sum on")
gr_opt("grp_read on")
gr_opt("hrun_compress on")
hr_h = {"t": "hello", "v": 1, "sid": "hr-gre", "w": 0, "z": 1, "bl": 1, "bs": 1, "lg": 1, "gs": 1, "gr": 1, "gh": 1}
send(hr_h)
tick(2)
take()
hr_h = {**hr_h, "w": 1}
send(hr_h)
send({"t": "focus", "x": fixed(GX), "y": fixed(GY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
hr_chain = [spawn("transport-belt", GX + k, GY, force="player", direction=4) for k in range(4)]
for a, b in zip(hr_chain, hr_chain[1:]):
    F.link_belts(a, b)
for k, ent in enumerate(hr_chain):
    for j in range(4):
        F.put_on_belt(ent, 1, "iron-plate", 0.125 + 0.25 * j, 43900 + k * 4 + j)
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
tick(30)
take()
hr_gid = int(lua.eval("function() return next(storage.f3d.bs.grp and storage.f3d.bs.grp.hr or {}) or 0 end")())
check(hr_gid > 0 and int(lua.eval("function(a1) return storage.f3d.bs.grp.hr[a1].state end")(hr_gid)) > 0,
      f"43_belt_group_read HRUN promoted group {hr_gid}")
send({"t": "gre", "l": [hr_gid]})
tick(6)
gre_msgs = of_type(take(), "bs")
gr_recs = [m["gr"] for m in gre_msgs if m.get("gr")]
gh_off = [m["gh"] for m in gre_msgs if m.get("gh")]
hr_st_after = int(lua.eval("function(a1) return storage.f3d.bs.grp.hr[a1] and storage.f3d.bs.grp.hr[a1].state or -1 end")(hr_gid))
check(hr_st_after == 0 and len(gr_recs) >= 1 and any(r[i + 2] // 8 == 0 for r in gh_off for i in range(0, len(r), 8)),
      f"HRUN gre triggers instant decompression: state={hr_st_after}, gr_msgs={len(gr_recs)}, gh_off={gh_off}")
for name in ("hrun_compress", "grp_read", "grp_sum", "grp"):
    gr_opt(name + " default")
send({"t": "bye"})
tick(2)
g.storage.f3d_bs = None
take()
