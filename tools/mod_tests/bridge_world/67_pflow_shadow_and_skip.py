# Bridge test slice 67_pflow_shadow_and_skip.py
# Verifies steady packed splitter flow (`pflow`, `belt_sim_pflow.lua`) across JSON and `--binary`:
#   1. Default switch registration (`pflow = "shadow"`, `pflow_verify = 24`), `/f3d-bs pflow`, `/f3d-bs counts`.
#   2. `pflow = "shadow"` on:
#      - steady packed splitter flow (velocity-stepped & whole-gap-stepped)
#      - priority splitter (input priority + output priority)
#      - filtered splitter (same-kind packed filter flow)
#      - backing up (FLOW -> JAM) and unblocking (JAM -> FLOW)
#      - build / rotate / remove / configure
#      - lane-splitter (1-side)
#      Asserting `pf_shadow_checked > 0`, `pf_shadow_mismatch == 0`, and identical `bs` vs `pflow = "off"`.
#      Plus fault-injection negative test verifying `pf_shadow_mismatch > 0` on actual flow phase bugs.
#   3. `pflow = "on"` on:
#      - steady packed jammed splitter -> `pf_skipped > 0` AND bit-for-bit identical `bs` output vs `pflow = "off"`
#      - steady packed flowing splitter -> `pf_skipped > 0`, hold-release invariant, fewer API reads,
#        and exact lane position match vs `pflow = "off"`
#      - instant invalidation + full `sl` read on occupancy break & `bre`
#   4. Two-peer `F_flatten(storage)` determinism across `pflow = "shadow"` and `pflow = "on"`.

import json

PF_X, PF_Y = 9600.5, 9600.5
PF_HELLO = {"t": "hello", "v": 1, "sid": "pflow-67", "w": 1, "z": 0, "bl": 1, "bs": 1, "sxp": 1}


def pf_opt(param):
    return g.package.loaded["scripts.belt_sim"].option_command(param)


def pf_step(n=1, hello=PF_HELLO, port=CLIENT_PORT):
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
                    check(False, f"67_pflow protocol problem: {prob}")
                msgs.append(m)
    return msgs


def pf_extract_bs(msgs):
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


def pf_norm_bs(pkts, tick0):
    """Normalize tick-stamped `bs` fields relative to `tick0` for same-entity cross-run comparison."""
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


def pf_counts():
    bs = g.package.loaded["scripts.belt_sim"]
    keys = (
        "pf_shadow_checked", "pf_shadow_mismatch", "pf_shadow_ok",
        "pf_shadow_jammed", "pf_shadow_unblocked",
        "pf_mm_kind", "pf_mm_gap", "pf_mm_phase", "pf_mm_jam_in", "pf_mm_role", "pf_mm_ex",
        "pf_skipped", "pf_jam_skipped", "pf_flow_skipped",
        "pf_verify_checks", "pf_verify_ok", "pf_verify_fail",
        "pf_invalidations", "pf_learned_jam", "pf_learned_flow",
        "checked", "read", "sxp_reads", "pf_rested",
    )
    return {k: int(bs.counts[k] or 0) for k in keys}


def pf_init_world():
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    pf_opt("split_quiet off")
    pf_opt("sx_packed on")
    pf_opt("det_split off")
    send({**PF_HELLO, "w": 0})
    for _ in range(16):
        tick(1)
    F.take_sent()


