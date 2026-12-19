"""Bridge test slice 72_bridge_034_machines_events.py (bridge-034 T2 suite).

Covers the 0.3.3 bridge optimizations' machine-sleep, hand-geometry, drill-scheduler, circuit/research/geometry-event,
closed-chest, recipe-craft-event, and two-peer save/reload MP regressions:
  1. Shared input belt with multiple waiting machines (BQ.watch, drop_anchor re-arm,
     sorted ou polling, lr[5]==now not-unread fix, WAKE_SPACE vs WAKE_NONEMPTY filtering).
  2. Delayed drops, inserter-fed full belt & stack-inserter partial-stack guard
     (drop_spec mirroring, hs[10] exactly-once safety, can_insert_at probe guard,
     same-tick obs_cache reuse between inserters.lua & belt_sim_hand.lua).
  3. Mining drills (FORECAST_KEYS counters, age_sched_max, drop_spec initial placement,
     can_insert_at blocked probe, rate/phase reuse until disturbance, productivity
     KIND_BONUS output, power failure recovery).
  4. Power failure, research lifecycle, circuit toggles, blueprint paste & teleport
     (cb_kind classification, get_signals_changed gating + logistic fallback,
     on_blueprint_settings_pasted & script_raised_teleported geom invalidation,
     research lifecycle events & zero STATUS_INTERVAL polling when idle).
  5. Direct chest edits (closed inserter-only container vs logistic, circuit-connected,
     player-opened, loader-accessed container fallbacks).
  6. Craft events (f3d-craft-events, craft_events_034, craft_events_count_only, bonus/quality
     coalescing, off-view counting, unsupported API graceful fallback).
  7. Save/reload determinism & two-client MP fan-out across CLIENT_PORT & CLIENT2_PORT.
"""

import math

CLIENT2_PORT = CLIENT_PORT + 1

H72_V2 = {
    "t": "hello",
    "v": 1,
    "sid": "s72-v2",
    "w": 1,
    "z": 1,
    "bl": 1,
    "bs": 1,
    "ss": 1,
    "sp": 1,
    "ef": 1,
    "ho": 1,
    "hp": 1,
    "ie": 2,
}

# Deterministic sorted pairs/next + lockstep helpers so this slice works standalone
# under `--only 72_bridge_034_machines_events` without relying on slice 16 having run first.
DET_HELPERS_LUA = r"""
local raw_next = next
local function kcmp(a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb then return ta < tb end
  if ta == "number" or ta == "string" then return a < b end
  if ta == "boolean" then return (not a) and b end
  return tostring(a) < tostring(b)
end
local function sorted_keys(t)
  local ks = {}
  for k in raw_next, t do ks[#ks + 1] = k end
  table.sort(ks, kcmp)
  return ks
end
function next(t, k)
  if raw_next(t) == nil then return nil end
  local ks, i = sorted_keys(t), 0
  if k ~= nil then
    for j = 1, #ks do
      if rawequal(ks[j], k) then i = j; break end
    end
  end
  local nk = ks[i + 1]
  if nk == nil then return nil end
  return nk, rawget(t, nk)
end
function pairs(t)
  local mt = getmetatable(t)
  if mt and mt.__pairs then return mt.__pairs(t) end
  local ks, i = sorted_keys(t), 0
  return function()
    while true do
      i = i + 1
      local k = ks[i]
      if k == nil then return nil end
      local v = rawget(t, k)
      if v ~= nil then return k, v end
    end
  end, t, nil
end

if not F_load_peer then
  function F_load_peer(control_path)
    local saved = {}
    for k, v in pairs(package.loaded) do
      if type(k) == "string" and k:sub(1, 8) == "scripts." then saved[k] = v end
    end
    for k in pairs(saved) do package.loaded[k] = nil end
    local function req(name)
      local v = package.loaded[name]
      if v ~= nil then return v end
      for _, searcher in ipairs(package.searchers) do
        local loader, extra = searcher(name)
        if type(loader) == "function" then
          local r = loader(name, extra)
          if package.loaded[name] == nil then package.loaded[name] = r == nil and true or r end
          return package.loaded[name]
        end
      end
      error("F_load_peer: no module " .. tostring(name))
    end
    local old_require = require
    local old_handlers, old_on_init, old_on_load, old_on_config = F.handlers, F.on_init, F.on_load, F.on_config
    local old_commands, old_command, old_zenith = F.commands, F.command, F.remote.zenith
    F.handlers, F.commands, F.remote.zenith = {}, {}, nil
    require = req
    assert(loadfile(control_path))()
    require = old_require
    local peer = { handlers = F.handlers, on_load = F.on_load, loaded = {} }
    for k, v in pairs(package.loaded) do
      if type(k) == "string" and k:sub(1, 8) == "scripts." then peer.loaded[k] = v end
    end
    peer.loaded["scripts.barrier"].rethrow = true
    for k in pairs(peer.loaded) do package.loaded[k] = saved[k] end
    F.handlers, F.on_init, F.on_load, F.on_config = old_handlers, old_on_init, old_on_load, old_on_config
    F.commands, F.command, F.remote.zenith = old_commands, old_command, old_zenith
    return peer
  end
  local function is_object(v) return type(v) == "table" and getmetatable(v) ~= nil end
  function F_deep_copy(v, memo)
    memo = memo or {}
    if type(v) ~= "table" or is_object(v) then return v end
    if memo[v] then return memo[v] end
    local out = {}
    memo[v] = out
    for k, x in pairs(v) do out[F_deep_copy(k, memo)] = F_deep_copy(x, memo) end
    return out
  end
  local function key_str(k)
    if is_object(k) then return "<obj " .. tostring(k) .. ">"
    elseif type(k) == "number" then return string.format("%.17g", k) end
    return type(k) .. ":" .. tostring(k)
  end
  local function val_str(v)
    if is_object(v) then return "<obj " .. tostring(v) .. ">"
    elseif type(v) == "number" then return string.format("%.17g", v) end
    return type(v) .. ":" .. tostring(v)
  end
  function F_flatten(root)
    local lines, stack = {}, {}
    local function walk(t, path)
      if stack[t] then lines[#lines + 1] = path .. " = <cycle>"; return end
      stack[t] = true
      local any = false
      for k, v in pairs(t) do
        any = true
        local p = path .. "/" .. key_str(k)
        if type(v) == "table" and not is_object(v) then walk(v, p) else lines[#lines + 1] = p .. " = " .. val_str(v) end
      end
      if not any then lines[#lines + 1] = path .. " = {}" end
      stack[t] = nil
    end
    walk(root, "")
    table.sort(lines)
    return table.concat(lines, "\n")
  end
  local function raise_on(handlers, id, data)
    local f = handlers[id]
    if f then data.name = id; data.tick = game.tick; f(data) end
  end
  function F_two_tick(peer_a, peer_b)
    game.tick = game.tick + 1
    local queue = F.destroyed_queue
    F.destroyed_queue = {}
    for _, p in ipairs({ peer_a, peer_b }) do
      storage = p.storage
      for _, n in ipairs(queue) do
        raise_on(p.handlers, defines.events.on_object_destroyed, { registration_number = n, useful_id = 0, type = 1 })
      end
      raise_on(p.handlers, defines.events.on_tick, {})
      p.storage = storage
    end
    storage = peer_a.storage
  end
  function F_two_packet(peer_a, peer_b, payload, port)
    for _, p in ipairs({ peer_a, peer_b }) do
      storage = p.storage
      raise_on(p.handlers, defines.events.on_udp_packet_received, { payload = payload, source_port = port, player_index = 0 })
      p.storage = storage
    end
    storage = peer_a.storage
  end
end

function F_two_raise72(peer_a, peer_b, ev_id, ev_tbl)
  ev_tbl.name = ev_id
  ev_tbl.tick = game.tick
  for _, p in ipairs({ peer_a, peer_b }) do
    storage = p.storage
    p.handlers[ev_id](ev_tbl)
    p.storage = storage
  end
  storage = peer_a.storage
end
"""


def bs_opt(param):
    """Toggle a /f3d-bs option on the active world."""
    return F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def perf_opt(param):
    """Toggle a /f3d-perf option on the active world."""
    return F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


def build_all(*entities):
    """Raise script_raised_built for every entity in order."""
    for ent in entities:
        F["raise"]("script_raised_built", lua.table_from({"entity": ent}))


def wire_inserter(name, x, y, pickup, drop, p_pos, d_pos, direction=4, status=None):
    """Spawn an inserter and populate its pickup/drop targets and positions."""
    ins = spawn(name, x, y, force="player", direction=direction)
    ins.pickup_target = pickup
    ins.drop_target = drop
    ins.pickup_position = lua.table_from({"x": p_pos[0], "y": p_pos[1]})
    ins.drop_position = lua.table_from({"x": d_pos[0], "y": d_pos[1]})
    if status is not None:
        ins.status = status
    return ins


def wire_drill(x, y, belt_x, belt_y, speed_bonus=0.0, prod_bonus=0.0, mirror=False):
    """Spawn an ore patch, drop belt, and electric mining drill wired together."""
    ore = spawn("iron-ore", x, y, amount=5000)
    dbelt = spawn("transport-belt", belt_x, belt_y, force="player", direction=0)
    drill = spawn("electric-mining-drill", x, y, force="player", direction=0)
    drill.mining_target = ore
    drill.drop_target = dbelt
    drill.drop_position = lua.table_from({"x": belt_x, "y": belt_y})
    drill.mirroring = mirror
    drill.speed_bonus = speed_bonus
    drill.productivity_bonus = prod_bonus
    drill.status = g.defines.entity_status.working
    return ore, dbelt, drill


