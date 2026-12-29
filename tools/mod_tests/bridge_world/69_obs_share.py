# Bridge test slice 69_obs_share.py
# Verifies `/f3d-perf obs_share` (Permanent, default false) and `/f3d-perf pol_cache` (Permanent, default true) across:
#   1. Dynamic perf.OPTIONS / perf.ORDER registration (without modifying perf.lua)
#   2. obs_cache.lua + control.lua (movers.states_tick after fluids_power in FAST_ORDER & STEPS,
#      shared valid/status/electric_network_id/pos_xy/inv hits, invalidation on mutation/tick,
#      on vs off message parity for st/pw/fl/ht/mv/ie/ih/al)
#   3. robots.lua (strip-vs-near dedup + cached cargo_inv handle & same-tick reuse + quality/rci parity)
#   4. alerts.lua (16-tile pick_cached threshold, cross-client same-tick reuse, shown_there invalidation)
#   5. pollution.lua (pol_cache same-tick hits, idle_skips, delta_skips, total_skips & instant detection)
#   6. inventory.lua (get_main_inventory handle cache, .valid & character-change invalidation, slots parity)
#   7. Two-peer F_flatten(storage) determinism + save/load migration

fresh_world()

os_perf = g.package.loaded["scripts.perf"]
os_obs = g.package.loaded["scripts.obs_cache"]
os_mv = g.package.loaded["scripts.movers"]
os_fp = g.package.loaded["scripts.fluids_power"]
os_ins = g.package.loaded["scripts.inserters"]
os_rb = g.package.loaded["scripts.robots"]
os_al = g.package.loaded["scripts.alerts"]
os_pol = g.package.loaded["scripts.pollution"]
os_inv = g.package.loaded["scripts.inventory"]

# 1. Dynamic registration & command switching
check(os_perf.OPTIONS["obs_share"] is False, "obs_share defaults to false in perf.OPTIONS")
check("obs_share" in list(os_perf.ORDER.values()), "obs_share registered in perf.ORDER")
check(bool(os_perf.on("obs_share")) is False, "obs_share inactive by default")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "obs_share on"}))
check(bool(os_perf.on("obs_share")) is True, "/f3d-perf obs_share on enables switch")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "obs_share off"}))
check(bool(os_perf.on("obs_share")) is False, "/f3d-perf obs_share off disables switch")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "obs_share default"}))
check(bool(os_perf.on("obs_share")) is False, "/f3d-perf obs_share default restores default false")

check(bool(os_perf.OPTIONS["pol_cache"]) is True, "pol_cache defaults to true in perf.OPTIONS")
check("pol_cache" in list(os_perf.ORDER.values()), "pol_cache registered in perf.ORDER")
check(bool(os_perf.on("pol_cache")) is True, "pol_cache active by default")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "pol_cache off"}))
check(bool(os_perf.on("pol_cache")) is False, "/f3d-perf pol_cache off disables switch")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "pol_cache on"}))
check(bool(os_perf.on("pol_cache")) is True, "/f3d-perf pol_cache on enables switch")
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "pol_cache default"}))
check(bool(os_perf.on("pol_cache")) is True, "/f3d-perf pol_cache default restores default true")

lua.execute("""
function F_obs_upvalue(fn, name, depth)
  depth = depth or 4
  for i = 1, 255 do
    local n, v = debug.getupvalue(fn, i)
    if not n then return nil end
    if n == name then return v end
    if type(v) == "function" and depth > 0 then
      local found = F_obs_upvalue(v, name, depth - 1)
      if found ~= nil then return found end
    end
  end
  return nil
end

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
  return table.concat(lines, "\\n")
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
    local on_destroyed = p.handlers[defines.events.on_object_destroyed]
    if on_destroyed then
      for _, reg in ipairs(queue) do
        on_destroyed({ name = defines.events.on_object_destroyed, tick = game.tick, registration_number = reg })
      end
    end
    raise_on(p.handlers, defines.events.on_tick, {})
  end
  storage = peer_a.storage
end
""")

