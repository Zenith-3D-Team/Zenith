# Bridge test slice 58_belt_v2_perf_r2.py
# Bridge Perf R2 (`/f3d-bs sxp_stand_skip`, `sxp_stand_sleep`, `bre_run_v2`, `tail_lean`):
#   1. Option defaults & `/f3d-bs` toggles (opt-in defaults: `sxp_stand_skip=false`,
#      `sxp_stand_sleep=false`, `bre_run_v2=true`, `tail_lean=false`).
#   2. `sxp_stand_skip` + `sxp_stand_sleep`: standing packed splitter (`sxp=1`) skips `front_moved`
#      within `SPLIT_PC_TICKS` (24 ticks) via `sxp_kept` and caps quiet sleep to `SPLIT_PC_TICKS`
#      instead of forcing 6-tick `step_watch`; turning both off restores 6-tick `sxp_reads`.
#   3. `bre_run_v2`: `bre` asks for `c.ef and c.sp` skip `read_runs` when `bre_run_v2=false` (still
#      reading asked lane), restore `read_runs` when `bre_run_v2=true`, and keep `read_runs` for
#      plain Belt v1 clients regardless.
#   4. `tail_lean`:
#      - `event_belt` skips `catch_up_fn` when `any_read=false` (`tail_lean=true` vs `false`),
#        still runs `catch_up_fn` when `any_read=true`.
#      - `step_watch` skips `r_tail` for (a) `c.ef` actor-free splitters (`not rec[11]`), and
#        (b) `c.sp` with `sched` on when triggered solely by `dsince` (`not changed and not pickup_woke`).
#   5. Two-peer `F_flatten(storage)` determinism across R2 options.

R2_X, R2_Y = 8200.5, 8200.5
R2_HELLO_V2 = {"t": "hello", "v": 1, "sid": "r2-v2", "w": 1, "z": 0, "bl": 1, "bs": 1,
               "sxp": 1, "sp": 1, "ef": 1, "bin": 8}
R2_HELLO_V1 = {"t": "hello", "v": 1, "sid": "r2-v1", "w": 1, "z": 0, "bl": 1, "bs": 1,
               "sxp": 1, "bin": 8}


def r2_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def r2_tick(n, hello=R2_HELLO_V2):
    msgs = []
    for _ in range(n):
        if hello is not None and (int(g.game.tick) + 1) % 100 == 0:
            send(hello)
        tick(1)
        for item in F.take_sent().values():
            _, data = int(item[1]), sent_data(item)
            for m in protocol.split_datagram(data):
                for prob in protocol.problems(m):
                    check(False, f"58_belt_v2_perf_r2 protocol problem: {prob}")
                msgs.append(m)
    return msgs


# 1. Option defaults & toggles.
fresh_world()
r2_opts = g.package.loaded["scripts.belt_sim_options"]
r2_bs = g.package.loaded["scripts.belt_sim"]
check(r2_opts.OPTIONS["sxp_stand_skip"] is False
      and r2_opts.OPTIONS["sxp_stand_sleep"] is False
      and r2_opts.OPTIONS["bre_run_v2"] is True
      and r2_opts.OPTIONS["tail_lean"] is True,
      "Perf R2 defaults: sxp_stand_skip=false, sxp_stand_sleep=false, bre_run_v2=true, tail_lean=true")
for opt_k in ("sxp_stand_skip", "sxp_stand_sleep", "bre_run_v2", "tail_lean"):
    check(opt_k in list(r2_opts.OPTION_ORDER.values()), f"Perf R2 OPTION_ORDER includes {opt_k}")


# 2. `sxp_stand_skip` + `sxp_stand_sleep` on a standing packed splitter.
def r2_setup_packed_splitter():
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
    r2_opt("sx_packed on")
    r2_opt("split_quiet off")
    r2_opt("pflow off")
    r2_opt("sxp_stand_skip on")
    r2_opt("sxp_stand_sleep on")
    send({**R2_HELLO_V2, "w": 0})
    tick(1)
    send({**R2_HELLO_V2, "w": 1})
    send({"t": "focus", "x": fixed(R2_X), "y": fixed(R2_Y), "r": 48})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    sp = spawn("splitter", R2_X, R2_Y, force="player", direction=2, lines=8)
    uid = 58100
    for li in (1, 2, 3, 4):
        for pos in (0.0, 0.25, 0.50):
            uid += 1
            F.put_on_belt(sp, li, "iron-plate", pos, uid)
    for li in (5, 6, 7, 8):
        for pos in (0.0, 0.25):
            uid += 1
            F.put_on_belt(sp, li, "iron-plate", pos, uid)
    F["raise"]("script_raised_built", lua.table_from({"entity": sp}))
    # Warm up past SXP_STILL (8) and quiet_after (3) + quiet_backoff (4*qa=12 checks -> 48t).
    r2_tick(96, R2_HELLO_V2)
    return sp


