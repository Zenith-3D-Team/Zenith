# Bridge test slice 71_bridge_034_belts_splitters.py
# Verifies the 0.3.3 bridge-sim optimization flags (`_034` identifiers), asymmetric splitter isolation, edge regimes,
# C1 counters, viewer zero-cost, and two-peer deterministic parity across JSON and `--binary`:
#   1. Default-off parity & `opt_034_master` rollback for all 0.3.3 bridge optimization `/f3d-bs` (`cert_sched_034`,
#      `split_evid_034`, `lane_wake_034`, ...) and `/f3d-perf` (`prof_034`, `obs_cache_034`, ...).
#   2. Asymmetric red-circuit stationary side beside flowing side, then swapped:
#      - Zero drift on stationary lane, zero frozen motion on flowing lane;
#      - Side-isolated `cert.on_bre` / `wake_belt` / `pflow.on_bre` preserves orthogonal `b.wake_side`;
#      - `sxp_side` blocked-output reuse (`sxp_blocked_skip`, `sxp_fresh_hit`, `sxp_meta_snap`)
#        and `rec[14]` (`_spf_hold`) preservation under `split_evid_034`;
#      - `pflow` `next_v` deferred past `cert_ceil` (48t) under `cert_sched_034`.
#   3. Full jam -> downstream unblock wake, short gaps (`< 64/256`) & whole-gap (`64/256`) alias,
#      both inputs active with input/output priorities & splitter filter, mixed-item/mixed-stack
#      per-side fallback (`pflow` vs `splitq`/exact `sl`), underground pairs & T-junction side loads,
#      lost updates (`bre` L2 & L5), and `catch_up_fn` `det_tail_opt` reachability (`lane_wake_034`).
#   4. C1 measurement checks (`prof_034`): `/f3d-profile reset`, `profile.report_lines()` `[t0..t1]`,
#      C1 counters (`dc_api_total`, `sxp_meta_snap`, `wake_coalesced`), and `belt_sim_viewer` zero cost.
#   5. Two-peer `F_flatten(storage)` determinism across peers.

import json
import re

B034_X, B034_Y = 9920.5, 9920.5
B034_HELLO = {
    "t": "hello",
    "v": 1,
    "sid": "b034-test",
    "w": 1,
    "z": 0,
    "b": 1,
    "bl": 1,
    "bs": 1,
    "sxp": 1,
    "cr": 1,
    "sq": 1,
    "ef": 1,
}
B034_BS_EXP_KEYS = (
    "cert_sched_034",
    "split_evid_034",
    "lane_wake_034",
    "scan_retain_034",
    "anchor_034",
    "anchor_chest_034",
    "craft_events_034",
    "craft_events_count_only",
    "hand_geom_034",
    "drill_sched_034",
)
B034_PERF_EXP_KEYS = (
    "prof_034",
    "obs_cache_034",
    "lod_opt_034",
    "map_inval_034",
    "circuit_ev_034",
)


def b034_bs_cmd(param):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))
    return [str(x) for x in to_py(g.package.loaded["scripts.belt_sim"].option_command(""))]


def b034_opt(param):
    out = g.package.loaded["scripts.belt_sim"].option_command(param)
    return [str(x) for x in to_py(out)]


def b034_perf(param):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))
    out = g.package.loaded["scripts.perf"].command("")
    return [str(x) for x in to_py(out)]


# The diagnostic modes stay off by default from 0.3.3; every other 0.3.3 bridge optimization defaults on.
B034_DEFAULT_OFF = ("craft_events_count_only", "prof_034")


def b034_reset_all_switches():
    """Puts the switches back to their defaults, then the 0.3.3 optimizations off (the legacy baseline these slices
    compare each optimization against: the belt v1 launch file's state; they default on from 0.3.3)."""
    for sw in ("opt_034_master",) + B034_BS_EXP_KEYS + (
        "pflow",
        "pflow_verify",
        "split_quiet",
        "sx_packed",
        "det_split",
        "sxp_stand_skip",
        "feed_edges",
    ):
        b034_opt(f"{sw} default")
    for psw in ("opt_034_master",) + B034_PERF_EXP_KEYS + ("splitter_fix",):
        b034_perf(f"{psw} default")
    for sw in B034_BS_EXP_KEYS:
        b034_opt(f"{sw} off")
    for psw in B034_PERF_EXP_KEYS:
        b034_perf(f"{psw} off")


def b034_step(n=1, hello=B034_HELLO, port=CLIENT_PORT):
    msgs = []
    for _ in range(n):
        if hello is not None and (int(g.game.tick) + 1) % 100 == 0:
            send(hello, port=port)
        tick(1)
        for item in F.take_sent().values():
            p, data = int(item[1]), sent_data(item)
            if p != port:
                continue
            for m in protocol.split_datagram(data):
                for prob in protocol.problems(m):
                    check(False, f"71_bridge_034 protocol problem: {prob}")
                msgs.append(m)
    return msgs


def b034_cmd(text, cid, wait_ticks=6, port=CLIENT_PORT):
    send({"t": "cmd", "id": cid, "text": text}, port=port)
    msgs = b034_step(wait_ticks, hello=None, port=port)
    replies = [m for m in msgs if m.get("t") == "cmdr" and int(m.get("id", -1)) == cid]
    check(bool(replies), f"71_bridge_034 command '{text}' produced cmdr reply")
    return replies[0], msgs


def b034_extract_bs(msgs):
    out = []
    for m in of_type(msgs, "bs"):
        rec = {}
        for k in ("lm", "sl", "ew", "sh", "pc", "pu", "dl", "of", "sx", "pf", "qu"):
            v = m.get(k)
            if v:
                rec[k] = to_py(v)
        if rec:
            out.append(rec)
    return out


def b034_norm_bs(pkts, tick0):
    out = []
    for p in pkts:
        np = {}
        for k, arr in p.items():
            a = list(arr)
            if k == "sl":
                i = 0
                while i + 2 < len(a):
                    a[i + 1] -= tick0
                    cnt = a[i + 2]
                    i += 3 + 4 * cnt
            elif k in ("pc", "pf"):
                for i in range(0, len(a), 5):
                    a[i + 1] -= tick0
            elif k == "sh":
                for i in range(0, len(a), 2):
                    a[i + 1] -= tick0
            elif k == "sx":
                for i in range(0, len(a), 7):
                    a[i + 2] -= tick0
                    if a[i + 3] == -1:
                        a[i + 4] -= tick0
            np[k] = a
        out.append(np)
    return out


def b034_sl_map(msgs):
    """Map lane_key -> [(uid, pos, item_id, count), ...] from latest `sl` packet per lane."""
    out = {}
    for m in of_type(msgs, "bs"):
        sl = to_py(m.get("sl") or [])
        i = 0
        while i + 2 < len(sl):
            key = int(sl[i])
            cnt = int(sl[i + 2])
            items = []
            for j in range(cnt):
                base = i + 3 + 4 * j
                items.append((int(sl[base]), int(sl[base + 1]), int(sl[base + 2]), int(sl[base + 3])))
            out[key] = items
            i += 3 + 4 * cnt
    return out


def b034_lm_map(msgs):
    out = {}
    for m in of_type(msgs, "bs"):
        lm = to_py(m.get("lm") or [])
        for i in range(0, len(lm), 12):
            out[int(lm[i])] = lm[i + 1 : i + 12]
    return out


def b034_counts(*keys):
    bs = g.package.loaded["scripts.belt_sim"]
    return {k: int(bs.counts[k] or 0) for k in keys}


def b034_init_client(hello=None, detail_interval=6, detail_radius=64, focus_x=B034_X, focus_y=B034_Y):
    h = dict(B034_HELLO)
    if hello:
        h.update(hello)
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": detail_interval})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": detail_radius})
    send(h)
    send({"t": "focus", "x": fixed(focus_x), "y": fixed(focus_y), "r": detail_radius})
    send({"t": "bfar", "r": 0, "n": detail_radius, "m": 0})
    tick(2)
    F.take_sent()
    return h


def b034_clear_ent(ent, lines):
    for li in lines:
        line = ent.get_transport_line(li)
        for it in list(line.get_detailed_contents().values()):
            F.move_on_belt(ent, li, int(it.unique_id), None)