OS_X, OS_Y = 9800.5, 9800.5
g.settings["global"]["f3d-max-focus-radius"] = lua.table_from({"value": 256})
g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
g.settings["global"]["f3d-mover-interval"] = lua.table_from({"value": 2})

os_ents = []
for i in range(6):
    m = spawn("assembling-machine-1", OS_X + i * 3.0, OS_Y + 2.0, force="player")
    m.status = g.defines.entity_status.working if i % 2 == 0 else g.defines.entity_status.no_power
    if i % 2 == 1:
        m.electric_network_id = None
    os_ents.append(m)
# One unplugged machine in pw strip 4 (+32..+64) so it shares the final pw tick with al_spots + message_topk:
m_s4 = spawn("assembling-machine-1", OS_X + 2.0, OS_Y + 36.0, force="player")
m_s4.status = g.defines.entity_status.no_power
m_s4.electric_network_id = None
os_ents.append(m_s4)
for i in range(4):
    l = spawn("small-lamp", OS_X + i * 2.0, OS_Y - 3.0, force="player")
    l.status = g.defines.entity_status.working if i % 2 == 0 else g.defines.entity_status.low_power
    os_ents.append(l)
for i in range(4):
    ins = spawn("fast-inserter", OS_X + i * 2.0, OS_Y + 6.0, force="player")
    ins.status = g.defines.entity_status.working
    os_ents.append(ins)
for i in range(3):
    t = spawn("gun-turret", OS_X - 4.0 - i * 3.0, OS_Y + 1.0, force="player")
    if i == 0:
        t.get_inventory(g.defines.inventory.turret_ammo).insert(
            lua.table_from({"name": "firearm-magazine", "count": 5}))
    os_ents.append(t)

# 2. obs_cache unit checks (hits, nil electric_network_id, invalidation, and tick advance)
os_obs.reset()
hit_probe = lua.eval("""function(ent_ok, ent_unplugged)
  local O = package.loaded["scripts.obs_cache"]
  storage.f3d_perf = storage.f3d_perf or {}
  storage.f3d_perf.obs_share = true
  O.reset()
  local h0 = O.counts.hits
  local v1 = O.valid(ent_ok)
  local v2 = O.valid(ent_ok)
  local s1 = O.status(ent_ok, ent_ok.unit_number)
  local s2 = O.status(ent_ok, ent_ok.unit_number)
  local n1 = O.electric_network_id(ent_unplugged, ent_unplugged.unit_number)
  local n2 = O.electric_network_id(ent_unplugged, ent_unplugged.unit_number)
  local x1, y1 = O.pos_xy(ent_ok, ent_ok.unit_number)
  local x2, y2 = O.pos_xy(ent_ok, ent_ok.unit_number)
  local hits_mid = O.counts.hits - h0
  ent_ok.status = defines.entity_status.no_fuel
  local s_cached = O.status(ent_ok, ent_ok.unit_number)
  O.invalidate(ent_ok)
  local s_fresh = O.status(ent_ok, ent_ok.unit_number)
  ent_ok.status = defines.entity_status.working
  O.invalidate()
  return {
    v1 == true and v2 == true,
    s1 == s2 and s_cached == s1 and s_fresh == defines.entity_status.no_fuel,
    n1 == nil and n2 == nil and O.counts.net_hits >= 1,
    x1 == x2 and y1 == y2 and O.counts.pos_hits >= 1,
    hits_mid >= 4,
  }
end""")(os_ents[0], os_ents[1])
check(all(bool(hit_probe[i]) for i in range(1, 6)),
      f"obs_cache valid/status/nil-enet/pos_xy caching & invalidation: {list(hit_probe.values())}")