def pf_reset_client(mode, verify_ticks=24):
    send({"t": "bye"})
    tick(1)
    F.take_sent()
    g.package.loaded["scripts.belt_sim"].reset()
    pf_opt(f"pflow {mode}")
    pf_opt(f"pflow_verify {verify_ticks}")
    # Align game.tick to multiple of 24 so rate.due (period=6) and SPLIT_PC_TICKS (24) match across runs.
    while int(g.game.tick) % 24 != 0:
        tick(1)
    send({**PF_HELLO, "w": 1})
    send({"t": "focus", "x": fixed(PF_X), "y": fixed(PF_Y), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    F.take_sent()
    return int(g.game.tick)


def pf_populate_packed(ent, lines, item="iron-plate", p0=0.0, uid_base=67000):
    uid = uid_base
    for li in lines:
        ln = int(ent.get_transport_line(li).line_length * 256 + 0.5)
        pos = p0
        while pos * 256 < ln:
            uid += 1
            F.put_on_belt(ent, li, item, pos, uid)
            pos += 0.25
    return uid


def pf_clear_ent(ent, lines):
    for li in lines:
        line = ent.get_transport_line(li)
        for it in list(line.get_detailed_contents().values()):
            F.move_on_belt(ent, li, int(it.unique_id), None)


def pf_advance_packed(ent, lines, step_units, item="iron-plate", uid_ref=None):
    """Advance packed items on `lines` by `step_units` (1/256 tile) matching Factorio belt step."""
    if uid_ref is None:
        uid_ref = [68000]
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
# 1. Switch registration, default `shadow`, and `bs counts`
# =============================================================================================
fresh_world()
opts_mod = g.package.loaded["scripts.belt_sim_options"]
check(opts_mod.OPTIONS["pflow"] == "on", f"pflow defaults to 'on': got {opts_mod.OPTIONS['pflow']}")
check(int(opts_mod.OPTIONS["pflow_verify"]) == 36, f"pflow_verify defaults to 36: got {opts_mod.OPTIONS['pflow_verify']}")
check("pflow" in list(opts_mod.OPTION_ORDER.values()), "pflow included in OPTION_ORDER")
for val in ("off", "shadow", "on", "default"):
    res = pf_opt(f"pflow {val}")
    check("belt simulation switches:" in str(res[1]), f"/f3d-bs pflow {val} accepted")
bad_res = pf_opt("pflow bogus")
check("off, on, shadow or default" in str(bad_res[1]), f"/f3d-bs pflow bogus rejected cleanly: {bad_res[1]}")
pf_opt("pflow default")
counts_str = str(pf_opt("counts")[1])
for req_c in ("pf_shadow_checked=", "pf_shadow_mismatch=", "pf_skipped="):
    check(req_c in counts_str, f"/f3d-bs counts reports {req_c}: {counts_str}")


# =============================================================================================
# 2. `pflow = "shadow"` across steady flow, priority, filter, backup/unblock, build/rotate/remove
# =============================================================================================
pf_init_world()
sp_flow = spawn("splitter", PF_X, PF_Y, force="player", direction=4, lines=8)
sp_prio = spawn("splitter", PF_X + 4, PF_Y, force="player", direction=4, lines=8)
sp_flt = spawn("splitter", PF_X + 8, PF_Y, force="player", direction=4, lines=8)
sp_lane = spawn("lane-splitter", PF_X + 12, PF_Y, force="player", direction=4)
for ent in (sp_flow, sp_prio, sp_flt, sp_lane):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))


def run_shadow_or_off_scenario(mode):
    # Reset entities to identical deterministic items & configurations on the same world.
    for e, ls in ((sp_flow, range(1, 9)), (sp_prio, range(1, 9)), (sp_flt, range(1, 9)), (sp_lane, range(1, 5))):
        pf_clear_ent(e, ls)
    sp_prio.splitter_input_priority = "left"
    sp_prio.splitter_output_priority = "none"
    sp_flt.splitter_output_priority = "left"
    sp_flt.splitter_filter = lua.table_from({"name": "iron-plate"})
    sp_flt.direction = 4
    # The settings above are written with no event, so drop circuit_ev_034's cached settings signatures too (they
    # outlive belt_sim.reset()): else the next scenario's priority paste matches the last one's and is a no-op.
    for e in (sp_flow, sp_prio, sp_flt, sp_lane):
        g.package.loaded["scripts.change_detect"].forget_settings_sig(e.unit_number)
    uid_ref = [67100]
    uid_ref[0] = pf_populate_packed(sp_flow, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.125, uid_ref[0])
    uid_ref[0] = pf_populate_packed(sp_prio, (1, 3, 5, 7), "iron-plate", 0.0, uid_ref[0])
    uid_ref[0] = pf_populate_packed(sp_prio, (2, 4, 6, 8), "iron-plate", 0.0, uid_ref[0])
    uid_ref[0] = pf_populate_packed(sp_flt, (1, 5), "iron-plate", 0.0625, uid_ref[0])
    uid_ref[0] = pf_populate_packed(sp_lane, (1, 2, 3, 4), "iron-plate", 0.0, uid_ref[0])

    t0 = pf_reset_client(mode)
    c0 = pf_counts()
    bs_out = []

    # Phase 1: 8 updates (48 ticks) of steady packed flow.
    for _ in range(8):
        bs_out.extend(pf_extract_bs(pf_step(6)))
        pf_advance_packed(sp_flow, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_ref)
        pf_advance_packed(sp_prio, (1, 5), 48, "iron-plate", uid_ref)
        pf_advance_packed(sp_flt, (1, 5), 48, "iron-plate", uid_ref)
        pf_advance_packed(sp_lane, (1, 2, 3, 4), 64, "iron-plate", uid_ref)

    # Phase 2: Backing up sp_flow (mid-interval partial move 16 -> stop -> ST_JAM) for 8 updates (48 ticks).
    pf_advance_packed(sp_flow, (1, 2, 3, 4, 5, 6, 7, 8), 16, "iron-plate", uid_ref)
    for _ in range(8):
        bs_out.extend(pf_extract_bs(pf_step(6)))

    # Phase 3: Unblocking sp_flow (resume packed flow) for 6 updates (36 ticks).
    for _ in range(6):
        pf_advance_packed(sp_flow, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_ref)
        bs_out.extend(pf_extract_bs(pf_step(6)))

    # Phase 4: Configure priority & rotate splitter (skip spawning new unit_number so off vs shadow payloads stay 1:1).
    sp_prio.splitter_output_priority = "right"
    F["raise"]("on_entity_settings_pasted", lua.table_from({"source": sp_prio, "destination": sp_prio}))
    bs_out.extend(pf_extract_bs(pf_step(6)))

    sp_flt.direction = 8
    F["raise"]("on_player_rotated_entity", lua.table_from({"entity": sp_flt, "previous_direction": 4}))
    bs_out.extend(pf_extract_bs(pf_step(6)))

    c1 = pf_counts()
    delta = {k: c1[k] - c0[k] for k in c1}
    has_pflow_tbl = bool(lua.eval("function() return storage.f3d.bs and storage.f3d.bs.pflow ~= nil end")())
    return delta, pf_norm_bs(bs_out, t0), has_pflow_tbl


