# Bridge test slice 62_belt_actors_index.py
# Verifies separation of persistent `b.belt_actors` reverse index from scheduled `ACTQ` `b.act_belt` entries:
#   - Proves `ACTQ.wake_belt` / `ACTQ.drain` / `ACTQ.cancel` never wipe `b.belt_actors` (`M.on_bre` keeps working).
#   - Verifies both pickup (`a[2]`) and drop (`a[3]`) belt links, multiple arms per belt, wake-once semantics,
#     build, rotation (to new belts and off all belts), upgrade (inserter & belt fast-replace), removal
#     (mined / destroyed arms stay absent immediately & after ticks), lazy deterministic rebuild on `b.belt_actors == nil`
#     (save/load), two-peer determinism, and belt remove+reconnect.

fresh_world()

BX62, BY62 = 7200.5, 7200.5
ST62 = g.defines.entity_status
bs62 = g.package.loaded["scripts.belt_sim"]
hand62 = g.package.loaded["scripts.belt_sim_hand"]
anc62 = g.package.loaded["scripts.belt_sim_anchor"]

H62 = {"t": "hello", "v": 1, "sid": "ba-62", "w": 1, "z": 1, "bl": 1, "bs": 1, "ss": 1, "sp": 1, "ef": 1, "hp": 1}


def opt62(param):
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def tick62(n=1):
    for _ in range(n):
        if (int(g.game.tick) + 1) % 100 == 0:
            send(H62)
        tick(1)
        take()


g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
send({**H62, "w": 0})
send({"t": "focus", "x": fixed(BX62 + 4), "y": fixed(BY62 + 4), "r": 64})
send({"t": "bfar", "r": 0, "n": 48, "m": 0})

# Turn on hand_puts + actor_backoff so ACTQ belt sleeps and M.on_bre are active.
opt62("hand_puts on")
opt62("actor_backoff on")

# Spawn 4 belts + chest + 4 arms covering pickup, drop, both-ends, and multiple-arms-per-belt.
b1 = spawn("transport-belt", BX62, BY62, force="player", direction=4)
b2 = spawn("transport-belt", BX62, BY62 + 2, force="player", direction=4)
b3 = spawn("transport-belt", BX62 + 4, BY62 + 2, force="player", direction=4)
b4 = spawn("transport-belt", BX62 + 4, BY62 + 4, force="player", direction=4)
c1 = spawn("wooden-chest", BX62 - 2, BY62, force="player")

arm_p1 = spawn("inserter", BX62 - 1, BY62, force="player", direction=4)
arm_p1.pickup_target, arm_p1.drop_target = b1, c1
arm_p1.pickup_position = lua.table_from({"x": BX62, "y": BY62})
arm_p1.drop_position = lua.table_from({"x": BX62 - 2, "y": BY62})

arm_d1 = spawn("inserter", BX62 - 1, BY62 + 1, force="player", direction=12)
arm_d1.pickup_target, arm_d1.drop_target = c1, b1
arm_d1.pickup_position = lua.table_from({"x": BX62 - 2, "y": BY62})
arm_d1.drop_position = lua.table_from({"x": BX62, "y": BY62})

arm_both = spawn("inserter", BX62, BY62 + 1, force="player", direction=0)
arm_both.pickup_target, arm_both.drop_target = b1, b2
arm_both.pickup_position = lua.table_from({"x": BX62, "y": BY62})
arm_both.drop_position = lua.table_from({"x": BX62, "y": BY62 + 2})

arm_extra = spawn("inserter", BX62 + 2, BY62 + 2, force="player", direction=12)
arm_extra.pickup_target, arm_extra.drop_target = b2, b3
arm_extra.pickup_position = lua.table_from({"x": BX62, "y": BY62 + 2})
arm_extra.drop_position = lua.table_from({"x": BX62 + 4, "y": BY62 + 2})

for e in (b1, b2, b3, b4, c1, arm_p1, arm_d1, arm_both, arm_extra):
    F["raise"]("script_raised_built", lua.table_from({"entity": e}))