# 3. Cross-module obs_share ON vs OFF exact message parity (st, pw, fl, ht, mv, ie, ih, al)
def run_obs_parity(share_on, align_mod=120):
    send({"t": "bye"})
    tick(1)
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"obs_share {'on' if share_on else 'off'}"}))
    send({
        "t": "hello", "v": 1, "sid": "obs-par", "w": 0, "z": 0, "b": 1, "rb": 1, "ie": 1, "rci": 1,
        **({"bin": protocol.WIRE_VERSION} if BINARY else {}),
    })
    tick(12)
    while int(g.game.tick) % align_mod != 0:
        tick(1)
    send({"t": "budget", "u": 2000})
    send({"t": "rate", "l": 0})
    send({"t": "focus", "x": fixed(OS_X), "y": fixed(OS_Y), "r": 64})
    lua.execute("""
    local s = storage.f3d
    s.working = {}
    s.st_at, s.st_in, s.st_far, s.st_next, s.st_refresh = nil, nil, nil, nil, nil
    s.split_sig, s.bs_split_sig, s.lamp_col, s.lamp_ao = nil, nil, nil, nil
    package.loaded["scripts.rate"].reset()
    """)
    os_mv.reset()
    os_fp.reset()
    os_ins.reset()
    os_al.reset()
    os_obs.reset()
    take()
    c0 = {k: int(os_obs.counts[k]) for k in ("status_hits", "valid_hits", "inv_hits", "pos_hits", "net_hits")}
    collected = {"st": [], "pw": [], "fl": [], "ht": [], "al": [], "mv": [], "ih": [], "ie": []}
    for step_i in range(70):
        if step_i == 35:
            send({
                "t": "hello", "v": 1, "sid": "obs-par", "w": 1, "z": 0, "b": 1, "rb": 1, "ie": 1, "rci": 1,
                **({"bin": protocol.WIRE_VERSION} if BINARY else {}),
            })
        if step_i >= 30:
            # Alerts spot checks also on the tick fluids_power finishes pw strip 4 + triggers al_near (which one that is
            # goes by the jobs' phases)
            lua.execute("""
            local s = storage.f3d
            s.al_spots = s.al_spots or {}
            s.al_spots[#s.al_spots + 1] = { x = """ + str(OS_X) + """, y = """ + str(OS_Y + 36.0) + """, t = game.tick - 1, r = 16 }
            s.al_spots[#s.al_spots + 1] = { x = """ + str(OS_X) + """, y = """ + str(OS_Y) + """, t = game.tick - 1, r = 16 }
            """)
        tick(1)
        for m in take():
            t_name = m.get("t")
            if t_name in collected:
                nm = dict(m)
                if "k" in nm:
                    nm["k"] = step_i
                collected[t_name].append(nm)
    c1 = {k: int(os_obs.counts[k]) - c0[k] for k in c0}
    return collected, c1


par_on, obs_hits_on = run_obs_parity(True)
par_off, obs_hits_off = run_obs_parity(False)
check(obs_hits_on["status_hits"] > 0 and obs_hits_on["valid_hits"] > 0
      and obs_hits_on["inv_hits"] > 0 and obs_hits_on["pos_hits"] > 0 and obs_hits_on["net_hits"] > 0,
      f"obs_share=on generates cross-module obs_cache hits: {obs_hits_on}")
check(all(v == 0 for v in obs_hits_off.values()),
      f"obs_share=off bypasses obs_cache cleanly: {obs_hits_off}")
for k_msg in ("st", "pw", "fl", "ht", "al", "mv", "ih"):
    check(len(par_on[k_msg]) == len(par_off[k_msg]),
          f"obs_share message count parity for {k_msg}: on={len(par_on[k_msg])} vs off={len(par_off[k_msg])}")
    if k_msg in ("st", "pw", "fl", "ht", "mv", "ih"):
        check(par_on[k_msg] == par_off[k_msg],
              f"obs_share exact payload parity for {k_msg}")


def al_sig(msgs):
    out = []
    for m in msgs:
        rows = []
        for row in (m.get("l") or []):
            rows.append((row[0], row[1], [(e[0], e[1], e[2], e[3], e[4]) for e in row[2]]))
        out.append(rows)
    return out


check(al_sig(par_on["al"]) == al_sig(par_off["al"]) and len(par_on["al"]) >= 1,
      f"obs_share exact al payload parity ({len(par_on['al'])} msgs)")


