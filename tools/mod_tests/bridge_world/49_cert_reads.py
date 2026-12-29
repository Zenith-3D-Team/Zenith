# Certainty-scored verification reads (`/f3d-bs cert_reads`, belt_sim_cert.lua, client `hello` cr=1, `wb.cr`).
# Covers:
#   1. Plain-client isolation (cr=1 vs plain peer; cert_reads off reverts cleanly + clears b.cert)
#   2. Scoring & coverage (load_belt init 150, group.formed absorb <= 250 keeping earliest dirty_t,
#      cov=1 with sp/hp/sq/spl -> > cert_high, cov=0 <= 650 on uncovered/circuit, <= 400 on leads_in)
#   3. Drops (built_now <= 150, configure_listeners -> 50 on splitter + downstream, bre/gre latency +
#      fail_streak -> gr dispatch, soft drops -300 floor 100)
#   4. Scheduler (blind pc/reread/tail/settle/beat_of suppressed, lowest band first, spare-budget
#      non-starvation, gov.p >= cert_p suppression -> cert_gov_skip, hard ceiling cert_ceil <= 4/tick)
#   5. Cleanup (drop_belt, group.dissolve, M.drop, M.reset), wb.cr protocol validation, /f3d-bs cert,
#      and F_flatten two-peer determinism.

CR_X, CR_Y = 7200.5, 7200.5
CR_HELLO = {"t": "hello", "v": 1, "sid": "cert-test", "w": 0, "b": 1, "bin": 8,
            "bl": 1, "bs": 1, "lg": 1, "gs": 1, "gr": 1, "ie": 1, "cr": 1}
CR_PLAIN = {"t": "hello", "v": 1, "sid": "cert-plain", "w": 0, "b": 1, "bin": 8,
            "bl": 1, "bs": 1, "lg": 1, "gs": 1, "gr": 1, "ie": 1}


def cr_opt(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def cr_inspect(fn_body, *args):
    return lua.eval(f"function(...) local a1, a2, a3 = ...; local bs = storage.f3d and storage.f3d.bs; {fn_body} end")(*args)


def cr_sub_sid(u):
    return int(cr_inspect(
        "local g = bs.grp; local id = g and g.gid and g.gid[a1 * 8 + 1]; "
        "if id and bs.cert.sub[id] then return id end; return -a1",
        int(u),
    ))


def cr_wb_from(msgs):
    return [m for m in msgs if m.get("t") == "wb"]


def cr_setup_plain_and_cr(cert_on, mp=False):
    fresh_world()
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
    cr_opt("grp on")
    cr_opt("grp_sum on")
    cr_opt("grp_read on")
    cr_opt("cert_reads " + ("on" if cert_on else "off"))
    cr_opt("cert_confirm 6")
    cr_opt("cert_ceil 900")
    cr_opt("cert_high 850")
    cr_opt("cert_p 6")
    cr_opt("cert_reserve 40")
    send({**CR_HELLO, "w": 0})
    tick(1)
    send({**CR_HELLO, "w": 1})
    send({"t": "focus", "x": fixed(CR_X), "y": fixed(CR_Y), "r": 48})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    if mp:
        F.multiplayer = True
        send({**CR_PLAIN, "w": 0}, port=CLIENT_PORT + 49)
        tick(1)
        send({**CR_PLAIN, "w": 1}, port=CLIENT_PORT + 49)
        send({"t": "focus", "x": fixed(CR_X + 2), "y": fixed(CR_Y + 2), "r": 48}, port=CLIENT_PORT + 49)
        send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=CLIENT_PORT + 49)
    tick(6)
    F.take_sent()


def cr_run_ticks(n, hello_a=CR_HELLO, hello_b=None, port_b=CLIENT_PORT + 49):
    msgs_a, msgs_b = [], []
    for _ in range(n):
        now = int(g.game.tick) + 1
        if now % 60 == 0:
            send({**hello_a, "w": 1})
            if hello_b is not None:
                send({**hello_b, "w": 1}, port=port_b)
        tick(1)
        for item in F.take_sent().values():
            p, data = int(item[1]), sent_data(item)
            for msg in protocol.split_datagram(data):
                for prob in protocol.problems(msg):
                    check(False, f"49_cert_reads protocol problem ({p}): {prob}")
                if p == port_b:
                    msgs_b.append(msg)
                else:
                    msgs_a.append(msg)
    return msgs_a, msgs_b


# 1. Plain-client isolation & toggle revert.
mp_was = F.multiplayer
cr_setup_plain_and_cr(False, mp=False)
belts_1 = [spawn("transport-belt", CR_X + i, CR_Y, force="player", direction=2) for i in range(4)]
for b in belts_1:
    F["raise"]("on_built_entity", lua.table_from({"entity": b}))
F.put_on_belt(belts_1[0], 1, "iron-plate", 0.5, 1)
ma_off, _ = cr_run_ticks(80)
check(cr_inspect("return bs ~= nil and bs.cert == nil"), "cert_reads off: b.cert stays nil even with cr=1")
check(all("cr" not in m for m in cr_wb_from(ma_off)), "cert_reads off: wb has no cr")

cr_setup_plain_and_cr(True, mp=True)
belts_2 = [spawn("transport-belt", CR_X + i, CR_Y, force="player", direction=2) for i in range(4)]
for b in belts_2:
    F["raise"]("on_built_entity", lua.table_from({"entity": b}))
F.put_on_belt(belts_2[0], 1, "iron-plate", 0.5, 2)
ma_mp, mb_mp = cr_run_ticks(130, hello_a=CR_HELLO, hello_b=CR_PLAIN)
wb_a = cr_wb_from(ma_mp)
wb_b = cr_wb_from(mb_mp)
check(len(wb_a) >= 1 and all("cr" in m for m in wb_a), f"cert_reads on: cr=1 client gets wb.cr ({len(wb_a)})")
check(len(wb_b) >= 1 and all("cr" not in m for m in wb_b), f"cert_reads on: plain peer gets NO wb.cr ({wb_b[:2]})")
bs_mod = g.package.loaded["scripts.belt_sim"]
check(int(bs_mod.counts["cert_pc_skip"] or 0) > 0, f"cert_reads on: blind pc queue skipped ({bs_mod.counts['cert_pc_skip']})")

# Plain peer b.cert is nil while cr peer has populated cert state.
plain_cert_nil = cr_inspect(
    "local s = package.loaded['scripts.session']; "
    "local c2 = nil; "
    "s.each_client(function() if storage.f3d.client.port == a1 then c2 = (storage.f3d.bs.cert == nil) end end); "
    "return c2", CLIENT_PORT + 49
)
check(plain_cert_nil is True, "cert_reads on: plain client's bs.cert stays nil")

# Revert /f3d-bs cert_reads off cleans b.cert cleanly and omits wb.cr.
cr_opt("cert_reads off")
ma_rev, _ = cr_run_ticks(70, hello_a=CR_HELLO, hello_b=CR_PLAIN)
check(cr_inspect("return bs ~= nil and bs.cert == nil"), "cert_reads off after active: clears b.cert cleanly")
check(all("cr" not in m for m in cr_wb_from(ma_rev[-1:] if ma_rev else [])), "cert_reads off: stops emitting wb.cr")
F.multiplayer = mp_was


# 2. Scoring, group.formed absorb, and coverage (sp/hp/sq/spl vs uncovered/circuit/leads_in).
cr_setup_plain_and_cr(True, mp=False)
bs_mod = g.package.loaded["scripts.belt_sim"]
cr_opt("sched on")
cr_opt("sched_send on")
cr_opt("sched_noread on")
cr_opt("sched_loader on")
cr_opt("hand_puts on")
cr_opt("split_quiet on")
# Connect belt chain feeding a covered group (belts at CR_X..CR_X+3, dir=2 East), plus a belt with circuit,
# plus a splitter, plus an uncovered belt with a non-retired drill.
send({**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1, "w": 1})
chain = [spawn("transport-belt", CR_X + i, CR_Y, force="player", direction=2) for i in range(4)]
for i in range(3):
    F.link_belts(chain[i], chain[i + 1])
