# Bridge test slice 14_robot_sched.py
# Verifies perf switch `robot_sched` (default ON) in robots.lua:
# (a) Switch defaults true in perf.OPTIONS and is listed in perf.ORDER
# (b) scan_strip() returns positive cost (and ingest_found doesn't return bogus nil cost)
# (c) Persistent O(1) ready queues (ready_near / ready_outer) & bucket cursor:
#     near (<=48t) drains before outer (>48t), >100 bots drain across ticks without drops,
#     untracked bots are lazily skipped without consuming max_checks while emitting `g`
# (d) Cached near_roboport() and find_ray_roboport() match robot_sched=false results
# (e) Sliced charging across >48 roboports finishes over multiple ticks, wakes bots, leaves bud.jobs.rb=0
# (f) Distance-tiered outer cadence checks <=48t bots much more often than >96t bots at rate=3,
#     and robot_sched=false restores legacy behavior

rs_perf = g.package.loaded["scripts.perf"]
rs_rb = g.package.loaded["scripts.robots"]
OT = g.defines.robot_order_type

rs_saved_focus = (int(g.storage.f3d.focus.x), int(g.storage.f3d.focus.y), int(g.storage.f3d.focus.r))
rs_saved_bud = int(g.storage.f3d.bud.limit)
rs_saved_max_r = int(g.settings["global"]["f3d-max-focus-radius"].value)
rs_saved_detail_r = int(g.settings["global"]["f3d-detail-radius"].value)


def rs_set_perf(**switches):
    if not switches:
        g.storage.f3d_perf = None
    else:
        g.storage.f3d_perf = lua.table_from(switches)


def rs_reset_session(rb_on=1):
    send({"t": "bye"})
    tick(1)
    send({
        "t": "hello",
        "v": 1,
        "sid": "rs-sched",
        "w": 0,
        "z": 0,
        "b": 1,
        "rb": rb_on,
        **({"bin": protocol.WIRE_VERSION} if BINARY else {}),
    })
    tick(10)
    take()


def rs_keepalive():
    send({
        "t": "hello",
        "v": 1,
        "sid": "rs-sched",
        "w": 1,
        "z": 0,
        "b": 1,
        "rb": 1,
        **({"bin": protocol.WIRE_VERSION} if BINARY else {}),
    })


def rs_tick(n=1):
    for _ in range(n):
        if int(g.game.tick) % 180 == 0:
            rs_keepalive()
        tick(1)


lua.execute("""
function F_rs_upvalue(fn, name, depth)
  depth = depth or 4
  for i = 1, 255 do
    local n, v = debug.getupvalue(fn, i)
    if not n then return nil end
    if n == name then return v end
    if type(v) == "function" and depth > 0 then
      local found = F_rs_upvalue(v, name, depth - 1)
      if found ~= nil then return found end
    end
  end
  return nil
end
""")

# (a) Switch registration & defaults
check(bool(rs_perf.OPTIONS["robot_sched"]) is True, "perf.lua: robot_sched defaults to true")
check("robot_sched" in list(rs_perf.ORDER.values()), "perf.lua: robot_sched listed in M.ORDER")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "robot_sched off"}))
check(bool(rs_perf.on("robot_sched")) is False, "/f3d-perf robot_sched off toggles switch off")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "robot_sched default"}))
check(bool(rs_perf.on("robot_sched")) is True, "/f3d-perf robot_sched default restores default on")

rs_x, rs_y = 9200.5, 9200.5
g.settings["global"]["f3d-max-focus-radius"] = lua.table_from({"value": 160})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
rs_cleanup = []

# (b) scan_strip returns positive cost (and ingest_found returns nil)
rs_set_perf()
rs_reset_session(rb_on=1)
send({"t": "budget", "u": 2000})
send({"t": "rate", "l": 0})
send({"t": "focus", "x": fixed(rs_x), "y": fixed(rs_y), "r": 64})
rs_rb.reset()
rs_dummy_bot = spawn("logistic-robot", rs_x + 2.0, rs_y + 2.0, force="player")
rs_cleanup.append(rs_dummy_bot)
strip_cost = lua.eval("""(function()
  local rb = package.loaded["scripts.robots"]
  local state_of = F_rs_upvalue(rb.tick, "state_of", 3)
  local scan_strip = F_rs_upvalue(rb.tick, "scan_strip", 3)
  local ingest_found = F_rs_upvalue(scan_strip, "ingest_found", 2)
  local st = state_of(storage.f3d)
  local surf = game.surfaces[1]
  local c = scan_strip(surf, storage.f3d, st, game.tick, {"logistic-robot", "construction-robot"}, nil, true)
  local ig = ingest_found(st, {}, game.tick, nil, true)
  return c, ig
end)()""")
check(strip_cost[0] is not None and int(strip_cost[0]) > 0 and strip_cost[1] is None,
      f"scan_strip returns positive cost ({strip_cost[0]}) and ingest_found returns nil ({strip_cost[1]})")
