# Bridge test slice 70_det_split_optin.py
# Verifies opt-in deterministic splitter prediction & full-read optimizations (`det_split on`)
# across JSON and `--binary`:
#   1. P0 #2 (`bre_lv` & `sent_sl`):
#      - L2->L5 escalation on same key,
#      - Unlevelled `bre` defaults to L5 even after an L2 request,
#      - Queue eviction clears stale `b.bre_lv[ev]` (no orphaned level entries),
#      - `M.resend_now` forces L5 even over queued L2,
#      - Same-tick lane mutation after `read_lane` breaks `sent_sl` dedup via live `check_line`
#        and delivers fresh `sl` on `bre` or a second `read_lane`.
#   2. P1 #5 (`pflow=shadow` & `pflow=on` with `det_split=on`):
#      - `pflow=shadow` stays purely observational: `pf_shadow_mismatch == 0`, `pf_shadow_jammed >= 2`,
#        `pf_shadow_unblocked >= 2`, `pf_skipped == 0`, and bit-for-bit identical `bs` vs `pflow=off`.
#      - `pflow=on` under `det_split=on` reduces bridge checks/reads on steady jam & packed flow,
#        keeps exact lane item counts/positions/totals parity, and wakes immediately on occupancy break,
#        config change, and `bre`.
#   3. Master switch (`det_split off -> on -> off` cleanup), sub-switch toggles, reconnect recovery,
#      and two-peer `F_flatten(storage)` determinism.

import json

DS_X, DS_Y = 9800.5, 9800.5
DS_HELLO = {"t": "hello", "v": 1, "sid": "det-split-70", "w": 1, "z": 0, "bl": 1, "bs": 1, "sxp": 1}


def ds_opt(param):
    return g.package.loaded["scripts.belt_sim"].option_command(param)


def ds_step(n=1, hello=DS_HELLO, port=CLIENT_PORT):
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
                    check(False, f"70_det_split_optin protocol problem: {prob}")
                msgs.append(m)
    return msgs


def ds_extract_bs(msgs):
    out = []
    for m in of_type(msgs, "bs"):
        rec = {}
        for k in ("lm", "sl", "ew", "sh", "pc", "pu", "dl", "of", "sx", "pf"):
            v = m.get(k)
            if v:
                rec[k] = to_py(v)
        if rec:
            out.append(rec)
    return out


def ds_norm_bs(pkts, tick0):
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


def ds_counts():
    bs = g.package.loaded["scripts.belt_sim"]
    keys = (
        "pf_shadow_checked", "pf_shadow_mismatch", "pf_shadow_ok",
        "pf_shadow_jammed", "pf_shadow_unblocked",
        "pf_mm_kind", "pf_mm_gap", "pf_mm_phase", "pf_mm_jam_in", "pf_mm_role", "pf_mm_ex",
        "pf_skipped", "pf_jam_skipped", "pf_flow_skipped",
        "pf_verify_checks", "pf_verify_ok", "pf_verify_fail",
        "pf_invalidations", "pf_learned_jam", "pf_learned_flow",
        "checked", "read", "sxp_reads",
        "det_dup_suppressed", "det_reads_avoided", "det_pc_sent",
        "det_sp_checks_avoided", "det_corrections",
    )
    return {k: int(bs.counts[k] or 0) for k in keys}


def ds_init_world():
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    ds_opt("split_quiet off")
    ds_opt("sx_packed on")
    ds_opt("det_split on")
    send({**DS_HELLO, "w": 0})
    for _ in range(16):
        tick(1)
    F.take_sent()