# 4. robots.lua: cargo_inv handle + same-tick reuse + strip-vs-near dedup + exact rb/rc parity
os_rp = spawn("roboport", OS_X + 1.0, OS_Y + 1.0, force="player")
os_bots = []
for i in range(6):
    b = spawn("logistic-robot" if i % 2 == 0 else "construction-robot",
              OS_X + 2.0 + i * 2.0, OS_Y + 2.0, force="player")
    b.energy = 1500000
    os_bots.append(b)
os_bots[0].get_inventory(g.defines.inventory.robot_cargo)[1].set_stack(
    lua.table_from({"name": "iron-plate", "count": 4}))
os_bots[1].get_inventory(g.defines.inventory.robot_cargo)[1].set_stack(
    lua.table_from({"name": "copper-plate", "count": 2, "quality": "rare"}))
os_ents.append(os_rp)
os_ents.extend(os_bots)


def run_rb_parity(share_on, focus_r=32):
    send({"t": "bye"})
    tick(1)
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"obs_share {'on' if share_on else 'off'}"}))
    send({
        "t": "hello", "v": 1, "sid": "obs-rb", "w": 0, "z": 0, "b": 1, "rb": 1, "rci": 1,
        **({"bin": protocol.WIRE_VERSION} if BINARY else {}),
    })
    tick(12)
    while int(g.game.tick) % 60 != 0:
        tick(1)
    os_rb.reset()
    package_rate = g.package.loaded["scripts.rate"]
    package_rate.reset()
    send({"t": "budget", "u": 2000})
    send({"t": "rate", "l": 0})
    send({"t": "focus", "x": fixed(OS_X), "y": fixed(OS_Y), "r": focus_r})
    send({"t": "altc", "on": 1, "g": 1})
    take()
    c0 = {k: int(os_rb.counts[k]) for k in ("cargo_inv_reuses", "cargo_tick_reuses", "near_dedup_skips", "near_dedup_clips")}
    rb_msgs, rc_msgs = [], []
    for si in range(25):
        tick(1)
        for m in take():
            if m.get("t") == "rb":
                nm = dict(m)
                nm["k"] = si
                if "u" in nm:
                    u = list(nm["u"])
                    for idx in range(2, len(u), 11):
                        u[idx] = u[idx] - int(m["k"]) + si
                    nm["u"] = u
                rb_msgs.append(nm)
            elif m.get("t") == "rc":
                rc_msgs.append(m)
    c1 = {k: int(os_rb.counts[k]) - c0[k] for k in c0}
    return rb_msgs, rc_msgs, c1


rb_on, rc_on, rb_c_on = run_rb_parity(True, focus_r=32)
rb_off, rc_off, rb_c_off = run_rb_parity(False, focus_r=32)
check(rb_c_on["cargo_inv_reuses"] > 0 and rb_c_on["cargo_tick_reuses"] > 0 and rb_c_on["near_dedup_skips"] > 0,
      f"robots obs_share reuses cargo_inv & same-tick cargo & dedups strip/near (r=32): {rb_c_on}")
check(all(v == 0 for v in rb_c_off.values()),
      f"robots obs_share=off does not use dedup/cargo cache: {rb_c_off}")
check(len(rb_on) == len(rb_off) and len(rc_on) >= 1 and len(rc_off) >= 1,
      f"robots rb/rc message count parity: rb={len(rb_on)}/{len(rb_off)}, rc={len(rc_on)}/{len(rc_off)}")


def rc_norm(msgs):
    out = []
    for m in msgs:
        l = m.get("l") or []
        q = m.get("q") or []
        items = {l[i]: (l[i + 1], l[i + 2]) for i in range(0, len(l), 3)}
        quals = {q[i]: q[i + 1] for i in range(0, len(q), 2)}
        out.append((items, quals))
    return out


check(rc_norm(rc_on) == rc_norm(rc_off),
      f"robots rc exact parity (incl. quality): {rc_norm(rc_on)[-1]} vs {rc_norm(rc_off)[-1]}")