def reset_world_scene(cx, cy, radius=64, ports=(CLIENT_PORT,), use_bfar=True):
    """Start a fresh Factorio world, connect client port(s), focus and subscribe around (cx, cy)."""
    fresh_world()
    if len(ports) > 1:
        F.multiplayer = True
        g.storage.f3d_extra = lua.table()
    cx_chunk, cy_chunk = math.floor(cx / 32), math.floor(cy / 32)
    chunks = [[cx_chunk + dx, cy_chunk + dy] for dx in (-1, 0, 1) for dy in (-1, 0, 1)]
    for idx, port in enumerate(ports):
        send({**H72_V2, "sid": f"{H72_V2['sid']}-{port}", "w": 1 if idx == 0 else 0}, port=port)
    tick(2)
    for port in ports:
        send({"t": "budget", "u": 4000}, port=port)
        send({"t": "focus", "x": fixed(cx), "y": fixed(cy), "r": radius}, port=port)
        send({"t": "sub", "c": chunks}, port=port)
        if use_bfar:
            send({"t": "bfar", "r": 0, "n": 64, "m": 0}, port=port)
    tick(3)
    take_by_port()
    return {
        "bs": g.package.loaded["scripts.belt_sim"],
        "anchor": g.package.loaded["scripts.belt_sim_anchor"],
        "hand": g.package.loaded["scripts.belt_sim_hand"],
        "sched": g.package.loaded["scripts.belt_sim_sched"],
        "ins": g.package.loaded["scripts.inserters"],
        "mv": g.package.loaded["scripts.movers"],
        "cd": g.package.loaded["scripts.change_detect"],
        "obs": g.package.loaded["scripts.obs_cache"],
        "rev": g.package.loaded["scripts.recipe_events"],
    }


def step_ticks(n, cx=None, cy=None, ports=(CLIENT_PORT,)):
    """Advance n game ticks while keeping client connections alive and draining packets."""
    out = {}
    for _ in range(n):
        if int(g.game.tick) % 100 == 0:
            for idx, port in enumerate(ports):
                send({**H72_V2, "sid": f"{H72_V2['sid']}-{port}", "w": 1 if idx == 0 else 0}, port=port)
                if cx is not None and cy is not None:
                    send({"t": "focus", "x": fixed(cx), "y": fixed(cy), "r": 64}, port=port)
        tick(1)
        for port, msgs in take_by_port().items():
            out.setdefault(port, []).extend(msgs)
    return out


def cnt_bs(mods, name):
    """Read an integer counter from belt_sim.counts."""
    v = mods["bs"].counts[name]
    return int(v) if v is not None else 0


def sched_ctx(bs):
    """Resolve the active scheduler context (per-client bs or world-mode f3d_sched)."""
    if bs.src is not None:
        return bs
    return g.storage.f3d_sched and g.storage.f3d_sched[int(bs.si or 1)]


def sched_src(bs):
    """Resolve the active scheduler src table (world-mode f3d_sched or per-client bs.src)."""
    ctx = sched_ctx(bs)
    return ctx.src if ctx is not None else None


def decode_hsw(msgs):
    """Decode delta-encoded (`z == 1`) or raw 11-int `hsw` records into flat rows."""
    rows = []
    for m in of_type(msgs, "hsw"):
        l = m["l"]
        delta = int(m.get("z") or 0) == 1
        prev = None
        for idx in range(0, len(l), 11):
            row = [int(v) for v in l[idx : idx + 11]]
            if delta and prev is not None:
                row = [row[j] + prev[j] for j in range(11)]
            prev = row
            rows.append(row)
    return rows


def set_signals_ready(entity, tick_val=0):
    """Attach both red/green mock networks so get_signals_changed returns booleans."""
    wcid = g.defines.wire_connector_id
    lua.eval("""function(e, cr, cg, tval)
      F.networks[e] = { [cr] = 1, [cg] = 1 }
      F.signals_changed[e] = { [cr] = tval, [cg] = tval }
    end""")(entity, wcid.circuit_red, wcid.circuit_green, tick_val)


def bump_signal(entity, tick_val):
    """Mark red circuit signals as having changed at tick_val."""
    wcid = g.defines.wire_connector_id
    lua.eval("""function(e, cr, tval)
      F.signals_changed[e] = F.signals_changed[e] or {}
      F.signals_changed[e][cr] = tval
    end""")(entity, wcid.circuit_red, tick_val)


# Top-level fresh_world() so test_bridge.py _starts_fresh() detects standalone slice isolation.
fresh_world()


# =============================================================================================
# 1. Shared input belt with multiple waiting machines (BQ.watch + WAKE_SPACE vs WAKE_NONEMPTY)
# =============================================================================================
def test_case_1a_bq_shared_earliest_and_rearm():
    """Verify anchor_bdue keeps earliest due across waiters and drop_anchor re-arms remaining."""
    cx, cy = 1000.5, 1000.5
    reset_world_scene(cx, cy)
    bs_opt("opt_034_master on")
    bs_opt("anchor_034 on")
    bs_opt("ins_driven on")
    bs_opt("mach_anchor on")

    b_in = spawn("transport-belt", cx, cy, force="player", direction=0)
    bu = int(b_in.unit_number)

    # Spawn slow machine first (smaller `ou_slow`) and fast machine second (`ou_fast`).
    m_slow = spawn("assembling-machine-1", cx - 2.0, cy, force="player")
    m_slow.set_recipe("oil-processing")
    m_slow.status = g.defines.entity_status.waiting_for_source_items
    ins_slow = wire_inserter("fast-inserter", cx - 1.0, cy, b_in, m_slow, (cx, cy), (cx - 2.0, cy),
                             direction=4, status=g.defines.entity_status.waiting_for_space_in_destination)

    m_fast = spawn("assembling-machine-1", cx + 2.0, cy, force="player")
    m_fast.set_recipe("iron-gear-wheel")
    m_fast.speed_bonus = 1.0
    m_fast.status = g.defines.entity_status.working
    F.inventories[m_fast]["input"].insert(lua.table_from({"name": "iron-plate", "count": 4}))
    ins_fast = wire_inserter("fast-inserter", cx + 1.0, cy, b_in, m_fast, (cx, cy), (cx + 2.0, cy),
                             direction=12, status=g.defines.entity_status.waiting_for_space_in_destination)

    build_all(b_in, m_slow, ins_slow, m_fast, ins_fast)
    step_ticks(8, cx, cy)
    bs_st = g.storage.f3d.bs
    check(bs_st.belts[bu] is not None and bool(bs_st.belts[bu][16]) is True,
          "Case 1a: shared belt has rec[16]==true under ins_driven")

    ou_slow, ou_fast = int(m_slow.unit_number), int(m_fast.unit_number)
    check(ou_slow < ou_fast, "Case 1a: ou_slow < ou_fast for sorted order validation")
    due_slow = int(bs_st.anchors[ou_slow].bq_due[bu])
    due_fast = int(bs_st.anchors[ou_fast].bq_due[bu])
    bdue = bs_st.anchor_bdue[bu]
    check(due_fast < due_slow and bdue is not None and int(bdue.t) == due_fast and int(bdue.ou) == ou_fast,
          f"Case 1a: anchor_bdue keeps earliest due ({due_fast} < {due_slow}, got t={bdue and bdue.t}, ou={bdue and bdue.ou})")

    F["raise"]("script_raised_destroy", lua.table_from({"entity": m_fast}))
    m_fast.destroy()
    bdue_after = bs_st.anchor_bdue[bu]
    check(bs_st.anchors[ou_fast] is None and bdue_after is not None
          and int(bdue_after.ou) == ou_slow and int(bdue_after.t) == due_slow,
          "Case 1a: drop_anchor on earliest waiter re-arms remaining anchor in anchor_bdue")


def test_case_1b_bq_poll_not_unread_and_sorted():
    """Verify lr[5]==now (not unread) polls via bq_snap and evaluates waiters in sorted ou order."""
    cx, cy = 1000.5, 1000.5
    for toggle_on, label in ((False, "legacy_anchor_034_off"), (True, "shared_anchor_034_on")):
        reset_world_scene(cx, cy)
        bs_opt("opt_034_master on")
        bs_opt("ins_driven on")
        bs_opt("hand_puts on")
        bs_opt("ins_ho off")
        bs_opt("mach_anchor on")
        bs_opt(f"anchor_034 {'on' if toggle_on else 'off'}")

        sb = spawn("transport-belt", cx, cy, force="player", direction=0)
        sbu = int(sb.unit_number)
        ms1 = spawn("assembling-machine-1", cx - 2.0, cy, force="player")
        ms1.status = g.defines.entity_status.waiting_for_source_items
        is1 = wire_inserter("fast-inserter", cx - 1.0, cy, sb, ms1, (cx, cy), (cx - 2.0, cy),
                            direction=4, status=g.defines.entity_status.waiting_for_space_in_destination)
        ms2 = spawn("assembling-machine-1", cx + 2.0, cy, force="player")
        ms2.set_recipe("iron-gear-wheel")
        ms2.speed_bonus = 1.0
        ms2.status = g.defines.entity_status.working
        is2 = wire_inserter("fast-inserter", cx + 1.0, cy, sb, ms2, (cx, cy), (cx + 2.0, cy),
                            direction=12, status=g.defines.entity_status.waiting_for_space_in_destination)
        build_all(sb, ms1, is1, ms2, is2)
        step_ticks(6, cx, cy)

        bs2 = g.storage.f3d.bs
        poll_tick = int(bs2.anchor_bdue[sbu].t)
        while int(g.game.tick) + 1 < poll_tick:
            step_ticks(1, cx, cy)

        # Defer anchor direct due past poll_tick so BQ.drain is sole evaluator on poll_tick.
        lua.eval("""function(b, u1, u2, pt)
          if b.anchors[u1] and b.anchors[u1].due == pt then b.anchors[u1].due = pt + 40 end
          if b.anchors[u2] and b.anchors[u2].due == pt then b.anchors[u2].due = pt + 40 end
        end""")(bs2, int(ms1.unit_number), int(ms2.unit_number), poll_tick)

        F.put_on_belt(sb, 1, "iron-plate", 0.5, 910001)
        lua.eval("""function(b, sbu, due_t)
          local lr = b.lanes[sbu * 8 + 1]
          if lr then
            lr[1], lr[2], lr[3], lr[4], lr[5], lr[10], lr[11] = 1, 128, 128, 1, due_t, 910001, 910001
          end
        end""")(bs2, sbu, poll_tick)
        F.set_hand(is1, cx, cy, "iron-plate", 1)
        F.set_hand(is2, cx, cy, "iron-plate", 1)

        msgs_poll = step_ticks(7, cx, cy).get(CLIENT_PORT, [])
        a1_chk = int(bs2.actors[int(is1.unit_number)][8] or 0)
        a2_chk = int(bs2.actors[int(is2.unit_number)][8] or 0)
        if not toggle_on:
            check(a1_chk != poll_tick and a2_chk != poll_tick,
                  f"Case 1b ({label}): legacy not-unread skips poll when lr[5]==now (a1={a1_chk}, a2={a2_chk}, t={poll_tick})")
        else:
            check(a1_chk >= poll_tick and a2_chk >= poll_tick,
                  f"Case 1b ({label}): anchor_034 evaluates BOTH waiters when lr[5]==now vs bq_snap")
            take_units = [
                r[1]
                for r in decode_hsw(msgs_poll)
                if r[0] == 2 and r[2] == poll_tick
            ]
            check(take_units == [int(is1.unit_number), int(is2.unit_number)],
                  f"Case 1b ({label}): BQ.poll_belt evaluates waiters in ascending ou order (got {take_units})")


