# Bridge test slice 13_belts_ups_budget.py
# Verifies bs_budget_yield, budget_account, and spread_bursts across belt_sim_options.lua,
# belt_sim.lua, belt_sim_watch.lua, belt_sim_scan.lua, and belt_items.lua:
# - effective_far_tier() auto-engagement across rate 1/2/3 + explicit /f3d-bs far_tier override
# - Near-vs-outer belt prioritization in far_split, step_asked, and segment 9
# - bound_units(), bound_min >= 32, rate_cap(), steady_units, and due burst cap at rate >= 3
# - budget_account charging "bs" and bounding/charging belt_items.far_tick() ("bfar")
# - spread_bursts capping forget_touched() to MAX_DIRTY_PER_TICK = 24 per tick
# - Switch-off parity when bs_budget_yield / budget_account / spread_bursts are off

bu_perf = g.package.loaded["scripts.perf"]
bu_bs = g.package.loaded["scripts.belt_sim"]
bu_opts = g.package.loaded["scripts.belt_sim_options"]
bu_bi = g.package.loaded["scripts.belt_items"]
bu_bud = g.package.loaded["scripts.budget"]

bu_saved_focus = (int(g.storage.f3d.focus.x), int(g.storage.f3d.focus.y), int(g.storage.f3d.focus.r))
bu_saved_bud = int(g.storage.f3d.bud.limit)
bu_saved_detail_r = int(g.settings["global"]["f3d-detail-radius"].value)
bu_saved_detail_i = int(g.settings["global"]["f3d-detail-interval"].value)


def bu_set_perf(**switches):
    if not switches:
        g.storage.f3d_perf = None
    else:
        g.storage.f3d_perf = lua.table_from(switches)


def bu_tick(n=1):
    for _ in range(n):
        if int(g.game.tick) % 200 == 0:
            send({"t": "hello", "v": 1, "sid": "bu1", "w": 1, "z": 1, "bl": 1, "bs": 1})
        tick(1)


# 1. Perf switches default to true in perf.lua.
for sw in ("bs_budget_yield", "budget_account", "spread_bursts"):
    check(bool(bu_perf.OPTIONS[sw]) is True, f"perf.lua: {sw} defaults to true")
    check(sw in list(bu_perf.ORDER.values()), f"perf.lua: {sw} listed in ORDER")

# 2. effective_far_tier() across rate 0/1/2/3, explicit overrides, and switch-off.
# (With view_pace 3, as before it: what call_pace's own levels cut. The default, belts on screen kept: 86_view_pace.py.)
bu_view_pace = bu_opts.OPTIONS.view_pace
bu_opts.OPTIONS.view_pace = 3
bu_set_perf()
g.storage.f3d_bs = None
bu_opts.mark_dirty()
bu_opts.read_options()
# A healthy budget (DEFAULT 300): under call_pace a budget <= 160 raises the pace level by itself
# (budget.pressure(), belt_sim_options.pace_level), so rate 0 alone is only "rate 0" at full budget.
send({"t": "budget", "u": int(bu_bud.DEFAULT)})
send({"t": "rate", "l": 0})
check(tuple(bu_opts.effective_far_tier()) == (False, 96, 1200),
      f"effective_far_tier rate 0: {tuple(bu_opts.effective_far_tier())}")
# Default call_pace=True thresholds (with splitter_fix=True):
send({"t": "rate", "l": 1})
check(tuple(bu_opts.effective_far_tier()) == (True, 64, 500),
      f"effective_far_tier rate 1 (call_pace on, splitter_fix on): {tuple(bu_opts.effective_far_tier())}")
send({"t": "rate", "l": 2})
check(tuple(bu_opts.effective_far_tier()) == (True, 36, 280),
      f"effective_far_tier rate 2 (call_pace on, splitter_fix on): {tuple(bu_opts.effective_far_tier())}")
send({"t": "rate", "l": 3})
check(tuple(bu_opts.effective_far_tier()) == (True, 28, 120),
      f"effective_far_tier rate 3 (call_pace on, splitter_fix on): {tuple(bu_opts.effective_far_tier())}")