sp_a = r2_setup_packed_splitter()
bs_a = g.package.loaded["scripts.belt_sim"]
sxp_probe = lua.eval("""
function(u)
  local b = storage.f3d.bs
  local st0 = b.sxp and b.sxp[u * 2]
  local rec = b.belts and b.belts[u]
  return {
    holding = bs_hold_fn(b, u),
    still0 = st0 and st0[7] or -1,
    still1 = st0 and st0[10] or -1,
    stand = st0 and st0.stand or false,
    check_t = st0 and st0.check_t or -1,
    due = rec and rec[13] or -1,
  }
end
""")
lua.execute("bs_hold_fn = function(b, u) local a, c = package.loaded['scripts.belt_sim'].counts, nil; "
            "local st0, st1 = b.sxp and b.sxp[u*2], b.sxp and b.sxp[u*2+1]; "
            "return (st0 ~= nil and (st0[1] ~= 0 or st0[2] ~= 0)) or (st1 ~= nil and (st1[1] ~= 0 or st1[2] ~= 0)) end")

st_a = sxp_probe(int(sp_a.unit_number))
check(bool(st_a["holding"]) and int(st_a["still0"]) >= 8 and bool(st_a["stand"]),
      f"sxp standing splitter armed and holding: {dict(st_a)}")
check(int(st_a["due"]) > int(g.game.tick) and int(st_a["due"]) - int(g.game.tick) <= 24,
      f"sxp_stand_sleep caps rec[13] within SPLIT_PC_TICKS (24): due={st_a['due']} now={g.game.tick}")

# Over 48 ticks (8 updates of 6 ticks) with sxp_stand_sleep + sxp_stand_skip ON:
# quiet_belts increments on sleeping updates, check_t advances on <=24t wakeups, and sxp_reads stays low (<= 6).
qb0 = int(bs_a.counts["quiet_belts"] or 0)
sr0 = int(bs_a.counts["sxp_reads"] or 0)
ct0 = int(st_a["check_t"])
r2_tick(48, R2_HELLO_V2)
qb1 = int(bs_a.counts["quiet_belts"] or 0)
sr1 = int(bs_a.counts["sxp_reads"] or 0)
st_after = sxp_probe(int(sp_a.unit_number))
check(qb1 - qb0 >= 4, f"sxp_stand_sleep sleeps standing packed splitter via quiet_belts (delta={qb1 - qb0})")
check(int(st_after["check_t"]) > ct0 and (sr1 - sr0) <= 6,
      f"sxp_stand_sleep wakes by 24t without 6t sxp_reads polling (check_t {ct0} -> {st_after['check_t']}, sxp_reads delta={sr1 - sr0})")

# With sxp_stand_sleep OFF and sxp_stand_skip ON: step_watch runs every 6 ticks,
# sxp_side skips front_moved within 24 ticks and increments sxp_kept!
r2_opt("sxp_stand_sleep off")
r2_tick(12, R2_HELLO_V2)
qb2 = int(bs_a.counts["quiet_belts"] or 0)
sr2 = int(bs_a.counts["sxp_reads"] or 0)
sk2 = int(bs_a.counts["sxp_kept"] or 0)
r2_tick(36, R2_HELLO_V2)
qb3 = int(bs_a.counts["quiet_belts"] or 0)
sr3 = int(bs_a.counts["sxp_reads"] or 0)
sk3 = int(bs_a.counts["sxp_kept"] or 0)
check(qb3 == qb2, f"sxp_stand_sleep off: no quiet_belts sleep on held splitter ({qb2} -> {qb3})")
check(sk3 - sk2 >= 4 and sr3 - sr2 <= 6,
      f"sxp_stand_skip on (sleep off): reuses st[7+h] via sxp_kept ({sk3 - sk2}) and cuts sxp_reads ({sr3 - sr2})")