def test_case_1c_wake_flags():
    """Verify WAKE_SPACE vs WAKE_NONEMPTY filtering under anchor_034."""
    cx, cy = 1000.5, 1000.5
    read_mod = g.package.loaded["scripts.belt_sim_read"]
    mods_w = reset_world_scene(cx, cy)
    bs_opt("opt_034_master on")
    bs_opt("anchor_034 on")
    bs_opt("mach_anchor on")

    b_in_w = spawn("transport-belt", cx, cy, force="player", direction=0)
    b_out_w = spawn("transport-belt", cx + 4.0, cy, force="player", direction=0)
    m_w = spawn("assembling-machine-1", cx + 2.0, cy, force="player")
    m_w.set_recipe("iron-gear-wheel")
    m_w.status = g.defines.entity_status.waiting_for_source_items
    ins_w_in = wire_inserter("fast-inserter", cx + 1.0, cy, b_in_w, m_w, (cx, cy), (cx + 2.0, cy),
                             direction=4, status=g.defines.entity_status.working)
    ins_w_out = wire_inserter("fast-inserter", cx + 3.0, cy, m_w, b_out_w, (cx + 2.0, cy), (cx + 4.0, cy),
                              direction=4, status=g.defines.entity_status.waiting_for_space_in_destination)
    build_all(b_in_w, b_out_w, m_w, ins_w_in, ins_w_out)
    step_ticks(4, cx, cy)

    bw = g.storage.f3d.bs
    anc_w = bw.anchors[int(m_w.unit_number)]
    bu_in_w, bu_out_w = int(b_in_w.unit_number), int(b_out_w.unit_number)

    lua.eval("""function(anc, a_in, a_out)
      anc.st, anc.out_blocked, anc.due, anc.wake_in, anc.wake_out = "starved", nil, game.tick + 120, nil, nil
      a_in[21], a_out[5] = 1, 0
    end""")(anc_w, bw.actors[int(ins_w_in.unit_number)], bw.actors[int(ins_w_out.unit_number)])
    filt0, wake0 = cnt_bs(mods_w, "wake_flow_filtered"), cnt_bs(mods_w, "anchor_wakes")
    mods_w["anchor"].wake_belt(bw, bu_in_w, 1, read_mod.WAKE_SPACE, "space_only")
    check(cnt_bs(mods_w, "wake_flow_filtered") == filt0 + 1 and cnt_bs(mods_w, "anchor_wakes") == wake0,
          "Case 1c: WAKE_SPACE on starved input belt filters without waking")

    mods_w["anchor"].wake_belt(bw, bu_in_w, 1, read_mod.WAKE_NONEMPTY, "item_arrived")
    check(cnt_bs(mods_w, "anchor_wakes") == wake0 + 1 and bool(anc_w.wake_in) is True,
          "Case 1c: WAKE_NONEMPTY on starved input belt wakes anchor")

    lua.eval("""function(anc)
      anc.st, anc.out_blocked, anc.due, anc.wake_in, anc.wake_out = "full_output", true, game.tick + 120, nil, nil
    end""")(anc_w)
    filt1, wake1 = cnt_bs(mods_w, "wake_flow_filtered"), cnt_bs(mods_w, "anchor_wakes")
    mods_w["anchor"].wake_belt(bw, bu_in_w, 1, read_mod.WAKE_NONEMPTY, "in_ignored")
    check(cnt_bs(mods_w, "anchor_wakes") == wake1 and anc_w.wake_in is None,
          "Case 1c: full_output ignores input WAKE_NONEMPTY")
    mods_w["anchor"].wake_belt(bw, bu_out_w, 1, read_mod.WAKE_NONEMPTY, "out_nonempty")
    check(bool(anc_w.out_blocked) is True and cnt_bs(mods_w, "wake_flow_filtered") > filt1,
          "Case 1c: full_output filters output WAKE_NONEMPTY and keeps out_blocked")
    mods_w["anchor"].wake_belt(bw, bu_out_w, 1, read_mod.WAKE_SPACE, "out_space")
    check(anc_w.out_blocked is None and bool(anc_w.wake_out) is True and cnt_bs(mods_w, "anchor_wakes") == wake1 + 1,
          "Case 1c: full_output wakes on output WAKE_SPACE and clears out_blocked")


# =============================================================================================
# 2. Delayed drops, inserter-fed full belt, stack-inserter partial-stack & obs_cache reuse
# =============================================================================================
def test_case_2a_drop_spec_mirroring():
    """Verify get_item_insert_specification mirroring=false/true & swing_spot hsw pre-seed."""
    cx, cy = 1500.5, 1500.5
    mods = reset_world_scene(cx, cy)
    bs_opt("opt_034_master on")
    bs_opt("hand_geom_034 on")
    bs_opt("hand_puts on")
    bs_opt("ins_driven on")
    bs_opt("ins_ho off")

    c1, b1 = spawn("wooden-chest", cx - 1.0, cy, force="player"), spawn("transport-belt", cx + 1.0, cy, force="player", direction=0)
    F.inventories[c1]["chest"].insert(lua.table_from({"name": "iron-plate", "count": 20}))
    ins1 = wire_inserter("fast-inserter", cx, cy, c1, b1, (cx - 1.0, cy), (cx + 1.0, cy), 4, g.defines.entity_status.working)
    ins1.mirroring = False

    c2, b2 = spawn("wooden-chest", cx - 1.0, cy + 4.0, force="player"), spawn("transport-belt", cx + 1.0, cy + 4.0, force="player", direction=0)
    F.inventories[c2]["chest"].insert(lua.table_from({"name": "iron-plate", "count": 20}))
    ins2 = wire_inserter("fast-inserter", cx, cy + 4.0, c2, b2, (cx - 1.0, cy + 4.0), (cx + 1.0, cy + 4.0), 4, g.defines.entity_status.working)
    ins2.mirroring = True

    c3, b3 = spawn("wooden-chest", cx - 1.0, cy + 8.0, force="player"), spawn("transport-belt", cx + 1.0, cy + 8.0, force="player", direction=0)
    F.inventories[c3]["chest"].insert(lua.table_from({"name": "iron-plate", "count": 20}))
    ins3 = wire_inserter("stack-inserter", cx, cy + 8.0, c3, b3, (cx - 1.0, cy + 8.0), (cx + 1.0, cy + 8.0), 4, g.defines.entity_status.working)
    ins3.inserter_stack_size_override = 4
    build_all(c1, b1, ins1, c2, b2, ins2, c3, b3, ins3)
    step_ticks(3, cx, cy)

    bs = g.storage.f3d.bs
    li1, lp1 = mods["hand"].drop_spec(bs, b1, int(b1.unit_number), cx + 1.0, cy, False)
    li2, lp2 = mods["hand"].drop_spec(bs, b2, int(b2.unit_number), cx + 1.0, cy + 4.0, True)
    check(int(li1) == 2 and abs(float(lp1) - 0.5) < 1e-6 and int(li2) == 1 and abs(float(lp2) - 0.5) < 1e-6,
          f"Case 2a: drop_spec mirroring false/true -> lane 2/1 @ 0.5 (got {li1}/{lp1}, {li2}/{lp2})")

    F.set_hand(ins1, cx - 0.9, cy, "iron-plate", 1)
    F.set_hand(ins2, cx - 0.9, cy + 4.0, "iron-plate", 1)
    F.set_hand(ins3, cx - 0.9, cy + 8.0, "iron-plate", 4)
    msgs_sw = step_ticks(8, cx, cy)
    hsw = decode_hsw(msgs_sw.get(CLIENT_PORT, []))
    r1 = [r for r in hsw if r[0] == 1 and r[1] == int(ins1.unit_number)]
    r2 = [r for r in hsw if r[0] == 1 and r[1] == int(ins2.unit_number)]
    r3 = [r for r in hsw if r[0] == 1 and r[1] == int(ins3.unit_number)]
    check(len(r1) >= 1 and r1[0][8] == 2 and r1[0][9] == 128, f"Case 2a: mirroring=false hsw sp=(2,128) (got {r1})")
    check(len(r2) >= 1 and r2[0][8] == 1 and r2[0][9] == 128, f"Case 2a: mirroring=true hsw sp=(1,128) (got {r2})")
    check(len(r3) >= 1 and r3[0][8] == 0 and r3[0][9] == -1, f"Case 2a: stack-inserter skips swing_spot (got {r3})")