def b034_populate_packed(ent, lines, item="iron-plate", p0=0.0, uid_base=71000, stack=1):
    uid = uid_base
    for li in lines:
        ln = int(ent.get_transport_line(li).line_length * 256 + 0.5)
        pos = p0
        while pos * 256 < ln:
            uid += 1
            F.put_on_belt(ent, li, item, pos, uid, None, None, stack if stack != 1 else None)
            pos += 0.25
    return uid


def b034_advance_packed(ent, lines, step_units, item="iron-plate", uid_ref=None, stack=1):
    """Advance packed items on `lines` by `step_units` (1/256 tile) matching Factorio belt flow."""
    if uid_ref is None:
        uid_ref = [72000]
    for li in lines:
        line = ent.get_transport_line(li)
        ln = int(line.line_length * 256 + 0.5)
        dc = line.get_detailed_contents()
        old = sorted(
            ((int(it.position * 256 + 0.5), int(it.unique_id)) for it in dc.values()),
            key=lambda x: x[0],
        )
        if not old:
            continue
        p1_new = (old[0][0] - step_units) % 64
        kept = []
        for pos, uid in old:
            np = pos - step_units
            if np >= 0:
                kept.append((uid, np))
            else:
                F.move_on_belt(ent, li, uid, None)
        for uid, np in kept:
            F.move_on_belt(ent, li, uid, np / 256.0)
        last_p = kept[-1][1] if kept else (p1_new - 64)
        nxt = last_p + 64
        while nxt < ln:
            uid_ref[0] += 1
            F.put_on_belt(ent, li, item, nxt / 256.0, uid_ref[0], None, None, stack if stack != 1 else None)
            nxt += 64


def b034_lane_truth(ent, lines):
    out = {}
    for li in lines:
        dc = ent.get_transport_line(li).get_detailed_contents()
        rows = sorted(
            (
                int(it.position * 256 + 0.5),
                int(it.unique_id),
                str(it.stack.name),
                int(it.stack.count),
            )
            for it in dc.values()
        )
        out[li] = rows
    return out


def b034_bs_lane_state(unit, lines):
    res = lua.eval("""function(u, idxs)
      local b = storage.f3d and storage.f3d.bs
      local reg = package.loaded["scripts.registry"]
      local out = {}
      for _, li in ipairs(idxs) do
        local lr = b and b.lanes and b.lanes[u * 8 + li]
        if lr then
          local kname = (type(lr[17]) == "number" and lr[17] > 0) and reg.item_name(lr[17]) or nil
          local pfs = b and b.pflow and b.pflow[u * 2 + (li - 1) % 2]
          local pf_skip = pfs ~= nil and pfs.st == 2 and pfs.skip_t == lr[6]
          local id_skip = lr[12] ~= nil and (lr[6] or 0) > (lr[12] or 0)
          out[li] = {
            n = lr[1] or 0,
            p1 = lr[2] or -1,
            pn = lr[3] or -1,
            tot = lr[4] or 0,
            fu = lr[10] or 0,
            bu = lr[11] or 0,
            id_t = lr[12] or 0,
            hold = lr[14] == true,
            pf_skip = pf_skip,
            id_skip = id_skip,
            spf_hold = lr._spf_hold or -1,
            kind = kname,
            stack = lr[18] or 0,
          }
        end
      end
      return out
    end""")(unit, lua.table_from(list(lines)))
    return {int(k): to_py(v) for k, v in res.items()}


def b034_assert_lanes_match_truth(ent, lines, label, check_fu=True):
    u = int(ent.unit_number)
    truth = b034_lane_truth(ent, lines)
    bs_st = b034_bs_lane_state(u, lines)
    for li in lines:
        rows = truth[li]
        st = bs_st.get(li)
        check(st is not None, f"{label}: missing b.lanes entry for unit {u} line {li}")
        if st is None:
            continue
        exp_n = len(rows)
        exp_tot = sum(r[3] for r in rows)
        exp_p1 = rows[0][0] if rows else -1
        exp_pn = rows[-1][0] if rows else -1
        check(int(st["n"]) == exp_n and int(st["tot"]) == exp_tot,
              f"{label} line {li}: count/tot mismatch bs=({st['n']},{st['tot']}) vs game=({exp_n},{exp_tot})")
        check(int(st["p1"]) == exp_p1 and int(st["pn"]) == exp_pn,
              f"{label} line {li}: positions mismatch bs=({st['p1']},{st['pn']}) vs game=({exp_p1},{exp_pn})")
        if rows:
            exp_fu = rows[0][1]
            if check_fu and int(st.get("fu", 0)) > 0 and not (st.get("pf_skip") or st.get("id_skip")):
                check(int(st["fu"]) == exp_fu,
                      f"{label} line {li}: front uid mismatch bs={st['fu']} vs game={exp_fu}")
            if len({r[2] for r in rows}) == 1 and st.get("kind") is not None:
                check(st["kind"] == rows[0][2],
                      f"{label} line {li}: kind mismatch bs={st['kind']} vs game={rows[0][2]}")


def b034_spawn_linked_splitter(x, y, direction=4):
    """Spawn 2-in/2-out splitter with linked upstream feeder & downstream exit belts."""
    sp = spawn("splitter", x, y, force="player", direction=direction, lines=8)
    in_l = spawn("transport-belt", x - 1, y - 0.5, force="player", direction=direction)
    in_r = spawn("transport-belt", x - 1, y + 0.5, force="player", direction=direction)
    out_l = spawn("transport-belt", x + 1, y - 0.5, force="player", direction=direction)
    out_r = spawn("transport-belt", x + 1, y + 0.5, force="player", direction=direction)
    F.link_belts(in_l, sp)
    F.link_belts(in_r, sp)
    F.link_belts(sp, out_l)
    F.link_belts(sp, out_r)
    for ent in (in_l, in_r, sp, out_l, out_r):
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
    return in_l, in_r, sp, out_l, out_r


def b034_align_tick_mod(mod=24):
    while int(g.game.tick) % mod != 0:
        tick(1)
    F.take_sent()


# =============================================================================================
# 1. Default-off parity & `opt_034_master` rollback (`/f3d-bs` & `/f3d-perf`)
# =============================================================================================
fresh_world()

opts_mod = g.package.loaded["scripts.belt_sim_options"]
perf_mod = g.package.loaded["scripts.perf"]
prof_mod = g.package.loaded["scripts.profile"]
obs_mod = g.package.loaded["scripts.obs_cache"]

bs_order = list(opts_mod.OPTION_ORDER.values())
perf_order = list(perf_mod.ORDER.values())

check(bool(opts_mod.OPTIONS["opt_034_master"]) is True and "opt_034_master" in bs_order,
      "f3d-bs opt_034_master defaults to true and appears in OPTION_ORDER")
for k in B034_BS_EXP_KEYS:
    want_on = k not in B034_DEFAULT_OFF
    check(bool(opts_mod.OPTIONS[k]) is want_on, f"f3d-bs {k} defaults to {want_on} (0.3.3: on, diagnostics off)")
    check(k in bs_order, f"f3d-bs {k} listed in OPTION_ORDER")
    check(bool(opts_mod.exp(k)) is want_on, f"belt_sim_options.exp('{k}') defaults {want_on}")

check(bool(perf_mod.OPTIONS["opt_034_master"]) is True and "opt_034_master" in perf_order,
      "f3d-perf opt_034_master defaults to true and appears in ORDER")
perf_mod.sync()  # F is filled at the bridge's first tick; the defaults read here before any
for k in B034_PERF_EXP_KEYS:
    want_on = k not in B034_DEFAULT_OFF
    check(bool(perf_mod.OPTIONS[k]) is want_on, f"f3d-perf {k} defaults to {want_on} (0.3.3: on, prof_034 off)")
    check(k in perf_order, f"f3d-perf {k} listed in ORDER")
    check(bool(perf_mod.exp(k)) is want_on, f"perf.exp('{k}') defaults {want_on}")
# The legacy baseline the rest of this slice compares against: the 0.3.3 optimizations off (belt v1 launch file).
for k in B034_BS_EXP_KEYS:
    b034_bs_cmd(f"{k} off")
    check(bool(opts_mod.exp(k)) is False, f"f3d-bs {k} off: exp('{k}') false")
for k in B034_PERF_EXP_KEYS:
    b034_perf(f"{k} off")
    check(bool(perf_mod.exp(k)) is False, f"f3d-perf {k} off: exp('{k}') false")