# With BOTH sxp_stand_skip OFF and sxp_stand_sleep OFF: sxp_reads fires on every 6-tick update (2 lanes/side * 2 sides * 6 updates = 24).
# (Legacy front reads: split_evid_034 off, the "Zenith (belt v1)" launch file's setting. With it on, a standing blocked
# splitter with unchanged metadata keeps its last front through sxp_blocked_skip instead: checked below and in slice 71.)
r2_opt("split_evid_034 off")
r2_opt("sxp_stand_skip off")
r2_tick(6, R2_HELLO_V2)
sr4 = int(bs_a.counts["sxp_reads"] or 0)
sk4 = int(bs_a.counts["sxp_kept"] or 0)
r2_tick(36, R2_HELLO_V2)
sr5 = int(bs_a.counts["sxp_reads"] or 0)
sk5 = int(bs_a.counts["sxp_kept"] or 0)
check(sk5 == sk4 and (sr5 - sr4) >= 20,
      f"sxp_stand_skip off + sxp_stand_sleep off: restores full 6-tick sxp_reads ({sr5 - sr4}), sxp_kept delta=0 ({sk5 - sk4})")
r2_opt("split_evid_034 default")
r2_tick(6, R2_HELLO_V2)
sr6, sb6 = int(bs_a.counts["sxp_reads"] or 0), int(bs_a.counts["sxp_blocked_skip"] or 0)
r2_tick(36, R2_HELLO_V2)
sr7, sb7 = int(bs_a.counts["sxp_reads"] or 0), int(bs_a.counts["sxp_blocked_skip"] or 0)
check(sb7 > sb6 and (sr7 - sr6) + (sb7 - sb6) >= 20,
      f"split_evid_034 on (skip/sleep off): each 6-tick look reads the front or keeps it via sxp_blocked_skip "
      f"(reads {sr7 - sr6}, blocked skips {sb7 - sb6})")

# Re-enable sxp_stand_sleep + sxp_stand_skip and verify moving output wakes st.stand cleanly.
r2_opt("sxp_stand_skip on")
r2_opt("sxp_stand_sleep on")
r2_tick(48, R2_HELLO_V2)
lua.eval("function(e) local c = e.get_transport_line(5).get_detailed_contents(); return c[1] and c[1].unique_id end")
out_uid = int(lua.eval("function(e) local c = e.get_transport_line(5).get_detailed_contents(); return c[1] and c[1].unique_id end")(sp_a))
F.take_from_belt(sp_a, 5, out_uid)
r2_tick(30, R2_HELLO_V2)
st_moved = sxp_probe(int(sp_a.unit_number))
check(bool(st_moved["stand"]) is False, f"sxp_stand_sleep: output move clears st.stand ({st_moved})")
r2_opt("pflow default")


# 3. `bre_run_v2`: skips read_runs for c.ef + c.sp when off, restores when on, keeps v1 unchanged.
def r2_setup_run_chain(hello):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
    send({**hello, "w": 0})
    tick(1)
    send({**hello, "w": 1})
    send({"t": "focus", "x": fixed(R2_X + 2), "y": fixed(R2_Y), "r": 48})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    chain = [spawn("transport-belt", R2_X + i, R2_Y, force="player", direction=2) for i in range(5)]
    for i in range(4):
        F.link_belts(chain[i], chain[i + 1])
    uid = 58200
    for b in chain:
        for pos in (0.0, 0.25, 0.5, 0.75):
            uid += 1
            F.put_on_belt(b, 1, "iron-plate", pos, uid)
        F["raise"]("script_raised_built", lua.table_from({"entity": b}))
    r2_tick(12, hello)
    return chain


# bre_run_v2 = false (opt-in) with v2 client (ef=1, sp=1): read_runs skipped (`r_run` delta == 0).
chain_v2 = r2_setup_run_chain(R2_HELLO_V2)
r2_opt("det_tail_opt off")
r2_opt("bre_run_v2 off")
bs_m = g.package.loaded["scripts.belt_sim"]
rr0 = int(bs_m.counts["r_run"] or 0)
ask_mid = int(chain_v2[2].unit_number) * 8 + 1
send({"t": "bre", "l": [ask_mid]})
msgs_bre_off = r2_tick(12, R2_HELLO_V2)
rr1 = int(bs_m.counts["r_run"] or 0)
sl_asked = [m for m in msgs_bre_off if m.get("t") == "bs" and m.get("sl")]
check(rr1 == rr0 and len(sl_asked) >= 1,
      f"bre_run_v2=false (v2 ef+sp): skips read_runs (r_run={rr1 - rr0}) while reading asked lane (sl={len(sl_asked)})")

