# --- G1c: walk_far_fix & walk_load_prio (/f3d-bs) ------------------------------------------------------------
# Bridge Fix C2 (walk_far_fix, default on): an unloaded chunk inside `sq` keeps `far.done[key]` only when
# `far.sent[key]` is already non-nil; otherwise `far.done[key] = nil` so when `sq` shrinks or moves away,
# the chunk is queued immediately for `bfar` instead of being skipped for `bfar_safety`.
# Bridge Fix C3 (walk_load_prio, default off; only for a client whose hello says `wlp`): refreshes `b.thin` /
# `b.thin_fr` per tick in `belt_sim.tick()`, triggers `step_load()` before steady sweeps whenever any unloaded ring lies
# `< max(56, draw_radius())`, keeps `near_floor` at the walk floor up to `draw_radius()`; the loads take at most half
# of the budget left and the steady queue keeps at least half its limit, so watched belts' and actors' checks
# (kinds 3, 7) never stall for a tick; drift checks (kind 4) are thinned to a quarter of the limit a tick, not stopped,
# in full again once they went WLP_DRIFT_MAX (120) ticks without finishing; read_runs extras wait while thin. A client
# without `wlp` is served exactly as with the option off; two peers keep the same storage.


def _set_bs_opt(cmd):
    return lua.eval('function(c) return package.loaded["scripts.belt_sim"].option_command(c) end')(cmd)


# Default checks.
_opt_init = lua.eval('package.loaded["scripts.belt_sim_options"]')
check(_opt_init.OPTIONS.walk_far_fix is True, "walk_far_fix defaults to true")
check(_opt_init.OPTIONS.walk_load_prio is False, "walk_load_prio defaults to false")
check(int(_opt_init.OPTIONS.walk_lead) == 0, "walk_lead defaults to 0")
check(int(_opt_init.OPTIONS.walk_scan_finds) == 2, "walk_scan_finds defaults to 2")

# (The steady queue's place before and after a tick: the segment's kind, its index and cursor, and the round's start.)
_WP_POS = """function()
  local b = storage and storage.f3d and storage.f3d.bs
  local r = b and b.round
  if not r or not r.q or r.i > #r.q then return nil end
  return { r.q[r.i][1], r.i, r.j or 1, r.start, #r.q[r.i][2] }
end"""


def _wp_pos():
    return lua.eval(_WP_POS)()


def _wp_tick_watch(stats):
    """One tick while thin: counts the ticks after which the queue still stands, unmoved this tick, on a segment before
    the drift checks (1 reloads, 2 asked lanes, 3 watched belts, 7 actors: the reads that must not wait for the loads)."""
    before = _wp_pos()
    thin = bool(g.storage.f3d and g.storage.f3d.bs and g.storage.f3d.bs.thin)
    tick(1)
    after = _wp_pos()
    if not thin:
        return
    stats["thin"] += 1
    if after is not None and int(after[1]) in (1, 2, 3, 7):
        stats["w_ticks"] += 1
        if before is None:
            same = int(after[4]) == int(g.game.tick) and int(after[2]) == 1 and int(after[3]) == 1
        else:
            same = int(after[4]) == int(before[4]) and int(after[2]) == int(before[2]) and int(after[3]) == int(before[3])
        if same:
            stats["w_stalls"] += 1


def _wp_norm(m):
    """A `bs` message as text with its `sl` items' item ids left out (the item dictionary's ids differ between worlds)."""
    m = dict(m)
    sl = m.get("sl")
    if isinstance(sl, list):
        out, i = [], 0
        while i + 2 < len(sl):
            n = int(sl[i + 2])
            out.append([sl[i], sl[i + 1], n] + [[sl[i + 3 + j * 4], sl[i + 5 + j * 4], sl[i + 6 + j * 4]] for j in range(n)])
            i += 3 + n * 4
        m["sl"] = out
    pf = m.get("pf")
    if isinstance(pf, list):
        # (`pf` hashes depend on registry item ids assigned per fresh_world().)
        m["pf"] = [0 if i % 5 == 4 else v for i, v in enumerate(pf)]
    return json.dumps(m, sort_keys=True)