off_delta, off_bs, off_has_tbl = run_shadow_or_off_scenario("off")
sh_delta, sh_bs, sh_has_tbl = run_shadow_or_off_scenario("shadow")

check(not off_has_tbl and off_delta["pf_shadow_checked"] == 0 and off_delta["pf_skipped"] == 0,
      f"pflow=off keeps b.pflow nil and bypasses completely: {off_delta}")
check(sh_has_tbl and sh_delta["pf_shadow_checked"] > 20,
      f"pflow=shadow checks steady packed splitters: pf_shadow_checked={sh_delta['pf_shadow_checked']}")
check(sh_delta["pf_shadow_mismatch"] == 0,
      f"pflow=shadow has ZERO mismatches across flow/prio/filter/backup/unblock/build/rotate/remove: {sh_delta}")
check(sh_delta["pf_shadow_jammed"] >= 2 and sh_delta["pf_shadow_unblocked"] >= 2,
      f"pflow=shadow observed backup & unblock transitions cleanly: {sh_delta}")
check(sh_delta["pf_skipped"] == 0, f"pflow=shadow never skips any read: pf_skipped={sh_delta['pf_skipped']}")
check(sh_bs == off_bs,
      f"pflow=shadow emits bit-for-bit identical bs packets vs pflow=off ({len(sh_bs)} vs {len(off_bs)} payloads)")

# Also test build/remove of adjacent belt and splitter removal in shadow mode: invalidates & clears with 0 mismatches.
sp_rm = spawn("splitter", PF_X + 16, PF_Y, force="player", direction=4, lines=8)
pf_populate_packed(sp_rm, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, 67400)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_rm}))
u_rm = int(sp_rm.unit_number)
pf_step(24)
mm_pre_rm = pf_counts()["pf_shadow_mismatch"]
adj_rm = spawn("transport-belt", PF_X + 17, PF_Y, force="player", direction=4)
F.link_belts(sp_rm, adj_rm)
F["raise"]("script_raised_built", lua.table_from({"entity": adj_rm}))
pf_step(6)
F["raise"]("script_raised_destroy", lua.table_from({"entity": adj_rm}))
adj_rm.destroy()
pf_step(6)
F["raise"]("script_raised_destroy", lua.table_from({"entity": sp_rm}))
sp_rm.destroy()
pf_step(6)
rm_gone = bool(lua.eval("function(u) local pf = storage.f3d.bs.pflow; return pf[u*2] == nil and pf[u*2+1] == nil end")(u_rm))
check(rm_gone and pf_counts()["pf_shadow_mismatch"] == mm_pre_rm,
      f"pflow=shadow handles adjacent build/remove & clears b.pflow on splitter removal with 0 mismatches: gone={rm_gone}")


