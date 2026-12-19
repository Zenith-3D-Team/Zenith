# --- lane groups' summaries (`/f3d-bs grp_sum`, belt_sim_group_sum.lua; belt-predict P6) -----------------------------
# With `grp` and `grp_sum` on, a client whose hello says `lg` and `gs` gets `bs` gs records [gid, tick, count, front uid,
# front pos, hash]: a light one (count < 0, the front and back lanes) when a group's boundary lanes' cheap check changed,
# a full one (every lane) once a beat a group, round-robin under grp_sum_units; at a drill's put with grp_sum_sched.
# Kept in storage.f3d.bs.grp per client, the same on a joining peer.

fresh_world()
gs_bs = g.package.loaded["scripts.belt_sim"]


def gs_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def gs_of(msgs):
    """The gs records of the bs messages in msgs: [(gid, tick, count, uid, pos, hash)]."""
    out = []
    for m in of_type(msgs, "bs"):
        r = m.get("gs", [])
        for i in range(0, len(r), 6):
            out.append(tuple(r[i:i + 6]))
    return out


def lg_keys(msgs):
    out = {}
    for m in of_type(msgs, "bs"):
        lg = m.get("lg", [])
        i = 0
        while i < len(lg):
            out[lg[i]] = list(lg[i + 3:i + 3 + lg[i + 2]])
            i += 3 + lg[i + 2]
    return out


GX, GY = 600.5, 200.5
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
g.storage.f3d_bs = lua.table_from({"ins_driven": False})


def east(x, y):
    return spawn("transport-belt", x, y, force="player", direction=4)


runs = []
for r in range(4):
    run = [east(GX + k, GY + 3 * r) for k in range(4)]
    for a, b in zip(run, run[1:]):
        F.link_belts(a, b)
    for e in run:
        F["raise"]("script_raised_built", lua.table_from({"entity": e}))
    runs.append(run)
U = lambda e: int(e.unit_number)
K = lambda e, i: U(e) * 8 + i
uid = [50000]


def put(belt, line, pos, count=None):
    uid[0] += 1
    F.put_on_belt(belt, line, "iron-plate", pos, uid[0], None, None, count)
    return uid[0]


# Items front first on each lane (the fake's contents keep their order: the game's are front first).
items = {}
for r, run in enumerate(runs):
    for e in reversed(run):
        for line in (1, 2):
            items.setdefault(K(e, line), []).append((put(e, line, 0.25), 1))
            if r == 1:
                items[K(e, line)].append((put(e, line, 0.75, 3), 3))


IRON = int(g.package.loaded["scripts.registry"].item_id("iron-plate"))


def expect(keys, light=False):
    """The summary over lanes `keys` front first (light: the front and back lanes), as the bridge makes it: count, id
    hash, the front's place along the group (the lanes' lengths before its own), hash of kinds and stacks (P7)."""
    n, ih, fp, h = 0, 0, -1, 0
    off = 0
    ln = g.storage.f3d.bs.grp.ln
    for j, k in enumerate(keys):
        if not light or j == 0 or j == len(keys) - 1:
            for i, (u, st) in enumerate(items.get(k, [])):
                if n == 0:
                    fp = off + (64 if i == 0 else 192)
                n += 1
                ih = (ih * 31 + u * 4 + min(4, st)) % 2 ** 31
                h = (h * 31 + IRON * 8 + min(4, st)) % 2 ** 31
        off += int(ln[k][8])
    return n, ih, fp, h