# 1. walk_load_prio on vs off at r = 96 under tight budget (`budget` u = 50).
def _run_walk_prio(prio_on, wlp=True, log=None):
    fresh_world()
    _bs_mod = lua.eval('package.loaded["scripts.belt_sim"]')
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
    _set_bs_opt("walk_load_prio " + ("on" if prio_on else "off"))
    _set_bs_opt("far_tier off")
    _set_bs_opt("quiet_pc off")
    _set_bs_opt("extra_spread off")
    _set_bs_opt("det_tail_opt off")
    _bs_mod.pc_every = 1  # Ensure queue_drift emits `pc` checks every round.
    # walk_load_prio alone: call_pace (default on) caps the walk floor by budget pressure at budget 50
    # (belt_sim_options.walk_load_cap, pinned in slice 13), which would mask the on/off difference here.
    g.storage.f3d_perf = lua.table_from({"call_pace": False})

    # Packed run near focus (-40.5, 0.5) so `pc` and `bre` -> `read_runs` have steady sweep work.
    near_belts = []
    uid_seq = 7000
    for x in range(-52, -28):
        b = spawn("transport-belt", x + 0.5, 0.5, direction=4, force="player")
        for pos in (0.125, 0.375, 0.625, 0.875):
            uid_seq += 1
            F.put_on_belt(b, 1, "iron-plate", pos, uid_seq)
        near_belts.append(b)
    for idx in range(len(near_belts) - 1):
        F.link_belts(near_belts[idx], near_belts[idx + 1])
    # Belts at x = 60..83: outside initial scan (|-40.5 -> 60.5| = 101 >= 96),
    # then at ring 77..95 (>= 56, < 96) once focus walks to (-16.5, 0.5).
    for x in range(60, 84):
        b = spawn("transport-belt", x + 0.5, 0.5, direction=4, force="player")
        F.put_on_belt(b, 1, "copper-plate", 0.5, 8000 + x)
    # Splitters near the walk (watched belts: the steady queue's kind 3 every update).
    for x in range(-46, -26, 4):
        spawn("splitter", x + 0.5, 6.0, force="player", direction=4)

    hello = {"t": "hello", "v": 1, "sid": "wp", "w": 1, "z": 1, "bl": 1, "bs": 1}
    if wlp:
        hello["wlp"] = 1
    send(hello)
    send({"t": "budget", "u": 50})
    send({"t": "focus", "x": fixed(-40.5), "y": fixed(0.5), "r": 128})
    send({"t": "bfar", "r": 0, "n": 96, "m": 0})
    stats = {"w_ticks": 0, "w_stalls": 0, "thin": 0}

    def step():
        _wp_tick_watch(stats)
        msgs = take()
        if log is not None:
            log.extend(_wp_norm(m) for m in of_type(msgs, "bs"))

    for _ in range(120):
        step()
        bs = g.storage.f3d.bs
        if bs and bs.whole and not bs.thin and not bs.scanning:
            break
    bs = g.storage.f3d.bs
    check(bs is not None and bs.whole and not bs.thin, f"walk_load_prio={prio_on}: initial load finished")

    # Wait for round boundary, then walk focus to (-16.5, 0.5) so take_scan finishes mid-round.
    for _ in range(12):
        step()
        if g.storage.f3d.bs.round is None:
            break
    send({"t": "focus", "x": fixed(-16.5), "y": fixed(0.5), "r": 128})
    lua.execute("local b = storage.f3d.bs; if b and b.bc then b.bc = {} end")

    saw_mid = False
    thin_mid = None
    thin_fr_mid = None
    lim_mid = None
    loaded_mid = 0
    for _ in range(40):
        c_load0 = int(_bs_mod.counts.loaded)
        step()
        bs_now = g.storage.f3d.bs
        if bs_now.round is not None and bs_now.scan is not None and abs(float(bs_now.scan.fx) - (-16.5)) < 0.1:
            saw_mid = True
            thin_mid = bool(bs_now.thin)
            thin_fr_mid = bs_now.thin_fr
            lim_mid = int(_bs_mod.load_limit_now())
            loaded_mid = int(_bs_mod.counts.loaded) - c_load0
            break

    # Steady sweep while b.thin: move focus to (0.5, 0.5) with belts at x = 80..95 (ring 80..95),
    # hold loads during the scan, then release them slowly and walk on.
    for x in range(80, 96):
        b = spawn("transport-belt", x + 0.5, 0.5, direction=4, force="player")
        F.put_on_belt(b, 1, "copper-plate", 0.5, 8500 + x)
    for _ in range(12):
        step()
        if g.storage.f3d.bs.round is None:
            break
    send({"t": "focus", "x": fixed(0.5), "y": fixed(0.5), "r": 128})
    _bs_mod.load_cap = 0
    for _ in range(45):
        step()
        bs_now = g.storage.f3d.bs
        if bs_now.round is None and bs_now.scan is not None and abs(float(bs_now.scan.fx) - 0.5) < 0.1:
            break
    _bs_mod.load_cap = 2
    # Queue bre on a packed near belt, then step the start_round tick while b.thin is true.
    send({"t": "bre", "l": [int(near_belts[3].unit_number) * 8 + 1]})
    c_pc0 = int(_bs_mod.counts.pc)
    c_run0 = int(_bs_mod.counts.r_run or 0)
    c_load0 = int(_bs_mod.counts.loaded)
    step()
    loaded_thin = int(_bs_mod.counts.loaded) - c_load0
    run_thin = int(_bs_mod.counts.r_run or 0) - c_run0
    # Still thin (load_cap 0) and tick budget spent (budget.left() 0): drift checks keep coming (thinned, not stopped)
    # and watched belts' checks never stand still a tick.
    _bs_mod.load_cap = 0
    lua.execute('local bu = package.loaded["scripts.budget"]; _G.__wp_left = bu.left; bu.left = function() return 0 end')
    thin_ticks = 0
    for _ in range(60):
        thin_ticks += 1 if g.storage.f3d.bs.thin else 0
        step()
    lua.execute('package.loaded["scripts.budget"].left = _G.__wp_left; _G.__wp_left = nil')
    pc_walk = int(_bs_mod.counts.pc) - c_pc0
    _bs_mod.load_cap = None
    _bs_mod.pc_every = 32
    _set_bs_opt("det_tail_opt default")
    return {
        "saw_mid": saw_mid,
        "thin_mid": thin_mid,
        "thin_fr_mid": thin_fr_mid,
        "lim_mid": lim_mid,
        "loaded_mid": loaded_mid,
        "loaded_thin": loaded_thin,
        "run_thin": run_thin,
        "pc_walk": pc_walk,
        "thin_ticks": thin_ticks,
        "w_ticks": stats["w_ticks"],
        "thin_all": stats["thin"],
        "w_stalls": stats["w_stalls"],
    }