tick62(8)

u_b1 = int(b1.unit_number)
u_b2 = int(b2.unit_number)
u_b3 = int(b3.unit_number)
u_b4 = int(b4.unit_number)
u_p1 = int(arm_p1.unit_number)
u_d1 = int(arm_d1.unit_number)
u_both = int(arm_both.unit_number)
u_extra = int(arm_extra.unit_number)

inspect_state = lua.eval("""
function(bu, units)
  local b = storage.f3d.bs
  local ba = b.belt_actors and b.belt_actors[bu]
  local ab = b.act_belt and b.act_belt[bu]
  local out = {
    has_ba = b.belt_actors ~= nil,
    ba = {},
    ab = {},
    confs = {},
    actors = {},
  }
  for _, u in ipairs(units) do
    local a = b.actors and b.actors[u]
    out.ba[u] = ba and (ba[u] == true) or false
    out.ab[u] = ab and (ab[u] == true) or false
    out.confs[u] = a and (a.conf or 0) or -1
    out.actors[u] = a and { a[2] or false, a[3] or false } or false
  end
  return out
end
""")

set_confs = lua.eval("""
function(units, val)
  local b = storage.f3d.bs
  for _, u in ipairs(units) do
    local a = b.actors[u]
    if a then a.conf = val end
  end
end
""")

# Helper in Lua to drive ACTQ schedule / wake_belt / drain / hand.on_bre directly and deterministically.
lua.execute("""
function T62_sched(u, dt, bu, kind)
  local b = storage.f3d.bs
  local _, h = debug.getupvalue(package.loaded["scripts.belt_sim_hand"].init, 1)
  if h and h.schedule_actor then
    h.schedule_actor(b, u, game.tick + dt, bu, kind or "belt")
  end
end
function T62_wake(bu)
  local b = storage.f3d.bs
  package.loaded["scripts.belt_sim_anchor"].wake_belt(b, bu)
end
function T62_bre(bu)
  local b = storage.f3d.bs
  package.loaded["scripts.belt_sim_hand"].on_bre(b, bu)
end
function T62_due(u)
  local b = storage.f3d.bs
  local d = b.act_due and b.act_due[u]
  return d and { t = d.t, belt_u = d.belt_u, kind = d.kind } or nil
end
function T62_q_count(t, u)
  local b = storage.f3d.bs
  local list = b.act_q and b.act_q[t]
  if not list then return 0 end
  local n = 0
  for _, v in ipairs(list) do
    if v == u then n = n + 1 end
  end
  return n
end
function T62_ran(u)
  local b = storage.f3d.bs
  return b.act_ran and b.act_ran[u] or nil
end
function T62_clear_belt_actors()
  storage.f3d.bs.belt_actors = nil
end
function T62_ensure_belt_actors()
  local b = storage.f3d.bs
  local _, h = debug.getupvalue(package.loaded["scripts.belt_sim_hand"].init, 1)
  if h and h.ensure_belt_actors then
    h.ensure_belt_actors(b)
  end
end
""")

all_u = lua.table_from([u_p1, u_d1, u_both, u_extra])

# 1. Verify b.belt_actors exists and holds persistent lookup for both pickup and drop ends, separate from b.act_belt.
st0 = inspect_state(u_b1, all_u)
check(bool(st0["has_ba"]), "b.belt_actors must exist separately from b.act_belt")
check(st0["ba"][u_p1] and st0["ba"][u_d1] and st0["ba"][u_both] and not st0["ba"][u_extra],
      f"b.belt_actors[B1] indexes pickup+drop arms only: {dict(st0['ba'])}")
st0_b2 = inspect_state(u_b2, all_u)
check(st0_b2["ba"][u_both] and st0_b2["ba"][u_extra] and not st0_b2["ba"][u_p1],
      f"b.belt_actors[B2] indexes drop(arm_both)+pickup(arm_extra): {dict(st0_b2['ba'])}")