# =============================================================================================
# 2a. pflow_lean: a side with a loose lane is left at that lane: what is sent and when a jam is learnt stay the same.
# =============================================================================================
def pf_lean_scene(lean):
    pf_opt("pflow_lean " + lean)
    pf_clear_ent(sp_flow, range(1, 9))
    for e, ls in ((sp_prio, range(1, 9)), (sp_flt, range(1, 9)), (sp_lane, range(1, 5))):
        pf_clear_ent(e, ls)
    t0 = pf_reset_client("on")
    c0 = pf_counts()
    out = []
    for n in range(40):
        # (One item a lane, at a place that changes with every update: loose.)
        pf_clear_ent(sp_flow, range(1, 9))
        for li in range(1, 9):
            F.put_on_belt(sp_flow, li, "iron-plate", ((n * 13 + li * 5) % 40) / 256, 67600 + n * 8 + li)
        out.extend(pf_extract_bs(pf_step(6)))
    c1 = pf_counts()
    pf_clear_ent(sp_flow, range(1, 9))
    pf_populate_packed(sp_flow, range(1, 9), "iron-plate", 0.0, 68200)
    jam_after = None
    for n in range(30):
        out.extend(pf_extract_bs(pf_step(6)))
        if jam_after is None and pf_counts()["pf_learned_jam"] > c1["pf_learned_jam"]:
            jam_after = n
    return pf_norm_bs(out, t0), c1["pf_rested"] - c0["pf_rested"], jam_after


# (dc_lean: the same payloads and the same counts of the game's reads, the tick's cache answering in one step.)
dcl = {}
for dcl_v in ("off", "on"):
    pf_opt("dc_lean " + dcl_v)
    dcl_c = g.package.loaded["scripts.belt_sim"].counts
    dcl_k = ("det_dc_req", "det_dc_api", "det_dc_lanes", "det_dc_reused", "tick_dc_hits")
    dcl_0 = [int(dcl_c[k] or 0) for k in dcl_k]
    dcl_out = run_shadow_or_off_scenario("on")
    dcl[dcl_v] = (dcl_out[1], dcl_out[0], [int(dcl_c[k] or 0) - v for k, v in zip(dcl_k, dcl_0)])
pf_opt("dc_lean default")
check(len(dcl["on"][0]) > 10 and dcl["on"][0] == dcl["off"][0], f"dc_lean: the same bs payloads ({len(dcl['on'][0])} vs {len(dcl['off'][0])})")
check(dcl["on"][1] == dcl["off"][1] and dcl["on"][2][1:3] == dcl["off"][2][1:3], f"dc_lean: the same lanes read from the game ({dcl['on'][2]} vs {dcl['off'][2]})")



# (kind_lean: kind and quality of a lane's items from one call without game objects. The same payloads with lanes of one
#  kind, of two, with an item of another quality at the front, in the middle and at the end, stacks, spoiling items, one item.)
def pf_kind_scene(v):
    qusp = []
    pf_opt("kind_lean " + v)
    for e, ls in ((sp_flow, range(1, 9)), (sp_prio, range(1, 9)), (sp_flt, range(1, 9)), (sp_lane, range(1, 5))):
        pf_clear_ent(e, ls)
    t0 = pf_reset_client("on")
    k0 = int(g.package.loaded["scripts.belt_sim"].counts.kl_lanes or 0)
    out = []
    for n in range(12):
        # (Loose, then packed and standing for some updates, then loose again: full reads and the checks of standing lanes.)
        if n < 4 or n > 9:
            pf_clear_ent(sp_flow, range(1, 9))
            d = (n % 3) * 5
            at = [(d + 64 * k) / 256 for k in range(2)]
            uid = 69000 + n * 40
            two = [("iron-plate", None, 1), ("iron-plate", None, 1)]
            lanes = {1: two, 2: [("iron-plate", None, 1), ("copper-plate", None, 1)], 3: [("iron-plate", "rare", 1), ("iron-plate", None, 1)],
                     4: [("iron-plate", None, 1), ("iron-plate", "rare", 1)], 5: [("iron-plate", None, 4), ("iron-plate", None, 4)],
                     6: [("iron-plate", None, 3), ("iron-plate", None, 1)], 7: [("yumako", None, 1), ("yumako", None, 1)], 8: [("iron-plate", "rare", 1)]}
            for li, its in lanes.items():
                for k, (name, q, cnt) in enumerate(its):
                    uid += 1
                    F.put_on_belt(sp_flow, li, name, at[k], uid, 0.5 if name == "yumako" else None, q, cnt, 90000 if name == "yumako" else None)
        msgs = list(pf_step(6))
        qusp.extend((k, to_py(m.get(k))) for m in of_type(msgs, "bs") for k in ("qu", "sp") if m.get(k))
        out.extend(pf_extract_bs(msgs))
    return pf_norm_bs(out, t0) + [x for x in qusp if len(x[1])], int(g.package.loaded["scripts.belt_sim"].counts.kl_lanes or 0) - k0