def test_case_2b_delayed_drop_and_stack_guard():
    """Verify hs[10] exactly-once safety across partial drops & stack-inserter can_insert_at guard."""
    cx, cy = 1500.5, 1500.5
    mods = reset_world_scene(cx, cy)
    bs_opt("opt_034_master on")
    bs_opt("hand_geom_034 on")
    bs_opt("hand_puts on")
    bs_opt("ins_driven on")
    bs_opt("ins_ho off")

    b_s, c_s = spawn("transport-belt", cx + 1.0, cy, force="player", direction=0), spawn("wooden-chest", cx - 1.0, cy, force="player")
    b_f, c_f = spawn("transport-belt", cx + 1.0, cy + 5.0, force="player", direction=0), spawn("wooden-chest", cx - 1.0, cy + 5.0, force="player")
    ins_stk = wire_inserter("stack-inserter", cx, cy, c_s, b_s, (cx - 1.0, cy), (cx + 1.0, cy), 4, g.defines.entity_status.working)
    ins_stk.inserter_stack_size_override = 4
    ins_stk.belt_stack_size_override = 4
    ins_fst = wire_inserter("fast-inserter", cx, cy + 5.0, c_f, b_f, (cx - 1.0, cy + 5.0), (cx + 1.0, cy + 5.0), 4, g.defines.entity_status.working)
    build_all(b_s, c_s, b_f, c_f, ins_stk, ins_fst)
    step_ticks(3, cx, cy)

    bs = g.storage.f3d.bs
    a_stk, a_fst = bs.actors[int(ins_stk.unit_number)], bs.actors[int(ins_fst.unit_number)]
    F.set_hand(ins_stk, cx - 0.9, cy, "iron-plate", 4)
    F.set_hand(ins_fst, cx - 0.9, cy + 5.0, "iron-plate", 1)
    mods["hand"].acted(bs, a_stk, True, False, 1)
    mods["hand"].acted(bs, a_fst, True, False, 1)

    F.set_hand(ins_stk, cx + 1.0, cy, "iron-plate", 4)
    F.set_hand(ins_fst, cx + 1.0, cy + 5.0, "iron-plate", 1)
    now_p = max(int(a_stk.hs[1]), int(a_fst.hs[1])) + 1
    g.game.tick = now_p

    # Fast inserter probes can_insert_at==true and reforecasts; stack inserter MUST NOT trust it.
    pr0, rf0, bk0 = cnt_bs(mods, "hand_can_insert_probes"), cnt_bs(mods, "hand_reforecast"), cnt_bs(mods, "hand_blocked")
    mods["hand"].idle(bs, a_fst, 1, now_p)
    check(cnt_bs(mods, "hand_can_insert_probes") == pr0 + 1 and cnt_bs(mods, "hand_reforecast") == rf0 + 1
          and cnt_bs(mods, "hand_blocked") == bk0 and not bool(a_fst.hs[5]),
          "Case 2b: fast-inserter probes can_insert_at==true and reforecasts")

    pr1, bk1 = cnt_bs(mods, "hand_can_insert_probes"), cnt_bs(mods, "hand_blocked")
    mods["hand"].idle(bs, a_stk, 4, now_p)
    check(cnt_bs(mods, "hand_can_insert_probes") == pr1 and cnt_bs(mods, "hand_blocked") == bk1 + 1 and bool(a_stk.hs[5]) is True,
          "Case 2b: stack-inserter skips non-stacking can_insert_at probe and marks BLOCKED")

    F.put_on_belt(b_f, 2, "iron-plate", 0.5, 920001)
    g.game.tick = now_p + 1
    mods["hand"].idle(bs, a_fst, 1, now_p + 1)
    check(bool(a_fst.hs[5]) is True and cnt_bs(mods, "hand_blocked") == bk1 + 2,
          "Case 2b: fast-inserter marks BLOCKED after reforecast / full spot")

    # Blocked release partial deposit (4->2) sets hs[10]=true, then second deposit (2->0) stays non-on_time.
    g.game.tick = now_p + 3
    on_t0, more0, late0 = cnt_bs(mods, "hand_on_time"), cnt_bs(mods, "hand_more"), cnt_bs(mods, "hand_late")
    F.set_hand(ins_stk, cx + 1.0, cy, "iron-plate", 2)
    mods["hand"].acted(bs, a_stk, False, True, 1)
    check(a_stk.hs is not None and bool(a_stk.hs[10]) is True and bool(a_stk.hs[7]) is True
          and cnt_bs(mods, "hand_late") == late0 + 1 and mods["hand"].predict_land(bs, a_stk, now_p + 3) is None,
          "Case 2b: first blocked partial deposit sets hs[10]=true and predict_land=nil")

    bk2 = cnt_bs(mods, "hand_blocked")
    g.game.tick = now_p + 4
    mods["hand"].idle(bs, a_stk, 2, now_p + 4)
    g.game.tick = now_p + 5
    F.set_hand(ins_stk, cx + 1.0, cy, None)
    mods["hand"].acted(bs, a_stk, False, True, 1)
    check(cnt_bs(mods, "hand_blocked") == bk2 and a_stk.hs is None
          and cnt_bs(mods, "hand_on_time") == on_t0 and cnt_bs(mods, "hand_more") == more0,
          "Case 2b: second deposit clears hs with zero duplicate BLOCKED and no hand_more flip (hs[10])")

    # Unblocked late partial deposit (hs[5]=false) also sets hs[10] so second deposit cannot flip to on_time.
    F.set_hand(ins_stk, cx - 0.9, cy, "iron-plate", 4)
    mods["hand"].acted(bs, a_stk, True, False, 1)
    g.game.tick = int(a_stk.hs[1]) + 4
    F.set_hand(ins_stk, cx + 1.0, cy, "iron-plate", 2)
    miss0 = cnt_bs(mods, "hand_missed")
    mods["hand"].acted(bs, a_stk, False, True, 1)
    check(bool(a_stk.hs[10]) is True and cnt_bs(mods, "hand_missed") == miss0 + 1,
          "Case 2b: unblocked missed partial drop sets hs[10]=true")
    g.game.tick = int(g.game.tick) + 1
    F.set_hand(ins_stk, cx + 1.0, cy, None)
    mods["hand"].acted(bs, a_stk, False, True, 1)
    check(a_stk.hs is None and cnt_bs(mods, "hand_more") == more0,
          "Case 2b: second deposit after unblocked hs[10] does not emit hand_more")


def test_case_2c_obs_cache_line_reuse():
    """Verify same-tick obs_cache reuse between belt_sim_hand.lua & inserters.lua."""
    cx, cy = 1500.5, 1500.5
    mods = reset_world_scene(cx, cy)
    bs_opt("opt_034_master on")
    bs_opt("hand_geom_034 on")
    bs_opt("hand_puts on")
    bs_opt("ins_ho off")
    bs_opt("hand_verify 1")
    perf_opt("opt_034_master on")
    perf_opt("obs_cache_034 on")
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})

    chest_c = spawn("wooden-chest", cx - 1.0, cy, force="player")
    F.inventories[chest_c]["chest"].insert(lua.table_from({"name": "iron-plate", "count": 20}))
    belt_c = spawn("transport-belt", cx + 1.0, cy, force="player", direction=0)
    ins_c = wire_inserter("fast-inserter", cx, cy, chest_c, belt_c, (cx - 1.0, cy), (cx + 1.0, cy), 4, g.defines.entity_status.working)
    build_all(chest_c, belt_c, ins_c)
    step_ticks(4, cx, cy)

    F.set_hand(ins_c, cx - 0.9, cy, "iron-plate", 1)
    ac_c = None
    for _ in range(6):
        step_ticks(1, cx, cy)
        ac_c = g.storage.f3d.bs.actors[int(ins_c.unit_number)]
        if ac_c is not None and ac_c.hs is not None:
            break
    check(ac_c is not None and ac_c.hs is not None, "Case 2c: live swing tracked before landing tick")
    land_c = int(ac_c.hs[1])
    while int(g.game.tick) + 2 < land_c:
        step_ticks(1, cx, cy)
    F.set_hand(ins_c, cx + 0.85, cy, "iron-plate", 1)
    while int(g.game.tick) < land_c:
        step_ticks(1, cx, cy)

    lua.eval("function(ac) ac.hv = nil; ac[7] = nil end")(ac_c)
    F.put_on_belt(belt_c, 2, "iron-plate", 0.5, 920502)
    F.set_hand(ins_c, cx + 1.0, cy, None)
    hits0, gskip0 = int(mods["obs"].counts.line_hits or 0), int(mods["ins"].counts.place_geom_skips or 0)
    step_ticks(1, cx, cy)
    hits1, gskip1 = int(mods["obs"].counts.line_hits or 0), int(mods["ins"].counts.place_geom_skips or 0)
    check(hits1 > hits0 and gskip1 > gskip0,
          f"Case 2c: same-tick belt_sim_hand & inserters share obs_cache (hits {hits0}->{hits1}, place_geom_skips {gskip0}->{gskip1})")


# =============================================================================================
# 3. Mining drills (`drill_sched_034`)
# =============================================================================================
def test_case_3a_drill_setup_bonus_reuse():
    """Verify drill drop_spec initial placement, KIND_BONUS productivity bar, and rate reuse."""
    cx, cy = 2000.5, 2000.5
    mods = reset_world_scene(cx, cy)
    bs_opt("opt_034_master on")
    bs_opt("drill_sched_034 on")
    bs_opt("hand_geom_034 on")

    ore1, b1, d1 = wire_drill(cx, cy, cx, cy - 2.0, speed_bonus=4.0, prod_bonus=0.5, mirror=False)
    ore2, b2, d2 = wire_drill(cx + 6.0, cy, cx + 6.0, cy - 2.0, speed_bonus=4.0, prod_bonus=0.0, mirror=True)
    build_all(ore1, b1, d1, ore2, b2, d2)
    step_ticks(3, cx, cy)

    bs, sched = g.storage.f3d.bs, mods["sched"]
    src = sched_src(bs)
    du1, du2 = int(d1.unit_number), int(d2.unit_number)
    e1, eb1 = src[du1 * 8 + int(sched.KIND_DRILL)], src[du1 * 8 + int(sched.KIND_BONUS)]
    e2, eb2 = src[du2 * 8 + int(sched.KIND_DRILL)], src[du2 * 8 + int(sched.KIND_BONUS)]
    check(bool(e1.lp_spec) and int(e1.ln) == int(b1.unit_number) * 8 + 2 and int(e1.lp) == 128,
          f"Case 3a: drill1 mirroring=false resolves lane 2 @ 128 (got ln={e1.ln}, lp={e1.lp})")
    check(bool(e2.lp_spec) and int(e2.ln) == int(b2.unit_number) * 8 + 1 and int(e2.lp) == 128,
          f"Case 3a: drill2 mirroring=true resolves lane 1 @ 128 (got ln={e2.ln}, lp={e2.lp})")
    check(int(eb1.s) == int(sched.RUNNING) and int(eb1.rq or 0) > 0,
          f"Case 3a: productivity_bonus=0.5 arms KIND_BONUS RUNNING (s={eb1.s}, rq={eb1.rq})")
    check(int(eb2.s) == int(sched.OFF) and eb2.rq is None,
          f"Case 3a: productivity_bonus=0 keeps KIND_BONUS OFF (s={eb2.s})")

    arms0, rq0 = cnt_bs(mods, "sched_arms"), int(e1.rq)
    sched.arm(bs, du1, bs.actors[du1])
    check(cnt_bs(mods, "sched_arms") == arms0 and int(e1.rq) == rq0,
          "Case 3a: re-arm without disturbance reuses drill rate/phase")
    g.game.tick = int(g.game.tick) + 1
    d1.speed_bonus = 9.0
    sched.arm(bs, du1, bs.actors[du1])
    check(cnt_bs(mods, "sched_arms") >= arms0 + 1 and int(e1.rq) > rq0,
          "Case 3a: speed_bonus disturbance triggers re-init to updated rate")


