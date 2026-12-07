# Bridge test slice 24_belt_fullsim_bands.py
# Full-view belt simulation, wave W2 (the band schedule; docs/BELT-SIM-PLAN.md's belt-fullsim plan, section 1):
#   1) storage.f3d.fs_r set: the scan radius is the simulated radius (448), the bound never cuts inside the
#      draw window (`bfar` n), and its squeeze (bands 2+) rises 2, 4, 8 before any cut.
#   2) Watched belts and inserters on a grid out to 432 tiles: band 0 (within fs_near) every update, band k
#      size / growth^k an update (was every one every update: 49x band 0's checks on a uniform square,
#      4.1x with the bands), quotas shrink with the rate level's squeeze from band 2 only.
#   3) A starved tick (M.steady_cap): band 0 whole every update, every far belt and inserter still checked.
#   4) fs_r nil or `/f3d-bs fs_bands off`: no band lists, every watched belt and actor every update.
#   5) Two peers in lockstep with full-view on: storage identical (band lists, cursors, squeeze in storage).

fresh_world()

fs_bs = g.package.loaded["scripts.belt_sim"]
fs_opts = g.package.loaded["scripts.belt_sim_options"]

fs_x, fs_y = 20000.5, 20000.5
fs_hello = {"t": "hello", "v": 1, "sid": "fs1", "w": 0, "z": 1, "bl": 1, "bs": 1}
fs_keep = {**fs_hello, "w": 1}


def fs_tick(n=1):
    for _ in range(n):
        if int(g.game.tick) % 200 == 0:
            send(fs_keep)
        tick(1)


def fs_sync(n=0):
    """n ticks, then on to the end of the round in progress (the next update's start)."""
    if n > 0:
        fs_tick(n)
    st = g.storage.f3d.bs
    while st is not None and st.round is not None:
        fs_tick(1)
        st = g.storage.f3d.bs


def fs_counts():
    c = fs_bs.counts
    out = {}
    for k in range(0, 16):
        out[k] = (int(c["fs_c" + str(k)] or 0), int(c["fs_miss" + str(k)] or 0))
    out["actors"] = int(c.actors or 0)
    out["lists"] = int(c.fs_lists or 0)
    st = g.storage.f3d.bs
    out["count"] = int(st.count) if st is not None else 0
    return out


g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
# (fs_subs off: every chunk of the square searched, no subscriptions here; 25_belt_fullsim_load.py has them.)
g.storage.f3d_bs = lua.table_from({"actor_backoff": False, "ins_driven": False, "machine_sleep": False, "fs_subs": False})
fs_opts.read_options()

# The grid: a belt every 48 tiles out to 432 (19 x 19), each the pickup belt of an inserter beside it.
fs_belts, fs_ins = [], []
for gx in range(-9, 10):
    for gy in range(-9, 10):
        bx, by = fs_x + 48 * gx, fs_y + 48 * gy
        belt = spawn("transport-belt", bx, by, force="player", direction=4)
        ins = spawn("inserter", bx, by + 1, force="player")
        ins.pickup_target = belt
        fs_belts.append(belt)
        fs_ins.append(ins)

send(fs_hello)
send({"t": "focus", "x": fixed(fs_x), "y": fixed(fs_y), "r": 64})
send({"t": "bfar", "r": 0, "n": 128, "m": 0})
send({"t": "budget", "u": 2000})
send({"t": "rate", "l": 0})
tick(2)
take()

# 1) Off: the draw window is the radius.
check(int(fs_opts.radius()) == 128 and not fs_opts.fs_on() and int(fs_opts.wanted_radius()) == 128,
      f"fullsim off: radius = draw window 128 ({fs_opts.radius()})")
lua.execute("storage.f3d.fs_r = 448")
fs_opts.read_options()
check(int(fs_opts.wanted_radius()) == 448 and int(fs_opts.draw_radius()) == 128 and fs_opts.fs_bands_on(),
      f"fullsim fs_r 448: wanted radius 448, draw 128 ({fs_opts.wanted_radius()}, {fs_opts.draw_radius()})")