kl_off, kl_on = pf_kind_scene("off"), pf_kind_scene("on")
pf_opt("kind_lean default")
pf_clear_ent(sp_flow, range(1, 9))
kl_diff = [(k, a, b) for k, (a, b) in enumerate(zip(kl_on[0], kl_off[0])) if a != b]
check(len(kl_on[0]) >= 8 and kl_on[0] == kl_off[0], f"kind_lean: the same bs payloads ({len(kl_on[0])} vs {len(kl_off[0])}); first difference {repr(kl_diff[:1])[:900]}")
check("rare" in repr(kl_on[0]) and "'sp'" in repr(kl_on[0]) and kl_on[1] > 20 and kl_off[1] == 0, f"kind_lean: quality is among them, the one call was used ({kl_on[1]}, off {kl_off[1]})")

# (hand_keep: what an inserter holds, asked of the stack kept from the last read, is what a new read says; one made anew.)
hk_h = lua.eval("""function(f) local seen = {}
  local function find(fn, d) for k = 1, 250 do local n, v = debug.getupvalue(fn, k) if not n then break end
    if n == "H" and type(v) == "table" and v.actor_value then return v end
    if type(v) == "function" and d < 3 and not seen[v] then seen[v] = true local r = find(v, d + 1) if r then return r end end end end
  return find(f, 0) end""")(g.package.loaded["scripts.belt_sim"].tick)
hk_e = spawn("inserter", PF_X + 30, PF_Y + 9, force="player", direction=0)
hk_a = lua.table_from({1: hk_e, 2: 1, 3: 2, 4: False})
hk_got = {}
for hk_v in ("off", "on"):
    pf_opt("hand_keep " + hk_v)
    hk_n0 = int(g.package.loaded["scripts.belt_sim"].counts.hand_new or 0)
    hk_got[hk_v] = []
    for name, cnt in ((None, None), ("iron-plate", 1), ("iron-plate", 3), ("copper-plate", 2), (None, None), ("iron-plate", 1)):
        F.set_hand(hk_e, PF_X + 30, PF_Y + 9, name, cnt)
        hk_got[hk_v].append(hk_h.actor_value(hk_a)[0])
    hk_got[hk_v].append(int(g.package.loaded["scripts.belt_sim"].counts.hand_new or 0) - hk_n0)
check(hk_got["off"] == [0, 1, 3, 2, 0, 1, 0] and hk_got["on"] == [0, 1, 3, 2, 0, 1, 1], f"hand_keep: the same counts, the hand fetched once ({hk_got})")
hk_e.destroy()
hk_n0 = int(g.package.loaded["scripts.belt_sim"].counts.hand_new or 0)
hk_h.actor_value(hk_a)
check(int(g.package.loaded["scripts.belt_sim"].counts.hand_new or 0) == hk_n0 + 1, "hand_keep: the kept hand isn't trusted once its inserter is gone")
pf_opt("hand_keep default")

lean_off_bs, lean_off_n, lean_off_jam = pf_lean_scene("off")
lean_on_bs, lean_on_n, lean_on_jam = pf_lean_scene("on")
pf_opt("pflow_lean default")
check(lean_off_n == 0 and lean_on_n >= 20, f"pflow_lean: a loose side is left early ({lean_off_n} -> {lean_on_n} updates of 80)")
check(len(lean_off_bs) > 20 and lean_on_bs == lean_off_bs, f"pflow_lean: the same bs payloads ({len(lean_on_bs)} vs {len(lean_off_bs)})")
check(lean_off_jam is not None and lean_on_jam == lean_off_jam,
      f"pflow_lean: a jam learnt at the same update ( {lean_off_jam} vs {lean_on_jam})")


# =============================================================================================
# 2b. Negative / fault-injection test: genuine phase mismatch increments `pf_shadow_mismatch`
# =============================================================================================
pf_init_world()
pf_reset_client("shadow")
sp_bad = spawn("splitter", PF_X, PF_Y + 8, force="player", direction=4, lines=8)
uid_bad = [67500]
uid_bad[0] = pf_populate_packed(sp_bad, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, uid_bad[0])
F["raise"]("script_raised_built", lua.table_from({"entity": sp_bad}))
for _ in range(4):
    pf_advance_packed(sp_bad, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_bad)
    pf_step(6)
mm0 = pf_counts()
# Inject wrong phase while still flowing (two consecutive updates moving 16 instead of 48 -> still moving, not jammed!)
pf_advance_packed(sp_bad, (1, 2, 3, 4, 5, 6, 7, 8), 16, "iron-plate", uid_bad)
pf_step(6)
pf_advance_packed(sp_bad, (1, 2, 3, 4, 5, 6, 7, 8), 16, "iron-plate", uid_bad)
pf_step(6)
mm1 = pf_counts()
check(mm1["pf_shadow_mismatch"] - mm0["pf_shadow_mismatch"] >= 1
      and mm1["pf_mm_phase"] - mm0["pf_mm_phase"] >= 1,
      f"pflow=shadow fault-injection detects real phase mismatch: delta_mm={mm1['pf_shadow_mismatch'] - mm0['pf_shadow_mismatch']}, "
      f"delta_phase={mm1['pf_mm_phase'] - mm0['pf_mm_phase']}")