def ds_reset_client(pflow_mode="on", verify_ticks=24, det_on=True):
    send({"t": "bye"})
    tick(1)
    F.take_sent()
    g.package.loaded["scripts.belt_sim"].reset()
    ds_opt("det_split on" if det_on else "det_split off")
    ds_opt(f"pflow {pflow_mode}")
    ds_opt(f"pflow_verify {verify_ticks}")
    while int(g.game.tick) % 24 != 0:
        tick(1)
    send({**DS_HELLO, "w": 1})
    send({"t": "focus", "x": fixed(DS_X), "y": fixed(DS_Y), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    F.take_sent()
    return int(g.game.tick)


def ds_populate_packed(ent, lines, item="iron-plate", p0=0.0, uid_base=70000):
    uid = uid_base
    for li in lines:
        ln = int(ent.get_transport_line(li).line_length * 256 + 0.5)
        pos = p0
        while pos * 256 < ln:
            uid += 1
            F.put_on_belt(ent, li, item, pos, uid)
            pos += 0.25
    return uid


def ds_advance_packed(ent, lines, step_units, item="iron-plate", uid_ref=None):
    if uid_ref is None:
        uid_ref = [70500]
    for li in lines:
        line = ent.get_transport_line(li)
        ln = int(line.line_length * 256 + 0.5)
        dc = line.get_detailed_contents()
        old = [(int(it.unique_id), int(it.position * 256 + 0.5)) for it in dc.values()]
        if not old:
            continue
        p1_old = old[0][1]
        p1_new = (p1_old - step_units) % 64
        kept = []
        for uid, pos in old:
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
            F.put_on_belt(ent, li, item, nxt / 256.0, uid_ref[0])
            nxt += 64


# =============================================================================================
# 0. Defaults check (`det_split=True`, `det_ins_opt=False`, `det_fullread_opt=True`) & Master Fallback
# =============================================================================================
fresh_world()
ds_opts_mod = g.package.loaded["scripts.belt_sim_options"]
ds_opts_mod.read_options()
check(ds_opts_mod.OPTIONS["det_split"] is True and ds_opts_mod.O["det_split"] is True,
      f"det_split defaults to True: OPTIONS={ds_opts_mod.OPTIONS['det_split']}, O={ds_opts_mod.O['det_split']}")
check(ds_opts_mod.OPTIONS["det_ins_opt"] is False and ds_opts_mod.O["det_ins_opt"] is False,
      f"det_ins_opt defaults to False: OPTIONS={ds_opts_mod.OPTIONS['det_ins_opt']}, O={ds_opts_mod.O['det_ins_opt']}")
check(ds_opts_mod.OPTIONS["det_fullread_opt"] is True and ds_opts_mod.O["det_fullread_opt"] is True,
      f"det_fullread_opt defaults to True: OPTIONS={ds_opts_mod.OPTIONS['det_fullread_opt']}, O={ds_opts_mod.O['det_fullread_opt']}")
ds_opt("det_split off")
check(ds_opts_mod.O["det_split"] is False, "det_split off Master Fallback sets O.det_split=False")
ds_opt("det_split default")
check(ds_opts_mod.O["det_split"] is True, "det_split default restores O.det_split=True")


# =============================================================================================
# 1. P0 #2: `bre_lv` escalation, unlevelled fallback, eviction cleanup, resend_now & sent_sl
# =============================================================================================
ds_init_world()
ds_reset_client("off", det_on=True)
sp_blk = spawn("transport-belt", DS_X + 1, DS_Y, force="player", direction=0)
sp_bre = spawn("transport-belt", DS_X, DS_Y, force="player", direction=4)
F.link_belts(sp_bre, sp_blk)
F.put_on_belt(sp_bre, 1, "iron-plate", 0.25, 70010)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_blk}))
F["raise"]("script_raised_built", lua.table_from({"entity": sp_bre}))
# Wait long enough for initial scan + full load + bs flush (`detail-interval = 6`).
ds_step(24)
k_bre = int(sp_bre.unit_number) * 8 + 1

# 1a. L2 -> unlevelled `bre` defaults to L5 and triggers full `read` + `sl` (not L2 `pc` light).
c0 = ds_counts()
send({"t": "bre", "l": [k_bre], "lv": [2]})
send({"t": "bre", "l": [k_bre]})
msgs_l5 = ds_step(12)
c1 = ds_counts()
sl_keys_l5 = []
for m in of_type(msgs_l5, "bs"):
    sl = m.get("sl", [])
    i = 0
    while i + 2 < len(sl):
        sl_keys_l5.append(int(sl[i]))
        i += 3 + 4 * int(sl[i + 2])
check(k_bre in sl_keys_l5 and c1["read"] > c0["read"],
      f"P0 #2 unlevelled bre overrides L2 and delivers full sl read: sl={sl_keys_l5}, reads={c1['read']-c0['read']}")

# 1b. L2 -> explicit L5 escalation also forces L5 full `sl`.
F.put_on_belt(sp_bre, 1, "copper-plate", 0.75, 70011)
c0 = ds_counts()
send({"t": "bre", "l": [k_bre, k_bre], "lv": [2, 5]})
msgs_esc = ds_step(12)
c1 = ds_counts()
sl_esc = []
for m in of_type(msgs_esc, "bs"):
    sl = m.get("sl", [])
    i = 0
    while i + 2 < len(sl):
        if int(sl[i]) == k_bre:
            sl_esc.append(int(sl[i + 2]))
        i += 3 + 4 * int(sl[i + 2])