# Legacy bs_budget_yield thresholds (with call_pace=False):
bu_set_perf(call_pace=False)
send({"t": "rate", "l": 1})
check(tuple(bu_opts.effective_far_tier()) == (True, 64, 700),
      f"effective_far_tier rate 1 (call_pace off, splitter_fix on): {tuple(bu_opts.effective_far_tier())}")
send({"t": "rate", "l": 2})
check(tuple(bu_opts.effective_far_tier()) == (True, 40, 450),
      f"effective_far_tier rate 2 (call_pace off, splitter_fix on): {tuple(bu_opts.effective_far_tier())}")
send({"t": "rate", "l": 3})
check(tuple(bu_opts.effective_far_tier()) == (True, 32, 250),
      f"effective_far_tier rate 3 (call_pace off, splitter_fix on): {tuple(bu_opts.effective_far_tier())}")
bu_set_perf(call_pace=False, splitter_fix=False)
send({"t": "rate", "l": 1})
check(tuple(bu_opts.effective_far_tier()) == (True, 64, 800),
      f"effective_far_tier rate 1 (call_pace off, splitter_fix off): {tuple(bu_opts.effective_far_tier())}")
send({"t": "rate", "l": 2})
check(tuple(bu_opts.effective_far_tier()) == (True, 48, 500),
      f"effective_far_tier rate 2 (call_pace off, splitter_fix off): {tuple(bu_opts.effective_far_tier())}")
send({"t": "rate", "l": 3})
check(tuple(bu_opts.effective_far_tier()) == (True, 36, 250),
      f"effective_far_tier rate 3 (call_pace off, splitter_fix off): {tuple(bu_opts.effective_far_tier())}")
bu_set_perf()

# Explicit /f3d-bs far_tier off or on overrides auto-engagement.
g.storage.f3d_bs = lua.table_from({"far_tier": False})
bu_opts.read_options()
check(tuple(bu_opts.effective_far_tier()) == (False, 96, 1200),
      f"effective_far_tier explicit off overrides rate 3: {tuple(bu_opts.effective_far_tier())}")
g.storage.f3d_bs = lua.table_from({"far_tier": True, "far_ring": 80, "far_units": 1000})
bu_opts.read_options()
check(tuple(bu_opts.effective_far_tier()) == (True, 80, 1000),
      f"effective_far_tier explicit on honors custom ring/units: {tuple(bu_opts.effective_far_tier())}")

# bs_budget_yield off restores legacy far_tier default (off unless user set it).
g.storage.f3d_bs = None
bu_opts.read_options()
bu_set_perf(bs_budget_yield=False)
check(tuple(bu_opts.effective_far_tier()) == (False, 96, 1200),
      f"effective_far_tier with bs_budget_yield=false at rate 3: {tuple(bu_opts.effective_far_tier())}")
bu_set_perf()

# 3. bound_units(), bound_min >= 32, rate_cap(), and steady_units cap under bs_budget_yield (call_pace on & off).
send({"t": "budget", "u": 60})
send({"t": "rate", "l": 2})
bu_opts.read_options()
check(int(bu_opts.bound_units()) == 720 and int(bu_opts.rate_cap()) == 12,
      f"call_pace on rate 2 budget 60 lowers bound_units=720 and rate_cap=12: {(int(bu_opts.bound_units()), int(bu_opts.rate_cap()))}")
send({"t": "rate", "l": 3})
check(int(bu_opts.bound_units()) == 540 and int(bu_opts.rate_cap()) == 24,
      f"call_pace on rate 3 budget 60 lowers bound_units=540 and rate_cap=24: {(int(bu_opts.bound_units()), int(bu_opts.rate_cap()))}")
bu_set_perf(call_pace=False)
send({"t": "rate", "l": 2})
check(int(bu_opts.bound_units()) == 3600 and int(bu_opts.rate_cap()) == 6,
      f"call_pace off rate 2 budget 60 keeps bound_units=3600 and rate_cap=6: {(int(bu_opts.bound_units()), int(bu_opts.rate_cap()))}")

send({"t": "rate", "l": 3})
check(int(bu_opts.bound_units()) == 720 and int(bu_opts.rate_cap()) == 12,
      f"call_pace off rate 3 budget 60 lowers bound_units=720 and relaxes rate_cap=12: {(int(bu_opts.bound_units()), int(bu_opts.rate_cap()))}")

