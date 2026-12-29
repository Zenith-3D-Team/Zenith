# Bridge test slice 15_splitter_fixes.py
# Verifies all 4 phases of bridge-side splitter + full-lane desync fixes:
# - perf.lua: splitter_fix default on, in ORDER, /f3d-perf command toggle
# - belt_sim_write.lua: always-on stride-2 sh splitting under near_spool (even-length pairs + part_bin)
# - belt_sim_options.lua: far_ring >= 64 at rate >= 2/3, b.cut bmin >= 48 at rate >= 3 (on vs off)
# - belt_sim_watch.lua / belt_sim.lua:
#   - hint_left(b) allows scaled hints under b.cut, checks hint_left before hint_ids, skips sx/hint_ids in far_tier
#   - far_split() keeps viewport splitters in near_w ahead of non-splitter tails
#   - bre read_runs runs across far_edge when splitter_fix=True (vs skipped when False)
#   - xtick >= xcap suppresses only extra reads without aborting steady near_w watches / drift
#   - two_call disabled on active splitter inputs; hold_inputs checks IDs for n >= 1 near exit (p1 <= GAP);
#     quiet_first / watch_lane do not skip held splitter inputs while keeping outputs/empty splitters quiet
#   - splitter_extra sync via rec[18] (control behavior) & rec[19] (configure_listeners) emits lm without rec[5]
# - belt_items.lua: far_read() samples splitter output lines (5..8 paired by side, 3..4 for lane-splitter)
# - Determinism / storage-only state checks across ticks

sf_perf = g.package.loaded["scripts.perf"]
sf_bs = g.package.loaded["scripts.belt_sim"]
sf_opts = g.package.loaded["scripts.belt_sim_options"]
sf_write = g.package.loaded["scripts.belt_sim_write"]
sf_bi = g.package.loaded["scripts.belt_items"]
sf_tracker = g.package.loaded["scripts.tracker"]

sf_saved_focus = (int(g.storage.f3d.focus.x), int(g.storage.f3d.focus.y), int(g.storage.f3d.focus.r))
sf_saved_bud = int(g.storage.f3d.bud.limit)
sf_saved_detail_r = int(g.settings["global"]["f3d-detail-radius"].value)
sf_saved_detail_i = int(g.settings["global"]["f3d-detail-interval"].value)
sf_saved_extra = sf_bs.extra_units
sf_saved_hint = sf_bs.hint_units
sf_saved_pc = sf_bs.pc_every
sf_ents = []


def sf_set_perf(**switches):
    if not switches:
        g.storage.f3d_perf = None
    else:
        g.storage.f3d_perf = lua.table_from(switches)


def sf_tick(n=1):
    for _ in range(n):
        if int(g.game.tick) % 200 == 0:
            send({"t": "hello", "v": 1, "sid": "sf1", "w": 1, "z": 1, "bl": 1, "bs": 1})
        tick(1)


# 1. perf.lua switch registration & /f3d-perf command.
check(bool(sf_perf.OPTIONS["splitter_fix"]) is True, "perf.lua: splitter_fix defaults to true")
check("splitter_fix" in list(sf_perf.ORDER.values()), "perf.lua: splitter_fix listed in ORDER")
check(bool(sf_perf.on("splitter_fix")) is True, "perf.on('splitter_fix') defaults to true")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "splitter_fix off"}))
check(bool(sf_perf.on("splitter_fix")) is False, "/f3d-perf splitter_fix off disables splitter_fix")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "splitter_fix default"}))
check(bool(sf_perf.on("splitter_fix")) is True, "/f3d-perf splitter_fix default restores splitter_fix")

# 2. belt_sim_write.lua: near_spool stride-2 sh split preserves [key, tick] pairs (even length, intact ticks, part_bin OK).
write_res = lua.eval("""function()
  local W = package.loaded["scripts.belt_sim_write"]
  local T = package.loaded["scripts.transport"]
  W.set_raw(true)
  local b = {
    scan = {
      fx = 0, fy = 0,
      idx = { [100] = 1, [200] = 2 },
      rings = { 5, 200 },
    },
    belts = {
      [100] = { nil, 5, 0 },
      [200] = { nil, 200, 0 },
    },
  }
  -- Note: tick 1600 -> floor((1600-1)/8) = 199 (outside near_r=96) while key 801 -> unit 100 (near)!
  -- And tick 800 -> floor((800-1)/8) = 99 (inside near_r=96) while key 1601 -> unit 200 (far)!
  -- Old byte-by-byte loop split [801, 1600] across sh_n and sh_o and corrupted pairs.
  local p = {
    dl = {}, of = {}, lm = {}, sl = {}, qu = {}, ew = {},
    sh = { 801, 1600, 1601, 800, 802, 1604, 1602, 804 },
    pc = {}, sx = {},
  }
  local parts, head, scalars = W.build_parts(b, p, 6, 64, 10, false, 4, true, 96)
  local sh_parts = {}
  local bin_ok = true
  for k = 1, #parts do
    local part = parts[k]
    if #part.sh > 0 then
      local flat = {}
      for r = 1, #part.sh, 3 do
        for y = part.sh[r + 1], part.sh[r + 2] do
          flat[#flat + 1] = part.sh[r][y]
        end
      end
      sh_parts[#sh_parts + 1] = flat
    end
    local ok = pcall(W.part_bin, scalars, 500, k, part, 4)
    if not ok then
      bin_ok = false
    end
  end
  W.set_raw(T.binary(2))
  return { sh_parts, bin_ok }
end""")()
sh_parts_py = to_py(write_res[1])
check(write_res[2] is True and len(sh_parts_py) == 2
      and sh_parts_py[0] == [801, 1600, 802, 1604]
      and sh_parts_py[1] == [1601, 800, 1602, 804],
      f"belt_sim_write near_spool keeps sh [key, tick] pairs intact & part_bin valid: {sh_parts_py}, bin_ok={write_res[2]}")