# bre_run_v2 = true with v2 client: restores read_runs (`r_run` > 0).
r2_opt("bre_run_v2 on")
rr2 = int(bs_m.counts["r_run"] or 0)
send({"t": "bre", "l": [ask_mid]})
r2_tick(12, R2_HELLO_V2)
rr3 = int(bs_m.counts["r_run"] or 0)
check(rr3 > rr2, f"bre_run_v2=true (v2 ef+sp): restores read_runs (r_run={rr3 - rr2})")

# Plain v1 client (no ef/sp) with bre_run_v2 = false: read_runs still runs!
# (Legacy raw run reads: lane_wake_034 off, the "Zenith (belt v1)" launch file's setting; the default run follows.)
chain_v1 = r2_setup_run_chain(R2_HELLO_V1)
r2_opt("bre_run_v2 off")
r2_opt("lane_wake_034 off")
bs_m = g.package.loaded["scripts.belt_sim"]
rr4 = int(bs_m.counts["r_run"] or 0)
send({"t": "bre", "l": [int(chain_v1[2].unit_number) * 8 + 1]})
r2_tick(12, R2_HELLO_V1)
rr5 = int(bs_m.counts["r_run"] or 0)
check(rr5 > rr4, f"bre_run_v2=false (v1 plain): still runs read_runs (r_run={rr5 - rr4})")
r2_opt("lane_wake_034 default")
# lane_wake_034 on (0.3.3 default): the run neighbours of a v1 client's asked lane are read or verified against their
# predicted packed state (det_reads_avoided), and the asked lane is sent.
chain_v1b = r2_setup_run_chain(R2_HELLO_V1)
r2_opt("bre_run_v2 off")
bs_m = g.package.loaded["scripts.belt_sim"]
rw6 = int(bs_m.counts["r_run"] or 0) + int(bs_m.counts["det_reads_avoided"] or 0)
ask_v1b = int(chain_v1b[2].unit_number) * 8 + 1
send({"t": "bre", "l": [ask_v1b]})
msgs_v1b = r2_tick(12, R2_HELLO_V1)
rw7 = int(bs_m.counts["r_run"] or 0) + int(bs_m.counts["det_reads_avoided"] or 0)
sl_v1b = sorted(bs_of(msgs_v1b)["sl"])
check(rw7 - rw6 >= 2 and ask_v1b in sl_v1b,
      f"bre_run_v2=false (v1 plain) + lane_wake_034: asked lane sent, run neighbours read or verified "
      f"(r_run+avoided={rw7 - rw6}, sl={sl_v1b[:6]})")
r2_opt("bre_run_v2 default")


# 4. `tail_lean`: event_belt any_read gate + step_watch splitter (not rec[11]) & drill dsince-only gates.
# lane_wake_034 (0.3.3 default) verifies a forced tail lane against its predicted packed state instead of reading it
# (det_reads_avoided): the legacy run counts raw r_tail reads; the default run counts tail work as r_tail + det_reads_avoided.
# (Legacy: lane_wake_034 off, the "Zenith (belt v1)" launch file's setting.)
def r2_tail_work(bs_m, lane_wake):
    c = bs_m.counts
    return int(c["r_tail"] or 0) + (int(c["det_reads_avoided"] or 0) if lane_wake else 0)


