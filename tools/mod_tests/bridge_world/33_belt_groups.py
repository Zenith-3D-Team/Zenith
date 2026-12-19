# --- lane groups (`/f3d-bs grp`, belt_sim_group.lua; lane-group verification T1) ----------------------------------
# The bridge works out lane groups from the belt records it keeps (feeds, feeders, per-lane outs) and sends their
# membership (`bs` lg: [gid, flags, n, key x n]) with the lanes' lm, to a client whose hello says `lg`. Cut at
# splitters and loaders (their lanes in no group), speed changes, side-loads, actor belts and lanes leading out;
# undergrounds' hidden lines are members; loops cut at their lowest key; soft cuts every 256 lanes; groups formed
# again round a belt built or removed; each client its own.

fresh_world()
grp_bs = g.package.loaded["scripts.belt_sim"]
grp_mod = g.package.loaded["scripts.belt_sim_group"]


def grp_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def lg_of(msgs):
    """{gid: (flags, [keys])} over the lg of the bs messages in msgs (later ones win), and the lg records seen."""
    out, n = {}, 0
    for m in of_type(msgs, "bs"):
        lg = m.get("lg", [])
        i = 0
        while i < len(lg):
            gid, fl, k = lg[i], lg[i + 1], lg[i + 2]
            out[gid] = (fl, list(lg[i + 3:i + 3 + k]))
            n += 1
            i += 3 + k
    return out, n


GX, GY = 200.5, 200.5
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
g.storage.f3d_bs = lua.table_from({"ins_driven": False})


def east(x, y, name="transport-belt"):
    return spawn(name, x, y, force="player", direction=4)


def chain(belts):
    for a, b in zip(belts, belts[1:]):
        F.link_belts(a, b)


# 1. A straight run of five belts.
run = [east(GX + k, GY) for k in range(5)]
chain(run)
# 2. A speed change: three belts, then two fast ones.
tier = [east(GX + k, GY + 4, "fast-transport-belt" if k >= 3 else "transport-belt") for k in range(5)]
chain(tier)
# 3. A splitter between two belts.
sp_in = east(GX, GY + 8)
sp = spawn("splitter", GX + 1, GY + 8, force="player", direction=4)
sp_out = east(GX + 2, GY + 8)
chain([sp_in, sp, sp_out])
# 4. A side-load: a belt heading south into the middle of three heading east (into their north lane, line 1).
side = [east(GX + k, GY + 12) for k in range(3)]
chain(side)
feeder = spawn("transport-belt", GX + 1, GY + 11, force="player", direction=8)
F.link_belts(feeder, side[1])
# 5. An underground: a belt, an entrance, its exit three tiles on, a belt.
u0 = east(GX, GY + 16)
u_in = spawn("underground-belt", GX + 1, GY + 16, force="player", direction=4, type="input")
u_out = spawn("underground-belt", GX + 4, GY + 16, force="player", direction=4, type="output")
u3 = east(GX + 5, GY + 16)
F.link_belts(u0, u_in)
F.pair_undergrounds(u_in, u_out)
F.link_belts(u_out, u3)
# 6. Actor belts in a run: an inserter takes from the third (its pickup belt, and the one behind it, are watched).
act = [east(GX + k, GY + 20) for k in range(4)]
chain(act)
act_ins = spawn("inserter", GX + 2, GY + 21, force="player")
act_ins.pickup_target = act[2]
for e in run + tier + [sp_in, sp, sp_out] + side + [feeder, u0, u_in, u_out, u3] + act + [act_ins]:
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

U = lambda e: int(e.unit_number)
K = lambda e, i: U(e) * 8 + i


def grp_hello(w=1):
    send({"t": "hello", "v": 1, "sid": "grp1", "w": w, "z": 1, "bl": 1, "bs": 1, "lg": 1})