# 3. belt_sim_options.lua: screen_ring(), effective_far_tier() (including focus.vr & rate=0) & bound bmin.
# (With view_pace 3, call_pace's own cuts; by default every belt on screen is in the near tier: 86_view_pace.py.)
sf_set_perf()
g.storage.f3d_bs = lua.table_from({"view_pace": 3})
sf_opts.read_options()
send({"t": "rate", "l": 3})
check(tuple(sf_opts.effective_far_tier()) == (True, 28, 120),
      f"call_pace=True splitter_fix=True effective_far_tier rate 3 (default screen_ring): {tuple(sf_opts.effective_far_tier())}")
send({"t": "focus", "x": fixed(0), "y": fixed(0), "r": 96, "vr": 44})
check(tuple(sf_opts.effective_far_tier()) == (True, 28, 120),
      f"call_pace=True splitter_fix=True effective_far_tier caps zoomed-out vr=44 at 28 under rate 3: {tuple(sf_opts.effective_far_tier())}")
send({"t": "focus", "x": fixed(0), "y": fixed(0), "r": 96, "vr": 22})
check(tuple(sf_opts.effective_far_tier()) == (True, 22, 120),
      f"call_pace=True splitter_fix=True effective_far_tier follows focus.vr=22: {tuple(sf_opts.effective_far_tier())}")
g.storage.f3d_bs = None
sf_opts.read_options()
send({"t": "rate", "l": 0})
lua.execute("storage.f3d.near_r = 128")
check(tuple(sf_opts.effective_far_tier()) == (False, 96, 1200),
      f"splitter_fix=True effective_far_tier keeps far_tier off at rate 0 even with vr & large near_r: {tuple(sf_opts.effective_far_tier())}")
send({"t": "focus", "x": fixed(0), "y": fixed(0), "r": 96})
send({"t": "rate", "l": 3})
lua.execute("storage.f3d.near_r = nil")
sf_set_perf(splitter_fix=False)
check(tuple(sf_opts.effective_far_tier()) == (True, 28, 120),
      f"call_pace=True splitter_fix=False effective_far_tier rate 3: {tuple(sf_opts.effective_far_tier())}")
sf_set_perf(call_pace=False)
check(tuple(sf_opts.effective_far_tier()) == (True, 32, 250),
      f"call_pace=False splitter_fix=True effective_far_tier rate 3 (default screen_ring): {tuple(sf_opts.effective_far_tier())}")
send({"t": "focus", "x": fixed(0), "y": fixed(0), "r": 96, "vr": 44})
check(tuple(sf_opts.effective_far_tier()) == (True, 44, 250),
      f"call_pace=False splitter_fix=True effective_far_tier allows zoomed-out vr=44 at rate 3: {tuple(sf_opts.effective_far_tier())}")
send({"t": "focus", "x": fixed(0), "y": fixed(0), "r": 96, "vr": 22})
check(tuple(sf_opts.effective_far_tier()) == (True, 22, 250),
      f"call_pace=False splitter_fix=True effective_far_tier follows focus.vr=22: {tuple(sf_opts.effective_far_tier())}")
send({"t": "focus", "x": fixed(0), "y": fixed(0), "r": 96})
sf_set_perf(call_pace=False, splitter_fix=False)
check(tuple(sf_opts.effective_far_tier()) == (True, 36, 250),
      f"call_pace=False splitter_fix=False effective_far_tier rate 3: {tuple(sf_opts.effective_far_tier())}")
sf_set_perf()

g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
lua.execute("storage.f3d.near_r = 96")
b_cut_on = lua.table_from({})
for _ in range(40):
    sf_opts.bound(b_cut_on, 999999, 1, False, sf_bs)
send({"t": "focus", "x": fixed(0), "y": fixed(0), "r": 96, "vr": 24})
b_cut_vr = lua.table_from({})
for _ in range(40):
    sf_opts.bound(b_cut_vr, 999999, 1, False, sf_bs)
send({"t": "focus", "x": fixed(0), "y": fixed(0), "r": 96})
sf_set_perf(splitter_fix=False)
b_cut_off = lua.table_from({})
for _ in range(40):
    sf_opts.bound(b_cut_off, 999999, 1, False, sf_bs)
sf_set_perf()
check(int(b_cut_on["cut"]) == 32 and int(b_cut_vr["cut"]) == 24 and int(b_cut_off["cut"]) == 32,
      f"b.cut floor at rate 3: default->{b_cut_on['cut']}, vr=24->{b_cut_vr['cut']}, off->{b_cut_off['cut']}")