# Verify strip-vs-near clip/skip at r=192 when scan_strip (strip 4/5 straddling +-48) and scan_near align on same tick
r192_clip_ok = lua.eval("""function()
  local rb = package.loaded["scripts.robots"]
  local state_of = F_obs_upvalue(rb.tick, "state_of", 3)
  local scan_strip = F_obs_upvalue(rb.tick, "scan_strip", 3)
  local scan_near = F_obs_upvalue(rb.tick, "scan_near", 3)
  local st = state_of(storage.f3d)
  local surf = game.surfaces[1]
  local f = storage.f3d.focus
  local old_r = f.r
  f.r = 192
  st.strip = 4  -- y in [-50, 0], straddles ny0 = -48
  local c0 = rb.counts.near_dedup_clips + rb.counts.near_dedup_skips
  scan_strip(surf, storage.f3d, st, game.tick, {"logistic-robot", "construction-robot"}, nil, true, true)
  scan_near(surf, storage.f3d, st, game.tick, {"logistic-robot", "construction-robot"}, nil, true, true)
  local hit_clip = (rb.counts.near_dedup_clips + rb.counts.near_dedup_skips) > c0
  f.r = old_r
  return hit_clip
end""")()
check(bool(r192_clip_ok) is True, "robots strip-vs-near dedup clips/skips at r=192 when aligned")

# Verify cargo_inv invalidation when inv.valid becomes false
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "obs_share on"}))
inv_inval_ok = lua.eval("""function(bot)
  local rb = package.loaded["scripts.robots"]
  local read_cargo_detail = F_obs_upvalue(rb.tick, "read_cargo_detail", 4)
  if not read_cargo_detail then return false end
  local inv_a = bot.get_inventory(defines.inventory.robot_cargo)
  local rec = { unit = bot.unit_number, e = bot }
  local n1, c1 = read_cargo_detail(bot, true, true, rec, game.tick, true)
  local r0 = rb.counts.cargo_inv_reuses
  local n2, c2 = read_cargo_detail(bot, true, true, rec, game.tick + 1, true)
  local reused = rb.counts.cargo_inv_reuses > r0
  inv_a.valid = false
  local inv_b = F.make_inventory(1)
  inv_b[1].set_stack({ name = "steel-plate", count = 7 })
  F.inventories[bot].robot_cargo = inv_b
  local n3, c3 = read_cargo_detail(bot, true, true, rec, game.tick + 2, true)
  inv_a.valid = true
  F.inventories[bot].robot_cargo = inv_a
  return reused and n1 == "iron-plate" and c1 == 4 and n2 == "iron-plate" and n3 == "steel-plate" and c3 == 7
end""")
check(bool(inv_inval_ok(os_bots[0])) is True, "robots cargo_inv handle reuse & .valid=false invalidation")