# =============================================================================================
# 3. `pflow = "on"` skipping, bit-for-bit JAM parity, FLOW position parity, and invalidations
# =============================================================================================
pf_init_world()
sp_jam = spawn("splitter", PF_X, PF_Y + 16, force="player", direction=4, lines=8)
pf_populate_packed(sp_jam, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, 67700)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_jam}))


def run_jam_parity(mode):
    t0 = pf_reset_client(mode, verify_ticks=24)
    # Warm up until ST_JAM is learned (4 updates = 24 ticks).
    pf_step(24)
    F.take_sent()
    c0 = pf_counts()
    pkts = []
    # Run 60 ticks (10 updates): pflow=on skips 24-tick intervals with bit-for-bit identical bs!
    for _ in range(10):
        pkts.extend(pf_extract_bs(pf_step(6)))
    c1 = pf_counts()
    return {k: c1[k] - c0[k] for k in c1}, pf_norm_bs(pkts, t0)


jam_off_c, jam_off_bs = run_jam_parity("off")
jam_on_c, jam_on_bs = run_jam_parity("on")
check(jam_on_c["pf_skipped"] > 0 and jam_on_c["pf_jam_skipped"] > 0
      and jam_on_c["pf_verify_checks"] > 0 and jam_on_c["pf_verify_ok"] > 0,
      f"pflow=on skips jammed splitter visits and re-verifies periodically: {jam_on_c}")
check(jam_on_c["checked"] < jam_off_c["checked"],
      f"pflow=on reduces checked count on jammed splitter: {jam_off_c['checked']} -> {jam_on_c['checked']}")
check(jam_on_bs == jam_off_bs,
      f"pflow=on produces bit-for-bit identical bs output vs pflow=off on steady jammed splitter "
      f"({len(jam_on_bs)} vs {len(jam_off_bs)} payloads)")


pf_init_world()
sp_fl = spawn("splitter", PF_X, PF_Y + 24, force="player", direction=4, lines=8)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_fl}))


def run_flow_parity(mode):
    pf_clear_ent(sp_fl, range(1, 9))
    uid_ref = [67900]
    uid_ref[0] = pf_populate_packed(sp_fl, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.125, uid_ref[0])
    pf_reset_client(mode, verify_ticks=24)
    for _ in range(4):
        pf_advance_packed(sp_fl, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_ref)
        pf_step(6)
    c0 = pf_counts()
    snaps = []
    hold_overlap = False
    u = int(sp_fl.unit_number)
    for _ in range(12):
        pf_advance_packed(sp_fl, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_ref)
        pf_step(6)
        snap = lua.eval("""function(u)
          local b = storage.f3d.bs
          local out = {}
          for i = 1, 8 do
            local lr = b.lanes[u * 8 + i]
            out[i] = lr and { lr[1], lr[2], lr[3], lr[4] } or {}
          end
          local sx0 = b.sxp and b.sxp[u * 2]
          local sx1 = b.sxp and b.sxp[u * 2 + 1]
          local r = b.belts[u]
          local held = (sx0 ~= nil and ((sx0[1] or 0) ~= 0 or (sx0[2] or 0) ~= 0))
                    or (sx1 ~= nil and ((sx1[1] or 0) ~= 0 or (sx1[2] or 0) ~= 0))
                    or (r and (r.sh0 or r.sh1)) or false
          return { lanes = out, held = held }
        end""")(u)
        snaps.append([[int(x) for x in to_py(snap["lanes"][i])] for i in range(1, 9)])
        if mode == "on" and bool(snap["held"]):
            hold_overlap = True
    c1 = pf_counts()
    # Test instant invalidation + full read on occupancy break within max verify interval + p=6 bs flush (<= 108 ticks).
    F.move_on_belt(sp_fl, 5, int(sp_fl.get_transport_line(5).get_detailed_contents()[1].unique_id), None)
    inv_msgs = pf_step(108)
    inv_sl = [k for m in pf_extract_bs(inv_msgs) for k in m.get("sl", [])]
    c2 = pf_counts()
    return {k: c1[k] - c0[k] for k in c1}, snaps, hold_overlap, inv_sl, c2["pf_invalidations"] - c1["pf_invalidations"]