# Enable core 0.3.3 bridge optimization flags, then flip opt_034_master off on both `/f3d-bs` and `/f3d-perf`.
for k in ("cert_sched_034", "split_evid_034", "lane_wake_034"):
    b034_bs_cmd(f"{k} on")
    check(bool(opts_mod.exp(k)) is True, f"f3d-bs {k} on enables exp('{k}')")
for k in ("prof_034", "obs_cache_034"):
    b034_perf(f"{k} on")
    check(bool(perf_mod.exp(k)) is True, f"f3d-perf {k} on enables exp('{k}')")

b034_init_client()
if not bool(prof_mod.active):
    prof_mod.toggle()
rb_in_l, rb_in_r, rb_sp, rb_out_l, rb_out_r = b034_spawn_linked_splitter(B034_X, B034_Y)
rb_u = int(rb_sp.unit_number)
rb_uid = [71100]
for b_ent in (rb_in_l, rb_in_r, rb_out_l, rb_out_r):
    rb_uid[0] = b034_populate_packed(b_ent, (1, 2), "iron-plate", 0.0, rb_uid[0])
rb_uid[0] = b034_populate_packed(rb_sp, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, rb_uid[0])
b034_step(18)
obs_mod.invalidate_entity(rb_sp, 1)

sched_before_off = bool(lua.eval("function() return storage.f3d.bs and storage.f3d.bs.cert and storage.f3d.bs.cert.sched ~= nil end")())
mut_gen_on = int(obs_mod.mutation_gen(1, rb_u))
prof_lines_on = [str(line) for line in to_py(prof_mod.report_lines())]
check(sched_before_off, "cert_sched_034 on creates b.cert.sched")
check(mut_gen_on > 0 and bool(prof_mod.prof034_on()) is True,
      f"obs_cache_034 & prof_034 active before master rollback (mut_gen={mut_gen_on})")
check(any("[" in l and ".." in l for l in prof_lines_on),
      f"prof_034 emits [t0..t1] window stamp in report_lines: {prof_lines_on[:2]}")

b034_step(1)
send({"t": "bre", "l": [rb_u * 8 + 1], "lv": [5]})
wake_side_on = lua.eval("function(u) local b = storage.f3d.bs return b and b.wake_side and b.wake_side[u] end")(rb_u)
check(int(wake_side_on) == 1, f"cert_sched_034 on keeps side-isolated b.wake_side=1 on lane 1 bre, got {wake_side_on}")

# Roll back immediately via opt_034_master off!
b034_bs_cmd("opt_034_master off")
b034_perf("opt_034_master off")
for k in ("cert_sched_034", "split_evid_034", "lane_wake_034"):
    check(bool(opts_mod.exp(k)) is False, f"opt_034_master off immediately forces {k} inactive")
for k in ("prof_034", "obs_cache_034"):
    check(bool(perf_mod.exp(k)) is False, f"opt_034_master off immediately forces perf {k} inactive")
check(bool(prof_mod.prof034_on()) is False, "opt_034_master off immediately disables profile.prof034_on()")
prof_lines_off = [str(line) for line in to_py(prof_mod.report_lines())]
check(not any("profile counts [" in l or "profiling [" in l for l in prof_lines_off),
      f"opt_034_master off strips the bridge optimizations' window stamps from report_lines: {prof_lines_off}")

b034_step(2)
sched_after_off = bool(lua.eval("function() return storage.f3d.bs and storage.f3d.bs.cert and storage.f3d.bs.cert.sched ~= nil end")())
mut_gen_off = int(obs_mod.mutation_gen(1, rb_u))
check(not sched_after_off and mut_gen_off == 0,
      f"opt_034_master off clears cert.sched and zeroes obs_cache mutation_gen ({mut_gen_off})")
send({"t": "bre", "l": [rb_u * 8 + 1], "lv": [5]})
wake_side_after_off = lua.eval("function(u) local b = storage.f3d.bs return b and b.wake_side and b.wake_side[u] end")(rb_u)
check(wake_side_after_off is None,
      f"opt_034_master off restores baseline full-unit bre wake (b.wake_side=nil, got {wake_side_after_off})")

# Clean packet parity check: all-034-off baseline (the v1 launch file's keys) vs all-034-on + opt_034_master-off.
def b034_run_master_parity(enable_with_master_off):
    fresh_world()
    b034_reset_all_switches()
    if enable_with_master_off:
        for k in ("cert_sched_034", "split_evid_034", "lane_wake_034"):
            b034_opt(f"{k} on")
        for k in ("prof_034", "obs_cache_034"):
            b034_perf(f"{k} on")
        b034_opt("opt_034_master off")
        b034_perf("opt_034_master off")
    in_l, in_r, sp, out_l, out_r = b034_spawn_linked_splitter(B034_X, B034_Y)
    uid_ref = [71200]
    for e in (in_l, in_r, out_l, out_r):
        uid_ref[0] = b034_populate_packed(e, (1, 2), "iron-plate", 0.0, uid_ref[0])
    uid_ref[0] = b034_populate_packed(sp, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, uid_ref[0])
    b034_align_tick_mod(24)
    b034_init_client()
    t0 = int(g.game.tick)
    pkts = []
    for _ in range(10):
        pkts.extend(b034_extract_bs(b034_step(6)))
        b034_advance_packed(sp, (2, 4, 6, 8), 48, "iron-plate", uid_ref)
        for e in (in_l, in_r, out_l, out_r):
            b034_advance_packed(e, (2,), 48, "iron-plate", uid_ref)
    return b034_norm_bs(pkts, t0)


parity_default_off = b034_run_master_parity(False)
parity_master_off = b034_run_master_parity(True)
check(parity_default_off == parity_master_off and len(parity_default_off) > 0,
      f"all-034-off vs opt_034_master=off emits bit-for-bit identical bs payloads ({len(parity_default_off)} vs {len(parity_master_off)})")


# =============================================================================================
# 2. Asymmetric red-circuit stationary side 0 beside flowing side 1, then swap
# =============================================================================================
fresh_world()
b034_reset_all_switches()
b034_opt("det_split on")
b034_opt("split_quiet off")
b034_opt("sx_packed on")
b034_opt("cert_reads on")
b034_opt("cert_v2 on")
b034_opt("cert_sched_034 on")
b034_opt("split_evid_034 on")
b034_opt("lane_wake_034 on")
b034_perf("splitter_fix on")

# 2a. First exercise sxp_side evidence reuse (`sxp_meta_snap`, `sxp_blocked_skip`, `sxp_fresh_hit`)
# with `pflow="shadow"` so step_watch + sxp_side execute continuously without pflow short-circuiting.
b034_opt("pflow shadow")
in_l2, in_r2, sp2, out_l2, out_r2 = b034_spawn_linked_splitter(B034_X + 12, B034_Y)
sp2_u = int(sp2.unit_number)
uid2 = [71300]
# Side 0 (`1,3,5,7` on splitter; lane 1 on belts): stationary packed `"advanced-circuit"` (red circuits).
for e in (in_l2, in_r2, out_l2, out_r2):
    uid2[0] = b034_populate_packed(e, (1,), "advanced-circuit", 0.0, uid2[0])
    uid2[0] = b034_populate_packed(e, (2,), "iron-plate", 0.0625, uid2[0])
uid2[0] = b034_populate_packed(sp2, (1, 3, 5, 7), "advanced-circuit", 0.0, uid2[0])
uid2[0] = b034_populate_packed(sp2, (2, 4, 6, 8), "iron-plate", 0.0625, uid2[0])

b034_init_client()
c_evid0 = b034_counts("sxp_meta_snap", "sxp_fresh_hit", "sxp_blocked_skip", "sxp_reads")
for step_i in range(12):
    b034_step(6)
    b034_assert_lanes_match_truth(sp2, range(1, 9), f"2a_pre step={step_i}")
    # Only side 1 moves; side 0 red circuits stay completely stationary.
    b034_advance_packed(sp2, (2, 4, 6, 8), 48, "iron-plate", uid2)
    for e in (in_l2, in_r2, out_l2, out_r2):
        b034_advance_packed(e, (2,), 48, "iron-plate", uid2)
c_evid1 = b034_counts("sxp_meta_snap", "sxp_fresh_hit", "sxp_blocked_skip", "sxp_reads")
d_evid = {k: c_evid1[k] - c_evid0[k] for k in c_evid0}
check(d_evid["sxp_meta_snap"] > 0 and d_evid["sxp_fresh_hit"] > 0 and d_evid["sxp_blocked_skip"] > 0,
      f"split_evid_034 triggers sxp_meta_snap, sxp_fresh_hit, and blocked reuse sxp_blocked_skip: {d_evid}")