log_off, log_plain = [], []
res_off = _run_walk_prio(False, log=log_off)
res_on = _run_walk_prio(True)
res_plain = _run_walk_prio(True, wlp=False, log=log_plain)
check(res_off["saw_mid"] and res_on["saw_mid"], f"walk_load_prio: take_scan finished mid-round ({res_off}, {res_on})")
check(not res_off["thin_mid"], f"walk_load_prio=off: b.thin stays nil mid-round after take_scan ({res_off})")
check(res_on["thin_mid"] and res_on["thin_fr_mid"] is not None and 56 <= int(res_on["thin_fr_mid"]) < 96,
      f"walk_load_prio=on: b.thin updates immediately mid-round at ring {res_on['thin_fr_mid']} < 96 ({res_on})")
check(res_on["lim_mid"] >= 800 and res_off["lim_mid"] < 800,
      f"walk_load_prio=on: load_limit_now keeps walk floor (>=800) above 56 ({res_on['lim_mid']} vs {res_off['lim_mid']})")
check(res_on["loaded_thin"] > 0,
      f"walk_load_prio=on: step_load loads immediately ahead of steady sweeps ({res_on['loaded_thin']})")
check(res_on["thin_ticks"] > 0,
      f"walk_load_prio=on: the walk had thin ticks with the budget spent ({res_on})")
check(res_on["w_stalls"] == 0,
      f"walk_load_prio=on: watched belts' and actors' checks (kinds 3, 7) never stand still a tick while thin ({res_on})")
check(res_on["pc_walk"] > 0,
      f"walk_load_prio=on: drift checks thinned while walking, not stopped (pc {res_on['pc_walk']} vs off {res_off['pc_walk']})")
check(res_on["run_thin"] == 0 and res_off["run_thin"] > 0,
      f"walk_load_prio=on: read_runs throttled while b.thin ({res_on['run_thin']} vs {res_off['run_thin']})")