lua.execute("storage.f3d.fs_r = 9000")
check(int(fs_opts.wanted_radius()) == 640, f"fullsim: radius clamped at 640 ({fs_opts.wanted_radius()})")
lua.execute("storage.f3d.fs_r = 448")

# The bound: squeeze 2, 4, 8 first, then cuts, never inside the draw window.
fs_bt = lua.table_from({})
fs_sq_seen = []
for _ in range(60):
    fs_opts.bound(fs_bt, 999999, 1, False, fs_bs)
    fs_sq_seen.append((int(fs_bt.fsq or 1), int(fs_bt.cut or 0)))
first_cut = next((i for i, (q, c) in enumerate(fs_sq_seen) if c > 0), None)
check(first_cut is not None and fs_sq_seen[first_cut][0] == 8 and all(c == 0 for q, c in fs_sq_seen[:first_cut])
      and min(c for q, c in fs_sq_seen if c > 0) >= 128,
      f"fullsim bound: squeeze to 8 before the first cut, cuts never under 128: {fs_sq_seen[:3]} .. {fs_sq_seen[-1]}")
for _ in range(400):
    fs_opts.bound(fs_bt, 0, 1, False, fs_bs)
check(fs_bt.cut is None and fs_bt.fsq is None,
      f"fullsim bound: grown back, square first, then the squeeze ({fs_bt.cut}, {fs_bt.fsq})")

# The square loads out to 448.
for _ in range(4000):
    fs_tick(1)
    st = g.storage.f3d.bs
    if st is not None and st.whole and st.scanning is None and st.scan is not None and int(st.scan.r) == 448 \
            and fs_bs.covered() is not None and int(fs_bs.covered()[3]) >= 448:
        break
take()
st = g.storage.f3d.bs
check(st is not None and st.scan is not None and int(st.scan.r) == 448 and bool(st.whole),
      f"fullsim: the scan's radius is 448 and loaded whole (r {st.scan and st.scan.r}, whole {st.whole})")
fs_n_loaded = sum(1 for belt in fs_belts if st.belts[int(belt.unit_number)] is not None)
check(fs_n_loaded == len(fs_belts), f"fullsim: every grid belt loaded ({fs_n_loaded}/{len(fs_belts)})")
fs_sync(60)
take()

# 2) The bands.
fb = st.fsb
check(fb is not None and int(fb.near) == 64 and int(fb.width) == 48, f"fullsim bands built (near {fb and fb.near})")
n0 = len(fb.near_w) + len(fb.near_a)
sizes = {k: len(fb.bands[k].units) for k in range(1, int(fb.top) + 1)}
total = n0 + sum(sizes.values())
check(total == 2 * len(fs_belts), f"fullsim bands hold every watched belt and inserter once ({total}/{2 * len(fs_belts)})")
# Expected band of each grid belt: max(|dx|, |dy|) = 48 * max(|gx|, |gy|) (the inserter's belt is its own).
exp = {}
for gx in range(-9, 10):
    for gy in range(-9, 10):
        d = 48 * max(abs(gx), abs(gy))
        k = 0 if d < 64 else 1 + (d - 64) // 48
        exp[k] = exp.get(k, 0) + 2
check(n0 == exp.get(0, 0) and all(sizes.get(k, 0) == exp.get(k, 0) for k in exp if k > 0),
      f"fullsim band sizes by distance: got 0:{n0} {sizes}, expected {exp}")

