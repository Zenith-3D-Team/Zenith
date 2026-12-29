# Bridge test slice 61_split_hrun_cert.py
# Verifies all four Worker 2-E2 pillars (plus E1 integration) under both JSON and --binary:
#   1. Pillar 1 (scan_delta, tick_dc, geom_cache, bre_single_lane, warm_from_bs): 0 divergence.
#   2. Pillar 2 (split_learn): 7-state machine (UNLEARNED..UNCERTAIN), Critical SplitSide Invariant
#      (b.sxp/sh released BEFORE sleeping in ST_PACKED_FLOW; never hold+sleep simultaneously; zero fake sx),
#      skipped check_splitter_ids, immediate wakes (bre, circuit, neighbor edit, leaving_hold).
#   3. Pillar 3 (hrun_compress + wire v10 gh): stack=1 and stack=3 promotion, O(1) hrun_check API call count
#      independent of group length (L=3 vs L=40; 0 interior get_detailed_contents() calls), JSON & binary gh
#      round-trip, gh suppression when client lacks gh=1, and instant lossless hrun_break (gre / pku / mismatch).
#   4. Pillar 4 (cert_v2): E1+E2 coverage (cov=1 via H.anchor.covered, H.splitq.steady, HRUN), watch_order gating,
#      downstream uncertainty propagation (-250, iv=12), and measurable API/poll reduction on 40-tile bus +
#      splitters + anchored machine.
#   5. Two-peer F_flatten(storage) determinism across all E2 optimizations.

import json
import pathlib

E2_X, E2_Y = 9200.5, 9200.5


def e2_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def e2_step(n=1, hello=None, port=CLIENT_PORT):
    msgs = []
    for _ in range(n):
        if hello is not None and (int(g.game.tick) + 1) % 100 == 0:
            send({**hello, "w": 1}, port=port)
        tick(1)
        for item in F.take_sent().values():
            p, data = int(item[1]), sent_data(item)
            if p != port:
                continue
            for m in protocol.split_datagram(data):
                for prob in protocol.problems(m):
                    check(False, f"61_split_hrun_cert protocol problem: {prob}")
                msgs.append(m)
    return msgs


def e2_parse_bs(msgs):
    out = {"lm": {}, "sl": {}, "pc": {}, "sh": {}, "sx": [], "gr": [], "gh": []}
    for m in of_type(msgs, "bs"):
        sl, i = m.get("sl", []), 0
        while i + 2 < len(sl):
            cnt = sl[i + 2]
            out["sl"][sl[i]] = (sl[i + 1], [sl[i + 3 + 4 * j:i + 7 + 4 * j] for j in range(cnt)])
            i += 3 + 4 * cnt
        lm = m.get("lm", [])
        for j in range(0, len(lm), 12):
            out["lm"][lm[j]] = lm[j + 1:j + 12]
        sh = m.get("sh", [])
        for j in range(0, len(sh), 2):
            out["sh"].setdefault(sh[j], []).append(sh[j + 1])
        sx = m.get("sx", [])
        for j in range(0, len(sx), 7):
            out["sx"].append(sx[j:j + 7])
        out["gr"].extend(m.get("gr", []))
        gh = m.get("gh", [])
        for j in range(0, len(gh), 8):
            out["gh"].append(gh[j:j + 8])
    return out