rs_dummy_bot.destroy()
rs_cleanup.clear()
rs_rb.reset()
tick(2)
take()

# (c) Persistent O(1) ready queues: near before outer, >100 bots drain across ticks, lazy skip of untrack()ed + gone `g`
rs_near_bots = []
rs_outer_bots = []
for i in range(60):
    b = spawn("logistic-robot", rs_x + (i % 10) * 1.5 - 7.0, rs_y + (i // 10) * 1.5 - 4.0, force="player")
    b.energy = 1500000
    rs_near_bots.append(b)
for i in range(80):
    b = spawn("logistic-robot", rs_x + 56.0 + (i % 8) * 1.5, rs_y + (i // 8) * 1.5 - 6.0, force="player")
    b.energy = 1500000
    rs_outer_bots.append(b)
rs_cleanup.extend(rs_near_bots)
rs_cleanup.extend(rs_outer_bots)

rs_set_perf(robot_sched=True, robot_opt=True, near_first=True, budget_account=True)
rs_reset_session(rb_on=1)
send({"t": "budget", "u": 2000})
send({"t": "rate", "l": 0})
send({"t": "focus", "x": fixed(rs_x), "y": fixed(rs_y), "r": 128})
rs_rb.reset()
rs_tick(40)  # complete full 8-strip sweep across all 140 robots
take()

# Cap budget so max_checks is ~80-100 (< 140, >= 60), then force all 140 bots ready simultaneously via speed modifier bump:
send({"t": "budget", "u": 110})
lua.execute("""
local rb = package.loaded["scripts.robots"]
local state_of = F_rs_upvalue(rb.tick, "state_of", 3)
state_of(storage.f3d).last_mod_tick = nil
""")
g.game.forces["player"].worker_robots_speed_modifier = 0.5
c_before = int(rs_rb.counts.robot_checks)
rs_tick(1)
c_t1 = int(rs_rb.counts.robot_checks) - c_before
msgs_q1 = take()

q_state_t1 = lua.eval("""(function()
  local rb = package.loaded["scripts.robots"]
  local state_of = F_rs_upvalue(rb.tick, "state_of", 3)
  local st = state_of(storage.f3d)
  local b_next = st.buckets[game.tick + 1]
  local b_next_n = 0
  if b_next then for _ in pairs(b_next) do b_next_n = b_next_n + 1 end end
  return {
    rn_rem = st.rn_tail - st.rn_head + 1,
    ro_rem = st.ro_tail - st.ro_head + 1,
    b_next_n = b_next_n,
  }
end)()""")
near_checked_t1 = lua.eval("""(function(units)
  local rb = package.loaded["scripts.robots"]
  local state_of = F_rs_upvalue(rb.tick, "state_of", 3)
  local st = state_of(storage.f3d)
  local ok = 0
  for _, u in ipairs(units) do
    local r = st.tracked[u]
    if r and r.last_check_tick == game.tick then ok = ok + 1 end
  end
  return ok
end)""" )(lua.table_from([int(b.unit_number) for b in rs_near_bots]))

check(60 <= c_t1 <= 110 and int(near_checked_t1) == 60
      and int(q_state_t1["rn_rem"]) == 0 and int(q_state_t1["ro_rem"]) >= 30
      and int(q_state_t1["b_next_n"]) == 0,
      f"ready queue tick 1: all 60 near checked first ({near_checked_t1}/60, total={c_t1}), "
      f"rn_rem={q_state_t1['rn_rem']}, ro_rem={q_state_t1['ro_rem']}, b_next={q_state_t1['b_next_n']}")

# Untrack 3 still-queued outer robots while leaving them in ready_outer, and destroy 2 more:
untracked_units = [int(b.unit_number) for b in rs_outer_bots[-5:]]
for b in rs_outer_bots[-5:]:
    b.destroy()
lua.eval("""(function(units)
  local rb = package.loaded["scripts.robots"]
  local state_of = F_rs_upvalue(rb.tick, "state_of", 3)
  local untrack = F_rs_upvalue(rb.tick, "untrack", 3)
  local st = state_of(storage.f3d)
  for i = 1, 3 do
    untrack(st, units[i], true)
  end
end)""" )(lua.table_from(untracked_units))

# Drain remaining queued outer bots across next 3 ticks (give comfortable budget so all drain):
send({"t": "budget", "u": 2000})
g.game.forces["player"].worker_robots_speed_modifier = 0.0
gone_seen = set()
for _ in range(3):
    rs_tick(1)
    for m in of_type(take(), "rb"):
        for u in (m.get("g") or []):
            gone_seen.add(int(u))

q_state_done = lua.eval("""(function(surv)
  local rb = package.loaded["scripts.robots"]
  local state_of = F_rs_upvalue(rb.tick, "state_of", 3)
  local st = state_of(storage.f3d)
  local missed = 0
  for _, u in ipairs(surv) do
    local r = st.tracked[u]
    if not r or r.last_check_tick < game.tick - 10 then missed = missed + 1 end
  end
  return {
    rn_head = st.rn_head, rn_tail = st.rn_tail,
    ro_head = st.ro_head, ro_tail = st.ro_tail,
    missed = missed,
  }
end)""" )(lua.table_from([int(b.unit_number) for b in rs_near_bots + rs_outer_bots[:-5]]))

check(int(q_state_done["rn_head"]) == 1 and int(q_state_done["rn_tail"]) == 0
      and int(q_state_done["ro_head"]) == 1 and int(q_state_done["ro_tail"]) == 0
      and int(q_state_done["missed"]) == 0
      and set(untracked_units) <= gone_seen,
      f"ready queue drain + lazy skip: state={to_py(q_state_done)}, gone_ok={set(untracked_units) <= gone_seen}")

for b in rs_cleanup:
    if b.valid:
        b.destroy()
rs_cleanup.clear()
rs_rb.reset()
tick(2)
take()

# (d) Cached near_roboport and find_ray_roboport parity with robot_sched=false
rs_rps = [
    spawn("roboport", rs_x - 40.0, rs_y - 40.0, force="player"),
    spawn("roboport", rs_x - 5.0, rs_y - 5.0, force="player"),
    spawn("roboport", rs_x + 30.0, rs_y + 1.0, force="player"),
    spawn("roboport", rs_x + 65.0, rs_y + 2.0, force="player"),
    spawn("roboport", rs_x + 1.0, rs_y + 45.0, force="player"),
    spawn("roboport", rs_x - 2.0, rs_y - 70.0, force="player"),
]
rs_cleanup.extend(rs_rps)
rs_set_perf(robot_sched=True, robot_opt=True)
rs_reset_session(rb_on=1)
send({"t": "budget", "u": 2000})
send({"t": "rate", "l": 0})
send({"t": "focus", "x": fixed(rs_x), "y": fixed(rs_y), "r": 128})
rs_rb.reset()
rs_tick(2)
take()

# Destroy one roboport after scan_roboports to also test stale cached invalid rp handling:
rs_rps[1].destroy()
rp_parity = lua.eval("""(function(ox, oy)
  local rb = package.loaded["scripts.robots"]
  local state_of = F_rs_upvalue(rb.tick, "state_of", 3)
  local near_rp = F_rs_upvalue(rb.tick, "near_roboport", 4)
  local ray_rp = F_rs_upvalue(rb.tick, "find_ray_roboport", 4)
  local st = state_of(storage.f3d)
  local pts = {
    {ox - 40.5, oy - 39.5, 1.5},
    {ox - 5.0, oy - 5.0, 1.5},
    {ox + 29.2, oy + 1.4, 1.5},
    {ox + 10.0, oy + 10.0, 1.5},
    {ox + 32.0, oy + 0.0, 4.0},
  }
  for i, p in ipairs(pts) do
    local a = near_rp(st, p[1], p[2], p[3], true)
    local b = near_rp(st, p[1], p[2], p[3], false)
    local ua = a and a.unit_number or 0
    local ub = b and b.unit_number or 0
    if ua ~= ub then return "near mismatch " .. i .. ": " .. ua .. " vs " .. ub end
  end
  local rays = {
    {ox, oy + 1.0, 0.25, 120, 0.008},
    {ox + 1.0, oy, 0.50, 120, 0.008},
    {ox - 2.0, oy, 0.0, 120, 0.008},
    {ox, oy, 0.75, 120, 0.006},
    {ox - 40.0, oy + 20.0, 0.0, 120, 0.006},
    {ox - 5.0, oy + 20.0, 0.0, 120, 0.008},
    {ox + 5.0, oy + 5.0, 0.125, 120, 0.008},
  }
  for i, r in ipairs(rays) do
    local a = ray_rp(st, r[1], r[2], r[3], r[4], r[5], true)
    local b = ray_rp(st, r[1], r[2], r[3], r[4], r[5], false)
    local ua = a and a.unit_number or 0
    local ub = b and b.unit_number or 0
    if ua ~= ub then return "ray mismatch " .. i .. ": " .. ua .. " vs " .. ub end
  end
  return "ok"
end)""" )(rs_x, rs_y)
check(rp_parity == "ok", f"near_roboport & find_ray_roboport parity (sched=true vs false): {rp_parity}")

# (e) Sliced charging across >48 roboports finishes over multiple ticks, wakes charging bots, bud.jobs.rb == 0
for i in range(60):
    rp = spawn("roboport", rs_x - 30.0 + (i % 10) * 6.0, rs_y - 30.0 + (i // 10) * 6.0, force="player")
    rs_cleanup.append(rp)
rs_chg_bot = spawn("logistic-robot", rs_x + 1.0, rs_y + 1.0, force="player")
rs_chg_bot.energy = 1500000
rs_cleanup.append(rs_chg_bot)

rs_set_perf(robot_sched=True, robot_opt=True, budget_account=True)
rs_reset_session(rb_on=1)
send({"t": "budget", "u": 2000})
send({"t": "rate", "l": 0})
send({"t": "focus", "x": fixed(rs_x), "y": fixed(rs_y), "r": 128})
rs_rb.reset()
rs_tick(15)
while lua.eval("""(function()
  local rb = package.loaded["scripts.robots"]
  local state_of = F_rs_upvalue(rb.tick, "state_of", 3)
  return state_of(storage.f3d).ch_job ~= nil
end)()"""):
    rs_tick(1)
take()

# Attach rs_chg_bot to the last roboport's charging_robots (index > 48 so processed on slice 2):
rs_cleanup[-2].logistic_cell.charging_robots[1] = rs_chg_bot
# Advance until charging_robots is polled (starts ch_job):
poll0 = int(rs_rb.counts.ch_polls)
started_slice = False
finished_wake = False
rb_bud_max = 0
for _ in range(20):
    rs_tick(1)
    rb_bud_max = max(rb_bud_max, int(g.storage.f3d.bud.jobs["rb"] or 0))
    ms = take()
    ch_state = lua.eval("""(function()
      local rb = package.loaded["scripts.robots"]
      local state_of = F_rs_upvalue(rb.tick, "state_of", 3)
      local st = state_of(storage.f3d)
      return st.ch_job ~= nil and st.ch_job.idx or 0
    end)()""")
    if int(ch_state) > 1:
        started_slice = True
        check(int(rs_rb.counts.ch_polls) == poll0,
              f"sliced charging mid-job: ch_polls stays {poll0} before final slice (idx={ch_state})")
    for m in of_type(ms, "rb"):
        u = m.get("u") or []
        for i in range(0, len(u) - 10, 11):
            if u[i] == int(rs_chg_bot.unit_number) and (u[i + 10] & 256) != 0:
                finished_wake = True
    if finished_wake and int(rs_rb.counts.ch_polls) > poll0:
        break

check(started_slice and finished_wake and int(rs_rb.counts.ch_polls) > poll0 and rb_bud_max == 0,
      f"sliced charging (>48 roboports): sliced={started_slice}, woke_charging={finished_wake}, "
      f"ch_polls={poll0}->{int(rs_rb.counts.ch_polls)}, bud.jobs.rb={rb_bud_max}")

for e in rs_cleanup:
    if e.valid:
        e.destroy()
rs_cleanup.clear()
rs_rb.reset()
tick(2)
take()

# (f) Distance-tiered outer cadence at rate=3 vs robot_sched=false
rs_chest_near = spawn("wooden-chest", rs_x + 40.0, rs_y, force="player")
rs_chest_mid = spawn("wooden-chest", rs_x + 70.0, rs_y + 40.0, force="player")
rs_chest_far = spawn("wooden-chest", rs_x + 110.0, rs_y + 40.0, force="player")
rs_bot_near = spawn("logistic-robot", rs_x + 10.0, rs_y, force="player")
rs_bot_mid = spawn("logistic-robot", rs_x + 70.0, rs_y, force="player")
rs_bot_far = spawn("logistic-robot", rs_x + 110.0, rs_y, force="player")
rs_bot_near.orientation = 0.25
rs_bot_mid.orientation = 0.5
rs_bot_far.orientation = 0.5
rs_bot_near.robot_order_queue = lua.table_from([lua.table_from({"type": OT.pickup, "target": rs_chest_near})])
rs_bot_mid.robot_order_queue = lua.table_from([lua.table_from({"type": OT.pickup, "target": rs_chest_mid})])
rs_bot_far.robot_order_queue = lua.table_from([lua.table_from({"type": OT.pickup, "target": rs_chest_far})])
rs_cleanup.extend([rs_chest_near, rs_chest_mid, rs_chest_far, rs_bot_near, rs_bot_mid, rs_bot_far])


def measure_tier_checks_clean(sched_on):
    rs_set_perf(robot_sched=sched_on, robot_opt=True, budget_account=True)
    rs_reset_session(rb_on=1)
    send({"t": "budget", "u": 2000})
    send({"t": "rate", "l": 0})
    send({"t": "focus", "x": fixed(rs_x), "y": fixed(rs_y), "r": 128})
    rs_rb.reset()
    rs_tick(36)  # fast initial sweep at rate=0
    take()
    send({"t": "rate", "l": 3})
    rs_tick(10)
    take()
    u_near = int(rs_bot_near.unit_number)
    u_mid = int(rs_bot_mid.unit_number)
    u_far = int(rs_bot_far.unit_number)
    counts = {u_near: 0, u_mid: 0, u_far: 0}
    last_seen = {}
    for _ in range(180):
        rs_tick(1)
        take()
        ticks_now = lua.eval("""(function(u1, u2, u3)
          local rb = package.loaded["scripts.robots"]
          local state_of = F_rs_upvalue(rb.tick, "state_of", 3)
          local st = state_of(storage.f3d)
          local function lc(u) return st.tracked[u] and st.tracked[u].last_check_tick or -1 end
          return {lc(u1), lc(u2), lc(u3)}
        end)""" )(u_near, u_mid, u_far)
        for idx, u in enumerate((u_near, u_mid, u_far), start=1):
            val = int(ticks_now[idx])
            if u in last_seen and val != last_seen[u]:
                counts[u] += 1
            last_seen[u] = val
    return counts[u_near], counts[u_mid], counts[u_far]


c_near_on, c_mid_on, c_far_on = measure_tier_checks_clean(True)
c_near_off, c_mid_off, c_far_off = measure_tier_checks_clean(False)
check(c_near_on >= c_far_on * 3 and c_near_on > c_mid_on >= c_far_on and c_far_on < c_far_off,
      f"distance-tiered outer cadence at rate=3: ON(near={c_near_on}, mid={c_mid_on}, far={c_far_on}) vs "
      f"OFF(near={c_near_off}, mid={c_mid_off}, far={c_far_off})")

# Cleanup & restore shared test state
for e in rs_cleanup:
    if e.valid:
        e.destroy()
rs_set_perf()
rs_rb.reset()
send({"t": "bye"})
tick(1)
take()
send({"t": "hello", "v": 1, "sid": "s1", "w": 1, "z": 1, "b": 1})
send({"t": "rate", "l": 0})
send({"t": "budget", "u": rs_saved_bud})
g.settings["global"]["f3d-max-focus-radius"] = lua.table_from({"value": rs_saved_max_r})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": rs_saved_detail_r})
send({"t": "focus", "x": rs_saved_focus[0], "y": rs_saved_focus[1], "r": rs_saved_focus[2]})
tick(2)
take()
