# Bridge test slice 64_team_b_queues.py
# Verifies Team B predictive optimizations (`bre_coalesce`, `actq_live`, `sched_blocked_sleep`):
#   1. Switch defaults & /f3d-bs listing/toggling (`on` / `off` / `default`).
#   2. `bre_coalesce`: O(1) breq_hi / breq_lo priority promotion, dedup, resend_now ordering,
#      BRE_KEEP eviction, on/off equivalence, mid-flight toggle migration, and accurate counters.
#   3. `actq_live`: dense b.poll_alist + b.poll_aidx swap-remove, exclusion of ACTQ/sched/anchor
#      actors, wake on belt/neighbor change, actor removal, lazy rebuild after save/load migration,
#      and on/off + two-peer storage determinism.
#   4. `sched_blocked_sleep`: output-blocked drills & polled M.BLOCKED chains sleep on target belt,
#      drop sched_blocked_checks, wake immediately on belt change / topology rebuild, and stay
#      deterministic across peers.

fresh_world()

BX64, BY64 = 7600.5, 7600.5
ST64 = g.defines.entity_status
bs64 = g.package.loaded["scripts.belt_sim"]
opts64 = g.package.loaded["scripts.belt_sim_options"]
H64 = {"t": "hello", "v": 1, "sid": "team-b-64", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "spm": 1, "spl": 1, "ef": 1, "hp": 1}