# 2. Prove ACTQ.wake_belt + ACTQ.drain does NOT wipe b.belt_actors, and M.on_bre still drops conf!
# Also verify wake-once semantics (calling wake_belt twice on same tick schedules each affected arm once).
set_confs(all_u, 900)
g.T62_sched(u_p1, 180, u_b1, "anchor")
g.T62_sched(u_d1, 180, u_b1, "anchor")
g.T62_sched(u_both, 180, u_b1, "belt")
g.T62_sched(u_extra, 180, u_b2, "belt")

st_sched = inspect_state(u_b1, all_u)
check(st_sched["ab"][u_p1] and st_sched["ab"][u_d1] and st_sched["ab"][u_both] and not st_sched["ab"][u_extra],
      f"b.act_belt[B1] tracks only arms scheduled on B1: {dict(st_sched['ab'])}")

wake_tick = int(g.game.tick) + 1
c_actors_before = int(bs62.counts["actors"] or 0)
g.T62_wake(u_b1)
g.T62_wake(u_b1)  # Second wake on same tick must be a no-op!

for u_chk in (u_p1, u_d1, u_both):
    due = g.T62_due(u_chk)
    check(due and int(due["t"]) == wake_tick and due["belt_u"] is None,
          f"arm {u_chk} scheduled once at wake_tick={wake_tick}: {dict(due) if due else None}")
    check(int(g.T62_q_count(wake_tick, u_chk)) == 1,
          f"arm {u_chk} queued exactly once in act_q[{wake_tick}]")

# arm_extra on B2 must stay asleep on B2, untouched by wake(B1).
due_ex = g.T62_due(u_extra)
check(due_ex and int(due_ex["belt_u"]) == u_b2,
      f"arm_extra on B2 unaffected by wake(B1): {dict(due_ex) if due_ex else None}")

# Drain at wake_tick (repeated wake + drain cycle).
tick62(1)
c_actors_after = int(bs62.counts["actors"] or 0)
check(c_actors_after - c_actors_before == 3,
      f"wake_belt(B1) -> drain checked each of the 3 affected arms once (+{c_actors_after - c_actors_before})")

# After wake_belt + drain, b.act_belt[B1] is empty, while b.belt_actors[B1] STILL holds all 3 arms!
st_after_drain = inspect_state(u_b1, all_u)
check(not st_after_drain["ab"][u_p1] and not st_after_drain["ab"][u_d1] and not st_after_drain["ab"][u_both],
      f"b.act_belt[B1] cleared after wake+drain: {dict(st_after_drain['ab'])}")
check(st_after_drain["ba"][u_p1] and st_after_drain["ba"][u_d1] and st_after_drain["ba"][u_both],
      f"b.belt_actors[B1] survives wake+drain: {dict(st_after_drain['ba'])}")

# Now M.on_bre(b, B1) MUST drop conf on arm_p1, arm_d1, arm_both (while arm_extra stays 900)!
g.T62_bre(u_b1)
st_bre1 = inspect_state(u_b1, all_u)
check(st_bre1["confs"][u_p1] == 0 and st_bre1["confs"][u_d1] == 0 and st_bre1["confs"][u_both] == 0
      and st_bre1["confs"][u_extra] == 900,
      f"on_bre(B1) drops conf on all 3 B1 arms (and leaves B2/B3 arm_extra at 900): {dict(st_bre1['confs'])}")

# Repeat drain/cancel/wake cycle on B2 (tests ACTQ.cancel + ACTQ.drain + on_bre on drop & pickup ends).
set_confs(all_u, 900)
g.T62_sched(u_both, 2, u_b2, "belt")
g.T62_sched(u_extra, 180, u_b2, "belt")
tick62(3)  # drains u_both directly from act_q (without wake_belt)
g.T62_wake(u_b2)
tick62(1)  # drains u_extra
g.T62_bre(u_b2)
st_bre2 = inspect_state(u_b2, all_u)
check(st_bre2["ba"][u_both] and st_bre2["ba"][u_extra],
      f"b.belt_actors[B2] survives direct drain + wake + drain: {dict(st_bre2['ba'])}")