for b in chain:
    F["raise"]("on_built_entity", lua.table_from({"entity": b}))
cr_opt("cert_confirm 6")
cr_run_ticks(2, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
scores_init = cr_inspect(
    "local cert = bs.cert; if not cert then return nil end; "
    "local ids = {}; "
    "for u, s in pairs(cert.sub) do ids[u] = {s.score, s.cov, s.dirty_t} end; "
    "return ids"
)
check(scores_init is not None and any(int(k) > 0 for k in scores_init), f"group.formed absorbed into gid > 0: {scores_init}")
for gid in scores_init:
    if int(gid) > 0:
        check(int(scores_init[gid][1]) <= 250, f"group.formed clamps absorbed score <= 250 (got {scores_init[gid][1]})")

# Advance enough ticks for covered chain group to confirm and lift > cert_high (850).
cr_run_ticks(60, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
chain_gid = cr_sub_sid(chain[0].unit_number)
cov_ok = cr_inspect("local s = bs.cert.sub[a1]; return s and {s.score, s.cov, s.dirty_t} or nil", chain_gid)
check(chain_gid > 0 and cov_ok is not None and int(cov_ok[1]) > 850 and int(cov_ok[2]) == 1 and int(cov_ok[3]) == 0,
      f"covered group lifts > cert_high and clears dirty_t: {list(cov_ok.values()) if cov_ok else None}")

# Verify leads_in <= 400 cap and uncovered / circuit <= 650 cap via synthetic leads_in + circuit belt.
lead_belt = spawn("transport-belt", CR_X + 20, CR_Y + 20, force="player", direction=2)
F["raise"]("on_built_entity", lua.table_from({"entity": lead_belt}))
cr_run_ticks(12, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
lead_sid = cr_sub_sid(lead_belt.unit_number)
cr_inspect(
    "local u, sid = a1, a2; bs.iset[u] = true; "
    "bs.cert.sub[sid].score = 800; bs.cert.sub[sid].dirty_t = game.tick; "
    "package.loaded['scripts.belt_sim'].cert.on_built(bs, u)",
    int(lead_belt.unit_number), lead_sid,
)
# Run 40 ticks so step() confirms multiple times and stays capped <= 400 for leads_in!
cr_run_ticks(40, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
lead_sid = cr_sub_sid(lead_belt.unit_number)
lead_res = cr_inspect("local s = bs.cert.sub[a1]; return {s.score, s.cov}", lead_sid)
check(int(lead_res[1]) <= 400 and int(lead_res[2]) == 0, f"leads_in capped <= 400 (got {lead_res})")

# Clear iset and mark circuit control b.cset[u] = true -> cov=0, capped <= 650 (and > 400 possible after checks).
cr_inspect(
    "local u, sid = a1, a2; bs.iset[u] = nil; bs.cset[u] = true; "
    "local s = bs.cert.sub[sid]; s.score = 350; s.dirty_t = game.tick; s.pend_t = nil",
    int(lead_belt.unit_number), lead_sid,
)
cr_run_ticks(40, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
cset_res = cr_inspect("local s = bs.cert.sub[a1]; return {s.score, s.cov}", cr_sub_sid(lead_belt.unit_number))
check(int(cset_res[1]) <= 650 and int(cset_res[2]) == 0, f"circuit control capped <= 650 (got {cset_res})")

# Verify sp (drill), hp (inserter), sq (splitter), spl (loader) coverage predicates explicitly.
mach_cov = spawn("assembling-machine-1", CR_X + 10, CR_Y + 20, force="player")
ins_belt = spawn("transport-belt", CR_X + 10, CR_Y + 23, force="player", direction=2)
ins_cov = spawn("fast-inserter", CR_X + 10, CR_Y + 22, force="player")
ins_cov.pickup_target, ins_cov.drop_target = mach_cov, ins_belt
drill_cov = spawn("electric-mining-drill", CR_X + 14, CR_Y + 22, force="player")
drill_belt = spawn("transport-belt", CR_X + 14, CR_Y + 20, force="player", direction=2)
chest_cov = spawn("wooden-chest", CR_X + 18 - 1.5, CR_Y + 20, force="player")
ldr_cov = spawn("loader", CR_X + 18, CR_Y + 20, force="player", direction=2, type="output")
ldr_belt = spawn("transport-belt", CR_X + 19, CR_Y + 20, force="player", direction=2)
for ent in (mach_cov, ins_belt, ins_cov, drill_cov, drill_belt, chest_cov, ldr_cov, ldr_belt):
    F["raise"]("on_built_entity", lua.table_from({"entity": ent}))
cr_run_ticks(12, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
# Inserter belt covered under hp=1; uncovered when hand_puts off -> cov=0 <= 650.
cr_opt("hand_puts off")
cr_run_ticks(35, hello_a={**CR_HELLO, "sp": 1, "hp": 0, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
ins_uncov = cr_inspect("local s = bs.cert.sub[a1]; return {s.score, s.cov}", cr_sub_sid(ins_belt.unit_number))
check(int(ins_uncov[1]) <= 650 and int(ins_uncov[2]) == 0, f"uncovered inserter belt caps <= 650 (got {ins_uncov})")
cr_opt("hand_puts on")
cr_run_ticks(45, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
ins_recov = cr_inspect("local s = bs.cert.sub[a1]; return {s.score, s.cov}", cr_sub_sid(ins_belt.unit_number))
check(int(ins_recov[2]) == 1 and int(ins_recov[1]) > 850, f"covered inserter (hp=1) reaches cov=1 > cert_high: {ins_recov}")

# Splitter cov=0 while unsettled -> cov=1 once settled via splitq.quiet_side.
sq_cov_sp = spawn("splitter", CR_X + 24, CR_Y + 20, force="player", direction=2, lines=8)
F["raise"]("on_built_entity", lua.table_from({"entity": sq_cov_sp}))
cr_run_ticks(12, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
sp_unc = cr_inspect("local s = bs.cert.sub[a1]; return {s.score, s.cov}", cr_sub_sid(sq_cov_sp.unit_number))
check(int(sp_unc[2]) == 0 and int(sp_unc[1]) <= 650, f"unsettled splitter stays cov=0 <= 650: {sp_unc}")
cr_inspect(
    "local u = a1; local r = bs.belts[u]; "
    "r.sq = {{q=true, n=2, k=0, v=game.tick+500}, {q=true, n=2, k=0, v=game.tick+500}}; "
    "package.loaded['scripts.belt_sim'].cert.on_splitq_settled(bs, u)",
    int(sq_cov_sp.unit_number),
)
cr_run_ticks(30, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
sp_cov = cr_inspect("local s = bs.cert.sub[a1]; return {s.score, s.cov}", cr_sub_sid(sq_cov_sp.unit_number))
check(int(sp_cov[2]) == 1 and int(sp_cov[1]) > 850, f"settled splitter reaches cov=1 > cert_high: {list(sp_cov.values())}")

# bre drops score to 50 and moves subject to band 0; scheduler checks lowest band first under tight budget.
send({"t": "bre", "l": [int(lead_belt.unit_number) * 8 + 1]})
low_sid = cr_sub_sid(lead_belt.unit_number)
bre_res = cr_inspect("local s = bs.cert.sub[a1]; return {s.score, bs.cert.drift, s.band}", low_sid)
check(int(bre_res[1]) == 50 and int(bre_res[2]) >= 1 and int(bre_res[3]) == 0,
      f"bre drops score to 50 (band 0) and records drift: {list(bre_res.values())}")
c0_low = int(cr_inspect("return bs.cert.sub[a1].check_t", low_sid))
cr_opt("cert_units 20")
cr_run_ticks(12, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
c1_low = int(cr_inspect("return bs.cert.sub[a1].check_t", low_sid))
check(c1_low > c0_low, f"spare budget checks lowest certainty band first ({c0_low} -> {c1_low})")
cr_opt("cert_units 60")

# built_now / newly loaded neighbor drops adjacent existing belt <= 150.
adj_belt = spawn("transport-belt", CR_X + 9, CR_Y + 23, force="player", direction=2)
F.link_belts(adj_belt, ins_belt)
ins_sid = cr_sub_sid(ins_belt.unit_number)
pre_adj_sc = int(cr_inspect("return bs.cert.sub[a1].score", ins_sid))
check(pre_adj_sc > 150, f"pre-built_now adjacent belt starts above 150 (got {pre_adj_sc})")
F["raise"]("on_built_entity", lua.table_from({"entity": adj_belt}))
cr_run_ticks(2, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
adj_sc = int(cr_inspect("return bs.cert.sub[a1].score", cr_sub_sid(ins_belt.unit_number)))
check(adj_sc <= 150, f"built_now drops adjacent belt <= 150 (got {adj_sc})")

# 3. Drops (configure_listeners, gre latency + fail_streak -> gr, soft drops -300 floor 100).
# Test configure_listeners -> 50 on splitter + downstream.
sp_drop = spawn("splitter", CR_X, CR_Y + 6, force="player", direction=2, lines=8)
sp_down = spawn("transport-belt", CR_X + 1, CR_Y + 6, force="player", direction=2)
F.link_belts(sp_drop, sp_down)
F["raise"]("on_built_entity", lua.table_from({"entity": sp_drop}))
F["raise"]("on_built_entity", lua.table_from({"entity": sp_down}))
cr_run_ticks(12, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
sp_drop_sid = cr_sub_sid(sp_drop.unit_number)
sp_down_sid = cr_sub_sid(sp_down.unit_number)
cfg_before = cr_inspect(
    "return {bs.cert.sub[a1] and bs.cert.sub[a1].score, bs.cert.sub[a2] and bs.cert.sub[a2].score}",
    sp_drop_sid, sp_down_sid,
)
check(int(cfg_before[1]) > 50 and int(cfg_before[2]) > 50,
      f"pre-configure splitter + downstream > 50: {list(cfg_before.values())}")
CR_SCORES = "return {bs.cert.sub[a1] and bs.cert.sub[a1].score, bs.cert.sub[a2] and bs.cert.sub[a2].score}"
# circuit_ev_034 (0.3.3 default): pasting a splitter's own unchanged settings is a no-op (settings signature unchanged),
# so certainty is kept; a paste that changes a setting drops the splitter + downstream to 50.
cd_noop0 = int(g.package.loaded["scripts.change_detect"].counts.paste_noop_skipped or 0)
F["raise"]("on_entity_settings_pasted", lua.table_from({"source": sp_drop, "destination": sp_drop}))
noop_scores = cr_inspect(CR_SCORES, sp_drop_sid, sp_down_sid)
cd_noop1 = int(g.package.loaded["scripts.change_detect"].counts.paste_noop_skipped or 0)
check(int(noop_scores[1]) > 50 and int(noop_scores[2]) > 50 and cd_noop1 > cd_noop0,
      f"circuit_ev_034: an unchanged settings paste keeps certainty: {list(noop_scores.values())}, noop {cd_noop0}->{cd_noop1}")
sp_drop.splitter_output_priority = "left"
F["raise"]("on_entity_settings_pasted", lua.table_from({"source": sp_drop, "destination": sp_drop}))
cfg_scores = cr_inspect(CR_SCORES, sp_drop_sid, sp_down_sid)
check(cfg_scores[1] == 50 and cfg_scores[2] == 50,
      f"configure_listeners (circuit_ev_034): a changed paste drops splitter + downstream to 50: {list(cfg_scores.values())}")
# Legacy (circuit_ev_034 off, the "Zenith (belt v1)" launch file's setting): any paste drops them, unchanged or not.
sp_drop_l = spawn("splitter", CR_X - 20, CR_Y + 40, force="player", direction=2, lines=8)
sp_down_l = spawn("transport-belt", CR_X - 19, CR_Y + 40, force="player", direction=2)
F.link_belts(sp_drop_l, sp_down_l)
F["raise"]("on_built_entity", lua.table_from({"entity": sp_drop_l}))
F["raise"]("on_built_entity", lua.table_from({"entity": sp_down_l}))
cr_run_ticks(12, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
sp_drop_l_sid, sp_down_l_sid = cr_sub_sid(sp_drop_l.unit_number), cr_sub_sid(sp_down_l.unit_number)
cfg_l_before = cr_inspect(CR_SCORES, sp_drop_l_sid, sp_down_l_sid)
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "circuit_ev_034 off"}))
F["raise"]("on_entity_settings_pasted", lua.table_from({"source": sp_drop_l, "destination": sp_drop_l}))
cfg_l = cr_inspect(CR_SCORES, sp_drop_l_sid, sp_down_l_sid)
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "circuit_ev_034 default"}))
check(int(cfg_l_before[1]) > 50 and int(cfg_l_before[2]) > 50 and cfg_l[1] == 50 and cfg_l[2] == 50,
      f"configure_listeners drops splitter + downstream to 50: {list(cfg_l_before.values())} -> {list(cfg_l.values())}")
for e_l in (sp_down_l, sp_drop_l):
    F["raise"]("script_raised_destroy", lua.table_from({"entity": e_l}))
    e_l.destroy()
cr_run_ticks(2, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})

# Test gre u=1 (keepalive ignored) vs gre u=0 (drift += 1, fail_streak=1, gr dispatch!).
gid_test = chain_gid
cr_run_ticks(14, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
cr_inspect("local s = bs.cert.sub[a1]; s.dirty_t = 0; s.ok_t = game.tick - 10", gid_test)
pre_gre_sc = int(cr_inspect("return bs.cert.sub[a1].score", gid_test))
drift_before = int(cr_inspect("return bs.cert.drift"))
send({"t": "gre", "l": [gid_test], "u": 1})
check(int(cr_inspect("return bs.cert.drift")) == drift_before and int(cr_inspect("return bs.cert.sub[a1].score", gid_test)) == pre_gre_sc,
      "gre u=1 keepalive does NOT trigger cert drift or drop")
send({"t": "gre", "l": [gid_test]})
gre_after = cr_inspect("local s = bs.cert.sub[a1]; return {s.score, s.fail_streak, bs.cert.drift, bs.cert.lat_max}", gid_test)
check(int(gre_after[1]) == 50 and int(gre_after[2]) == 1 and int(gre_after[3]) == drift_before + 1 and int(gre_after[4]) >= 10,
      f"gre mismatch drops to 50, fail_streak=1, records lat: {list(gre_after.values())}")
# Next cert check dispatches gr because fail_streak > 0 and confirms +400 -> 450!
# Regression (Finding 3): ensure group_read.step + cert.step never double-send gr for the same group on one tick.
def cr_gr_keys(gr_list):
    keys, j = [], 0
    while j + 6 <= len(gr_list):
        keys.append(int(gr_list[j + 4]))
        cnt = int(gr_list[j + 5])
        j += 6 + cnt * 4
    return keys

msgs_gr, _ = cr_run_ticks(12, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
gr_msgs = [m for m in msgs_gr if m.get("t") == "bs" and m.get("gr")]
check(len(gr_msgs) >= 1, "fail_streak > 0 dispatches gr check")
gid_keys_expected = set(int(x) for x in cr_inspect("return bs.grp.mem[a1]", gid_test).values())
by_tick = {}
for gm in gr_msgs:
    gr = gm["gr"]
    gkeys = [k for k in cr_gr_keys(gr) if k in gid_keys_expected]
    if gkeys:
        by_tick.setdefault(int(gr[1]), []).extend(gkeys)
no_dup_gr = len(by_tick) >= 1 and all(len(ks) == len(set(ks)) for ks in by_tick.values())
check(no_dup_gr, f"gre served in group_read.step does not emit duplicate gr in cert.step on same tick: {by_tick}")

# Soft drop -300 floor 100 + earliest non-zero dirty_t preserved.
cr_inspect("bs.cert.sub[a1].dirty_t = 123", gid_test)
pre_soft = int(cr_inspect("return bs.cert.sub[a1].score", gid_test))
cr_inspect("package.loaded['scripts.belt_sim'].cert.on_sig_changed(bs, a1)", int(chain[0].unit_number))
soft1 = cr_inspect("local s = bs.cert.sub[a1]; return {s.score, s.cov, s.dirty_t}", gid_test)
exp_soft1 = max(100, pre_soft - 300)
check(int(soft1[1]) == exp_soft1 and int(soft1[2]) == 0 and int(soft1[3]) == 123,
      f"soft drop -300 keeps earliest dirty_t: {list(soft1.values())} (pre={pre_soft})")
cr_inspect("package.loaded['scripts.belt_sim'].cert.on_hand_miss(bs, a1); "
           "package.loaded['scripts.belt_sim'].cert.on_sched_miss(bs, a1)", int(chain[0].unit_number))
soft2 = cr_inspect("return bs.cert.sub[a1].score", gid_test)
check(int(soft2) == 100, f"soft drop floors at 100 (got {soft2})")


# 4. Scheduler: gov.p suppression and hard ceiling cert_ceil.
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "gov_solo on"}))
cr_opt("cert_ceil 24")
cr_inspect(
    "storage.f3d_gov = { p = 8, last_rep = game.tick + 1000, hold_up = 1800, "
    "low_for = 0, high_for = 0, raised = 0, lowered = 0, slow_for = 0, pb_s = 0, pb_n = 0 }"
)
ceil_0 = int(bs_mod.counts["cert_ceil"] or 0)
gov_0 = int(bs_mod.counts["cert_gov_skip"] or 0)
cr_run_ticks(32, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
check(int(bs_mod.counts["cert_ceil"] or 0) > ceil_0, f"overdue subject checked under hard ceiling even at high gov.p ({bs_mod.counts['cert_ceil']})")
check(int(bs_mod.counts["cert_gov_skip"] or 0) > gov_0, f"spare-budget checks suppressed when gov.p >= cert_p ({bs_mod.counts['cert_gov_skip']})")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "gov_solo default"}))
lua.execute("storage.f3d_gov = nil")

# Check /f3d-bs cert command & report string.
cr_opt("cert")
rep = bs_mod.option_command("cert")
check(rep is not None and "cert=true" in str(rep[1]) and "checks=" in str(rep[1]), f"/f3d-bs cert output: {rep and rep[1]}")

# Regression (Finding 2): pending subject A + bre/gre on non-pending subject B keeps ok + drift <= checks after A confirms.
reg_a = spawn("transport-belt", CR_X + 30, CR_Y + 30, force="player", direction=2)
reg_b = spawn("transport-belt", CR_X + 32, CR_Y + 32, force="player", direction=2)
F["raise"]("on_built_entity", lua.table_from({"entity": reg_a}))
F["raise"]("on_built_entity", lua.table_from({"entity": reg_b}))
cr_run_ticks(24, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
reg_a_sid = cr_sub_sid(reg_a.unit_number)
reg_b_sid = cr_sub_sid(reg_b.unit_number)
# Drop only reg_a so spare-budget step dispatches reg_a (pend_t ~= nil) while clean reg_b stays non-pending!
cr_inspect("package.loaded['scripts.belt_sim'].cert.on_built(bs, a1)", int(reg_a.unit_number))
a_pend = None
for _ in range(6):
    cr_run_ticks(1, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
    a_pend = cr_inspect("return bs.cert.sub[a1].pend_t", reg_a_sid)
    if a_pend is not None:
        break
b_pend_before = cr_inspect("return bs.cert.sub[a1].pend_t", reg_b_sid)
inv_before = cr_inspect("return {bs.cert.checks, bs.cert.ok, bs.cert.drift}")
send({"t": "bre", "l": [int(reg_b.unit_number) * 8 + 1]})
inv_mid = cr_inspect("return {bs.cert.checks, bs.cert.ok, bs.cert.drift}")
check(a_pend is not None and b_pend_before is None
      and int(inv_mid[3]) > int(inv_before[3])
      and int(inv_mid[1]) - int(inv_before[1]) == int(inv_mid[3]) - int(inv_before[3]),
      f"non-pending bre increments checks alongside drift: a_pend={a_pend} b_pend={b_pend_before} "
      f"before={list(inv_before.values())} mid={list(inv_mid.values())}")
cr_run_ticks(10, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
inv_after = cr_inspect("return {bs.cert.checks, bs.cert.ok, bs.cert.drift}")
check(int(inv_after[2]) > int(inv_mid[2]) and int(inv_after[2]) + int(inv_after[3]) <= int(inv_after[1]),
      f"ok + drift <= checks holds after A confirms following non-pending B drift: {list(inv_after.values())}")

# Regression (Finding 4): underground exit unused back-half (kind==8) does not double-count unc_lanes and absorbs cleanly into group.
cr_opt("grp off")
ug_in = spawn("underground-belt", CR_X + 36, CR_Y + 30, force="player", direction=2, type="input", lines=4)
ug_out = spawn("underground-belt", CR_X + 39, CR_Y + 30, force="player", direction=2, type="output", lines=4)
F.pair_undergrounds(ug_in, ug_out)
F["raise"]("on_built_entity", lua.table_from({"entity": ug_in}))
F["raise"]("on_built_entity", lua.table_from({"entity": ug_out}))
cr_run_ticks(4, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
ug_out_lanes = int(cr_inspect("return bs.cert.sub[a1] and bs.cert.sub[a1].lanes or -1", -int(ug_out.unit_number)))
check(ug_out_lanes == 2, f"underground exit sub[-u] ignores unused kind==8 back lanes (expected 2, got {ug_out_lanes})")
cr_opt("grp on")
cr_run_ticks(8, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
ug_absorbed = cr_inspect("return bs.cert.sub[a1] == nil", -int(ug_out.unit_number))
# Sum all active subject lane counts directly and compare with bs.cert.unc_lanes invariant.
ug_sum_check = cr_inspect(
    "local sum = 0; for _, s in pairs(bs.cert.sub) do if s.score < bs.cert.high then sum = sum + s.lanes end end; "
    "return {sum, bs.cert.unc_lanes}"
)
check(bool(ug_absorbed) and int(ug_sum_check[1]) == int(ug_sum_check[2]),
      f"underground exit absorbs cleanly into group with exact unc_lanes: absorbed={ug_absorbed} sum={list(ug_sum_check.values())}")

# Regression (Finding 5): group_dissolved / group_formed shape drop on clean subject keeps non-zero dirty_t = now.
ug_gid = int(cr_inspect("return bs.grp.gid[a1 * 8 + 1] or 0", int(ug_out.unit_number)))
check(ug_gid > 0, f"underground pair has active group id (got {ug_gid})")
# Confirm underground group cleanly until clean (dirty_t == 0), then drop ug_in from group (group_dissolved) and reform.
cr_run_ticks(24, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
clean_chk = cr_inspect("local s = bs.cert.sub[a1]; return s and {s.score, s.dirty_t}", ug_gid)
cr_inspect("package.loaded['scripts.belt_sim'].group.drop(bs, a1)", int(ug_in.unit_number) * 8 + 1)
post_dissolve_dirty = int(cr_inspect("local s = bs.cert.sub[a1]; return s and s.dirty_t or 0", -int(ug_out.unit_number)))
F["raise"]("on_player_mined_entity", lua.table_from({"entity": ug_in}))
ug_in.destroy()
cr_run_ticks(1, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
post_reform_sid = cr_sub_sid(ug_out.unit_number)
post_reform_dirty = int(cr_inspect("local s = bs.cert.sub[a1]; return s and s.dirty_t or 0", post_reform_sid))
check(int(clean_chk[2]) == 0 and post_dissolve_dirty > 0 and post_reform_dirty > 0,
      f"clean group dissolve & reform keeps non-zero dirty_t (was={list(clean_chk.values())} "
      f"dissolved={post_dissolve_dirty} reformed={post_reform_dirty})")
# Also confirm group_formed from a clean ungrouped subject (dirty_t == 0) sets non-zero dirty_t.
cr_opt("grp off")
gf_clean = spawn("transport-belt", CR_X + 42, CR_Y + 30, force="player", direction=2)
F["raise"]("on_built_entity", lua.table_from({"entity": gf_clean}))
cr_run_ticks(24, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
gf_pre = cr_inspect("local s = bs.cert.sub[a1]; return s and {s.score, s.dirty_t}", -int(gf_clean.unit_number))
cr_opt("grp on")
cr_run_ticks(1, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
gf_gid = cr_sub_sid(gf_clean.unit_number)
gf_post_dirty = int(cr_inspect("local s = bs.cert.sub[a1]; return s and s.dirty_t or 0", gf_gid))
check(int(gf_pre[2]) == 0 and gf_gid > 0 and gf_post_dirty > 0,
      f"clean ungrouped -> group_formed sets non-zero dirty_t (pre={list(gf_pre.values())} gid={gf_gid} after={gf_post_dirty})")


# 5. Cleanup on drop_belt / group.dissolve / M.drop / M.reset & F_flatten two-peer determinism.
for b in chain + [sp_drop, sp_down, lead_belt, ins_belt, drill_belt, ldr_cov, ldr_belt, sq_cov_sp, adj_belt, mach_cov, ins_cov, drill_cov, chest_cov, reg_a, reg_b, ug_out, gf_clean]:
    u = int(b.unit_number)
    F["raise"]("on_player_mined_entity", lua.table_from({"entity": b}))
    b.destroy()
cr_run_ticks(10, hello_a={**CR_HELLO, "sp": 1, "hp": 1, "sq": 1, "spl": 1, "ss": 1, "spm": 1})
sub_left = int(cr_inspect("local n = 0; for _ in pairs(bs.cert.sub) do n = n + 1 end; return n"))
check(sub_left == 0 and int(cr_inspect("return bs.cert.unc_grp")) == 0 and int(cr_inspect("return bs.cert.unc_lanes")) == 0,
      f"drop_belt & dissolve leave 0 stale subjects (left={sub_left}, unc={cr_inspect('return bs.cert.unc_grp')})")

# Two-peer determinism (`F_flatten`) across ticks, built events, bre/gre, cert options.
fresh_world()
cr_raw_next, cr_raw_pairs = g.next, g.pairs
cr_src16 = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(cr_src16.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
cr_control = str(MOD / "control.lua")
cr_a = g.F_load_peer(cr_control)
cr_handlers0 = F.handlers
F.handlers = cr_a.handlers
cr_a.on_load()
cr_mp_was = F.multiplayer
F.multiplayer = True
cr_peers = [cr_a]


def cr_all(fn):
    if len(cr_peers) == 1:
        fn()
        return
    for peer in cr_peers:
        g.storage = peer.storage
        fn()
        peer.storage = g.storage
    g.storage = cr_peers[0].storage


def cr_pkt(msg, port=CLIENT_PORT):
    g.F_two_packet(cr_peers[0], cr_peers[1], json.dumps(msg), port) if len(cr_peers) == 2 else send(msg, port=port)


cr_all(lambda: (cr_opt("grp on"), cr_opt("grp_sum on"), cr_opt("grp_read on"), cr_opt("cert_reads on"), cr_opt("cert_confirm 6")))
cr_pkt({**CR_HELLO, "sid": "cert-p1", "w": 0})
cr_pkt({**CR_PLAIN, "sid": "cert-p2", "w": 0}, port=CLIENT_PORT + 51)
tick(1)
cr_pkt({**CR_HELLO, "sid": "cert-p1", "w": 1})
cr_pkt({**CR_PLAIN, "sid": "cert-p2", "w": 1}, port=CLIENT_PORT + 51)
cr_pkt({"t": "focus", "x": fixed(CR_X), "y": fixed(CR_Y), "r": 48})
cr_pkt({"t": "focus", "x": fixed(CR_X + 1), "y": fixed(CR_Y), "r": 48}, port=CLIENT_PORT + 51)
cr_pkt({"t": "bfar", "r": 0, "n": 48, "m": 0})
tick(6)
F.take_sent()
p_belts = [spawn("transport-belt", CR_X + i, CR_Y, force="player", direction=2) for i in range(4)]
for i in range(3):
    F.link_belts(p_belts[i], p_belts[i + 1])
for b in p_belts:
    F["raise"]("on_built_entity", lua.table_from({"entity": b}))
F.put_on_belt(p_belts[0], 1, "iron-plate", 0.5, 1)

for step in range(80):
    if step == 15:
        F.take_sent()
        cr_b = g.F_load_peer(cr_control)
        cr_a.storage = g.storage
        cr_b.storage = g.F_deep_copy(g.storage)
        cr_b.on_load()
        cr_peers.append(cr_b)
        g.F_two_tick(cr_a, cr_b)
    if step == 25:
        p_extra = spawn("transport-belt", CR_X + 4, CR_Y, force="player", direction=2)
        F.link_belts(p_belts[3], p_extra)
        for peer in cr_peers:
            g.storage = peer.storage
            fn_b = peer.handlers[g.defines.events.on_built_entity]
            if fn_b:
                fn_b(lua.table_from({"name": g.defines.events.on_built_entity, "tick": g.game.tick, "entity": p_extra}))
            peer.storage = g.storage
        g.storage = cr_peers[0].storage
    if step == 35:
        gid_p = int(cr_inspect("local k = next(bs.grp.mem); return k"))
        cr_pkt({"t": "gre", "l": [gid_p]})
    if step == 50:
        cr_pkt({"t": "bre", "l": [int(p_belts[0].unit_number) * 8 + 1]})
    if len(cr_peers) == 2:
        g.F_two_tick(cr_a, cr_b)
        ta, tb = g.F_flatten(cr_a.storage), g.F_flatten(cr_b.storage)
        if ta != tb:
            check(False, f"two-peer cert_reads storage diverged at step {step}")
            break
    else:
        tick(1)
    if (step + 1) % 30 == 0:
        cr_pkt({**CR_HELLO, "sid": "cert-p1", "w": 1})
        if len(cr_peers) == 2:
            cr_pkt({**CR_PLAIN, "sid": "cert-p2", "w": 1}, port=CLIENT_PORT + 51)
    F.take_sent()

check(g.F_flatten(cr_a.storage) == g.F_flatten(cr_b.storage), "two-peer cert_reads: A and B storage match identically (F_flatten)")
# M.drop (`bye`) cleanup across peers preserves two-peer determinism.
cr_pkt({"t": "bye"})
g.F_two_tick(cr_a, cr_b)
check(g.F_flatten(cr_a.storage) == g.F_flatten(cr_b.storage), "two-peer bye / M.drop preserves determinism")

# Restore harness globals and check M.reset().
F.handlers = cr_handlers0
g.next, g.pairs = cr_raw_next, cr_raw_pairs
F.on_load()
g.package.loaded["scripts.belt_sim"].reset()
check(cr_inspect("return storage.f3d.bs == nil"), "M.reset clears bs and cert cleanly")

# 6. 8-client MP test (`cr=1` mixed with plain clients, per-client `b.cert` isolation).
fresh_world()
F.multiplayer = True
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
for o in ("grp on", "grp_sum on", "grp_read on", "cert_reads on", "cert_confirm 6", "cert_units 60", "cert_high 850"):
    cr_opt(o)

mp8_ports = [CLIENT_PORT] + [CLIENT_PORT + 200 + i for i in range(1, 8)]
mp8_cr = {mp8_ports[i]: (i % 2 == 0) for i in range(8)}
for idx, port in enumerate(mp8_ports):
    base = CR_HELLO if mp8_cr[port] else CR_PLAIN
    send({**base, "sid": f"mp8-{idx}", "w": 0}, port=port)
tick(1)
for idx, port in enumerate(mp8_ports):
    base = CR_HELLO if mp8_cr[port] else CR_PLAIN
    send({**base, "sid": f"mp8-{idx}", "w": 1}, port=port)
    send({"t": "focus", "x": fixed(CR_X + idx * 0.25), "y": fixed(CR_Y), "r": 48}, port=port)
    send({"t": "bfar", "r": 0, "n": 48, "m": 0}, port=port)
tick(6)
F.take_sent()

mp8_chain = [spawn("transport-belt", CR_X + i, CR_Y, force="player", direction=2) for i in range(4)]
for i in range(3):
    F.link_belts(mp8_chain[i], mp8_chain[i + 1])
for b in mp8_chain:
    F["raise"]("on_built_entity", lua.table_from({"entity": b}))
F.put_on_belt(mp8_chain[0], 1, "iron-plate", 0.5, 49801)

mp8_wbs = {p: [] for p in mp8_ports}
for t_step in range(72):
    if (t_step + 1) % 40 == 0:
        for idx, port in enumerate(mp8_ports):
            base = CR_HELLO if mp8_cr[port] else CR_PLAIN
            send({**base, "sid": f"mp8-{idx}", "w": 1}, port=port)
    tick(1)
    for item in F.take_sent().values():
        p, data = int(item[1]), sent_data(item)
        for msg in protocol.split_datagram(data):
            for prob in protocol.problems(msg):
                check(False, f"49_cert_reads mp8 protocol problem ({p}): {prob}")
            if msg.get("t") == "wb" and p in mp8_wbs:
                mp8_wbs[p].append(msg)

mp8_state_probe = lua.eval("""
function(ports)
  local s = package.loaded['scripts.session']
  local out = {}
  s.each_client(function()
    local c = storage.f3d.client
    local b = storage.f3d.bs
    if c and c.port then
      out[c.port] = {
        has_cert = (b ~= nil and b.cert ~= nil),
        drift = b and b.cert and b.cert.drift or -1,
        checks = b and b.cert and b.cert.checks or -1,
      }
    end
  end)
  return out
end
""")
mp8_states = mp8_state_probe(lua.table_from(mp8_ports))
check(len(list(mp8_states.keys())) == 8, f"8-client MP: all 8 clients active in session (got {len(list(mp8_states.keys()))})")
for port in mp8_ports:
    st = mp8_states[port]
    if mp8_cr[port]:
        check(st is not None and bool(st["has_cert"]) is True and int(st["checks"]) > 0,
              f"8-client MP: cr=1 port {port} has b.cert and checks ({st})")
        check(len(mp8_wbs[port]) >= 1 and all("cr" in m for m in mp8_wbs[port]),
              f"8-client MP: cr=1 port {port} receives wb.cr ({len(mp8_wbs[port])})")
    else:
        check(st is not None and bool(st["has_cert"]) is False,
              f"8-client MP: plain port {port} keeps b.cert == nil ({st})")
        check(len(mp8_wbs[port]) >= 1 and all("cr" not in m for m in mp8_wbs[port]),
              f"8-client MP: plain port {port} gets NO wb.cr ({len(mp8_wbs[port])})")

# Isolate bre to one cr=1 client (port[2]): only its drift changes; other cr=1 clients stay drift==0.
target_mp8_port = mp8_ports[2]
send({"t": "bre", "l": [int(mp8_chain[0].unit_number) * 8 + 1]}, port=target_mp8_port)
mp8_after_bre = mp8_state_probe(lua.table_from(mp8_ports))
for port in mp8_ports:
    if mp8_cr[port]:
        if port == target_mp8_port:
            check(int(mp8_after_bre[port]["drift"]) >= 1,
                  f"8-client MP: bre isolation on target port {port} (expected drift>=1, got {mp8_after_bre[port]['drift']})")
        else:
            check(int(mp8_after_bre[port]["drift"]) == 0,
                  f"8-client MP: bre isolation on peer port {port} (expected drift=0, got {mp8_after_bre[port]['drift']})")

# 7. Belt v2 non-`gs` (`cr=1` only, `pc` -> `bre` -> `on_bre`) round-trip & N-belt group `cert_units` cap.
fresh_world()
F.multiplayer = False
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
for o in ("grp on", "grp_sum off", "grp_read off", "cert_reads on", "cert_confirm 6", "cert_units 40", "cert_high 850"):
    cr_opt(o)

CR_V2_NOGS = {"t": "hello", "v": 1, "sid": "cert-v2-nogs", "w": 0, "b": 1, "bin": 8,
              "bl": 1, "bs": 1, "lg": 1, "sp": 1, "ef": 1, "cr": 1}
send(CR_V2_NOGS)
tick(1)
send({**CR_V2_NOGS, "w": 1})
send({"t": "focus", "x": fixed(CR_X + 8), "y": fixed(CR_Y), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
tick(6)
F.take_sent()

nogs_chain = [spawn("transport-belt", CR_X + i, CR_Y, force="player", direction=2) for i in range(16)]
for i in range(15):
    F.link_belts(nogs_chain[i], nogs_chain[i + 1])
for i, b in enumerate(nogs_chain):
    F["raise"]("on_built_entity", lua.table_from({"entity": b}))
    F.put_on_belt(b, 1, "iron-plate", 0.5, 49900 + i)

# Tick until loaded + cert dispatches `pc` across multiple ticks without bursting all 16 belts in 1 tick.
nogs_pc_counts_per_tick = []
nogs_pc_keys = set()
nogs_gid = None
for _ in range(40):
    tick(1)
    tick_pc_units = set()
    for item in F.take_sent().values():
        _, data = int(item[1]), sent_data(item)
        for msg in protocol.split_datagram(data):
            for prob in protocol.problems(msg):
                check(False, f"49_cert_reads nogs protocol problem: {prob}")
            if msg.get("t") == "bs" and msg.get("pc"):
                pc = msg["pc"]
                for j in range(0, len(pc), 7):
                    k = int(pc[j])
                    nogs_pc_keys.add(k)
                    tick_pc_units.add((k - 1) // 8)
    if tick_pc_units:
        nogs_pc_counts_per_tick.append(len(tick_pc_units))
    if nogs_gid is None:
        nogs_gid = cr_inspect("local k = next(bs.grp and bs.grp.mem or {}); return k")

check(nogs_gid is not None and int(nogs_gid) > 0, f"v2 non-gs: 16-belt chain grouped (gid={nogs_gid})")
check(len(nogs_pc_counts_per_tick) >= 2 and max(nogs_pc_counts_per_tick) <= 7,
      f"v2 non-gs: grouped drift_check capped by cert_units across ticks (belts/tick={nogs_pc_counts_per_tick})")
check(len(nogs_pc_keys) >= 16, f"v2 non-gs: pc emitted across group lanes ({len(nogs_pc_keys)} lanes)")

# Confirm group lifts past initial 150, then send `bre` -> `on_bre` drops score to 50 and re-verifies via `pc`.
cr_run_ticks(16, hello_a={**CR_V2_NOGS, "w": 1})
pre_bre_nogs = cr_inspect("local s = bs.cert.sub[a1]; return s and {s.score, bs.cert.drift}", int(nogs_gid))
check(int(pre_bre_nogs[1]) > 150, f"v2 non-gs: non-gs group confirms above 150 (score={pre_bre_nogs[1]})")

bre_key = int(nogs_chain[0].unit_number) * 8 + 1
send({"t": "bre", "l": [bre_key]})
after_bre_nogs = cr_inspect("local s = bs.cert.sub[a1]; return s and {s.score, s.fail_streak, bs.cert.drift}", int(nogs_gid))
check(int(after_bre_nogs[1]) == 50 and int(after_bre_nogs[2]) == 1 and int(after_bre_nogs[3]) > int(pre_bre_nogs[2]),
      f"v2 non-gs: bre -> on_bre drops group score to 50, fail_streak=1, drift+=subjects ({list(after_bre_nogs.values())})")

reverify_msgs, _ = cr_run_ticks(24, hello_a={**CR_V2_NOGS, "w": 1})
reverify_pc = [m for m in reverify_msgs if m.get("t") == "bs" and m.get("pc")]
after_reverify_nogs = cr_inspect("local s = bs.cert.sub[a1]; return s and {s.score, s.fail_streak}", int(nogs_gid))
check(len(reverify_pc) >= 1 and int(after_reverify_nogs[1]) > 50 and int(after_reverify_nogs[2]) == 0,
      f"v2 non-gs: re-verifies via pc and confirms after bre (pc_msgs={len(reverify_pc)}, post={list(after_reverify_nogs.values())})")

# Downstream uncertainty propagation & cert_v2 watch_order gating check.
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
for o in ("grp on", "grp_sum off", "grp_read off", "cert_reads on", "cert_v2 on", "cert_confirm 6", "cert_high 850", "hrun_compress on"):
    cr_opt(o)
send({**CR_V2_NOGS, "bin": 10, "w": 0, "gh": 1} if BINARY else {**{k: v for k, v in CR_V2_NOGS.items() if k != "bin"}, "w": 0, "gh": 1})
tick(1)
send({**CR_V2_NOGS, "bin": 10, "w": 1, "gh": 1} if BINARY else {**{k: v for k, v in CR_V2_NOGS.items() if k != "bin"}, "w": 1, "gh": 1})
send({"t": "focus", "x": fixed(CR_X), "y": fixed(CR_Y), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
v2_bus = [spawn("transport-belt", CR_X + i, CR_Y, force="player", direction=4) for i in range(4)]
for i in range(3):
    F.link_belts(v2_bus[i], v2_bus[i + 1])
    for j in range(4):
        F.put_on_belt(v2_bus[i], 1, "iron-plate", 0.125 + 0.25 * j, 49800 + i * 4 + j)
for j in range(4):
    F.put_on_belt(v2_bus[3], 1, "iron-plate", 0.125 + 0.25 * j, 49820 + j)
v2_dn = spawn("splitter", CR_X + 4, CR_Y, force="player", direction=4, lines=8)
F.link_belts(v2_bus[3], v2_dn)
for ent in v2_bus + [v2_dn]:
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
cr_run_ticks(90, hello_a={**(CR_V2_NOGS if not BINARY else {**CR_V2_NOGS, "bin": 10}), "w": 1, "gh": 1} if BINARY else {**{k: v for k, v in CR_V2_NOGS.items() if k != "bin"}, "w": 1, "gh": 1})
v2_gid = int(cr_inspect("return next(bs.grp and bs.grp.hr or {}) or 0"))
v2_cov = cr_inspect("local s = bs.cert.sub[a1]; return s and {s.cov, s.score} or {0, 0}", v2_gid)
v2_dn_pre = cr_inspect("local s = bs.cert.sub[-a1]; return s and {s.score, s.iv or 0} or {0, 0}", int(v2_dn.unit_number))
check(v2_gid > 0 and int(v2_cov[1]) == 1 and int(v2_cov[2]) >= 850,
      f"cert_v2 HRUN group reaches cov=1 >= cert_high: gid={v2_gid}, cov_score={list(v2_cov.values())}")
send({"t": "bre", "l": [int(v2_bus[3].unit_number) * 8 + 1]})
v2_dn_post = cr_inspect("local s = bs.cert.sub[-a1]; return s and {s.score, s.iv or 0} or {0, 0}", int(v2_dn.unit_number))
check(int(v2_dn_post[1]) <= int(v2_dn_pre[1]) - 250 and int(v2_dn_post[2]) == 12,
      f"cert_v2 propagates -250 score and iv=12 downstream on bre: pre={list(v2_dn_pre.values())} post={list(v2_dn_post.values())}")

# Regression (Repair D): non-packed verify_belt_tiered emits pf, recursive force catch_up propagates, and cert_ceil defaults to 48.
cr_opt("cert_ceil default")
cr_ceil_def = int(g.package.loaded["scripts.belt_sim_options"].OPTIONS["cert_ceil"])
check(cr_ceil_def == 48, f"cert_ceil default tightened to 48 ticks (got {cr_ceil_def})")
np_b = spawn("transport-belt", CR_X + 10, CR_Y + 6, force="player", direction=4)
np_b2 = spawn("transport-belt", CR_X + 11, CR_Y + 6, force="player", direction=4)
F.link_belts(np_b, np_b2)
F.put_on_belt(np_b, 1, "iron-plate", 0.10, 49901)
F.put_on_belt(np_b, 1, "iron-plate", 0.80, 49902)
F["raise"]("script_raised_built", lua.table_from({"entity": np_b}))
F["raise"]("script_raised_built", lua.table_from({"entity": np_b2}))
cr_opt("cert_ceil 4")
cr_run_ticks(6, hello_a={**CR_V2_NOGS, "bin": 10, "w": 1, "gh": 1} if BINARY else {**{k: v for k, v in CR_V2_NOGS.items() if k != "bin"}, "w": 1, "gh": 1})
np_sid = cr_sub_sid(np_b.unit_number)
cr_inspect(
    "local s = bs.cert.sub[a1]; if s then s.score = 900; s.fail_streak = 0 end; "
    "bs.wake[a2] = nil; bs.iset[a2] = nil; bs.oset[a2] = nil",
    np_sid, int(np_b.unit_number),
)
cr_msgs_pf, _ = cr_run_ticks(8, hello_a={**CR_V2_NOGS, "bin": 10, "w": 1, "gh": 1} if BINARY else {**{k: v for k, v in CR_V2_NOGS.items() if k != "bin"}, "w": 1, "gh": 1})
np_key = int(np_b.unit_number) * 8 + 1
np_pf = [m.get("pf", []) for m in cr_msgs_pf if m.get("t") == "bs" and m.get("pf")]
check(any(np_key in pf[0::5] for pf in np_pf), f"verify_belt_tiered emits pf on non-packed occupied lane {np_key}: {np_pf}")
# Force recursive catch_up through np_b -> np_b2 under cert_reads on.
F.put_on_belt(np_b2, 1, "iron-plate", 0.50, 49903)
t0_b2 = int(cr_inspect("return bs.lanes[a1] and bs.lanes[a1][5] or 0", int(np_b2.unit_number) * 8 + 1))
tick(2)
cr_inspect("local b = storage.f3d.bs; local lr = b.lanes[a2 * 8 + 1]; if lr then lr[5] = 0 end; "
           "package.loaded['scripts.belt_sim_read'].catch_up(b, a1, 300, nil, 0, nil, true)",
           int(np_b.unit_number), int(np_b2.unit_number))
t1_b2 = int(cr_inspect("return bs.lanes[a1] and bs.lanes[a1][5] or 0", int(np_b2.unit_number) * 8 + 1))
check(t1_b2 > t0_b2, f"catch_up passes force recursively through chain under cert_reads ({t0_b2} -> {t1_b2})")

# 8. cert_v2 skip_watch exclusions (END_SINK / b.ef.lanes, immediate splitter outputs, recent drift) & <= 12-18t drift recovery.
fresh_world()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
for o in ("grp on", "grp_sum off", "grp_read off", "hrun_compress on", "cert_reads on", "cert_v2 on",
          "cert_confirm 6", "cert_high 850", "cert_ceil default", "edge_flow on", "edge_flow_dead on"):
    cr_opt(o)
h_ex = {**CR_V2_NOGS, "bin": 10, "w": 0, "gh": 1} if BINARY else {**{k: v for k, v in CR_V2_NOGS.items() if k != "bin"}, "w": 0, "gh": 1}
send(h_ex)
tick(1)
send({**h_ex, "w": 1})
send({"t": "focus", "x": fixed(CR_X), "y": fixed(CR_Y), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
tick(6)
F.take_sent()

ex_sp = spawn("splitter", CR_X, CR_Y, force="player", direction=4, lines=8)
ex_out = spawn("transport-belt", CR_X + 1, CR_Y, force="player", direction=4)
F.link_belts(ex_sp, ex_out)
ex_sink = spawn("loader", CR_X + 6, CR_Y, force="player", direction=4, type="input")
for ent in (ex_sp, ex_out, ex_sink):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
F.put_on_belt(ex_sink, 1, "iron-plate", 0.125, 49951)
cr_run_ticks(30, hello_a={**h_ex, "w": 1})

# Even if subjects reach cov=1, score=950, quiet lr[7]=4, skip_watch MUST return false for immediate splitter output & END_SINK / b.ef.lanes!
ex_flags = cr_inspect(
    "local cert_m = package.loaded['scripts.belt_sim'].cert; "
    "local function force_ready(u) "
    "  local sid = (bs.grp and bs.grp.gid and bs.grp.gid[u * 8 + 1]) or -u; "
    "  local s = bs.cert.sub[sid]; "
    "  if s then s.cov = 1; s.score = 950; s.fail_streak = 0; s.dirty_t = 0; s.pend_t = nil; s.drift_t = nil end; "
    "  bs.wake[u] = nil; bs.iset[u] = nil; bs.oset[u] = nil; "
    "  for i = 1, 8 do local lr = bs.lanes[u * 8 + i]; if lr then lr[7] = 4; lr[8] = nil end end "
    "end; "
    "force_ready(a1); force_ready(a2); "
    "local skip_out = cert_m.skip_watch(bs, a1); "
    "local skip_sink = cert_m.skip_watch(bs, a2); "
    "return { skip_out, skip_sink }",
    int(ex_out.unit_number), int(ex_sink.unit_number),
)
check(ex_flags[1] is False and ex_flags[2] is False,
      f"cert_v2 skip_watch never skips immediate splitter output or END_SINK loader: {list(ex_flags.values())}")

# Plain bus belt with cov=1, score=950 IS skipped until bre (cert_drift) demotes it & keeps skip_watch=false + checks within <= 12-18t!
ex_solo = spawn("transport-belt", CR_X + 12, CR_Y + 6, force="player", direction=4)
F.put_on_belt(ex_solo, 1, "iron-plate", 0.125, 49960)
F["raise"]("script_raised_built", lua.table_from({"entity": ex_solo}))
cr_run_ticks(30, hello_a={**h_ex, "w": 1})
u_solo = int(ex_solo.unit_number)
pre_bus = cr_inspect(
    "local cert_m = package.loaded['scripts.belt_sim'].cert; "
    "local g = bs.grp; local seen = {}; local sids = {}; "
    "for i = 1, 8 do local gid = g and g.gid and g.gid[a1 * 8 + i]; "
    "  if gid and bs.cert.sub[gid] and not seen[gid] then seen[gid] = true; sids[#sids + 1] = gid end end; "
    "if bs.cert.sub[-a1] then sids[#sids + 1] = -a1 end; "
    "for _, sid in ipairs(sids) do "
    "  local s = bs.cert.sub[sid]; "
    "  s.cov = 1; s.score = 950; s.iv = 48; s.fail_streak = 0; s.dirty_t = 0; s.pend_t = nil; s.drift_t = nil "
    "end; "
    "bs.wake[a1] = nil; bs.iset[a1] = nil; bs.oset[a1] = nil; "
    "for i = 1, 8 do local lr = bs.lanes[a1 * 8 + i]; if lr then lr[7] = 4; lr[8] = nil end end; "
    "return { sids[1], cert_m.skip_watch(bs, a1), bs.cert.sub[sids[1]].check_t }",
    u_solo,
)
solo_sid = int(pre_bus[1])
check(pre_bus[2] is True, f"certified clean plain belt is skipped before drift (skip={pre_bus[2]})")

# Inject gov.p = 8 (blocks Step 3 spare-budget) and set check_t = now so Step 2 cert_ceil (48t) would NOT fire for 48t,
# then trigger bre -> must demote immediately (score=50, iv=12, cov=0, skip_watch=false) and dispatch check within <= 12-18t!
cr_inspect("storage.f3d_gov = { p = 8, last_rep = game.tick + 1000, hold_up = 1800, low_for = 0, high_for = 0, raised = 0, lowered = 0, slow_for = 0, pb_s = 0, pb_n = 0 }; "
           "bs.cert.sub[a1].check_t = game.tick", solo_sid)
t_bre0 = int(g.game.tick)
send({"t": "bre", "l": [u_solo * 8 + 1]})
post_bre = cr_inspect(
    "local cert_m = package.loaded['scripts.belt_sim'].cert; "
    "local s = bs.cert.sub[a1]; "
    "return { s.score, s.iv, s.cov, cert_m.skip_watch(bs, a2), bs.wake[a2] == true, s.check_t }",
    solo_sid, u_solo,
)
check(int(post_bre[1]) == 50 and int(post_bre[2]) == 12 and int(post_bre[3]) == 0
      and post_bre[4] is False and post_bre[5] is True,
      f"cert_drift immediately demotes (score=50, iv=12, cov=0), unskips, wakes belt: {list(post_bre.values())}")
cr_run_ticks(18, hello_a={**h_ex, "w": 1})
post_chk = int(cr_inspect("return bs.cert.sub[a1].check_t", solo_sid))
check(post_chk > t_bre0 and post_chk - t_bre0 <= 18,
      f"cert_drift re-verifies within <= 18 ticks even under gov.p=8 (dt={post_chk - t_bre0})")
lua.execute("storage.f3d_gov = nil")

# An inserter that comes, goes or is linked anew looks at its own belts' inserters only. It went through every
# inserter each time, some 540 times in the tick a belt of a large base was turned (about 300 ms).
own_chest = spawn("wooden-chest", CR_X + 12, CR_Y + 12, force="player")
for i in range(3):
    own_belt = spawn("transport-belt", CR_X + 9 + i, CR_Y + 14, force="player", direction=4)
    own_ins = spawn("inserter", CR_X + 9 + i, CR_Y + 13, force="player")
    own_ins.pickup_target, own_ins.drop_target = own_chest, own_belt
    for ent in (own_belt, own_ins):
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
cr_run_ticks(12, hello_a={**h_ex, "w": 1})
own_reads = cr_inspect(
    "local cert_m = package.loaded['scripts.belt_sim'].cert; "
    "local real, n = bs.actors, 0; "
    "bs.actors = setmetatable({}, { __index = function(_, k) n = n + 1; return real[k] end }); "
    "local ok, err = pcall(cert_m.on_actor_change, bs, a1, nil); "
    "bs.actors = real; "
    "return { ok, n, #bs.alist, tostring(err) }",
    u_solo,
)
check(own_reads[1] is True and int(own_reads[2]) == 0 and int(own_reads[3]) >= 2,
      f"a belt without inserters reads none of the others' when one changes: {list(own_reads.values())}")

for name in ("cert_reads", "cert_v2", "cert_ceil", "cert_p", "cert_confirm", "cert_high", "cert_units", "cert_reserve",
             "grp", "grp_sum", "grp_read", "sched", "sched_send", "sched_noread", "sched_loader",
             "hand_puts", "split_quiet", "hrun_compress", "edge_flow", "edge_flow_dead"):
    cr_opt(name + " default")
tick(2)
F.multiplayer = cr_mp_was
F.take_sent()
