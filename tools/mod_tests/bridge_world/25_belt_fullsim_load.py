# Bridge test slice 25_belt_fullsim_load.py
# Full-view belt simulation, wave W3 (loading at scale; the belt-fullsim plan, section 2):
#   1) `ld` clears once the draw window (`bfar` n) is loaded, the far part loading behind it; the draw window loads
#      within 10% of the ticks it takes with full-view off.
#   2) Past the draw window only subscribed chunks are searched (fs_subs); an unsubscribed far chunk never is, and
#      its belts aren't loaded.
#   3) Far loads hold while parts wait (spool back-pressure, from a storage estimate): never more than a few parts.
#   4) fs_cap: the cap's edge holds still over 200 updates, never inside the draw window.
#   5) Reloads past fs_tails_band at most fs_reload_far an update, nearest first; `bre` lanes past the draw window
#      at most a quarter of bre_cap an update.
#   6) Far chunks' belt lists searched again 8 times less often (CHUNK_REFRESH x8).
#   7) A client's lanes freed when it leaves (`bye`), and those beyond the draw window when full-view goes off.
#   8) Two peers in lockstep while the far part loads: storage identical (the back-pressure estimate is in storage).

fresh_world()

fl_bs = g.package.loaded["scripts.belt_sim"]
fl_opts = g.package.loaded["scripts.belt_sim_options"]

fl_x, fl_y = 20000.5, 20000.5
fl_cx, fl_cy = math.floor(fl_x / 32), math.floor(fl_y / 32)
fl_hello = {"t": "hello", "v": 1, "sid": "fl1", "w": 0, "z": 1, "bl": 1, "bs": 1}
fl_keep = {**fl_hello, "w": 1}


def fl_tick(n=1):
    out = []
    for _ in range(n):
        if int(g.game.tick) % 200 == 0:
            send(fl_keep)
        tick(1)
    return out


def fl_sync(n=0):
    if n > 0:
        fl_tick(n)
    st = g.storage.f3d.bs
    while st is not None and st.round is not None:
        fl_tick(1)
        st = g.storage.f3d.bs


g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
g.storage.f3d_bs = None
fl_opts.read_options()

# Belts every 32 tiles out to 416, each with two items on its first lane.
fl_belts = {}
uid = 25000
for gx in range(-13, 14):
    for gy in range(-13, 14):
        bx, by = fl_x + 32 * gx, fl_y + 32 * gy
        belt = spawn("transport-belt", bx, by, force="player", direction=4)
        F.put_on_belt(belt, 1, "iron-plate", 0.25, uid)
        F.put_on_belt(belt, 1, "iron-plate", 0.75, uid + 1)
        uid += 2
        fl_belts[(gx, gy)] = belt