def test_case_3b_drill_forecasts_and_power_recovery():
    """Verify sched_slow/blocked/unblocked/late/lost, age_sched_max, can_insert_at, low_power recovery."""
    cx, cy = 2000.5, 2000.5
    mods = reset_world_scene(cx, cy)
    bs_opt("opt_034_master on")
    bs_opt("drill_sched_034 on")
    bs_opt("hand_geom_034 on")

    ore1, dbelt, drill = wire_drill(cx, cy, cx, cy - 2.0, speed_bonus=4.0)
    ore2, dbelt2, drill2 = wire_drill(cx + 6.0, cy, cx + 6.0, cy - 2.0, speed_bonus=4.0)
    build_all(ore1, dbelt, drill, ore2, dbelt2, drill2)
    step_ticks(3, cx, cy)

    bs, sched = g.storage.f3d.bs, mods["sched"]
    sctx = sched_ctx(bs)
    src = sctx.src
    e1 = src[int(drill.unit_number) * 8 + int(sched.KIND_DRILL)]
    e2 = src[int(drill2.unit_number) * 8 + int(sched.KIND_DRILL)]

    # 1) sched_slow: non-wrapping disturbed check (`rn > 0`).
    slow0 = cnt_bs(mods, "sched_slow")
    t_slow = int(e1.due)
    while int(g.game.tick) + 1 < t_slow:
        step_ticks(1, cx, cy)
    drill.mining_progress = 0.70
    drill.speed_bonus = 2.0
    step_ticks(1, cx, cy)
    check(cnt_bs(mods, "sched_slow") == slow0 + 1, "Case 3b: disturbed non-wrap check increments sched_slow")

    # 2) sched_late: wrap later than expected `want` (`jitter > 0`).
    late0, want_t = cnt_bs(mods, "sched_late"), int(e1.due)
    while int(g.game.tick) + 1 < want_t:
        step_ticks(1, cx, cy)
    lua.eval("""function(b, e, drill, wt)
      e.due = wt + 4
      local q = b.srq[e.due] or {}; q[#q + 1] = e.sid; b.srq[e.due] = q
      b.srq_t = math.min(b.srq_t or e.due, e.due)
      drill.mining_progress, e.lpr, e.lt = 0.01, 0.90, wt
    end""")(sctx, e1, drill, want_t)
    step_ticks(3, cx, cy)
    F.put_on_belt(dbelt, 2, "iron-ore", 0.5, 930001)
    step_ticks(2, cx, cy)
    check(cnt_bs(mods, "sched_late") >= late0 + 1, "Case 3b: late wrap increments sched_late")
    F.take_from_belt(dbelt, 2, 930001)

    # 3) sched_lost: hold release with no belt item (`bu == nil`).
    lost0 = cnt_bs(mods, "sched_lost")
    lua.eval("""function(b, e, drill)
      local now = game.tick
      e.hold, e.bn, e.lpr, e.lt, e.due = now, 0, 0.99, now, now + 1
      b.srq[e.due], b.srq_t = { e.sid }, e.due
      drill.status, drill.mining_progress = defines.entity_status.working, 0.05
    end""")(sctx, e1, drill)
    step_ticks(1, cx, cy)
    check(cnt_bs(mods, "sched_lost") == lost0 + 1, "Case 3b: hold without dropped ore increments sched_lost")

    # 4) can_insert_at blocked probe + sched_blocked -> unblocked.
    blk0, unblk0, bchk0 = cnt_bs(mods, "sched_blocked"), cnt_bs(mods, "sched_unblocked"), cnt_bs(mods, "sched_blocked_checks")
    F.put_on_belt(dbelt, 2, "iron-ore", 0.5, 930002)
    drill.status = g.defines.entity_status.waiting_for_space_in_destination
    lua.eval("""function(b, e)
      local now = game.tick
      e.hold, e.lpr, e.lt, e.due = now - 60, 0.99, now - 1, now + 1
      b.srq[e.due], b.srq_t = { e.sid }, e.due
    end""")(sctx, e1)
    step_ticks(2, cx, cy)
    check(int(e1.s) == int(sched.BLOCKED) and int(e1.bn) == -1 and cnt_bs(mods, "sched_blocked") == blk0 + 1,
          "Case 3b: non-stacking drill sets e.bn=-1 on BLOCKED and increments sched_blocked")

    lua.eval("function(b, e) local d = game.tick + 1; e.due = d; b.srq[d], b.srq_t = { e.sid }, d end")(sctx, e1)
    step_ticks(1, cx, cy)
    check(int(e1.s) == int(sched.BLOCKED) and cnt_bs(mods, "sched_blocked_checks") > bchk0,
          "Case 3b: can_insert_at==false keeps BLOCKED and increments sched_blocked_checks")

    F.take_from_belt(dbelt, 2, 930002)
    lua.eval("function(b, e) local d = game.tick + 1; e.due = d; b.srq[d], b.srq_t = { e.sid }, d end")(sctx, e1)
    step_ticks(1, cx, cy)
    check(int(e1.s) == int(sched.BLOCKED) and int(e1.due) == int(g.game.tick) + 1,
          "Case 3b: freed drop spot triggers rapid due=now+1 unblock check")

    drill.status, drill.mining_progress = g.defines.entity_status.working, 0.05
    F.put_on_belt(dbelt, 2, "iron-ore", 0.2, 930003)
    step_ticks(1, cx, cy)
    check(int(e1.s) == int(sched.RUNNING) and cnt_bs(mods, "sched_unblocked") == unblk0 + 1,
          "Case 3b: unblock with dropped ore increments sched_unblocked")

    # 5) age_sched_max under sched_cap = 1 overload + low_power recovery.
    bs_opt("sched_cap 1")
    lua.eval("function(b, a, c) local d = game.tick + 1; a.due, c.due = d, d; b.srq[d], b.srq_t = { a.sid, c.sid }, d end")(sctx, e1, e2)
    step_ticks(3, cx, cy)
    bs_opt("sched_cap default")
    check(cnt_bs(mods, "age_sched_max") >= 1, f"Case 3b: age_sched_max >= 1 (got {cnt_bs(mods, 'age_sched_max')})")

    drill.status, drill.mining_progress = g.defines.entity_status.low_power, 0.35
    lua.eval("function(b, e) local n = game.tick; e.s, e.m, e.lpr, e.lt, e.due = 0, nil, 0.30, n - 1, n + 1; b.srq[e.due], b.srq_t = { e.sid }, e.due end")(sctx, e1)
    step_ticks(1, cx, cy)
    check(bool(e1.low_power) is True, "Case 3b: low_power marks e.low_power=true")

    drill.status, drill.speed_bonus, drill.mining_progress = g.defines.entity_status.working, 5.0, 0.45
    lua.eval("function(b, e) local d = game.tick + 1; e.due = d; b.srq[d], b.srq_t = { e.sid }, d end")(sctx, e1)
    step_ticks(1, cx, cy)
    check(e1.low_power is None and int(e1.s) == int(sched.RUNNING),
          "Case 3b: working recovery clears e.low_power and restores RUNNING")