hello = {"t": "hello", "v": 1, "sid": "gs1", "w": 1, "z": 1, "bl": 1, "bs": 1, "lg": 1, "gs": 1}
send({"t": "bye"})
tick(1)
take()
send({**hello, "w": 0})
send({"t": "focus", "x": fixed(GX), "y": fixed(GY + 4), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
gs_opt("grp on")
groups = {}
for _ in range(6):
    send(hello)
    tick(12)
    groups.update(lg_keys(take()))
check(len(groups) == 8, f"grp_sum: eight groups (four runs, two lanes) to summarise: {sorted(groups)}")
off = []
for _ in range(10):
    send(hello)
    tick(12)
    off += gs_of(take())
check(not off and g.storage.f3d.bs.grp.ring is None, f"grp_sum off (the default): no gs, nothing kept: {off[:2]}")

# 1. On: every group's full summary within a beat, each matching its lanes; never all on one tick.
gs_opt("grp_sum on")
gs_opt("grp_beat 60")
full = []
for _ in range(15):
    send(hello)
    tick(6)
    full += [r for r in gs_of(take()) if r[2] >= 0]
by_gid = {}
for r in full:
    by_gid.setdefault(r[0], []).append(r)
check(set(by_gid) == set(groups), f"grp_sum: a full summary for every group within the beat: {sorted(by_gid)} / {sorted(groups)}")
bad = [r for r in full if (r[2], r[3], r[4], r[5]) != expect(groups[r[0]])]
check(not bad, f"grp_sum: full summaries count, front and hash the lanes front first: {bad[:2]} want {[expect(groups[r[0]]) for r in bad[:2]]}")
per_tick = {}
for r in full:
    per_tick[r[1]] = per_tick.get(r[1], 0) + 1
check(max(per_tick.values()) < len(groups), f"grp_sum: the beat round-robin, never every group on one tick: {per_tick}")
gaps = [b[1] - a[1] for v in by_gid.values() for a, b in zip(v, v[1:])]
check(gaps and min(gaps) >= 60, f"grp_sum: a group's full summaries a beat apart at least: {sorted(gaps)[:4]}")

# 2. Light: an item put at the front of one group's front lane: a light summary (front and back lanes) on its next update.
gid0 = K(runs[0][3], 1)
keys0 = groups[gid0]
take()
items[gid0].append((put(runs[0][3], 1, 0.9), 1))
# (At the lane's back: the fake keeps its contents in the order put, the game front first.)
light = []
for _ in range(3):
    send(hello)
    tick(6)
    light += [r for r in gs_of(take()) if r[2] < 0]
mine = [r for r in light if r[0] == gid0]
want = expect(keys0, light=True)
check(mine and (-1 - mine[0][2], mine[0][3], mine[0][5]) == (want[0], want[1], want[3]) and mine[0][4] == 64,
      f"grp_sum: a light summary when a boundary lane changed, over the front and back lanes: {mine[:1]} want {want}")
check(not [r for r in light if r[0] != gid0], f"grp_sum: no light summary for groups whose ends didn't change: {light}")

# 3. Under a small budget: a few groups an update, the rest the next (round-robin), all looked at in time.
gs_opt("grp_sum_units 12")
c0 = int(gs_bs.counts.gs_checks or 0)
send(hello)
tick(6)
take()
c1 = int(gs_bs.counts.gs_checks or 0)
check(0 < c1 - c0 < len(groups), f"grp_sum_units: fewer than every group's ends checked an update under the budget: {c1 - c0}")
for _ in range(8):
    send(hello)
    tick(6)
take()
gr = g.storage.f3d.bs.grp
check(int(gs_bs.counts.gs_checks or 0) - c1 >= len(groups), "grp_sum_units: the cursor goes round, every group checked over a few updates")
gs_opt("grp_sum_units default")

# 4. A client without `gs` in its hello, or binary below wire version 8: none.
nogs = {**hello}
del nogs["gs"]
# (An update's parts already made before the hello may still be on their way: one update let go first.)
send(nogs)
tick(12)
take()
none = []
for _ in range(12):
    send(nogs)
    tick(6)
    none += gs_of(take())
check(not none, f"grp_sum: no gs to a client whose hello doesn't say gs: {none[:2]}")
v7 = []
for _ in range(12):
    send({**hello, "bin": 7})
    tick(6)
    v7 += gs_of(take())
check(not v7, f"grp_sum: no gs to a binary client of wire version 7: {v7[:2]}")

# 5. Rejoin (bye, a new hello): summaries again, the groups sent again.
send({"t": "bye"})
tick(2)
take()
send({**hello, "w": 0, "sid": "gs2"})
send({"t": "focus", "x": fixed(GX), "y": fixed(GY + 4), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
again, regroup = [], {}
hello2 = {**hello, "sid": "gs2"}
for _ in range(20):
    send(hello2)
    tick(6)
    msgs = take()
    again += [r for r in gs_of(msgs) if r[2] >= 0]
    regroup.update(lg_keys(msgs))
check(set(r[0] for r in again) == set(groups) and set(regroup) == set(groups),
      f"grp_sum: after a rejoin the groups and their summaries come again: {sorted(set(r[0] for r in again))}")

# 6. A build dissolves a group: the front belt of run 2 removed; its gid's summaries stop, the new front's start.
front = runs[2][3]
old_gids = [K(front, 1), K(front, 2)]
F["raise"]("script_raised_destroy", lua.table_from({"entity": front}))
front.destroy()
after, newg = [], {}
for _ in range(20):
    send(hello2)
    tick(6)
    msgs = take()
    after += gs_of(msgs)
    newg.update(lg_keys(msgs))
late = [r for r in after if r[0] in old_gids and r[1] > int(g.game.tick) - 100]
check(not late, f"grp_sum: a dissolved group's summaries stop: {late[:2]}")
check(K(runs[2][2], 1) in newg and any(r[0] == K(runs[2][2], 1) for r in after),
      f"grp_sum: the group formed again (new lg) is summed up under its new id: {sorted(newg)}")
gr = g.storage.f3d.bs.grp
check(all(g_ is None for g_ in (gr.gsig[old_gids[0]], gr.glast[old_gids[0]])),
      "grp_sum: a dissolved group's checks are forgotten in storage")

# 6b. grp_sum_sched: a drill on the schedule putting on a belt that leads into a run: at each put found on time, the
# light summary of the group its lane leads into (the drill's belt, an actor belt, is in no group), on the put's tick.
ST = g.defines.entity_status
DX, DY = GX + 1.5, GY + 15.5
d_e = spawn("electric-mining-drill", DX, DY, force="player")
d_belt = east(DX, DY - 2)
d_run = [east(DX + 1 + k, DY - 2) for k in range(2)]
F.link_belts(d_belt, d_run[0])
F.link_belts(d_run[0], d_run[1])
d_e.drop_position = lua.table_from({"x": DX, "y": DY - 2 + 0.2})
d_e.drop_target = d_belt
d_e.status = ST.working
for ent in [d_belt] + d_run + [d_e]:
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
gs_opt("sched on")
gs_opt("grp_sum_sched on")
# (sched_plain_reads: the drill is on the schedule only for a client that predicts drills, hello sp)
hello2 = {**hello2, "sp": 1}
d_p = [0.0, False]
d_puts = []


def d_run_ticks(n):
    for _ in range(n):
        now = int(g.game.tick) + 1
        if d_p[1]:
            uid[0] += 1
            F.put_on_belt(d_belt, 2, "iron-ore", 0.47, uid[0])
            d_puts.append(now)
            d_p[1] = False
        d_p[0] += 1 / 120
        if d_p[0] > 1:
            d_p[0] -= 1
            d_p[1] = True
        d_e.mining_progress = d_p[0]
        if now % 60 == 0:
            send(hello2)
        tick(1)


d_run_ticks(300)
take()
s0 = int(gs_bs.counts.gs_sched or 0)
d_run_ticks(600)
got = gs_of(take())
s1 = int(gs_bs.counts.gs_sched or 0)
d_gid = K(d_run[1], 2)
at_puts = [r for r in got if r[0] == d_gid and r[2] < 0 and r[1] in d_puts]
check(s1 - s0 >= 3 and len(at_puts) >= 3,
      f"grp_sum_sched: a light summary of the group a put's lane leads into, on the put's tick: {s1 - s0} {at_puts[:2]} puts {d_puts[-5:]}")
gs_opt("grp_sum_sched default")
gs_opt("sched default")

# 7. Determinism: a joining peer (fresh modules) from a copy of storage keeps the same summaries' state over 300 ticks.
src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
gs_raw_next, gs_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
control_path = str(MOD / "control.lua")
pa = lua.table_from({"handlers": F.handlers})
pa.storage = g.storage
pb = g.F_load_peer(control_path)
pb.storage = g.F_deep_copy(g.storage)
pb.on_load()
gs_diff = None
flat_gs = lua.eval("function(st) local g = st.f3d and st.f3d.bs and st.f3d.bs.grp or {}; "
                   "return {g.ring or {}, g.gsig or {}, g.glast or {}, g.gri or 0, g.gbi or 0} end")
for step in range(300):
    if step % 50 == 0:
        g.F_two_packet(pa, pb, json.dumps(hello2), CLIENT_PORT)
    if step == 120:
        put(runs[3][3], 2, 0.05)
    g.F_two_tick(pa, pb)
    if step % 20 == 19:
        ta, tb = g.F_flatten(flat_gs(pa.storage)), g.F_flatten(flat_gs(pb.storage))
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            gs_diff = f"step {step}: only A {sorted(la - lb)[:4]} only B {sorted(lb - la)[:4]}"
            break
F.take_sent()
check(gs_diff is None, f"two peers: the summaries' state in storage stays identical on a joiner: {gs_diff}")
g.storage = pa.storage
g.next, g.pairs = gs_raw_next, gs_raw_pairs

# 8. Off again: no more summaries.
gs_opt("grp_sum off")
tail = []
for _ in range(12):
    send(hello2)
    tick(6)
    tail += gs_of(take())
check(not tail, f"grp_sum off: no more gs: {tail[:2]}")

# HRUN quick check inside group_sum: 4-belt packed homogeneous group emits `gh` only when hello says gh=1.
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
gs_opt("grp on")
gs_opt("hrun_compress on")
hr_h = {"t": "hello", "v": 1, "sid": "gs-hrun", "w": 0, "z": 1, "bl": 1, "bs": 1, "lg": 1, "gh": 0}
send(hr_h)
tick(2)
take()
send({**hr_h, "w": 1})
send({"t": "focus", "x": fixed(GX), "y": fixed(GY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
hr_bus = [spawn("transport-belt", GX + k, GY, force="player", direction=4) for k in range(4)]
for a, b in zip(hr_bus, hr_bus[1:]):
    F.link_belts(a, b)
for k, ent in enumerate(hr_bus):
    for j in range(4):
        F.put_on_belt(ent, 1, "iron-plate", 0.125 + 0.25 * j, 42800 + k * 4 + j)
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
tick(30)
no_gh = [m.get("gh") for m in of_type(take(), "bs") if m.get("gh")]
check(not no_gh, f"hrun_compress: no gh emitted when hello lacks gh=1: {no_gh[:2]}")
send({**hr_h, "w": 1, "gh": 1})
hr_msgs = []
for _ in range(8):
    tick(6)
    hr_msgs += of_type(take(), "bs")
gh_rows = [m["gh"] for m in hr_msgs if m.get("gh")]
check(len(gh_rows) >= 1 and gh_rows[0][2] // 8 > 0 and gh_rows[0][2] % 8 == 1,
      f"hrun_compress: emits gh when hello has gh=1: {gh_rows[:2]}")

gs_opt("hrun_compress default")
gs_opt("grp_beat default")
gs_opt("grp off")
send({"t": "bye"})
tick(2)
g.storage.f3d_bs = None
take()