# A dense strip of far belts east (every 4 tiles, 64 a chunk) in chunks the client subscribes (below).
fl_dense = []
for cx in range(int(fl_x // 32) + 6, int(fl_x // 32) + 15):
    for ix in range(8):
        for iy in range(8):
            bx, by = cx * 32 + 4 * ix + 1.5, int(fl_y // 32) * 32 + 4 * iy + 1.5
            belt = spawn("transport-belt", bx, by, force="player", direction=4)
            F.put_on_belt(belt, 1, "copper-plate", 0.5, uid)
            uid += 1
            fl_dense.append(belt)

# Which chunks the belt searches read (belt types only), by chunk.
lua.execute(r"""
F_fl_search = {}
local surf = package.loaded["scripts.world"].surface()
local orig = surf.find_entities_filtered
surf.find_entities_filtered = function(f)
  local belts = false
  if type(f.type) == "table" then
    for _, t in ipairs(f.type) do
      belts = belts or t == "transport-belt"
    end
  end
  if f.area and belts then
    local a = f.area[1]
    local key = math.floor((a[1] or a.x) / 32) .. "," .. math.floor((a[2] or a.y) / 32)
    F_fl_search[key] = (F_fl_search[key] or 0) + 1
  end
  return orig(f)
end
""")


def fl_searches():
    return {str(k): int(v) for k, v in g.F_fl_search.items()}


def chunk_far(cx, cy, draw=128):
    x0, y0 = cx * 32, cy * 32
    dx = x0 - fl_x if fl_x < x0 else (fl_x - x0 - 32 if fl_x > x0 + 32 else 0)
    dy = y0 - fl_y if fl_y < y0 else (fl_y - y0 - 32 if fl_y > y0 + 32 else 0)
    return max(dx, dy) >= draw


# Subscribed: the chunks round the focus to the draw window, and a strip going east to the square's edge.
fl_subs = [[cx, cy] for cx in range(fl_cx - 5, fl_cx + 6) for cy in range(fl_cy - 5, fl_cy + 6)]
fl_strip = [[cx, fl_cy] for cx in range(fl_cx + 6, fl_cx + 15)]
fl_subs += fl_strip


def fl_join(fs_r):
    send({"t": "bye"})
    tick(1)
    take()
    send(fl_hello)
    send({"t": "focus", "x": fixed(fl_x), "y": fixed(fl_y), "r": 64})
    send({"t": "bfar", "r": 0, "n": 128, "m": 0})
    send({"t": "budget", "u": 600})
    send({"t": "rate", "l": 0})
    send({"t": "sub", "c": fl_subs})
    # (A small send_cap: small parts, so the far loads' back-pressure holds them.)
    fl_bs.option_command("send_cap 3000")
    if fs_r:
        lua.execute(f"storage.f3d.fs_r = {fs_r}")
    else:
        lua.execute("storage.f3d.fs_r = nil")
    t0 = int(g.game.tick)
    ld_clear, spool_most = None, 0
    for _ in range(3000):
        fl_tick(1)
        if ld_clear is not None:
            spool_most = max(spool_most, int(fl_bs.spooled()))
        for m in of_type(take(), "bs"):
            if "fr" in m and not m.get("ld") and ld_clear is None:
                ld_clear = (int(g.game.tick) - t0, int(m["fr"]))
        if ld_clear is not None and (not fs_r or (g.storage.f3d.bs.sq is not None and int(g.storage.f3d.bs.sq[3]) >= 448)):
            break
    return ld_clear, spool_most, int(g.game.tick) - t0


off_ld, _, _ = fl_join(None)
lua.execute("F_fl_search = {}")
held0 = int(fl_bs.counts.fs_load_held or 0)
on_ld, spool_most, on_all = fl_join(448)
held1 = int(fl_bs.counts.fs_load_held or 0)
fl_bs.option_command("send_cap default")
st = g.storage.f3d.bs
check(off_ld is not None and on_ld is not None and on_ld[1] >= 128 and on_ld[0] < on_all and held1 > held0,
      f"fullsim: ld clears with the draw window loaded, the far part still loading, held {held1 - held0} ticks (off {off_ld}, on {on_ld}, whole at {on_all})")
check(on_ld[0] <= off_ld[0] * 1.1 + 6,
      f"fullsim: the draw window loads within 10% of off ({on_ld[0]} vs {off_ld[0]} ticks)")
check(st.sq is not None and int(st.sq[3]) >= 448, f"fullsim: the far part loaded behind it ({on_all} ticks, fr {st.sq and st.sq[3]})")
print(f"  fullsim load measured: draw window {on_ld[0]} ticks (off {off_ld[0]}), whole square {on_all} ticks, spool at most {spool_most} parts")

# 2) Subscribed chunks only past the draw window.
srch = fl_searches()
strip_keys = {f"{c[0]},{c[1]}" for c in fl_strip}
sub_keys = {f"{c[0]},{c[1]}" for c in fl_subs}
far_unsub = [k for k in srch if chunk_far(*map(int, k.split(","))) and k not in sub_keys]
check(not far_unsub and all(k in srch for k in strip_keys),
      f"fullsim: no unsubscribed far chunk searched ({far_unsub[:4]}), the subscribed strip was ({sum(1 for k in strip_keys if k in srch)}/{len(strip_keys)})")
loaded_far_unsub = [p for p, belt in fl_belts.items() if st.belts[int(belt.unit_number)] is not None
                    and chunk_far(math.floor(belt.position.x / 32), math.floor(belt.position.y / 32))
                    and f"{math.floor(belt.position.x / 32)},{math.floor(belt.position.y / 32)}" not in sub_keys]
loaded_strip = [p for p, belt in fl_belts.items() if st.belts[int(belt.unit_number)] is not None and p[1] == 0 and p[0] >= 6]
check(not loaded_far_unsub and len(loaded_strip) >= 6,
      f"fullsim: no belt of an unsubscribed far chunk loaded ({loaded_far_unsub[:3]}), the strip's are ({len(loaded_strip)})")

# 3) Back-pressure.
check(spool_most <= 6, f"fullsim: far loads held while parts wait: spool at most {spool_most} parts (fs_parts 4)")

# 6) Far chunks searched again 8x less often: over 2,000 ticks, near ones again, the far strip's not.
lua.execute("F_fl_search = {}")
fl_sync(2000)
take()
srch = fl_searches()
near_again = [k for k in srch if not chunk_far(*map(int, k.split(",")))]
far_again = [k for k in srch if k in strip_keys]
check(near_again and not far_again, f"fullsim: near chunks searched again ({len(near_again)}), far ones not ({far_again[:4]})")

# 4) fs_cap: the edge holds still over 200 updates, never inside the draw window.
lanes_items = 0
inside = 0
for (gx, gy), belt in fl_belts.items():
    u = int(belt.unit_number)
    if st.belts[u] is not None and 32 * max(abs(gx), abs(gy)) < 300:
        for i in range(1, 9):
            rec = st.lanes[u * 8 + i]
            if rec is not None:
                lanes_items += int(rec[1]) + 1
fl_bs.option_command(f"fs_cap {lanes_items}")
fl_sync(6 * 30)
take()
edges = []
for _ in range(200):
    fl_sync(6)
    edges.append(int(g.storage.f3d.bs.edge or 0))
take()
check(len(set(edges)) == 1 and edges[0] >= 128 and edges[0] <= 321,
      f"fullsim fs_cap {lanes_items}: the edge holds at {sorted(set(edges))} over 200 updates (>= 128)")
fl_bs.option_command(f"fs_cap {max(1, lanes_items // 50)}")
fl_sync(6 * 80)
take()
check(int(g.storage.f3d.bs.edge or 0) >= 128, f"fullsim tiny fs_cap: the edge stays at the draw window ({g.storage.f3d.bs.edge})")
fl_bs.option_command("fs_cap default")
fl_sync(6 * 80)
take()

# 5) Reloads and bre past the window.
st = g.storage.f3d.bs
far_units = [int(b.unit_number) for p, b in fl_belts.items() if p[1] == 0 and p[0] >= 6 and st.belts[int(b.unit_number)] is not None]
near_units = [int(b.unit_number) for p, b in fl_belts.items() if max(abs(p[0]), abs(p[1])) <= 1]
for _ in range(20):
    for u in far_units:
        st.reload[len(st.reload) + 1] = u
for u in near_units:
    st.reload[len(st.reload) + 1] = u
n_far = 20 * len(far_units)
fl_sync(6)
left = [int(st.reload[i]) for i in range(1, len(st.reload) + 1)]
check(not any(u in near_units for u in left) and len(left) == n_far - 64,
      f"fullsim reloads: near ones all done, far ones at most 64 an update ({n_far} -> {len(left)} left)")
fl_sync(6 * 12)
take()
keys = [u * 8 + 1 for u in far_units for _ in range(1)] + [u * 8 + 2 for u in far_units]
far_keys = [k for k in keys]
near_keys = [u * 8 + 1 for u in near_units]
c0 = int(fl_bs.counts.fs_bre_far or 0)
send({"t": "bre", "l": far_keys * 8 + near_keys})
fl_sync(6)
c1 = int(fl_bs.counts.fs_bre_far or 0)
breq = st.breq
left_near = [int(breq[i]) for i in range(int(st.breh or 1), len(breq) + 1) if int(breq[i]) in near_keys] if breq else []
check(0 < c1 - c0 <= 48 and not left_near, f"fullsim bre: far lanes {c1 - c0} an update (bre_cap 192 / 4), near ones none waiting")
fl_sync(6 * 40)
take()

# 7) Full-view off: the lanes past the draw window go; a client leaving frees them all.
lua.execute("storage.f3d.fs_r = nil")
fl_sync(6 * 60)
take()
st = g.storage.f3d.bs
far_kept = [p for p, b in fl_belts.items() if st.belts[int(b.unit_number)] is not None and 32 * max(abs(p[0]), abs(p[1])) > 128 + 16]
check(not far_kept, f"fullsim off again: no belt kept past the draw window + drop_margin ({far_kept[:4]})")
lua.execute("storage.f3d.fs_r = 448")
fl_sync(6 * 40)
check(g.storage.f3d.bs is not None, "fullsim: lanes loaded again before the bye")
send({"t": "bye"})
tick(2)
take()
check(g.storage.f3d.bs is None, f"fullsim: a client's belts and lanes freed when it says bye (bs {g.storage.f3d.bs is not None})")

# 8) Two peers while the far part loads.
src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
fl_raw_next, fl_raw_pairs = g.next, g.pairs
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
fl_handlers0 = F.handlers
fl_control = str(MOD / "control.lua")
fl_peer_a = g.F_load_peer(fl_control)
F.handlers = fl_peer_a.handlers
fl_peer_a.on_load()
send(fl_hello)
send({"t": "focus", "x": fixed(fl_x), "y": fixed(fl_y), "r": 64})
send({"t": "bfar", "r": 0, "n": 128, "m": 0})
send({"t": "budget", "u": 600})
send({"t": "sub", "c": fl_subs})
lua.execute("storage.f3d.fs_r = 448")
fl_tick(60)
take()
fl_peer_b = g.F_load_peer(fl_control)
fl_peer_a.storage = g.storage
fl_peer_b.storage = g.F_deep_copy(g.storage)
fl_peer_b.on_load()
first_diff = None
for step in range(600):
    if int(g.game.tick) % 200 == 0:
        g.F_two_packet(fl_peer_a, fl_peer_b, json.dumps(fl_keep), CLIENT_PORT)
    if step == 200:
        g.F_two_packet(fl_peer_a, fl_peer_b, json.dumps({"t": "focus", "x": fixed(fl_x + 150), "y": fixed(fl_y), "r": 64}), CLIENT_PORT)
    g.F_two_tick(fl_peer_a, fl_peer_b)
    if step % 50 == 49:
        a_text, b_text = g.F_flatten(fl_peer_a.storage), g.F_flatten(fl_peer_b.storage)
        if a_text != b_text:
            a_l, b_l = set(a_text.split("\n")), set(b_text.split("\n"))
            first_diff = f"tick {int(g.game.tick)}: only A {sorted(a_l - b_l)[:4]}; only B {sorted(b_l - a_l)[:4]}"
            break
F.take_sent()
fsp_seen = fl_peer_b.storage.f3d.bs is not None
check(first_diff is None and fsp_seen, f"fullsim two peers: storage identical over 600 ticks while the far part loads: {first_diff}")
g.storage = fl_peer_a.storage
F.handlers = fl_handlers0
g.next, g.pairs = fl_raw_next, fl_raw_pairs
F.on_load()

lua.execute("storage.f3d.fs_r = nil")
g.storage.f3d_bs = None
fl_opts.read_options()
fl_bs.reset()