# =============================================================================================
# 1. Pillar 1 equivalence & zero-loss structural wins
# =============================================================================================
def run_p1_scan_geom(opts_on, lane_wake=False):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    tag = "on" if opts_on else "off"
    for name in ("scan_delta", "tick_dc", "geom_cache", "warm_from_bs", "bre_single_lane", "det_tail_opt"):
        e2_opt(f"{name} {tag}")
    # (Legacy raw neighbour reads: lane_wake_034 off, the "Zenith (belt v1)" launch file's setting. With it on, a
    # forced neighbour lane is verified against its predicted packed state instead of read: the lane_wake run below.)
    if not lane_wake:
        e2_opt("lane_wake_034 off")
    hello = {"t": "hello", "v": 1, "sid": f"p1-{tag}", "w": 0, "z": 0, "bl": 1, "bs": 1, "sxp": 1}
    send(hello)
    tick(2)
    F.take_sent()
    hello = {**hello, "w": 1}
    send(hello)
    send({"t": "focus", "x": fixed(E2_X), "y": fixed(E2_Y), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    belts = []
    for dx in range(-40, 48, 8):
        for dy in range(-40, 48, 8):
            e = spawn("transport-belt", E2_X + dx, E2_Y + dy, force="player", direction=4)
            F.put_on_belt(e, 1, "iron-plate", 0.25, 61000 + len(belts) * 2)
            F["raise"]("script_raised_built", lua.table_from({"entity": e}))
            belts.append(e)
    # Packed 3-belt chain (both lane 1 & lane 2 full) for bre_single_lane neighbor-side isolation
    chain = [spawn("transport-belt", E2_X + 20 + i, E2_Y + 3, force="player", direction=4) for i in range(3)]
    for a, b in zip(chain, chain[1:]):
        F.link_belts(a, b)
    for ci, ce in enumerate(chain):
        for li in (1, 2):
            for j in range(4):
                F.put_on_belt(ce, li, "iron-plate", 0.125 + 0.25 * j, 61100 + ci * 10 + li * 4 + j)
        F["raise"]("script_raised_built", lua.table_from({"entity": ce}))
    msgs0 = e2_step(18, hello)
    send({"t": "focus", "x": fixed(E2_X + 16), "y": fixed(E2_Y - 16), "r": 64})
    msgs1 = e2_step(18, hello)
    scan_snap = lua.eval("""function()
      local sc = storage.f3d.bs.scan
      local u = {}
      if sc then
        for i = 1, sc.n do u[sc.units[i]] = sc.rings[i] end
      end
      return { n = sc and sc.n or 0, u = u }
    end""")()
    lm0 = e2_parse_bs(msgs0 + msgs1)["lm"]
    # warm_chunk_lanes parity + bre_single_lane check
    cx, cy = int(E2_X // 32), int(E2_Y // 32)
    warm_res = lua.eval("""function(cx, cy)
      local bs = package.loaded["scripts.belt_sim"]
      local res = bs.warm_chunk_lanes(storage.f3d.bs, cx, cy)
      local n = 0
      if res then for _ in pairs(res) do n = n + 1 end end
      return { n = n }
    end""")(cx, cy)
    u_c0, u_c1, u_c2 = [int(ce.unit_number) for ce in chain]
    bs_p1 = g.package.loaded["scripts.belt_sim"]
    av0 = int(bs_p1.counts["det_reads_avoided"] or 0)
    send({"t": "bre", "l": [u_c1 * 8 + 1]})
    bre_msgs = e2_step(12, hello)
    p1_avoided[0] = int(bs_p1.counts["det_reads_avoided"] or 0) - av0
    bre_sl = sorted(e2_parse_bs(bre_msgs)["sl"].keys())
    return dict(scan_snap["u"]), dict(lm0), dict(warm_res), bre_sl, (u_c0, u_c1, u_c2)


p1_avoided = [0]
p1_on_u, p1_on_lm, p1_on_warm, p1_on_bre, p1_chain = run_p1_scan_geom(True)
p1_off_u, p1_off_lm, p1_off_warm, p1_off_bre, _ = run_p1_scan_geom(False)
check(p1_on_u == p1_off_u and len(p1_on_u) > 20,
      f"Pillar 1 scan_delta matches full rebuild identically ({len(p1_on_u)} belts)")
check(p1_on_lm == p1_off_lm and len(p1_on_lm) > 20,
      f"Pillar 1 geom_cache matches get_line_item_position meta identically ({len(p1_on_lm)} lanes)")
check(int(p1_on_warm["n"]) > 0 and int(p1_off_warm["n"]) == 0,
      f"Pillar 1 warm_from_bs synthesizes warm-margin chunk entries when on: on={p1_on_warm}, off={p1_off_warm}")
c0_u, c1_u, c2_u = p1_chain
check((c0_u * 8 + 1) in p1_on_bre and (c2_u * 8 + 1) in p1_on_bre
      and (c0_u * 8 + 2) not in p1_on_bre and (c2_u * 8 + 2) not in p1_on_bre
      and (c0_u * 8 + 2) in p1_off_bre and (c2_u * 8 + 2) in p1_off_bre,
      f"Pillar 1 bre_single_lane skips opposite lane k^1 on packed neighbors: chain={p1_chain} on={p1_on_bre} off={p1_off_bre}")
_, _, _, p1_lw_bre, p1_lw_chain = run_p1_scan_geom(True, lane_wake=True)
lw0, _, lw2 = p1_lw_chain
check((lw0 * 8 + 2) not in p1_lw_bre and (lw2 * 8 + 2) not in p1_lw_bre
      and (((lw0 * 8 + 1) in p1_lw_bre and (lw2 * 8 + 1) in p1_lw_bre) or p1_avoided[0] >= 2),
      f"Pillar 1 bre_single_lane + lane_wake_034: neighbours' asked side read or verified, opposite lane untouched: "
      f"chain={p1_lw_chain} bre={p1_lw_bre} avoided={p1_avoided[0]}")


# =============================================================================================
# 2. Pillar 2 (split_learn): 7 states, Hold-Release-Before-Sleep Invariant, wakes
# =============================================================================================
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
for name in ("split_learn", "split_quiet"):
    e2_opt(f"{name} on")
e2_opt("split_verify 24")
e2_opt("split_verify_max 240")
h_sq = {"t": "hello", "v": 1, "sid": "e2-sq", "w": 0, "z": 0, "bl": 1, "bs": 1, "sxp": 1}
send(h_sq)
tick(2)
F.take_sent()
h_sq = {**h_sq, "w": 1}
send(h_sq)
send({"t": "focus", "x": fixed(E2_X), "y": fixed(E2_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

# (a) ST_EMPTY (1) + wake on item arrival -> ST_UNCERTAIN (6)
sp_empty = spawn("splitter", E2_X, E2_Y, force="player", direction=4, lines=8)
u_emp = int(sp_empty.unit_number)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_empty}))
e2_step(42, h_sq)
emp_st = int(lua.eval("function(a1) return storage.f3d.bs.belts[a1].sq[1].st end")(u_emp))
check(emp_st == 1, f"Pillar 2 STEADY_EMPTY (state 1) reached on idle empty splitter: got {emp_st}")
F.put_on_belt(sp_empty, 1, "iron-plate", 0.25, 61200)
e2_step(54, h_sq)
emp_woke = int(lua.eval("function(a1) return storage.f3d.bs.belts[a1].sq[1].st end")(u_emp))
check(emp_woke == 6 or emp_woke == 0, f"Pillar 2 STEADY_EMPTY wakes immediately on item arrival: got {emp_woke}")

# (b) ST_BLOCKED (2) + skipped check_splitter_ids + wake on output drain
sp_blk = spawn("splitter", E2_X + 6, E2_Y, force="player", direction=4, lines=8)
u_blk = int(sp_blk.unit_number)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_blk}))
for li, uid_b in ((1, 61210), (3, 61220), (5, 61230), (7, 61240)):
    F.put_on_belt(sp_blk, li, "iron-plate", 0.125, uid_b)
    F.put_on_belt(sp_blk, li, "iron-plate", 0.375, uid_b + 1)