# Whole-gap `64/256` flow test on side 1 verifying `rec[14]` (`_spf_hold`) preservation & `is_step_id_skip` -> `sxp_fresh_hit`:
# At detail_interval=4 ticks on transport-belt (`speed=16`), 4 ticks moves exactly 64/256 (outputs keep same `n,p1,pn`).
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 4})
b034_align_tick_mod(4)
b034_clear_ent(sp2, (2, 4, 6, 8))
b034_clear_ent(in_l2, (2,))
b034_clear_ent(in_r2, (2,))
b034_clear_ent(out_l2, (2,))
b034_clear_ent(out_r2, (2,))
b034_step(4)
uid2[0] = b034_populate_packed(sp2, (2, 4, 6, 8), "iron-plate", 0.0, uid2[0])
for e in (in_l2, in_r2, out_l2, out_r2):
    uid2[0] = b034_populate_packed(e, (2,), "iron-plate", 0.0, uid2[0])
b034_step(4)  # One 4-tick update: read_lane sets rec[7]=0, rec[12]=nil, rec[14]=true on inputs & outputs
hold_seen_034 = False
id_skip_before = b034_counts("split_id_skip", "split_pack_flow", "sxp_fresh_hit")
for _ in range(12):
    b034_advance_packed(sp2, (2, 4, 6, 8), 64, "iron-plate", uid2)
    for e in (in_l2, in_r2, out_l2, out_r2):
        b034_advance_packed(e, (2,), 64, "iron-plate", uid2)
    b034_step(4)
    st_hold = b034_bs_lane_state(sp2_u, (2, 4))
    if any(st_hold[li]["hold"] and int(st_hold[li]["spf_hold"]) > 0 for li in (2, 4)):
        hold_seen_034 = True
id_skip_after = b034_counts("split_id_skip", "split_pack_flow", "sxp_fresh_hit")
check(hold_seen_034 and id_skip_after["split_pack_flow"] > id_skip_before["split_pack_flow"],
      f"split_evid_034 preserves rec[14] hold & sets _spf_hold across packed whole-gap flow: {id_skip_after}")
# Wave 7 fix: once (now - rec[5]) * lines.v >= GAP (64), whole-gap aliasing is possible, so spf_hold_valid releases
# rec[14]/_spf_hold instead of latching split_id_skip for SPLIT_PC_TICKS (24t) across active bus splitter transitions.
# sxp_fresh_hit still reuses fresh reads from split_pack_flow on the unaliased step (t0 + 4: 4 * 8 = 32 < 64).
check(id_skip_after["split_id_skip"] == id_skip_before["split_id_skip"]
      and id_skip_after["sxp_fresh_hit"] > id_skip_before["sxp_fresh_hit"],
      f"split_evid_034 releases _spf_hold past dt*v>=GAP (no aliased split_id_skip) while reusing sxp_fresh_hit: {id_skip_after}")

# 2b. Switch `pflow="on"`, reset world cleanly on asymmetric setup -> verify:
#     - Side 0 (`ST_JAM`, red circuits) zero drift, Side 1 (`ST_FLOW`, iron plates) zero frozen motion;
#     - Side-isolated `cert.on_bre` / `wake_belt` / `pflow.on_bre` preserves orthogonal side;
#     - Swap sides -> side 0 catches up & flows (`ST_FLOW`), side 1 settles (`ST_JAM`);
#     - `pflow` `next_v` deferred past 48t (`cert_ceil`) under `cert_sched_034`.
fresh_world()
b034_reset_all_switches()
b034_opt("det_split on")
b034_opt("pflow on")
b034_opt("split_quiet off")
b034_opt("sx_packed on")
b034_opt("cert_reads on")
b034_opt("cert_v2 on")
b034_opt("cert_sched_034 on")
b034_opt("split_evid_034 on")
b034_opt("lane_wake_034 on")
b034_perf("splitter_fix on")

in_la, in_ra, spa, out_la, out_ra = b034_spawn_linked_splitter(B034_X + 24, B034_Y)
spa_u = int(spa.unit_number)
uida = [71500]
for e in (in_la, in_ra, out_la, out_ra):
    uida[0] = b034_populate_packed(e, (1,), "advanced-circuit", 0.0, uida[0])
    uida[0] = b034_populate_packed(e, (2,), "iron-plate", 0.0625, uida[0])
uida[0] = b034_populate_packed(spa, (1, 3, 5, 7), "advanced-circuit", 0.0, uida[0])
uida[0] = b034_populate_packed(spa, (2, 4, 6, 8), "iron-plate", 0.0625, uida[0])

b034_init_client()
stat_snap0 = b034_lane_truth(spa, (1, 3, 5, 7))
flow_prev_uids = set(r[1] for r in b034_lane_truth(spa, (6,))[6])

for step_i in range(19):
    msgs_a = b034_step(6)
    b034_assert_lanes_match_truth(spa, range(1, 9), f"2b_asym_A step={step_i}")
    # Zero drift on stationary red-circuit lanes once synced
    check(b034_lane_truth(spa, (1, 3, 5, 7)) == stat_snap0, "game stationary side 0 untouched")
    if step_i >= 4:
        sl_a = b034_sl_map(msgs_a)
        for li in (1, 3, 5, 7):
            check((spa_u * 8 + li) not in sl_a,
                  f"2b_asym_A step={step_i}: stationary side 0 lane {li} emitted unexpected sl resend")
    b034_advance_packed(spa, (2, 4, 6, 8), 48, "iron-plate", uida)
    for e in (in_la, in_ra, out_la, out_ra):
        b034_advance_packed(e, (2,), 48, "iron-plate", uida)

pf_states_a = to_py(lua.eval("""function(u)
  local b = storage.f3d.bs
  local s0 = b.pflow and b.pflow[u * 2 + 0]
  local s1 = b.pflow and b.pflow[u * 2 + 1]
  return { s0 and s0.st or -1, s1 and s1.st or -1 }
end""")(spa_u))
flow_cur_uids = set(r[1] for r in b034_lane_truth(spa, (6,))[6])
check(pf_states_a == [1, 2],
      f"asymmetric splitter learns side 0 ST_JAM (1) and side 1 ST_FLOW (2): got {pf_states_a}")
check(flow_cur_uids != flow_prev_uids,
      "flowing side 1 advanced continuously without freezing")

# Verify side-isolated `cert.on_bre`, `wake_belt` / `mark_wake_side`, and `pflow.on_bre`:
# Waking side 1 (`lane 2`) must leave `b.wake_side == 2` and side 0 `ST_JAM` intact!
send({"t": "bre", "l": [spa_u * 8 + 2], "lv": [5]})
iso_bre = to_py(lua.eval("""function(u)
  local b = storage.f3d.bs
  local s0 = b.pflow and b.pflow[u * 2 + 0]
  local s1 = b.pflow and b.pflow[u * 2 + 1]
  return { b.wake_side and b.wake_side[u] or 0, s0 and s0.st or -1, s1 and s1.st or -1 }
end""")(spa_u))
check(iso_bre[0] == 2 and iso_bre[1] == 1 and iso_bre[2] != 2,
      f"side 1 bre sets wake_side=2 and invalidates side 1 only without wiping side 0 ST_JAM: {iso_bre}")

# Test `mark_wake_side` isolation & `anchor.wake_belt` bit accumulation (`0 -> 1`, then `1 -> 3`) without wiping orthogonal side.
wake_ok = bool(lua.eval("""function(u)
  local bsr = package.loaded["scripts.belt_sim_read"]
  local pf = package.loaded["scripts.belt_sim_pflow"]
  local b = storage.f3d.bs
  b.wake[u] = nil
  if b.wake_side then b.wake_side[u] = nil end
  -- Restore side 1 ST_FLOW marker check using orthogonal side 0 wake via mark_wake_side + pflow.on_bre
  bsr.mark_wake_side(b, u, 0, "test")
  local w_only0 = b.wake_side and b.wake_side[u]
  local s0_was = b.pflow[u * 2 + 0] and b.pflow[u * 2 + 0].st
  pf.on_bre(b, u, 1)
  local s0_after = b.pflow[u * 2 + 0] and b.pflow[u * 2 + 0].st
  bsr.mark_wake_side(b, u, 1, "test")
  local w_both = b.wake_side and b.wake_side[u]
  return w_only0 == 1 and w_both == 3 and s0_was == s0_after
end""")(spa_u))
check(wake_ok, "mark_wake_side isolates single side (bit 1 -> bit 3) and pflow.on_bre preserves orthogonal side")
b034_step(6)

