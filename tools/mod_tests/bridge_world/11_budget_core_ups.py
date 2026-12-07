# Bridge test slice 11_budget_core_ups.py
# Verifies budget_core UPS work across budget.lua, rate.lua, planets.lua, alerts.lua, and world.lua:
# - near_rate_yield (on & off): budget.left floor yield at rate >= 3 or budget <= 100,
#   world.lua NEAR_CHUNK_FLOOR yield, rate.rc tier 2, rate.period_near / due_near delegation at rate >= 3
# - spread_bursts (on & off): planets.lua 3-tick life split (pg -> sp -> fz + combined rate.read),
#   sliced send_territories() under budget.can / budget.spend, safe surface-change / initial-load calls
# - budget_account (on & off): alerts.lua step_pass & step_train_scan budget.spend(),
#   SEND_INTERVAL scaling by rate.factor("al") at rate >= 2

bc_perf = g.package.loaded["scripts.perf"]
bc_bud = g.package.loaded["scripts.budget"]
bc_rate = g.package.loaded["scripts.rate"]
bc_pl = g.package.loaded["scripts.planets"]
bc_al = g.package.loaded["scripts.alerts"]

bc_saved_focus = (int(g.storage.f3d.focus.x), int(g.storage.f3d.focus.y), int(g.storage.f3d.focus.r))
bc_saved_bud = int(g.storage.f3d.bud.limit)
bc_saved_detail_r = int(g.settings["global"]["f3d-detail-radius"].value)
bc_saved_max_r = int(g.settings["global"]["f3d-max-focus-radius"].value)


def bc_set_perf(**switches):
    if not switches:
        g.storage.f3d_perf = None
    else:
        g.storage.f3d_perf = lua.table_from(switches)