# Floor safety on bound_units when share is small and budget is at FLOOR.
send({"t": "budget", "u": 50})
g.storage.f3d_bs = lua.table_from({"bound": 0.1})
bu_opts.read_options()
check(int(bu_opts.bound_units()) == 400,
      f"call_pace off rate 3 small share bound_units floors at 400: {int(bu_opts.bound_units())}")
bu_set_perf()
check(int(bu_opts.bound_units()) == 240,
      f"call_pace on rate 3 small share bound_units floors at 240: {int(bu_opts.bound_units())}")

# Explicit period_max = 6 is honored even at rate 3, budget <= 60.
g.storage.f3d_bs = lua.table_from({"period_max": 6})
bu_opts.read_options()
check(int(bu_opts.rate_cap()) == 6,
      f"explicit period_max=6 honored at rate 3 budget<=60: {int(bu_opts.rate_cap())}")
g.storage.f3d_bs = None
bu_opts.read_options()

# bound_min follows screen_ring (32 without vr) under splitter_fix and 32 under bs_budget_yield vs 16 when off.
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
lua.execute("storage.f3d.near_r = 64")
b_test_fix = lua.table_from({})
for _ in range(40):
    bu_opts.bound(b_test_fix, 999999, 1, False, bu_bs)
cut_fix = int(b_test_fix["cut"])
bu_set_perf(splitter_fix=False)
b_test = lua.table_from({})
for _ in range(40):
    bu_opts.bound(b_test, 999999, 1, False, bu_bs)
cut_on = int(b_test["cut"])
bu_set_perf(bs_budget_yield=False)
b_test_off = lua.table_from({})
for _ in range(40):
    bu_opts.bound(b_test_off, 999999, 1, False, bu_bs)
cut_off = int(b_test_off["cut"])
check(cut_fix == 32 and cut_on == 32 and cut_off == 16,
      f"bound keeps b.cut >= 32 with splitter_fix ({cut_fix}) and bs_budget_yield ({cut_on}) vs {cut_off} off")
bu_set_perf()

# steady_units cap at rate >= 3 (call_pace on & off).
send({"t": "budget", "u": 60})
send({"t": "rate", "l": 3})
lua.execute("storage.f3d.bs = storage.f3d.bs or { belts = {}, lanes = {}, count = 0, work = 0, wset = {}, cset = {}, oset = {}, iset = {}, bre = {}, reload = {}, actors = {}, alist = {}, aseen = {}, wake = {}, nref = {} }")
lua.execute("storage.f3d.bs.work = 30000")
plan_pace = int(bu_bs.planned_units())
bu_set_perf(call_pace=False)
plan_on = int(bu_bs.planned_units())
bu_set_perf(bs_budget_yield=False)
plan_off = int(bu_bs.planned_units())
check(plan_pace == 27 and plan_on == 45 and plan_off > 100,
      f"steady_units capped: call_pace={plan_pace}(27) legacy={plan_on}(45) uncapped={plan_off}")
bu_set_perf()

# call_pace helper contracts across rate 0..3 and budget thresholds.
cp_helpers = lua.eval("""function()
  local O = package.loaded["scripts.belt_sim_options"]
  local B = package.loaded["scripts.budget"]
  storage.f3d_perf = { call_pace = true }
  local keep = O.OPTIONS.edge_keep
  O.OPTIONS.edge_keep = 0  -- (as before it; the edge kept at levels 2 and 3: 56_belt_edge_flow.py)
  local function snap(rl, bud)
    storage.f3d.rate = rl > 0 and rl or nil
    B.set({ u = bud })
    local wl, wf = O.walk_load_cap(1200)
    return { O.extra_scale(), O.edge_shed(), O.edge_cap(512), O.anchor_cap(256),
             O.actq_cap() or -1, O.sched_cap(256), wl, wf or -1, O.walk_finds_cap(2) }
  end
  local r0 = snap(0, 300)
  local r1 = snap(1, 200)
  local r2 = snap(2, 90)
  local r3 = snap(3, 30)
  storage.f3d_perf = { call_pace = false }
  local off = snap(3, 30)
  O.OPTIONS.edge_keep = keep
  storage.f3d.rate = nil
  storage.f3d_perf = nil
  return { r0, r1, r2, r3, off }
end""")()
check(list(cp_helpers[1].values()) == [1, False, 512, 256, -1, 256, 1200, -1, 2]
      and list(cp_helpers[2].values()) == [0.6, False, 128, 128, 128, 128, 500, 250, 2]
      and list(cp_helpers[3].values()) == [0.3, True, 128, 32, 64, 64, 280, 140, 1]
      and list(cp_helpers[4].values()) == [0.15, True, 128, 16, 24, 24, 150, 80, 1]
      and list(cp_helpers[5].values()) == [1, False, 512, 256, -1, 256, 1200, -1, 2],
      f"call_pace helper contracts r0..r3 & off: {[[x for x in cp_helpers[i].values()] for i in range(1, 6)]}")