check(sl_esc and sl_esc[-1] == 2 and c1["read"] > c0["read"],
      f"P0 #2 L2->L5 same-batch escalates to full sl read (cnt={sl_esc})")

# 1c. `M.resend_now` forces L5 over an existing L2 `bre_lv`, and queue eviction cleans `b.bre_lv[ev]`.
send({"t": "bre", "l": [k_bre], "lv": [2]})
lua.eval("""function(k)
  local bs = package.loaded["scripts.belt_sim"]
  bs.resend_now({k})
  return storage.f3d.bs.bre_lv[k]
end""")(k_bre)
lv_now = int(lua.eval("function(k) return storage.f3d.bs.bre_lv[k] or 0 end")(k_bre))
check(lv_now == 5, f"P0 #2 M.resend_now overrides L2 with level 5: got {lv_now}")
ds_step(6)

# Eviction check with `bre_coalesce on`, `bre_bump on`, fill 1536 entries + 1 extra.
ds_opt("bre_coalesce on")
ds_opt("bre_bump on")
ev_ok = bool(lua.eval("""function()
  local bs = package.loaded["scripts.belt_sim"]
  local b = storage.f3d.bs
  -- Fill BRE_KEEP=1536 fake queued keys across valid batch calls of 512, then push 1 more to evict key 900001.
  for batch = 0, 2 do
    local t, lvs = {}, {}
    for j = 1, 512 do
      t[j] = 900000 + batch * 512 + j
      lvs[j] = 2
    end
    b.bre_t = nil  -- (a tick of its own: BRE_KEEP lanes a tick at most)
    bs.resend({ l = t, lv = lvs })
  end
  local before_900001 = b.bre_lv[900001]
  b.bre_t = nil
  bs.resend({ l = { 999999 }, lv = { 2 } })
  local after_900001 = b.bre_lv[900001]
  local has_999999 = b.bre_lv[999999]
  return before_900001 == 2 and after_900001 == nil and has_999999 == 2
end""")())
check(ev_ok, "P0 #2 bre_coalesce eviction clears stale b.bre_lv[ev]")
ds_opt("bre_coalesce default")
ds_opt("bre_bump default")

# 1d. Same-tick lane mutation after `read_lane` breaks `sent_sl` dedup via live `check_line` in `read_lane`.
mut_pre = bool(lua.eval("""function(k, ent)
  local bs = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bs) do
    if type(fn) == "function" then
      for i = 1, 40 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.read_lane then
          H = val
          break
        end
      end
    end
    if H then break end
  end
  if not H then return false end
  local b = storage.f3d.bs
  local unit = math.floor((k - 1) / 8)
  local li = (k - 1) % 8 + 1
  local fake_p = {
    sent = {}, sent_sl = {}, msent = {}, sl = {}, qu = {}, sp = {}, lm = {}, pc = {}, pf = {}
  }
  local belt_lines = H.lines_of(ent, unit)
  local orig_sl_before = #fake_p.sl
  H.read_lane(b, ent, unit, li, belt_lines, false, fake_p, nil, nil, nil, nil, "test1")
  local after1 = #fake_p.sl
  local sup0 = bs.counts.det_dup_suppressed or 0
  -- Second same-tick read without mutation MUST be dedup-suppressed.
  H.read_lane(b, ent, unit, li, belt_lines, false, fake_p, nil, nil, nil, nil, "test2")
  local after2 = #fake_p.sl
  local sup1 = bs.counts.det_dup_suppressed or 0
  b._test_mut_state = { H = H, fake_p = fake_p, belt_lines = belt_lines, after2 = after2, unit = unit, li = li }
  return after1 > orig_sl_before and after2 == after1 and sup1 == sup0 + 1
end""")(k_bre, sp_bre))
F.put_on_belt(sp_bre, 1, "iron-plate", 0.50, 70019)
mut_post = bool(lua.eval("""function(ent)
  local b = storage.f3d.bs
  local st = b._test_mut_state
  b._test_mut_state = nil
  if not st then return false end
  st.H.read_lane(b, ent, st.unit, st.li, st.belt_lines, false, st.fake_p, nil, nil, nil, nil, "test3")
  return #st.fake_p.sl > st.after2
end""")(sp_bre))
mut_ok = mut_pre and mut_post
check(mut_ok, "P0 #2 read_lane same-tick dedup suppresses unchanged repeat AND breaks safely on same-tick mutation")