lua.execute("storage.f3d.near_r = nil")

# Setup world around (9200.5, 9200.5) for live belt_sim tests.
sx0, sy0 = 9200.5, 9200.5
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
send({"t": "bye"})
tick(1)
take()
send({"t": "hello", "v": 1, "sid": "sf1", "w": 0, "z": 1, "bl": 1, "bs": 1})
send({"t": "focus", "x": fixed(sx0), "y": fixed(sy0), "r": 96})
send({"t": "bfar", "r": 0, "n": 96, "m": 0})
send({"t": "budget", "u": 300})
send({"t": "rate", "l": 0})
sf_bs.reset()

# 4 & 5. hint_left under b.cut, far_tier skipping sx/hint_ids, and far_split ordering near_w splitters ahead of tails.
sp_near = spawn("splitter", sx0 + 4, sy0, force="player", direction=4, lines=8)
sp_far = spawn("splitter", sx0 + 70, sy0, force="player", direction=4, lines=8)
b_spot = spawn("transport-belt", sx0 + 2, sy0 + 4, force="player", direction=4)
ins_spot = spawn("inserter", sx0 + 2, sy0 + 5, force="player")
ins_spot.pickup_target = b_spot
b_plain = spawn("transport-belt", sx0 + 10, sy0 + 4, force="player", direction=4)
b_plain2 = spawn("transport-belt", sx0 + 11, sy0 + 4, force="player", direction=4)
F.link_belts(b_plain, b_plain2)
sf_ents.extend([sp_near, sp_far, b_spot, ins_spot, b_plain, b_plain2])

# Mixed items on sp_near output 6 and sp_far output 6 so hints are eligible when changed.
for e in (sp_near, sp_far, b_spot, ins_spot, b_plain, b_plain2):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
F.put_on_belt(sp_near, 6, "iron-plate", 0.125, 15001)
F.put_on_belt(sp_near, 6, "copper-plate", 0.375, 15002)
F.put_on_belt(sp_far, 6, "iron-plate", 0.125, 15003)
F.put_on_belt(sp_far, 6, "copper-plate", 0.375, 15004)
sf_tick(30)
take()

# Rate 3: far_ring=64 -> sp_near (dist 4) is in near_w ahead of non-splitter tails, sp_far (dist 70) is in far_tier.
g.storage.f3d_bs = lua.table_from({"ins_driven": False})
sf_opts.read_options()
send({"t": "rate", "l": 3})
sf_tick(12)
take()
ft = g.storage.f3d.bs.ft
near_list = list(to_py(ft.near_w)) if ft else []
far_list = list(to_py(ft.units)) if ft else []
u_sp_near, u_sp_far, u_spot = int(sp_near.unit_number), int(sp_far.unit_number), int(b_spot.unit_number)
check(u_sp_near in near_list and u_sp_far in far_list and near_list.index(u_sp_near) < near_list.index(u_spot),
      f"far_split prioritizes near_w splitter ({u_sp_near}) ahead of spot ({u_spot}), far splitter ({u_sp_far}) in far_tier: near={near_list}, far={far_list}")
g.storage.f3d_bs = None
sf_opts.read_options()

# Move packed output on sp_near with b.cut = 48 (still inside near_w since far_ring = 64):
# hint_left allows hints up to scaled cap (200) and sp_near emits sx, while sp_far in far_tier skips sx/hint_ids.
bs_st = g.storage.f3d.bs
while bs_st.round is not None:
    sf_tick(1)
take()
hid0_cnt = int(sf_bs.counts.hint_ids or 0)
F.move_on_belt(sp_near, 6, 15001, None)
F.move_on_belt(sp_near, 6, 15002, 0.125)
F.put_on_belt(sp_near, 6, "iron-plate", 0.375, 15005)
F.move_on_belt(sp_far, 6, 15003, None)
F.move_on_belt(sp_far, 6, 15004, 0.125)
F.put_on_belt(sp_far, 6, "iron-plate", 0.375, 15006)
for _ in range(18):
    bs_st.cut = 48
    sf_tick(1)
bs_st.cut = None
msgs_cut = bs_of(take())
sx_near_rows = [r for r in msgs_cut["sx"] if r[0] == u_sp_near]
sx_far_rows = [r for r in msgs_cut["sx"] if r[0] == u_sp_far]
check(len(sx_near_rows) > 0 and len(sx_far_rows) == 0 and int(sf_bs.counts.hint_ids or 0) > hid0_cnt,
      f"b.cut scaled hint_left emits sx for near splitter ({len(sx_near_rows)}) and skips far_tier splitter ({len(sx_far_rows)})")

# When r.hx >= scaled cap (200 under b.cut), hint_left returns false BEFORE spending hint_ids.
while bs_st.round is not None:
    sf_tick(1)