# Swap sides: side 0 (`advanced-circuit`) now flows, side 1 (`iron-plate`) now stops & jams!
for step_i in range(19):
    b034_advance_packed(spa, (1, 3, 5, 7), 48, "advanced-circuit", uida)
    for e in (in_la, in_ra, out_la, out_ra):
        b034_advance_packed(e, (1,), 48, "advanced-circuit", uida)
    msgs_sw = b034_step(6)
    b034_assert_lanes_match_truth(spa, range(1, 9), f"2b_asym_swap step={step_i}")

pf_states_sw = to_py(lua.eval("""function(u)
  local b = storage.f3d.bs
  local s0 = b.pflow and b.pflow[u * 2 + 0]
  local s1 = b.pflow and b.pflow[u * 2 + 1]
  return { s0 and s0.st or -1, s1 and s1.st or -1 }
end""")(spa_u))
check(pf_states_sw == [2, 1],
      f"swapped asymmetric splitter flips cleanly to side 0 ST_FLOW (2) and side 1 ST_JAM (1): got {pf_states_sw}")

# Verify `pflow` `next_v` respected past 48t (`cert_ceil`) under `cert_sched_034`:
# Populate an isolated jammed splitter whose `pflow` reaches `CONF_IV[3]=120` (`next_v - now > 48`),
# confirm `cert.sub[-u]` stays deferred past `check_t + 48` without premature `cert_ceil` dispatch!
sp_def = spawn("splitter", B034_X + 40, B034_Y, force="player", direction=4, lines=8)
sp_def_u = int(sp_def.unit_number)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_def}))
b034_populate_packed(sp_def, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, 71800)
b034_step(12)
c_ceil0 = b034_counts("cert_ceil")
saw_deferred_past_48 = False
saw_eventual_wake = False
for _ in range(260):
    b034_step(1)
    def_info = to_py(lua.eval("""function(u)
      local b = storage.f3d.bs
      local c = b and b.cert
      local sc = c and c.sched
      local s = c and c.sub and c.sub[-u]
      local pf0 = b and b.pflow and b.pflow[u * 2]
      local pf1 = b and b.pflow and b.pflow[u * 2 + 1]
      local now = game.tick
      return {
        age = s and (now - (s.check_t or now)) or -1,
        deferred = (sc and sc.pf_def_pos and sc.pf_def_pos[-u] ~= nil) or false,
        nv0 = pf0 and ((pf0.next_v or 0) - now) or -1,
        nv1 = pf1 and ((pf1.next_v or 0) - now) or -1,
      }
    end""")(sp_def_u))
    if def_info["deferred"] and int(def_info["age"]) > 48:
        saw_deferred_past_48 = True
    elif saw_deferred_past_48 and int(def_info["age"]) <= 6:
        saw_eventual_wake = True
        break
check(saw_deferred_past_48,
      "cert_sched_034 defers pflow splitter past cert_ceil=48t while pflow next_v > check_t + 48")
check(saw_eventual_wake,
      "deferred splitter still re-verifies once pflow next_v / PFLOW_CERT_CEIL horizon matures")


# =============================================================================================
# 3. Full jam/release, short gaps, whole-gap alias, priorities/filters, mixed stacks,
#    undergrounds & T-junctions, lost updates (`bre` L2/L5), and `det_tail_opt` reachability
# =============================================================================================
fresh_world()
b034_reset_all_switches()
b034_opt("det_split on")
b034_opt("pflow on")
b034_opt("split_quiet on")
b034_opt("sx_packed on")
b034_opt("cert_reads on")
b034_opt("cert_v2 on")
b034_opt("cert_sched_034 on")
b034_opt("split_evid_034 on")
b034_opt("lane_wake_034 on")
b034_perf("splitter_fix on")

# 3a. Full jam -> sudden downstream unblock via inserter wake propagation -> immediate wake
jin_l, jin_r, jsp, jout_l, jout_r = b034_spawn_linked_splitter(B034_X, B034_Y + 20)
j_sink = spawn("transport-belt", B034_X + 2, B034_Y + 19.5, force="player", direction=4)
j_ins = spawn("inserter", B034_X + 2, B034_Y + 18.5, force="player")
j_ins.pickup_target = j_sink
F.link_belts(jout_l, j_sink)
for e in (j_sink, j_ins):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
juid = [73000]
for e in (jin_l, jin_r, jout_l, jout_r, j_sink):
    juid[0] = b034_populate_packed(e, (1, 2), "iron-plate", 0.0, juid[0])
juid[0] = b034_populate_packed(jsp, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, juid[0])
b034_init_client()
b034_step(56)

jsp_u = int(jsp.unit_number)
jam_ok = to_py(lua.eval("""function(u)
  local b = storage.f3d.bs
  local s0 = b.pflow and b.pflow[u * 2 + 0]
  local s1 = b.pflow and b.pflow[u * 2 + 1]
  return { s0 and s0.st or -1, s1 and s1.st or -1 }
end""")(jsp_u))
check(jam_ok == [1, 1], f"full-jam splitter reached ST_JAM on both sides: {jam_ok}")

# Unblock side 0 (`j_sink` lane 1 -> `jout_l` lane 1 -> `jsp` outputs `5` & inputs `1,3`) via inserter take + item advance:
front_sink = min(j_sink.get_transport_line(1).get_detailed_contents().values(), key=lambda it: float(it.position))
F.take_from_belt(j_sink, 1, int(front_sink.unique_id))
F.set_hand(j_ins, B034_X + 2, B034_Y + 19.3, "iron-plate")
b034_advance_packed(jout_l, (1,), 32, "iron-plate", juid)
b034_advance_packed(jsp, (1, 3, 5, 7), 32, "iron-plate", juid)
b034_step(8)
b034_assert_lanes_match_truth(jsp, range(1, 9), "3a_sudden_unblock")

# 3b. Short gaps (< 64/256) and whole-gap (64/256) alias flow on clean splitter
gap_sp = spawn("splitter", B034_X + 8, B034_Y + 20, force="player", direction=4, lines=8)
F["raise"]("script_raised_built", lua.table_from({"entity": gap_sp}))
# Short gap (< 64/256 edge-to-edge -> 96/256 center spacing, unpacked!) on side 0:
F.put_on_belt(gap_sp, 1, "copper-plate", 0.0, 73101)
F.put_on_belt(gap_sp, 1, "copper-plate", 96 / 256.0, 73102)
F.put_on_belt(gap_sp, 5, "copper-plate", 0.0, 73103)
b034_step(6)
b034_assert_lanes_match_truth(gap_sp, (1, 5), "3b_short_gap_init")
F.move_on_belt(gap_sp, 1, 73101, None)
F.move_on_belt(gap_sp, 1, 73102, 48 / 256.0)
F.put_on_belt(gap_sp, 1, "copper-plate", 144 / 256.0, 73104)
F.move_on_belt(gap_sp, 5, 73103, None)
F.put_on_belt(gap_sp, 5, "copper-plate", 48 / 256.0, 73101)
b034_step(6)
b034_assert_lanes_match_truth(gap_sp, (1, 5), "3b_short_gap_step")

# Whole-gap (64/256) alias with 4-tick update cadence (`transport-belt` v=16/t -> 64/256 per check):
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 4})
b034_clear_ent(gap_sp, range(1, 9))
b034_populate_packed(gap_sp, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, 73200)
b034_step(8)
wg_uid = [73300]
for wg_i in range(6):
    b034_advance_packed(gap_sp, (1, 2, 3, 4, 5, 6, 7, 8), 64, "iron-plate", wg_uid)
    b034_step(4)
    b034_assert_lanes_match_truth(gap_sp, range(1, 9), f"3b_whole_gap step={wg_i}", check_fu=False)
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})