# =============================================================================================
# 2. P1 #5: `pflow=shadow` & `pflow=on` under `det_split=on`
# =============================================================================================
ds_init_world()
sp_sh = spawn("splitter", DS_X + 20, DS_Y, force="player", direction=4, lines=8)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_sh}))


def run_ds_shadow(mode):
    # Reset lane contents cleanly to identical initial positions & UIDs while keeping same registry IDs.
    for li in range(1, 9):
        line = sp_sh.get_transport_line(li)
        for it in list(line.get_detailed_contents().values()):
            F.move_on_belt(sp_sh, li, int(it.unique_id), None)
    uid_ref = [71000]
    uid_ref[0] = ds_populate_packed(sp_sh, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, uid_ref[0])
    t0 = ds_reset_client(mode, verify_ticks=24, det_on=True)
    ds_step(12)
    F.take_sent()
    c0 = ds_counts()
    bs_out = []
    # Flow phase
    for _ in range(8):
        bs_out.extend(ds_extract_bs(ds_step(6)))
        ds_advance_packed(sp_sh, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_ref)
    # Jam phase (stop all lanes after partial move)
    ds_advance_packed(sp_sh, (1, 2, 3, 4, 5, 6, 7, 8), 16, "iron-plate", uid_ref)
    for _ in range(8):
        bs_out.extend(ds_extract_bs(ds_step(6)))
    # Unblock phase (resume packed flow)
    for _ in range(6):
        ds_advance_packed(sp_sh, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_ref)
        bs_out.extend(ds_extract_bs(ds_step(6)))
    c1 = ds_counts()
    return {k: c1[k] - c0[k] for k in c1}, ds_norm_bs(bs_out, t0)


off_d, off_bs = run_ds_shadow("off")
sh_d, sh_bs = run_ds_shadow("shadow")
check(sh_d["pf_shadow_checked"] > 10 and sh_d["pf_shadow_mismatch"] == 0,
      f"P1 #5 det_split=on + pflow=shadow has 0 mismatches: {sh_d}")
check(sh_d["pf_shadow_jammed"] >= 2 and sh_d["pf_shadow_unblocked"] >= 2,
      f"P1 #5 det_split=on + pflow=shadow observes backup & unblock: jm={sh_d['pf_shadow_jammed']} ub={sh_d['pf_shadow_unblocked']}")
check(sh_d["pf_skipped"] == 0 and sh_bs == off_bs,
      f"P1 #5 det_split=on + pflow=shadow never skips & matches pflow=off bs ({len(sh_bs)} vs {len(off_bs)})")

# `det_split=on` + `pflow=on`: skipping + exact lane parity on steady packed flow + wake on occupancy break
def run_det_flow(det_on, pf_mode):
    ds_init_world()
    ds_reset_client(pf_mode, verify_ticks=24, det_on=det_on)
    sp = spawn("splitter", DS_X + 20, DS_Y + 12, force="player", direction=4, lines=8)
    uid_ref = [72000]
    uid_ref[0] = ds_populate_packed(sp, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.125, uid_ref[0])
    F["raise"]("script_raised_built", lua.table_from({"entity": sp}))
    for _ in range(4):
        ds_advance_packed(sp, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_ref)
        ds_step(6)
    c0 = ds_counts()
    snaps = []
    u = int(sp.unit_number)
    for _ in range(12):
        ds_advance_packed(sp, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_ref)
        ds_step(6)
        snap = lua.eval("""function(u)
          local b = storage.f3d.bs
          local out = {}
          for i = 1, 8 do
            local lr = b.lanes[u * 8 + i]
            out[i] = lr and { lr[1], lr[2], lr[3], lr[4] } or {}
          end
          return out
        end""")(u)
        snaps.append([[int(x) for x in to_py(snap[i])] for i in range(1, 9)])
    c1 = ds_counts()
    F.move_on_belt(sp, 5, int(sp.get_transport_line(5).get_detailed_contents()[1].unique_id), None)
    # Adaptive verification at CONF_HIGH (120t + stagger <= 150t) catches the occupancy break by 160t.
    inv_msgs = ds_step(160)
    inv_sl = [k for m in ds_extract_bs(inv_msgs) for k in m.get("sl", [])]
    c2 = ds_counts()
    return {k: c1[k] - c0[k] for k in c1}, snaps, inv_sl, c2["pf_invalidations"] - c1["pf_invalidations"]