take()
sf_tick(1)  # start new non-due round (period=6, so tick 1 leaves bs_st.round active)
check(bs_st.round is not None, "round started on non-due tick for hint_left cap check")
bs_st.cut = 48
bs_st.round.hx = 200
hid_before_cap = int(sf_bs.counts.hint_ids or 0)
sx_before_cap = int(sf_bs.counts.sx or 0)
F.move_on_belt(sp_near, 6, 15002, None)
F.move_on_belt(sp_near, 6, 15005, 0.125)
F.put_on_belt(sp_near, 6, "copper-plate", 0.375, 15007)
while bs_st.round is not None:
    bs_st.cut = 48
    sf_tick(1)
bs_st.cut = None
take()
check(int(sf_bs.counts.hint_ids or 0) == hid_before_cap and int(sf_bs.counts.sx or 0) == sx_before_cap,
      f"hint_left checked before hint_ids: capped at hx=200 under b.cut (ids {hid_before_cap}->{sf_bs.counts.hint_ids}, sx {sx_before_cap}->{sf_bs.counts.sx})")
send({"t": "rate", "l": 0})
sf_tick(12)
take()

# 6. bre read_runs past far_edge with splitter_fix=True vs skipped with False.
chain_far = [spawn("transport-belt", sx0 + 68 + k, sy0 + 8, force="player", direction=4) for k in range(3)]
for k in range(2):
    F.link_belts(chain_far[k], chain_far[k + 1])
for e in chain_far:
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))
sf_ents.extend(chain_far)
for k, b_ch in enumerate(chain_far):
    for p_i, pos in enumerate((0.1, 0.35, 0.6, 0.85)):
        F.put_on_belt(b_ch, 1, "iron-plate", pos, 15100 + k * 10 + p_i)
g.storage.f3d_bs = lua.table_from({"far_tier": True, "far_ring": 4, "far_units": 200})
sf_opts.read_options()
sf_tick(30)
take()
far_key = int(chain_far[1].unit_number) * 8 + 1
rr0 = int(sf_bs.counts.r_run or 0)
send({"t": "bre", "l": [far_key]})
sf_tick(6)
take()
rr_on = int(sf_bs.counts.r_run or 0)
sf_set_perf(splitter_fix=False)
send({"t": "bre", "l": [far_key]})
sf_tick(6)
take()
rr_off = int(sf_bs.counts.r_run or 0)
sf_set_perf()
g.storage.f3d_bs = None
sf_opts.read_options()
check(rr_on > rr0 and rr_off == rr_on,
      f"bre read_runs across far_edge: splitter_fix=True runs ({rr0}->{rr_on}), False skips ({rr_on}->{rr_off})")

# 7. xtick >= xcap suppresses only extra reads, does NOT abort steady near_w / drift.
while g.storage.f3d.bs.round is not None:
    sf_tick(1)
take()
sf_saved_quiet = sf_bs.quiet_ticks
sf_bs.quiet_ticks = 0
sf_bs.extra_units = 1
sf_bs.pc_every = 1
g.storage.f3d_bs = lua.table_from({"quiet_first": False, "quiet_pc": False})
sf_opts.read_options()
near_ask_key = int(b_plain.unit_number) * 8 + 1
for p_i, pos in enumerate((0.1, 0.35, 0.6, 0.85)):
    F.put_on_belt(b_plain, 1, "iron-plate", pos, 15200 + p_i)
    F.put_on_belt(b_plain2, 1, "iron-plate", pos, 15210 + p_i)
sf_tick(12)
take()
while g.storage.f3d.bs.round is not None:
    sf_tick(1)
take()
send({"t": "bre", "l": [near_ask_key]})
chk0 = int(sf_bs.counts.checked or 0)
pc0 = int(sf_bs.counts.pc or 0)
sf_tick(1)  # single non-due tick: seg 2 hits xtick>=xcap=1, seg 3/4 must still run on this same tick!
chk_on = int(sf_bs.counts.checked or 0)
pc_on = int(sf_bs.counts.pc or 0)
while g.storage.f3d.bs.round is not None:
    sf_tick(1)
take()
# Compare against splitter_fix=False on same setup:
sf_set_perf(splitter_fix=False)
send({"t": "bre", "l": [near_ask_key]})
chk1 = int(sf_bs.counts.checked or 0)
pc1 = int(sf_bs.counts.pc or 0)
sf_tick(1)
chk_off = int(sf_bs.counts.checked or 0)
pc_off = int(sf_bs.counts.pc or 0)
sf_set_perf()
sf_bs.extra_units = sf_saved_extra
sf_bs.pc_every = sf_saved_pc
sf_bs.quiet_ticks = sf_saved_quiet
g.storage.f3d_bs = None
sf_opts.read_options()
while g.storage.f3d.bs.round is not None:
    sf_tick(1)
take()
check(chk_on > chk0 and pc_on > pc0 and chk_off == chk1 and pc_off == pc1,
      f"xtick non-abort: splitter_fix=True keeps near_w/drift running (chk {chk0}->{chk_on}, pc {pc0}->{pc_on}) vs False aborted (chk {chk1}->{chk_off}, pc {pc1}->{pc_off})")