check(bool(bu_perf.OPTIONS["call_pace"]) is True and "call_pace" in list(bu_perf.ORDER.values()),
      "perf.lua: call_pace defaults to true and is in ORDER")

# 4. Near-vs-outer far_tier auto-engagement in live belt_sim ticks across rate 1/2/3.
bx0, by0 = 8400.5, 8400.5
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 96})
bu_ents = []
ring_dists = [20, 40, 52, 72]
ring_belts = {}
ring_ins = {}
for d in ring_dists:
    b = spawn("transport-belt", bx0 + d, by0, force="player", direction=4)
    ins = spawn("inserter", bx0 + d, by0 + 1, force="player")
    ins.pickup_target = b
    F.put_on_belt(b, 1, "iron-plate", 0.5, 13000 + d)
    ring_belts[d] = b
    ring_ins[d] = ins
    bu_ents.extend([b, ins])

send({"t": "bye"})
tick(1)
take()
send({"t": "hello", "v": 1, "sid": "bu1", "w": 0, "z": 1, "bl": 1, "bs": 1})
send({"t": "focus", "x": fixed(bx0), "y": fixed(by0), "r": 96})
send({"t": "bfar", "r": 0, "n": 96, "m": 0})
send({"t": "budget", "u": 300})
send({"t": "rate", "l": 0})
g.storage.f3d_bs = lua.table_from({"ins_driven": False})
bu_opts.read_options()
bu_tick(24)
take()
check(g.storage.f3d.bs.ft is None, "rate 0: far_tier auto-split stays off")

# Rate 1 -> ring 64 (20, 40, 52 near; 72 far).
send({"t": "rate", "l": 1})
bu_tick(12)
take()
ft1 = g.storage.f3d.bs.ft
near1 = set(to_py(ft1.near_w)) if ft1 else set()
far1 = set(to_py(ft1.units)) if ft1 else set()
check(ft1 is not None
      and int(ring_belts[20].unit_number) in near1
      and int(ring_belts[40].unit_number) in near1
      and int(ring_belts[52].unit_number) in near1
      and int(ring_belts[72].unit_number) in far1
      and int(ring_ins[72].unit_number) in far1,
      f"rate 1 auto far_tier ring=64: near={sorted(near1)} far={sorted(far1)}")

# Legacy ring=48 (rate 2) and ring=36 (rate 3) with call_pace=False, splitter_fix=False:
bu_set_perf(call_pace=False, splitter_fix=False)
# Rate 2 -> ring 48 (20, 40 near; 52, 72 far).
send({"t": "rate", "l": 2})
bu_tick(12)
take()
ft2 = g.storage.f3d.bs.ft
near2 = set(to_py(ft2.near_w)) if ft2 else set()
far2 = set(to_py(ft2.units)) if ft2 else set()
check(ft2 is not None and int(ft2.edge) == 48
      and int(ring_belts[20].unit_number) in near2
      and int(ring_belts[40].unit_number) in near2
      and int(ring_belts[52].unit_number) in far2
      and int(ring_belts[72].unit_number) in far2,
      f"rate 2 auto far_tier ring=48: edge={ft2 and ft2.edge} near={sorted(near2)} far={sorted(far2)}")