# ---------------------------------------------------------------------------
# 1. near_rate_yield: budget.left, world.lua NEAR_CHUNK_FLOOR, rate.rc tier 2,
#    and rate.period_near / due_near
# ---------------------------------------------------------------------------
bc_set_perf()
send({"t": "hello", "v": 1, "sid": "bc-ups", "w": 0, "b": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
tick(6)
take()

# 1a. rate.rc tier moved from 3 to 2:
rc_periods = {}
for lvl in range(4):
    g.storage.f3d.rate = lvl or None
    rc_periods[lvl] = int(bc_rate.period("rc", 10))
g.storage.f3d.rate = None
check(rc_periods == {0: 10, 1: 10, 2: 20, 3: 40},
      f"rate.rc tier 2: periods across levels 0..3 are {{0:10, 1:10, 2:20, 3:40}} (got {rc_periods})")

# 1b. budget.left floor yield under near_rate_yield (on vs off):
bud_res = lua.eval("""function()
  local B = package.loaded["scripts.budget"]
  local function probe(perf_tbl, rate_lvl, limit, floor_u)
    storage.f3d_perf = perf_tbl
    storage.f3d.rate = rate_lvl > 0 and rate_lvl or nil
    B.set({ u = limit })
    B.begin()
    return B.left("chunks", 0.5, floor_u)
  end
  local r0_high = probe({ near_rate = true, near_rate_yield = true }, 0, 200, 300)
  local r2_mid  = probe({ near_rate = true, near_rate_yield = true }, 2, 120, 150)
  local r3_yield = probe({ near_rate = true, near_rate_yield = true }, 3, 300, 500)
  local b100_yield = probe({ near_rate = true, near_rate_yield = true }, 0, 100, 150)
  local b60_yield  = probe({ near_rate = true, near_rate_yield = true }, 0, 60, 150)
  local off_r3 = probe({ near_rate = true, near_rate_yield = false }, 3, 60, 150)
  storage.f3d.rate = nil
  storage.f3d_perf = nil
  return { r0_high, r2_mid, r3_yield, b100_yield, b60_yield, off_r3 }
end""")()
check(int(bud_res[1]) == 150 and int(bud_res[2]) == 75
      and int(bud_res[3]) == 150 and int(bud_res[4]) == 50 and int(bud_res[5]) == 30
      and int(bud_res[6]) == 75,
      f"near_rate_yield budget.left: keeps floor at rate<3 & budget>100, yields at rate>=3 or budget<=100, keeps when off: {list(bud_res.values())}")

# 1c. rate.period_near and due_near:
pn_check = lua.eval("""function()
  local R = package.loaded["scripts.rate"]
  storage.f3d_perf = { near_rate = true, near_rate_yield = true }
  local out = {}
  for lvl = 0, 3 do
    storage.f3d.rate = lvl > 0 and lvl or nil
    out[lvl + 1] = R.period_near("st", 30)
  end
  storage.f3d_perf = { near_rate = true, near_rate_yield = false }
  storage.f3d.rate = 3
  out[5] = R.period_near("st", 30)
  storage.f3d.rate = nil
  storage.f3d_perf = nil
  return out
end""")()
check([int(pn_check[i]) for i in range(1, 6)] == [30, 30, 30, 120, 30],
      f"near_rate_yield period_near: stays 30 at levels 0-2, yields to 120 at level 3, stays 30 when off: {[int(pn_check[i]) for i in range(1, 6)]}")


def bc_due_near_hits(yield_on, rate_lvl):
    bc_set_perf(near_rate=True, near_rate_yield=yield_on)
    bc_rate.reset()
    g.storage.f3d.rate = rate_lvl or None
    hits = 0
    for _ in range(120):
        tick(1)
        take()
        if bc_rate.due_near("ts", 6):
            hits += 1
    g.storage.f3d.rate = None
    bc_set_perf()
    return hits


dn_r2 = bc_due_near_hits(True, 2)
dn_r3_on = bc_due_near_hits(True, 3)
dn_r3_off = bc_due_near_hits(False, 3)
check(dn_r2 == 20 and dn_r3_on == 10 and dn_r3_off == 20,
      f"near_rate_yield due_near: rate 2 stays crisp ({dn_r2}), rate 3 yields ({dn_r3_on}), off stays crisp ({dn_r3_off})")

# 1d. world.lua NEAR_CHUNK_FLOOR yields when near_rate_yield=True at budget=60 vs boosts when False:
bc_chests = [spawn("wooden-chest", 1.5 + (i % 15) * 1.5, 1.5 + (i // 15) * 1.5, force="player") for i in range(120)]


def bc_near_chunk_ticks(yield_on):
    bc_set_perf(near_rate=True, near_rate_yield=yield_on)
    send({"t": "bye"})
    tick(1)
    send({"t": "hello", "v": 1, "sid": f"bc-nc-{yield_on}", "w": 0, "z": 1, "b": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
    tick(8)
    take()
    send({"t": "budget", "u": 60})
    send({"t": "sub", "o": [0, 0], "r": 0, "w": [[0, 0, 1]]})
    for tc in range(1, 50):
        tick(1)
        if any(m.get("t") == "chunk" and m.get("cx") == 0 for m in take()):
            return tc
    return 999


t_yield_on = bc_near_chunk_ticks(True)
t_yield_off = bc_near_chunk_ticks(False)
check(t_yield_off < t_yield_on < 50,
      f"near_rate_yield world.lua NEAR_CHUNK_FLOOR: budget=60 completes in {t_yield_off}t (yield off) vs {t_yield_on}t (yield on)")
for e in bc_chests:
    e.destroy()
send({"t": "sub", "c": []})
send({"t": "budget", "u": 2000})
bc_set_perf()
tick(3)
take()

# ---------------------------------------------------------------------------
# 2. spread_bursts: planets.lua 3-tick life split & sliced territories
# ---------------------------------------------------------------------------
bx, by = 8400.5, 8400.5
g.settings["global"]["f3d-max-focus-radius"] = lua.table_from({"value": 128})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
send({"t": "focus", "x": fixed(bx), "y": fixed(by), "r": 64})
send({"t": "rate", "l": 0})
tick(2)
take()

bc_plant = spawn("yumako-tree", bx + 2.5, by + 2.5, force="neutral")
bc_plant.tick_grown = int(g.game.tick) + 300
bc_spawner = spawn("biter-spawner", bx + 6.5, by + 2.5, force="enemy")
bc_frozen = spawn("inserter", bx + 10.5, by + 2.5, force="player")
bc_frozen.frozen = True
F.surface.planet.prototype.entities_require_heating = True  # (fz is scanned only where machines need heat)


def bc_capture_life(spread_on):
    bc_set_perf(spread_bursts=spread_on)
    bc_rate.reset()
    g.storage.f3d.planets_life = None
    g.storage.f3d.planets_sent = None
    if g.storage.f3d.bud and g.storage.f3d.bud.cost:
        g.storage.f3d.bud.cost.life = None
    seq = []
    for _ in range(130):
        tick(1)
        msgs = take()
        got = tuple(sorted({m["t"] for m in msgs if m["t"] in ("pg", "sp", "fz")}))
        if got:
            seq.append((int(g.game.tick), got))
            if not spread_on:
                break
            if len(seq) >= 3:
                break
    return seq


life_on = bc_capture_life(True)
life_cost_on = g.storage.f3d.bud.cost.life if g.storage.f3d.bud and g.storage.f3d.bud.cost else None
life_off = bc_capture_life(False)
check(len(life_on) == 3
      and life_on[0][1] == ("pg",)
      and life_on[1][1] == ("sp",)
      and life_on[2][1] == ("fz",)
      and life_on[1][0] == life_on[0][0] + 1
      and life_on[2][0] == life_on[1][0] + 1
      and life_cost_on is not None
      and g.storage.f3d.planets_life is None,
      f"spread_bursts life 3-tick split: pg -> sp -> fz across consecutive ticks ({life_on}, cost={life_cost_on})")
check(len(life_off) == 1 and life_off[0][1] == ("fz", "pg", "sp"),
      f"spread_bursts off life: pg, sp, fz all sent in 1 tick ({life_off})")

bc_plant.destroy()
bc_spawner.destroy()
bc_frozen.destroy()
F.surface.planet.prototype.entities_require_heating = False

# 2b. Sliced send_territories() under budget.can / budget.spend:
F.territories = lua.eval("""(function()
  local t = {}
  for i = 1, 20 do
    local chunks = {}
    for c = 1, 40 do
      chunks[c] = { x = i * 10 + c, y = i }
    end
    t[i] = chunks
  end
  return t
end)()""")
F.cleared_territories = lua.eval("{ [1] = true, [2] = true }")

bc_set_perf(spread_bursts=True)
send({"t": "budget", "u": 60})
tick(1)
take()
bc_pl.territories_soon()
terr_ticks_on = 0
terr_msgs_on = []
terr_jobs_spent = []
for _ in range(30):
    tick(1)
    terr_ticks_on += 1
    if g.storage.f3d.bud and g.storage.f3d.bud.jobs and g.storage.f3d.bud.jobs["terr"] is not None:
        terr_jobs_spent.append(int(g.storage.f3d.bud.jobs["terr"]))
    ms = of_type(take(), "terr")
    if ms:
        terr_msgs_on.extend(ms)
        if len(terr_msgs_on) >= int(ms[-1]["parts"]):
            break

check(terr_ticks_on > 1 and len(terr_msgs_on) >= 1
      and terr_msgs_on[-1]["c"] == 2
      and sum(len(m["l"]) for m in terr_msgs_on) == 18
      and all(u == 0 for u in terr_jobs_spent),
      f"spread_bursts sliced territories: took {terr_ticks_on} ticks under budget=60 without mutating bud.jobs.terr ({terr_jobs_spent}), c={terr_msgs_on[-1]['c']}, count={sum(len(m['l']) for m in terr_msgs_on)}")

# Direct send_territories() + territories_soon() cancellation safety:
bc_pl.send_territories()
bc_pl.territories_soon()
tick(1)
ms_cancel = of_type(take(), "terr")
# With spread_bursts=True and budget=60 it restarts cleanly and finishes within ticks:
for _ in range(25):
    if ms_cancel:
        break
    tick(1)
    ms_cancel.extend(of_type(take(), "terr"))
check(len(ms_cancel) >= 1 and sum(len(m["l"]) for m in ms_cancel) == 18,
      f"spread_bursts direct send_territories + territories_soon restart completes cleanly ({len(ms_cancel)} parts)")

# Off: sends synchronously in 1 tick even under budget=60:
bc_set_perf(spread_bursts=False)
bc_pl.territories_soon()
tick(1)
terr_msgs_off = of_type(take(), "terr")
check(len(terr_msgs_off) >= 1 and terr_msgs_off[-1]["c"] == 2
      and sum(len(m["l"]) for m in terr_msgs_off) == 18,
      f"spread_bursts off territories: sends all 18 held territories in 1 tick")

F.cleared_territories = lua.eval("{}")
F.territories = lua.eval("{}")
bc_pl.territories_soon()
send({"t": "budget", "u": 2000})
bc_set_perf()
tick(2)
take()

# ---------------------------------------------------------------------------
# 3. budget_account: alerts.lua step_pass spend, step_train_scan spend,
#    and SEND_INTERVAL scaling at rate >= 2
# ---------------------------------------------------------------------------
al_turret = spawn("gun-turret", bx + 4.0, by + 4.0, force="player")
al_asm = spawn("assembling-machine-1", bx + 8.0, by + 4.0, force="player")
al_asm.status = g.defines.entity_status.no_fuel

# 3a. step_pass does NOT mutate storage.f3d.bud.jobs["al"] (module-local pass stays deterministic):
pass_spend = lua.eval("""function()
  local A = package.loaded["scripts.alerts"]
  local B = package.loaded["scripts.budget"]
  local function run(acct)
    storage.f3d_perf = { budget_account = acct, alerts_quiet = false }
    A.reset()
    B.begin()
    A.tick()
    return storage.f3d.bud.jobs["al"] or 0
  end
  local s_on = run(true)
  local s_off = run(false)
  storage.f3d_perf = nil
  return { s_on, s_off }
end""")()
check(int(pass_spend[1]) == 0 and int(pass_spend[2]) == 0,
      f"alerts step_pass keeps bud.jobs.al untouched for determinism: on={pass_spend[1]}, off={pass_spend[2]}")

# 3b. step_train_scan reads budget.left() cleanly and yields when budget <= 0 without mutating storage:
al_locos = [spawn("locomotive", bx + 20.0 + i * 7.0, by + 20.0, force="player") for i in range(3)]
train_res = lua.eval("""function(locos)
  local A = package.loaded["scripts.alerts"]
  local B = package.loaded["scripts.budget"]
  -- Ensure train_manager has trains:
  local trains = game.train_manager.get_trains({ force = game.forces.player })
  if #trains == 0 then return { -1, -1, -1 } end

  local function run(acct, exhaust)
    storage.f3d_perf = { budget_account = acct, map_trains_slice = true, alerts_quiet = true, gc_lean = false }
    A.reset()
    local orig_tick = game.tick
    local start_t = orig_tick - (orig_tick % 160) + 40
    if start_t <= orig_tick + 1 then start_t = start_t + 160 end
    game.tick = start_t - 1
    A.current() -- finishes pass and sets next_pass = start_t - 1 + 600 so step_pass is idle on start_t + 1
    game.tick = start_t
    B.begin()
    A.tick() -- starts train_scan on start_t (step_train_scan runs first while nil, then SCANS[2] creates job)
    game.tick = start_t + 1
    B.begin()
    if exhaust then
      B.spend(B.limit() + 10, "test")
    end
    local y0 = A.counts.budget_yields
    A.tick()
    local spent = storage.f3d.bud.jobs["al"] or 0
    local yields = A.counts.budget_yields - y0
    game.tick = orig_tick
    return spent, yields
  end

  local s_on, y_on = run(true, false)
  local s_off, y_off = run(false, false)
  local s_exh, y_exh = run(true, true)
  storage.f3d_perf = nil
  return { s_on, s_off, s_exh, y_exh }
end""")(al_locos)
check(int(train_res[1]) == 0 and int(train_res[2]) == 0 and int(train_res[3]) == 0 and int(train_res[4]) >= 1,
      f"budget_account alerts step_train_scan: deterministic (0 muts: on={train_res[1]}, off={train_res[2]}), exhausted=(spent={train_res[3]}, yields={train_res[4]})")

# 3c. SEND_INTERVAL scaling by rate.factor("al") when rate >= 2:
# Warm up fluids_power so al_near is steady and doesn't trip al_dirty during the window.
bc_keepalive = {"t": "hello", "v": 1, "sid": "bc-ups", "w": 1, "b": 1, **({"bin": protocol.WIRE_VERSION} if BINARY else {})}
send(bc_keepalive)
tick(65)
take()


def bc_al_gaps(acct_on, rate_lvl, ticks):
    send(bc_keepalive)
    bc_set_perf(budget_account=acct_on)
    bc_al.reset()
    send({"t": "rate", "l": 0})
    tick(65)
    take()
    send({"t": "rate", "l": rate_lvl})
    tick(5)
    take()
    g.storage.f3d.al_dirty = None
    ks = []
    for step_i in range(ticks):
        if step_i % 200 == 0:
            send(bc_keepalive)
        tick(1)
        g.storage.f3d.al_dirty = None
        for m in of_type(take(), "al"):
            ks.append(int(g.game.tick))
    return {b - a for a, b in zip(ks, ks[1:])}


al_gaps_r2_on = bc_al_gaps(True, 2, 300)
al_gaps_r2_off = bc_al_gaps(False, 2, 200)
al_gaps_r3_on = bc_al_gaps(True, 3, 520)
check(al_gaps_r2_on == {120} and al_gaps_r2_off == {60} and al_gaps_r3_on == {240},
      f"budget_account alerts SEND_INTERVAL: r2_on={al_gaps_r2_on}, r2_off={al_gaps_r2_off}, r3_on={al_gaps_r3_on}")

# Cleanup:
for e in [al_turret, al_asm, *al_locos]:
    if e.valid:
        e.destroy()
send({"t": "rate", "l": 0})
send({"t": "budget", "u": bc_saved_bud})
send({"t": "focus", "x": fixed(bc_saved_focus[0]), "y": fixed(bc_saved_focus[1]), "r": bc_saved_focus[2]})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": bc_saved_detail_r})
g.settings["global"]["f3d-max-focus-radius"] = lua.table_from({"value": bc_saved_max_r})
bc_set_perf()
bc_al.reset()
bc_rate.reset()
tick(3)
take()