# 8. two_call disabled on active splitter inputs; hold_inputs ID check for n == 1 near exit (p1 <= GAP);
#    quiet_first does NOT skip splitter while any input lane is held (rec[14]).
sp_hold = spawn("splitter", sx0 + 6, sy0 - 4, force="player", direction=4, lines=8)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_hold}))
u_hold = int(sp_hold.unit_number)
sf_ents.append(sp_hold)
# Two items on input 1: test back item move caught immediately despite two_call=True.
F.put_on_belt(sp_hold, 1, "iron-plate", 0.125, 15301)
F.put_on_belt(sp_hold, 1, "iron-plate", 0.375, 15302)
sf_tick(12)
take()
F.move_on_belt(sp_hold, 1, 15302, 0.5)  # move back item only (count and p1 unchanged)
sf_tick(6)
sl_back = bs_of(take())["sl"]
check((u_hold * 8 + 1) in sl_back,
      f"two_call disabled on active splitter input: back item move caught immediately in sl: {sorted(sl_back.keys())}")

# Single item near exit (n=1, p1=0.125 -> 32 <= GAP=64) on input 2: stays unskipped by quiet_first, keeps emitting sh,
# and catches unique_id swap at identical p1 and total.
F.put_on_belt(sp_hold, 2, "iron-plate", 0.125, 15310)
sf_tick(12)
take()
sh_ticks = []
for _ in range(5):  # past quiet_after=3 updates (30 ticks): quiet_first must NOT skip sp_hold
    sf_tick(6)
    got_sh = bs_of(take())["sh"]
    if (u_hold * 8 + 2) in got_sh:
        sh_ticks.append(got_sh[u_hold * 8 + 2])
check(len(sh_ticks) == 5,
      f"quiet_first / watch_lane do not skip held splitter input (5/5 updates emitted sh): {sh_ticks}")

# Swap unique_id at identical p1=0.125, total=1 on input 2:
F.move_on_belt(sp_hold, 2, 15310, None)
F.put_on_belt(sp_hold, 2, "iron-plate", 0.125, 15311)
sf_tick(6)
swap_on = bs_of(take())
check((u_hold * 8 + 2) in swap_on["sl"] and (u_hold * 8 + 2) not in swap_on["sh"],
      f"hold_inputs catches single-item swap near exit (p1<=GAP): sl={sorted(swap_on['sl'])}, sh={swap_on['sh']}")

# Contrast with splitter_fix=False: single-item swap at identical p1/total is missed (emits sh instead of sl).
sf_set_perf(splitter_fix=False)
F.move_on_belt(sp_hold, 2, 15311, None)
F.put_on_belt(sp_hold, 2, "iron-plate", 0.125, 15312)
sf_tick(6)
swap_off = bs_of(take())
sf_set_perf()
check((u_hold * 8 + 2) in swap_off["sh"] and (u_hold * 8 + 2) not in swap_off["sl"],
      f"splitter_fix=False misses single-item swap near exit (emits sh): sl={sorted(swap_off['sl'])}, sh={swap_off['sh']}")

# 9. splitter_extra sync & rec[5] removal on wired splitter + configure_listeners meta_wake.
sp_wired = spawn("splitter", sx0 + 8, sy0 - 4, force="player", direction=4, lines=8)
u_wired = int(sp_wired.unit_number)
F.belt_behaviors[sp_wired] = lua.table_from({"enabled": True})
F["raise"]("script_raised_built", lua.table_from({"entity": sp_wired}))
sf_ents.append(sp_wired)
sf_tick(12)
take()
rec_w = g.storage.f3d.bs.belts[u_wired]
check(rec_w is not None and rec_w[5] is None and rec_w[18] is not None
      and g.storage.f3d.bs.cset[u_wired] is None,
      f"wired splitter stores rec[18]=behavior without rec[5]: rec5={rec_w and rec_w[5]}, rec18={rec_w and rec_w[18]}")

# Circuit/property change on wired splitter triggers lm with updated splitter_extra.
of_before = int(sf_bs.counts.of or 0)
sp_wired.splitter_output_priority = "left"
sp_wired.splitter_filter = lua.table_from({"name": "iron-plate"})
sf_tick(18)  # within quiet_ticks (12) + update period (6)
lm_circuit = bs_of(take())["lm"]
check((u_wired * 8 + 1) in lm_circuit and lm_circuit[u_wired * 8 + 1][9] > 3
      and int(sf_bs.counts.of or 0) == of_before,
      f"wired splitter priority/filter change emits lm without polling of: lm={lm_circuit.get(u_wired * 8 + 1)}")

# Unwired splitter configured via GUI/paste (tracker.configured) sets rec[19] meta_wake and emits lm immediately.
sp_gui = spawn("splitter", sx0 + 10, sy0 - 4, force="player", direction=4, lines=8)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_gui}))
u_gui = int(sp_gui.unit_number)
sf_ents.append(sp_gui)
sf_tick(30)  # let it settle & go quiet
take()
sp_gui.splitter_input_priority = "right"
sf_tracker.configured(sp_gui)
sf_tick(6)
lm_gui = bs_of(take())["lm"]
check((u_gui * 8 + 1) in lm_gui and lm_gui[u_gui * 8 + 1][9] == 2,
      f"configure_listeners wakes splitter and emits lm with new splitter_extra=2: {lm_gui.get(u_gui * 8 + 1)}")