check(not res_plain["thin_mid"] and res_plain["lim_mid"] == res_off["lim_mid"] and log_plain == log_off,
      f"walk_load_prio=on, hello without wlp: everything sent as with the option off "
      f"({len(log_plain)} vs {len(log_off)} bs messages, {res_plain} vs {res_off})")
print(f"  walk_load_prio off={res_off} on={res_on} plain={res_plain}")


# 1b. Two peers (slice 16's way): a joiner from a copy of storage keeps the same thin / drift-thinning state while a
# `wlp` client walks with walk_load_prio on.
fresh_world()
wp_raw_next, wp_raw_pairs = g.next, g.pairs
wp_src16 = (ROOT / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(wp_src16.split('lua.execute(r"""', 1)[1].split('""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
_set_bs_opt("walk_load_prio on")
for x in range(-52, -28):
    wb = spawn("transport-belt", x + 0.5, 0.5, direction=4, force="player")
    F.put_on_belt(wb, 1, "iron-plate", 0.5, 9000 + x)
for x in range(40, 90):
    wb = spawn("transport-belt", x + 0.5, 0.5, direction=4, force="player")
    F.put_on_belt(wb, 1, "copper-plate", 0.5, 9200 + x)
send({"t": "hello", "v": 1, "sid": "wp2", "w": 1, "z": 1, "bl": 1, "bs": 1, "wlp": 1})
send({"t": "budget", "u": 50})
send({"t": "focus", "x": fixed(-40.5), "y": fixed(0.5), "r": 128})
send({"t": "bfar", "r": 0, "n": 96, "m": 0})
tick(60)
take()
wpa = lua.table_from({"handlers": F.handlers})
wpa.storage = g.storage
wpb = g.F_load_peer(str(MOD / "control.lua"))
wpb.storage = g.F_deep_copy(g.storage)
wpb.on_load()
wp_flat = lua.eval("function(st) local b = st.f3d and st.f3d.bs; local r = b and b.round; "
                   "return {b and b.thin or false, b and b.thin_fr or false, b and b.wlp_dd or false, b and b.count or 0, "
                   "r and r.i or 0, r and r.j or 0, r and r.units or 0, b and b.lanes or {}} end")
wp_diff = None
wp_thin = 0
for k in range(240):
    if k % 3 == 0:
        g.F_two_packet(wpa, wpb, json.dumps({"t": "focus", "x": fixed(-40.5 + k / 3), "y": fixed(0.5), "r": 128}),
                       CLIENT_PORT)
    g.F_two_tick(wpa, wpb)
    wp_thin += 1 if wpa.storage.f3d.bs and wpa.storage.f3d.bs.thin else 0
    if k % 10 == 9:
        ta, tb = g.F_flatten(wp_flat(wpa.storage)), g.F_flatten(wp_flat(wpb.storage))
        if ta != tb:
            la, lb = set(ta.split("\n")), set(tb.split("\n"))
            wp_diff = f"tick {k}: only A {sorted(la - lb)[:4]} only B {sorted(lb - la)[:4]}"
            break
F.take_sent()
check(wp_thin > 0, f"two peers: the walk was thin for {wp_thin} ticks")
check(wp_diff is None, f"two peers: walk_load_prio's state in storage stays identical on a joiner: {wp_diff}")
g.storage = wpa.storage
g.next, g.pairs = wp_raw_next, wp_raw_pairs


# 2. walk_far_fix on vs off: unloaded chunk inside sq receives bfar promptly when sq shrinks/moves.
def _run_walk_far_fix(fix_on):
    fresh_world()
    _bi_mod = lua.eval('package.loaded["scripts.belt_items"]')
    _set_bs_opt("walk_far_fix " + ("on" if fix_on else "off"))
    send({"t": "hello", "v": 1, "sid": "wff", "w": 1, "z": 1, "bl": 1, "bs": 1})
    tick(5)
    take()
    # Chunk (1, 0) spans x=32..64, y=0..32. Spawn a belt with an item inside chunk (1, 0).
    b_far = spawn("transport-belt", 40.5, 10.5, force="player")
    F.put_on_belt(b_far, 1, "iron-plate", 0.5, 8101)
    send({"t": "sub", "c": [[0, 0], [1, 0]]})
    send({"t": "focus", "x": fixed(48.0), "y": fixed(16.0), "r": 128})
    send({"t": "bfar", "r": 200, "n": 16, "m": 0, "st": 1})
    # Cover chunk (1, 0) with s.bi.sq = { 48, 16, 40 } (covers x=8..88, y=-24..56),
    # while chunk (1, 0) has NEVER been sent via bfar (far.sent["1,0"] == nil).
    lua.execute('storage.f3d.bi = { sq = { 48, 16, 40 } }')
    _bi_mod.far_tick()
    done_inside = g.storage.f3d.far and g.storage.f3d.far.done["1,0"]
    sent_inside = g.storage.f3d.far and g.storage.f3d.far.sent["1,0"]
    check(sent_inside is None, f"walk_far_fix={fix_on}: chunk (1,0) was never sent via bfar while inside sq")

    # Shrink/move sq away from chunk (1, 0) and let far_tick run for one round (~210 ticks).
    lua.execute('storage.f3d.bi = { sq = { 0, 0, 16 } }')
    send({"t": "focus", "x": fixed(0.0), "y": fixed(0.0), "r": 128})
    got_bfar = []
    for _ in range(210):
        tick(1)
        for m in of_type(take(), "bfar"):
            got_bfar.append((m["cx"], m["cy"]))
    return {"done_inside": done_inside, "got_bfar": got_bfar}


wff_off = _run_walk_far_fix(False)
wff_on = _run_walk_far_fix(True)
check(wff_off["done_inside"] is not None and (1, 0) not in wff_off["got_bfar"],
      f"walk_far_fix=off: unsent chunk inside sq got far.done stamped and skipped bfar ({wff_off})")
check(wff_on["done_inside"] is None and (1, 0) in wff_on["got_bfar"],
      f"walk_far_fix=on: unsent chunk inside sq kept far.done nil and received bfar promptly ({wff_on})")
print(f"  walk_far_fix off={wff_off} on={wff_on}")


# 3. walk_lead and walk_scan_finds options toggle cleanly and sustained focus motion shifts lead forward.
fresh_world()
_wl_opts = lua.eval('package.loaded["scripts.belt_sim_options"]')
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 2})
res_wl = str(_set_bs_opt("walk_lead 8")[1])
check("walk_lead 8 (set)" in res_wl, f"walk_lead accepts valid integer ({res_wl[:120]})")
check(int(_wl_opts.O.walk_lead) == 8, f"walk_lead updated to 8 ({_wl_opts.O.walk_lead})")
res_ws = str(_set_bs_opt("walk_scan_finds 4")[1])
check("walk_scan_finds 4 (set)" in res_ws, f"walk_scan_finds accepts valid integer ({res_ws[:120]})")
check(int(_wl_opts.O.walk_scan_finds) == 4, f"walk_scan_finds updated to 4 ({_wl_opts.O.walk_scan_finds})")
res_wld = str(_set_bs_opt("walk_lead default")[1])
check("walk_lead 0" in res_wld and int(_wl_opts.O.walk_lead) == 0, f"walk_lead default is 0 ({_wl_opts.O.walk_lead})")
res_wsd = str(_set_bs_opt("walk_scan_finds default")[1])
check("walk_scan_finds 2" in res_wsd and int(_wl_opts.O.walk_scan_finds) == 2, f"walk_scan_finds default is 2 ({_wl_opts.O.walk_scan_finds})")
_set_bs_opt("walk_lead 12")
_set_bs_opt("walk_scan_finds 6")

send({"t": "hello", "v": 1, "sid": "wl", "w": 1, "z": 1, "bl": 1, "bs": 1})
send({"t": "bfar", "r": 0, "n": 64, "m": 0})
send({"t": "focus", "x": fixed(0.0), "y": fixed(0.0), "r": 64})
tick(2)
take()
for step_x in (2, 4, 6, 8, 10, 12):
    send({"t": "focus", "x": fixed(float(step_x)), "y": fixed(0.0), "r": 64})
    tick(1)
    take()
wl_bs = g.storage.f3d.bs
wl_fx = wl_bs and ((wl_bs.scanning and wl_bs.scanning.fx) or (wl_bs.scan and wl_bs.scan.fx))
check(wl_bs is not None and int(wl_bs.move_ticks or 0) >= 3 and int(wl_fx or 0) > 12,
      f"walk_lead shifts scan focus ahead on sustained movement (fx={wl_fx}, move_ticks={wl_bs and wl_bs.move_ticks})")