flow_off_c, flow_off_snaps, _, _, _ = run_flow_parity("off")
flow_on_c, flow_on_snaps, flow_hold_overlap, flow_inv_sl, flow_inv_delta = run_flow_parity("on")
check(flow_on_c["pf_skipped"] > 0 and flow_on_c["pf_flow_skipped"] > 0
      and flow_on_c["pf_verify_checks"] > 0 and flow_on_c["pf_verify_ok"] > 0,
      f"pflow=on skips flowing packed splitter visits & verifies cleanly: {flow_on_c}")
check(not flow_hold_overlap, "pflow=on releases all sxp/sh holds before sleeping ST_FLOW")
check(flow_on_c["read"] < flow_off_c["read"] and flow_on_c["checked"] < flow_off_c["checked"],
      f"pflow=on cuts lane reads/checks on steady packed flow: read {flow_off_c['read']} -> {flow_on_c['read']}, "
      f"checked {flow_off_c['checked']} -> {flow_on_c['checked']}")
check(flow_on_snaps == flow_off_snaps,
      f"pflow=on maintains exact item counts/positions/totals vs pflow=off across all 12 updates")
check(flow_inv_delta >= 1 and len(flow_inv_sl) > 0,
      f"pflow=on invalidates immediately on occupancy break and emits full sl recovery (inv={flow_inv_delta})")


# =============================================================================================
# 3b. Live Nauvis pflow=shadow mismatch edge-case regressions (phase, jam_in, gap -> 0 mismatches)
# =============================================================================================
pf_init_world()
pf_reset_client("shadow")

# Edge case 1 (phase): 2-to-2 flowing splitter where ONE output jams while other continues & inputs slow,
# plus momentary 1-interval stall followed by clean rate-matched resumption.
sp_p1 = spawn("splitter", PF_X, PF_Y + 40, force="player", direction=4, lines=8)
uid_p1 = [67800]
uid_p1[0] = pf_populate_packed(sp_p1, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, uid_p1[0])
F["raise"]("script_raised_built", lua.table_from({"entity": sp_p1}))
c_edge0 = pf_counts()
for _ in range(4):
    pf_advance_packed(sp_p1, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_p1)
    pf_step(6)
# One output (line 7) jams while line 5 keeps flowing at 48 and inputs slow to 24 (partial jam -> 0 pf_mm_phase).
pf_advance_packed(sp_p1, (1, 3), 24, "iron-plate", uid_p1)
pf_advance_packed(sp_p1, (5,), 48, "iron-plate", uid_p1)
pf_advance_packed(sp_p1, (2, 4, 6, 8), 48, "iron-plate", uid_p1)
pf_step(6)
pf_advance_packed(sp_p1, (1, 3), 24, "iron-plate", uid_p1)
pf_advance_packed(sp_p1, (5,), 48, "iron-plate", uid_p1)
pf_advance_packed(sp_p1, (2, 4, 6, 8), 48, "iron-plate", uid_p1)
pf_step(6)

# Momentary stall on side 1 (moved 24 instead of 48) followed by exact rate=48 resumption -> pf_shadow_unblocked, NOT pf_mm_phase!
for _ in range(4):
    pf_advance_packed(sp_p1, (2, 4, 6, 8), 48, "iron-plate", uid_p1)
    pf_step(6)
pf_advance_packed(sp_p1, (2, 4, 6, 8), 24, "iron-plate", uid_p1)
pf_step(6)
pf_advance_packed(sp_p1, (2, 4, 6, 8), 48, "iron-plate", uid_p1)
pf_step(6)

# Edge case 2 (jam_in): (a) priority ST_FLOW where standing input i1 wakes up; (b) ST_JAM where empty secondary input receives item.
sp_ji1 = spawn("splitter", PF_X + 4, PF_Y + 40, force="player", direction=4, lines=8)
sp_ji1.splitter_input_priority = "left"
uid_ji1 = [67850]
uid_ji1[0] = pf_populate_packed(sp_ji1, (1, 3, 5, 7), "iron-plate", 0.0, uid_ji1[0])
F["raise"]("script_raised_built", lua.table_from({"entity": sp_ji1}))
for _ in range(4):
    pf_advance_packed(sp_ji1, (1, 5), 48, "iron-plate", uid_ji1)
    pf_step(6)
# Secondary input (3) unblocks and advances while primary (1) + output (5) flow.
pf_advance_packed(sp_ji1, (1, 3, 5), 48, "iron-plate", uid_ji1)
pf_step(6)

sp_ji2 = spawn("splitter", PF_X + 8, PF_Y + 40, force="player", direction=4, lines=8)
pf_populate_packed(sp_ji2, (1, 5, 7), "iron-plate", 0.0, 67890)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_ji2}))
pf_step(24)  # locks ST_JAM on side 0 with input 3 empty
F.put_on_belt(sp_ji2, 3, "iron-plate", 0.25, 67899)  # upstream item arrives on empty secondary input while outputs stay jammed
pf_step(6)