# 9b. Dead-stopped backed-up splitter sleeps via quiet_first (no sh spam) while active output emits piggybacked pc.
sp_full = spawn("splitter", sx0 + 12, sy0 - 4, force="player", direction=4, lines=8)
F["raise"]("script_raised_built", lua.table_from({"entity": sp_full}))
u_full = int(sp_full.unit_number)
sf_ents.append(sp_full)
F.put_on_belt(sp_full, 1, "iron-plate", 0.125, 15501)
F.put_on_belt(sp_full, 5, "iron-plate", 0.05, 15502)
F.put_on_belt(sp_full, 5, "iron-plate", 0.30, 15503)
F.put_on_belt(sp_full, 7, "iron-plate", 0.05, 15504)
F.put_on_belt(sp_full, 7, "iron-plate", 0.30, 15505)
sf_tick(12)
take()
sh_dead = []
pc_out = []
for _ in range(7):  # past quiet_after (3) + SPLIT_PC_TICKS (24) while dead-stopped full
    sf_tick(6)
    pkt = bs_of(take())
    if (u_full * 8 + 1) in pkt["sh"]:
        sh_dead.append(pkt["sh"][u_full * 8 + 1])
    for k_out in (u_full * 8 + 5, u_full * 8 + 7):
        if k_out in pkt["pc"]:
            pc_out.append((k_out, pkt["pc"][k_out]))
check(len(sh_dead) < 5 and len(pc_out) > 0,
      f"dead-stopped full splitter sleeps (sh={len(sh_dead)}/7 < 5) and emits piggybacked output pc ({len(pc_out)})")

# 10. belt_items.lua far_read() samples splitter output lines (5..8 paired by side, 3..4 for lane-splitter).
far_x, far_y = sx0 + 160, sy0
far_cx, far_cy = math.floor(far_x / 32), math.floor(far_y / 32)
bf_sp = spawn("splitter", far_x + 2, far_y + 2, force="player", direction=4, lines=8)
bf_lsp = spawn("lane-splitter", far_x + 6, far_y + 2, force="player", direction=4)
sf_ents.extend([bf_sp, bf_lsp])
# Put items ONLY on output line 7 (left side alt) and line 6 (right side) of bf_sp, and output 3, 4 of bf_lsp.
F.put_on_belt(bf_sp, 7, "iron-plate", 0.25, 15401)
F.put_on_belt(bf_sp, 6, "copper-plate", 0.25, 15402)
F.put_on_belt(bf_lsp, 3, "iron-plate", 0.25, 15403)
F.put_on_belt(bf_lsp, 4, "copper-plate", 0.25, 15404)

send({"t": "bye"})
tick(1)
take()
send({"t": "hello", "v": 1, "sid": "sf2", "w": 0, "z": 1, "b": 1})
send({"t": "sub", "c": [[far_cx, far_cy]]})
send({"t": "focus", "x": fixed(sx0), "y": fixed(sy0), "r": 64})
send({"t": "bfar", "r": 256, "n": 16, "m": 0})
send({"t": "budget", "u": 300})
send({"t": "rate", "l": 0})
sf_bi.far_reset()
tick(10)
bfar_on = of_type(take(), "bfar")
l_on = [v for m in bfar_on if (m["cx"], m["cy"]) == (far_cx, far_cy) for v in m["l"]]
# Each belt entry in l is 5 ints: x, y, dir, a, b. Expect 2 entries (10 ints) with non-zero a and b!
check(len(l_on) == 10 and l_on[3] > 0 and l_on[4] > 0 and l_on[8] > 0 and l_on[9] > 0,
      f"bfar samples splitter outputs (5..8 paired, 3..4 for lane-splitter): l={l_on}")

sf_set_perf(splitter_fix=False)
sf_bi.far_reset()
lua.execute("storage.f3d.far = nil")
tick(10)
bfar_off = of_type(take(), "bfar")
l_off = [v for m in bfar_off if (m["cx"], m["cy"]) == (far_cx, far_cy) for v in m["l"]]
sf_set_perf()
check(len(l_off) == 0,
      f"splitter_fix=False bfar samples only empty lines 1..2 on splitters: l={l_off}")