# 3c. Both inputs active with input/output priorities & splitter filter (`sxp_meta_snap` + `lm` updates)
prio_sp = spawn("splitter", B034_X + 16, B034_Y + 20, force="player", direction=4, lines=8)
F["raise"]("script_raised_built", lua.table_from({"entity": prio_sp}))
prio_u = int(prio_sp.unit_number)
prio_sp.splitter_input_priority = "left"
prio_sp.splitter_output_priority = "left"
prio_sp.splitter_filter = lua.table_from({"name": "iron-plate"})
F["raise"]("on_entity_settings_pasted", lua.table_from({"source": prio_sp, "destination": prio_sp}))
b034_populate_packed(prio_sp, (1, 2, 5, 6), "iron-plate", 0.0, 73400)
b034_populate_packed(prio_sp, (3, 4, 7, 8), "copper-plate", 0.0, 73500)
msgs_pr1 = b034_step(12)
b034_assert_lanes_match_truth(prio_sp, range(1, 9), "3c_prio_filter_init")

# Reconfigure input/output priority + filter while both inputs continue flowing:
prio_sp.splitter_input_priority = "right"
prio_sp.splitter_output_priority = "right"
prio_sp.splitter_filter = lua.table_from({"name": "copper-plate"})
F["raise"]("on_entity_settings_pasted", lua.table_from({"source": prio_sp, "destination": prio_sp}))
b034_clear_ent(prio_sp, (5, 6, 7, 8))
b034_populate_packed(prio_sp, (5, 6), "iron-plate", 0.0, 73600)
b034_populate_packed(prio_sp, (7, 8), "copper-plate", 0.0, 73700)
msgs_pr2 = b034_step(12)
lm_pr = b034_lm_map(msgs_pr2)
b034_assert_lanes_match_truth(prio_sp, range(1, 9), "3c_prio_filter_reconfig")
check(prio_u * 8 + 1 in lm_pr or int(lua.eval("function(u) return storage.f3d.bs.belts[u][20] or 0 end")(prio_u)) > 0,
      "splitter priority/filter change updated metadata snapshot cleanly")

# 3d. Mixed-item & mixed-stack splitter outputs: per-side fallback (`splitq`/exact `sl` on side 0, `pflow` on uniform side 1)
mix_sp = spawn("splitter", B034_X + 24, B034_Y + 20, force="player", direction=4, lines=8)
F["raise"]("script_raised_built", lua.table_from({"entity": mix_sp}))
mix_u = int(mix_sp.unit_number)
# Side 0: mixed item species + mixed stack counts (stack=1 iron + stack=4 copper on outputs 5 & 7)
F.put_on_belt(mix_sp, 1, "iron-plate", 0.0, 73801, None, None, 1)
F.put_on_belt(mix_sp, 1, "copper-plate", 0.25, 73802, None, None, 4)
F.put_on_belt(mix_sp, 3, "copper-plate", 0.0, 73803, None, None, 2)
F.put_on_belt(mix_sp, 5, "iron-plate", 0.0, 73804, None, None, 1)
F.put_on_belt(mix_sp, 5, "copper-plate", 0.25, 73805, None, None, 4)
F.put_on_belt(mix_sp, 7, "iron-plate", 0.0, 73806, None, None, 3)
# Side 1: uniform packed `"iron-plate"` with uniform stack size 2
b034_populate_packed(mix_sp, (2, 4, 6, 8), "iron-plate", 0.0, 73900, stack=2)

msgs_mix = b034_step(18)
arb_mix = to_py(lua.eval("""function(u)
  local pf = package.loaded["scripts.belt_sim_pflow"]
  local sq = package.loaded["scripts.belt_sim_splitq"]
  local b = storage.f3d.bs
  local rec = b.belts[u]
  local lines = rec[1]
  local ls = { input = 4 }
  for i = 1, 8 do ls[i] = lines.get_transport_line(i) end
  local claims0 = pf.side_claims and pf.side_claims(b, u, rec, ls, 0) or false
  local claims1 = pf.side_claims and pf.side_claims(b, u, rec, ls, 1) or false
  return { claims0, claims1, b.pflow and b.pflow[u * 2 + 0] ~= nil or false, b.pflow and b.pflow[u * 2 + 1] ~= nil or false }
end""")(mix_u))
check(arb_mix[0] is False and arb_mix[1] is True,
      f"split_evid_034 side_claims rejects mixed-stack side 0 while claiming uniform-stack side 1: {arb_mix}")
check(arb_mix[2] is False and arb_mix[3] is True,
      f"pflow leaves mixed side 0 unclaimed for splitq/full-read fallback while owning side 1: {arb_mix}")
b034_assert_lanes_match_truth(mix_sp, range(1, 9), "3d_mixed_items_and_stacks")
sl_mix = b034_sl_map(msgs_mix)
if (mix_u * 8 + 5) in sl_mix:
    check([item[3] for item in sl_mix[mix_u * 8 + 5]] == [1, 4],
          f"exact mixed-stack sl preserved on output 5: {sl_mix[mix_u * 8 + 5]}")

# 3e. Underground belt pairs & side-loaded T-junctions
ug_feed = spawn("transport-belt", B034_X - 4, B034_Y + 30, force="player", direction=4)
ug_in = spawn("underground-belt", B034_X - 3, B034_Y + 30, force="player", direction=4, type="input")
ug_out = spawn("underground-belt", B034_X, B034_Y + 30, force="player", direction=4, type="output")
t_side = spawn("transport-belt", B034_X + 1, B034_Y + 29, force="player", direction=8)
t_main = spawn("transport-belt", B034_X + 1, B034_Y + 30, force="player", direction=4)
t_sink = spawn("transport-belt", B034_X + 2, B034_Y + 30, force="player", direction=4)
F.pair_undergrounds(ug_in, ug_out)
F.link_belts(ug_feed, ug_in)
F.link_belts(ug_out, t_main)
F.link_belts(t_side, t_main)
F.link_belts(t_main, t_sink)
for e in (ug_feed, ug_in, ug_out, t_side, t_main, t_sink):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

F.put_on_belt(ug_feed, 1, "iron-plate", 0.25, 74001)
F.put_on_belt(ug_in, 1, "iron-plate", 0.125, 74002)
F.put_on_belt(ug_in, 3, "copper-plate", 0.2, 74003)
F.put_on_belt(ug_out, 3, "copper-plate", 0.1, 74004)
F.put_on_belt(ug_out, 2, "iron-plate", 0.3, 74005)
F.put_on_belt(t_side, 1, "copper-plate", 0.1, 74006)
F.put_on_belt(t_main, 1, "copper-plate", 0.25, 74007)
F.put_on_belt(t_sink, 1, "copper-plate", 0.5, 74008)
b034_step(12)
b034_assert_lanes_match_truth(ug_in, (1, 2, 3, 4), "3e_ug_in")
b034_assert_lanes_match_truth(ug_out, (1, 2, 3, 4), "3e_ug_out")
b034_assert_lanes_match_truth(t_main, (1, 2), "3e_t_main")

# Advance through side-load T-junction & underground exit:
F.move_on_belt(t_side, 1, 74006, None)
F.move_on_belt(t_main, 1, 74007, None)
F.put_on_belt(t_main, 1, "copper-plate", 0.05, 74006)
F.put_on_belt(t_main, 1, "copper-plate", 0.25, 74007)
F.move_on_belt(ug_in, 3, 74003, None)
F.put_on_belt(ug_out, 1, "copper-plate", 0.35, 74003)
b034_step(12)
send({"t": "bre", "l": [int(ug_out.unit_number) * 8 + 1, int(t_main.unit_number) * 8 + 1], "lv": [2, 2]})
b034_step(12)
b034_assert_lanes_match_truth(ug_out, (1, 2, 3, 4), "3e_ug_out_after")
b034_assert_lanes_match_truth(t_main, (1, 2), "3e_t_main_after")

# 3f. Lost updates (`bre` L2 & L5) & `catch_up_fn` `det_tail_opt` reachability under `lane_wake_034`
bre_k = int(ug_feed.unit_number) * 8 + 1
c_bre0 = b034_counts("bre_asked", "bre_served", "det_pc_sent", "det_corrections", "det_reads_avoided", "read")
# L2 exact match on unchanged lane -> light verify path (`det_pc_sent` / `det_reads_avoided`, zero `sl` resend)
send({"t": "bre", "l": [bre_k], "lv": [2]})
msgs_l2 = b034_step(12)
c_bre_mid = b034_counts("bre_asked", "bre_served", "det_pc_sent", "det_corrections", "det_reads_avoided", "read")
check(c_bre_mid["det_pc_sent"] > c_bre0["det_pc_sent"] and bre_k not in b034_sl_map(msgs_l2),
      f"L2 bre on matching lane takes light pc path without full sl: delta_pc={c_bre_mid['det_pc_sent'] - c_bre0['det_pc_sent']}")
