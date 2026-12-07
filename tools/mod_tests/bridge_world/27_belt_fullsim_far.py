# Bridge test slice 27_belt_fullsim_far.py
# Full-view belt simulation, integration (the belt-fullsim plan; `bfar` fs):
#   1) `bfar` fs sets storage.f3d.fs_r: 0 or absent off (nil), at least the draw window n, at most 640.
#   2) fs 440 with n 128: the scan's radius is 440, and the far reader treats the draw window as the simulated
#      square, so chunks past 128 get far-static snapshots (`bfar`) and chunks within it none.

fresh_world()

ff_bs = g.package.loaded["scripts.belt_sim"]
ff_opts = g.package.loaded["scripts.belt_sim_options"]

ff_x, ff_y = 20000.5, 20000.5
ff_cx, ff_cy = math.floor(ff_x / 32), math.floor(ff_y / 32)
ff_hello = {"t": "hello", "v": 1, "sid": "ff1", "w": 0, "z": 1, "bl": 1, "bs": 1}
ff_keep = {**ff_hello, "w": 1}

g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
g.storage.f3d_bs = None
ff_opts.read_options()

send(ff_hello)
send({"t": "focus", "x": fixed(ff_x), "y": fixed(ff_y), "r": 64})
tick(2)
take()

# 1) The field's clamps.
ff_cases = []
for fs, n, want in ((440, 128, 440), (64, 128, 128), (9999, 128, 640), (0, 128, None), (None, 128, None)):
    cmd = {"t": "bfar", "r": 640, "n": n, "m": 0, "st": 1}
    if fs is not None:
        cmd["fs"] = fs
    send(cmd)
    tick(1)
    got = g.storage.f3d.fs_r
    ff_cases.append((fs, None if got is None else int(got)))
check(ff_cases == [(440, 440), (64, 128), (9999, 640), (0, None), (None, None)],
      f"fullsim bfar fs: clamped to [n, 640], 0 or absent off: {ff_cases}")

# 2) A strip of belts east of the focus, one a chunk out to 13 chunks (416 tiles), the near chunks round it.
uid = 27000
ff_belts = {}
for cx in range(ff_cx - 4, ff_cx + 14):
    bx, by = cx * 32 + 16.5, ff_cy * 32 + 16.5
    belt = spawn("transport-belt", bx, by, force="player", direction=4)
    F.put_on_belt(belt, 1, "iron-plate", 0.5, uid)
    uid += 1
    ff_belts[cx] = belt
ff_subs = [[cx, cy] for cx in range(ff_cx - 5, ff_cx + 6) for cy in range(ff_cy - 5, ff_cy + 6)]
ff_subs += [[cx, ff_cy] for cx in range(ff_cx + 6, ff_cx + 15)]
send({"t": "sub", "c": ff_subs})
send({"t": "budget", "u": 600})
send({"t": "rate", "l": 0})
send({"t": "bfar", "r": 640, "n": 128, "m": 0, "st": 1, "fs": 440})

for _ in range(4000):
    if int(g.game.tick) % 200 == 0:
        send(ff_keep)
    tick(1)
    take()
    st = g.storage.f3d.bs
    cov = ff_bs.covered()
    if st is not None and st.whole and st.scanning is None and st.scan is not None and int(st.scan.r) == 440             and cov is not None and int(cov[3]) >= 440             and all(st.belts[int(b.unit_number)] is not None for b in ff_belts.values()):
        break
# The whole square simulated: the far reader starts over (as after a jump) and reads what it would now.
lua.execute("storage.f3d.far = nil")
ff_far = set()
for _ in range(600):
    if int(g.game.tick) % 200 == 0:
        send(ff_keep)
    tick(1)
    for m in of_type(take(), "bfar"):
        ff_far.add((int(m["cx"]), int(m["cy"])))
st = g.storage.f3d.bs
check(st is not None and st.scan is not None and int(st.scan.r) == 440 and int(ff_opts.wanted_radius()) == 440
      and int(ff_opts.draw_radius()) == 128,
      f"fullsim fs 440 n 128: scan radius 440, draw 128 (r {st and st.scan and st.scan.r})")
ff_loaded = sum(1 for b in ff_belts.values() if st.belts[int(b.unit_number)] is not None)
check(ff_loaded == len(ff_belts), f"fullsim: every strip belt simulated out to 416 tiles ({ff_loaded}/{len(ff_belts)})")


def ff_dist(cx, cy):
    """Chebyshev distance (tiles) from the focus to the chunk's nearest edge."""
    x0, y0 = cx * 32, cy * 32
    dx = max(x0 - ff_x, 0, ff_x - x0 - 32)
    dy = max(y0 - ff_y, 0, ff_y - y0 - 32)
    return max(dx, dy)


ff_beyond = sorted(c for c in ff_far if ff_dist(*c) >= 128)
ff_inside = sorted(c for c in ff_far if ff_dist(*c) < 96)
check(len(ff_beyond) >= 6 and not ff_inside,
      f"fullsim: far-static snapshots past the draw window, none inside it (beyond {ff_beyond}, inside {ff_inside})")

# Full-view off again: the far reader's square is the simulated one as before (no fs, wanted = draw).
send({"t": "bfar", "r": 640, "n": 128, "m": 0, "st": 1})
tick(1)
check(g.storage.f3d.fs_r is None and int(ff_opts.wanted_radius()) == 128, "fullsim: bfar without fs turns it off")
take()