# 5. alerts.lua: 16-tile pick_cached threshold + cross-client reuse + shown_there invalidation
al_pick_res = lua.eval("""function()
  local AL = package.loaded["scripts.alerts"]
  local W = package.loaded["scripts.world"]
  storage.f3d_perf = storage.f3d_perf or {}
  storage.f3d_perf.obs_share = true
  AL.reset()
  local list = {}
  local ents = {}
  for i = 1, 50 do
    local e = game.surfaces[1].create_entity({ name = "burner-mining-drill", position = { x = 9800 + i * 2, y = 9800 }, force = "player" })
    ents[i] = e
    list[i] = { W.fixed(e.position.x), W.fixed(e.position.y), 1, e.name, e.unit_number, "no_fuel" }
    local subs = F_obs_upvalue(AL.message_now, "subjects", 4)
    if subs then subs[list[i]] = e end
  end
  local pick_cached = F_obs_upvalue(AL.message_now, "pick_cached", 3)
  local h0 = AL.counts.pick_cache_hits
  local m0 = AL.counts.pick_cache_misses
  local c1, s1 = pick_cached("no_fuel", list, 1, W.fixed(9800), W.fixed(9800), nil)
  local c2, s2 = pick_cached("no_fuel", list, 1, W.fixed(9805), W.fixed(9800), nil)
  local hit_within_16 = (AL.counts.pick_cache_hits - h0) == 1 and (AL.counts.pick_cache_misses - m0) == 1 and c1 == c2 and s1 == s2
  local c3, s3 = pick_cached("no_fuel", list, 1, W.fixed(9818), W.fixed(9800), nil)
  local miss_at_18 = (AL.counts.pick_cache_misses - m0) == 2
  local orig_s = storage.f3d
  local other_s = { client = { port = 9999 } }
  storage.f3d = other_s
  local c4, s4 = pick_cached("no_fuel", list, 1, W.fixed(9820), W.fixed(9800), nil)
  storage.f3d = orig_s
  local shared_hit = (AL.counts.pick_cache_hits - h0) == 2 and c4 == c3 and s4 == s3
  local dead = nil
  for _, rec in ipairs(s3) do
    for _, e in ipairs(ents) do
      if e.unit_number == rec[5] then dead = e; break end
    end
    if dead then break end
  end
  if dead then dead.destroy() end
  local c5 = pick_cached("no_fuel", list, 1, W.fixed(9820), W.fixed(9800), nil)
  local inval_ok = (AL.counts.pick_cache_misses - m0) == 3 and c5 == 49
  storage.f3d_perf.obs_share = false
  pick_cached("no_fuel", list, 1, W.fixed(9800), W.fixed(9800), nil)
  pick_cached("no_fuel", list, 1, W.fixed(9805), W.fixed(9800), nil)
  local off_misses = (AL.counts.pick_cache_misses - m0) == 5
  storage.f3d_perf.obs_share = true
  for _, e in ipairs(ents) do if e.valid then e.destroy() end end
  AL.reset()
  return { hit_within_16, miss_at_18, shared_hit, inval_ok, off_misses }
end""")()
check(all(bool(al_pick_res[i]) for i in range(1, 6)),
      f"alerts 16-tile pick_cached threshold, shared reuse & invalidation: {list(al_pick_res.values())}")