# Complex quality/comparator/`deconstruction` splitter filter emits negative sentinel `-(1 + inp + 3 * out)`.
qual_spl = spawn("splitter", 6.0, 2.0, direction=0, force="player")
qual_spl.splitter_input_priority = "left"   # inp = 1
qual_spl.splitter_output_priority = "right" # out = 2
qual_spl.splitter_filter = lua.table_from({"name": "iron-plate", "quality": "rare", "comparator": "="})
sf_ents.append(qual_spl)
decon_spl = spawn("splitter", 8.0, 2.0, direction=0, force="player")
decon_spl.splitter_filter = "deconstruction"
sf_ents.append(decon_spl)
sf_tracker.added(qual_spl)
sf_tracker.added(decon_spl)
sf_bs.reset()
send({"t": "hello", "v": 1, "sid": "sf-q", "w": 0, "z": 1, "b": 1, "bs": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
send({"t": "focus", "x": fixed(7.0), "y": fixed(2.0), "r": 16})
tick(12)
q_lm = [m["lm"] for m in of_type(take(), "bs") if m.get("lm")]
flat_lm = [v for row in q_lm for v in row]
extras_by_unit = {}
for idx in range(0, len(flat_lm), 12):
    extras_by_unit.setdefault(int(flat_lm[idx]) // 8, []).append(int(flat_lm[idx + 10]))
check(extras_by_unit.get(int(qual_spl.unit_number), []) and all(e == -(1 + 1 + 3 * 2) for e in extras_by_unit[int(qual_spl.unit_number)]),
      f"complex quality filter emits sentinel -(1 + inp + 3*out) = -8: {extras_by_unit.get(int(qual_spl.unit_number))}")
check(extras_by_unit.get(int(decon_spl.unit_number), []) and all(e == -1 for e in extras_by_unit[int(decon_spl.unit_number)]),
      f"deconstruction splitter filter emits sentinel -1: {extras_by_unit.get(int(decon_spl.unit_number))}")

# A client with hello `sf` gets the quality filter exact: -(1 + inp + 3*out + 9 * (mask + 256 * item id)) and `sfq`.
send({"t": "hello", "v": 1, "sid": "sf-x", "w": 0, "z": 1, "b": 1, "bs": 1, "sf": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
tick(1)
x_welcome = of_type(take(), "welcome")
x_names = x_welcome[-1].get("sfq", []) if x_welcome else []
check(x_names[:1] == ["normal"] and "rare" in x_names, f"hello sf: the welcome has the qualities by level: {x_names}")
send({"t": "focus", "x": fixed(7.0), "y": fixed(2.0), "r": 16})
tick(12)
x_lm = [v for m in of_type(take(), "bs") if m.get("lm") for v in m["lm"]]
x_extra = {int(x_lm[i + 10]) for i in range(0, len(x_lm), 12) if int(x_lm[i]) // 8 == int(qual_spl.unit_number)}
x_id = int(g.package.loaded["scripts.registry"].item_id("iron-plate"))
x_want = -(1 + 1 + 3 * 2 + 9 * ((1 << x_names.index("rare") if "rare" in x_names else 0) + 256 * x_id))
check(x_extra == {x_want}, f"hello sf: the exact quality filter {x_want}: {x_extra}")
x_lane = [1 * 8 + 1, 5, 179, 8, 0, 0, 0, 0, 0, 0, 0, 0]
x_bs = {"t": "bs", "k": 1, "part": 1, "parts": 1, "p": 1, "w": 0, "fx": 0, "fy": 0, "fr": 0}
for x_e, x_ok in ((x_want, True), (-8, True), (-(1 + 9 * 256), False)):  # (the last: an item without a quality)
    x_lane[10] = x_e
    x_bad = [p for p in protocol.problems({**x_bs, "lm": list(x_lane)}) if "lm lane" in p]
    check(bool(x_bad) is not x_ok, f"protocol: a splitter's extra {x_e} is {'valid' if x_ok else 'refused'}: {x_bad}")

# 11. tail_lean on splitters: output/hold change propagates r_tail downstream even with ef=1 & tail_lean=on;
#     input-only change skips r_tail ONLY when downstream is actively verified steady.
send({"t": "bye"})
tick(1)
take()
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 48})
for o in ("tail_lean on", "cert_reads on", "cert_v2 on", "split_quiet off", "split_learn off", "grp off", "det_tail_opt off"):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": o}))
tl_h = {"t": "hello", "v": 1, "sid": "sf-tl", "w": 0, "z": 1, "b": 1, "bs": 1, "ef": 1, "cr": 1, "sxp": 1,
        **({"bin": protocol.WIRE_VERSION} if BINARY else {})}
send(tl_h)
tick(1)
send({**tl_h, "w": 1})
send({"t": "focus", "x": fixed(sx0), "y": fixed(sy0 + 20), "r": 48})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})
tl_sp = spawn("splitter", sx0, sy0 + 20, force="player", direction=2, lines=8)
tl_dn = spawn("transport-belt", sx0 + 1, sy0 + 20, force="player", direction=2)
F.link_belts(tl_sp, tl_dn)
sf_ents.extend([tl_sp, tl_dn])
for ent in (tl_sp, tl_dn):
    F["raise"]("script_raised_built", lua.table_from({"entity": ent}))
F.put_on_belt(tl_dn, 1, "iron-plate", 0.5, 15601)
for _ in range(18):
    tick(1)
    take()

# (a) Splitter output changes -> r_tail MUST propagate catch_up onto tl_dn even with tail_lean=on & ef=1!
rt0 = int(sf_bs.counts.r_tail or 0)
F.put_on_belt(tl_sp, 5, "iron-plate", 0.2, 15602)
for _ in range(6):
    tick(1)
    take()
rt1 = int(sf_bs.counts.r_tail or 0)
check(rt1 > rt0, f"tail_lean=on + ef=1: splitter output change propagates r_tail downstream ({rt0} -> {rt1})")

# (b) Splitter input-only change (outputs & holds unchanged): skips r_tail ONLY when downstream is certified steady!
F.put_on_belt(tl_sp, 1, "iron-plate", 0.85, 15603)  # input back (p1 > GAP, no hold change, no output change)
for _ in range(12):
    tick(1)
    take()
# Case b1: downstream NOT certified steady (dirty_t > 0 / low score) -> r_tail runs on input change!
lua.eval("""function(ud)
  local b = storage.f3d.bs
  local s = b.cert and b.cert.sub[-ud]
  if s then s.score = 150; s.cov = 0; s.dirty_t = game.tick end
  b.wake[ud] = nil
end""")(int(tl_dn.unit_number))
rt2 = int(sf_bs.counts.r_tail or 0)
F.put_on_belt(tl_sp, 1, "iron-plate", 0.90, 15605)
for _ in range(6):
    tick(1)
    take()
rt3 = int(sf_bs.counts.r_tail or 0)
check(rt3 > rt2, f"tail_lean=on: uncertified downstream still receives r_tail on splitter input change ({rt2} -> {rt3})")

# Case b2: downstream IS actively verified steady (cov=1, score=950, clean) -> r_tail skipped on input-only change!
lua.eval("""function(ud)
  local b = storage.f3d.bs
  local s = b.cert and b.cert.sub[-ud]
  if s then s.score = 950; s.cov = 1; s.dirty_t = 0; s.fail_streak = 0; s.pend_t = nil; s.drift_t = nil end
  b.wake[ud] = nil; b.iset[ud] = nil; b.oset[ud] = nil
end""")(int(tl_dn.unit_number))
rt4 = int(sf_bs.counts.r_tail or 0)
F.move_on_belt(tl_sp, 1, 15605, None)
for _ in range(6):
    tick(1)
    take()
rt5 = int(sf_bs.counts.r_tail or 0)
check(rt5 == rt4, f"tail_lean=on: certified steady downstream skips r_tail on input-only change ({rt4} -> {rt5})")

# (c) Hold change (sh/sxp release on input 2) propagates r_tail downstream even when downstream was steady!
F.put_on_belt(tl_sp, 2, "iron-plate", 0.125, 15604)
for _ in range(12):
    tick(1)
    take()
lua.eval("""function(ud)
  local b = storage.f3d.bs
  local s = b.cert and b.cert.sub[-ud]
  if s then s.score = 950; s.cov = 1; s.dirty_t = 0; s.fail_streak = 0; s.pend_t = nil; s.drift_t = nil end
end""")(int(tl_dn.unit_number))
rt6 = int(sf_bs.counts.r_tail or 0)
F.move_on_belt(tl_sp, 2, 15604, None)
for _ in range(6):
    tick(1)
    take()
rt7 = int(sf_bs.counts.r_tail or 0)
check(rt7 > rt6, f"tail_lean=on: splitter hold change propagates r_tail downstream ({rt6} -> {rt7})")
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "det_tail_opt default"}))