# Rate 3 -> ring 36 (20 near; 40, 52, 72 far).
send({"t": "rate", "l": 3})
bu_tick(12)
take()
ft3 = g.storage.f3d.bs.ft
near3 = set(to_py(ft3.near_w)) if ft3 else set()
far3 = set(to_py(ft3.units)) if ft3 else set()
check(ft3 is not None and int(ft3.edge) == 36
      and int(ring_belts[20].unit_number) in near3
      and int(ring_belts[40].unit_number) in far3
      and int(ring_belts[52].unit_number) in far3
      and int(ring_belts[72].unit_number) in far3,
      f"rate 3 auto far_tier ring=36: edge={ft3 and ft3.edge} near={sorted(near3)} far={sorted(far3)}")
bu_set_perf()

# Near belt change at rate 3 updates promptly while outer belt obeys far_units throttle.
while g.storage.f3d.bs.round is not None:
    bu_tick(1)
take()
F.move_on_belt(ring_belts[20], 1, 13020, None)
F.set_hand(ring_ins[20], bx0 + 20, by0 + 0.5, "iron-plate")
bu_tick(6)
near_sl = bs_of(take())["sl"]
check((int(ring_belts[20].unit_number) * 8 + 1) in near_sl,
      f"rate 3 keeps near belt (dist 20) responsive in sl: {sorted(near_sl.keys())}")
g.storage.f3d_bs = None
bu_opts.read_options()

# 5. budget_account in belt_sim.lua.
send({"t": "rate", "l": 1})
send({"t": "budget", "u": 300})
while g.storage.f3d.bs.round is not None:
    bu_tick(1)
take()
bu_tick(1)
bs_spent_on = int(g.storage.f3d.bud.jobs["bs"] or 0)
while g.storage.f3d.bs.round is not None:
    bu_tick(1)
take()
bu_set_perf(budget_account=False)
bu_tick(1)
bs_spent_off = int(g.storage.f3d.bud.jobs["bs"] or 0)
check(bs_spent_on > 0 and bs_spent_off == 0,
      f"budget_account charges bs job ({bs_spent_on}) vs off ({bs_spent_off})")
bu_set_perf()
take()

# 6. spread_bursts in belt_sim_scan.lua: forget_touched capped at 24 per tick.
F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": "actor_backoff default"}))
dirty_before = int(bu_bs.counts.dirty or 0)
lua.execute(f"""
  local world = package.loaded["scripts.world"]
  local b = storage.f3d.bs
  b.dirty = {{}}
  for k = 1, 60 do
    b.dirty[k] = {{ world.surface().index, {bx0}, {by0}, 0, false }}
  end
""")
bu_tick(1)
dirty_t1 = int(bu_bs.counts.dirty or 0) - dirty_before
rem_t1 = int(lua.eval("storage.f3d.bs.dirty and #storage.f3d.bs.dirty or 0"))
bu_tick(2)
dirty_t3 = int(bu_bs.counts.dirty or 0) - dirty_before
rem_t3 = int(lua.eval("storage.f3d.bs.dirty and #storage.f3d.bs.dirty or 0"))
check(dirty_t1 == 24 and rem_t1 == 36 and dirty_t3 == 60 and rem_t3 == 0,
      f"spread_bursts caps forget_touched to 24/tick ({dirty_t1}, rem={rem_t1}) and drains over 3 ticks ({dirty_t3}, rem={rem_t3})")

# With spread_bursts off, all 60 drain in 1 tick.
bu_set_perf(spread_bursts=False)
dirty_before_off = int(bu_bs.counts.dirty or 0)
lua.execute(f"""
  local world = package.loaded["scripts.world"]
  local b = storage.f3d.bs
  b.dirty = {{}}
  for k = 1, 60 do
    b.dirty[k] = {{ world.surface().index, {bx0}, {by0}, 0, false }}
  end
""")
bu_tick(1)
dirty_off = int(bu_bs.counts.dirty or 0) - dirty_before_off
rem_off = int(lua.eval("storage.f3d.bs.dirty and #storage.f3d.bs.dirty or 0"))
check(dirty_off == 60 and rem_off == 0,
      f"spread_bursts off drains all 60 dirty entries in 1 tick ({dirty_off}, rem={rem_off})")
bu_set_perf()
take()