e2_step(48, h_sq)
blk_probe = lua.eval("""function(u)
  local b = storage.f3d.bs
  local r = b.belts[u]
  local s = r.sq and r.sq[1]
  return { st = s and s.st or -1, q_lane = package.loaded["scripts.belt_sim_splitq"].quiet_lane(b, u, 5, {input=4}) }
end""")(u_blk)
check(int(blk_probe["st"]) == 2 and bool(blk_probe["q_lane"]) is True,
      f"Pillar 2 STEADY_BLOCKED (state 2) reached & check_splitter_ids skipped via quiet_lane: {dict(blk_probe)}")
F.move_on_belt(sp_blk, 5, 61230, None)
F.put_on_belt(sp_blk, 5, "iron-plate", 0.375, 61239)
blk_woke = 2
for _ in range(10):
    e2_step(6, h_sq)
    blk_woke = int(lua.eval("function(a1) local s = storage.f3d.bs.belts[a1].sq[1]; return s and s.st or -1 end")(u_blk))
    if blk_woke in (0, 6):
        break
check(blk_woke == 6 or blk_woke == 0, f"Pillar 2 STEADY_BLOCKED wakes on output UID change: {blk_woke}")

# (c) ST_PACKED_FLOW (3) & Critical SplitSide Invariant: release open sxp/sh holds BEFORE sleeping!
sp_flow = spawn("splitter", E2_X + 12, E2_Y, force="player", direction=4, lines=8)
u_fl = int(sp_flow.unit_number)
F.belt_behaviors[sp_flow] = lua.table_from({"enabled": True})
F["raise"]("script_raised_built", lua.table_from({"entity": sp_flow}))
# Start backed so sxp holds fronts (n < split_teach), then cycle regular packed crossings into outputs
for li, base in ((1, 61300), (3, 61310), (5, 61320), (7, 61330)):
    F.put_on_belt(sp_flow, li, "iron-plate", 0.125, base)
    F.put_on_belt(sp_flow, li, "iron-plate", 0.375, base + 1)
e2_step(30, h_sq)
held_pre = bool(lua.eval("""function(a1)
  local b = storage.f3d.bs; local r = b.belts[a1]; local sx = b.sxp and b.sxp[a1*2]
  return (sx ~= nil and ((sx[1] or 0) ~= 0 or (sx[2] or 0) ~= 0)) or (r and r.sh0 == true) or false
end""")(u_fl))
check(held_pre, "Pillar 2 ST_PACKED_FLOW setup: sxp/sh holds packed splitter fronts before flow teach")
flow_uid = 61400
saw_release_before_or_at_sleep = False
simultaneous_hold_and_sleep = False
for k in range(1, 24):
    half = k % 2
    out_l = 5 if half == 1 else 7
    in_l = 1 if half == 1 else 3
    flow_uid += 1
    c_out = lua.eval("function(e, li) local c = e.get_transport_line(li).get_detailed_contents(); return c[1] and c[1].unique_id or 0 end")(sp_flow, out_l)
    if int(c_out) > 0:
        F.move_on_belt(sp_flow, out_l, int(c_out), None)
    F.put_on_belt(sp_flow, out_l, "iron-plate", 0.125, flow_uid)
    c_in = lua.eval("function(e, li) local c = e.get_transport_line(li).get_detailed_contents(); return c[1] and c[1].unique_id or 0 end")(sp_flow, in_l)
    if int(c_in) > 0:
        F.move_on_belt(sp_flow, in_l, int(c_in), None)
    F.put_on_belt(sp_flow, in_l, "iron-plate", 0.375, flow_uid + 1000)
    msgs_fl = e2_step(6, h_sq)
    st_snap = lua.eval("""function(u)
      local b = storage.f3d.bs; local r = b.belts[u]; local s = r.sq and r.sq[1]
      local sx = b.sxp and b.sxp[u*2]
      return {
        st = s and s.st or -1,
        sxp = (sx ~= nil and ((sx[1] or 0) ~= 0 or (sx[2] or 0) ~= 0)) or false,
        sh0 = r.sh0 or false,
      }
    end""")(u_fl)
    st_val = int(st_snap["st"])
    has_hold = bool(st_snap["sxp"]) or bool(st_snap["sh0"])
    if st_val in (3, 4, 5) and has_hold:
        simultaneous_hold_and_sleep = True
    for r in e2_parse_bs(msgs_fl)["sx"]:
        if r[0] == u_fl and r[1] == 0 and r[3] == -1 and r[5] == 0 and r[6] == 0:
            saw_release_before_or_at_sleep = True
    if st_val in (3, 5) and saw_release_before_or_at_sleep:
        break