# Mutate item identity behind the bridge's back -> L2 miss escalates cleanly & L5 recovers full `sl`!
F.move_on_belt(ug_feed, 1, 74001, None)
F.put_on_belt(ug_feed, 1, "copper-plate", 0.25, 74099)
send({"t": "bre", "l": [bre_k], "lv": [2]})
msgs_l2_miss = b034_step(12)
F.move_on_belt(ug_feed, 1, 74099, None)
F.put_on_belt(ug_feed, 1, "iron-plate", 0.25, 74100)
send({"t": "bre", "l": [bre_k], "lv": [5]})
msgs_l5 = b034_step(12)
c_bre1 = b034_counts("bre_asked", "bre_served", "det_pc_sent", "det_corrections", "det_reads_avoided", "read")
sl_l2_miss = b034_sl_map(msgs_l2_miss)
sl_l5 = b034_sl_map(msgs_l5)
check(c_bre1["bre_asked"] - c_bre0["bre_asked"] >= 3 and c_bre1["bre_served"] - c_bre0["bre_served"] >= 3,
      f"L2 and L5 bre served cleanly: {c_bre1}")
check(c_bre1["det_corrections"] > c_bre_mid["det_corrections"],
      f"mutated lane bre triggered full-read correction: {c_bre1}")
check(bre_k in sl_l2_miss and sl_l2_miss[bre_k][0][0] == 74099,
      f"L2 bre mismatch escalated to full sl with uid 74099: {sl_l2_miss.get(bre_k)}")
check(bre_k in sl_l5 and sl_l5[bre_k][0][0] == 74100,
      f"L5 bre recovered mutated/lost lane update cleanly via sl: {sl_l5.get(bre_k)}")

# `catch_up_fn` `det_tail_opt` reachability (`force=true`, `allow_tail_opt=nil`, `read_cause="tail"`):
# Verify `lane_wake_034 off` forces full read (`det_reads_avoided` unchanged, `read` rises),
# whereas `lane_wake_034 on` reaches `det_tail_opt` (`det_reads_avoided` rises cleanly!).
tail_head = spawn("transport-belt", B034_X + 10, B034_Y + 30, force="player", direction=4)
tail_mid = spawn("transport-belt", B034_X + 11, B034_Y + 30, force="player", direction=4)
tail_end = spawn("transport-belt", B034_X + 12, B034_Y + 30, force="player", direction=4)
F.link_belts(tail_head, tail_mid)
F.link_belts(tail_mid, tail_end)
for e in (tail_head, tail_mid, tail_end):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
b034_populate_packed(tail_mid, (1, 2), "iron-plate", 0.0, 74200)
b034_populate_packed(tail_end, (1, 2), "iron-plate", 0.0, 74300)
b034_step(10)

def b034_probe_force_tail(wake_on, cause_str):
    b034_opt(f"lane_wake_034 {'on' if wake_on else 'off'}")
    b034_step(2)
    b034_opt("det_tail_opt on")
    return to_py(lua.eval("""function(u, cause)
      local bsm = package.loaded["scripts.belt_sim"]
      local H
      for _, fn in pairs(bsm) do
        if type(fn) == "function" then
          for i = 1, 40 do
            local name, val = debug.getupvalue(fn, i)
            if not name then break end
            if name == "H" and type(val) == "table" and val.new_payload then
              H = val
              break
            end
          end
        end
        if H then break end
      end
      if not H then return { -1, -1 } end
      local b = storage.f3d.bs
      local a0 = bsm.counts.det_reads_avoided or 0
      local r0 = bsm.counts.read or 0
      -- Ensure lr[5] ~= now & lr[6] = now - 6 with non-whole-gap dt=6 (`v=16 -> 96 % 64 != 0`)
      local now = game.tick
      for li = 1, 2 do
        local lr = b.lanes[u * 8 + li]
        if lr then lr[5] = now - 6 lr[6] = now - 6 end
      end
      local prev_c = H.set_cause(cause)
      local p = H.new_payload(1)
      H.catch_up(b, u, 6, p, 1, nil, true)
      H.set_cause(prev_c)
      return { (bsm.counts.det_reads_avoided or 0) - a0, (bsm.counts.read or 0) - r0 }
    end""")(int(tail_mid.unit_number), cause_str))


res_tail_off = b034_probe_force_tail(False, "tail")
res_tail_on = b034_probe_force_tail(True, "tail")
res_catch_on = b034_probe_force_tail(True, "catch")
check(res_tail_off[0] == 0 and res_tail_off[1] >= 2,
      f"lane_wake_034=off keeps force=true catch_up_fn bypassing det_tail_opt: {res_tail_off}")
check(res_tail_on[0] >= 2 and res_tail_on[1] == 0,
      f"lane_wake_034=on unlocks det_tail_opt on force=true tail catch_up_fn: {res_tail_on}")
check(res_catch_on[0] == 0 and res_catch_on[1] >= 2,
      f"lane_wake_034=on preserves full read when cause=='catch': {res_catch_on}")


# 3g. Real gaps and material changes on a standing splitter are not hidden (belt-v2 plan: verify exceptions):
# one plate removed, one plate turned copper at equal count, an output lane drained, then refilled.
exc_sp = spawn("splitter", B034_X + 8, B034_Y + 44, force="player", direction=4, lines=8)
F["raise"]("script_raised_built", lua.table_from({"entity": exc_sp}))
exc_lines = (1, 2, 3, 4, 5, 6, 7, 8)
b034_populate_packed(exc_sp, exc_lines, "iron-plate", 0.0, 76000)
b034_step(56)
b034_assert_lanes_match_truth(exc_sp, range(1, 9), "3g_packed", check_fu=False)
exc_rows = b034_lane_truth(exc_sp, (5,))[5]


def b034_set_line(ent, li, rows):
    """Lays line `li` again from (pos, uid, name, count) rows, front first (the fake lists items in that order)."""
    b034_clear_ent(ent, (li,))
    for pos, uid, name, count in rows:
        F.put_on_belt(ent, li, name, pos / 256.0, uid, None, None, count if count != 1 else None)


exc_mid = len(exc_rows) // 2
for exc_label, exc_new in (
    ("3g_real_gap", exc_rows[:exc_mid] + exc_rows[exc_mid + 1:]),
    ("3g_material", [(r[0], r[1], "copper-plate" if i == exc_mid else r[2], r[3]) for i, r in enumerate(exc_rows)]),
    ("3g_drained", []),
    ("3g_refilled", exc_rows),
):
    b034_set_line(exc_sp, 5, exc_new)
    b034_step(60)
    b034_assert_lanes_match_truth(exc_sp, range(1, 9), exc_label, check_fu=False)

# =============================================================================================
# 4. C1 measurement checks (`prof_034`): reset, `[t0..t1]`, C1 counters, viewer zero-cost
# =============================================================================================
fresh_world()
b034_reset_all_switches()
b034_perf("prof_034 on")
b034_opt("cert_sched_034 on")
b034_opt("split_evid_034 on")
b034_opt("lane_wake_034 on")
b034_opt("pflow shadow")
b034_perf("splitter_fix on")

prof_mod = g.package.loaded["scripts.profile"]
view_mod = g.package.loaded["scripts.belt_sim_viewer"]
if not bool(prof_mod.active):
    prof_mod.toggle()

cin_l, cin_r, csp, cout_l, cout_r = b034_spawn_linked_splitter(B034_X, B034_Y + 40)
c_ins = spawn("inserter", B034_X - 1, B034_Y + 38.5, force="player")
c_ins.drop_target = cin_l
F.set_hand(c_ins, B034_X - 1, B034_Y + 38.7, "iron-plate")
for e in (cin_l, cin_r, csp, cout_l, cout_r, c_ins):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

cuid = [75000]
for e in (cin_l, cin_r, cout_l, cout_r):
    cuid[0] = b034_populate_packed(e, (1, 2), "iron-plate", 0.0, cuid[0])
cuid[0] = b034_populate_packed(csp, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, cuid[0])
b034_init_client()

reset_reply, _ = b034_cmd("/f3d-profile reset", 71401)
check("profile window reset at tick" in str(reset_reply["l"][0]),
      f"/f3d-profile reset replied cleanly: {reset_reply}")