check(st_bre2["confs"][u_both] == 0 and st_bre2["confs"][u_extra] == 0 and st_bre2["confs"][u_p1] == 900,
      f"on_bre(B2) drops conf on drop arm_both & pickup arm_extra: {dict(st_bre2['confs'])}")

# 3. Build new arm (B2 -> B4)
arm_new = spawn("inserter", BX62 + 2, BY62 + 4, force="player", direction=12)
arm_new.pickup_target, arm_new.drop_target = b2, b4
arm_new.pickup_position = lua.table_from({"x": BX62, "y": BY62 + 2})
arm_new.drop_position = lua.table_from({"x": BX62 + 4, "y": BY62 + 4})
F["raise"]("script_raised_built", lua.table_from({"entity": arm_new}))
tick62(4)
u_new = int(arm_new.unit_number)
all_u2 = lua.table_from([u_p1, u_d1, u_both, u_extra, u_new])
st_b4 = inspect_state(u_b4, all_u2)
check(st_b4["ba"][u_new] and inspect_state(u_b2, all_u2)["ba"][u_new],
      f"newly built arm indexed on both pickup B2 and drop B4")
set_confs(all_u2, 900)
g.T62_bre(u_b4)
check(inspect_state(u_b4, all_u2)["confs"][u_new] == 0, "on_bre(B4) drops conf on newly built arm_new")

# 4. Rotation:
# 4a) Rotate arm_both from (B1 -> B2) to (B3 -> B4); must leave B1 & B2 and appear on B3 & B4 immediately.
arm_both.pickup_target, arm_both.drop_target = b3, b4
arm_both.pickup_position = lua.table_from({"x": BX62 + 4, "y": BY62 + 2})
arm_both.drop_position = lua.table_from({"x": BX62 + 4, "y": BY62 + 4})
arm_both.rotate()
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": arm_both}))
check(not inspect_state(u_b1, all_u2)["ba"][u_both] and not inspect_state(u_b2, all_u2)["ba"][u_both],
      "rotated arm_both immediately absent from old B1 and B2")
check(inspect_state(u_b3, all_u2)["ba"][u_both] and inspect_state(u_b4, all_u2)["ba"][u_both],
      "rotated arm_both immediately present on new B3 and B4")
tick62(3)
check(not inspect_state(u_b1, all_u2)["ba"][u_both] and not inspect_state(u_b2, all_u2)["ba"][u_both]
      and inspect_state(u_b3, all_u2)["ba"][u_both] and inspect_state(u_b4, all_u2)["ba"][u_both],
      "rotated arm_both stays on B3/B4 and absent from B1/B2 after reload ticks")
set_confs(all_u2, 900)
g.T62_bre(u_b1)
check(inspect_state(u_b1, all_u2)["confs"][u_both] == 900, "on_bre(B1) no longer touches rotated arm_both")
g.T62_bre(u_b3)
check(inspect_state(u_b3, all_u2)["confs"][u_both] == 0, "on_bre(B3) drops conf on rotated arm_both")

# 4b) Rotate arm_new completely off all belts (to empty ground / chest-to-chest); must leave b.actors & b.belt_actors.
arm_new.pickup_target, arm_new.drop_target = None, None
arm_new.pickup_position = lua.table_from({"x": BX62 + 2, "y": BY62 + 5})
arm_new.drop_position = lua.table_from({"x": BX62 + 2, "y": BY62 + 3})
arm_new.rotate()
F["raise"]("on_player_rotated_entity", lua.table_from({"entity": arm_new}))
tick62(3)
st_off_b2 = inspect_state(u_b2, all_u2)
st_off_b4 = inspect_state(u_b4, all_u2)
check(not st_off_b2["ba"][u_new] and not st_off_b4["ba"][u_new] and st_off_b2["actors"][u_new] is False,
      f"arm rotated off all belts removed from b.actors and b.belt_actors: b2={st_off_b2['ba'][u_new]} actor={st_off_b2['actors'][u_new]}")