# =============================================================================================
# 4. Power failure, research lifecycle, circuit toggles, blueprint paste & teleport
# =============================================================================================
def test_case_4a_circuits_and_geom_events():
    """Verify cb_kind, signals_changed gating + logistic fallback, blueprint paste & teleport."""
    cx, cy = 2500.5, 2500.5
    mods = reset_world_scene(cx, cy)
    perf_opt("opt_034_master on")
    perf_opt("circuit_ev_034 on")
    perf_opt("obs_cache_034 on")
    bs_opt("opt_034_master on")
    bs_opt("hand_geom_034 on")
    bs_opt("mach_anchor on")

    asm_ro = spawn("assembling-machine-1", cx - 4.0, cy, force="player")
    asm_ro.set_recipe("iron-gear-wheel")
    asm_ro.status = g.defines.entity_status.working
    check(mods["cd"].cb_kind(asm_ro) == "none", "Case 4a: plain entity classifies cb_kind=='none'")
    asm_ro.get_or_create_control_behavior().circuit_read_contents = True
    check(mods["cd"].cb_kind(asm_ro) == "readonly", "Case 4a: read_contents classifies cb_kind=='readonly'")

    asm_c = spawn("assembling-machine-1", cx, cy, force="player")
    asm_c.set_recipe("iron-gear-wheel")
    asm_c.status = g.defines.entity_status.working
    asm_c.get_or_create_control_behavior().circuit_enable_disable = True
    set_signals_ready(asm_c, int(g.game.tick))
    check(mods["cd"].cb_kind(asm_c) == "circuit", "Case 4a: circuit_enable_disable classifies 'circuit'")

    asm_l = spawn("assembling-machine-1", cx + 4.0, cy, force="player")
    asm_l.get_or_create_control_behavior().connect_to_logistic_network = True
    check(mods["cd"].cb_kind(asm_l) == "logistic", "Case 4a: connect_to_logistic_network classifies 'logistic'")

    b_ro, b_c = spawn("transport-belt", cx - 6.0, cy, force="player"), spawn("transport-belt", cx - 2.0, cy + 4.0, force="player")
    ins_ro = wire_inserter("fast-inserter", cx - 5.0, cy, b_ro, asm_ro, (cx - 6.0, cy), (cx - 4.0, cy))
    ins_c = wire_inserter("fast-inserter", cx - 1.0, cy + 4.0, b_c, asm_c, (cx - 2.0, cy + 4.0), (cx, cy))

    lamp_c = spawn("small-lamp", cx + 2.0, cy + 4.0, force="player")
    lamp_c.status = g.defines.entity_status.working
    lamp_c.get_or_create_control_behavior().use_colors = True
    set_signals_ready(lamp_c, int(g.game.tick))
    F.lamp_signal_colors[lamp_c] = lua.table_from({"r": 1.0, "g": 0.2, "b": 0.2, "a": 1.0})

    lamp_l = spawn("small-lamp", cx + 4.0, cy + 4.0, force="player")
    lamp_l.status = g.defines.entity_status.working
    cb_ll = lamp_l.get_or_create_control_behavior()
    cb_ll.use_colors, cb_ll.connect_to_logistic_network = True, True
    F.lamp_signal_colors[lamp_l] = lua.table_from({"r": 0.2, "g": 1.0, "b": 0.2, "a": 1.0})

    build_all(asm_ro, asm_c, asm_l, b_ro, ins_ro, b_c, ins_c, lamp_c, lamp_l)
    step_ticks(6, cx, cy)

    bs = g.storage.f3d.bs
    anc_ro, anc_c = bs.anchors[int(asm_ro.unit_number)], bs.anchors[int(asm_c.unit_number)]
    check(anc_ro.cb_kind == "readonly" and not bool(anc_ro.has_cb) and anc_c.cb_kind == "circuit" and bool(anc_c.has_cb),
          "Case 4a: anchor has_cb honors readonly vs active circuit CB")

    lskip0 = int(mods["mv"].counts.lamp_sig_skips or 0)
    sig_res = to_py(lua.eval("""function(ll, lc, t)
      local cd = package.loaded["scripts.change_detect"]
      return {
        ll = cd.signals_changed(ll, t),
        lc = cd.signals_changed(lc, t),
      }
    end""")(lamp_l, lamp_c, int(g.game.tick) + 1))
    F.lamp_signal_colors[lamp_l] = lua.table_from({"r": 0.1, "g": 0.4, "b": 0.9, "a": 1.0})
    st_msgs = of_type(step_ticks(8, cx, cy).get(CLIENT_PORT, []), "st")
    lc_units = [int(m["lc"][i]) for m in st_msgs if m.get("lc") for i in range(0, len(m["lc"]), 2)]
    check(sig_res["ll"] is True and sig_res["lc"] is False
          and int(mods["mv"].counts.lamp_sig_skips or 0) == lskip0
          and int(lamp_l.unit_number) in lc_units,
          "Case 4a: change_detect handles logistic vs unchanged circuit signals while lamps use cheap direct color read")

    F.lamp_signal_colors[lamp_c] = lua.table_from({"r": 0.9, "g": 0.9, "b": 0.1, "a": 1.0})
    bump_signal(lamp_c, int(g.game.tick) + 1)
    st_msgs2 = of_type(step_ticks(32, cx, cy).get(CLIENT_PORT, []), "st")
    lc_units2 = [int(m["lc"][i]) for m in st_msgs2 if m.get("lc") for i in range(0, len(m["lc"]), 2)]
    check(int(lamp_c.unit_number) in lc_units2,
          "Case 4a: signal bump on circuit lamp triggers color update")

    asm_c.set_recipe("transport-belt")
    step_ticks(14, cx, cy)
    check(anc_c.r_name == "iron-gear-wheel", "Case 4a: unchanged circuit anchor skips get_recipe poll")
    bump_signal(asm_c, int(g.game.tick) + 1)
    step_ticks(14, cx, cy)
    check(anc_c.r_name == "transport-belt", "Case 4a: bumped circuit anchor refreshes recipe")

    # Blueprint paste + teleport geometry invalidation.
    b_tp = spawn("transport-belt", cx, cy - 5.0, force="player")
    b_tp_d = spawn("transport-belt", cx + 2.0, cy - 5.0, force="player")
    ins_bp = wire_inserter("fast-inserter", cx + 1.0, cy - 5.0, b_tp, b_tp_d, (cx, cy - 5.0), (cx + 2.0, cy - 5.0))
    ins_bp.mirroring = False
    build_all(b_tp, b_tp_d, ins_bp)
    step_ticks(3, cx, cy)
    a_bp = bs.actors[int(ins_bp.unit_number)]
    F.set_hand(ins_bp, cx + 0.1, cy - 5.0, "iron-plate", 1)
    step_ticks(2, cx, cy)

    gi0 = int(mods["obs"].counts.geom_invalidations or 0)
    ins_bp.mirroring = True
    F["raise"]("on_blueprint_settings_pasted", lua.table_from({"source": ins_c, "destination": ins_bp}))
    F.set_hand(ins_bp, cx + 0.1, cy - 5.0, "iron-plate", 1)
    mods["hand"].acted(bs, a_bp, True, False, 1)
    check(int(mods["obs"].counts.geom_invalidations or 0) >= gi0 + 1 and bool(a_bp.hg[14]) is True,
          "Case 4a: on_blueprint_settings_pasted invalidates obs_cache & re-reads hand geometry")

    gi1, ox, oy = int(mods["obs"].counts.geom_invalidations or 0), float(b_tp.position.x), float(b_tp.position.y)
    b_tp.position = lua.table_from({"x": cx + 8.0, "y": cy - 5.0})
    F["raise"]("script_raised_teleported", lua.table_from({
        "entity": b_tp, "old_position": lua.table_from({"x": ox, "y": oy}), "old_surface_index": 1,
    }))
    msgs_tp = step_ticks(3, cx, cy).get(CLIENT_PORT, [])
    check(int(mods["obs"].counts.geom_invalidations or 0) >= gi1 + 1
          and any(m.get("u") == int(b_tp.unit_number) for m in of_type(msgs_tp, "del")),
          "Case 4a: script_raised_teleported invalidates geometry and emits del for old position")


def test_case_4b_research_lifecycle():
    """Verify narrowed research effects, lifecycle hooks, and zero STATUS_INTERVAL idle polling."""
    cx, cy = 2500.5, 2500.5
    mods = reset_world_scene(cx, cy)
    perf_opt("opt_034_master on")
    perf_opt("circuit_ev_034 on")
    bs_opt("opt_034_master on")
    bs_opt("drill_sched_034 on")
    bs_opt("mach_anchor on")
    bs_opt("det_split on")

    ore_r, db_r, dr_r = wire_drill(cx + 10.0, cy, cx + 10.0, cy - 2.0)
    build_all(ore_r, db_r, dr_r)
    step_ticks(3, cx, cy)
    bs = g.storage.f3d.bs

    g.game.forces.player.research_queue = lua.table()
    check(len(of_type(step_ticks(65, cx, cy).get(CLIENT_PORT, []), "rs")) == 0,
          "Case 4b: zero STATUS_INTERVAL rs polling when current_research == nil")

    lua.execute("""
      local f = game.forces.player
      local function add_t(name, eff)
        f.technologies[name] = F.make_tech(name, {}, {
          prototype = { hidden = false, essential = false, level = 1, max_level = 1, effects = eff },
        })
      end
      add_t("test-mining-prod", { { type = "mining-drill-productivity-bonus", modifier = 0.1 } })
      add_t("test-craft-speed", { { type = "character-crafting-speed", modifier = 0.2 } })
      add_t("test-belt-stack", { { type = "belt-stack-size-bonus", modifier = 1 } })
    """)
    techs = g.game.forces.player.technologies

    g.game.forces.player.add_research(techs["automation"])
    F["raise"]("on_research_started", lua.table_from({"research": techs["automation"], "last_research": None}))
    check(len(of_type(step_ticks(2, cx, cy).get(CLIENT_PORT, []), "rs")) >= 1,
          "Case 4b: on_research_started emits rs promptly")

    rn0, aw0 = int(g.storage.f3d_research_n or 0), cnt_bs(mods, "anchor_research_wakes")
    techs["automation"].researched = True
    F["raise"]("on_research_finished", lua.table_from({"research": techs["automation"]}))
    msgs_auto = step_ticks(2, cx, cy).get(CLIENT_PORT, [])
    check(g.storage.f3d_research_kind == "none" and int(g.storage.f3d_research_n or 0) == rn0
          and cnt_bs(mods, "anchor_research_wakes") == aw0 and len(of_type(msgs_auto, "rdone")) >= 1,
          "Case 4b: unlock-recipe classifies 'none' without research_n bump or anchor wakes")

    dr_bonus = sched_src(bs)[int(dr_r.unit_number) * 8 + int(mods["sched"].KIND_BONUS)]
    rn1 = int(g.storage.f3d_research_n or 0)
    dr_r.productivity_bonus = 0.1
    F["raise"]("on_research_finished", lua.table_from({"research": techs["test-mining-prod"]}))
    check(g.storage.f3d_research_kind == "mining_prod" and int(g.storage.f3d_research_n or 0) == rn1 + 1
          and int(sched_ctx(bs).src_rn or 0) == rn1 + 1
          and int(dr_bonus.s) == int(mods["sched"].RUNNING) and int(dr_bonus.rq or 0) > 0,
          "Case 4b: mining_prod bumps research_n and invalidates drills")
    step_ticks(2, cx, cy)

    aw1 = cnt_bs(mods, "anchor_research_wakes")
    F["raise"]("on_research_finished", lua.table_from({"research": techs["test-craft-speed"]}))
    check(g.storage.f3d_research_kind == "craft_speed" and cnt_bs(mods, "anchor_research_wakes") >= aw1 + 1,
          "Case 4b: craft_speed wakes machine anchors")
    step_ticks(2, cx, cy)

    tg0 = int(bs.topo_gen or 0)
    F["raise"]("on_research_finished", lua.table_from({"research": techs["test-belt-stack"]}))
    check(g.storage.f3d_research_kind == "belt_stack" and int(bs.topo_gen or 0) > tg0,
          "Case 4b: belt_stack bumps topo_gen")
    step_ticks(2, cx, cy)

    for ev_name, extra in (
        ("on_research_cancelled", {"research": lua.table_from({"test-craft-speed": 1}), "force": g.game.forces.player}),
        ("on_force_reset", {"force": g.game.forces.player}),
        ("on_technology_effects_reset", {"force": g.game.forces.player}),
    ):
        rn_k = int(g.storage.f3d_research_n or 0)
        F["raise"](ev_name, lua.table_from(extra))
        check(g.storage.f3d_research_kind == "all" and int(g.storage.f3d_research_n or 0) == rn_k + 1
              and bool(g.storage.f3d.techs_dirty) is True,
              f"Case 4b: {ev_name} sets 'all', bumps research_n, marks techs_dirty")
        step_ticks(2, cx, cy)