send({"t": "bye"})
tick(1)
take()
grp_hello(0)
send({"t": "focus", "x": fixed(GX), "y": fixed(GY + 10), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
tick(30)
off_msgs = take()
_, off_n = lg_of(off_msgs)
check(off_n == 0 and g.storage.f3d.bs.grp is None, f"grp off (the default): no lg sent and nothing kept: {off_n}")
grp_opt("grp on")
groups = {}
lg_n = 0
for _ in range(10):
    grp_hello()
    tick(12)
    got, n = lg_of(take())
    groups.update(got)
    lg_n += n
by_lane = {}
for gid, (fl, keys) in groups.items():
    for k in keys:
        by_lane[k] = gid
gr = lambda e, i: groups.get(by_lane.get(K(e, i)), (None, []))
check(lg_n > 0, f"grp on: lg sent with the lanes' meta: {lg_n} records")
for i in (1, 2):
    check(gr(run[4], i) == (0, [K(e, i) for e in reversed(run)]),
          f"grp: a straight run is one group a line, front (the exit end) first, its id the front lane: {gr(run[4], i)}")
    check(gr(tier[4], i)[1] == [K(tier[4], i), K(tier[3], i)] and gr(tier[2], i)[1] == [K(tier[k], i) for k in (2, 1, 0)],
          f"grp: cut where the belt's speed changes: {gr(tier[4], i)} / {gr(tier[2], i)}")
    check(gr(sp_in, i)[1] == [K(sp_in, i)] and gr(sp_out, i)[1] == [K(sp_out, i)] and K(sp, i) not in by_lane,
          f"grp: cut at a splitter, whose lanes are in no group: {gr(sp_in, i)} {gr(sp_out, i)}")
    check(gr(u3, i)[1] == [K(u3, i), K(u_out, i), K(u_in, i + 2), K(u_in, i), K(u0, i)] and K(u_out, i + 2) not in by_lane,
          f"grp: an underground's hidden line is a member, its exit's unused lines in none: {gr(u3, i)}")
    check(gr(act[3], i)[1] == [K(act[3], i)] and gr(act[0], i)[1] == [K(act[0], i)]
          and K(act[1], i) not in by_lane and K(act[2], i) not in by_lane,
          f"grp: cut at actor belts (an inserter's pickup belt and the one behind it), their lanes in no group: {gr(act[3], i)} {gr(act[0], i)}")
check(gr(side[2], 1)[1] == [K(side[2], 1), K(side[1], 1)] and gr(side[0], 1)[1] == [K(side[0], 1)]
      and gr(side[2], 2)[1] == [K(e, 2) for e in reversed(side)],
      f"grp: a side-load cuts the lane it goes into behind it, the other lane runs on: {gr(side[2], 1)} {gr(side[0], 1)} {gr(side[2], 2)}")
check(gr(feeder, 1)[1] == [K(feeder, 1)] and gr(feeder, 2)[1] == [K(feeder, 2)],
      f"grp: the side-loading belt's lanes end there: {gr(feeder, 1)} {gr(feeder, 2)}")
counts = str(grp_bs.option_command("groups")[1])
check("grp=true" in counts and f"groups={len([1 for _ in g.storage.f3d.bs.grp.mem.values()])}" in counts,
      f"/f3d-bs groups says the counts: {counts}")
# Built: a sixth belt on the run's front: the run's groups form again, the new belt their front.
run6 = east(GX + 5, GY)
F.link_belts(run[4], run6)
F["raise"]("script_raised_built", lua.table_from({"entity": run6}))
built = {}
for _ in range(4):
    grp_hello()
    tick(12)
    built.update(lg_of(take())[0])
check(all(built.get(K(run6, i)) == (0, [K(e, i) for e in reversed(run + [run6])]) for i in (1, 2)),
      f"grp: a belt built at a run's front: the group formed again with it its front: {[built.get(K(run6, i)) for i in (1, 2)]}")
# Removed: the middle belt of the run: two groups each side, sent.
F["raise"]("script_raised_destroy", lua.table_from({"entity": run[2]}))
run[2].destroy()
cut = {}
for _ in range(4):
    grp_hello()
    tick(12)
    cut.update(lg_of(take())[0])
check(all(cut.get(K(run6, i)) == (0, [K(run6, i), K(run[4], i), K(run[3], i)]) and cut.get(K(run[1], i)) == (0, [K(run[1], i), K(run[0], i)])
          for i in (1, 2)),
      f"grp: a belt removed mid-run: the groups each side formed again and sent: {cut}")
gid_now, _, keys_now = grp_mod.group_of(g.storage.f3d.bs, K(run6, 1))
check(gid_now == K(run6, 1) and len(list(keys_now.values())) == 3, f"grp: storage keeps the same groups: {gid_now}")
# The counts kept match the groups kept.
grp_rec = g.storage.f3d.bs.grp
kept = [list(v.values()) for v in grp_rec.mem.values()]
check(int(grp_rec.n_lanes) == sum(len(k) for k in kept) and int(grp_rec.n_groups) == len(kept),
      f"grp: groups and lanes counted as kept: {int(grp_rec.n_groups)} {int(grp_rec.n_lanes)} vs {len(kept)}")


# Loops and soft cuts, on the group module alone (the fake world has no curves): a ring of n straight lanes.
def ring(n):
    lua.execute(f"""
    local G = package.loaded["scripts.belt_sim_group"]
    local b = {{ belts = {{}}, lanes = {{}}, wset = {{}} }}
    local n = {n}
    for u = 1, n do
      b.lanes[u * 8 + 1] = {{}}
    end
    local g = G.new_state(b)
    g.fill = nil
    b.grp = g
    for u = 1, n do
      local nu = u % n + 1
      -- (lane u's exit at point u, its entry at point u - 1, round a circle of radius n * 64)
      local function pt(k) local a = 2 * math.pi * (k % n) / n return math.floor(n * 64 * math.cos(a)), math.floor(n * 64 * math.sin(a)) end
      local x0, y0 = pt(u)
      local x1, y1 = pt(u - 1)
      g.ln[u * 8 + 1] = {{ 1, 8, x0, y0, x1, y1, 0, 256 }}
      b.belts[u] = {{ [14] = "transport-belt", [15] = {{ [1] = nu }} }}
      g.ed[u * 8 + 1] = true
    end
    G.step(b, nil)
    F_ring = {{}}
    for id, keys in pairs(g.mem) do
      F_ring[#F_ring + 1] = {{ id, g.fl[id], keys }}
    end
    """)
    out = {}
    for row in g.F_ring.values():
        out[int(row[1])] = (int(row[2]), [int(v) for v in row[3].values()])
    return out


r4 = ring(4)
check(r4 == {9: (1, [9, 33, 25, 17])}, f"grp: a loop is one group cut at its lowest key, its front, flag 1: {r4}")
r600 = ring(600)
sizes = sorted((fl, gid, len(keys)) for gid, (fl, keys) in r600.items())
check([(fl, n) for fl, _, n in sizes] == [(1 + 2, 88), (1 + 4, 256), (1 + 2 + 4, 256)] and sizes[1][1] == 9,
      f"grp: soft cuts every 256 lanes, flags 2 front / 4 back, the first from the loop's front: {sizes}")
# A binary client below wire version 6 reads no lg (its parts end at sx): none kept, none sent; and back at 6+.
send({"t": "hello", "v": 1, "sid": "grp1", "w": 1, "z": 1, "bl": 1, "bs": 1, "lg": 1, "bin": 5})
tick(12)
v5_n = lg_of(take())[1]
check(v5_n == 0 and g.storage.f3d.bs.grp is None, f"grp: a binary client of wire version 5 gets no lg: {v5_n}")
send({"t": "hello", "v": 1, "sid": "grp1", "w": 1, "z": 1, "bl": 1, "bs": 1, "lg": 1, "bin": 6})
tick(12)
take()
# Off again: the state goes at the next tick.
grp_opt("grp off")
grp_hello()
tick(2)
check(g.storage.f3d.bs.grp is None, "grp off: the groups are dropped at the next tick")
take()

# Two clients: each its own groups, of its own square (storage.f3d is swapped per client).
was_mp = F.multiplayer
F.multiplayer = True
PORT_G = CLIENT_PORT + 13
far = [east(GX + 400 + k, GY) for k in range(3)]
chain(far)
for e in far:
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
grp_opt("grp on")
send({"t": "hello", "v": 1, "sid": "grp2", "w": 0, "z": 1, "bl": 1, "bs": 1, "lg": 1}, port=PORT_G)
tick(3)
send({"t": "focus", "x": fixed(GX + 400), "y": fixed(GY), "r": 64}, port=PORT_G)
send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=PORT_G)
per = {}
for _ in range(10):
    grp_hello()
    send({"t": "hello", "v": 1, "sid": "grp2", "w": 1, "z": 1, "bl": 1, "bs": 1, "lg": 1}, port=PORT_G)
    tick(12)
    for item in F.take_sent().values():
        for msg in protocol.split_datagram(sent_data(item)):
            for problem in protocol.problems(msg):
                check(False, f"protocol: {problem}")
            per.setdefault(item[1], []).append(msg)
mine, theirs = lg_of(per.get(CLIENT_PORT, []))[0], lg_of(per.get(PORT_G, []))[0]
check(K(far[2], 1) in theirs and K(far[2], 1) not in mine and K(u3, 1) in mine and K(u3, 1) not in theirs,
      f"grp: two clients each get their own square's groups: {sorted(mine)[:4]} / {sorted(theirs)[:4]}")
grp_opt("grp off")
send({"t": "bye"}, port=PORT_G)
tick(2)
F.multiplayer = was_mp
g.storage.f3d_bs = None
take()

# Homogeneous lane metadata (`rec[17]`, `rec[18]`): single-kind stacked (stack=3) vs mixed stack sizes (false).
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
send({"t": "hello", "v": 1, "sid": "grp-homog", "w": 0, "z": 1, "bl": 1, "bs": 1, "lg": 1})
send({"t": "focus", "x": fixed(GX), "y": fixed(GY), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
hb_stack = east(GX, GY)
hb_mix = east(GX + 1, GY)
for ent in (hb_stack, hb_mix):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
for k in range(4):
    F.put_on_belt(hb_stack, 1, "iron-plate", 0.125 + 0.25 * k, 33800 + k, None, None, 3)
F.put_on_belt(hb_mix, 1, "iron-plate", 0.125, 33810, None, None, 2)
F.put_on_belt(hb_mix, 1, "iron-plate", 0.375, 33811, None, None, 4)
tick(18)
take()
homog_res = lua.eval("""function(u1, u2)
  local b = storage.f3d.bs
  local r1, r2 = b.lanes[u1*8+1], b.lanes[u2*8+1]
  return { r1 and r1[17] or false, r1 and r1[18] or false, r2 and r2[17] or false, r2 and r2[18] or false }
end""")(int(hb_stack.unit_number), int(hb_mix.unit_number))
check(int(homog_res[1]) > 0 and int(homog_res[2]) == 3 and int(homog_res[3]) > 0 and homog_res[4] is False,
      f"rec[17]/rec[18] classify uniform stack=3 vs mixed stack=[2,4]: {list(homog_res.values())}")
send({"t": "bye"})
tick(2)
take()