fl_st = int(lua.eval("function(a1) return storage.f3d.bs.belts[a1].sq[1].st end")(u_fl))
check(fl_st in (3, 5) and not simultaneous_hold_and_sleep and saw_release_before_or_at_sleep,
      f"Pillar 2 Hold-Release-Before-Sleep Invariant holds on flowing sleep: st={fl_st}, release={saw_release_before_or_at_sleep}, overlap={simultaneous_hold_and_sleep}")

# (d) Circuit priority change wakes ST_PACKED_FLOW / ST_PRIO_SAT -> ST_UNCERTAIN (6)
sp_flow.splitter_output_priority = "left"
e2_step(12, h_sq)
circ_st = int(lua.eval("function(a1) return storage.f3d.bs.belts[a1].sq[1].st end")(u_fl))
check(circ_st == 6 or circ_st == 0, f"Pillar 2 circuit toggle wakes steady splitter: {circ_st}")

# (e) ST_PRIO_SAT (4): priority output saturated + filter splitter
sp_prio = spawn("splitter", E2_X + 18, E2_Y, force="player", direction=4, lines=8)
sp_prio.splitter_output_priority = "left"
F["raise"]("script_raised_built", lua.table_from({"entity": sp_prio}))
u_pr = int(sp_prio.unit_number)
for li, base in ((1, 61450), (3, 61455), (5, 61460)):
    F.put_on_belt(sp_prio, li, "iron-plate", 0.125, base)
    F.put_on_belt(sp_prio, li, "iron-plate", 0.375, base + 1)
e2_step(18, h_sq)
prio_uid = 61470
for _ in range(4):
    prio_uid += 1
    c_out7 = lua.eval("function(e) local c = e.get_transport_line(7).get_detailed_contents(); return c[1] and c[1].unique_id or 0 end")(sp_prio)
    if int(c_out7) > 0:
        F.move_on_belt(sp_prio, 7, int(c_out7), None)
    F.put_on_belt(sp_prio, 7, "iron-plate", 0.125, prio_uid)
    e2_step(12, h_sq)
pr_snap = lua.eval("""function(u)
  local r = storage.f3d.bs.belts[u]; local s = r.sq and r.sq[1]
  return { st = s and s.st or -1, n = s and s.n or 0 }
end""")(u_pr)
check(int(pr_snap["st"]) == 4, f"Pillar 2 ST_PRIO_SAT (state 4) reached on saturated priority output: {dict(pr_snap)}")

sp_flt = spawn("splitter", E2_X + 24, E2_Y, force="player", direction=4, lines=8)
sp_flt.splitter_filter = "copper-plate"
sp_flt.splitter_output_priority = "left"
F["raise"]("script_raised_built", lua.table_from({"entity": sp_flt}))
u_flt = int(sp_flt.unit_number)
F.put_on_belt(sp_flt, 1, "iron-plate", 0.125, 61480)
F.put_on_belt(sp_flt, 5, "copper-plate", 0.125, 61485)
F.put_on_belt(sp_flt, 5, "copper-plate", 0.375, 61486)
e2_step(18, h_sq)
flt_uid = 61490
for _ in range(5):
    flt_uid += 1
    c_f7 = lua.eval("function(e) local c = e.get_transport_line(7).get_detailed_contents(); return c[1] and c[1].unique_id or 0 end")(sp_flt)
    if int(c_f7) > 0:
        F.move_on_belt(sp_flt, 7, int(c_f7), None)
    F.put_on_belt(sp_flt, 7, "iron-plate", 0.125, flt_uid)
    e2_step(12, h_sq)
flt_st = int(lua.eval("function(u) local r = storage.f3d.bs.belts[u]; return r.sq and r.sq[1] and r.sq[1].st or -1 end")(u_flt))
check(flt_st == 4, f"Pillar 2 ST_PRIO_SAT (state 4) reached on filter splitter: {flt_st}")

# (f) ST_TRICKLE (5) + bre wake -> ST_UNCERTAIN (6)
sp_tr = spawn("splitter", E2_X + 30, E2_Y, force="player", direction=4, lines=8)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_tr}))
u_tr = int(sp_tr.unit_number)
e2_step(12, h_sq)
tr_uid = 61510
for k in range(1, 6):
    tr_uid += 1
    out_l = 5 if (k % 2) == 1 else 7
    in_l = 1 if (k % 2) == 1 else 3
    for li_clr in (5, 7, 1, 3):
        c_clr = lua.eval("function(e, li) local c = e.get_transport_line(li).get_detailed_contents(); return c[1] and c[1].unique_id or 0 end")(sp_tr, li_clr)
        if int(c_clr) > 0:
            F.move_on_belt(sp_tr, li_clr, int(c_clr), None)
    F.put_on_belt(sp_tr, out_l, "iron-plate", 0.125, tr_uid)
    F.put_on_belt(sp_tr, in_l, "iron-plate", 0.375, tr_uid + 50)
    e2_step(12, h_sq)