# =============================================================================================
# 5. Direct chest edits (`anchor_chest_034`)
# =============================================================================================
def test_case_5_direct_chest_edits():
    """Verify closed inserter-only wooden chest vs logistic, circuit, player-opened, loader chests."""
    cx, cy = 3000.5, 3000.5
    mods = reset_world_scene(cx, cy)
    bs_opt("opt_034_master on")
    bs_opt("anchor_034 on")
    bs_opt("anchor_chest_034 on")
    bs_opt("mach_anchor on")
    bs_opt("anchor_chest_model on")

    def chest_chain(name, y):
        b_in = spawn("transport-belt", cx - 2.0, y, force="player", direction=4)
        ch = spawn(name, cx, y, force="player")
        ins = wire_inserter("fast-inserter", cx - 1.0, y, b_in, ch, (cx - 2.0, y), (cx, y), 4)
        build_all(b_in, ch, ins)
        return ch

    ch_closed = chest_chain("wooden-chest", cy)
    ch_log = chest_chain("requester-chest", cy + 6.0)
    ch_cb = chest_chain("wooden-chest", cy + 12.0)
    ch_cb.get_or_create_control_behavior().circuit_enable_disable = False
    ch_player = chest_chain("wooden-chest", cy + 18.0)
    ch_loader = chest_chain("wooden-chest", cy + 24.0)
    ldr = spawn("loader", cx + 1.5, cy + 24.0, force="player", direction=4)
    ldr.loader_container = ch_loader
    build_all(ldr)
    step_ticks(4, cx, cy)

    chars = list(g.game.surfaces[1].find_entities_filtered(lua.table_from({"type": "character"})).values())
    pl = F.make_player(chars[0] if chars else spawn("character", cx, cy + 17.0, force="player"))
    g.game.players[1] = pl
    pl.opened = ch_player

    bs = g.storage.f3d.bs
    anc_closed, anc_log, anc_cb, anc_player, anc_loader = [
        bs.anchors[int(c.unit_number)] for c in (ch_closed, ch_log, ch_cb, ch_player, ch_loader)
    ]
    for anc in (anc_closed, anc_log, anc_cb, anc_player, anc_loader):
        anc.ext_probe_t = int(g.game.tick)

    skip0 = cnt_bs(mods, "anchor_chest_skipped")
    step_ticks(65, cx, cy)
    check(bool(anc_closed.chest_closed) and not bool(anc_closed.has_ext_access)
          and cnt_bs(mods, "anchor_chest_skipped") > skip0,
          "Case 5: closed inserter-only wooden-chest enables closed prediction and skips inventory reads")
    for label, anc in (("logistic", anc_log), ("circuit", anc_cb), ("player-opened", anc_player), ("loader", anc_loader)):
        check(bool(anc.has_ext_access) and not bool(anc.chest_closed),
              f"Case 5: {label} container falls back to has_ext_access=true")


# =============================================================================================
# 6. Craft events (`f3d-craft-events`, `craft_events_034`, `craft_events_count_only`)
# =============================================================================================
def test_case_6_craft_events():
    """Verify craft event registration, fallback, count_only isolation, off-view, bonus/quality coalesce."""
    cx, cy = 3500.5, 3500.5
    mods0 = reset_world_scene(cx, cy)
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": False})
    check(int(mods0["rev"].register()) == 0 and not bool(mods0["rev"].enabled()),
          "Case 6a: f3d-craft-events=false registers 0 handlers")
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": True})
    F.craft_events = lua.table()
    check(int(mods0["rev"].register()) == 0 and int(mods0["rev"].stats().events_registered) == 0,
          "Case 6a: unsupported on_crafted_event==nil falls back gracefully")

    mods = reset_world_scene(cx, cy)
    bs_opt("opt_034_master on")
    bs_opt("craft_events_034 on")
    bs_opt("craft_events_count_only on")
    bs_opt("mach_anchor on")

    ev_id = 990601
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": True})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": "iron-gear-wheel"})
    F.craft_events["iron-gear-wheel"] = ev_id
    check(int(mods["rev"].register()) == 1 and bool(mods["rev"].enabled()), "Case 6b: allowlisted recipe registered")

    asm_tr = spawn("assembling-machine-1", cx, cy, force="player")
    asm_tr.set_recipe("iron-gear-wheel")
    asm_tr.status = g.defines.entity_status.working
    b_out = spawn("transport-belt", cx + 2.0, cy, force="player", direction=0)
    ins_out = wire_inserter("fast-inserter", cx + 1.0, cy, asm_tr, b_out, (cx, cy), (cx + 2.0, cy), 4, g.defines.entity_status.working)
    asm_off = spawn("assembling-machine-1", cx + 400.0, cy + 400.0, force="player")
    asm_off.set_recipe("iron-gear-wheel")
    build_all(asm_tr, b_out, ins_out)
    step_ticks(3, cx, cy)

    bs = g.storage.f3d.bs
    recipe_gear = g.game.forces.player.recipes["iron-gear-wheel"]
    handler = F.handlers[ev_id]
    cw0 = cnt_bs(mods, "anchor_craft_wakes")

    handler(lua.table_from({"name": ev_id, "tick": int(g.game.tick), "entity": asm_tr, "recipe": recipe_gear}))
    step_ticks(1, cx, cy)
    st_co = mods["rev"].stats()
    check(int(st_co.cb_craft_total) == 1 and int(st_co.cb_craft_tracked) == 1
          and int(st_co.enqueued) == 0 and cnt_bs(mods, "anchor_craft_wakes") == cw0,
          "Case 6b: craft_events_count_only increments counters with 0 wakes")

    bs_opt("craft_events_count_only off")
    off0, tr0 = int(mods["rev"].stats().cb_craft_offview), int(mods["rev"].stats().cb_craft_tracked)
    handler(lua.table_from({"name": ev_id, "tick": int(g.game.tick), "entity": asm_off, "recipe": recipe_gear}))
    check(int(mods["rev"].stats().cb_craft_offview) == off0 + 1 and int(mods["rev"].stats().cb_craft_tracked) == tr0,
          "Case 6b: off-view machine increments cb_craft_offview")

    t_c = int(g.game.tick)
    for bonus, qual in ((False, "normal"), (True, "rare"), (False, "normal")):
        handler(lua.table_from({"name": ev_id, "tick": t_c, "entity": asm_tr, "recipe": recipe_gear,
                                "bonus": bonus, "product_quality": qual}))
    ev_entry = bs.craft_evq[t_c][int(asm_tr.unit_number)]
    check(int(ev_entry.multi_count) == 3 and bool(ev_entry.bonus) and ev_entry.quality == "rare"
          and int(mods["rev"].stats().enqueued) == 1 and int(mods["rev"].stats().coalesced) == 2,
          "Case 6b: 3 same-tick crafts coalesce with bonus=true & quality='rare'")

    step_ticks(1, cx, cy)
    st_post = mods["rev"].stats()
    check(int(st_post.flushed) == 1 and int(st_post.pending) == 0 and cnt_bs(mods, "anchor_craft_wakes") == cw0 + 1,
          "Case 6b: coalesced batch flushes once and triggers 1 anchor_craft_wake")

    F.craft_events = lua.table()
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": False})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": ""})