# 7. budget_account in belt_items.far_tick().
far_x0, far_y0 = bx0 + 128, by0
far_cx, far_cy = math.floor(far_x0 / 32), math.floor(far_y0 / 32)
far_belts = []
for k in range(40):
    fb = spawn("transport-belt", far_x0 + (k % 20), far_y0 + (k // 20), force="player", direction=4)
    F.put_on_belt(fb, 1, "iron-plate", 0.5, 14000 + k)
    far_belts.append(fb)
    bu_ents.append(fb)

send({"t": "bye"})
tick(1)
take()
send({"t": "hello", "v": 1, "sid": "bu2", "w": 0, "z": 1, "b": 1})
send({"t": "sub", "c": [[far_cx, far_cy]]})
send({"t": "focus", "x": fixed(bx0), "y": fixed(by0), "r": 64})
send({"t": "bfar", "r": 256, "n": 16, "m": 0})
send({"t": "budget", "u": 200})
send({"t": "rate", "l": 0})
tick(1)
take()

# Force a far_tick with small remaining budget (12 left) -> bounded reads and spends "bfar".
lua.execute("storage.f3d.far = nil; storage.f3d.bud.used = 188; storage.f3d.bud.jobs = {}")
bu_bi.far_tick()
bfar_spent = int(g.storage.f3d.bud.jobs["bfar"] or 0)
far_idx = int(lua.eval("storage.f3d.far and storage.f3d.far.cur and storage.f3d.far.cur.i or 0"))
check(0 < bfar_spent <= 15 and far_idx < 41,
      f"far_tick bounds reads against budget.left()=12 and spends bfar: spent={bfar_spent}, cur.i={far_idx}")

# At rate >= 2 with budget.left() <= 0, far_tick skips completely.
send({"t": "rate", "l": 2})
lua.execute("storage.f3d.bud.used = 220; storage.f3d.bud.jobs = {}")
idx_before_skip = int(lua.eval("storage.f3d.far and storage.f3d.far.cur and storage.f3d.far.cur.i or 0"))
bu_bi.far_tick()
idx_after_skip = int(lua.eval("storage.f3d.far and storage.f3d.far.cur and storage.f3d.far.cur.i or 0"))
bfar_skip_spent = int(g.storage.f3d.bud.jobs["bfar"] or 0)
check(idx_after_skip == idx_before_skip and bfar_skip_spent == 0,
      f"far_tick skips when rate >= 2 and budget.left() <= 0: {idx_before_skip} -> {idx_after_skip}, spent={bfar_skip_spent}")

# Switch-off parity: with budget_account=false, far_tick runs even at rate 2 and budget.left() <= 0, without spending.
bu_set_perf(budget_account=False)
bu_bi.far_tick()
far_cur_off = lua.eval("storage.f3d.far and storage.f3d.far.cur and storage.f3d.far.cur.i or nil")
far_sent_off = int(lua.eval("(function() local n = 0; for _ in pairs(storage.f3d.far.sent) do n = n + 1 end; return n end)()"))
bfar_off_spent = int(g.storage.f3d.bud.jobs["bfar"] or 0)
check(((far_cur_off is None and far_sent_off > 0) or (far_cur_off is not None and int(far_cur_off) > idx_after_skip))
      and bfar_off_spent == 0,
      f"budget_account=false parity: far_tick advances/finishes ({idx_after_skip} -> {far_cur_off}, sent={far_sent_off}) without budget.spend")

# Cleanup & restore.
for e in bu_ents:
    if e.valid:
        e.destroy()
send({"t": "bye"})
tick(1)
take()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1, "z": 1, "b": 1, "bs": 1})
send({"t": "rate", "l": 0})
send({"t": "budget", "u": bu_saved_bud})
send({"t": "focus", "x": fixed(bu_saved_focus[0]), "y": fixed(bu_saved_focus[1]), "r": bu_saved_focus[2]})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": bu_saved_detail_r})
g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": bu_saved_detail_i})
g.storage.f3d_bs = None
bu_opts.OPTIONS.view_pace = bu_view_pace
bu_opts.mark_dirty()
bu_opts.read_options()
bu_set_perf()
bu_bs.reset()
bu_bi.far_reset()
tick(2)
take()