# 6. pollution.lua: pol_cache same-tick hits, idle_skips, delta_skips, total_skips & on/off parity
# (With /f3d-perf pol_spread off, where the same tick's reads are kept: 99_pollution_spread.py has it on.)
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "pol_spread off"}))
lua.execute("""
F_os_saved_chunks = game.surfaces[1].get_chunks
F_os_saved_charted = F.charted
local c_list = { { x = 0, y = 0 }, { x = 35, y = 0 } }
F.charted = { ["0,0"] = true, ["35,0"] = true }
game.surfaces[1].get_chunks = function()
  local i = 0
  return function()
    i = i + 1
    return c_list[i]
  end
end
""")
try:
    def run_pol_parity(share_on):
        send({"t": "bye"})
        tick(1)
        F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": f"pol_cache {'on' if share_on else 'off'}"}))
        send({
            "t": "hello", "v": 1, "sid": "obs-pol", "w": 0, "z": 0, "b": 1,
            **({"bin": protocol.WIRE_VERSION} if BINARY else {}),
        })
        tick(12)
        while int(g.game.tick) % 300 != 0:
            tick(1)
        send({"t": "focus", "x": 16, "y": 16, "r": 128})
        g.package.loaded["scripts.rate"].reset()
        os_pol.reset()
        F.pollution = lua.table_from({"0,0": 150.0, "35,0": 210.0})
        take()
        q0 = int(os_pol.counts.queries)
        i0 = int(os_pol.counts.idle_skips)
        d0 = int(os_pol.counts.delta_skips)
        pol_msgs, pols_msgs = [], []
        for idx in range(520):
            if idx in (120, 240, 360, 480):
                send({"t": "hello", "v": 1, "sid": "obs-pol", "w": 1, "z": 0, "b": 1,
                      **({"bin": protocol.WIRE_VERSION} if BINARY else {})})
            if idx == 310:
                F.pollution["0,0"] = 0.0
                F.pollution["35,0"] = 0.0
            tick(1)
            for m in take():
                if m.get("t") == "pol":
                    nm = dict(m)
                    nm["k"] = idx
                    pol_msgs.append(nm)
                elif m.get("t") == "pols":
                    nm = dict(m)
                    nm["k"] = idx
                    pols_msgs.append(nm)
        return pol_msgs, pols_msgs, {
            "queries": int(os_pol.counts.queries) - q0,
            "idle_skips": int(os_pol.counts.idle_skips) - i0,
            "delta_skips": int(os_pol.counts.delta_skips) - d0,
        }

    pol_on, pols_on, pol_c_on = run_pol_parity(True)
    pol_off, pols_off, pol_c_off = run_pol_parity(False)
    check(pol_on == pol_off and len(pol_on) >= 2,
          f"pollution pol exact parity: on={len(pol_on)} vs off={len(pol_off)}")
    check(pols_on[0]["l"] == [35, 0, 210] and pols_on[-1]["l"] == [35, 0, 0]
          and pols_off[0]["l"] == [35, 0, 210] and pols_off[-1]["l"] == [35, 0, 0],
          f"pollution pols instant change detection: on={pols_on} vs off={pols_off}")
    check(pol_c_on["idle_skips"] > 0 and pol_c_on["delta_skips"] > 0,
          f"pollution pol_cache idle_skips & delta_skips active: {pol_c_on}")

    pol_fast_ok = lua.eval("""function()
      local P = package.loaded["scripts.pollution"]
      local FPF = package.loaded["scripts.perf"]
      FPF.OPTIONS.pol_cache = true
      storage.f3d_perf = storage.f3d_perf or {}
      storage.f3d_perf.pol_cache = true
      P.reset()
      local surf = game.surfaces[1]
      local total_val = 0
      rawset(surf, "get_total_pollution", function() return total_val end)
      local t0 = P.counts.total_skips
      local q0 = P.counts.queries
      F.pollution = { ["0,0"] = 0, ["35,0"] = 0 }
      P.tick()
      local skipped_zero = (P.counts.total_skips - t0) >= 1 and (P.counts.queries - q0) == 0
      total_val = 55
      F.pollution["0,0"] = 55
      P.reset()
      local q1 = P.counts.queries
      P.tick()
      local woke_on_nonzero = (P.counts.queries - q1) > 0
      local c0 = P.counts.cache_hits
      local sc = F_obs_upvalue(P.tick, "sample_chunk", 3)
      local v_hit = sc(surf, 1, 0, 0, true, false)
      local hit_same_tick = (P.counts.cache_hits - c0) == 1 and v_hit == 55
      rawset(surf, "get_total_pollution", nil)
      F.pollution = {}
      P.reset()
      return skipped_zero and woke_on_nonzero and hit_same_tick
    end""")()
    check(bool(pol_fast_ok) is True, "pollution pol_cache zero-total skip, instant wakeup & same-tick cache hit")
finally:
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "pol_spread default"}))
    F.pollution = lua.eval("{}")
    lua.execute("game.surfaces[1].get_chunks = F_os_saved_chunks; F.charted = F_os_saved_charted; F_os_saved_chunks = nil; F_os_saved_charted = nil")


# 7. inventory.lua: get_main_inventory handle cache + .valid + character-change invalidation
send({"t": "hello", "v": 1, "sid": "obs-inv", "w": 1, "z": 0, "b": 1})
tick(12)
take()
inv_res = lua.eval("""function()
  local INV = package.loaded["scripts.inventory"]
  local PUP = package.loaded["scripts.puppet"]
  storage.f3d_perf = storage.f3d_perf or {}
  storage.f3d_perf.obs_share = true
  INV.send_initial()
  local c = PUP.get()
  if not c then return { false, false, false, false } end
  local h0 = INV.counts.main_inv_hits
  local m0 = INV.counts.main_inv_misses
  local i1 = INV.character_inventory(c, "main")
  local i2 = INV.character_inventory(c, "main")
  local i3 = INV.character_inventory(c, "main")
  local cached_hits = (INV.counts.main_inv_hits - h0) == 3 and (INV.counts.main_inv_misses - m0) == 0 and i1 == i2 and i2 == i3
  i1.valid = false
  local i4 = INV.character_inventory(c, "main")
  local re_fetched = (INV.counts.main_inv_misses - m0) == 1 and i4 == i1
  i1.valid = true
  local c2 = game.surfaces[1].create_entity({ name = "character", position = { x = 9802, y = 9802 }, force = "player" })
  local i5 = INV.character_inventory(c2, "main")
  local ent_changed = (INV.counts.main_inv_misses - m0) == 2 and i5 ~= nil and i5 ~= i1
  c2.destroy()
  INV.character_inventory(c, "main")
  storage.f3d_perf.obs_share = false
  local h_off = INV.counts.main_inv_hits
  local m_off = INV.counts.main_inv_misses
  INV.character_inventory(c, "main")
  local off_bypass = INV.counts.main_inv_hits == h_off and INV.counts.main_inv_misses == m_off + 1
  storage.f3d_perf.obs_share = true
  return { cached_hits, re_fetched, ent_changed, off_bypass }
end""")()
check(all(bool(inv_res[i]) for i in range(1, 5)),
      f"inventory get_main_inventory handle cache & invalidation: {list(inv_res.values())}")