# =============================================================================================
# 7. Save/reload determinism & two-client MP fan-out
# =============================================================================================
def test_case_7a_two_client_fanout():
    """Verify on_crafted_event and on_research_* fan out to both CLIENT_PORT & CLIENT2_PORT."""
    cx, cy = 4000.5, 4000.5
    mods = reset_world_scene(cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
    for opt in ("opt_034_master on", "anchor_034 on", "craft_events_034 on", "mach_anchor on"):
        bs_opt(opt)
    perf_opt("opt_034_master on")
    perf_opt("circuit_ev_034 on")

    ev_mp = 990701
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": True})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": "iron-gear-wheel"})
    F.craft_events["iron-gear-wheel"] = ev_mp
    check(int(mods["rev"].register()) == 1, "Case 7a: two-client craft event registered")

    asm = spawn("assembling-machine-1", cx, cy, force="player")
    asm.set_recipe("iron-gear-wheel")
    asm.status = g.defines.entity_status.working
    b_out = spawn("transport-belt", cx + 2.0, cy, force="player", direction=0)
    ins = wire_inserter("fast-inserter", cx + 1.0, cy, asm, b_out, (cx, cy), (cx + 2.0, cy), 4, g.defines.entity_status.working)
    build_all(asm, b_out, ins)
    step_ticks(4, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))

    cw0, au = cnt_bs(mods, "anchor_craft_wakes"), int(asm.unit_number)
    F.handlers[ev_mp](lua.table_from({
        "name": ev_mp, "tick": int(g.game.tick), "entity": asm,
        "recipe": g.game.forces.player.recipes["iron-gear-wheel"], "bonus": True, "product_quality": "uncommon",
    }))
    step_ticks(1, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
    check(cnt_bs(mods, "anchor_craft_wakes") == cw0 + 2
          and (bool(g.storage.f3d.bs.anchors[au].craft_wake_out) or g.storage.f3d.bs.anchors[au].last_checked == int(g.game.tick))
          and (bool(g.storage.f3d_extra[CLIENT2_PORT].bs.anchors[au].craft_wake_out) or g.storage.f3d_extra[CLIENT2_PORT].bs.anchors[au].last_checked == int(g.game.tick)),
          "Case 7a: on_crafted_event reaches both CLIENT_PORT & CLIENT2_PORT anchors")

    lua.execute("""
      game.forces.player.technologies["mp-speed"] = F.make_tech("mp-speed", {}, {
        prototype = { hidden = false, essential = false, level = 1, max_level = 1,
          effects = { { type = "character-crafting-speed", modifier = 0.25 } } },
      })
    """)
    mp_tech = g.game.forces.player.technologies["mp-speed"]
    g.game.forces.player.add_research(mp_tech)
    F["raise"]("on_research_started", lua.table_from({"research": mp_tech}))
    rs_msgs = step_ticks(2, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
    check(len(of_type(rs_msgs.get(CLIENT_PORT, []), "rs")) >= 1
          and len(of_type(rs_msgs.get(CLIENT2_PORT, []), "rs")) >= 1,
          "Case 7a: on_research_started reaches both CLIENT_PORT & CLIENT2_PORT")

    F["raise"]("on_research_finished", lua.table_from({"research": mp_tech}))
    done_msgs = step_ticks(2, cx, cy, ports=(CLIENT_PORT, CLIENT2_PORT))
    check(len(of_type(done_msgs.get(CLIENT_PORT, []), "rdone")) >= 1
          and len(of_type(done_msgs.get(CLIENT2_PORT, []), "rdone")) >= 1,
          "Case 7a: on_research_finished reaches both CLIENT_PORT & CLIENT2_PORT")


def test_case_7b_two_peer_reload_determinism():
    """Verify F_flatten(g.storage) matches bit-for-bit across peers after mid-game reload."""
    fresh_world()
    raw_next, raw_pairs, handlers0, mp_was = g.next, g.pairs, F.handlers, F.multiplayer
    F.multiplayer = True

    ev_det = 990721
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": True})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": "iron-gear-wheel"})
    F.craft_events["iron-gear-wheel"] = ev_det

    lua.execute(DET_HELPERS_LUA)
    ctrl_path = str(MOD / "control.lua")
    peer_a = g.F_load_peer(ctrl_path)
    F.handlers = peer_a.handlers
    peer_a.on_load()

    for cmd_mod, opt_name in (
        ("f3d-bs", "opt_034_master on"), ("f3d-bs", "anchor_034 on"), ("f3d-bs", "anchor_chest_034 on"),
        ("f3d-bs", "craft_events_034 on"), ("f3d-bs", "hand_geom_034 on"), ("f3d-bs", "drill_sched_034 on"),
        ("f3d-bs", "ins_driven on"), ("f3d-bs", "mach_anchor on"), ("f3d-bs", "det_split on"),
        ("f3d-perf", "opt_034_master on"), ("f3d-perf", "obs_cache_034 on"), ("f3d-perf", "circuit_ev_034 on"),
    ):
        lua.eval("""function(peer, cmd, param)
          storage = peer.storage or storage
          local ses = peer.loaded["scripts.session"]
          if cmd == "f3d-bs" then ses.bs_command({ parameter = param }) else ses.perf_command({ parameter = param }) end
        end""")(peer_a, cmd_mod, opt_name)

    det_cx, det_cy = 4500.5, 4500.5
    det_ch = [[math.floor(det_cx / 32) + dx, math.floor(det_cy / 32) + dy] for dx in (-1, 0, 1) for dy in (-1, 0, 1)]
    for port in (CLIENT_PORT, CLIENT2_PORT):
        for pkt in (
            {**H72_V2, "sid": f"det72-{port}", "w": 1 if port == CLIENT_PORT else 0},
            {"t": "budget", "u": 4000}, {"t": "focus", "x": fixed(det_cx), "y": fixed(det_cy), "r": 64},
            {"t": "sub", "c": det_ch}, {"t": "bfar", "r": 0, "n": 48, "m": 0},
        ):
            send(pkt, port=port)

    b1 = spawn("transport-belt", det_cx, det_cy, force="player", direction=0)
    b2 = spawn("transport-belt", det_cx + 4.0, det_cy, force="player", direction=0)
    asm = spawn("assembling-machine-1", det_cx + 2.0, det_cy, force="player")
    asm.set_recipe("iron-gear-wheel")
    asm.status = g.defines.entity_status.working
    ins_in = wire_inserter("fast-inserter", det_cx + 1.0, det_cy, b1, asm, (det_cx, det_cy), (det_cx + 2.0, det_cy), 4)
    ins_out = wire_inserter("fast-inserter", det_cx + 3.0, det_cy, asm, b2, (det_cx + 2.0, det_cy), (det_cx + 4.0, det_cy), 4)
    ch = spawn("wooden-chest", det_cx, det_cy + 4.0, force="player")
    ins_ch = wire_inserter("fast-inserter", det_cx + 1.0, det_cy + 4.0, ch, asm, (det_cx, det_cy + 4.0), (det_cx + 2.0, det_cy), 12)
    lamp = spawn("small-lamp", det_cx - 2.0, det_cy, force="player")
    lamp.status = g.defines.entity_status.working
    lamp.get_or_create_control_behavior().use_colors = True
    set_signals_ready(lamp, int(g.game.tick))
    ore, _, dr = wire_drill(det_cx - 4.0, det_cy, det_cx, det_cy, prod_bonus=0.25)
    dr.drop_target = b1
    build_all(b1, b2, asm, ins_in, ins_out, ch, ins_ch, lamp, ore, dr)

    for _ in range(12):
        g.game.tick = int(g.game.tick) + 1
        F.handlers[g.defines.events.on_tick](lua.table_from({}))
    F.take_sent()

    # Rotate ins_ch right before save/reload so invalidate_geometry clears storage a.hg cleanly across hot-join.
    ins_ch.direction = (int(ins_ch.direction) + 4) % 16
    peer_a.handlers[g.defines.events.on_player_rotated_entity](lua.table_from({
        "entity": ins_ch, "previous_direction": (int(ins_ch.direction) - 4) % 16,
    }))

    peer_b = g.F_load_peer(ctrl_path)
    check(peer_a.handlers[ev_det] is not None and peer_b.handlers[ev_det] is not None,
          "Case 7b: startup on_crafted_event ID bound identically across peers")
    peer_a.storage = g.storage
    peer_b.storage = g.F_deep_copy(g.storage)
    g.storage = peer_b.storage
    peer_b.on_load()
    g.storage = peer_a.storage

    lua.execute("""
      game.forces.player.technologies["det-prod"] = F.make_tech("det-prod", {}, {
        prototype = { hidden = false, essential = false, level = 1, max_level = 1,
          effects = { { type = "mining-drill-productivity-bonus", modifier = 0.1 } } },
      })
    """)

    det_equal = True
    for step in range(24):
        if step == 4:
            g.F_two_raise72(peer_a, peer_b, ev_det, lua.table_from({
                "entity": asm, "recipe": g.game.forces.player.recipes["iron-gear-wheel"],
                "bonus": True, "product_quality": "rare",
            }))
        elif step == 6:
            # Identical blueprint paste after peer_b hot-join exercises storage-backed f3d_cd_sigs determinism.
            g.F_two_raise72(peer_a, peer_b, g.defines.events.on_blueprint_settings_pasted,
                            lua.table_from({"destination": ins_in, "previous_direction": int(ins_in.direction)}))
        elif step == 8:
            ins_in.mirroring = True
            g.F_two_raise72(peer_a, peer_b, g.defines.events.on_blueprint_settings_pasted,
                            lua.table_from({"destination": ins_in}))
        elif step == 12:
            g.F_two_raise72(peer_a, peer_b, g.defines.events.on_research_finished,
                            lua.table_from({"research": g.game.forces.player.technologies["det-prod"]}))
        elif step == 16:
            b2.position = lua.table_from({"x": det_cx + 4.0, "y": det_cy + 1.0})
            g.F_two_raise72(peer_a, peer_b, g.defines.events.script_raised_teleported, lua.table_from({
                "entity": b2, "old_position": lua.table_from({"x": det_cx + 4.0, "y": det_cy}), "old_surface_index": 1,
            }))

        g.F_two_tick(peer_a, peer_b)
        F.take_sent()
        if g.F_flatten(peer_a.storage) != g.F_flatten(peer_b.storage):
            det_equal = False
            check(False, f"Case 7b: two-peer storage diverged after reload at step {step}")
            break

    check(det_equal and g.F_flatten(peer_a.storage) == g.F_flatten(peer_b.storage),
          "Case 7b: F_flatten(g.storage) matches identically after save/reload + bridge optimization events")

    F.handlers, g.next, g.pairs, F.multiplayer = handlers0, raw_next, raw_pairs, mp_was
    F.on_load()
    F.craft_events = lua.table()
    g.settings.startup["f3d-craft-events"] = lua.table_from({"value": False})
    g.settings.startup["f3d-craft-events-allowlist"] = lua.table_from({"value": ""})


test_case_1a_bq_shared_earliest_and_rearm()
test_case_1b_bq_poll_not_unread_and_sorted()
test_case_1c_wake_flags()
test_case_2a_drop_spec_mirroring()
test_case_2b_delayed_drop_and_stack_guard()
test_case_2c_obs_cache_line_reuse()
test_case_3a_drill_setup_bonus_reuse()
test_case_3b_drill_forecasts_and_power_recovery()
test_case_4a_circuits_and_geom_events()
test_case_4b_research_lifecycle()
test_case_5_direct_chest_edits()
test_case_6_craft_events()
test_case_7a_two_client_fanout()
test_case_7b_two_peer_reload_determinism()
fresh_world()