def r2_tail_section(lane_wake):
    lbl = "" if not lane_wake else "lane_wake_034 on: "
    # 4A: event_belt `any_read` gate.
    fresh_world()
    if not lane_wake:
        r2_opt("lane_wake_034 off")
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
    r2_opt("mach_anchor off")
    r2_opt("ins_driven on")
    r2_opt("tail_lean on")
    send({**R2_HELLO_V2, "w": 0})
    tick(1)
    send({**R2_HELLO_V2, "w": 1})
    send({"t": "focus", "x": fixed(R2_X), "y": fixed(R2_Y), "r": 48})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    eb_drop = spawn("transport-belt", R2_X, R2_Y, force="player", direction=2)
    eb_down = spawn("transport-belt", R2_X + 1, R2_Y, force="player", direction=2)
    F.link_belts(eb_drop, eb_down)
    eb_chest = spawn("wooden-chest", R2_X, R2_Y - 2, force="player")
    eb_ins = spawn("fast-inserter", R2_X, R2_Y - 1, force="player")
    eb_ins.pickup_target, eb_ins.drop_target = eb_chest, eb_drop
    eb_ins.held_stack.set_stack(lua.table_from({"name": "iron-plate", "count": 1}))
    F.put_on_belt(eb_drop, 1, "iron-plate", 0.5, 58301)
    F.put_on_belt(eb_drop, 2, "iron-plate", 0.5, 58302)
    for ent in (eb_drop, eb_down, eb_chest, eb_ins):
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
    r2_tick(12, R2_HELLO_V2)

    bs_m = g.package.loaded["scripts.belt_sim"]
    # Drop inserter hand WITHOUT changing eb_drop (any_read=false) under tail_lean=true vs false.
    rt0 = r2_tail_work(bs_m, lane_wake)
    eb_ins.held_stack.clear()
    r2_tick(6, R2_HELLO_V2)
    rt1 = r2_tail_work(bs_m, lane_wake)
    check(rt1 == rt0, f"{lbl}tail_lean=true (event_belt): skips catch_up when any_read=false (r_tail delta={rt1 - rt0})")

    r2_opt("tail_lean off")
    eb_ins.held_stack.set_stack(lua.table_from({"name": "iron-plate", "count": 1}))
    r2_tick(6, R2_HELLO_V2)
    rt2 = r2_tail_work(bs_m, lane_wake)
    eb_ins.held_stack.clear()
    r2_tick(6, R2_HELLO_V2)
    rt3 = r2_tail_work(bs_m, lane_wake)
    check(rt3 > rt2, f"{lbl}tail_lean=false (event_belt): runs catch_up even when any_read=false (r_tail delta={rt3 - rt2})")

    # With tail_lean=true and an actual item change on eb_drop (any_read=true), catch_up still runs.
    r2_opt("tail_lean on")
    eb_ins.held_stack.set_stack(lua.table_from({"name": "iron-plate", "count": 1}))
    r2_tick(6, R2_HELLO_V2)
    rt4 = r2_tail_work(bs_m, lane_wake)
    eb_ins.held_stack.clear()
    F.put_on_belt(eb_drop, 1, "iron-plate", 0.75, 58303)
    r2_tick(6, R2_HELLO_V2)
    rt5 = r2_tail_work(bs_m, lane_wake)
    check(rt5 > rt4, f"{lbl}tail_lean=true (event_belt): runs catch_up when any_read=true (r_tail delta={rt5 - rt4})")

    # 4B: step_watch (a) c.ef splitter without actor (not rec[11]) and (b) c.sp drill dsince-only.
    fresh_world()
    if not lane_wake:
        r2_opt("lane_wake_034 off")
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
    r2_opt("split_quiet off")
    r2_opt("sched on")
    r2_opt("tail_lean on")
    send({**R2_HELLO_V2, "w": 0})
    tick(1)
    send({**R2_HELLO_V2, "w": 1})
    send({"t": "focus", "x": fixed(R2_X + 4), "y": fixed(R2_Y), "r": 48})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})

    tl_sp = spawn("splitter", R2_X, R2_Y, force="player", direction=2, lines=8)
    tl_sp_down = spawn("transport-belt", R2_X + 1, R2_Y, force="player", direction=2)
    F.link_belts(tl_sp, tl_sp_down)
    tl_drill = spawn("electric-mining-drill", R2_X + 8, R2_Y - 1, force="player")
    tl_dr_belt = spawn("transport-belt", R2_X + 8, R2_Y, force="player", direction=2)
    tl_dr_down = spawn("transport-belt", R2_X + 9, R2_Y, force="player", direction=2)
    tl_drill.drop_target = tl_dr_belt
    F.link_belts(tl_dr_belt, tl_dr_down)
    for ent in (tl_sp, tl_sp_down, tl_drill, tl_dr_belt, tl_dr_down):
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
    r2_tick(12, R2_HELLO_V2)

    bs_m = g.package.loaded["scripts.belt_sim"]
    # (a) Splitter output changes (changed=true, sp_dirty=true) with c.ef=true: safe tail_lean=true still propagates r_tail.
    rt_s0 = r2_tail_work(bs_m, lane_wake)
    F.put_on_belt(tl_sp, 5, "iron-plate", 0.2, 58401)
    r2_tick(6, R2_HELLO_V2)
    rt_s1 = r2_tail_work(bs_m, lane_wake)
    check(rt_s1 > rt_s0, f"{lbl}tail_lean=true (step_watch c.ef splitter output changed): propagates r_tail (delta={rt_s1 - rt_s0})")

    r2_opt("tail_lean off")
    F.put_on_belt(tl_sp, 5, "iron-plate", 0.4, 58402)
    r2_tick(6, R2_HELLO_V2)
    rt_s2 = r2_tail_work(bs_m, lane_wake)
    check(rt_s2 > rt_s1, f"{lbl}tail_lean=false (step_watch c.ef splitter): runs r_tail (delta={rt_s2 - rt_s1})")

    # (b) Drill belt with dsince set (`b.dwake`), not changed and not pickup_woke, with c.sp and sched on:
    # tail_lean=true skips r_tail/r_drill, tail_lean=false runs r_tail/r_drill.
    r2_opt("tail_lean on")
    wake_dwake = lua.eval("function(u) local b = storage.f3d.bs; b.dwake = b.dwake or {}; b.dwake[u] = game.tick - 6; b.wake[u] = true end")
    rt_d0 = r2_tail_work(bs_m, lane_wake)
    wake_dwake(int(tl_dr_belt.unit_number))
    r2_tick(6, R2_HELLO_V2)
    rt_d1 = r2_tail_work(bs_m, lane_wake)
    check(rt_d1 == rt_d0, f"{lbl}tail_lean=true (step_watch c.sp dsince-only): skips r_tail (delta={rt_d1 - rt_d0})")

    r2_opt("tail_lean off")
    rt_d2 = r2_tail_work(bs_m, lane_wake)
    wake_dwake(int(tl_dr_belt.unit_number))
    r2_tick(6, R2_HELLO_V2)
    rt_d3 = r2_tail_work(bs_m, lane_wake)
    check(rt_d3 > rt_d2, f"{lbl}tail_lean=false (step_watch c.sp dsince-only): runs r_tail (delta={rt_d3 - rt_d2})")
    r2_opt("det_tail_opt default")
    if not lane_wake:
        r2_opt("lane_wake_034 default")