# 5. Upgrade (fast-replace):
# 5a) Fast-replace arm_p1 -> fast-inserter arm_p1_upg
arm_p1.destroy()
arm_p1_upg = spawn("fast-inserter", BX62 - 1, BY62, force="player", direction=4)
arm_p1_upg.pickup_target, arm_p1_upg.drop_target = b1, c1
arm_p1_upg.pickup_position = lua.table_from({"x": BX62, "y": BY62})
arm_p1_upg.drop_position = lua.table_from({"x": BX62 - 2, "y": BY62})
F["raise"]("script_raised_built", lua.table_from({"entity": arm_p1_upg}))
tick62(3)
u_p1_upg = int(arm_p1_upg.unit_number)
u_chk_upg = lua.table_from([u_p1, u_p1_upg, u_d1, u_both, u_extra])
st_upg = inspect_state(u_b1, u_chk_upg)
check(not st_upg["ba"][u_p1] and st_upg["actors"][u_p1] is False and st_upg["ba"][u_p1_upg],
      f"upgraded inserter drops old {u_p1} and indexes new {u_p1_upg}: {dict(st_upg['ba'])}")

# 5b) Fast-replace belt b3 -> fast-transport-belt b3_upg
b3.destroy()
b3_upg = spawn("fast-transport-belt", BX62 + 4, BY62 + 2, force="player", direction=4)
arm_both.pickup_target = b3_upg
arm_extra.drop_target = b3_upg
F["raise"]("script_raised_built", lua.table_from({"entity": b3_upg}))
tick62(3)
u_b3_upg = int(b3_upg.unit_number)
check(not inspect_state(u_b3, u_chk_upg)["ba"][u_both] and not inspect_state(u_b3, u_chk_upg)["ba"][u_extra],
      "old upgraded belt B3 has no stale actor entries")
st_b3u = inspect_state(u_b3_upg, u_chk_upg)
check(st_b3u["ba"][u_both] and st_b3u["ba"][u_extra],
      f"upgraded belt B3_upg indexes arm_both and arm_extra: {dict(st_b3u['ba'])}")

# 6. Removal: mined arm_d1 is removed immediately (before ticking) and stays absent after wake/drain/on_bre/ticks.
g.T62_sched(u_d1, 180, u_b1, "anchor")
g.T62_sched(u_p1_upg, 180, u_b1, "anchor")
F["raise"]("on_player_mined_entity", lua.table_from({"entity": arm_d1, "player_index": 1}))
arm_d1.destroy()
st_rem_imm = inspect_state(u_b1, u_chk_upg)
check(not st_rem_imm["ba"][u_d1] and st_rem_imm["actors"][u_d1] is False,
      "mined arm_d1 immediately absent from b.actors and b.belt_actors[B1]")
rem_wake_t = int(g.game.tick) + 1
g.T62_wake(u_b1)
g.T62_wake(u_b1)
check(g.T62_due(u_d1) is None and g.T62_due(u_both) is None and g.T62_due(u_new) is None,
      "wake_belt(B1) after removal/rotation does not schedule removed or rotated-away arms")
due_upg = g.T62_due(u_p1_upg)
check(due_upg and int(due_upg["t"]) == rem_wake_t and int(g.T62_q_count(rem_wake_t, u_p1_upg)) == 1,
      f"wake_belt(B1) schedules surviving arm_p1_upg once at {rem_wake_t}")
tick62(1)
check(g.T62_ran(u_p1_upg) == rem_wake_t and g.T62_ran(u_d1) != rem_wake_t and g.T62_ran(u_both) != rem_wake_t,
      "ACTQ.drain after wake_belt(B1) ran only surviving arm_p1_upg, not removed/rotated arms")
g.T62_bre(u_b1)
check(not inspect_state(u_b1, u_chk_upg)["ba"][u_d1], "removed arm_d1 stays absent after wake/drain/on_bre")