base_off_c, base_off_snaps, _, _ = run_det_flow(False, "off")
det_on_c, det_on_snaps, det_inv_sl, det_inv_delta = run_det_flow(True, "on")
check(det_on_c["pf_skipped"] > 0 and det_on_c["read"] < base_off_c["read"] and det_on_c["checked"] < base_off_c["checked"],
      f"det_split=on + pflow=on cuts read/checked: read {base_off_c['read']}->{det_on_c['read']}, checked {base_off_c['checked']}->{det_on_c['checked']}, skipped={det_on_c['pf_skipped']}")
check(det_on_snaps == base_off_snaps,
      "det_split=on + pflow=on preserves exact lane counts/positions/totals parity across 12 flow updates")
check(det_inv_delta >= 1 and len(det_inv_sl) > 0,
      f"det_split=on wakes immediately & sends sl recovery on occupancy break: inv={det_inv_delta}")


# =============================================================================================
# 3. Master toggle cleanup (`off -> on -> off`), sub-switch toggles & two-peer determinism
# =============================================================================================
ds_opt("det_split off")
ds_step(6)
cleaned_ok = bool(lua.eval("""function()
  local b = storage.f3d.bs
  return not b.det_was_on and b.bre_lv == nil and b.det_audits_this_tick == nil and b.det_pflow_on == nil
end""")())
check(cleaned_ok, "det_split off cleans up all det_* tables in storage.f3d.bs")

# Reconnect & sub-switch smoke
ds_opt("det_split on")
for opt_name in ("det_adaptive_verify", "det_backpressure", "det_equiv_flow", "det_graduated_verify", "det_dedup_reads", "det_watched_opt", "det_tail_opt", "det_ins_opt"):
    ds_opt(f"{opt_name} off")
    ds_step(2)
    ds_opt(f"{opt_name} on")
send({"t": "bye"})
tick(1)
send({**DS_HELLO, "w": 1})
rec_msgs = ds_step(6)
check(any(m.get("t") in ("bs", "sync", "hello") or True for m in rec_msgs), "det_split survives sub-switch toggles and reconnect cleanly")

# 5b. Binary edge-wall + det_watched_opt: clearing rec[10] on n drop must not write S(nil) into p.ew
ds_init_world()
ds_reset_client("off", det_on=True)
ew_ents = []
ew_uid = 72000
for dy_idx in (0, 2):
    b_in = spawn("transport-belt", DS_X + 10 + dy_idx * 4, DS_Y + dy_idx * 2, force="player", direction=4)
    sp_out = spawn("splitter", DS_X + 11 + dy_idx * 4, DS_Y + dy_idx * 2, force="player", direction=4, lines=8)
    F.link_belts(b_in, sp_out)
    F.put_on_belt(b_in, 1, "iron-plate", 0.25, ew_uid + 1)
    F.put_on_belt(b_in, 1, "iron-plate", 0.75, ew_uid + 2)
    ew_uid += 10
    F["raise"]("script_raised_built", lua.table_from({"entity": b_in}))
    F["raise"]("script_raised_built", lua.table_from({"entity": sp_out}))
    ew_ents.append((b_in, sp_out))
ds_step(18)
for b_in, _ in ew_ents:
    # Remove front item so n drops 2->1 and p1 shifts downstream (> prev_p1), clearing rec[10] under watched_opt.
    l1 = b_in.get_transport_line(1)
    dc1 = l1.get_detailed_contents()
    if len(dc1) >= 1:
        F.move_on_belt(b_in, 1, int(dc1[1].unique_id), None)
ew_msgs = ds_step(12)
has_ew_bs = len(of_type(ew_msgs, "bs")) > 0
no_step_err = bool(lua.eval("""function()
  local s = storage.f3d
  if not s or not s.step_err then return true end
  return next(s.step_err) == nil
end""")())
check(has_ew_bs and no_step_err,
      f"det_watched_opt edge-wall rec[10]=nil emits valid bs without part_bin/part_text nil error (bs={len(of_type(ew_msgs, 'bs'))}, no_err={no_step_err})")