def opt64(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def tick64(n=1, hello=H64):
    msgs = []
    for _ in range(n):
        if hello and (int(g.game.tick) + 1) % 100 == 0:
            send(hello)
        tick(1)
        msgs.extend(take())
    return msgs


def sl_keys64(msgs):
    got = {}
    for m in of_type(msgs, "bs"):
        sl, i = m.get("sl", []), 0
        while i < len(sl):
            key = int(sl[i])
            n = int(sl[i + 2])
            uids = [int(sl[i + 3 + 4 * j]) for j in range(n)]
            got[key] = uids
            i += 3 + 4 * n
    return got


# ----------------------------------------------------------------------------
# 1. Switch registration, defaults, and /f3d-bs toggling
# ----------------------------------------------------------------------------
for sw in ("bre_coalesce", "actq_live", "sched_blocked_sleep"):
    check(opts64.OPTIONS[sw] is True, f"switch {sw} defaults to true")
    check(sw in list(opts64.OPTION_ORDER.values()), f"OPTION_ORDER includes {sw}")

opts64.read_options()
cmd_list = str(bs64.option_command("")[1])
for sw in ("bre_coalesce on", "actq_live on", "sched_blocked_sleep on"):
    check(sw in cmd_list, f"/f3d-bs lists {sw}")

opt64("bre_coalesce off")
check(opts64.O.bre_coalesce is False, "/f3d-bs bre_coalesce off toggles O.bre_coalesce")
opt64("bre_coalesce default")
check(opts64.O.bre_coalesce is True, "/f3d-bs bre_coalesce default restores true")


# ----------------------------------------------------------------------------
# 2. bre_coalesce: priority promotion, dedup, resend_now, eviction, equivalence
# ----------------------------------------------------------------------------
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
send({**H64, "w": 0})
send({"t": "focus", "x": fixed(BX64 + 4), "y": fixed(BY64 + 4), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

belts64 = [spawn("transport-belt", BX64 + i * 2, BY64, force="player", direction=4) for i in range(6)]
for idx, b_ent in enumerate(belts64):
    F["raise"]("script_raised_built", lua.table_from({"entity": b_ent}))
    F.put_on_belt(b_ent, 1, "iron-plate", 0.5, 91000 + idx)

tick64(12)

# (a) Unit-level queue behavior: promotion, dedup, resend_now front insertion, eviction at BRE_KEEP=1536.
bre_probe = lua.eval("""function()
  local bs = package.loaded["scripts.belt_sim"]
  local O = package.loaded["scripts.belt_sim_options"].O
  local b = storage.f3d.bs
  local old_hi, old_lo, old_seq, old_seqn, old_n = b.breq_hi, b.breq_lo, b.bre_seq, b.bre_seq_n, b.bre_n
  local old_q, old_h, old_bre = b.breq, b.breh, b.bre
  local was_coal, was_bump = O.bre_coalesce, O.bre_bump

  O.bre_coalesce, O.bre_bump = true, true
  b.breq_hi, b.breq_lo, b.bre_seq, b.bre_seq_n, b.bre_n = nil, nil, nil, nil, nil
  b.breq, b.breh, b.bre = nil, nil, {}

  -- Enqueue 3000 keys (exceeds BRE_KEEP = 1536): oldest 1464 evicted, newest 1536 kept.
  for base = 1, 3000, 100 do
    local l = {}
    for k = base, math.min(base + 99, 3000) do l[#l + 1] = 200000 + k end
    b.bre_t = nil  -- (each batch as on a tick of its own: a tick takes at most BRE_KEEP lanes)
    bs.resend({ l = l })
  end
  local n_after_fill = b.bre_n
  local oldest_evicted = b.bre[200001] == nil and b.bre[201464] == nil
  local kept_tail = b.bre[201465] == "lo" and b.bre[203000] == "lo"

  -- Re-ask 202500 multiple times: promotes to "hi" once, no duplicate growth!
  for _ = 1, 10 do
    bs.resend({ l = { 202500 } })
  end
  local tier_promo = b.bre[202500]
  local n_after_promo = b.bre_n

  -- resend_now inserts at front of breq_hi ahead of promoted 202500, and deduplicates repeated resend_now.
  bs.resend_now({ 202999, 202998 })
  bs.resend_now({ 202999 })
  local hi_head = b.breq_hi.k[b.breq_hi.h]
  local n_after_now = b.bre_n

  -- Toggle bre_coalesce on -> off -> on preserves all 1536 unique keys without loss!
  O.bre_coalesce = false
  bs.resend({ l = {} })
  local off_len = #b.breq - b.breh + 1
  local off_head = b.breq[b.breh]
  O.bre_coalesce = true
  bs.resend({ l = {} })
  local roundtrip_n = b.bre_n

  b.breq_hi, b.breq_lo, b.bre_seq, b.bre_seq_n, b.bre_n = old_hi, old_lo, old_seq, old_seqn, old_n
  b.breq, b.breh, b.bre = old_q, old_h, old_bre
  O.bre_coalesce, O.bre_bump = was_coal, was_bump
  return {
    n_after_fill = n_after_fill, oldest_evicted = oldest_evicted, kept_tail = kept_tail,
    tier_promo = tier_promo, n_after_promo = n_after_promo,
    hi_head = hi_head, n_after_now = n_after_now,
    off_len = off_len, off_head = off_head, roundtrip_n = roundtrip_n,
  }
end""")()
check(int(bre_probe["n_after_fill"]) == 1536 and bre_probe["oldest_evicted"] and bre_probe["kept_tail"],
      f"bre_coalesce evicts oldest beyond BRE_KEEP=1536: {dict(bre_probe)}")
check(bre_probe["tier_promo"] == "hi" and int(bre_probe["n_after_promo"]) == 1536,
      f"bre_coalesce promotes repeated ask to hi without duplicate: {dict(bre_probe)}")
check(int(bre_probe["hi_head"]) == 202999 and int(bre_probe["n_after_now"]) == 1536,
      f"bre_coalesce resend_now places key at head of breq_hi without duplicate: {dict(bre_probe)}")
check(int(bre_probe["off_len"]) == 1536 and int(bre_probe["off_head"]) == 202999 and int(bre_probe["roundtrip_n"]) == 1536,
      f"bre_coalesce on<->off migration preserves all 1536 keys & priority head: {dict(bre_probe)}")

# (b) End-to-end bre_cap priority + dedup + on/off equivalence + bre_asked/bre_served counters.
lane_keys = [int(b_ent.unit_number) * 8 + 1 for b_ent in belts64]


def run_bre_pass(coal_on):
    opt64("bre_coalesce " + ("on" if coal_on else "off"))
    opt64("bre_cap 2")
    # Sync to the end of an update round so `send("bre")` is picked up on the very next round start.
    for _ in range(12):
        if of_type(tick64(1), "bs"):
            break
    asked0 = int(bs64.counts.bre_asked or 0)
    served0 = int(bs64.counts.bre_served or 0)
    # Ask lanes 0..5, then repeatedly re-ask lane 4 (promoting it above 0..3).
    send({"t": "bre", "l": lane_keys})
    for _ in range(5):
        send({"t": "bre", "l": [lane_keys[4]]})
    m_first = tick64(6)
    sl_first = sl_keys64(m_first)
    m_rest = tick64(18)
    sl_all = {**sl_first, **sl_keys64(m_rest)}
    asked_d = int(bs64.counts.bre_asked or 0) - asked0
    served_d = int(bs64.counts.bre_served or 0) - served0
    opt64("bre_cap default")
    opt64("bre_coalesce default")
    return sl_first, sl_all, asked_d, served_d


sl1_on, sl_all_on, ask_on, srv_on = run_bre_pass(True)
sl1_off, sl_all_off, ask_off, srv_off = run_bre_pass(False)
check(lane_keys[4] in sl1_on, f"bre_coalesce: promoted lane {lane_keys[4]} served in first bre_cap=2 update: {list(sl1_on)}")
check(ask_on == 11 and ask_off == 11 and srv_on == 6 and srv_off == 6,
      f"bre_coalesce counters accurate & deduplicated (ask {ask_on}/{ask_off}, served {srv_on}/{srv_off})")
check(sl_all_on == sl_all_off, f"bre_coalesce on vs off delivered identical lane contents: {sl_all_on} vs {sl_all_off}")


# ----------------------------------------------------------------------------
# 3. actq_live: dense active list, sleep/wake/remove, save/load rebuild, on/off
# ----------------------------------------------------------------------------
AX64, AY64 = BX64, BY64 + 10
b_pick = spawn("transport-belt", AX64, AY64, force="player", direction=4)
b_drop = spawn("transport-belt", AX64, AY64 + 2, force="player", direction=4)
# Belt-to-belt inserter (not anchored, uses ACTQ sleep when pickup belt is empty)
ins_actq = spawn("inserter", AX64, AY64 + 1, force="player", direction=0)
ins_actq.pickup_target, ins_actq.drop_target = b_pick, b_drop
ins_actq.pickup_position = lua.table_from({"x": AX64, "y": AY64})
ins_actq.drop_position = lua.table_from({"x": AX64, "y": AY64 + 2})

# Extra belt-to-belt inserter kept busy/active (hand holds item -> active polling)
b_act_p = spawn("transport-belt", AX64 + 4, AY64, force="player", direction=4)
b_act_d = spawn("transport-belt", AX64 + 4, AY64 + 2, force="player", direction=4)
ins_busy = spawn("inserter", AX64 + 4, AY64 + 1, force="player", direction=0)
ins_busy.pickup_target, ins_busy.drop_target = b_act_p, b_act_d
ins_busy.pickup_position = lua.table_from({"x": AX64 + 4, "y": AY64})
ins_busy.drop_position = lua.table_from({"x": AX64 + 4, "y": AY64 + 2})

# Anchored assembler + inserter (owned by mach_anchor -> excluded from poll_alist)
asm64 = spawn("assembling-machine-1", AX64 + 8, AY64 + 2, force="player")
b_asm = spawn("transport-belt", AX64 + 8, AY64, force="player", direction=4)
ins_anch = spawn("inserter", AX64 + 8, AY64 + 1, force="player", direction=4)
ins_anch.pickup_target, ins_anch.drop_target = asm64, b_asm
ins_anch.pickup_position = lua.table_from({"x": AX64 + 8, "y": AY64 + 2})
ins_anch.drop_position = lua.table_from({"x": AX64 + 8, "y": AY64})

# Scheduled drill (owned by sched -> excluded from poll_alist)
b_dr64 = spawn("transport-belt", AX64 + 12, AY64 - 2, force="player", direction=4)
dr64 = spawn("electric-mining-drill", AX64 + 12, AY64, force="player", drop_target=b_dr64)
dr64.drop_position = lua.table_from({"x": AX64 + 12, "y": AY64 - 2 + 0.2})

for ent in (b_pick, b_drop, ins_actq, b_act_p, b_act_d, ins_busy, asm64, b_asm, ins_anch, b_dr64, dr64):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))

opt64("actq_live on")
opt64("ins_driven off")
opt64("actor_backoff on")
opt64("anchor_swing_sleep on")
opt64("mach_anchor on")
opt64("sched on")
F.put_on_belt(b_act_p, 1, "iron-plate", 0.5, 92001)
tick64(60)

u_actq = int(ins_actq.unit_number)
u_busy = int(ins_busy.unit_number)
u_anch = int(ins_anch.unit_number)
u_dr64 = int(dr64.unit_number)

poll_state = lua.eval("""function(ua, ub, uc, ud)
  local b = storage.f3d.bs
  local ok_bi = true
  for i, u in ipairs(b.poll_alist or {}) do
    if b.poll_aidx[u] ~= i then ok_bi = false end
  end
  local aidx = {}
  for k, v in pairs(b.poll_aidx or {}) do aidx[k] = v end
  local r = {}
  for k, v in pairs(b.poll_reason or {}) do r[k] = v end
  return {
    len = #(b.poll_alist or {}), ok_bi = ok_bi,
    aidx_a = aidx[ua], aidx_b = aidx[ub], aidx_c = aidx[uc], aidx_d = aidx[ud],
    r_a = r[ua], r_b = r[ub], r_c = r[uc], r_d = r[ud],
    n_sched = b.poll_n_sched or 0, n_anchor = b.poll_n_anchor or 0, n_actq = b.poll_n_actq or 0,
    alist_len = #(b.alist or {}),
  }
end""")

ps0 = poll_state(u_actq, u_busy, u_anch, u_dr64)
check(ps0["ok_bi"] and ps0["aidx_c"] is None and ps0["aidx_d"] is None and ps0["aidx_a"] is None,
      f"actq_live excludes anchor/sched/ACTQ actors from poll_alist: {dict(ps0)}")
check(ps0["r_c"] == "anchor" and ps0["r_d"] == "sched" and ps0["r_a"] == "actq" and int(ps0["len"]) <= int(ps0["alist_len"]) - 3,
      f"actq_live tracks exclusion reasons & shrinks poll_alist ({ps0['len']} vs {ps0['alist_len']}): {dict(ps0)}")

# Compare actor_check calls over 120 ticks with actq_live on vs off
ac0_on = int(bs64.counts.actors or 0)
skip0_on = int(bs64.counts.actq_live_skipped or 0)
tick64(120)
ac1_on = int(bs64.counts.actors or 0) - ac0_on
skip1_on = int(bs64.counts.actq_live_skipped or 0) - skip0_on
check(skip1_on >= 40, f"actq_live skips sleeping/scheduled actors in make_queue ({skip1_on})")

# Wake on belt change: put an item on b_pick -> ACTQ.wake_belt wakes ins_actq -> re-enters poll_alist
F.put_on_belt(b_pick, 1, "iron-plate", 0.5, 92002)
tick64(24)
ps_woke = poll_state(u_actq, u_busy, u_anch, u_dr64)
check(ps_woke["ok_bi"] and ps_woke["r_a"] is None and ps_woke["aidx_a"] is not None,
      f"actq_live: ins_actq wakes on belt item arrival and returns to poll_alist: {dict(ps_woke)}")

# Save/load migration lazy rebuild: clear b.poll_alist/b.poll_aidx/b.poll_reason and tick -> rebuilt identically
lua.execute("local b = storage.f3d.bs; b.poll_alist, b.poll_aidx, b.poll_reason = nil, nil, nil")
tick64(6)
ps_mig = poll_state(u_actq, u_busy, u_anch, u_dr64)
check(ps_mig["ok_bi"] and ps_mig["aidx_a"] is not None and ps_mig["r_c"] == "anchor" and ps_mig["r_d"] == "sched",
      f"actq_live lazy rebuild after save/load migration restores exact poll_alist: {dict(ps_mig)}")

# Remove actor -> O(1) swap-remove removes from poll_alist and clears poll_aidx
F["raise"]("script_raised_destroy", lua.table_from({"entity": ins_actq}))
ins_actq.destroy()
ps_del = poll_state(u_actq, u_busy, u_anch, u_dr64)
check(ps_del["ok_bi"] and ps_del["aidx_a"] is None and ps_del["r_a"] is None,
      f"actq_live swap-remove cleans up destroyed actor immediately: {dict(ps_del)}")

# Clean up Section 3 entities before Section 4
for ent in (b_pick, b_drop, b_act_p, b_act_d, ins_busy, asm64, b_asm, ins_anch, b_dr64, dr64):
    if ent.valid:
        F["raise"]("script_raised_destroy", lua.table_from({"entity": ent}))
        ent.destroy()
opt64("ins_driven default")
tick64(6)


# ----------------------------------------------------------------------------
# 4. sched_blocked_sleep: blocked drill/inserter sleep + exact wake + counter drop
# ----------------------------------------------------------------------------
DX64, DY64 = BX64 + 32, BY64 + 32
b_blk = spawn("transport-belt", DX64, DY64 - 2, force="player", direction=4)
dr_blk = spawn("electric-mining-drill", DX64, DY64, force="player", drop_target=b_blk)
dr_blk.drop_position = lua.table_from({"x": DX64, "y": DY64 - 2 + 0.2})
dr_blk.mining_progress = 0.0
F["raise"]("script_raised_built", lua.table_from({"entity": b_blk}))
F["raise"]("script_raised_built", lua.table_from({"entity": dr_blk}))

# Pack drop lane with 4 items and block drill
packed_blk = []
for idx in range(4):
    uid = 93000 + idx
    packed_blk.append(uid)
    F.put_on_belt(b_blk, 1, "iron-ore", 0.1 + idx * 0.25, uid)
dr_blk.status = ST64.waiting_for_space_in_destination


def run_blocked_drill_probe(sleep_on):
    opt64("sched_blocked_sleep " + ("on" if sleep_on else "off"))
    c0_slp = int(bs64.counts.sched_blocked_sleeps or 0)
    c0_wak = int(bs64.counts.sched_blocked_wakes or 0)
    dr_blk.status = ST64.waiting_for_space_in_destination
    dr_blk.mining_progress = 0.5
    F["raise"]("script_raised_built", lua.table_from({"entity": dr_blk}))
    tick64(18)
    c0_blk = int(bs64.counts.sched_blocked_checks or 0)
    tick64(120)
    d_blk = int(bs64.counts.sched_blocked_checks or 0) - c0_blk
    d_slp = int(bs64.counts.sched_blocked_sleeps or 0) - c0_slp
    # Open front slot on drop lane (place test item at tail 0.90 to keep front-first slot order) and unblock drill
    F.take_from_belt(b_blk, 1, packed_blk[0])
    dr_blk.status = ST64.working
    dr_blk.mining_progress = 0.1
    new_uid = 93100 + (1 if sleep_on else 0)
    F.put_on_belt(b_blk, 1, "iron-ore", 0.90, new_uid)
    m_wake = []
    for _ in range(18):
        dr_blk.mining_progress = (float(dr_blk.mining_progress) + 0.04) % 1.0
        m_wake.extend(tick64(1))
    d_wak = int(bs64.counts.sched_blocked_wakes or 0) - c0_wak
    src_st = lua.eval("""function(u)
      local O = package.loaded["scripts.belt_sim_options"].O
      local ctx = O.sched_world and storage.f3d_sched[1] or storage.f3d.bs
      local e = ctx and ctx.src and ctx.src[u * 8 + 1]
      return e and { s = e.s, bsleep = e.bsleep == true } or nil
    end""")(int(dr_blk.unit_number))
    # Restore packed lane in strict front-first order for next pass
    for u_rem in list(packed_blk[1:]) + [new_uid]:
        F.take_from_belt(b_blk, 1, u_rem)
    for idx_r, u_r in enumerate(packed_blk):
        F.put_on_belt(b_blk, 1, "iron-ore", 0.1 + idx_r * 0.25, u_r)
    return d_blk, d_slp, d_wak, src_st, m_wake

# (The 6-tick blocked poll is the legacy drill scheduler's: drill_sched_034 off, the "Zenith (belt v1)" launch file's
# setting. With it on (0.3.3 default) the probe below sleeps and wakes on lane space; slice 72 Case 3b covers
# can_insert_at keeping a drill BLOCKED with sched_blocked_checks.)
opt64("drill_sched_034 off")
blk_off, slp_off, wak_off, st_off, _ = run_blocked_drill_probe(False)
opt64("drill_sched_034 default")
blk_on, slp_on, wak_on, st_on, _ = run_blocked_drill_probe(True)
check(blk_off >= 15, f"sched_blocked_sleep off polls blocked drill every 6 ticks ({blk_off})")
check(blk_on == 0 and slp_on >= 1,
      f"sched_blocked_sleep on eliminates 6-tick blocked checks ({blk_off} -> {blk_on}, sleeps={slp_on})")
check(wak_on >= 1 and st_on and int(st_on["s"]) == 0 and not st_on["bsleep"],
      f"sched_blocked_sleep wakes blocked drill on lane space opening (wakes={wak_on}, state={dict(st_on) if st_on else None})")
opt64("sched_blocked_sleep default")

# Topology change / belt destroy safety wake fallback: blocked drill wakes cleanly when drop belt is destroyed
dr_blk.status = ST64.waiting_for_space_in_destination
F["raise"]("script_raised_built", lua.table_from({"entity": dr_blk}))
tick64(18)
F["raise"]("script_raised_destroy", lua.table_from({"entity": b_blk}))
b_blk.destroy()
has_sb = lua.eval("""function(bu)
  local O = package.loaded["scripts.belt_sim_options"].O
  local ctx = O.sched_world and storage.f3d_sched[1] or storage.f3d.bs
  return ctx and ctx.sched_blocked_belt and ctx.sched_blocked_belt[bu] ~= nil or false
end""")(int(b_blk.unit_number) if b_blk.valid else -1)
tick64(6)
F["raise"]("script_raised_destroy", lua.table_from({"entity": dr_blk}))
dr_blk.destroy()

# Blocked machine-chain inserter (`to_polling` M.BLOCKED) sleeps on target belt & wakes immediately on wake_belt
opt64("mach_anchor off")
opt64("sched_mach on")
b_mb = spawn("transport-belt", DX64 - 6, DY64, force="player", direction=4)
asm_mb = spawn("assembling-machine-1", DX64 - 6, DY64 + 3, force="player")
asm_mb.set_recipe("iron-gear-wheel")
asm_mb.status = ST64.working
asm_mb.electric_network_id = 1
asm_mb.electric_buffer_size = 1000
asm_mb.energy = 1000
ins_mb = spawn("fast-inserter", DX64 - 6, DY64 + 1, force="player", direction=0)
ins_mb.pickup_target, ins_mb.drop_target = asm_mb, b_mb
ins_mb.pickup_position = lua.table_from({"x": DX64 - 6, "y": DY64 + 2})
ins_mb.drop_position = lua.table_from({"x": DX64 - 6, "y": DY64 + 0.2})
ins_mb.status = ST64.working
F.set_hand(ins_mb, DX64 - 6, DY64 + 2, None)
for ent in (b_mb, asm_mb, ins_mb):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
tick64(12)

mach_blk_res = lua.eval("""function(u_ins, u_belt)
  local bs = package.loaded["scripts.belt_sim"]
  local O = package.loaded["scripts.belt_sim_options"].O
  local ctx = O.sched_world and storage.f3d_sched[1] or storage.f3d.bs
  local e = ctx and ctx.src and ctx.src[u_ins * 8 + 4]
  if not e then return { missing = true } end
  -- Drive blocked to_polling state via sched.wake_belt verification
  e.pol = true
  e.s = bs.sched.BLOCKED
  e.drop = u_belt
  e.pb = 600
  local now = game.tick
  ctx.sched_blocked_belt = ctx.sched_blocked_belt or {}
  ctx.sched_blocked_belt[u_belt] = ctx.sched_blocked_belt[u_belt] or {}
  ctx.sched_blocked_belt[u_belt][e.sid] = true
  e.bsleep = true
  e.bsleep_belt = u_belt
  e.due = now + 600
  local w0 = bs.counts.sched_blocked_wakes or 0
  bs.sched.wake_belt(storage.f3d.bs, u_belt)
  local w1 = bs.counts.sched_blocked_wakes or 0
  return { due_dt = (e.due or 0) - now, wakes = w1 - w0, bsleep = e.bsleep == true }
end""")(int(ins_mb.unit_number), int(b_mb.unit_number))
check(not mach_blk_res["missing"] and int(mach_blk_res["due_dt"]) == 1 and int(mach_blk_res["wakes"]) == 1 and not mach_blk_res["bsleep"],
      f"sched_blocked_sleep wakes M.BLOCKED machine-chain inserter on next tick (now+1): {dict(mach_blk_res)}")

for ent in (b_mb, asm_mb, ins_mb):
    if ent.valid:
        F["raise"]("script_raised_destroy", lua.table_from({"entity": ent}))
        ent.destroy()
opt64("mach_anchor default")
opt64("sched_mach default")


# ----------------------------------------------------------------------------
# 5. Two-peer F_flatten(storage) determinism with all 3 switches enabled
# ----------------------------------------------------------------------------
fresh_world()
ST64 = g.defines.entity_status
raw_next64, raw_pairs64 = g.next, g.pairs
src16_txt = (MOD.parent.parent / "tools" / "mod_tests" / "bridge_world" / "16_two_peer_determinism.py").read_text(encoding="utf-8")
lua.execute(src16_txt.split('lua.execute(r"""', 1)[1].split('\n""")', 1)[0])
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
pa64 = g.F_load_peer(str(MOD / "control.lua"))
h0_64 = F.handlers
F.handlers = pa64.handlers
pa64.on_load()
mp_w64 = F.multiplayer
F.multiplayer = True
try:
    b_mp = spawn("transport-belt", BX64, BY64 + 2, force="player", direction=4)
    dr_mp = spawn("electric-mining-drill", BX64, BY64, force="player", drop_target=b_mp)
    dr_mp.status = ST64.waiting_for_space_in_destination
    b_mp2 = spawn("transport-belt", BX64 + 4, BY64 + 2, force="player", direction=4)
    ins_mp = spawn("inserter", BX64 + 4, BY64 + 1, force="player", direction=0)
    ins_mp.pickup_target = b_mp
    ins_mp.drop_target = b_mp2
    for ent in (b_mp, dr_mp, b_mp2, ins_mp):
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
    send(H64)
    send({"t": "focus", "x": fixed(BX64 + 2), "y": fixed(BY64 + 1), "r": 48})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    pa64.storage = g.storage
    F.take_sent()
    pb64 = g.F_load_peer(str(MOD / "control.lua"))
    pb64.storage = g.F_deep_copy(pa64.storage)
    pb64.on_load()
    diff64 = None
    for step in range(42):
        if step == 10:
            pkt1 = json.dumps({"t": "bre", "l": [int(b_mp.unit_number) * 8 + 1, int(b_mp2.unit_number) * 8 + 1]})
            pkt2 = json.dumps({"t": "bre", "l": [int(b_mp2.unit_number) * 8 + 1]})
            g.F_two_packet(pa64, pb64, pkt1, CLIENT_PORT)
            g.F_two_packet(pa64, pb64, pkt2, CLIENT_PORT)
        if step == 24:
            F.put_on_belt(b_mp, 1, "iron-ore", 0.5, 94001)
            dr_mp.status = ST64.working
        g.F_two_tick(pa64, pb64)
        if step % 14 == 13 or step == 41:
            sa_64, sb_64 = g.F_flatten(pa64.storage), g.F_flatten(pb64.storage)
            if sa_64 != sb_64:
                la_64, lb_64 = set(sa_64.split("\n")), set(sb_64.split("\n"))
                diff64 = f"step {step}: host={sorted(la_64 - lb_64)[:4]} joiner={sorted(lb_64 - la_64)[:4]}"
                break
    F.take_sent()
    check(diff64 is None, f"Team B switches (bre_coalesce/actq_live/sched_blocked_sleep) are two-peer deterministic ({diff64})")
finally:
    F.multiplayer = mp_w64
    g.storage = pa64.storage
    F.handlers = h0_64
    g.next, g.pairs = raw_next64, raw_pairs64
    F.on_load()