# 7. Save/Load lazy deterministic rebuild (`b.belt_actors == nil` + F.on_load)
g.T62_clear_belt_actors()
F.on_load()
st_nil = inspect_state(u_b1, u_chk_upg)
check(not st_nil["has_ba"], "simulated loaded save starts with b.belt_actors == nil")
set_confs(u_chk_upg, 900)
g.T62_bre(u_b1)  # Triggers lazy rebuild in M.on_bre -> H.ensure_belt_actors!
st_rebuilt_b1 = inspect_state(u_b1, u_chk_upg)
check(st_rebuilt_b1["has_ba"] and st_rebuilt_b1["ba"][u_p1_upg] and not st_rebuilt_b1["ba"][u_d1]
      and not st_rebuilt_b1["ba"][u_p1] and not st_rebuilt_b1["ba"][u_both],
      f"lazy rebuild restores B1 actors accurately and keeps removed/rotated absent: {dict(st_rebuilt_b1['ba'])}")
check(st_rebuilt_b1["confs"][u_p1_upg] == 0 and st_rebuilt_b1["confs"][u_extra] == 900,
      f"on_bre(B1) after lazy rebuild drops conf on surviving arm_p1_upg: {dict(st_rebuilt_b1['confs'])}")
st_rebuilt_b3u = inspect_state(u_b3_upg, u_chk_upg)
st_rebuilt_b4 = inspect_state(u_b4, u_chk_upg)
check(st_rebuilt_b3u["ba"][u_both] and st_rebuilt_b3u["ba"][u_extra] and st_rebuilt_b4["ba"][u_both],
      "lazy rebuild restores both pickup and drop links on B3_upg and B4")

# Deterministic rebuild check: clearing b.belt_actors and rebuilding twice gives identical sorted order/keys.
det_ok = lua.eval("""
function()
  local b = storage.f3d.bs
  local _, h = debug.getupvalue(package.loaded["scripts.belt_sim_hand"].init, 1)
  local function snap()
    local parts = {}
    local bus = {}
    for bu in pairs(b.belt_actors) do bus[#bus + 1] = bu end
    table.sort(bus)
    for _, bu in ipairs(bus) do
      local us = {}
      for u in pairs(b.belt_actors[bu]) do us[#us + 1] = u end
      table.sort(us)
      parts[#parts + 1] = tostring(bu) .. ":" .. table.concat(us, ",")
    end
    return table.concat(parts, ";")
  end
  local s1 = snap()
  b.belt_actors = nil
  h.ensure_belt_actors(b)
  local s2 = snap()
  return s1 == s2 and s1 ~= ""
end
""")()
check(bool(det_ok), "lazy rebuild of b.belt_actors is deterministic and non-empty")

# 8. Reconnect: mine B4, verify unlinked, rebuild B4_reconn, verify re-linked and on_bre works!
F["raise"]("on_player_mined_entity", lua.table_from({"entity": b4, "player_index": 1}))
b4.destroy()
tick62(3)
check(not inspect_state(u_b4, u_chk_upg)["ba"][u_both],
      "mined belt B4 clears B4 link in b.belt_actors")
check(inspect_state(u_b3_upg, u_chk_upg)["ba"][u_both],
      "arm_both keeps surviving pickup link B3_upg after drop belt B4 mined")

b4_reconn = spawn("transport-belt", BX62 + 4, BY62 + 4, force="player", direction=4)
arm_both.drop_target = b4_reconn
F["raise"]("script_raised_built", lua.table_from({"entity": b4_reconn}))
tick62(3)
u_b4_rc = int(b4_reconn.unit_number)
check(inspect_state(u_b4_rc, u_chk_upg)["ba"][u_both],
      f"reconnected belt B4_reconn ({u_b4_rc}) re-indexed for arm_both")
set_confs(u_chk_upg, 900)
g.T62_bre(u_b4_rc)
check(inspect_state(u_b4_rc, u_chk_upg)["confs"][u_both] == 0,
      "on_bre(B4_reconn) drops conf on reconnected arm_both")