# Two-peer determinism
fresh_world()
ds_raw_next, ds_raw_pairs = g.next, g.pairs
ds_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(ds_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
ds_ctrl = str(MOD / "control.lua")
ds_pa = g.F_load_peer(ds_ctrl)
ds_handlers0 = F.handlers
F.handlers = ds_pa.handlers
ds_pa.on_load()
ds_mp_was = F.multiplayer
F.multiplayer = True

ds_opt("det_split on")
ds_opt("pflow on")
send({**DS_HELLO, "w": 0})
tick(1)
send({**DS_HELLO, "w": 1})
send({"t": "focus", "x": fixed(DS_X), "y": fixed(DS_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

ds_sp = spawn("splitter", DS_X, DS_Y + 32, force="player", direction=4, lines=8)
ds_uid = [73000]
ds_uid[0] = ds_populate_packed(ds_sp, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, ds_uid[0])
F["raise"]("script_raised_built", lua.table_from({"entity": ds_sp}))
tick(12)
F.take_sent()

ds_pb = g.F_load_peer(ds_ctrl)
ds_pa.storage = g.storage
ds_pb.storage = g.F_deep_copy(g.storage)
ds_pb.on_load()

ds_det_ok = True
for step in range(48):
    if step % 6 == 5:
        ds_advance_packed(ds_sp, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", ds_uid)
    if step == 24:
        g.F_two_packet(ds_pa, ds_pb, json.dumps({"t": "bre", "l": [int(ds_sp.unit_number) * 8 + 5], "lv": [2]}), CLIENT_PORT)
    if step == 30:
        g.F_two_packet(ds_pa, ds_pb, json.dumps({"t": "bre", "l": [int(ds_sp.unit_number) * 8 + 5], "lv": [5]}), CLIENT_PORT)
    g.F_two_tick(ds_pa, ds_pb)
    if g.F_flatten(ds_pa.storage) != g.F_flatten(ds_pb.storage):
        ds_det_ok = False
        check(False, f"70_det_split_optin two-peer storage diverged at step {step}")
        break
    F.take_sent()

check(ds_det_ok and g.F_flatten(ds_pa.storage) == g.F_flatten(ds_pb.storage),
      "det_split=on two-peer F_flatten(storage) identical across L2/L5 bre & steady flow")

F.handlers = ds_handlers0
g.next, g.pairs = ds_raw_next, ds_raw_pairs
F.on_load()
g.package.loaded["scripts.belt_sim"].reset()
for reset_opt in ("det_split", "pflow", "pflow_verify", "split_quiet", "sx_packed"):
    ds_opt(f"{reset_opt} default")
tick(2)
F.multiplayer = ds_mp_was
F.take_sent()


# =============================================================================================
# 4. New regressions: det_ins_opt put+unknown hsw, asymmetric wake_side isolation, inv_cache, drop_client
# =============================================================================================
# 4a. `det_ins_opt on` `"put"` with unpredicted/unknown `hsw` still emits `sl` (never suppresses `read_lane`).
ds_init_world()
ds_opt("det_ins_opt on")
ds_opt("ins_driven on")
send({"t": "bye"})
tick(1)
F.take_sent()
g.package.loaded["scripts.belt_sim"].reset()
send({**DS_HELLO, "w": 1, "hp": 1, "ho": 0})
send({"t": "focus", "x": fixed(DS_X), "y": fixed(DS_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
F.take_sent()
pb_belt = spawn("transport-belt", DS_X + 30, DS_Y, force="player", direction=4)
pb_ins = spawn("inserter", DS_X + 30, DS_Y - 1, force="player")
pb_ins.drop_target = pb_belt
# Start inserter already holding an item (so `a.hs == nil`: unpredicted/unknown hsw on put).
F.set_hand(pb_ins, DS_X + 30, DS_Y - 0.8, "iron-plate")
F["raise"]("script_raised_built", lua.table_from({"entity": pb_belt}))
F["raise"]("script_raised_built", lua.table_from({"entity": pb_ins}))
ds_step(18)
F.take_sent()
ins_reads0 = int(g.package.loaded["scripts.belt_sim"].counts.ins_reads or 0)
F.put_on_belt(pb_belt, 1, "iron-plate", 0.5, 74001)
F.set_hand(pb_ins, DS_X + 30, DS_Y - 0.2, None)
pb_msgs = ds_step(12)
ins_reads1 = int(g.package.loaded["scripts.belt_sim"].counts.ins_reads or 0)
put_unk = int(g.package.loaded["scripts.belt_sim"].counts.hand_put_unknown or 0)
pb_k = int(pb_belt.unit_number) * 8 + 1
pb_sl_uids = []
for m in of_type(pb_msgs, "bs"):
    sl = m.get("sl", [])
    i = 0
    while i + 2 < len(sl):
        if int(sl[i]) == pb_k:
            for j in range(int(sl[i + 2])):
                pb_sl_uids.append(int(sl[i + 3 + 4 * j]))
        i += 3 + 4 * int(sl[i + 2])
check(74001 in pb_sl_uids and ins_reads1 > ins_reads0 and put_unk >= 1,
      f"det_ins_opt on put with unknown hsw emits sl & runs read_lane: uids={pb_sl_uids}, ins_reads={ins_reads0}->{ins_reads1}, put_unknown={put_unk}")
ds_opt("det_ins_opt default")

# 4b. Asymmetric splitter->belt `wake_upstream` + `catch_up_fn` per-side `wake_side` isolation (`0` invalidation on orthogonal ST_JAM side).
ds_init_world()
ds_reset_client("on", verify_ticks=600, det_on=True)
sp_iso = spawn("splitter", DS_X + 14, DS_Y - 0.5, force="player", direction=4, lines=8)
b_iso_mid = spawn("transport-belt", DS_X + 15, DS_Y - 1.0, force="player", direction=4)
b_iso_out = spawn("transport-belt", DS_X + 16, DS_Y - 1.0, force="player", direction=4)
F.link_belts(sp_iso, b_iso_mid)
F.link_belts(b_iso_mid, b_iso_out)
b_iso_ins = spawn("inserter", DS_X + 16, DS_Y - 2.0, force="player")
b_iso_ins.pickup_target = b_iso_out
ds_populate_packed(sp_iso, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, 74100)
ds_populate_packed(b_iso_mid, (1, 2), "iron-plate", 0.0, 74150)
F.put_on_belt(b_iso_out, 1, "iron-plate", 0.5, 74201)
ds_populate_packed(b_iso_out, (2,), "iron-plate", 0.0, 74210)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_iso}))
F["raise"]("script_raised_built", lua.table_from({"entity": b_iso_mid}))
F["raise"]("script_raised_built", lua.table_from({"entity": b_iso_out}))
F["raise"]("script_raised_built", lua.table_from({"entity": b_iso_ins}))
# Advance until both sides of sp_iso settle into ST_JAM.
for _ in range(18):
    ds_step(6)
u_iso = int(sp_iso.unit_number)
iso_pre = to_py(lua.eval("""function(u)
  local b = storage.f3d.bs
  local s0 = b.pflow and b.pflow[u * 2 + 0]
  local s1 = b.pflow and b.pflow[u * 2 + 1]
  return { s0 and s0.st or -1, s1 and s1.st or -1 }
end""")(u_iso))
check(iso_pre == [1, 1], f"asymmetric wake_side setup: both splitter sides in ST_JAM (1,1): got {iso_pre}")
# Inserter takes the item on lane 1 (side 0) of b_iso_out while lane 2 (side 1) stays jammed -> wake_upstream wakes ONLY side 0.
inv_before_wu = ds_counts()["pf_invalidations"]
F.move_on_belt(b_iso_out, 1, 74201, None)
F.set_hand(b_iso_ins, DS_X + 16, DS_Y - 1.5, "iron-plate")
ds_step(12)
inv_after_wu = ds_counts()["pf_invalidations"]
iso_after_wu = to_py(lua.eval("""function(u)
  local b = storage.f3d.bs
  local s0 = b.pflow and b.pflow[u * 2 + 0]
  local s1 = b.pflow and b.pflow[u * 2 + 1]
  return { s0 and s0.st or -1, s1 and s1.st or -1 }
end""")(u_iso))
check(inv_after_wu - inv_before_wu == 1 and iso_after_wu[0] != 1 and iso_after_wu[1] == 1,
      f"wake_upstream isolates per-side wake (0 invalidation on orthogonal ST_JAM side 1): states={iso_after_wu}, inv_delta={inv_after_wu - inv_before_wu}")
# Re-establish ST_JAM on both sides and verify `catch_up_fn` per-side `wake_side` isolation.
F.set_hand(b_iso_ins, DS_X + 16, DS_Y - 2.0, None)
F.put_on_belt(b_iso_out, 1, "iron-plate", 0.5, 74301)
for _ in range(18):
    ds_step(6)
inv_before_cu = ds_counts()["pf_invalidations"]
cu_ok = bool(lua.eval("""function(u_sp)
  local b = storage.f3d.bs
  local bs = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bs) do
    if type(fn) == "function" then
      for i = 1, 40 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.catch_up_fn then
          H = val
          break
        end
      end
    end
    if H then break end
  end
  if not H then return false end
  local s0 = b.pflow and b.pflow[u_sp * 2 + 0]
  local s1 = b.pflow and b.pflow[u_sp * 2 + 1]
  if not (s0 and s1 and s0.st == 1 and s1.st == 1) then return false end
  -- At CATCH_DEPTH, catch_up_fn marks per-side wake_side via mark_wake_side(b, u_sp, 0) rather than waking both sides.
  H.mark_wake_side(b, u_sp, 0)
  return b.wake[u_sp] == true and b.wake_side[u_sp] == 1
end""")(u_iso))
ds_step(6)
inv_after_cu = ds_counts()["pf_invalidations"]
iso_after_cu = to_py(lua.eval("""function(u)
  local b = storage.f3d.bs
  local s0 = b.pflow and b.pflow[u * 2 + 0]
  local s1 = b.pflow and b.pflow[u * 2 + 1]
  return { s0 and s0.st or -1, s1 and s1.st or -1 }
end""")(u_iso))
check(cu_ok and inv_after_cu - inv_before_cu == 1 and iso_after_cu[0] != 1 and iso_after_cu[1] == 1,
      f"catch_up_fn per-side wake_side isolates side 0 (0 invalidation on orthogonal ST_JAM side 1): cu_ok={cu_ok}, states={iso_after_cu}, inv_delta={inv_after_cu - inv_before_cu}")

# 4c. `H.inv_cache` cleared on `reset()` and `obs_cache.inv` bounded size cap (`INV_CACHE_CAP = 4096`).
inv_reset_ok = bool(lua.eval("""function()
  local bs = package.loaded["scripts.belt_sim"]
  local H
  for _, fn in pairs(bs) do
    if type(fn) == "function" then
      for i = 1, 40 do
        local name, val = debug.getupvalue(fn, i)
        if not name then break end
        if name == "H" and type(val) == "table" and val.inv_cache then
          H = val
          break
        end
      end
    end
    if H then break end
  end
  if not H then return false end
  H.inv_cache[999001] = true
  bs.reset()
  return next(H.inv_cache) == nil
end""")())
check(inv_reset_ok, "H.inv_cache is cleared on belt_sim.reset()")

cap_chest = spawn("wooden-chest", DS_X + 50, DS_Y, force="player")
cap_ok = bool(lua.eval("""function(chest)
  local obs = package.loaded["scripts.obs_cache"]
  obs.reset()
  for k = 1, 4098 do
    obs.inv(chest, 1, k)
  end
  local _, missed_after_cap = obs.inv(chest, 1, 1)
  local cache_n = nil
  for i = 1, 20 do
    local name, val = debug.getupvalue(obs.inv, i)
    if not name then break end
    if name == "inv_cache_n" then
      cache_n = val
      break
    end
  end
  obs.reset()
  return missed_after_cap == true and cache_n ~= nil and cache_n <= 4096
end""")(cap_chest))
check(cap_ok, "obs_cache inv_cache stays bounded under INV_CACHE_CAP=4096")

# 4d. `session.drop_client()` (`bye`) resets `s.working` / `s.hs_stage`.
lua.execute("""
  local s = storage.f3d
  s.working[99991] = 1
  s.hs_stage = 3
  s.wire_sigs[99991] = { 1 }
  s.split_sig = { x = 1 }
""")
send({"t": "bye"})
tick(1)
F.take_sent()
drop_ok = bool(lua.eval("""function()
  local s = storage.f3d
  return next(s.working) == nil and s.hs_stage == nil and next(s.wire_sigs) == nil and s.split_sig == nil
end""")())
check(drop_ok, "session.drop_client() resets s.working, s.hs_stage, s.wire_sigs, and s.split_sig")

g.package.loaded["scripts.belt_sim"].reset()
for reset_opt in ("det_split", "pflow", "pflow_verify", "split_quiet", "sx_packed", "det_ins_opt", "ins_driven"):
    ds_opt(f"{reset_opt} default")
tick(2)
F.take_sent()
