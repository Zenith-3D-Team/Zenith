# Bridge test slice 12_robots_ins_mov_budget.py
# Verifies perf switches `budget_account`, `spread_bursts`, and `near_rate_yield` across
# robots.lua, inserters.lua, and movers.lua (both ON and OFF, plus `rc` wire format parity).

rim_perf = g.package.loaded["scripts.perf"]
rim_rb = g.package.loaded["scripts.robots"]
rim_ins = g.package.loaded["scripts.inserters"]
rim_mv = g.package.loaded["scripts.movers"]
rim_bud = g.package.loaded["scripts.budget"]
rim_rate = g.package.loaded["scripts.rate"]

rim_saved_focus = (int(g.storage.f3d.focus.x), int(g.storage.f3d.focus.y), int(g.storage.f3d.focus.r))
rim_saved_bud = int(g.storage.f3d.bud.limit)
rim_saved_detail_r = int(g.settings["global"]["f3d-detail-radius"].value)
rim_saved_max_r = int(g.settings["global"]["f3d-max-focus-radius"].value)
rim_saved_mv_interval = int(g.settings["global"]["f3d-mover-interval"].value)
rim_saved_ins_budget = int(rim_ins.options.budget)


def rim_set_perf(**switches):
    if not switches:
        g.storage.f3d_perf = None
    else:
        g.storage.f3d_perf = lua.table_from(switches)


def rim_reset_session(rb_on=1, ie_on=1):
    send({"t": "bye"})
    tick(1)
    send({
        "t": "hello",
        "v": 1,
        "sid": "rim-budget",
        "w": 0,
        "z": 0,
        "b": 1,
        "rb": rb_on,
        "ie": ie_on,
        **({"bin": protocol.WIRE_VERSION} if BINARY else {}),
    })
    tick(10)
    take()


def rim_keepalive():
    send({
        "t": "hello",
        "v": 1,
        "sid": "rim-budget",
        "w": 1,
        "z": 0,
        "b": 1,
        "rb": 1,
        "ie": 1,
        **({"bin": protocol.WIRE_VERSION} if BINARY else {}),
    })


def rim_tick(n=1):
    for _ in range(n):
        if int(g.game.tick) % 180 == 0:
            rim_keepalive()
        tick(1)


# 1. Switch defaults & registration:
for sw in ("budget_account", "spread_bursts", "near_rate_yield"):
    check(bool(rim_perf.OPTIONS[sw]) is True, f"perf.lua: {sw} defaults to true")
    check(sw in list(rim_perf.ORDER.values()), f"perf.lua: {sw} listed in M.ORDER")

rim_cleanup = []
rx, ry = 8200.5, 8200.5
g.settings["global"]["f3d-max-focus-radius"] = lua.table_from({"value": 128})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
g.settings["global"]["f3d-mover-interval"] = lua.table_from({"value": 2})