tr_st = int(lua.eval("function(u) local r = storage.f3d.bs.belts[u]; return r.sq and r.sq[1] and r.sq[1].st or -1 end")(u_tr))
check(tr_st == 5, f"Pillar 2 ST_TRICKLE (state 5) reached on sparse regular crossings: {tr_st}")
send({"t": "bre", "l": [u_tr * 8 + 5]})
e2_step(6, h_sq)
tr_woke = int(lua.eval("function(u) local r = storage.f3d.bs.belts[u]; return r.sq and r.sq[1] and r.sq[1].st or -1 end")(u_tr))
check(tr_woke == 6 or tr_woke == 0, f"Pillar 2 ST_TRICKLE wakes on bre request: {tr_woke}")

for name in ("split_learn", "split_quiet", "split_verify", "split_verify_max"):
    e2_opt(f"{name} default")


# =============================================================================================
# 3. Pillar 3 (hrun_compress + Wire v10 gh): stack=1 & stack=3, O(1) L=3 vs L=40, lossless break
# =============================================================================================
def test_hrun_length(L, stack_sz):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
    e2_opt("grp on")
    e2_opt("grp_read on")
    e2_opt("hrun_compress on")
    h_hr = {"t": "hello", "v": 1, "sid": f"hr-{L}-{stack_sz}", "w": 0, "z": 1, "bl": 1, "bs": 1,
            "lg": 1, "gr": 1, "gh": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})}
    send(h_hr)
    tick(2)
    F.take_sent()
    h_hr = {**h_hr, "w": 1}
    send(h_hr)
    send({"t": "focus", "x": fixed(E2_X + L // 2), "y": fixed(E2_Y), "r": 96})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    bus = [spawn("transport-belt", E2_X + k, E2_Y, force="player", direction=4) for k in range(L)]
    for a, b in zip(bus, bus[1:]):
        F.link_belts(a, b)
    uid = 61500
    for ent in bus:
        for j in range(4):
            uid += 1
            F.put_on_belt(ent, 1, "iron-plate", 0.125 + 0.25 * j, uid, None, None, stack_sz)
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
    msgs = e2_step(42, h_hr)
    gid = int(lua.eval("function() return next(storage.f3d.bs.grp and storage.f3d.bs.grp.hr or {}) or 0 end")())
    hr = lua.eval("function(a1) local h = storage.f3d.bs.grp.hr[a1]; return h and {h.state, h.stack, h.total_n} or {0,0,0} end")(gid)
    check(gid > 0 and int(hr[1]) > 0 and int(hr[2]) == stack_sz and int(hr[3]) == L * 4 * stack_sz,
          f"Pillar 3 HRUN promotes L={L} stack={stack_sz}: gid={gid}, state/stack/total={list(hr.values())}")
    gh_rows = e2_parse_bs(msgs)["gh"]
    check(len(gh_rows) >= 1 and gh_rows[0][2] == int(hr[1]) * 8 + stack_sz and gh_rows[0][4] == L * 4 * stack_sz,
          f"Pillar 3 bs.gh emitted & round-tripped (BINARY={BINARY}): {gh_rows[:2]}")

    # Measure Factorio line API calls inside O(1) hrun_check(b, gid, p, now, true)
    tick(1)
    F.take_sent()
    stats = lua.eval("""function(gid)
      local b = storage.f3d.bs
      local g = b.grp
      local keys = g.mem[gid]
      local bs_mod = package.loaded["scripts.belt_sim"]
      local gsum = package.loaded["scripts.belt_sim_group_sum"]
      local boundary_calls, interior_calls, interior_dc = 0, 0, 0
      local saved = {}
      local L = #keys
      for idx = 1, L do
        local key = keys[idx]
        local u = math.floor((key - 1) / 8)
        local li = key - u * 8
        local belt = b.belts[u][1]
        local lines = belt.get_transport_line and {belt.get_transport_line(li)} or nil
        -- Spy directly via cached_fns wrapper when cached, OR line_cache
        local lc = bs_mod.cached_lines(u)
        local f = lc and bs_mod.cached_fns(lc, li)
        local is_bnd = (idx == 1 or idx == L)
        if f then
          local o1, o2, o3, o4 = f[1], f[2], f[3], f[4]
          saved[idx] = {f, o1, o2, o3, o4}
          f[1] = function(...) if is_bnd then boundary_calls = boundary_calls + 1 else interior_calls = interior_calls + 1 end return o1(...) end
          f[2] = function(...) if is_bnd then boundary_calls = boundary_calls + 1 else interior_calls = interior_calls + 1 end return o2(...) end
          f[3] = function(...) if is_bnd then boundary_calls = boundary_calls + 1 else interior_calls = interior_calls + 1 interior_dc = interior_dc + 1 end return o3(...) end
          if o4 then
            f[4] = function(...) if is_bnd then boundary_calls = boundary_calls + 1 else interior_calls = interior_calls + 1 end return o4(...) end
          end
        end
      end
      gsum.hrun_check(b, gid, nil, game.tick + 500, true)
      for _, s in pairs(saved) do
        local f = s[1]
        f[1], f[2], f[3], f[4] = s[2], s[3], s[4], s[5]
      end
      return {bnd = boundary_calls, mid = interior_calls, mid_dc = interior_dc}
    end""")(gid)
    check(int(stats["mid_dc"]) == 0 and int(stats["mid"]) <= 4,
          f"Pillar 3 O(1) hrun_check L={L}: 0 interior get_detailed_contents, <=4 sentinel cheap calls: {dict(stats)}")
    return bus, gid, int(stats["bnd"]) + int(stats["mid"])


_, _, calls_L3 = test_hrun_length(3, 1)
bus40, gid40, calls_L40 = test_hrun_length(40, 3)
check(calls_L40 == calls_L3 and calls_L40 > 0,
      f"Pillar 3 O(1) hrun_check API call count independent of L: L=3 ({calls_L3}) == L=40 ({calls_L40})")

# Wire v10 binary + JSON round-trip test via tools/protocol.py directly for `gh`
raw_gh_msg = {"t": "bs", "k": 100, "part": 1, "parts": 1, "p": 6, "w": 1,
              "fx": 0, "fy": 0, "fr": 48, "gh": [gid40, 100, 11, 2, 480, 61501, 32, 224]}
check(not protocol.problems(raw_gh_msg), f"protocol.problems accepts valid gh msg: {protocol.problems(raw_gh_msg)}")
dec_gh = protocol.decode_frames(protocol.encode_datagram([protocol.encode_message(raw_gh_msg, version=10)], version=10))
check(len(dec_gh) == 1 and dec_gh[0].get("gh") == raw_gh_msg["gh"],
      f"protocol.py wire v10 gh binary round-trip exact: {dec_gh}")

# Instant lossless break via interior wake_unit (simulating pku / drop)
mid_belt = bus40[20]
lua.eval("function(a1) package.loaded['scripts.belt_sim'].wake_unit(a1) end")(int(mid_belt.unit_number))
brk_msgs = e2_step(12)
hr_post_brk = int(lua.eval("function(a1) local h = storage.f3d.bs.grp.hr[a1]; return h and h.state or -1 end")(gid40))
brk_parsed = e2_parse_bs(brk_msgs)
check(hr_post_brk == 0 and len(brk_parsed["gr"]) > 0,
      f"Pillar 3 wake_unit on interior tile breaks HRUN losslessly to atomic gr: state={hr_post_brk}, gr_len={len(brk_parsed['gr'])}")

# Suppress bs.gh when hello omits gh=1 (wire v9/legacy client compatibility)
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
e2_opt("grp on")
e2_opt("grp_read on")
e2_opt("hrun_compress on")
h_nogh = {"t": "hello", "v": 1, "sid": "nogh", "w": 0, "z": 1, "bl": 1, "bs": 1, "lg": 1, "gr": 1}
send(h_nogh)
tick(2)
F.take_sent()
h_nogh = {**h_nogh, "w": 1}
send(h_nogh)
send({"t": "focus", "x": fixed(E2_X), "y": fixed(E2_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
nogh_bus = [spawn("transport-belt", E2_X + k, E2_Y, force="player", direction=4) for k in range(3)]
for a, b in zip(nogh_bus, nogh_bus[1:]):
    F.link_belts(a, b)
for k, ent in enumerate(nogh_bus):
    for j in range(4):
        F.put_on_belt(ent, 1, "iron-plate", 0.125 + 0.25 * j, 61680 + k * 4 + j)
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
nogh_msgs = e2_step(42, h_nogh)
check(len(e2_parse_bs(nogh_msgs)["gh"]) == 0,
      f"Pillar 3 bs.gh suppressed completely when client omits gh=1: {e2_parse_bs(nogh_msgs)['gh']}")

for name in ("hrun_compress", "grp_read", "grp"):
    e2_opt(f"{name} default")


# =============================================================================================
# 4. Pillar 4 (cert_v2): E1+E2 coverage, watch_order gating & API/poll reduction benchmark
# =============================================================================================
def run_cert_workload(cert_v2_on):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
    if cert_v2_on:
        for o in ("grp on", "grp_sum off", "grp_read off", "hrun_compress on", "split_learn on",
                  "split_quiet on", "cert_reads on", "cert_v2 on", "cert_confirm 6", "cert_ceil 900", "cert_view 0", "mach_anchor on"):  # (cert_v2 alone: neither regular check)
            e2_opt(o)
        hello = {"t": "hello", "v": 1, "sid": "e2-v2", "w": 0, "z": 1, "bl": 1, "bs": 1,
                 "lg": 1, "sxp": 1, "sp": 1, "hp": 1, "cr": 1, "ef": 1, "gh": 1}
    else:
        for o in ("grp off", "hrun_compress off", "split_learn off", "split_quiet off", "cert_reads off", "cert_v2 off"):
            e2_opt(o)
        hello = {"t": "hello", "v": 1, "sid": "e2-base", "w": 0, "z": 1, "bl": 1, "bs": 1, "sxp": 1}
    send(hello)
    tick(2)
    F.take_sent()
    hello = {**hello, "w": 1}
    send(hello)
    send({"t": "focus", "x": fixed(E2_X + 20), "y": fixed(E2_Y), "r": 96})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    # 40-tile packed homogeneous bus
    bus = [spawn("transport-belt", E2_X + k, E2_Y, force="player", direction=4) for k in range(40)]
    for a, b in zip(bus, bus[1:]):
        F.link_belts(a, b)
    uid = 61700
    for ent in bus:
        for j in range(4):
            uid += 1
            F.put_on_belt(ent, 1, "iron-plate", 0.125 + 0.25 * j, uid)
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
    # Idle/steady splitter + anchored assembling machine/inserter pair
    sp_w = spawn("splitter", E2_X + 4, E2_Y + 6, force="player", direction=4, lines=8)
    F["raise"]("script_raised_built", lua.table_from({"entity": sp_w}))
    mach_w = spawn("assembling-machine-1", E2_X + 8, E2_Y + 10, force="player")
    ins_w = spawn("inserter", E2_X + 8, E2_Y + 8, force="player")
    belt_w = spawn("transport-belt", E2_X + 8, E2_Y + 6, force="player", direction=4)
    ins_w.pickup_target = mach_w
    ins_w.drop_target = belt_w
    F.put_on_belt(belt_w, 1, "iron-plate", 0.125, 61950)
    for ent in (mach_w, ins_w, belt_w):
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
    # Warm up so HRUN, split_learn, mach_anchor, and cert_v2 stabilize
    e2_step(180, hello)
    if cert_v2_on:
        # Mark anchor confident to verify E1 H.anchor.covered() -> cov=1 integration directly
        lua.eval("""function(mu, a1)
          local b = storage.f3d.bs
          if b.anchors and b.anchors[mu] then b.anchors[mu].conf = 100 end
          package.loaded["scripts.belt_sim"].cert.on_actor_wake(b, a1)
        end""")(int(mach_w.unit_number), int(belt_w.unit_number))
        e2_step(60, hello)
    bs_mod = g.package.loaded["scripts.belt_sim"]
    c0 = {k: int(bs_mod.counts[k] or 0) for k in ("read", "pc", "cert_watch_skip", "dc_cache_hits")}
    e2_step(180, hello)
    dc1 = int(bs_mod.counts["read"] or 0) - c0["read"]
    pc1 = int(bs_mod.counts["pc"] or 0) - c0["pc"]
    wskip = int(bs_mod.counts["cert_watch_skip"] or 0) - c0["cert_watch_skip"]
    cov_snap = None
    if cert_v2_on:
        cov_snap = lua.eval("""function(bu, su)
          local b = storage.f3d.bs; local gid = next(b.grp.hr or {})
          local sg = gid and b.cert.sub[gid]
          local sb = b.cert.sub[-bu]
          local ss = b.cert.sub[-su]
          return {
            hr_cov = sg and sg.cov or -1, hr_sc = sg and sg.score or -1,
            anc_cov = sb and sb.cov or -1, anc_sc = sb and sb.score or -1,
            sp_cov = ss and ss.cov or -1, sp_sc = ss and ss.score or -1,
          }
        end""")(int(belt_w.unit_number), int(sp_w.unit_number))
    return dc1, pc1, wskip, (dict(cov_snap) if cov_snap else None)


reads_v2, pc_v2, wskip_v2, cov_v2 = run_cert_workload(True)
reads_base, pc_base, _, _ = run_cert_workload(False)
check(cov_v2 is not None and int(cov_v2["hr_cov"]) == 1 and int(cov_v2["sp_cov"]) == 1 and int(cov_v2["anc_cov"]) == 1,
      f"Pillar 4 cert_v2 integrates HRUN, splitq.steady, and anchor.covered into cov=1: {cov_v2}")
check(wskip_v2 > 0, f"Pillar 4 watch_order gating skips certified quiet belts: cert_watch_skip={wskip_v2}")
check(reads_v2 <= reads_base and pc_v2 < pc_base,
      f"Pillar 4 cert_v2 reduces steady polls on 40-tile bus+splitter+anchor: reads {reads_base}->{reads_v2}, pc {pc_base}->{pc_v2}")
e2_opt("cert_ceil default")
e2_opt("cert_view default")

# Downstream uncertainty propagation (-250 score, iv = 12) on bre / mismatch
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
for o in ("grp off", "cert_reads on", "cert_v2 on"):
    e2_opt(o)
h_prop = {"t": "hello", "v": 1, "sid": "e2-prop", "w": 0, "z": 1, "bl": 1, "bs": 1, "cr": 1}
send(h_prop)
tick(2)
F.take_sent()
h_prop = {**h_prop, "w": 1}
send(h_prop)
send({"t": "focus", "x": fixed(E2_X), "y": fixed(E2_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
b_up = spawn("transport-belt", E2_X, E2_Y, force="player", direction=4)
b_dn = spawn("transport-belt", E2_X + 1, E2_Y, force="player", direction=4)
F.link_belts(b_up, b_dn)
F.put_on_belt(b_up, 1, "iron-plate", 0.25, 61980)
F.put_on_belt(b_dn, 1, "iron-plate", 0.25, 61981)
for ent in (b_up, b_dn):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
e2_step(24, h_prop)
u_up, u_dn = int(b_up.unit_number), int(b_dn.unit_number)
pre_dn = lua.eval("""function(du)
  local s = storage.f3d.bs.cert.sub[-du]
  if s then s.score = 600; s.iv = 240 end
  return s and s.score or -1
end""")(u_dn)
send({"t": "bre", "l": [u_up * 8 + 1]})
e2_step(6, h_prop)
post_dn = lua.eval("""function(du)
  local s = storage.f3d.bs.cert.sub[-du]
  return { score = s and s.score or -1, iv = s and s.iv or -1 }
end""")(u_dn)
check(pre_dn == 600 and int(post_dn["score"]) == 350 and int(post_dn["iv"]) == 12,
      f"Pillar 4 downstream uncertainty propagation drops neighbor score by -250 and iv=12: {dict(post_dn)}")


# =============================================================================================
# 5. Two-Peer MP F_flatten(storage) Determinism
# =============================================================================================
fresh_world()
mp_was = F.multiplayer
raw_next, raw_pairs = g.next, g.pairs
src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
ctl = str(MOD / "control.lua")
peer_a = g.F_load_peer(ctl)
h0 = F.handlers
F.handlers = peer_a.handlers
peer_a.on_load()
F.multiplayer = True

for o in ("grp on", "grp_read on", "hrun_compress on", "split_learn on", "split_quiet on",
          "cert_reads on", "cert_v2 on", "cert_confirm 6", "scan_delta on", "tick_dc on", "geom_cache on"):
    e2_opt(o)

h_mp = {"t": "hello", "v": 1, "sid": "e2-mp", "w": 0, "z": 1, "bl": 1, "bs": 1,
        "lg": 1, "gr": 1, "gh": 1, "sxp": 1, "cr": 1, "sq": 1}
send(h_mp)
tick(2)
F.take_sent()
h_mp = {**h_mp, "w": 1}
send(h_mp)
send({"t": "focus", "x": fixed(E2_X), "y": fixed(E2_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
mp_bus = [spawn("transport-belt", E2_X + k, E2_Y, force="player", direction=4) for k in range(5)]
for a, b in zip(mp_bus, mp_bus[1:]):
    F.link_belts(a, b)
for k, ent in enumerate(mp_bus):
    for j in range(4):
        F.put_on_belt(ent, 1, "iron-plate", 0.125 + 0.25 * j, 62100 + k * 4 + j, None, None, 2)
mp_sp = spawn("splitter", E2_X, E2_Y + 6, force="player", direction=4, lines=8)
for ent in mp_bus + [mp_sp]:
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
tick(12)
F.take_sent()

peer_b = g.F_load_peer(ctl)
peer_a.storage = g.storage
peer_b.storage = g.F_deep_copy(g.storage)
peer_b.on_load()

mp_div = None
for step in range(180):
    if step % 60 == 0:
        g.F_two_packet(peer_a, peer_b, json.dumps({**h_mp, "w": 1}), CLIENT_PORT)
    if step == 40:
        g.F_two_packet(peer_a, peer_b, json.dumps({"t": "focus", "x": fixed(E2_X + 16), "y": fixed(E2_Y - 16), "r": 64}), CLIENT_PORT)
    if step == 80:
        g.F_two_packet(peer_a, peer_b, json.dumps({"t": "bre", "l": [int(mp_bus[0].unit_number) * 8 + 1]}), CLIENT_PORT)
    if step == 120:
        gid_mp = int(lua.eval("function(st) return st.f3d.bs.grp and next(st.f3d.bs.grp.mem) or 0 end")(peer_a.storage))
        if gid_mp > 0:
            g.F_two_packet(peer_a, peer_b, json.dumps({"t": "gre", "l": [gid_mp]}), CLIENT_PORT)
    g.F_two_tick(peer_a, peer_b)
    if step % 10 == 9:
        fa, fb = g.F_flatten(peer_a.storage), g.F_flatten(peer_b.storage)
        if fa != fb:
            la, lb = set(fa.split("\n")), set(fb.split("\n"))
            mp_div = f"step {step}: only A {sorted(la - lb)[:4]} only B {sorted(lb - la)[:4]}"
            break
F.take_sent()
check(mp_div is None and g.F_flatten(peer_a.storage) == g.F_flatten(peer_b.storage),
      f"Two-peer E2 F_flatten(storage) determinism holds across scan_delta, tick_dc, split_learn, HRUN, cert_v2: {mp_div}")

g.storage = peer_a.storage
F.handlers = h0
g.next, g.pairs = raw_next, raw_pairs
F.on_load()
g.package.loaded["scripts.belt_sim"].reset()
for name in ("scan_delta", "tick_dc", "geom_cache", "warm_from_bs", "bre_single_lane", "det_tail_opt",
             "split_learn", "split_quiet", "split_verify", "split_verify_max",
             "hrun_compress", "cert_reads", "cert_v2", "cert_confirm",
             "grp", "grp_sum", "grp_read", "mach_anchor"):
    e2_opt(name + " default")
tick(2)
F.multiplayer = mp_was
F.take_sent()