r2_tail_section(False)
r2_tail_section(True)


# 5. Two-peer `F_flatten(storage)` determinism across R2 options.
fresh_world()
r2_raw_next, r2_raw_pairs = g.next, g.pairs
r2_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(r2_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
r2_control = str(MOD / "control.lua")
r2_pa = g.F_load_peer(r2_control)
r2_handlers0 = F.handlers
F.handlers = r2_pa.handlers
r2_pa.on_load()
r2_mp_was = F.multiplayer
F.multiplayer = True

for opt_cmd in ("sx_packed on", "sxp_stand_skip on", "sxp_stand_sleep on", "bre_run_v2 off", "tail_lean on"):
    r2_opt(opt_cmd)
send({**R2_HELLO_V2, "w": 0})
tick(1)
send({**R2_HELLO_V2, "w": 1})
send({"t": "focus", "x": fixed(R2_X), "y": fixed(R2_Y), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

det_sp = spawn("splitter", R2_X, R2_Y, force="player", direction=2, lines=8)
det_dn = spawn("transport-belt", R2_X + 1, R2_Y, force="player", direction=2)
F.link_belts(det_sp, det_dn)
uid = 58500
for li in (1, 2, 3, 4):
    for pos in (0.0, 0.25, 0.50):
        uid += 1
        F.put_on_belt(det_sp, li, "iron-plate", pos, uid)
for li in (5, 6, 7, 8):
    for pos in (0.0, 0.25):
        uid += 1
        F.put_on_belt(det_sp, li, "iron-plate", pos, uid)
for ent in (det_sp, det_dn):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
tick(18)
F.take_sent()

r2_pb = g.F_load_peer(r2_control)
r2_pa.storage = g.storage
r2_pb.storage = g.F_deep_copy(g.storage)
r2_pb.on_load()


def r2_both(fn):
    for peer in (r2_pa, r2_pb):
        g.storage = peer.storage
        fn()
        peer.storage = g.storage
    g.storage = r2_pa.storage


det_ok = True
for step in range(90):
    if step == 30:
        g.F_two_packet(r2_pa, r2_pb, json.dumps({"t": "bre", "l": [int(det_dn.unit_number) * 8 + 1]}), CLIENT_PORT)
    if step == 60:
        r2_both(lambda: (r2_opt("sxp_stand_skip off"), r2_opt("sxp_stand_sleep off"),
                         r2_opt("bre_run_v2 on"), r2_opt("tail_lean off")))
    g.F_two_tick(r2_pa, r2_pb)
    if g.F_flatten(r2_pa.storage) != g.F_flatten(r2_pb.storage):
        det_ok = False
        check(False, f"58_belt_v2_perf_r2 two-peer storage diverged at step {step}")
        break
    F.take_sent()

check(det_ok and g.F_flatten(r2_pa.storage) == g.F_flatten(r2_pb.storage),
      "Perf R2 two-peer F_flatten(storage) matches identically across sxp_stand_skip/sleep, bre_run_v2, tail_lean")

# Restore harness globals & default options.
F.handlers = r2_handlers0
g.next, g.pairs = r2_raw_next, r2_raw_pairs
F.on_load()
g.package.loaded["scripts.belt_sim"].reset()
for name in ("sxp_stand_skip", "sxp_stand_sleep", "bre_run_v2", "tail_lean", "det_tail_opt",
             "sx_packed", "split_quiet", "mach_anchor", "ins_driven", "sched"):
    r2_opt(name + " default")
tick(2)
F.multiplayer = r2_mp_was
F.take_sent()

# A fresh full lane emits the exact same ordered items as a watch that already measured
# the ends. Charge the actual Lua API calls, including empty lanes at a moving edge.
fresh_world()
lua.execute("""
local read = package.loaded["scripts.belt_sim_read"]
local options = package.loaded["scripts.belt_sim_options"]
options.read_options()
local h = { CHECK_UNITS = 5, ITEM_UNITS = 2 }
read.init({counts = {read = 0, items = 0}}, h)
local function probe(n, given, lean, dedup)
  options.O.watch_lean = lean
  options.O.det_dedup_reads = dedup == true
  local dc, ends, totals = 0, 0, 0
  local entries = {}
  for i = 1, n do
    entries[i] = { unique_id = 22 - i, position = (3 + 64 * (i - 1)) / 256,
      stack = {name = "iron-plate", count = 2, quality = {name = "normal"}} }
  end
  local line = setmetatable({line_length = 1}, {__len = function() return n end})
  line.get_item_count = function() totals = totals + 1; return n * 2 end
  line.get_item_position = function(i) ends = ends + 1; return entries[i].position end
  line.get_detailed_contents = function() dc = dc + 1; return entries end
  local b = {lanes = {}, belts = {}, wset = {}}
  local p = h.new_payload(1)
  local stop = n > 0 and 3 + 64 * (n - 1) or -1
  local units = h.read_lane(b, {}, 2, 1, {line, len = {}}, false, p, given and n or nil,
    n > 0 and 3 or -1, stop, n * 2, "load")
  local lane = b.lanes[17]
  assert(units == 5 + 2 * n and lane[1] == n and lane[4] == n * 2)
  assert(lane[2] == (n > 0 and 3 or -1) and lane[3] == stop)
  assert(lane[10] == (n > 0 and 21 or nil) and lane[11] == (n > 0 and 22 - n or nil))
  assert(#p.sl == 3 + 4 * n and tonumber(p.sl[1]) == 17 and p.sl[3] == n)
  for i = 1, n do
    local j = 4 * i
    assert(tonumber(p.sl[j]) == 22 - i and tonumber(p.sl[j + 2]) == 3 + 64 * (i - 1)
      and tonumber(p.sl[j + 3]) == 2, "ordered items and stack sizes")
  end
  assert(ends == ((lean or given) and 0 or math.min(n, 2)), "redundant endpoint polling")
  assert(totals == ((given or n == 0) and 0 or 1))
  local want_dc = ((dedup and n == 0) or (lean and not given and n == 0)) and 0 or 1
  assert(dc == want_dc, "one detailed read per full lane")
end
for _, n in ipairs({4, 1, 0}) do
  probe(n, false, true, false)
  probe(n, true, true, false)
  probe(n, false, false, false)
  probe(n, true, true, true)
end
""")
fresh_world()