# 2. robots.lua: budget_account ON vs OFF, MIN_CHECKS scaling, rc wire format parity, slicing, and rc_sent skip:
rim_rp = spawn("roboport", rx + 1.5, ry + 1.5, force="player")
rim_cleanup.append(rim_rp)
rim_robots = []
for i in range(20):
    rb = spawn("construction-robot", rx + 2.0 + (i % 5) * 1.5, ry + 2.0 + (i // 5) * 1.5, force="player")
    rb.energy = 1500000
    rim_robots.append(rb)
for i in range(4):
    rb = spawn("logistic-robot", rx + 50.0 + i * 2.0, ry + 50.0, force="player")
    rb.energy = 1500000
    rim_robots.append(rb)
rim_cleanup.extend(rim_robots)

# Give 2 near robots cargo (1 normal, 1 rare) for rc wire format parity:
rim_robots[0].get_inventory(g.defines.inventory.robot_cargo)[1].set_stack(
    lua.table_from({"name": "iron-plate", "count": 3}))
rim_robots[1].get_inventory(g.defines.inventory.robot_cargo)[1].set_stack(
    lua.table_from({"name": "copper-plate", "count": 5, "quality": "rare"}))


def run_rc_parity(bud_on):
    rim_reset_session(rb_on=1, ie_on=1)
    rim_set_perf(budget_account=bud_on)
    send({"t": "budget", "u": 2000})
    send({"t": "rate", "l": 0})
    send({"t": "focus", "x": fixed(rx), "y": fixed(ry), "r": 64})
    rim_rb.reset()
    rb_job_spent = 0
    for _ in range(18):
        rim_tick(1)
        rb_job_spent = max(rb_job_spent, int(g.storage.f3d.bud.jobs["rb"] or 0))
    take()
    send({"t": "altc", "on": 1, "g": 1})
    rim_tick(12)
    msgs = take()
    rc_msgs = of_type(msgs, "rc")
    rc_nonempty = [m for m in rc_msgs if len(m.get("l") or []) > 0]
    return rb_job_spent, rc_nonempty


rb_spent_on, rc_on = run_rc_parity(True)
rb_spent_off, rc_off = run_rc_parity(False)
check(rb_spent_on == 0 and rb_spent_off == 0,
      f"robots budget_account: never mutates bud.jobs.rb from module-local state (ON={rb_spent_on}, OFF={rb_spent_off})")
check(len(rc_on) >= 1 and len(rc_off) >= 1,
      f"robots send_alt_rc: emitted rc with budget_account ON ({len(rc_on)}) and OFF ({len(rc_off)})")

# Exact rc schema and payload parity (`l` triples and `q` pairs, order-independent by unit):
def rc_map(m):
    l = m.get("l") or []
    q = m.get("q") or []
    items = {l[i]: (l[i + 1], l[i + 2]) for i in range(0, len(l), 3)}
    quals = {q[i]: q[i + 1] for i in range(0, len(q), 2)}
    return items, quals

rc_on_m, rc_off_m = rc_on[-1], rc_off[-1]
check(protocol.problems(rc_on_m) == [] and protocol.problems(rc_off_m) == [],
      f"robots rc wire schema valid: on={protocol.problems(rc_on_m)}, off={protocol.problems(rc_off_m)}")
check(rc_map(rc_on_m) == rc_map(rc_off_m)
      and int(rim_robots[0].unit_number) in rc_map(rc_on_m)[0]
      and rc_map(rc_on_m)[1].get(int(rim_robots[1].unit_number)) == "rare",
      f"robots rc wire parity (send_text vs table_to_json): {rc_on_m} vs {rc_off_m}")

# Test rc slicing across ticks under tight budget & budget.spend("rc"):
rim_set_perf(budget_account=True)
rim_reset_session(rb_on=1, ie_on=1)
send({"t": "focus", "x": fixed(rx), "y": fixed(ry), "r": 64})
send({"t": "budget", "u": 50})
rim_rb.reset()
rim_tick(18)
take()
# Exhaust tick budget before robots runs so send_alt_rc sees left<=0 -> cap=8 reads/tick across 24 robots (>=3 ticks):
lua.execute("""
local bud = package.loaded["scripts.budget"]
local orig_begin = bud.begin
rawset(bud, "_orig_begin", orig_begin)
bud.begin = function()
  orig_begin()
  bud.spend(60, "test_drain")
end
""")
try:
    rc_s0 = int(rim_rb.counts.rc_sends)
    rc_r0 = int(rim_rb.counts.rc_reads)
    send({"t": "altc", "on": 1, "g": 1})
    tick(1)
    m_slice1 = take()
    rc_r1 = int(rim_rb.counts.rc_reads)
    rc_bud1 = int(g.storage.f3d.bud.jobs["rc"] or 0)
    check(rc_r1 - rc_r0 == 8 and rc_bud1 == 0 and not of_type(m_slice1, "rc"),
          f"robots send_alt_rc tight budget: caps at 8 reads/tick ({rc_r1 - rc_r0}), keeps bud.jobs.rc=0 ({rc_bud1}), defers send until complete")
    tick(4)
    m_slice_done = take()
    rc_done = of_type(m_slice_done, "rc")
    check(len(rc_done) == 1 and rc_map(rc_done[0]) == rc_map(rc_on_m),
          f"robots send_alt_rc tight budget: completes sliced scan and emits full rc: {rc_done}")
finally:
    lua.execute("""
    local bud = package.loaded["scripts.budget"]
    if rawget(bud, "_orig_begin") then
      bud.begin = rawget(bud, "_orig_begin")
      rawset(bud, "_orig_begin", nil)
    end
    """)

# Test rc_sent skip when nothing is carried & already cleared:
send({"t": "budget", "u": 2000})
rim_robots[0].get_inventory(g.defines.inventory.robot_cargo)[1].clear()
rim_robots[1].get_inventory(g.defines.inventory.robot_cargo)[1].clear()
rim_tick(15)
rc_clear_msgs = of_type(take(), "rc")
check(len(rc_clear_msgs) == 1 and rc_clear_msgs[0].get("l") == [],
      f"robots rc_sent: cargo emptied emits single empty rc clear: {rc_clear_msgs}")
rim_tick(30)
rc_quiet_msgs = of_type(take(), "rc")
check(len(rc_quiet_msgs) == 0,
      f"robots rc_sent (budget_account ON): skips re-sending empty rc when already cleared: {rc_quiet_msgs}")

# Test MIN_CHECKS scaling by rate_fac under drained budget (rate 0 -> 16, rate 2 -> 8, rate 3 -> 4; OFF -> 16):
def measure_robot_checks_at_rate(bud_on, rate_lvl, mod_val):
    rim_set_perf(budget_account=bud_on)
    send({"t": "rate", "l": rate_lvl})
    rim_rb.reset()
    rim_tick(60)  # complete sweep and align to MOD_CACHE_TICKS=60 boundary
    take()
    lua.execute("""
    local bud = package.loaded["scripts.budget"]
    if not rawget(bud, "_orig_begin") then
      rawset(bud, "_orig_begin", bud.begin)
    end
    local orig_begin = rawget(bud, "_orig_begin")
    bud.begin = function()
      orig_begin()
      bud.spend(3000, "test_drain")
    end
    """)
    try:
        g.game.forces["player"].worker_robots_speed_modifier = mod_val
        c0 = int(rim_rb.counts.robot_checks)
        tick(1)
        take()
        return int(rim_rb.counts.robot_checks) - c0
    finally:
        lua.execute("""
        local bud = package.loaded["scripts.budget"]
        if rawget(bud, "_orig_begin") then
          bud.begin = rawget(bud, "_orig_begin")
          rawset(bud, "_orig_begin", nil)
        end
        """)

rc_chk_r0 = measure_robot_checks_at_rate(True, 0, 0.1)
rc_chk_r2 = measure_robot_checks_at_rate(True, 2, 0.2)
rc_chk_r3 = measure_robot_checks_at_rate(True, 3, 0.3)
rc_chk_off = measure_robot_checks_at_rate(False, 3, 0.4)
g.game.forces["player"].worker_robots_speed_modifier = 0.0
check(rc_chk_r0 == 16 and rc_chk_r2 == 8 and rc_chk_r3 == 4 and rc_chk_off == 16,
      f"robots MIN_CHECKS scaling: rate0={rc_chk_r0}(16), rate2={rc_chk_r2}(8), rate3={rc_chk_r3}(4), off={rc_chk_off}(16)")

for e in rim_cleanup:
    if e.valid:
        e.destroy()
rim_cleanup.clear()
rim_rb.reset()
tick(2)
take()

# 3. inserters.lua: budget_account ON vs OFF (look_over + check spend, check cap scaling, near_first floor):
rim_ins_outer = []
rim_ins_near = []
for i in range(50):
    rim_ins_outer.append(spawn("inserter", rx - 20.0 + (i % 10), ry - 20.0 + (i // 10), force="player"))
for i in range(10):
    rim_ins_near.append(spawn("inserter", rx + 1.0 + i, ry + 1.0, force="player"))
rim_cleanup.extend(rim_ins_outer)
rim_cleanup.extend(rim_ins_near)
rim_ins_near_ids = {int(e.unit_number) for e in rim_ins_near}


def run_ins_look_and_check(bud_on, rate_lvl, drain=0, bud_limit=2000):
    rim_set_perf(budget_account=bud_on, inserter_look_budget=False)
    rim_reset_session(rb_on=0, ie_on=1)
    send({"t": "budget", "u": bud_limit})
    send({"t": "rate", "l": rate_lvl})
    send({"t": "focus", "x": fixed(rx), "y": fixed(ry), "r": 64})
    # Align so look_over runs on tick+1 and due[now] fires on tick+2 where (tick+2) % 8 == 3 (due for period 2, 4, and 8):
    while (int(g.game.tick) + 2) % 8 != 3:
        tick(1)
    take()
    rim_ins.reset()
    tick(1)  # look_over scans chunks and schedules all 60 for now+1 (ih-due tick)
    take()
    look_spent = int(g.storage.f3d.bud.jobs["ih"] or 0)
    if drain > 0:
        lua.execute(f"""
        local bud = package.loaded["scripts.budget"]
        rawset(bud, "_orig_begin", bud.begin)
        local orig_begin = bud.begin
        bud.begin = function()
          orig_begin()
          bud.spend({drain}, "test_drain")
        end
        """)
    try:
        c0 = int(rim_ins.counts.checks)
        tick(1)
        msgs = take()
        checks_done = int(rim_ins.counts.checks) - c0
        chk_spent = int(g.storage.f3d.bud.jobs["ih"] or 0)
        ie_units = {
            m["l"][i + 1]
            for m in of_type(msgs, "ie")
            for i in range(0, len(m.get("l") or []), 9)
        }
        return look_spent, checks_done, chk_spent, ie_units
    finally:
        if drain > 0:
            lua.execute("""
            local bud = package.loaded["scripts.budget"]
            if rawget(bud, "_orig_begin") then
              bud.begin = rawget(bud, "_orig_begin")
              rawset(bud, "_orig_begin", nil)
            end
            """)


ins_look_on, ins_chk_r0, ins_spend_on, _ = run_ins_look_and_check(True, 0)
ins_look_off, ins_chk_off, ins_spend_off, _ = run_ins_look_and_check(False, 3, drain=2000, bud_limit=50)
_, ins_chk_r3, _, _ = run_ins_look_and_check(True, 3)
_, ins_chk_r3_low, _, ins_near_low = run_ins_look_and_check(True, 3, drain=2000, bud_limit=50)
_, ins_chk_r0_20, _, ins_near_20 = run_ins_look_and_check(True, 0, drain=30, bud_limit=50)

check(ins_look_on == 0 and ins_spend_on == 0 and ins_look_off == 0 and ins_spend_off == 0,
      f"inserters budget_account: never mutates bud.jobs.ih from module-local state (look={ins_look_on}, chk={ins_spend_on})")
check(ins_chk_r0 == 48 and ins_chk_r3 == 12 and ins_chk_off == 48,
      f"inserters rate scaling (call_pace on): rate0={ins_chk_r0}(48), rate3={ins_chk_r3}(12), off={ins_chk_off}(48)")
check(ins_chk_r0_20 <= 20 and ins_chk_r0_20 >= 16 and len(rim_ins_near_ids & ins_near_20) == 10,
      f"inserters budget.left cap + near_first: left~20 capped checks={ins_chk_r0_20} with all 10 near inserters checked")
check(ins_chk_r3_low == 4 and len(rim_ins_near_ids & ins_near_low) == 4,
      f"inserters rate>=3 drained floor (call_pace on): checks={ins_chk_r3_low}(4) prioritizing near inserters ({len(rim_ins_near_ids & ins_near_low)}/4)")

for e in rim_cleanup:
    if e.valid:
        e.destroy()
rim_cleanup.clear()
rim_ins.reset()
tick(2)
take()

# 4. movers.lua: near_rate_yield (mv_cap & state_region key==0), spread_bursts (GATE_TICKS), budget_account (skip & spend):
rim_car = spawn("car", rx + 2.0, ry + 2.0, force="player")
rim_gate = spawn("gate", rx + 4.0, ry + 2.0, force="player")
rim_gate.gate_phase = "closed"
rim_asm = spawn("assembling-machine-1", rx + 6.0, ry + 2.0, force="player")
rim_asm.status = g.defines.entity_status.working
rim_cleanup.extend([rim_car, rim_gate, rim_asm])


def measure_movers_yield(nry_on, rate_lvl, ticks=36, call_pace=True):
    rim_set_perf(near_rate_yield=nry_on, near_rate=True, st_working_slice=True, call_pace=call_pace)
    rim_reset_session(rb_on=0, ie_on=0)
    send({"t": "budget", "u": 2000})
    send({"t": "rate", "l": rate_lvl})
    send({"t": "focus", "x": fixed(rx), "y": fixed(ry), "r": 64})
    rim_mv.reset()
    rim_tick(ticks)
    msgs = take()
    mv_ps = [m.get("p") for m in of_type(msgs, "mv") if m.get("p") is not None]
    return mv_ps


mv_p_on_r3 = measure_movers_yield(True, 3)
mv_p_off_r3 = measure_movers_yield(False, 3)
mv_p_on_r2_pace = measure_movers_yield(True, 2, call_pace=True)
mv_p_on_r2_legacy = measure_movers_yield(True, 2, call_pace=False)
check(mv_p_on_r3 and max(mv_p_on_r3) > 4 and mv_p_off_r3 and max(mv_p_off_r3) <= 4,
      f"movers near_rate_yield (rate=3): ON disables mv_cap (p={mv_p_on_r3}) vs OFF keeps cap 4 (p={mv_p_off_r3})")
check(mv_p_on_r2_pace and max(mv_p_on_r2_pace) > 4 and mv_p_on_r2_legacy and max(mv_p_on_r2_legacy) <= 4,
      f"movers near_rate_yield (rate=2): call_pace on yields (p={mv_p_on_r2_pace}), call_pace off keeps mv_cap=4 (p={mv_p_on_r2_legacy})")

# state_region key==0 uses rate.factor("mv") instead of 1 when near_rate_yield is ON at rate>=3:
rim_set_perf(near_rate_yield=True, near_rate=True)
rim_reset_session(rb_on=0, ie_on=0)
send({"t": "budget", "u": 2000})
send({"t": "rate", "l": 3})
send({"t": "focus", "x": fixed(rx), "y": fixed(ry), "r": 64})
rim_mv.reset()
rim_tick(125)
take()
st_s0 = int(rim_mv.counts.st_scans)
rim_tick(70)
take()
st_s_on = int(rim_mv.counts.st_scans) - st_s0

rim_set_perf(near_rate_yield=False, near_rate=True)
rim_mv.reset()
rim_tick(70)
take()
st_s1 = int(rim_mv.counts.st_scans)
rim_tick(70)
take()
st_s_off = int(rim_mv.counts.st_scans) - st_s1
check(st_s_on == 0 and st_s_off >= 1,
      f"movers near_rate_yield state_region key==0: rate=3 stretches near rescan (ON scans={st_s_on} vs OFF={st_s_off})")

# spread_bursts GATE_TICKS scaling & budget_account send_gates skip/spend + state_region spend:
def measure_gates_and_st(bud_on, spread_on, rate_lvl, drain=0, ticks=24):
    rim_set_perf(budget_account=bud_on, spread_bursts=spread_on, gate_state=True, gc_lean=True)
    rim_reset_session(rb_on=0, ie_on=0)
    send({"t": "budget", "u": 2000})
    send({"t": "rate", "l": rate_lvl})
    send({"t": "focus", "x": fixed(rx), "y": fixed(ry), "r": 64})
    rim_mv.reset()
    tick(2)  # initial gate scan + st scan
    take()
    if drain > 0:
        lua.execute(f"""
        local bud = package.loaded["scripts.budget"]
        rawset(bud, "_orig_begin", bud.begin)
        local orig_begin = bud.begin
        bud.begin = function()
          orig_begin()
          bud.spend({drain}, "test_drain")
        end
        """)
    lua.execute("""
    local bud = package.loaded["scripts.budget"]
    rawset(bud, "_orig_spend", bud.spend)
    rawset(bud, "_rim_spent", { gates = 0, st = 0 })
    local orig_spend = bud.spend
    local rec = rawget(bud, "_rim_spent")
    bud.spend = function(units, job)
      if job and rec[job] ~= nil then
        rec[job] = rec[job] + math.max(0, math.floor(units or 0))
      end
      return orig_spend(units, job)
    end
    """)
    try:
        gr0 = int(rim_mv.counts.gate_reads)
        for _ in range(ticks):
            tick(1)
            take()
        gate_spent = int(lua.eval('rawget(package.loaded["scripts.budget"], "_rim_spent").gates'))
        st_spent = int(lua.eval('rawget(package.loaded["scripts.budget"], "_rim_spent").st'))
        return int(rim_mv.counts.gate_reads) - gr0, gate_spent, st_spent
    finally:
        lua.execute("""
        local bud = package.loaded["scripts.budget"]
        if rawget(bud, "_orig_spend") then
          bud.spend = rawget(bud, "_orig_spend")
          rawset(bud, "_orig_spend", nil)
          rawset(bud, "_rim_spent", nil)
        end
        if rawget(bud, "_orig_begin") then
          bud.begin = rawget(bud, "_orig_begin")
          rawset(bud, "_orig_begin", nil)
        end
        """)


gr_sp_on, g_bud_on, st_bud_on = measure_gates_and_st(True, True, 2, ticks=64)
gr_sp_off, g_bud_off, st_bud_off = measure_gates_and_st(False, False, 2, ticks=36)
check(gr_sp_on == 6 and gr_sp_off == 12,
      f"movers spread_bursts GATE_TICKS: rate=2 reads every 12t when ON ({gr_sp_on}) vs every 3t when OFF ({gr_sp_off})")
check(g_bud_on > 0 and st_bud_on > 0 and g_bud_off == 0 and st_bud_off == 0,
      f"movers budget_account: charges gates ({g_bud_on}) and st ({st_bud_on}) when ON vs OFF ({g_bud_off}, {st_bud_off})")

gr_skip_on, _, _ = measure_gates_and_st(True, True, 0, drain=3000, ticks=12)
gr_skip_off, _, _ = measure_gates_and_st(False, True, 0, drain=3000, ticks=12)
check(gr_skip_on == 0 and gr_skip_off > 0,
      f"movers send_gates budget.left<=0: skips when ON ({gr_skip_on}) vs still reads when OFF ({gr_skip_off})")

# Cleanup & restore shared test state:
for e in rim_cleanup:
    if e.valid:
        e.destroy()
rim_set_perf()
rim_rb.reset()
rim_ins.reset()
rim_mv.reset()
send({"t": "rate", "l": 0})
send({"t": "budget", "u": rim_saved_bud})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": rim_saved_detail_r})
g.settings["global"]["f3d-max-focus-radius"] = lua.table_from({"value": rim_saved_max_r})
g.settings["global"]["f3d-mover-interval"] = lua.table_from({"value": rim_saved_mv_interval})
rim_ins.options.budget = rim_saved_ins_budget
send({"t": "focus", "x": rim_saved_focus[0], "y": rim_saved_focus[1], "r": rim_saved_focus[2]})
tick(2)
take()