R = 24
c0 = fs_counts()
fs_sync(6 * R)
take()
c1 = fs_counts()
mults = {k: int(fs_opts.fs_mult(k, 6, 1)) for k in range(1, 12)}
quotas = {k: -(-sizes[k] // mults[k]) for k in sizes if sizes[k] > 0}
rounds = c1["count"] - c0["count"]
got = {k: c1[k][0] - c0[k][0] for k in range(0, 12)}
ok_q = all(got[k] == rounds * quotas[k] for k in quotas)
check(ok_q and got[0] == rounds * n0,
      f"fullsim checks per band = size / growth^k an update over {rounds} updates: got {got}, quota {quotas}, band 0 {n0}")
check(all(c1[k][1] == c0[k][1] for k in quotas), f"fullsim: no quota missed with room ({[(c1[k][1] - c0[k][1]) for k in quotas]})")
per_update_now = n0 + sum(quotas.values())
print(f"  fullsim bands measured: grid band sizes 0:{n0} {sizes}, checks an update {per_update_now} "
      f"({per_update_now / n0:.2f}x band 0; every one every update {total / n0:.1f}x)")
check(per_update_now / n0 <= 6.0 and total / n0 >= 30,
      f"fullsim grid: {per_update_now / n0:.1f}x band 0's checks an update (every one: {total / n0:.1f}x)")

# The plan's model on a uniform square out to 448: at most 4.2x band 0's checks (49x every update).
area = lambda r: (2 * r) ** 2
model = area(64)
k, r = 1, 64
while r < 448:
    model += (area(r + 48) - area(r)) / int(fs_opts.fs_mult(k, 6, 1))
    k, r = k + 1, r + 48
print(f"  fullsim bands model: uniform square to 448 {model / area(64):.2f}x band 0's checks (unthinned 49x)")
check(model / area(64) <= 4.2 and area(448) / area(64) == 49,
      f"fullsim model (uniform square to 448): {model / area(64):.2f}x band 0's checks, {area(448) / area(64):.0f}x unthinned")

# Rate level 2: bands 2+ squeezed 4x, bands 0 and 1 as they were.
send({"t": "rate", "l": 2})
fs_sync(6)
c0 = fs_counts()
fs_sync(6 * 8)
c1 = fs_counts()
got2 = {k: c1[k][0] - c0[k][0] for k in range(0, 12)}
r2 = c1["count"] - c0["count"]
check(int(fs_opts.fs_squeeze()) == 4 and got2[1] == r2 * quotas[1] and got2[0] == r2 * n0
      and all(got2[k] == r2 * -(-sizes[k] // int(fs_opts.fs_mult(k, 6, 4))) for k in quotas if k >= 2)
      and all(int(fs_opts.fs_mult(k, 6, 4)) == min(4 * mults[k], 600) for k in quotas if k >= 2),
      f"fullsim rate 2: squeeze {fs_opts.fs_squeeze()}, band 0/1 unchanged, 2+ a quarter: {got2}")
send({"t": "rate", "l": 0})
fs_sync(6)

# `/f3d-bs bands` says the bands.
lines = fs_bs.option_command("bands")
txt = str(lines[1])
check("bs bands" in txt and "radius 448" in txt and "draw 128" in txt and "1:" in txt,
      f"/f3d-bs bands: {txt[:200]}")

# 3) Starved: band 0 whole every update, every far one still reached.
# (Band 8's period is 256 updates: the run is longer than that.)
fs_bs.steady_cap = 50
fs_sync(6)
t_start = int(g.game.tick)
c0 = fs_counts()
fs_sync(6 * 300)
c1 = fs_counts()
fs_bs.steady_cap = None
starve_rounds = c1["count"] - c0["count"]
missed = sum(c1[k][1] - c0[k][1] for k in quotas)
st = g.storage.f3d.bs
far_units = []
for k in range(1, int(st.fsb.top) + 1):
    band = st.fsb.bands[k]
    for x in range(1, len(band.units) + 1):
        far_units.append((int(band.kinds[x]), int(band.units[x])))
stale = []
for kind, u in far_units:
    if kind == 7:
        a = st.actors[u]
        last = int(a[8]) if a is not None and a[8] is not None else -1
    else:
        rec = st.belts[u]
        last = int(rec[9]) if rec is not None and rec[9] is not None else -1
    if last < t_start:
        stale.append((kind, u))
check(c1[0][0] - c0[0][0] == starve_rounds * n0 and missed > 0,
      f"fullsim starved: band 0 whole every update ({c1[0][0] - c0[0][0]} for {starve_rounds} x {n0}), far quotas missed {missed}")
check(not stale, f"fullsim starved: every far belt and inserter still checked ({len(far_units) - len(stale)}/{len(far_units)})")

# 4) fs_bands off: no band lists, every watched belt and actor every update.
fs_bs.option_command("fs_bands off")
fs_sync(6)
c0 = fs_counts()
fs_sync(6 * 8)
c1 = fs_counts()
off_rounds = c1["count"] - c0["count"]
check(c1["lists"] == c0["lists"] and c1["actors"] - c0["actors"] >= off_rounds * len(fs_ins),
      f"fs_bands off: no band lists, every inserter checked every update ({c1['actors'] - c0['actors']} >= {off_rounds} x {len(fs_ins)})")
fs_bs.option_command("fs_bands default")
lua.execute("storage.f3d.fs_r = nil")
fs_sync(6)
c0 = fs_counts()
fs_sync(6 * 8)
c1 = fs_counts()
check(c1["lists"] == c0["lists"] and int(fs_opts.radius()) == 128 and not fs_opts.fs_bands_on(),
      f"fs_r nil: no band lists, radius back to the draw window ({fs_opts.radius()})")

# 5) Two peers with full-view on: storage the same on both (band lists, cursors, squeeze).
lua.execute("storage.f3d.fs_r = 448")
fs_sync(60)
take()
src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
fs_raw_next, fs_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
fs_handlers0 = F.handlers
fs_control = str(MOD / "control.lua")
fs_peer_a = g.F_load_peer(fs_control)
F.handlers = fs_peer_a.handlers
fs_peer_a.on_load()
fs_sync(120)
take()
fs_peer_b = g.F_load_peer(fs_control)
fs_peer_a.storage = g.storage
fs_peer_b.storage = g.F_deep_copy(g.storage)
fs_peer_b.on_load()
first_diff = None
for step in range(480):
    if int(g.game.tick) % 200 == 0:
        g.F_two_packet(fs_peer_a, fs_peer_b, json.dumps(fs_keep), CLIENT_PORT)
    if step == 120:
        g.F_two_packet(fs_peer_a, fs_peer_b, json.dumps({"t": "focus", "x": fixed(fs_x + 40), "y": fixed(fs_y), "r": 64}), CLIENT_PORT)
    if step == 240:
        g.F_two_packet(fs_peer_a, fs_peer_b, json.dumps({"t": "rate", "l": 1}), CLIENT_PORT)
    if step == 300:
        F.set_hand(fs_ins[5], fs_x, fs_y, "iron-plate")
    g.F_two_tick(fs_peer_a, fs_peer_b)
    if step % 40 == 39:
        a_text, b_text = g.F_flatten(fs_peer_a.storage), g.F_flatten(fs_peer_b.storage)
        if a_text != b_text:
            a_l, b_l = set(a_text.split("\n")), set(b_text.split("\n"))
            first_diff = f"tick {int(g.game.tick)}: only A {sorted(a_l - b_l)[:4]}; only B {sorted(b_l - a_l)[:4]}"
            break
F.take_sent()
fsb_b = fs_peer_b.storage.f3d.bs and fs_peer_b.storage.f3d.bs.fsb
check(first_diff is None and fsb_b is not None, f"fullsim two peers: storage identical over 480 ticks with the bands: {first_diff}")
g.storage = fs_peer_a.storage
F.handlers = fs_handlers0
g.next, g.pairs = fs_raw_next, fs_raw_pairs
F.on_load()

# Cleanup.
lua.execute("storage.f3d.fs_r = nil")
g.storage.f3d_bs = None
fs_opts.read_options()
fs_bs.reset()