# 12. pace de-bunching off tick % 6 == 5: 50 steady upstream bus splitters spread quiet checks across phases 2..0 mod 6.
send({"t": "bye"})
tick(1)
take()
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "pace on"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "cert_reads off"}))
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "split_quiet off"}))
bus_sp = [spawn("splitter", sx0 + 2 * k, sy0 + 30, force="player", direction=4, lines=8) for k in range(50)]
sf_ents.extend(bus_sp)
for sp in bus_sp:
    F["raise"]("script_raised_built", lua.table_from({"entity": sp}))
send({"t": "hello", "v": 1, "sid": "sf-pace", "w": 0, "z": 1, "b": 1, "bs": 1,
      **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
send({"t": "focus", "x": fixed(sx0 + 40), "y": fixed(sy0 + 30), "r": 96})
send({"t": "bfar", "r": 0, "n": 96, "m": 0})
for _ in range(48):
    tick(1)
    take()
wake_mods = set(int(x) for x in lua.eval("""function(units)
  local b = storage.f3d.bs
  local mods = {}
  for _, u in ipairs(units) do
    local r = b.belts[u]
    local due = r and r[13]
    if due then mods[#mods + 1] = due % 6 end
  end
  return mods
end""")(lua.table_from([int(sp.unit_number) for sp in bus_sp])).values())
check(len(wake_mods) >= 4 and 1 not in wake_mods,
      f"pace + quiet_for spreads 50 steady upstream bus splitters across 2..0 mod 6 (got mods={sorted(wake_mods)})")

# Cleanup & restore.
for e in sf_ents:
    if e.valid:
        e.destroy()
send({"t": "bye"})
tick(1)
take()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1, "z": 1, "b": 1, "bs": 1})
send({"t": "rate", "l": 0})
send({"t": "budget", "u": sf_saved_bud})
send({"t": "focus", "x": fixed(sf_saved_focus[0]), "y": fixed(sf_saved_focus[1]), "r": sf_saved_focus[2]})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": sf_saved_detail_r})
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": sf_saved_detail_i})
sf_bs.extra_units = sf_saved_extra
sf_bs.hint_units = sf_saved_hint
sf_bs.pc_every = sf_saved_pc
g.storage.f3d_bs = None
sf_opts.read_options()
sf_set_perf()
sf_bs.reset()
sf_bi.far_reset()
tick(2)
take()