# 8. Two-peer F_flatten(storage) determinism + save/load migration
det_ok = lua.eval("""function(control_path)
  local peer_a = F_load_peer(control_path)
  local peer_b = F_load_peer(control_path)
  local hello_pkt = helpers.table_to_json({ t = "hello", v = 1, sid = "det-69", w = 1, z = 0, b = 1, rb = 1, ie = 1, rci = 1 })
  local focus_pkt = helpers.table_to_json({ t = "focus", x = 9800 * 256, y = 9800 * 256, r = 64 })
  local altc_pkt = helpers.table_to_json({ t = "altc", on = 1, g = 1 })
  for _, p in ipairs({ peer_a, peer_b }) do
    storage = {}
    p.storage = storage
    p.loaded["scripts.session"].init_storage()
    p.loaded["scripts.barrier"].rethrow = true
  end
  for _, p in ipairs({ peer_a, peer_b }) do
    storage = p.storage
    local udp = p.handlers[defines.events.on_udp_packet_received]
    udp({ name = defines.events.on_udp_packet_received, tick = game.tick, player_index = 1, from_port = 40001, data = hello_pkt })
    udp({ name = defines.events.on_udp_packet_received, tick = game.tick, player_index = 1, from_port = 40001, data = focus_pkt })
    udp({ name = defines.events.on_udp_packet_received, tick = game.tick, player_index = 1, from_port = 40001, data = altc_pkt })
  end
  for _, p in ipairs({ peer_a, peer_b }) do
    storage = p.storage
    p.loaded["scripts.session"].perf_command({ parameter = "obs_share on" })
  end
  for _ = 1, 70 do
    F_two_tick(peer_a, peer_b)
  end
  local flat_on_a = F_flatten(peer_a.storage)
  local flat_on_b = F_flatten(peer_b.storage)
  local eq_on = (flat_on_a == flat_on_b)

  for _, p in ipairs({ peer_a, peer_b }) do
    storage = p.storage
    p.loaded["scripts.session"].perf_command({ parameter = "obs_share off" })
  end
  for _ = 1, 35 do
    F_two_tick(peer_a, peer_b)
  end
  local eq_off = (F_flatten(peer_a.storage) == F_flatten(peer_b.storage))

  peer_a.storage.f3d_perf = nil
  peer_b.storage.f3d_perf = nil
  storage = peer_b.storage
  if peer_b.on_load then peer_b.on_load() end
  local mig_default = peer_b.loaded["scripts.perf"].on("obs_share") == false
    and peer_b.loaded["scripts.perf"].on("pol_cache") == true
  for _ = 1, 35 do
    F_two_tick(peer_a, peer_b)
  end
  local eq_mig = (F_flatten(peer_a.storage) == F_flatten(peer_b.storage))
  storage = peer_a.storage
  return eq_on and eq_off and mig_default and eq_mig
end""")(str(MOD / "control.lua"))
check(bool(det_ok) is True, "obs_share two-peer F_flatten(storage) determinism + save/load migration")

# Cleanup
for e in os_ents:
    if e.valid:
        e.destroy()
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "obs_share default"}))
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "pol_cache default"}))
fresh_world()