# Edge case 3 (gap): (a) len=128 output wrapping to p1=64 (n=1); (b) ST_FLOW upstream supply draining cleanly (n=0).
sp_gap = spawn("splitter", PF_X + 12, PF_Y + 40, force="player", direction=4, lines=8)
uid_gap = [67920]
uid_gap[0] = pf_populate_packed(sp_gap, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, uid_gap[0])
F["raise"]("script_raised_built", lua.table_from({"entity": sp_gap}))
for _ in range(4):
    pf_advance_packed(sp_gap, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", uid_gap)
    pf_step(6)
# Shift output 5 so front item lands at exact 0.25 (64/256) leaving 1 item on 0.5-tile output line, then drain input 1 cleanly.
pf_clear_ent(sp_gap, (5,))
F.put_on_belt(sp_gap, 5, "iron-plate", 0.25, 67991)
pf_advance_packed(sp_gap, (1, 3, 7), 48, "iron-plate", uid_gap)
pf_step(6)
pf_clear_ent(sp_gap, (1,))
pf_step(6)

c_edge1 = pf_counts()
edge_mm = {k: c_edge1[k] - c_edge0[k] for k in ("pf_shadow_mismatch", "pf_mm_phase", "pf_mm_jam_in", "pf_mm_gap")}
check(edge_mm["pf_shadow_mismatch"] == 0 and edge_mm["pf_mm_phase"] == 0
      and edge_mm["pf_mm_jam_in"] == 0 and edge_mm["pf_mm_gap"] == 0,
      f"pflow=shadow live mismatch edge cases (partial jam, stall-resume, priority wake, jam fill, len=128 gap, drain) have 0 mismatches: {edge_mm}")


# =============================================================================================
# 4. Two-peer `F_flatten(storage)` determinism across `pflow=shadow` and `pflow=on`
# =============================================================================================
fresh_world()
pf_raw_next, pf_raw_pairs = g.next, g.pairs
pf_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(pf_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
pf_control = str(MOD / "control.lua")
pf_pa = g.F_load_peer(pf_control)
pf_handlers0 = F.handlers
F.handlers = pf_pa.handlers
pf_pa.on_load()
pf_mp_was = F.multiplayer
F.multiplayer = True

pf_opt("pflow shadow")
pf_opt("pflow_verify 18")
send({**PF_HELLO, "w": 0})
tick(1)
send({**PF_HELLO, "w": 1})
send({"t": "focus", "x": fixed(PF_X), "y": fixed(PF_Y), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

det_sp = spawn("splitter", PF_X, PF_Y + 32, force="player", direction=4, lines=8)
det_uid = [69000]
det_uid[0] = pf_populate_packed(det_sp, (1, 2, 3, 4, 5, 6, 7, 8), "iron-plate", 0.0, det_uid[0])
F["raise"]("script_raised_built", lua.table_from({"entity": det_sp}))
tick(12)
F.take_sent()

pf_pb = g.F_load_peer(pf_control)
pf_pa.storage = g.storage
pf_pb.storage = g.F_deep_copy(g.storage)
pf_pb.on_load()


def pf_both(fn):
    for peer in (pf_pa, pf_pb):
        g.storage = peer.storage
        fn()
        peer.storage = g.storage
    g.storage = pf_pa.storage


det_ok = True
for step in range(96):
    if step % 6 == 5:
        pf_advance_packed(det_sp, (1, 2, 3, 4, 5, 6, 7, 8), 48, "iron-plate", det_uid)
    if step == 36:
        pf_both(lambda: pf_opt("pflow on"))
    if step == 72:
        g.F_two_packet(pf_pa, pf_pb, json.dumps({"t": "bre", "l": [int(det_sp.unit_number) * 8 + 5]}), CLIENT_PORT)
    g.F_two_tick(pf_pa, pf_pb)
    if g.F_flatten(pf_pa.storage) != g.F_flatten(pf_pb.storage):
        det_ok = False
        check(False, f"67_pflow two-peer storage diverged at step {step}")
        break
    F.take_sent()

check(det_ok and g.F_flatten(pf_pa.storage) == g.F_flatten(pf_pb.storage),
      "pflow two-peer F_flatten(storage) stays identical across shadow -> on -> bre")

F.handlers = pf_handlers0
g.next, g.pairs = pf_raw_next, pf_raw_pairs
F.on_load()
g.package.loaded["scripts.belt_sim"].reset()
pf_opt("pflow default")
pf_opt("pflow_verify default")
pf_opt("det_split default")
tick(2)
F.multiplayer = pf_mp_was
F.take_sent()