# Verify belt_sim_viewer is disabled and records zero telemetry ticks/rows during active ticks.
v_msgs_active = []
for step_i in range(24):
    # Alternate inserter pickup/drop on cin_l to drive natural actor_check -> event_belt -> wake_coalesced,
    # alongside `dc_api_total` and `sxp_meta_snap` across active splitter steps.
    if step_i % 2 == 0:
        F.set_hand(c_ins, B034_X - 1, B034_Y + 38.7, "iron-plate")
    else:
        b034_clear_ent(cin_l, (1,))
        F.put_on_belt(cin_l, 1, "iron-plate", 0.25 + ((step_i // 2) % 3) * 0.125, 76000 + step_i)
        F.set_hand(c_ins, B034_X - 1, B034_Y + 39.3, None)
    b034_advance_packed(csp, (2, 4, 6, 8), 48, "iron-plate", cuid)
    for e in (cin_r, cout_l, cout_r):
        b034_advance_packed(e, (2,), 48, "iron-plate", cuid)
    v_msgs_active.extend(b034_step(6))

v_snap = to_py(view_mod.viewer_snapshot())
check(not bool(v_snap["hooked"]) and int(v_snap["active_ticks"]) == 0 and int(v_snap["rows"]) == 0,
      f"belt_sim_viewer incurs zero trace activity when disabled: {v_snap}")
check(not of_type(v_msgs_active, "btrace"), "disabled belt_sim_viewer emits zero btrace packets")

c1_mid_snap = to_py(prof_mod.snapshot())
c1_mid_cnt = c1_mid_snap.get("counts", {})
for ck in ("dc_api_total", "sxp_meta_snap", "wake_coalesced"):
    check(int(c1_mid_cnt.get(ck, 0)) > 0,
          f"prof_034 C1 counter '{ck}' > 0 mid-window: got {c1_mid_cnt.get(ck)}")

mid_lines = [str(line) for line in to_py(prof_mod.report_lines())]
check(any(re.search(r"profiling \[\d+\.\.\d+\]", l) for l in mid_lines),
      f"mid-window profile.report_lines() includes [t0..t1] stamp: {mid_lines[:3]}")
check(any(re.search(r"profile counts \[\d+\.\.\d+\]:.*dc_api_total=", l) for l in mid_lines)
      and any("sxp_meta_snap=" in l for l in mid_lines)
      and any("wake_coalesced=" in l for l in mid_lines),
      f"profile.report_lines() C1 summary includes dc_api_total, sxp_meta_snap, wake_coalesced: {mid_lines}")

# Roll over a complete 600-tick window and verify closed `[t0..t1]` window report!
cur_wt = int(c1_mid_snap.get("ticks", 0))
rem_ticks = max(1, 602 - cur_wt)
b034_step(rem_ticks)
closed_lines = [str(line) for line in to_py(prof_mod.report_lines())]
check(any(re.search(r"profile window \[\d+\.\.\d+\] \(\d+ ticks\):", l) for l in closed_lines),
      f"closed 600-tick window emits [t0..t1] window header: {closed_lines[:3]}")
check(any("dc_api_total=" in l for l in closed_lines)
      and any("sxp_meta_snap=" in l for l in closed_lines)
      and any("wake_coalesced=" in l for l in closed_lines),
      f"closed window profile.report_lines() retains C1 counters: {closed_lines}")

if bool(prof_mod.active):
    prof_mod.toggle()


# =============================================================================================
# 5. Two-peer `F_flatten(storage)` determinism
# =============================================================================================
fresh_world()
b034_raw_next, b034_raw_pairs = g.next, g.pairs
b034_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(b034_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])

b034_ctrl = str(MOD / "control.lua")
b034_pa = g.F_load_peer(b034_ctrl)
b034_handlers0 = F.handlers
F.handlers = b034_pa.handlers
b034_pa.on_load()
b034_mp_was = F.multiplayer
F.multiplayer = True

g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
b034_reset_all_switches()
b034_opt("det_split on")
b034_opt("pflow on")
b034_opt("split_quiet on")
b034_opt("sx_packed on")
b034_opt("cert_reads on")
b034_opt("cert_v2 on")
b034_opt("cert_sched_034 on")
b034_opt("split_evid_034 on")
b034_opt("lane_wake_034 on")
b034_perf("prof_034 on")
b034_perf("obs_cache_034 on")
b034_perf("splitter_fix on")

b034_h0 = {**B034_HELLO, **({"bin": protocol.WIRE_VERSION} if BINARY else {})}
send({**b034_h0, "w": 0})
tick(1)
send(b034_h0)
send({"t": "focus", "x": fixed(B034_X), "y": fixed(B034_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

mp_sp = spawn("splitter", B034_X, B034_Y + 60, force="player", direction=4, lines=8)
mp_ug_in = spawn("underground-belt", B034_X + 3, B034_Y + 60, force="player", direction=4, type="input")
mp_ug_out = spawn("underground-belt", B034_X + 6, B034_Y + 60, force="player", direction=4, type="output")
F.pair_undergrounds(mp_ug_in, mp_ug_out)
F.link_belts(mp_sp, mp_ug_in)
for e in (mp_sp, mp_ug_in, mp_ug_out):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
mp_uid = [77000]
mp_uid[0] = b034_populate_packed(mp_sp, (1, 3, 5, 7), "advanced-circuit", 0.0, mp_uid[0])
mp_uid[0] = b034_populate_packed(mp_sp, (2, 4, 6, 8), "iron-plate", 0.0625, mp_uid[0])
F.put_on_belt(mp_ug_in, 3, "iron-plate", 0.25, 77901)
F.put_on_belt(mp_ug_out, 2, "iron-plate", 0.5, 77902)
tick(18)
F.take_sent()

b034_pb = g.F_load_peer(b034_ctrl)
b034_pa.storage = g.storage
b034_pb.storage = g.F_deep_copy(g.storage)
b034_pb.on_load()

mp_sp_u = int(mp_sp.unit_number)
mp_det_ok = True
for step_i in range(60):
    if step_i < 30 and step_i % 6 == 5:
        b034_advance_packed(mp_sp, (2, 4, 6, 8), 48, "iron-plate", mp_uid)
    elif step_i >= 30 and step_i % 6 == 5:
        # Swap flowing side halfway through two-peer simulation!
        b034_advance_packed(mp_sp, (1, 3, 5, 7), 48, "advanced-circuit", mp_uid)
    if step_i == 18:
        g.F_two_packet(b034_pa, b034_pb, json.dumps({"t": "bre", "l": [mp_sp_u * 8 + 2], "lv": [2]}), CLIENT_PORT)
    if step_i == 36:
        g.F_two_packet(b034_pa, b034_pb, json.dumps({"t": "bre", "l": [mp_sp_u * 8 + 1], "lv": [5]}), CLIENT_PORT)
    if step_i == 42:
        mp_sp.splitter_output_priority = "left"
        lua.eval("""function(pa, pb, sp)
          local id = defines.events.on_entity_settings_pasted
          local ev = { name = id, tick = game.tick, source = sp, destination = sp }
          for _, p in ipairs({ pa, pb }) do
            storage = p.storage
            if p.handlers[id] then p.handlers[id](ev) end
            p.storage = storage
          end
          storage = pa.storage
        end""")(b034_pa, b034_pb, mp_sp)
    if step_i == 50:
        g.F_two_packet(b034_pa, b034_pb, json.dumps({"t": "cmd", "id": 71501, "text": "/f3d-bs opt_034_master off"}), CLIENT_PORT)
    if step_i == 54:
        g.F_two_packet(b034_pa, b034_pb, json.dumps({"t": "cmd", "id": 71502, "text": "/f3d-bs opt_034_master on"}), CLIENT_PORT)
    g.F_two_tick(b034_pa, b034_pb)
    if g.F_flatten(b034_pa.storage) != g.F_flatten(b034_pb.storage):
        mp_det_ok = False
        check(False, f"71_bridge_034 two-peer F_flatten(storage) diverged at step {step_i}")
        break
    F.take_sent()

check(mp_det_ok and g.F_flatten(b034_pa.storage) == g.F_flatten(b034_pb.storage),
      "two-peer F_flatten(storage) stays bit-for-bit identical across the bridge optimization flags, side swap, L2/L5 bre, config, and master toggle")

F.handlers = b034_handlers0
g.next, g.pairs = b034_raw_next, b034_raw_pairs
F.on_load()
g.package.loaded["scripts.belt_sim"].reset()
b034_reset_all_switches()
F.multiplayer = b034_mp_was
tick(2)
F.take_sent()
